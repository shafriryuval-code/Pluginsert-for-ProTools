import SwiftUI

/// Tools › Scan Plug-ins: tick the plug-ins that should have a pad.
struct ScanPickerView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let found: [PluginScanner.Found]
    /// Every plug-in, and those used in the last months.
    private let all: Set<String>
    private let used: Set<String>
    /// Pads that Make Pads clears first (all but the sends), and how many of them you made yourself.
    let clearing: (all: Int, own: Int)
    private let colours: [String: RGB]
    @State private var ticked: Set<String>
    @State private var search = ""
    @State private var layout: ScanLayout
    private var byType: Bool { layout == .type }

    /// Most Used was chosen; it stays so when some plug-ins are ticked or unticked by hand.
    @State private var startedFromUsed: Bool
    private var mostUsed: Bool { startedFromUsed && ticked != all }

    private enum Preset { case all, used }

    /// All or Most Used; neither once the ticks were changed by hand.
    private var preset: Binding<Preset?> {
        Binding(get: { ticked == all ? .all : ticked == used && !used.isEmpty ? .used : nil },
                set: {
                    guard let new = $0 else { return }
                    ticked = new == .all ? all : used
                    startedFromUsed = new == .used
                })
    }

    private struct Item: Identifiable {
        let id: String
        let name: String
        let maker: String
        let type: String

        func matches(_ text: String) -> Bool {
            [name, maker, type].contains { $0.localizedCaseInsensitiveContains(text) }
        }
    }

    private struct Group: Identifiable {
        let id: String
        let title: String
        var items: [Item]
    }

    init(found: [PluginScanner.Found], used: Set<String>, clearing: (all: Int, own: Int), layout: ScanLayout, mostUsed: Bool) {
        self.found = found
        let keys = Set(found.map { PluginScanner.key($0.menuPath) })
        all = keys
        self.used = used.intersection(keys)
        self.clearing = clearing
        _ticked = State(initialValue: keys)   // every scan starts from nothing, with all ticked
        colours = PluginScanner.colours(for: found)
        _layout = State(initialValue: layout)
        _startedFromUsed = State(initialValue: mostUsed)
    }

    /// By manufacturer or by type, the biggest first ("Other" last); only what the search leaves.
    /// Searching for a manufacturer or a type shows all its plug-ins.
    private var shown: [Group] {
        let text = search.trimmingCharacters(in: .whitespaces)
        var groups: [String: Group] = [:]
        var sizes: [String: Int] = [:]
        for plugin in found {
            let maker = PluginScanner.makerName(plugin.maker)
            let id = byType ? plugin.type : plugin.maker
            let item = Item(id: PluginScanner.key(plugin.menuPath), name: plugin.name, maker: maker, type: plugin.type)
            sizes[id, default: 0] += 1
            guard text.isEmpty || item.matches(text) else { continue }
            groups[id, default: Group(id: id, title: byType ? plugin.type : maker, items: [])].items.append(item)
        }
        return groups.values.sorted { a, b in
            if (a.id == PluginType.other) != (b.id == PluginType.other) { return b.id == PluginType.other }
            let (first, second) = (sizes[a.id] ?? 0, sizes[b.id] ?? 0)
            return first == second ? a.title.localizedStandardCompare(b.title) == .orderedAscending : first > second
        }
    }

    var body: some View {
        let shown = self.shown
        let shownKeys = shown.flatMap { $0.items.map(\.id) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose Plug-ins").font(.title2.weight(.bold))
            Text("Tick the plug-ins you want pads for. Make Pads clears all your pages first, except SENDS.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Picker("Plug-ins", selection: preset) {
                    Text("All").tag(Preset?.some(.all))
                    Text("Most Used").tag(Preset?.some(.used))
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .disabled(used.isEmpty)
                Text(used.isEmpty ? "No used plug-ins found in the sessions on this Mac."
                                  : "Most Used ticks the \(used.count) plug-ins from your sessions of the last \(SessionFiles.months) months.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Picker("Color code by", selection: $layout) {
                    ForEach(ScanLayout.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Text(layout.explanation).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                TextField("Search plug-ins, manufacturers or types", text: $search)
                    .textFieldStyle(.roundedBorder)
                Button("Tick All") { ticked.formUnion(shownKeys) }
                Button("Untick All") { ticked.subtract(shownKeys) }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(shown) { group in section(group) }
                    if shown.isEmpty {
                        Text("Nothing matches “\(search)”.").foregroundStyle(.secondary).padding(.top, 20)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            HStack {
                Text("\(ticked.count) of \(found.count) ticked" + (clearing.all > 0 ? " · replaces your \(clearing.all) pads" : "")
                     + (clearing.own > 0 ? ", \(clearing.own) made by you" : ""))
                    .foregroundStyle(clearing.own > 0 ? Color.orange : Color.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Make Pads") {
                    state.applyScan(found: found, ticked: ticked, layout: layout, mostUsed: mostUsed)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(ticked.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 760, height: 620)
    }

    private func section(_ group: Group) -> some View {
        let keys = group.items.map(\.id)
        let count = keys.filter(ticked.contains).count
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(
                get: { count == keys.count },
                set: { on in if on { ticked.formUnion(keys) } else { ticked.subtract(keys) } })) {
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(((byType ? PluginType.colours[group.id] : colours[group.id]) ?? RGB(r: 98, g: 102, b: 112)).color)
                        .frame(width: 14, height: 14)
                    Text(group.title).font(.headline)
                    Text("\(count) of \(keys.count)").font(.callout).foregroundStyle(.secondary)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .leading), count: 3),
                      alignment: .leading, spacing: 5) {
                ForEach(group.items) { item in
                    Toggle(isOn: Binding(
                        get: { ticked.contains(item.id) },
                        set: { on in if on { ticked.insert(item.id) } else { ticked.remove(item.id) } })) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                    }
                    .help("\(item.name) — \(item.maker), \(item.type)")
                }
            }
            .padding(.leading, 20)
        }
        .toggleStyle(.checkbox)
    }
}
