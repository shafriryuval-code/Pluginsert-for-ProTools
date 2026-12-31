import AppKit
import ApplicationServices
import SwiftUI

/// A floating panel with transport buttons and the current page's pads, made to sit
/// on the iPad (Sidecar) screen under the Pro Tools Edit window. It never takes focus
/// away from Pro Tools, so its buttons act on Pro Tools immediately.
final class SidecarPanelController {
    static let shared = SidecarPanelController()
    private var panel: NSPanel?
    static let panelHeight: CGFloat = 70
    /// The panel was opened and not closed; it's shown only while Pluginsert or Pro Tools is in front.
    private var wanted = false
    private var observers: [NSObjectProtocol] = []

    private func watchActiveApp() {
        guard observers.isEmpty else { return }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                self?.updateVisibility()
            })
        if let panel {
            observers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
                    self?.wanted = false
                })
        }
    }

    private func updateVisibility() {
        guard let panel else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let ours = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let proTools = front != nil && front?.processIdentifier == ProToolsController.runningApp?.processIdentifier
        if wanted && (ours || proTools) {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    func show(state: AppState) {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1040, height: Self.panelHeight),
                                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow],
                                backing: .buffered, defer: false)
            panel.title = "Pluginsert Transport"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: TransportPanelView().environmentObject(state))
            panel.center()
            self.panel = panel
        }
        wanted = true
        watchActiveApp()
        panel?.orderFrontRegardless()
    }

    /// The Sidecar display, if the iPad is connected as a Mac screen.
    static var sidecarScreen: NSScreen? {
        NSScreen.screens.first {
            let name = $0.localizedName.lowercased()
            return name.contains("ipad") || name.contains("sidecar")
        }
    }

    /// Puts the Edit window on the iPad screen with this panel docked underneath.
    /// Returns a message for the log.
    @discardableResult
    func arrangeOnIPad(state: AppState) -> String {
        guard let screen = Self.sidecarScreen else {
            return "No iPad screen found — start Sidecar first (Control Centre › Screen Mirroring › your iPad)."
        }
        show(state: state)
        let visible = screen.visibleFrame
        let panelFrame = NSRect(x: visible.minX, y: visible.minY, width: visible.width, height: Self.panelHeight)
        panel?.setFrame(panelFrame, display: true, animate: true)

        // Edit window fills the rest. Accessibility uses top-left screen coordinates.
        let editFrame = NSRect(x: visible.minX, y: visible.minY + Self.panelHeight,
                               width: visible.width, height: visible.height - Self.panelHeight)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        var origin = CGPoint(x: editFrame.minX, y: primaryHeight - editFrame.maxY)
        var size = CGSize(width: editFrame.width, height: editFrame.height)

        guard let app = ProToolsController.runningApp else { return "Pro Tools is not running." }
        let element = AXElement(ref: AXUIElementCreateApplication(app.processIdentifier))
        guard let edit = element.windows.first(where: { $0.title.hasPrefix(state.config.matching.editWindowPrefix) }) else {
            return "Open the Pro Tools Edit window first (⌘=)."
        }
        if let position = AXValueCreate(.cgPoint, &origin) { edit.set(kAXPositionAttribute, position) }
        if let dimensions = AXValueCreate(.cgSize, &size) { edit.set(kAXSizeAttribute, dimensions) }
        edit.perform("AXRaise")
        app.activate(options: [.activateIgnoringOtherApps])
        return "Edit window and transport panel arranged on \(screen.localizedName)."
    }
}

// MARK: Panel content

struct TransportPanelView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            transportRow
            MarkerPads()
        }
        .padding(12)
        .fontDesign(.rounded)
        .fixedSize()
        .onAppear { if state.markers.isEmpty { state.refreshMarkers() } }
    }

    private var transportRow: some View {
        HStack(spacing: 8) {
            PanelKey("⏮", .rtz)
            PanelKey("⏪", .rew, hold: true)
            PanelKey("▶︎ ■", .play, wide: true, tint: Color(red: 0.24, green: 0.86, blue: 0.52))
            PanelKey("⏩", .ff, hold: true)
            PanelKey("⏭", .end)
            PanelKey("●", .record, foreground: .red)
            Divider().frame(height: 36)
            Button { state.stepMarker(-1) } label: {
                Text("◆⇤").font(.system(size: 18, weight: .heavy, design: .rounded))
                    .frame(width: 46, height: 40)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .help("Previous marker")
            Button { state.refreshMarkers() } label: {
                Text("↻").font(.system(size: 18, weight: .heavy, design: .rounded))
                    .frame(width: 46, height: 40)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .help("Reload markers")
            Button { state.stepMarker(1) } label: {
                Text("⇥◆").font(.system(size: 18, weight: .heavy, design: .rounded))
                    .frame(width: 46, height: 40)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .help("Next marker")
            Divider().frame(height: 36)
            Button { state.toggleClick() } label: {
                Text("♩").font(.system(size: 20, weight: .heavy, design: .rounded))
                    .frame(width: 46, height: 40)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .help("Click on / off")
            TempoControl()
        }
    }
}

/// The session's markers as pads (8 per row); click one to jump to it.
struct MarkerPads: View {
    @EnvironmentObject var state: AppState
    private let perRow = 8

    var body: some View {
        if state.markers.isEmpty {
            Text("No markers read yet — click ↻")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
        } else {
            let rows = stride(from: 0, to: state.markers.count, by: perRow).map {
                Array(state.markers[$0..<min($0 + perRow, state.markers.count)])
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows.indices, id: \.self) { r in
                    HStack(spacing: 6) {
                        ForEach(rows[r]) { marker in
                            Button { state.recallMarker(marker.number) } label: {
                                VStack(spacing: 1) {
                                    Text(marker.name.isEmpty ? "Marker \(marker.number)" : marker.name)
                                        .font(.system(size: 13, weight: .heavy))
                                        .lineLimit(1)
                                    Text("\(marker.number)").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                                }
                                .frame(width: 96, height: 40)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.28)))
                            }
                            .buttonStyle(.plain)
                            .help("Jump to \(marker.name)")
                        }
                    }
                }
            }
        }
    }
}

/// The pads of the current page or type, as many rows as have plug-ins (up to three).
struct PanelPads: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let onPage = state.shown == .page
        let pads: [PluginSlot?] = onPage ? (0..<AppConfig.padsPerPage).map { state.slot(page: state.page, index: $0) } : state.filteredPads
        let lastUsed = pads.lastIndex { $0 != nil } ?? 0
        let rows = min(3, lastUsed / AppConfig.columns + 1)
        VStack(spacing: 6) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(0..<AppConfig.columns, id: \.self) { col in
                        let index = row * AppConfig.columns + col
                        let plugin = pads.indices.contains(index) ? pads[index] : nil
                        Button {
                            if let plugin { state.insert(plugin, padIndex: onPage ? index : nil) }
                        } label: {
                            Text(plugin?.name ?? "")
                                .font(.system(size: 12, weight: .heavy, design: .rounded))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(plugin.map { $0.color.isLight ? Color.black : Color.white } ?? .clear)
                                .padding(4)
                                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 48)
                                .background(RoundedRectangle(cornerRadius: 10)
                                    .fill(plugin?.color.color ?? Color.secondary.opacity(0.08)))
                                .opacity(plugin.map { state.busyID == QuickFind.id(of: $0) } ?? false ? 0.5 : 1)
                        }
                        .buttonStyle(.plain)
                        .disabled(plugin == nil)
                    }
                }
            }
        }
    }
}

/// One transport button. `hold` buttons repeat while pressed (rewind / fast-forward).
struct PanelKey: View {
    let title: String
    let key: TransportKey
    var hold = false
    var wide = false
    var tint: Color? = nil
    var foreground: Color = .primary
    @State private var timer: Timer?

    init(_ title: String, _ key: TransportKey, hold: Bool = false, wide: Bool = false,
         tint: Color? = nil, foreground: Color = .primary) {
        self.title = title
        self.key = key
        self.hold = hold
        self.wide = wide
        self.tint = tint
        self.foreground = foreground
    }

    var body: some View {
        Text(title)
            .font(.system(size: 20, weight: .heavy, design: .rounded))
            .foregroundStyle(tint == nil ? foreground : Color.black)
            .frame(width: wide ? 84 : 46, height: 40)
            .background(RoundedRectangle(cornerRadius: 10).fill(tint ?? Color.secondary.opacity(timer == nil ? 0.15 : 0.35)))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard timer == nil else { return }
                    fire()
                    if hold {
                        timer = Timer.scheduledTimer(withTimeInterval: 0.11, repeats: true) { _ in fire() }
                    } else {
                        timer = Timer(timeInterval: 1, repeats: false) { _ in }   // marks "pressed"
                    }
                }
                .onEnded { _ in
                    timer?.invalidate()
                    timer = nil
                })
    }

    private func fire() {
        let key = self.key
        DispatchQueue.global(qos: .userInteractive).async { TransportController.send(key) }
    }
}

/// Tempo (BPM) and meter, set at the start of the session.
struct TempoControl: View {
    @EnvironmentObject var state: AppState
    @State private var bpm: Double = 120
    @State private var meter = "4/4"
    @State private var edited = false
    @State private var meterEdited = false
    private let meters = ["2/4", "3/4", "4/4", "5/4", "6/8", "7/8", "9/8", "12/8"]

    var body: some View {
        HStack(spacing: 6) {
            Stepper(value: Binding(get: { bpm }, set: { bpm = $0; edited = true }), in: 20...999, step: 1) {
                TextField("BPM", value: Binding(get: { bpm }, set: { bpm = $0; edited = true }),
                          format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                    .multilineTextAlignment(.center)
            }
            Text("BPM").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { meter }, set: { meter = $0; meterEdited = true })) {
                ForEach(meters + (meters.contains(meter) ? [] : [meter]), id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(width: 70)
            Button("Set") {
                state.setTempo(edited ? bpm : nil, meter: meterEdited ? meter : nil)
                edited = false
                meterEdited = false
            }
            .disabled(!edited && !meterEdited)
            .help("Put this tempo and meter at the start of the session")
        }
        .onAppear(perform: sync)
        .onChange(of: state.tempo) { _ in sync() }
        .onChange(of: state.meter) { _ in sync() }
    }

    private func sync() {
        if !edited, let t = state.tempo { bpm = t }
        if !meterEdited, let m = state.meter { meter = m }
    }
}
