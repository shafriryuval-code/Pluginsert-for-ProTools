import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct EditTarget: Identifiable {
    let page: Int
    let index: Int
    var id: Int { page * AppConfig.padsPerPage + index }
}

struct RenameTarget: Identifiable {
    let page: Int
    var id: Int { page }
}

extension RGB {
    var color: Color { Color(red: Double(r) / 127, green: Double(g) / 127, blue: Double(b) / 127) }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        self.init(r: Int((ns.redComponent * 127).rounded()),
                  g: Int((ns.greenComponent * 127).rounded()),
                  b: Int((ns.blueComponent * 127).rounded()))
    }
}

extension LogEntry.Level {
    var symbol: String {
        switch self {
        case .info: return "info.circle"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    var tint: Color {
        switch self {
        case .info: return .secondary
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}

/// Accent used for the chosen insert slot, matching the iPad page.
let slotAccent = Color(red: 1.0, green: 0.69, blue: 0.13)

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var editing: EditTarget?
    @State private var renaming: RenameTarget?

    var body: some View {
        VStack(spacing: 0) {
                StatusBanner()
                HeaderView(renaming: $renaming)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                if state.isSendsPage {
                    SendsToolsBar()
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                }
                HStack(alignment: .top, spacing: 14) {
                    PadGridView(editing: $editing)
                    SlotColumn()
                }
                .frame(maxHeight: .infinity)
                .layoutPriority(1)
                .padding(.horizontal, 20)
                Text("Select tracks in Pro Tools, then click a pad to put its plug-in (or send) in the first free slot. Choose a slot first to put it there instead. Right-click a pad to edit it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                Divider()
                LogView()
                    .frame(height: 120)
        }
        .frame(minWidth: 680)
        .fontDesign(.rounded)
        .sheet(item: $editing) { target in
            SlotEditorView(target: target).environmentObject(state)
        }
        .sheet(item: $renaming) { target in
            RenamePageView(target: target).environmentObject(state)
        }
        .sheet(isPresented: $state.editingAllPads) {
            AllPadsView().environmentObject(state)
        }
        .sheet(isPresented: $state.askingAuxName) {
            AuxNameView().environmentObject(state)
        }
        .sheet(isPresented: Binding(get: { state.auxChoices != nil }, set: { if !$0 { state.auxChoices = nil } })) {
            SendsPickerView(choices: state.auxChoices ?? []).environmentObject(state)
        }
    }
}

// MARK: Header

struct HeaderView: View {
    @EnvironmentObject var state: AppState
    @Binding var renaming: RenameTarget?
    @State private var showingIPad = false

    var body: some View {
        HStack(spacing: 14) {
            (Text("Plug").foregroundColor(.primary) + Text("insert").foregroundColor(slotAccent))
                .font(.system(size: 30, weight: .heavy, design: .rounded))

            Spacer(minLength: 12)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(state.config.pages.indices, id: \.self) { index in
                        PageTab(index: index, renaming: $renaming)
                    }
                }
                .padding(4)
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12)))
            .frame(maxWidth: 520)
            .fixedSize(horizontal: false, vertical: true)

            Button { state.askForAuxName() } label: {
                Label("New Aux", systemImage: "arrow.triangle.merge")
            }
            .help("Create a stereo aux track and route the selected tracks' outputs to it (⇧⌘A)")

            Button { showingIPad.toggle() } label: { Label("iPad", systemImage: "ipad.landscape") }
                .help("Show the QR code for the iPad")
                .popover(isPresented: $showingIPad, arrowEdge: .bottom) { IPadPopover().environmentObject(state) }

            Button { state.addPage() } label: { Image(systemName: "plus") }
                .help("Add a page")
            Button { state.removeCurrentPage() } label: { Image(systemName: "minus") }
                .help("Remove this page")
                .disabled(state.config.pages.count < 2)
        }
    }
}

struct PageTab: View {
    @EnvironmentObject var state: AppState
    let index: Int
    @Binding var renaming: RenameTarget?

    var body: some View {
        let selected = state.page == index
        Text(state.pageName(index))
            .font(.system(size: 16, weight: .bold, design: .rounded))
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color(nsColor: .controlBackgroundColor) : .clear))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { renaming = RenameTarget(page: index) }
            .onTapGesture { state.page = index }
            .contextMenu {
                Button("Rename…") { renaming = RenameTarget(page: index) }
                Button("Clear Page…") { state.clearPage(index) }
            }
            .help("Double-click to rename")
    }
}

struct RenamePageView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let target: RenameTarget
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename page").font(.headline)
            TextField("Page name", text: $name, prompt: Text("e.g. Vocals, Drums, Mix bus"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .fontDesign(.rounded)
        .onAppear {
            let names = state.config.pageNames
            name = target.page < names.count ? names[target.page] : ""
        }
    }

    private func save() {
        state.renamePage(target.page, to: name)
        dismiss()
    }
}

// MARK: Pads and slots

/// The 8×8 pads, sized to fill all the space the window gives them.
struct PadGridView: View {
    @EnvironmentObject var state: AppState
    @Binding var editing: EditTarget?

    private let spacing: CGFloat = 10
    private let aspect: CGFloat = 1.3   // width ÷ height

    var body: some View {
        GeometryReader { geo in
            let byWidth = (geo.size.width - spacing * 7) / 8
            let byHeight = (geo.size.height - spacing * 7) / 8 * aspect
            let width = max(60, min(byWidth, byHeight))
            let height = width / aspect
            // One text size for every pad, like the iPad: it scales with the pads, never per name.
            let fontSize = min(22, max(12, width * 0.12))
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(0..<8, id: \.self) { row in
                    HStack(spacing: spacing) {
                        ForEach(0..<8, id: \.self) { col in
                            PadCell(index: row * 8 + col, fontSize: fontSize, editing: $editing)
                                .frame(width: width, height: height)
                        }
                    }
                }
            }
        }
        .frame(minWidth: 8 * 60 + 7 * spacing, minHeight: 8 * (60 / aspect) + 7 * spacing)
    }
}

struct PadCell: View {
    @EnvironmentObject var state: AppState
    let index: Int
    let fontSize: CGFloat
    @Binding var editing: EditTarget?
    @State private var dropTargeted = false

    var body: some View {
        let plugin = state.slot(page: state.page, index: index)
        // A tap gesture rather than a Button: on macOS a Button keeps the mouse to itself,
        // so a pad dragged from it would never start moving.
        ZStack {
                if let plugin {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(LinearGradient(colors: [plugin.color.color, plugin.color.color.opacity(0.8)],
                                             startPoint: .top, endPoint: .bottom))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
                } else {
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                if let plugin, plugin.padKind == .send, state.busyPad != index {
                    Text("SEND")
                        .font(.system(size: max(9, fontSize * 0.55), weight: .heavy, design: .rounded))
                        .foregroundStyle((plugin.color.isLight ? Color.black : Color.white).opacity(0.75))
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                if state.busyPad == index {
                    ProgressView().controlSize(.small)
                } else {
                    Text(plugin?.name ?? "")
                        .font(.system(size: fontSize, weight: .heavy, design: .rounded))
                        .lineSpacing(0)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .foregroundStyle(plugin.map { $0.color.isLight ? Color.black : Color.white } ?? Color.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                }
            }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            if let plugin {
                state.insert(plugin, padIndex: index)
            } else {
                editing = EditTarget(page: state.page, index: index)
            }
        }
        // Drag a pad onto another spot to reorder: onto a pad they swap, onto an empty spot it moves.
        .modifier(PadDragSource(index: index, enabled: plugin != nil))
        .onDrop(of: [UTType.plainText], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let text = object as? String, text.hasPrefix(PadDragSource.prefix),
                      let from = Int(text.dropFirst(PadDragSource.prefix.count)) else { return }
                DispatchQueue.main.async { state.movePad(from: from, to: index) }
            }
            return true
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(slotAccent, lineWidth: 3)
                .opacity(dropTargeted ? 1 : 0)
                .allowsHitTesting(false)
        )
        .help(plugin.map { "\($0.name)\nClick to insert · drag to move · right-click to edit" } ?? "Empty — click to assign a plug-in, or drop a pad here")
        .contextMenu {
            if let plugin {
                Button("Insert") { state.insert(plugin, padIndex: index) }
                Button("Edit…") { editing = EditTarget(page: state.page, index: index) }
                Divider()
                Button("Clear Pad", role: .destructive) { state.setSlot(nil, page: state.page, index: index) }
            } else {
                Button("Assign Plug-in…") { editing = EditTarget(page: state.page, index: index) }
            }
        }
    }
}

/// Makes a filled pad draggable (empty spots aren't).
struct PadDragSource: ViewModifier {
    static let prefix = "pluginsert-pad:"
    let index: Int
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag { NSItemProvider(object: (Self.prefix + String(index)) as NSString) }
        } else {
            content
        }
    }
}

/// Insert slots A–J. Choosing one sends the next plug-in there; otherwise the first free slot is used.
struct SlotColumn: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 6) {
            Text("SLOT")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.secondary)
            ForEach(0..<AppConfig.insertCount, id: \.self) { i in
                let on = state.pendingSlot == i
                let letter = InsertSlot.letter(i)
                let tip: String = on ? "The next plug-in goes into insert \(letter). Click again to cancel."
                                     : "Put the next plug-in into insert \(letter)"
                Button { state.toggleSlot(i) } label: {
                    Text(InsertSlot.letter(i))
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(on ? Color.black : Color.primary)
                        .frame(width: 54, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(on ? slotAccent : Color.secondary.opacity(0.14)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tip)
            }
        }
    }
}

// MARK: Sidebar

/// Shown above everything only when something needs fixing.
struct StatusBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if !state.axTrusted || !state.proToolsRunning {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(!state.axTrusted
                     ? "Pluginsert needs Accessibility permission to control Pro Tools."
                     : "Pro Tools isn't running.")
                    .font(.callout.weight(.semibold))
                Spacer()
                if !state.axTrusted {
                    Button("Grant…") { state.requestAccessibility() }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.15))
        }
    }
}

/// QR code and address for opening Pluginsert on the iPad.
struct IPadPopover: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Open on the iPad").font(.headline)
            if let error = state.remoteError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let url = state.remoteURL {
                if let qr = WebRemote.qrCode(for: url) {
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 180, height: 180)
                }
                Text("Make it an app: open the link in Safari on the iPad, then Share › Add to Home Screen. After that, just tap the Pluginsert icon — it remembers the Mac's addresses and reconnects by itself. The dot next to the logo is green when it's connected.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Scan with the iPad camera, or type into Safari:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(url)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                if let host = WebRemote.localHostName() {
                    let alt = "http://\(host):\(state.config.remotePort)/?t=\(state.config.remoteToken)"
                    Text("If that doesn't open, try this in Safari on the iPad:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(alt)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Button("Test on this Mac") {
                    if let link = URL(string: url) { NSWorkspace.shared.open(link) }
                }
                .help("Opens the iPad page in the Mac's browser to check Pluginsert is serving it")
                Text("If it works here but not on the iPad: both must be on the same Wi-Fi, and in System Settings › Network › Firewall › Options, Pluginsert must be set to Allow incoming connections (remove old Pluginsert entries). Also allow Pluginsert under Privacy & Security › Local Network.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Connect the Mac to Wi-Fi or Ethernet to use the iPad.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 300)
        .fontDesign(.rounded)
    }
}

struct StatusRow: View {
    let ok: Bool
    let text: String

    var body: some View {
        Label {
            Text(text).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? Color.green : Color.orange)
        }
        .font(.callout)
    }
}

// MARK: Pad editor

struct SlotEditorView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let target: EditTarget

    @State private var name = ""
    @State private var path = ""
    @State private var kind: PadKind = .plugin
    @State private var color = Color(red: 0, green: 0.55, blue: 1)

    private var existing: PluginSlot? { state.slot(page: target.page, index: target.index) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(state.pageName(target.page)) — row \(target.index / 8 + 1), pad \(target.index % 8 + 1)")
                .font(.headline)

            Picker("Pad type", selection: $kind) {
                Text("Plug-in insert").tag(PadKind.plugin)
                Text("Send").tag(PadKind.send)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Form {
                TextField(kind == .send ? "Bus name" : "Plug-in name", text: $name,
                          prompt: Text(kind == .send ? "Reverb" : "UAD UA 1176 Rev A"))
                TextField("Menu path", text: $path,
                          prompt: Text(kind == .send ? "optional, e.g. bus > Reverb" : "optional, e.g. plugin > Dynamics > BF-76"))
                ColorPicker("Pad colour", selection: $color, supportsOpacity: false)
            }

            Text(kind == .send
                 ? "Type the bus name as it appears in the Pro Tools send menu. The send goes into the first free send of the selected tracks (or the slot you chose)."
                 : "Type the plug-in's name as it appears in the Pro Tools insert menu, without “(mono)”. Pluginsert finds it in the menu. A menu path, with items separated by “>”, is only needed if two plug-ins have similar names.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if existing != nil {
                    Button("Clear Pad", role: .destructive) {
                        state.setSlot(nil, page: target.page, index: target.index)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    state.setSlot(draft, page: target.page, index: target.index)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.pathComponents.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .fontDesign(.rounded)
        .onAppear {
            guard let existing else { return }
            name = existing.name
            kind = existing.padKind
            path = existing.menuPath == existing.name ? "" : existing.menuPath
            color = existing.color.color
        }
    }

    private var draft: PluginSlot {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let trimmedPath = path.trimmingCharacters(in: .whitespaces)
        let menuPath = trimmedPath.isEmpty ? trimmedName : trimmedPath
        let lastComponent = menuPath.split(separator: ">").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return PluginSlot(id: existing?.id ?? UUID(),
                          name: trimmedName.isEmpty ? lastComponent : trimmedName,
                          kind: kind == .plugin ? nil : kind,
                          menuPath: menuPath,
                          color: RGB(color))
    }
}

// MARK: Log

struct LogView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollViewReader { proxy in
            List(state.logEntries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: entry.level.symbol).foregroundStyle(entry.level.tint)
                    Text(entry.date, format: .dateTime.hour().minute().second())
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(entry.message).textSelection(.enabled)
                }
                .font(.callout)
                .id(entry.id)
            }
            .onChange(of: state.logEntries.count) { _ in
                if let last = state.logEntries.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }
}

/// Asks for the new aux track's name.
struct AuxNameView: View {
    @EnvironmentObject var state: AppState
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Stereo Aux").font(.title3.weight(.bold))
            Text("Creates a stereo aux track and routes the outputs of the tracks selected in Pro Tools to it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Aux name, e.g. DRUMS", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(create)
            HStack {
                Spacer()
                Button("Cancel") { state.askingAuxName = false }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .fontDesign(.rounded)
        .onAppear { focused = true }
    }

    private func create() {
        state.askingAuxName = false
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        state.createAuxFromSelection(name: trimmed.isEmpty ? nil : trimmed)
    }
}

/// Pick which aux tracks become pads on the SENDS page.
struct SendsPickerView: View {
    @EnvironmentObject var state: AppState
    @State var choices: [AppState.AuxChoice]

    var body: some View {
        let coloursKnown = choices.contains { $0.isPurple != nil }
        VStack(alignment: .leading, spacing: 12) {
            Text("Make SENDS Page").font(.title3.weight(.bold))
            Text(coloursKnown
                 ? "The purple aux tracks are ticked. Change the ticks if needed."
                 : "Track colours can't be seen here, so all aux tracks are ticked — untick the ones that aren't purple.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach($choices) { $choice in
                        Toggle(isOn: $choice.include) {
                            HStack(spacing: 8) {
                                if choice.isPurple == true {
                                    Circle().fill(Color(red: 0.44, green: 0.14, blue: 0.63)).frame(width: 10, height: 10)
                                }
                                Text(choice.track).font(.body.weight(.semibold))
                                Text(choice.input).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 320)
            HStack {
                Button("All") { for i in choices.indices { choices[i].include = true } }
                Button("None") { for i in choices.indices { choices[i].include = false } }
                Spacer()
                Button("Cancel") { state.auxChoices = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Make Page") { state.makeSendsPage(from: choices) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .fontDesign(.rounded)
    }
}

/// Edit every pad on every page at once: rename, change menu paths, and set colour,
/// kind or clear for all ticked pads together.
struct AllPadsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<UUID>()
    @State private var filter = ""
    @State private var colour = Color(red: 0.44, green: 0.14, blue: 0.63)
    @State private var find = ""
    @State private var replace = ""

    private struct Row: Identifiable {
        let padID: UUID
        let page: Int
        let index: Int
        var id: String { "\(page)-\(index)" }
    }

    private var rows: [Row] {
        var out: [Row] = []
        let needle = filter.trimmingCharacters(in: .whitespaces).lowercased()
        for p in state.config.pages.indices {
            for i in state.config.pages[p].indices {
                guard let pad = state.config.pages[p][i] else { continue }
                if !needle.isEmpty && !pad.name.lowercased().contains(needle) && !pad.menuPath.lowercased().contains(needle)
                    && !state.pageName(p).lowercased().contains(needle) { continue }
                out.append(Row(padID: pad.id, page: p, index: i))
            }
        }
        return out
    }

    private func binding(_ row: Row) -> Binding<PluginSlot>? {
        guard state.config.pages.indices.contains(row.page),
              state.config.pages[row.page].indices.contains(row.index),
              state.config.pages[row.page][row.index]?.id == row.padID else { return nil }
        return Binding(
            get: { state.config.pages[row.page][row.index] ?? PluginSlot(name: "", menuPath: "", color: RGB(r: 60, g: 60, b: 60)) },
            set: { state.config.pages[row.page][row.index] = $0 })
    }

    /// Applies `change` to every ticked pad.
    private func forSelected(_ change: (inout PluginSlot?) -> Void) {
        for p in state.config.pages.indices {
            for i in state.config.pages[p].indices where state.config.pages[p][i].map({ selection.contains($0.id) }) == true {
                change(&state.config.pages[p][i])
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Edit All Pads").font(.title3.weight(.bold))
                Spacer()
                TextField("Filter by name, path or page", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }

            // Bulk actions for the ticked pads.
            HStack(spacing: 10) {
                Text("\(selection.count) ticked").foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                Button("Tick All") { selection = Set(rows.map(\.padID)) }
                Button("None") { selection.removeAll() }
                Divider().frame(height: 18)
                ColorPicker("", selection: $colour, supportsOpacity: false).labelsHidden()
                Button("Set Colour") { let c = RGB(colour); forSelected { $0?.color = c } }
                Button("Make Plug-in") { forSelected { $0?.kind = .plugin } }
                Button("Make Send") { forSelected { $0?.kind = .send } }
                Button("Clear", role: .destructive) { forSelected { $0 = nil }; selection.removeAll() }
            }
            .disabled(rows.isEmpty)
            HStack(spacing: 8) {
                TextField("Find", text: $find).textFieldStyle(.roundedBorder).frame(width: 160)
                TextField("Replace with", text: $replace).textFieldStyle(.roundedBorder).frame(width: 160)
                Button("Replace in Ticked Names & Paths") {
                    guard !find.isEmpty else { return }
                    forSelected { pad in
                        guard var edited = pad else { return }
                        edited.name = edited.name.replacingOccurrences(of: find, with: replace, options: .caseInsensitive)
                        edited.menuPath = edited.menuPath.replacingOccurrences(of: find, with: replace, options: .caseInsensitive)
                        pad = edited
                    }
                }
                .disabled(find.isEmpty || selection.isEmpty)
            }

            // Header
            HStack(spacing: 8) {
                Text("").frame(width: 20)
                Text("Page").frame(width: 110, alignment: .leading)
                Text("Pad").frame(width: 34, alignment: .leading)
                Text("Name").frame(width: 190, alignment: .leading)
                Text("Menu path").frame(maxWidth: .infinity, alignment: .leading)
                Text("Kind").frame(width: 90, alignment: .leading)
                Text("Colour").frame(width: 44, alignment: .leading)
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(rows) { row in
                        if let pad = binding(row) {
                            HStack(spacing: 8) {
                                Toggle("", isOn: Binding(
                                    get: { selection.contains(row.padID) },
                                    set: { if $0 { selection.insert(row.padID) } else { selection.remove(row.padID) } }))
                                    .labelsHidden()
                                    .frame(width: 20)
                                Text(state.pageName(row.page)).lineLimit(1).frame(width: 110, alignment: .leading)
                                Text("\(row.index / 8 + 1)·\(row.index % 8 + 1)").foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .leading)
                                TextField("Name", text: pad.name).textFieldStyle(.roundedBorder).frame(width: 190)
                                TextField("Menu path", text: pad.menuPath).textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: .infinity)
                                Picker("", selection: Binding(get: { pad.wrappedValue.padKind },
                                                              set: { pad.wrappedValue.kind = $0 })) {
                                    Text("Plug-in").tag(PadKind.plugin)
                                    Text("Send").tag(PadKind.send)
                                }
                                .labelsHidden()
                                .frame(width: 90)
                                ColorPicker("", selection: Binding(get: { pad.wrappedValue.color.color },
                                                                   set: { pad.wrappedValue.color = RGB($0) }),
                                            supportsOpacity: false)
                                    .labelsHidden()
                                    .frame(width: 44)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 320)

            HStack {
                Text("Changes apply straight away.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 900, minHeight: 560)
        .fontDesign(.rounded)
    }
}

/// Pad at the top of the SENDS page: adds the aux tracks selected in Pro Tools as send pads.
struct SendsToolsBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 10) {
            Button { state.createSendsPage() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus.circle.fill").font(.system(size: 22, weight: .bold))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add Aux Tracks").font(.system(size: 17, weight: .heavy, design: .rounded))
                        Text("Pick from all the session's aux tracks").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(RoundedRectangle(cornerRadius: 14).fill(slotAccent.opacity(0.22)))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(slotAccent, lineWidth: 1.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .help("Lists the session's aux tracks; the ticked ones become this page's send pads (⇧⌘E)")
        }
    }
}
