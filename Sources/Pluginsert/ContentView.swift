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
var slotAccent: Color { Look.purple ? Color(red: 0xad / 255, green: 0x80 / 255, blue: 1) : Color(red: 0x2f / 255, green: 0xd9 / 255, blue: 0xc4 / 255) }

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var editing: EditTarget?
    @State private var renaming: RenameTarget?

    @State private var showingLog = false

    var body: some View {
        let _ = Look.purple = state.config.purpleLook
        VStack(spacing: 0) {
            StatusBanner()
            VStack(alignment: .leading, spacing: 10) {
                HeaderView()
                TypeButtons()
                PageTabsBar(renaming: $renaming)
                Group {
                    if let finding = state.finding {
                        ZStack {
                        FilteredPads(pads: finding.hits.map(\.pad), noPad: Set(finding.hits.filter { !$0.onPage }.map { QuickFind.id(of: $0.pad) }),
                                     chosen: state.findChoice, nothing: "No plug-in called “\(finding.name)”") { state.insertFound($0, slot: finding.slot) }
                            .opacity(state.foundDrag == nil ? 1 : 0)   // stays: the drag starts from it
                            if state.foundDrag != nil { pads }
                        }
                    } else {
                        pads
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .layoutPriority(1)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            StatusLine(showingLog: $showingLog)
            if showingLog { LogView().frame(height: 120) }
        }
        .id(state.config.purpleLook)   // draws everything again in the other colour
        .background(Look.background)
        .background(WindowSetup(keepOnTop: state.keepOnTop))
        .fontDesign(.rounded)
        .preferredColorScheme(.dark)
        .sheet(item: $editing) { target in
            SlotEditorView(target: target).environmentObject(state).preferredColorScheme(.dark)
        }
        .sheet(item: $renaming) { target in
            RenamePageView(target: target).environmentObject(state).preferredColorScheme(.dark)
        }
        .sheet(isPresented: $state.editingAllPads) {
            AllPadsView().environmentObject(state).preferredColorScheme(.dark)
        }
        .sheet(isPresented: Binding(get: { state.scanChoices != nil }, set: { if !$0 { state.scanChoices = nil } })) {
            ScanPickerView(found: state.scanChoices ?? [], used: state.usedPlugins, clearing: state.scanClears, layout: state.config.scanLayout,
                           mostUsed: state.config.scanMostUsed).environmentObject(state).preferredColorScheme(.dark)
        }
        .sheet(isPresented: $state.askingAuxName) {
            AuxNameView().environmentObject(state).preferredColorScheme(.dark)
        }
        .sheet(isPresented: Binding(get: { state.auxChoices != nil }, set: { if !$0 { state.auxChoices = nil } })) {
            SendsPickerView(choices: state.auxChoices ?? []).environmentObject(state).preferredColorScheme(.dark)
        }
    }

    @ViewBuilder private var pads: some View {
        if case .type(let type) = state.shown { TypePads(type: type, editing: $editing) } else { PadGridView(editing: $editing) }
    }
}

// MARK: Look

enum Look {
    /// AppConfig.purpleLook, set by ContentView before its parts are drawn. The purple of Pro Tools' own icon; `slotAccent` is a lighter one that can be read on dark.
    static var purple = false
    static var fill: Color { purple ? Color(cgColor: Logo.purple) : slotAccent }
    static var onFill: Color { purple ? .white : .black.opacity(0.85) }
    static let background = Color(red: 0x1b / 255, green: 0x1c / 255, blue: 0x20 / 255)
    static let raised = Color(red: 0x29 / 255, green: 0x2b / 255, blue: 0x31 / 255)
    static let hover = Color(red: 0x36 / 255, green: 0x39 / 255, blue: 0x41 / 255)
    static let line = Color(red: 0x33 / 255, green: 0x36 / 255, blue: 0x3d / 255)
    static let text = Color(red: 0xec / 255, green: 0xec / 255, blue: 0xee / 255)
    static let dim = Color(red: 0xa6 / 255, green: 0xaa / 255, blue: 0xb3 / 255)
    static let question = Color(red: 0x3a / 255, green: 0x2f / 255, blue: 0x17 / 255)
    static let radius: CGFloat = 9
}

/// The window's buttons: dark grey, turquoise or purple when chosen.
struct BarButtonStyle: ButtonStyle {
    var on = false
    var height: CGFloat = 30
    var padding: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: BarButtonStyle
        let configuration: ButtonStyle.Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(style.on ? Look.onFill : Look.text)
                .lineLimit(1)
                .padding(.horizontal, style.padding)
                .frame(height: style.height)
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(style.on ? Look.fill : hovering && enabled || configuration.isPressed ? Look.hover : Look.raised))
                .contentShape(Rectangle())
                .opacity(enabled ? configuration.isPressed ? 0.8 : 1 : 0.4)
                .onHover { hovering = $0 }
        }
    }
}

/// Keeps hold of the window, dark up to its top edge, and puts it above other apps if wanted.
struct WindowSetup: NSViewRepresentable {
    let keepOnTop: Bool

    final class Finder: NSView {
        var keepOnTop = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        func apply() {
            guard let window else { return }
            AppState.window = window
            window.titlebarAppearsTransparent = true
            window.backgroundColor = NSColor(Look.background)
            let level: NSWindow.Level = keepOnTop ? .floating : .normal
            if window.level != level { window.level = level }
        }
    }

    func makeNSView(context: Context) -> Finder { Finder() }

    func updateNSView(_ view: Finder, context: Context) {
        view.keepOnTop = keepOnTop
        view.apply()
    }
}

// MARK: Header

/// Logo, find field (30% of the window), the two scans, slots and Undo.
struct HeaderView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        GeometryReader { geo in row(geo.size.width) }.frame(height: 53)
    }

    private func row(_ width: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: 8) {   // the INSERT label stands above the slots
            LogoView().fixedSize()
                .padding(.trailing, 6)
                .frame(height: 38)
            // Smaller in a small window, where the slots and buttons need the room.
            findField.frame(width: max(100, min(width * 0.3, width - 774)))
            Group {
                Button("Scan Plug-ins") { state.scanPlugins() }
                    .help("Choose which installed plug-ins get a pad")
                    .disabled(state.scanning)
                Button("Scan Sends") { state.createSendsPage(showProblems: true) }
                    .help("Fill the SENDS page from the session's aux tracks (⇧⌘E)")
            }
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .buttonStyle(BarButtonStyle(height: 36, padding: 10))
            .fixedSize()
            Spacer(minLength: 0)
            SlotRow()
            Button { state.undo() } label: {
                Label("Undo", systemImage: "arrow.uturn.backward").font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .buttonStyle(BarButtonStyle(height: 36))
            .fixedSize()
            .disabled(state.undoText == nil)
            .help(state.undoText ?? "Nothing to undo yet: takes out the last plug-in inserted, or a page just added")
        }
    }

    private var findField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Look.dim)
            FindField(text: $state.findText, focus: state.focusFind, prompt: "Search",
                      choosing: { state.finding?.hits.isEmpty == false },
                      move: state.moveFindChoice, insert: state.insertFound, escape: state.escapeFind)
            if !state.findText.isEmpty {
                Button { state.findText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Look.dim) }
                    .buttonStyle(.plain)
                    .help("Clear (Esc)")
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: Look.radius).fill(Look.raised))
        .overlay(RoundedRectangle(cornerRadius: Look.radius).strokeBorder(state.findText.isEmpty ? Look.line : slotAccent, lineWidth: 1))
        .help("Type a name or maker. Arrow keys choose, Return inserts, Esc clears. \(AppState.shortcutText) brings you here from Pro Tools.")
    }
}

/// Insert slots A–J. Choosing one sends the next plug-in there; otherwise the first free slot is used.
struct SlotRow: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        // A slot typed in the find field or asked about counts as chosen.
        let typed = state.replaceQuestion?.slot ?? state.finding?.slot
        VStack(spacing: 3) {
            Text("INSERT").font(.system(size: 11, weight: .semibold, design: .rounded)).kerning(1.5)
                .foregroundStyle(Look.dim).frame(height: 13)
            HStack(spacing: 4) { ForEach(0..<AppConfig.insertCount, id: \.self) { i in
                let on = (typed ?? state.pendingSlot) == i
                let letter = InsertSlot.letter(i)
                Button { state.toggleSlot(i) } label: {
                    Text(letter)
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .frame(minWidth: 24, maxWidth: 36)
                }
                .buttonStyle(BarButtonStyle(on: on, height: 36, padding: 0))
                .help(on ? "The next plug-in goes into insert \(letter). Click again to cancel."
                         : "Put the next plug-in into insert \(letter)")
            } }
        }
        .frame(maxWidth: 396)
    }
}

/// The plug-in pads are shown by type: one click per type.
struct TypeButtons: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(state.padTypes, id: \.self) { type in
                    let on = state.shown == .type(type) && (state.finding == nil || state.foundDrag != nil)
                    Button { state.show(.type(type)) } label: {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(on ? Look.purple ? .white : Color.black.opacity(0.6) : PluginType.colours[type]?.color ?? Look.dim)
                                .frame(width: 9, height: 9)
                            Text(type).font(.system(size: 12, weight: .medium, design: .rounded))
                        }
                    }
                    .buttonStyle(BarButtonStyle(on: on, height: 27, padding: 10))
                    .help("Show your \(type) pads")
                    .modifier(FoundDropTarget { state.showing = .type(type) } drop: { state.dropFound(on: .type(type), page: 0, at: nil) })
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The page tabs, with the window's other buttons. Scrolls to the page being shown.
struct PageTabsBar: View {
    @EnvironmentObject var state: AppState
    @Binding var renaming: RenameTarget?
    @State private var showingIPad = false

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(state.config.pages.indices.filter { !state.config.isPluginPage($0) }, id: \.self) { index in
                            PageTab(index: index, renaming: $renaming).id(index)
                        }
                    }
                }
                .onChange(of: state.page) { page in
                    // After a scan the new tabs aren't laid out yet at this moment.
                    DispatchQueue.main.async { withAnimation { proxy.scrollTo(page, anchor: .center) } }
                }
            }
            buttons.fixedSize()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            Button("New Aux") { state.askForAuxName() }
                .help("Create a stereo aux track and route the selected tracks' outputs to it (⇧⌘A)")
            Button("iPad") { showingIPad.toggle() }
                .help("Show the QR code for the iPad")
                .popover(isPresented: $showingIPad, arrowEdge: .bottom) {
                    IPadPopover().environmentObject(state).preferredColorScheme(.dark)
                }
            Button { state.keepOnTop.toggle() } label: { Text("Keep on top") }
                .buttonStyle(BarButtonStyle(on: state.keepOnTop))
                .help(state.keepOnTop ? "The window stays above Pro Tools. Click to stop." : "Keep this window above Pro Tools")
            Button { state.addPage() } label: { Image(systemName: "plus") }
                .help("Add a page")
            Button { state.removeCurrentPage() } label: { Image(systemName: "minus") }
                .help("Remove this page")
                .disabled(state.config.pages.count < 2 || state.shown != .page || state.finding != nil)
        }
        .font(.system(size: 12, weight: .medium, design: .rounded))
        .buttonStyle(BarButtonStyle())
    }
}

struct TabLabel: View {
    let name: String
    let selected: Bool

    var body: some View {
        // Pages shared by several manufacturers have long names: two smaller lines.
        let long = name.count > 24
        Text(name)
            .font(.system(size: long ? 11 : 14, weight: .bold, design: .rounded))
            .foregroundStyle(selected ? Look.text : Look.dim)
            .lineLimit(long ? 2 : 1)
            .multilineTextAlignment(.center)
            .frame(width: long ? 160 : nil)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 34)
            .overlay(alignment: .bottom) { if selected { Rectangle().fill(slotAccent).frame(height: 3) } }
            .contentShape(Rectangle())
    }
}

struct PageTab: View {
    @EnvironmentObject var state: AppState
    let index: Int
    @Binding var renaming: RenameTarget?

    var body: some View {
        let selected = state.page == index && state.shown == .page && (state.finding == nil || state.foundDrag != nil)
        let sends = state.config.sendsPage == index
        HStack(spacing: 6) {
            tab(selected: selected, sends: sends)
            if sends && selected {
                Button { state.choosingSendColour = true } label: { Image(systemName: "paintpalette.fill") }
                    .buttonStyle(BarButtonStyle(height: 32, padding: 9))
                    .help("Choose the colour of the sends")
                    .accessibilityLabel("Sends colour")
            }
        }
        .popover(isPresented: Binding(get: { sends && state.choosingSendColour }, set: { state.choosingSendColour = $0 }), arrowEdge: .bottom) {
            SendsColourPicker().environmentObject(state).preferredColorScheme(.dark)
        }
    }

    @ViewBuilder private func label(selected: Bool, sends: Bool) -> some View {
        if sends { SendsTabLabel(name: state.pageName(index), selected: selected, colour: state.config.sendColour) }
        else { TabLabel(name: state.pageName(index), selected: selected) }
    }

    private func tab(selected: Bool, sends: Bool) -> some View {
        label(selected: selected, sends: sends)
            .onTapGesture(count: 2) { renaming = RenameTarget(page: index) }
            .onTapGesture { state.showPage(index) }
            .contextMenu {
                Button("Rename…") { renaming = RenameTarget(page: index) }
                if sends { Button("Sends Colour…") { state.choosingSendColour = true } }
                Button("Save Page…") { state.savePage(index) }
                Button("Load Page…") { state.loadPage(into: index) }
                Button("Clear Page…") { state.clearPage(index) }
            }
            .help("Double-click to rename")
            .modifier(FoundDropTarget { state.page = index; state.showing = .page } drop: { state.dropFound(on: .page, page: index, at: nil) })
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

/// Pad size and text size for the space there is: 8 across, 5 down.
struct PadSize {
    static let spacing: CGFloat = 8
    let width: CGFloat, height: CGFloat

    init(_ space: CGSize) {
        let columns = CGFloat(AppConfig.columns), rows = CGFloat(AppConfig.rows)
        width = max(60, (space.width - Self.spacing * (columns - 1)) / columns)
        height = max(22, (space.height - Self.spacing * (rows - 1)) / rows)
    }

    /// One text size for every pad, like the iPad: it scales with the pads, never per name.
    var font: CGFloat { min(20, max(11, min(width * 0.105, height * 0.24))) }
    var lines: Int { min(3, max(1, Int((height - 6) / (font * 1.2)))) }
}

/// The pads of a page, sized to fill all the space the window gives them.
struct PadGridView: View {
    @EnvironmentObject var state: AppState
    @Binding var editing: EditTarget?

    var body: some View {
        GeometryReader { geo in
            let size = PadSize(geo.size)
            VStack(alignment: .leading, spacing: PadSize.spacing) {
                ForEach(0..<AppConfig.rows, id: \.self) { row in
                    HStack(spacing: PadSize.spacing) {
                        ForEach(0..<AppConfig.columns, id: \.self) { col in
                            PadCell(page: state.page, index: row * AppConfig.columns + col, size: size, editing: $editing)
                                .frame(width: size.width, height: size.height)
                        }
                    }
                }
            }
        }
    }
}

/// The plug-in pads of one type. They can be dragged, pinned, starred, edited and deleted here.
struct TypePads: View {
    @EnvironmentObject var state: AppState
    let type: String
    @Binding var editing: EditTarget?

    var body: some View {
        GeometryReader { geo in
            let size = PadSize(geo.size)
            let spots = state.spots(ofType: type)
            if spots.isEmpty && state.foundDrag == nil {
                VStack(spacing: 14) {
                    Text("No plug-in pads yet").font(.system(size: 15, design: .rounded)).foregroundStyle(Look.dim)
                    Button("Scan Plug-ins") { state.scanPlugins() }.buttonStyle(BarButtonStyle(on: true, height: 36, padding: 16))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(size.width), spacing: PadSize.spacing), count: AppConfig.columns),
                              alignment: .leading, spacing: PadSize.spacing) {
                        ForEach(Array(spots.enumerated()), id: \.offset) { n, spot in
                            PadCell(page: spot.page, index: spot.index, inType: (type, n), size: size, editing: $editing)
                                .frame(height: size.height)
                        }
                        if state.foundDrag != nil {
                            // Somewhere to drop after the last pad.
                            ForEach(spots.count..<max(AppConfig.padsPerPage, spots.count + 1), id: \.self) { _ in
                                EmptyDropSpot(type: type, size: size).frame(height: size.height)
                            }
                        }
                    }
                }
                .id(type)   // a new type starts at the top
            }
        }
    }
}

/// An empty spot at the end of a type, while a search result is dragged.
struct EmptyDropSpot: View {
    @EnvironmentObject var state: AppState
    let type: String
    let size: PadSize
    @State private var over = false

    var body: some View {
        PadFace(plugin: nil, size: size)
            .contentShape(Rectangle())
            .onDrop(of: [UTType.plainText], isTargeted: $over) { _ in state.dropFound(on: .type(type), page: 0, at: nil) }
            .overlay(RoundedRectangle(cornerRadius: Look.radius).strokeBorder(slotAccent, lineWidth: 3).opacity(over ? 1 : 0).allowsHitTesting(false))
    }
}

/// Pads found by the search. Clicking inserts, dragging puts one on a pad;
/// there is no pinning or deleting here.
struct FilteredPads: View {
    @EnvironmentObject var state: AppState
    let pads: [PluginSlot]
    var noPad: Set<String> = []
    var chosen: Int? = nil
    let nothing: String
    let insert: (PluginSlot) -> Void

    var body: some View {
        GeometryReader { geo in
            let size = PadSize(geo.size)
            if pads.isEmpty {
                Text(nothing).font(.system(size: 15, design: .rounded)).foregroundStyle(Look.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(size.width), spacing: PadSize.spacing), count: AppConfig.columns),
                                  alignment: .leading, spacing: PadSize.spacing) {
                            ForEach(Array(pads.enumerated()), id: \.offset) { n, pad in
                                let id = QuickFind.id(of: pad)
                                PadFace(plugin: pad, size: size, busy: state.busyID == id, starred: state.config.isStarred(pad),
                                        note: noPad.contains(id) ? "No pad yet" : nil, pinned: false)
                                    .frame(height: size.height)
                                    .overlay(RoundedRectangle(cornerRadius: Look.radius)
                                        .strokeBorder(slotAccent, lineWidth: 3).opacity(chosen == n ? 1 : 0))
                                    .contentShape(Rectangle())
                                    .onTapGesture { insert(pad) }
                                    .onDrag {
                                        state.startFoundDrag(pad)
                                        return NSItemProvider(object: pad.name as NSString)
                                    }
                                    .help("\(pad.menuPath)\nClick to insert · drag to put it on a pad")
                                    .accessibilityElement(children: .combine)
                                    .accessibilityAddTraits(chosen == n ? [.isButton, .isSelected] : .isButton)
                                    .id(n)
                            }
                        }
                    }
                    .onChange(of: chosen) { n in if let n { proxy.scrollTo(n) } }
                }
            }
        }
    }
}

/// How a pad looks: dark grey with its colour as a stripe on the left. Nil is an empty spot.
struct PadFace: View {
    let plugin: PluginSlot?
    let size: PadSize
    var busy = false
    var starred = false
    var note: String? = nil
    var pinned = true
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Look.radius)
        ZStack(alignment: .leading) {
            if let plugin {
                shape.fill(hovering ? Look.hover : Look.raised)
                Rectangle().fill(plugin.color.color).frame(width: 6)
                VStack(alignment: .leading, spacing: 1) {
                    if plugin.padKind == .send && size.height >= 44 { small("SEND") }
                    Text(plugin.name)
                        .font(.system(size: size.font, weight: .bold, design: .rounded))
                        .lineSpacing(0)
                        .lineLimit(note == nil && plugin.padKind == .plugin ? size.lines : max(1, size.lines - 1))
                        .truncationMode(.tail)
                        .foregroundStyle(Look.text)
                    if let note, size.height >= 44 { small(note) }
                }
                .padding(.leading, 13)
                .padding(.trailing, 6)
                .opacity(busy ? 0.35 : 1)
                HStack(spacing: 3) {
                    if pinned && plugin.pinned == true { Image(systemName: "pin.fill") }
                    if starred { Image(systemName: "star.fill") }
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(slotAccent)
                .padding(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                if busy { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
            } else {
                shape.strokeBorder(Look.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                if hovering { Image(systemName: "plus").foregroundStyle(Look.dim).frame(maxWidth: .infinity) }
            }
        }
        .clipShape(shape)
        .onHover { hovering = $0 }
    }

    private func small(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(Look.dim).lineLimit(1)
    }
}

struct PadCell: View {
    @EnvironmentObject var state: AppState
    let page: Int
    let index: Int
    /// Shown in a type, as its nth pad.
    var inType: (type: String, n: Int)? = nil
    let size: PadSize
    @Binding var editing: EditTarget?
    @State private var dropTargeted = false
    /// The pad held down: shows its delete option.
    @State private var deleting: PluginSlot?

    var body: some View {
        let plugin = state.slot(page: page, index: index)
        let busy = inType == nil ? state.busyPad == index : plugin.map { state.busyID == QuickFind.id(of: $0) } ?? false
        // A tap gesture rather than a Button: on macOS a Button keeps the mouse to itself,
        // so a pad dragged from it would never start moving.
        PadFace(plugin: plugin, size: size, busy: busy, starred: plugin.map(state.config.isStarred) ?? false)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            // Letting go after a long press isn't a click.
            guard deleting == nil else { return }
            if let plugin {
                state.insert(plugin, padIndex: inType == nil ? index : nil, asking: true)
            } else {
                editing = EditTarget(page: page, index: index)
            }
        }
        .modifier(PadDeleteOption(plugin: plugin, deleting: $deleting))
        // Drag a pad onto another spot to put it there; pads in the way move to the right.
        .modifier(PadDragSource(index: inType?.n ?? index, enabled: plugin != nil))
        .onDrop(of: [UTType.plainText], isTargeted: $dropTargeted) { providers in
            if state.foundDrag != nil { return state.dropFound(on: inType.map { .type($0.type) } ?? .page, page: page, at: inType?.n ?? index) }
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let text = object as? String, text.hasPrefix(PadDragSource.prefix),
                      let from = Int(text.dropFirst(PadDragSource.prefix.count)) else { return }
                DispatchQueue.main.async {
                    if let inType { state.movePad(inType: inType.type, from: from, to: inType.n) } else { state.movePad(from: from, to: index) }
                }
            }
            return true
        }
        .overlay(
            RoundedRectangle(cornerRadius: Look.radius)
                .strokeBorder(slotAccent, lineWidth: 3)
                .opacity(dropTargeted ? 1 : 0)
                .allowsHitTesting(false)
        )
        .help(plugin.map { "\($0.name)\nClick to insert · drag to move · right-click to edit, pin or star · hold to delete" } ?? "Empty — click to assign a plug-in, or drop a pad here")
        .contextMenu {
            if let plugin {
                Button("Insert") { state.insert(plugin, padIndex: inType == nil ? index : nil, asking: true) }
                Button("Edit…") { editing = EditTarget(page: page, index: index) }
                Divider()
                if plugin.padKind == .plugin {
                    Button(plugin.pinned == true ? "Unpin" : "Pin to Top") { state.togglePin(plugin.id) }
                    Button(state.config.isStarred(plugin) ? "Remove Star" : "Star") { state.toggleStar(plugin.id) }
                    Divider()
                }
                Button("Clear Pad", role: .destructive) { state.setSlot(nil, page: page, index: index) }
            } else {
                Button("Assign Plug-in…") { editing = EditTarget(page: page, index: index) }
            }
        }
    }
}

/// Holding a filled pad down offers to delete it.
struct PadDeleteOption: ViewModifier {
    @EnvironmentObject var state: AppState
    let plugin: PluginSlot?
    @Binding var deleting: PluginSlot?

    func body(content: Content) -> some View {
        content
            .onLongPressGesture(minimumDuration: 0.6, maximumDistance: 5) { deleting = plugin }
            .popover(item: $deleting, arrowEdge: .bottom) { pad in
                VStack(spacing: 10) {
                    Text(pad.name).font(.headline)
                    Button(role: .destructive) {
                        state.deletePad(pad.id)
                        deleting = nil
                    } label: {
                        Label("Delete Pad", systemImage: "trash").foregroundStyle(.red)
                    }
                }
                .padding(14)
                .fontDesign(.rounded)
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

// MARK: Status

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
    /// What was typed, without the completion.
    @State private var typed = ""
    @State private var matches: [PluginScanner.Found] = []
    /// The highlighted one of `matches`: the plug-in this pad will be.
    @State private var chosen: Int?
    /// The path and colour before a plug-in was chosen.
    @State private var firstPath = ""
    @State private var firstColor = Color(red: 0, green: 0.55, blue: 1)

    private var existing: PluginSlot? { state.slot(page: target.page, index: target.index) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(state.config.isPluginPage(target.page) ? "Edit pad" : "\(state.pageName(target.page)) — row \(target.index / AppConfig.columns + 1), pad \(target.index % AppConfig.columns + 1)")
                .font(.headline)

            Picker("Pad type", selection: $kind) {
                Text("Plug-in insert").tag(PadKind.plugin)
                Text("Send").tag(PadKind.send)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Form {
                if kind == .send {
                    TextField("Bus name", text: $name, prompt: Text("Reverb"))
                } else {
                    LabeledContent("Plug-in name") {
                        CompletingField(text: $name, prompt: "Start typing, e.g. 1176", typed: complete, move: move)
                    }
                    if !matches.isEmpty { suggestions }
                }
                TextField("Menu path", text: $path,
                          prompt: Text(kind == .send ? "optional, e.g. bus > Reverb" : "optional, e.g. plugin > Dynamics > BF-76"))
                ColorPicker("Pad colour", selection: $color, supportsOpacity: false)
            }

            Text(kind == .send
                 ? "Type the bus name as it appears in the Pro Tools send menu. The send goes into the first free send of the selected tracks (or the slot you chose)."
                 : "Start typing and Pluginsert completes the name. Use ↑ and ↓ or click to pick another plug-in, then press Return. You can change the name on the pad afterwards; the menu path is what Pro Tools' insert menu calls it.")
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
        .frame(width: 520)
        .fontDesign(.rounded)
        .onChange(of: state.knownPlugins.count) { _ in
            // The first list arrived after typing began.
            if matches.isEmpty && !typed.isEmpty && chosen == nil { _ = complete(typed, adding: true) }
        }
        .onAppear {
            state.refreshKnownPlugins()
            guard let existing else { return }
            name = existing.name
            kind = existing.padKind
            path = existing.menuPath == existing.name ? "" : existing.menuPath
            color = existing.color.color
            firstPath = path
            firstColor = color
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(matches.enumerated()), id: \.offset) { n, plugin in
                Button { choose(n); name = chosenName } label: {
                    HStack {
                        Text(PadNames.short(plugin.name, maker: plugin.maker))
                        Spacer()
                        Text("\(PluginScanner.makerName(plugin.maker)) · \(plugin.name.hasPrefix("UADx ") ? "UADx · " : "")\(plugin.type)")
                            .font(.callout)
                            .foregroundStyle(chosen == n ? Color.white.opacity(0.85) : Color.secondary)
                    }
                    .lineLimit(1)
                    .foregroundStyle(chosen == n ? Color.white : Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(chosen == n ? Color.accentColor : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var chosenName: String {
        guard let chosen, matches.indices.contains(chosen) else { return typed }
        return PadNames.short(matches[chosen].name, maker: matches[chosen].maker)
    }

    /// Finds the plug-ins for what was typed and returns the rest of the best one's name.
    private func complete(_ text: String, adding: Bool) -> String? {
        // "Pro-Q 3" and then " vox": still the same plug-in, with your own name.
        if let chosen, matches.indices.contains(chosen), text.count > chosenName.count, text.hasPrefix(chosenName),
           PadNames.matches(text, in: state.knownPlugins, used: []).isEmpty {
            matches = [matches[chosen]]
            typed = text
            choose(0)
            return nil
        }
        typed = text
        let clean = text.trimmingCharacters(in: .whitespaces)
        matches = PadNames.matches(clean, in: state.knownPlugins, used: state.usedPlugins)
        let rest = matches.first.flatMap { PadNames.completion(of: text, with: $0) }
        // A pad that has a plug-in may just be getting another name.
        choose(matches.isEmpty || !adding || (existing != nil && rest == nil) ? nil : 0)
        return rest
    }

    private func move(_ step: Int) -> String? {
        guard !matches.isEmpty else { return nil }
        choose(min(max((chosen ?? (step > 0 ? -1 : matches.count)) + step, 0), matches.count - 1))
        return chosenName
    }

    private func choose(_ n: Int?) {
        chosen = n
        guard let n else {
            path = firstPath
            color = firstColor
            return
        }
        path = matches[n].menuPath
        color = state.config.scanColour(of: matches[n]).color
    }

    private var draft: PluginSlot {
        let plugin = kind == .plugin && path == chosen.map { matches[$0].menuPath } ? chosen.map { matches[$0] } : nil
        // Return right after typing: the pad gets the plug-in's own name.
        let completed = plugin.map { name == typed || name == typed + (PadNames.completion(of: typed, with: $0) ?? "") } ?? false
        let ownEnding = plugin != nil && typed.count > chosenName.count && typed.hasPrefix(chosenName)
        let trimmedName = (completed && !ownEnding ? chosenName : name).trimmingCharacters(in: .whitespaces)
        let trimmedPath = path.trimmingCharacters(in: .whitespaces)
        let menuPath = trimmedPath.isEmpty ? trimmedName : trimmedPath
        let lastComponent = menuPath.split(separator: ">").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return PluginSlot(id: existing?.id ?? UUID(),
                          name: trimmedName.isEmpty ? lastComponent : trimmedName,
                          kind: kind == .plugin ? nil : kind,
                          menuPath: menuPath,
                          color: RGB(color),
                          fromScan: existing?.fromScan,
                          maker: plugin?.maker ?? existing?.maker,
                          type: plugin?.type ?? existing?.type,
                          pinned: existing?.pinned,
                          starOf: existing?.starOf)
    }
}

// MARK: Log

/// The last message, or the question before a plug-in is replaced.
struct StatusLine: View {
    @EnvironmentObject var state: AppState
    @Binding var showingLog: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let question = state.replaceQuestion {
                Text(question.text).lineLimit(3).help(question.text)
                Spacer(minLength: 8)
                Button("Replace") { state.replaceSlot() }
                    .fontWeight(.bold)
                    .buttonStyle(BarButtonStyle(on: true))
                Button("Keep") { state.keepSlot() }
                    .buttonStyle(BarButtonStyle())
                    .help("Leave the slot as it is (Esc)")
            } else {
                let last = state.logEntries.last { !$0.message.hasPrefix("Settings: ") }
                if let last, last.level != .info { Image(systemName: last.level.symbol).foregroundStyle(last.level.tint) }
                Text(last?.message ?? "Select tracks in Pro Tools, then click a pad")
                    .lineLimit(2)
                    .foregroundStyle(last == nil ? Look.dim : Look.text)
                    .help(last?.message ?? "")
                Spacer(minLength: 8)
                Button(showingLog ? "Hide log" : "Show log") { showingLog.toggle() }
                    .buttonStyle(BarButtonStyle())
            }
        }
        .font(.system(size: 13, design: .rounded))
        .foregroundStyle(Look.text)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .frame(minHeight: 44)
        .background(state.replaceQuestion == nil ? Look.background : Look.question)
        .overlay(alignment: .top) { Rectangle().fill(Look.line).frame(height: 1) }
    }
}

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
            Text("Choose Sends").font(.title3.weight(.bold))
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
                guard let pad = state.config.pages[p][i], pad.starOf == nil else { continue }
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
            get: { state.slot(page: row.page, index: row.index) ?? PluginSlot(name: "", menuPath: "", color: RGB(r: 60, g: 60, b: 60)) },
            set: { if state.slot(page: row.page, index: row.index)?.id == row.padID { state.config.pages[row.page][row.index] = $0 } })
    }

    /// Applies `change` to every ticked pad.
    private func forSelected(_ change: (inout PluginSlot?) -> Void) {
        var updated = state.config   // changed in one go: clearing pads can remove the Starred page
        for p in updated.pages.indices {
            for i in updated.pages[p].indices where updated.pages[p][i].map({ selection.contains($0.id) }) == true {
                change(&updated.pages[p][i])
            }
        }
        state.config = updated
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
                                Text("\(row.index / AppConfig.columns + 1)·\(row.index % AppConfig.columns + 1)").foregroundStyle(.secondary)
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
            .frame(minHeight: 160)

            HStack {
                Text("Changes apply straight away.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 900, minHeight: 440, idealHeight: 600)
        .fontDesign(.rounded)
    }
}

