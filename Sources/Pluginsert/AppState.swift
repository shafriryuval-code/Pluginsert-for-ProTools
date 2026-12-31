import AppKit
import UniformTypeIdentifiers
import Foundation

struct LogEntry: Identifiable {
    enum Level { case info, success, warning, error }
    let id = UUID()
    let date = Date()
    let level: Level
    let message: String
}

/// Glue between the Mac window, the iPad page and Pro Tools. Used on the main thread
/// only; Pro Tools automation runs on `worker`.
final class AppState: ObservableObject {
    @Published var config: AppConfig {
        didSet {
            if config.pages.count != oldValue.pages.count { addedPage = nil }
            defer { typesMemo = nil; configRevision += 1 }
            var synced = config
            let gone = synced.syncStarred()
            if synced.pages != config.pages { config = synced }   // doesn't call didSet again
            typesMemo = nil
            let shownBefore = showing
            if let gone, page > gone { page -= 1; showing = shownBefore }
            if page >= config.pages.count { page = config.pages.count - 1 }
            saveConfig()
        }
    }
    /// Shares the settings through Google Drive, in the background.
    private var drive: DriveSync?
    @Published var tracks: [String] = []
    /// Channels ticked in the Mac sidebar. When empty, inserts go to the tracks selected in Pro Tools.
    @Published var selectedTracks: Set<String> = []
    @Published var page = 0 {
        didSet { if page != oldValue { showing = .page } }
    }
    /// Insert slot chosen for the next plug-in only (0 = A … 9 = J); nil = first free slot.
    @Published var pendingSlot: Int? = nil
    @Published var proToolsRunning = false
    @Published var axTrusted = false
    @Published var busyPad: Int? = nil

    // The find field, type buttons, Undo and the Replace question: see AppStateFind.swift.
    @Published var findText = "" { didSet { if findText != oldValue { findChoice = 0 } } }
    @Published var findChoice = 0
    /// The search result being dragged to a pad.
    @Published var foundDrag: FoundDrag?
    @Published var choosingSendColour = false
    /// Goes up to put the cursor in the find field.
    @Published var focusFind = 0
    @Published var showing = Showing.page {
        didSet { if case .type(let type) = showing { lastType = type } }
    }
    var lastType: String?
    /// The pads of each type, worked out again when the pads or the known plug-ins change.
    var typesMemo: [(type: String, spots: [PadSpot])]?
    /// Goes up with every change, so the iPad reads its type again.
    var configRevision = 0
    @Published var keepOnTop = UserDefaults.standard.bool(forKey: "keepOnTop") {
        didSet { UserDefaults.standard.set(keepOnTop, forKey: "keepOnTop") }
    }
    @Published var replaceQuestion: ReplaceQuestion?
    @Published var lastInsert: LastInsert?
    /// The page just added with +, for Undo.
    @Published var addedPage: AddedPage?
    /// Goes up with every insert that worked, so the iPad can clear its search field.
    var insertsDone = 0
    /// The plug-in being inserted, for the spinner on pads that aren't on a page.
    @Published var busyID: String?
    /// Address for the iPad, e.g. http://192.168.1.20:8765/?t=abc
    @Published private(set) var remoteURL: String? = nil
    @Published var remoteError: String?
    @Published var askingAuxName = false
    @Published var editingAllPads = false
    /// Pro Tools memory locations (markers), read from its Memory Locations window.
    @Published var markers: [ProToolsController.Marker] = []
    private var readingMarkers = false

    /// Tempo and meter as last read from Pro Tools (nil if unknown).
    @Published var tempo: Double?
    @Published var meter: String?

    /// Reads the markers, tempo and meter from Pro Tools in the background.
    func refreshMarkers() {
        guard !readingMarkers else { return }
        readingMarkers = true
        let controller = proTools
        worker.async { [weak self] in
            let result = Result { try controller.markers() }
            let info = controller.tempoAndMeter()
            DispatchQueue.main.async {
                guard let self else { return }
                self.readingMarkers = false
                if let bpm = info.bpm { self.tempo = bpm }
                if let meter = info.meter { self.meter = meter }
                switch result {
                case .success(let list):
                    self.markers = list
                    if list.isEmpty { self.log(.warning, "No markers read from the Memory Locations window — details saved as pluginsert-markers-dump.txt (shown in Finder), please send it") }
                case .failure(let error):
                    self.log(.error, error.localizedDescription)
                }
            }
        }
    }

    /// The marker last jumped to (index into `markers`), for next / previous.
    private var currentMarker: Int?

    /// Jumps to marker `number` (1-based, as listed) by clicking it in the Markers ruler;
    /// falls back to Pro Tools' keypad recall.
    func recallMarker(_ number: Int) {
        currentMarker = number - 1
        let controller = proTools
        worker.async { [weak self] in
            do { try controller.jumpToMarker(number) } catch {
                DispatchQueue.main.async { self?.log(.error, error.localizedDescription) }
            }
        }
    }

    /// Next / previous marker.
    func stepMarker(_ step: Int) {
        guard !markers.isEmpty else {
            let key: TransportKey = step > 0 ? .nextMarker : .prevMarker
            DispatchQueue.global(qos: .userInteractive).async { TransportController.send(key) }
            return
        }
        let target = min(markers.count - 1, max(0, (currentMarker ?? (step > 0 ? -1 : markers.count)) + step))
        recallMarker(target + 1)
    }

    /// Click (metronome) on/off.
    func toggleClick() {
        let controller = proTools
        worker.async { [weak self] in
            let result = Result { try controller.toggleClick() }
            DispatchQueue.main.async {
                switch result {
                case .success("keypad"):
                    self?.log(.warning, "Click: no Click menu item or button found, sent keypad 7 instead. Details saved as pluginsert-click-dump.txt (shown in Finder) — please send it if the click didn't change.")
                case .success: self?.log(.success, "Click toggled")
                case .failure(let error): self?.log(.error, error.localizedDescription)
                }
            }
        }
    }

    // MARK: Session position (iPad timeline)

    /// Pro Tools' Main Counter text and its bar, read about twice a second while the iPad is open.
    @Published var position: String?
    @Published var positionBar: Int?
    /// Timeline position in the counter's unit (bars, or whole seconds when the counter shows Min:Sec).
    @Published var positionValue: Int?
    @Published var positionUnit: ProToolsController.CounterUnit?
    /// End of the session in the same unit (measured with Option-Return), per Edit window title.
    @Published var sessionEnd: Int?
    private var sessionEndFor = ""
    private var measuringEnd = false
    private var lastRemoteHit = Date.distantPast
    private let positionQueue = DispatchQueue(label: "Pluginsert.Position", qos: .userInitiated)
    private var counterField: AXElement?   // only touched on positionQueue
    private var positionTimer: Timer?
    private var steadyReads = 0
    private var markerTick = 0
    private var markerTable: AXElement?   // only touched on positionQueue

    private func startPositionTimer() {
        positionTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.readPosition() }
    }

    private func readPosition() {
        guard Date().timeIntervalSince(lastRemoteHit) < 4, axTrusted, proToolsRunning else { return }
        let controller = proTools
        positionQueue.async { [weak self] in
            guard let self else { return }
            var text = self.counterField?.valueString ?? ""
            if ProToolsController.counterPosition(text) == nil {
                self.counterField = controller.mainCounterField()
                text = self.counterField?.valueString ?? ""
            }
            var session = ""
            if let w = self.counterField?.element(kAXWindowAttribute) { session = w.title }
            // Every ~2 s also re-read the marker names, so renamed / added markers show on the iPad.
            // Only the cached Markers table is read (searching the whole Edit window floods Pro Tools
            // and slowed plug-in inserts to a crawl); it's searched again at most every ~20 s.
            self.markerTick += 1
            var names: [String]? = nil
            if self.markerTick % 5 == 0, !self.busy {
                if let t = self.markerTable, let n = ProToolsController.markerNames(in: t) {
                    names = n
                } else if self.markerTick % 50 == 0 || self.markerTable == nil && self.markerTick <= 5 {
                    self.markerTable = controller.markersTable()
                    names = self.markerTable.flatMap { ProToolsController.markerNames(in: $0) }
                }
            }
            DispatchQueue.main.async {
                self.positionRead(text, session: session)
                if let names, !names.isEmpty, names != self.markers.map(\.name) {
                    self.markers = names.enumerated().map { ProToolsController.Marker(number: $0.offset + 1, name: $0.element) }
                }
            }
        }
    }

    private func positionRead(_ text: String, session: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let bar = ProToolsController.bar(ofCounter: text)
        let pos = ProToolsController.counterPosition(text)
        steadyReads = (trimmed == position) ? steadyReads + 1 : 0
        if trimmed != position { position = trimmed.isEmpty ? nil : trimmed }
        if bar != positionBar { positionBar = bar }
        if pos?.value != positionValue { positionValue = pos?.value }
        // A new session, or the counter switched between Bars|Beats and Min:Sec: measure again.
        let key = session + "|" + (pos?.unit.rawValue ?? "")
        if !session.isEmpty, pos != nil, key != sessionEndFor {
            sessionEndFor = key
            sessionEnd = nil
        }
        if pos?.unit != positionUnit { positionUnit = pos?.unit }
        if let pos, let end = sessionEnd, pos.value > end { sessionEnd = pos.value }
        // Measure the session length once per session, while the transport is stopped.
        if sessionEnd == nil, pos != nil, steadyReads >= 3, !busy { measureSessionEnd() }
    }

    /// Finds the session's last bar (moves the playhead to the end and back).
    func measureSessionEnd() {
        guard !busy, !measuringEnd else { return }
        busy = true
        measuringEnd = true
        let controller = proTools
        worker.async { [weak self] in
            let result = Result { try controller.sessionEnd() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.measuringEnd = false
                switch result {
                case .success(let end):
                    self.sessionEnd = end.unit == self.positionUnit ? max(end.value, self.positionValue ?? 1) : nil
                case .failure(let error):
                    self.sessionEnd = self.positionUnit == .seconds ? max(300, self.positionValue ?? 1)
                                                                    : max(64, self.positionValue ?? 1)   // don't keep retrying
                    self.log(.warning, "Session length: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Runs `action` as soon as Pluginsert isn't busy with another Pro Tools job (iPad commands
    /// arrive while e.g. the playhead is still moving); gives up after ~10 s.
    private func whenIdle(tries: Int = 33, _ action: @escaping () -> Void) {
        if !busy { action(); return }
        guard tries > 0 else { log(.warning, "Pluginsert was busy — try again"); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.whenIdle(tries: tries - 1, action) }
    }

    /// Moves the Pro Tools playhead to `value` bars or seconds (iPad timeline slider).
    func locate(_ value: Int, unit: ProToolsController.CounterUnit) {
        guard !busy else { return }
        busy = true
        let controller = proTools
        worker.async { [weak self] in
            let result = Result { try controller.locate(value, unit: unit) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if case .failure(let error) = result { self.log(.error, error.localizedDescription) }
            }
        }
    }

    /// Sets the session tempo (and meter, if given) in Pro Tools.
    /// New on every launch (i.e. after every rebuild): lets the iPad page notice and reload.
    static let launchID = UUID().uuidString

    /// `bar` nil = at the Pro Tools playhead.
    func setTempo(_ bpm: Double?, meter newMeter: String?, bar: Int? = 1) {
        guard !busy else { return }
        let parts = newMeter?.split(separator: "/").compactMap { Int($0) } ?? []
        let meterParts = parts.count == 2 ? (parts[0], parts[1]) : nil
        guard bpm != nil || meterParts != nil else { return }
        busy = true
        let controller = proTools
        worker.async { [weak self] in
            var errors: [String] = []
            if let bpm {
                do { try controller.setTempo(bpm, startBar: bar) } catch { errors.append(error.localizedDescription) }
            }
            if let m = meterParts {
                do { try controller.setMeter(numerator: m.0, denominator: m.1, startBar: bar) } catch { errors.append(error.localizedDescription) }
            }
            let info = controller.tempoAndMeter()
            let landedAt = ProToolsController.lastConductorLocation
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if let b = info.bpm { self.tempo = b } else if let bpm, errors.isEmpty { self.tempo = bpm }
                if let m = info.meter { self.meter = m } else if let newMeter, errors.isEmpty { self.meter = newMeter }
                if errors.isEmpty {
                    let what = [bpm.map { "\($0.formatted()) BPM" }, newMeter].compactMap { $0 }.joined(separator: ", ")
                    let at: String = {
                        if let bar { return bar > 1 ? " at bar \(bar)" : "" }
                        return " at " + (landedAt.map { "“\($0)”" } ?? "the playhead")
                    }()
                    self.log(.success, "Set \(what)" + at)
                } else {
                    errors.forEach { self.log(.error, $0) }
                }
            }
        }
    }

    /// Aux tracks waiting to be picked for the SENDS page (shows the picker sheet).
    @Published var auxChoices: [AuxChoice]?
    @Published private(set) var logEntries: [LogEntry] = []

    var busy = false {
        // A job is starting: any background track read in front of it on the worker gives up.
        didSet { AXElement.jobWaiting.set(busy) }
    }
    private var webRemote: WebRemote?
    let worker = DispatchQueue(label: "Pluginsert.ProTools", qos: .userInitiated)
    private var timer: Timer?

    var proTools: ProToolsController {
        var controller = ProToolsController(matching: config.matching, closePluginWindow: config.closePluginWindow)
        controller.preferUADNative = config.preferUADNative
        return controller
    }

    init() {
        let opened = ConfigStore.open()
        config = opened.config
        startDrive(opened)
        startRemote()
        pollStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.pollStatus() }
        startPositionTimer()
        refreshKnownPlugins()   // for the find field
        startFind()
        log(.info, "Settings: \(ConfigStore.url.path)")
        // New install: offer the installed plug-ins straight away (later: Tools › Scan Plug-ins…).
        if opened.firstRun { scanPlugins() }
    }

    // MARK: Settings

    private func startDrive(_ opened: ConfigStore.Opened) {
        guard let data = ConfigStore.encode(config) else { return }
        let sync = DriveSync(files: ConfigStore.driveFiles, base: opened.base, current: opened.base ?? Data(),
                             isValid: ConfigStore.isValid)
        sync.onUnsent = { ConfigStore.markUnsent($0) }
        sync.onStuck = { [weak self] stuck in
            if stuck { self?.log(.warning, "Google Drive isn't answering. Pluginsert keeps working; changes are shared when it answers") }
            else { self?.log(.info, "Google Drive answers again") }
        }
        sync.onRemote = { [weak self] data, lostOurs in
            guard let self, let fresh = try? JSONDecoder().decode(AppConfig.self, from: data) else { return }
            self.config = fresh
            if lostOurs {
                self.log(.warning, "Settings were changed on the other computer. The last changes made here are kept in Backups")
            } else {
                self.log(.info, "Settings updated from Google Drive")
            }
        }
        drive = sync
        ConfigStore.saveLocal(data)
        sync.changed(to: data)   // first run with Google Drive: puts these settings there
        if let note = opened.note { log(.warning, note) }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            sync.flush(2)
        }
    }

    private func saveConfig() {
        guard let drive, let data = ConfigStore.encode(config) else { return }
        ConfigStore.saveLocal(data)   // first, so a change is never only on its way to Google Drive
        drive.changed(to: data)
    }

    // MARK: Status

    private var trackPoll = 0

    private func pollStatus() {
        drive?.tick()   // settings changed on the other computer
        let trusted = ProToolsController.isTrusted
        let running = ProToolsController.runningApp != nil
        if trusted != axTrusted { axTrusted = trusted }

        if running != proToolsRunning { proToolsRunning = running }
        updateRemoteURL()
        // The full track read is heavy on a busy Pro Tools: every 5th poll (15 s), not every 3 s.
        trackPoll += 1
        if trusted && running && !busy && trackPoll % 5 == 1 { refreshTracks(quiet: true) }
        checkSession()
        if !running && !tracks.isEmpty { tracks = [] }
    }

    func requestAccessibility() {
        ProToolsController.requestTrust()
        // Also open the right Settings page and show this exact app in Finder, so it can be
        // dragged into the list if macOS didn't add it (or added an older copy).
        let urls = ["x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { break }
        }
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        log(.info, "In Accessibility: remove every old Pluginsert with −, then drag the selected Pluginsert.app from Finder into the list and switch it on. Running from: \(Bundle.main.bundlePath)")
    }

    /// A track read is queued or running; the 3-second poll mustn't stack more of them in front
    /// of plug-in jobs (in a big session one read can take longer than 3 s).
    private var refreshingTracks = false

    func refreshTracks(quiet: Bool = false) {
        if quiet && refreshingTracks { return }
        refreshingTracks = true
        let controller = proTools
        worker.async { [weak self] in
            let result = Result { try controller.trackNames(background: quiet) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshingTracks = false
                switch result {
                case .success(nil): break   // gave way to a plug-in job
                case .success(let names?):
                    if names != self.tracks {
                        self.tracks = names
                        let kept = self.selectedTracks.intersection(names)
                        if kept != self.selectedTracks { self.selectedTracks = kept }
                    }
                    if !quiet { self.log(.info, "Found \(names.count) tracks") }
                case .failure(let error):
                    if !quiet { self.log(.error, error.localizedDescription) }
                }
            }
        }
    }

    // MARK: Channels, pages, slots

    func setTrack(_ name: String, selected: Bool) {
        if selected { selectedTracks.insert(name) } else { selectedTracks.remove(name) }
    }

    func slot(page: Int, index: Int) -> PluginSlot? {
        guard config.pages.indices.contains(page), config.pages[page].indices.contains(index) else { return nil }
        return config.pages[page][index]
    }

    func setSlot(_ slot: PluginSlot?, page: Int, index: Int) {
        guard config.pages.indices.contains(page), config.pages[page].indices.contains(index) else { return }
        config.setPad(slot, page: page, index: index)
        // A new or edited pad gets looked up afresh next time.
        if let slot { config.learnedMenuPaths[AppConfig.learnKey(slot)] = nil }
    }

    func pageName(_ index: Int) -> String { config.pageName(index) }

    /// True when the current page is the SENDS page.
    var isSendsPage: Bool { pageName(page).lowercased() == "sends" }

    /// Drag-and-drop on the current page (Mac and iPad): the pad takes the spot, others move right.
    func movePad(from: Int, to: Int) {
        guard from != to else { return }
        var updated = config   // changed in one go, so it's saved once
        guard let spot = updated.movePad(page: page, from: from, to: to), spot != from else { return }
        config = updated
        log(.info, "Moved \(slot(page: page, index: spot)?.name ?? "Pad") to spot \(spot + 1)")
    }

    /// Right-click a pad (Mac) or hold it (iPad) › Pin to Top. `id` makes sure it's still that pad.
    func togglePin(_ id: UUID) {
        guard let spot = config.spot(of: id), let pad = slot(page: spot.page, index: spot.index) else { return }
        // In a type the pinned ones come first by themselves, so an unpinned pad goes back to its old place.
        if config.isPluginPage(spot.page) { config.pages[spot.page][spot.index]?.pinned = pad.pinned == true ? nil : true }
        else { config.togglePin(page: spot.page, index: spot.index) }
        log(.info, pad.pinned == true ? "Unpinned \(pad.name)" : "Pinned \(pad.name) to the top")
    }

    /// Right-click a pad (Mac) or hold it (iPad) › Star. Starred pads are also on the Starred page.
    func toggleStar(_ id: UUID) {
        guard let spot = config.spot(of: id), let pad = slot(page: spot.page, index: spot.index), pad.padKind == .plugin else { return }
        var updated = config
        switch updated.toggleStar(pad) {
        case .full:
            log(.warning, "The Starred page is full (\(AppConfig.padsPerPage) pads)")
        case .unstarred:
            config = updated
            log(.info, "Removed the star from \(pad.name)")
        case .starred(let newPage):
            config = updated
            let shownBefore = showing
            if let newPage, newPage <= page { page += 1; showing = shownBefore }   // stay on this page
            log(.success, "Starred \(pad.name)")
        }
    }

    func renamePage(_ index: Int, to name: String) {
        config.setPageName(name, at: index)
    }

    func addPage() {
        let before = page
        config.pages.append(AppConfig.emptyPage)
        config.setPageName("", at: config.pages.count - 1)
        page = config.pages.count - 1
        addedPage = AddedPage(index: page, from: before)
    }

    func removeCurrentPage() {
        guard config.pages.count > 1 else { return }
        let removed = page
        page = max(0, page - 1)
        var updated = config
        updated.pages.remove(at: removed)
        if updated.pageNames.indices.contains(removed) { updated.pageNames.remove(at: removed) }
        config = updated
    }

    /// Tapping a slot arms it for the next plug-in; tapping it again goes back to "first free".
    func toggleSlot(_ index: Int) {
        guard (0..<AppConfig.insertCount).contains(index) else { return }
        pendingSlot = pendingSlot == index ? nil : index
    }

    // MARK: Inserting

    /// Inserts on the ticked channels, or on the tracks selected in Pro Tools when none are ticked.
    /// `asking` (the Mac window): a used slot is only replaced after a yes. The iPad replaces straight away.
    /// `slot` nil means the slot chosen with the slot buttons, if any.
    func insert(_ plugin: PluginSlot, padIndex: Int?, slot typedSlot: Int? = nil, asking: Bool = false, fromFind: Bool = false) {
        guard !busy else {
            log(.warning, "Still inserting — wait for the previous plug-in to finish")
            return
        }
        // The chosen slot applies to this plug-in only.
        let slot = typedSlot ?? pendingSlot
        pendingSlot = nil
        replaceQuestion = nil

        let ticked = tracks.filter(selectedTracks.contains)
        let ask = asking && plugin.padKind == .plugin
        if !ticked.isEmpty && !ask {
            run(plugin, on: ticked, slot: slot, padIndex: padIndex)
            return
        }
        busy = true
        busyPad = padIndex
        busyID = QuickFind.id(of: plugin)
        let controller = proTools
        worker.async { [weak self] in
            let selected = ticked.isEmpty ? (try? controller.selectedTrackNames()) ?? [] : ticked
            var used: [ReplaceQuestion.Used] = []
            if ask, let slot {
                // A track that can't be read is reported by the insert itself, which never replaces unasked.
                used = selected.compactMap { track in
                    guard let name = try? controller.pluginInSlot(slot, onTrack: track) else { return nil }
                    return .init(track: track, name: name)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyPad = nil
                self.busyID = nil
                guard !selected.isEmpty else {
                    self.log(.warning, "No tracks selected — select tracks in Pro Tools first")
                    return
                }
                if let slot, !used.isEmpty {
                    self.replaceQuestion = ReplaceQuestion(plugin: plugin, padIndex: padIndex, slot: slot, tracks: selected,
                                                           used: used, fromFind: fromFind)
                    return
                }
                self.run(plugin, on: selected, slot: slot, padIndex: padIndex, agreed: ask ? [] : nil, fromFind: fromFind)
            }
        }
    }

    /// `agreed`: what may be replaced (nil: anything).
    func run(_ plugin: PluginSlot, on targets: [String], slot: Int?, padIndex: Int?,
             agreed: [ReplaceQuestion.Used]? = nil, fromFind: Bool = false) {
        busy = true
        busyPad = padIndex
        busyID = QuickFind.id(of: plugin)
        let what = plugin.padKind == .send ? "send" : "insert"
        let slotText = slot.map { "\(what) \(InsertSlot.letter($0))" } ?? "first free \(what)"
        let label = plugin.padKind == .send ? "Send to \(plugin.name)" : plugin.name
        log(.info, "\(label) → \(targets.joined(separator: ", ")) (\(slotText))…")

        let controller = proTools
        // Native and DSP versions of a UAD plug-in are remembered separately.
        let native = config.preferUADNative && plugin.padKind == .plugin && ProToolsController.isUAD(plugin.menuPath)
        let key = (native ? "native:" : "") + AppConfig.learnKey(plugin)
        let known = config.learnedMenuPaths[key]
        ProToolsController.note = { [weak self] text in DispatchQueue.main.async { self?.log(.info, text) } }
        worker.async { [weak self] in
            let started = Date()
            var done: [String] = []
            var failures: [String] = []
            var learned = known
            var places: [LastInsert.Place] = []
            for track in targets {
                do {
                    let result = try controller.insert(plugin, onTrack: track, slot: slot, knownPath: learned,
                                                       mayReplace: agreed.map { list in .only(list.first { $0.track == track }?.name) } ?? .anything)
                    if let path = result.learnedPath, !path.isEmpty { learned = path }
                    done.append("\(track) [\(InsertSlot.letter(result.slot))]" + (result.replaced.map { " (replaced \($0))" } ?? ""))
                    places.append(.init(track: track, slot: result.slot, contents: result.contents ?? ""))
                } catch {
                    failures.append("\(track): \(error.localizedDescription)")
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            let took = String(format: "%.1f s", Date().timeIntervalSince(started))
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyPad = nil
                self.busyID = nil
                if !places.isEmpty, plugin.padKind == .plugin {
                    self.addedPage = nil   // Undo is for the last thing done
                    let known = places.filter { !$0.contents.isEmpty }
                    self.lastInsert = known.isEmpty ? nil : LastInsert(name: plugin.name, places: known)
                }
                if !done.isEmpty {
                    self.insertsDone += 1
                    if fromFind { self.findText = "" }
                }
                if let learned, learned != known { self.config.learnedMenuPaths[key] = learned }
                if !done.isEmpty { self.log(.success, "\(label) done on \(done.joined(separator: ", ")) (\(took))") }
                failures.forEach { self.log(.error, $0) }
            }
        }
    }

    // MARK: Pads for every installed plug-in

    @Published private(set) var scanning = false

    /// Plug-ins offered in the scan window (nil = closed).
    @Published var scanChoices: [PluginScanner.Found]?
    /// Those used in the last months (`PluginScanner.key`), for the window's Most Used.
    private(set) var usedPlugins: Set<String> = []
    /// Every plug-in, for completing names in the pad editor.
    @Published private(set) var knownPlugins: [PluginScanner.Found] = [] { didSet { typesMemo = nil; configRevision += 1 } }

    /// Reads the plug-in folder and Pro Tools' logs. Call off the main thread.
    private static func readPlugins(sessions: Bool) -> (all: [PluginScanner.Found], used: Set<String>) {
        let found = PluginScanner.scan()
        guard !found.isEmpty else { return ([], []) }
        let (used, waves) = UsedPlugins.match(UsedPlugins.allNames(reading: sessions), in: found)
        return (found + waves, used)
    }

    /// For the pad editor; without a message, and what was read before can be used meanwhile.
    func refreshKnownPlugins() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (all, used) = Self.readPlugins(sessions: false)
            DispatchQueue.main.async {
                self?.usedPlugins = used
                self?.knownPlugins = all
            }
        }
    }

    /// Looks through Pro Tools' plug-in folder and opens the window to tick which get a pad.
    func scanPlugins() {
        guard !scanning else { return }
        scanning = true
        log(.info, "Scanning the plug-in folder and your sessions…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (all, used) = Self.readPlugins(sessions: true)
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                guard !all.isEmpty else {
                    self.log(.warning, "No plug-ins found in \(PluginScanner.folder.path)")
                    return
                }
                self.usedPlugins = used
                self.knownPlugins = all
                self.scanChoices = all
            }
        }
    }

    /// The scan window's Make Pads. Clears all pages first, only now, so Cancel leaves everything as it was.
    func applyScan(found: [PluginScanner.Found], ticked: Set<String>, layout: ScanLayout, mostUsed: Bool) {
        var updated = config   // changed in one go, so it's saved once
        updated.scanLayout = layout
        updated.scanMostUsed = mostUsed
        updated.clearForPluginScan()
        let result = updated.setScannedPads(found: found, ticked: ticked)
        config = updated
        page = result.page ?? min(page, config.pages.count - 1)
        findText = ""
        showing = .page   // the types, when that page is one of theirs
        var parts: [String] = []
        if result.added > 0 { parts.append("made \(result.added)") }
        if result.removed > 0 { parts.append("removed \(result.removed)") }
        let text = parts.joined(separator: ", ")
        if !text.isEmpty { log(.success, "Plug-in pads: \(text)") }
    }

    /// The pads a plug-in scan clears first: all but the sends page (Starred copies not counted).
    var scanClears: (all: Int, own: Int) {
        let pads = config.pages.indices.filter { pageName($0).lowercased() != "sends" }
            .flatMap { config.pages[$0].compactMap { $0 } }.filter { $0.starOf == nil }
        return (pads.count, pads.filter { $0.fromScan != true }.count)
    }

    // MARK: Clearing pads

    /// Long press › Delete Pad (Mac and iPad). `id` makes sure it's still the pad that was pressed.
    func deletePad(_ id: UUID) {
        guard let spot = config.spot(of: id), let pad = slot(page: spot.page, index: spot.index) else { return }
        setSlot(nil, page: spot.page, index: spot.index)
        log(.success, "Deleted pad \(pad.name)")
    }

    /// Empties every send pad in Pluginsert (Pro Tools is not touched), after asking.
    func clearAllSendPads() {
        var count = 0
        for page in config.pages {
            for pad in page where pad?.padKind == .send { count += 1 }
        }
        guard count > 0 else {
            log(.info, "There are no send pads to clear")
            return
        }
        let alert = NSAlert()
        alert.messageText = "Clear all send pads?"
        alert.informativeText = "This removes all \(count) send pads from Pluginsert. Your plug-in pads and Pro Tools stay as they are."
        alert.addButton(withTitle: "Clear Send Pads")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for p in config.pages.indices {
            for i in config.pages[p].indices where config.pages[p][i]?.padKind == .send {
                config.pages[p][i] = nil
            }
        }
        log(.success, "Cleared \(count) send pads")
    }

    /// Empties every pad on one page, after asking.
    func clearPage(_ index: Int) {
        guard config.pages.indices.contains(index) else { return }
        let alert = NSAlert()
        alert.messageText = "Clear “\(pageName(index))”?"
        alert.informativeText = "All pads on this page will be emptied. Pro Tools is not affected."
        alert.addButton(withTitle: "Clear Page")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = pageName(index)
        config.pages[index] = AppConfig.emptyPage
        log(.success, "Cleared \(name)")
    }

    /// Empties every page, after asking.
    func clearAllPages() {
        let pads = config.pages.joined().compactMap { $0 }.filter { $0.starOf == nil }
        guard !pads.isEmpty || config.pages.count > 2 else {
            log(.info, "All pages are already empty")
            return
        }
        let own = pads.filter { $0.fromScan != true }.count
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear all pages?"
        alert.informativeText = "This removes every page and all \(pads.count) pads from Pluginsert"
            + (own > 0 ? ", including \(own) you made yourself or sends" : "")
            + ". To keep a page, cancel and use Tools › Save This Page… first. Pro Tools is not affected."
        alert.addButton(withTitle: "Clear All Pages").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var updated = config   // changed in one go, so it's saved once
        updated.clearAllPages()
        page = 0
        config = updated
        log(.success, "Cleared all pages (\(pads.count) pads)")
    }

    // MARK: Saving and loading a page

    /// Saves one page's pads as a file that Load Page can put back.
    func savePage(_ index: Int) {
        guard config.pages.indices.contains(index) else { return }
        let name = pageName(index)
        let pads = config.pages[index]
        guard pads.contains(where: { $0 != nil }) else {
            log(.warning, "\(name) has no pads to save")
            return
        }
        let folder = ConfigStore.pageBackups
        let ready: Void? = try? Bounded.run(2) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd HHmm"
        let safeName = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let panel = NSSavePanel()
        panel.title = "Save Page"
        panel.message = "Save the pads on “\(name)”. Tools › Load Page… puts them back."
        if ready != nil { panel.directoryURL = folder }
        panel.nameFieldStringValue = "\(safeName) - \(day.string(from: Date())).json"
        panel.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try PageFile(name: name, pads: pads).encoded()
            try Bounded.run(5) { try data.write(to: url, options: .atomic) }
            log(.success, "\(name) saved: \(url.lastPathComponent)")
        } catch {
            log(.error, "Couldn't save \(name): \(error.localizedDescription)")
        }
    }

    /// Puts a saved page's pads on one page, asking first if that page has pads. The page keeps its name.
    func loadPage(into index: Int) {
        guard config.pages.indices.contains(index) else { return }
        let name = pageName(index)
        let panel = NSOpenPanel()
        panel.title = "Load Page"
        panel.message = "Choose a saved page to put on “\(name)”."
        let folder = ConfigStore.pageBackups
        if (try? Bounded.run(2, { FileManager.default.fileExists(atPath: folder.path) })) == true {
            panel.directoryURL = folder
        }
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let pads: [PluginSlot?]
        do {
            pads = try PageFile.pads(from: Bounded.run(5) { try Data(contentsOf: url) }).map { pad in
                // From a saved Starred page: these become pads of their own.
                guard var pad, pad.starOf != nil else { return pad }
                pad.id = UUID()
                pad.starOf = nil
                return pad
            }
        } catch let error as Bounded.NoAnswer {
            log(.error, error.localizedDescription)
            return
        } catch {
            log(.error, "\(url.lastPathComponent) isn't a saved Pluginsert page")
            return
        }
        guard config.pages.indices.contains(index) else { return }
        let current = config.pages[index].compactMap { $0 }.count
        if current > 0 {
            let alert = NSAlert()
            alert.messageText = "Replace the pads on “\(name)”?"
            alert.informativeText = "Its \(current) pads are replaced by the ones in “\(url.lastPathComponent)”. Your other pages stay as they are."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn, config.pages.indices.contains(index) else { return }
        }
        let parts = AppConfig.split(pads)
        var updated = config   // changed in one go, so it's saved once
        updated.putPage(parts, at: index)
        config = updated
        showPage(index)
        log(.success, "Loaded \(pads.compactMap { $0 }.count) pads on \(name)" + (parts.count > 1 ? " and \(parts.count - 1) more pages" : ""))
    }

    // MARK: Sends page

    /// One aux track offered for the SENDS page.
    struct AuxChoice: Identifiable {
        let id = UUID()
        let track: String
        let input: String
        /// nil when the colour couldn't be seen.
        let isPurple: Bool?
        var include: Bool
    }

    /// Reads the aux tracks and lets you pick which become send pads. Purple ones are
    /// pre-ticked (if Pro Tools doesn't give the colours, every aux is ticked).
    /// `showProblems`: also say what's wrong in a window (Tools › Scan Sends…), not only in the log.
    func createSendsPage(showProblems: Bool = false) {
        guard !busy else {
            if showProblems { sendsProblem("Pluginsert is still busy with Pro Tools. Try again in a moment.") }
            return
        }
        busy = true
        log(.info, "Reading the aux tracks from Pro Tools…")
        let controller = proTools
        let hueRange = config.matching.sendTrackHueMin...config.matching.sendTrackHueMax
        worker.async { [weak self] in
            let colours = ProToolsScripting.auxTracks().map { tracks in
                Dictionary(tracks.map { ($0.name.trimmingCharacters(in: .whitespaces), $0.hue) }, uniquingKeysWith: { a, _ in a })
            }
            let result = Result { try controller.auxInputs(readColours: false) }
            let titles = controller.stripTitles()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.log(.info, "Pro Tools shows \(titles.count) tracks: " + titles.joined(separator: " | "))
                switch result {
                case .success(let auxes) where !auxes.isEmpty:
                    // One entry per aux *track* (two auxes can share an input, or inputs may read alike).
                    var seen = Set<String>()
                    let unique = auxes.filter { seen.insert($0.track.lowercased()).inserted }
                    let inputCounts = Dictionary(grouping: unique, by: { $0.input.lowercased() }).mapValues(\.count)
                    self.auxChoices = unique.map { aux in
                        let purple: Bool? = colours.map { c in (c[aux.track] ?? nil).map(hueRange.contains) ?? false }
                        // If several auxes show the same input, label the pad with the track name instead.
                        let label = (inputCounts[aux.input.lowercased()] ?? 0) > 1 ? aux.track : aux.input
                        return AuxChoice(track: aux.track, input: label, isPurple: purple, include: purple ?? true)
                    }
                    self.log(.info, "Found \(unique.count) aux track\(unique.count == 1 ? "" : "s"): " + unique.map { "\($0.track) [\($0.input)]" }.joined(separator: ", "))
                    NSApp.activate(ignoringOtherApps: true)
                case .success:
                    self.log(.warning, "No aux tracks found in the Mix or Edit window")
                    if showProblems { self.sendsProblem("No aux tracks were found in Pro Tools' Mix or Edit window.") }
                case .failure(let error):
                    self.log(.error, error.localizedDescription)
                    if showProblems { self.sendsProblem(error.localizedDescription) }
                }
            }
        }
    }

    private func sendsProblem(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t scan the sends"
        alert.informativeText = text
        alert.runModal()
    }

    /// The session this Mac has open, as last seen.
    private var openSession: String?
    private var checkingSession = false
    private var closedReads = 0
    private var syncingSends = false
    private var sendsTick = 0
    private var colourFailures = 0
    /// The purple aux tracks Pluginsert put on the SENDS page by itself (nil = not filled yet), so a later
    /// change adds or removes only those and leaves pads added or removed by hand alone.
    private var autoSends: [String]? {
        get { UserDefaults.standard.stringArray(forKey: "autoSends") }
        set { UserDefaults.standard.set(newValue, forKey: "autoSends") }
    }
    /// This Mac filled the SENDS page (the settings are shared with the other Mac, which must not empty it).
    private static let filledKey = "sendsFilledHere"

    private var existingSendsPage: Int? { config.pages.indices.first { pageName($0).lowercased() == "sends" } }

    /// Opening a session fills its SENDS page with the purple aux tracks; closing it empties the page.
    private func checkSession() {
        guard !checkingSession else { return }
        checkingSession = true
        let controller = proTools
        positionQueue.async { [weak self] in
            let state = controller.sessionState()
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkingSession = false
                switch state {
                case .unknown: break
                case .open(let name):
                    self.closedReads = 0
                    if name != self.openSession { self.sessionOpened(name) }
                    self.syncSends()
                case .closed:
                    self.closedReads += 1
                    // Twice in a row, so a window being redrawn doesn't count.
                    if self.closedReads == 2 { self.sessionClosed() }
                }
            }
        }
    }

    private func sessionOpened(_ name: String) {
        openSession = name
        lastInsert = nil   // Undo belongs to the session it was done in
        replaceQuestion = nil
        UserDefaults.standard.set(true, forKey: Self.filledKey)
        colourFailures = 0
        sendsTick = 0
        // Pluginsert itself was restarted: keep the page as it was.
        if name == config.sendsSession && autoSends != nil { return }
        autoSends = nil
        config.sendsSession = name
        if let index = existingSendsPage, config.pages[index].contains(where: { $0 != nil }) {
            config.pages[index] = AppConfig.emptyPage
        }
    }

    private func sessionClosed() {
        openSession = nil
        lastInsert = nil
        replaceQuestion = nil
        autoSends = nil
        guard UserDefaults.standard.bool(forKey: Self.filledKey) else { return }
        UserDefaults.standard.set(false, forKey: Self.filledKey)
        config.sendsSession = ""
        auxChoices = nil
        guard let index = existingSendsPage, config.pages[index].contains(where: { $0 != nil }) else { return }
        config.pages[index] = AppConfig.emptyPage
        log(.info, "Session closed — SENDS page emptied")
    }

    /// Keeps the SENDS page in step with the session's purple aux tracks.
    private func syncSends() {
        // Every 3 s until filled, then every 12 s (a track can be coloured, renamed or deleted).
        sendsTick += 1
        guard !syncingSends, autoSends == nil || sendsTick % 4 == 0 else { return }
        syncingSends = true
        let session = openSession
        let purple = config.matching.sendTrackHueMin...config.matching.sendTrackHueMax
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let auxes = ProToolsScripting.auxTracks()
            DispatchQueue.main.async {
                guard let self else { return }
                self.syncingSends = false
                guard self.openSession == session, let session else { return }
                guard let auxes else {
                    self.colourFailures += 1
                    if self.colourFailures == 10 && self.autoSends == nil {
                        self.log(.warning, "Pro Tools didn't give the track colours — SENDS page not filled")
                    }
                    return
                }
                let wanted = auxes.filter { $0.hue.map(purple.contains) ?? false }
                    .map { $0.name.trimmingCharacters(in: .whitespaces) }
                self.applySends(wanted, session: session)
            }
        }
    }

    private func applySends(_ wanted: [String], session: String) {
        let before = autoSends
        guard before != wanted else { return }
        autoSends = wanted
        let index = sendsPageIndex()
        var pads = config.pages[index]
        let gone = Set(before ?? []).subtracting(wanted)
        for i in pads.indices where pads[i]?.padKind == .send && gone.contains(pads[i]?.menuPath ?? "") { pads[i] = nil }
        for name in wanted where !(before ?? []).contains(name) {
            if pads.contains(where: { $0?.padKind == .send && $0?.menuPath == name }) { continue }
            guard let free = pads.firstIndex(where: { $0 == nil }) else {
                log(.warning, "SENDS page is full (\(AppConfig.padsPerPage) pads) — not all purple aux tracks are on it")
                break
            }
            pads[free] = PluginSlot(name: name, kind: .send, menuPath: name, color: config.sendColour)
        }
        config.pages[index] = pads
        log(.success, wanted.isEmpty ? "No purple aux tracks in “\(session)” — SENDS page is empty"
            : "SENDS page, purple aux tracks of “\(session)”: " + wanted.joined(separator: ", "))
    }

    /// The iPad answered the aux picker: make the page from the ticked tracks (nil = cancel).
    func answerAuxPicker(tracks: Set<String>?) {
        guard var choices = auxChoices else { return }
        guard let tracks else { auxChoices = nil; return }
        for i in choices.indices { choices[i].include = tracks.contains(choices[i].track) }
        makeSendsPage(from: choices)
    }

    /// Makes (or replaces) the SENDS page from the ticked aux tracks.
    func makeSendsPage(from choices: [AuxChoice]) {
        auxChoices = nil
        let picked = choices.filter(\.include)
        guard !picked.isEmpty else {
            log(.warning, "No aux tracks ticked — SENDS page left unchanged")
            return
        }
        // Each pad is labelled with the aux track's name (user asked 2026-11-17) and sends by the aux track's own name
        // (that's how the send menu lists it reliably).
        var newPage = AppConfig.emptyPage
        let padColour = config.sendColour
        for (i, aux) in picked.prefix(AppConfig.padsPerPage).enumerated() {
            newPage[i] = PluginSlot(name: aux.track, kind: .send, menuPath: aux.track, color: padColour)
        }
        if picked.count > AppConfig.padsPerPage { log(.warning, "Only the first \(AppConfig.padsPerPage) sends fit on the SENDS page") }
        var updated = config   // changed in one go, so it's saved once
        updated.clearForSendsScan()
        let index = updated.pages.indices.first { updated.pageName($0).lowercased() == "sends" } ?? updated.pages.count
        if index == updated.pages.count { updated.insertPage(named: "SENDS", at: index) }
        updated.pages[index] = newPage
        updated.setPageName("SENDS", at: index)
        config = updated
        showPage(index)
        log(.success, "SENDS page: " + picked.map { "\($0.track) (\($0.input))" }.joined(separator: ", "))
    }

    /// Index of the SENDS page, creating it if needed.
    private func sendsPageIndex() -> Int {
        if let existing = config.pages.indices.first(where: { pageName($0).lowercased() == "sends" }) { return existing }
        config.pages.append(AppConfig.emptyPage)
        config.setPageName("SENDS", at: config.pages.count - 1)
        return config.pages.count - 1
    }

    /// Adds the aux tracks selected in Pro Tools to the SENDS page (in its free pads).
    func addSelectedAuxToSends() {
        guard !busy else { return }
        busy = true
        log(.info, "Adding the selected aux tracks to the SENDS page…")
        let controller = proTools
        worker.async { [weak self] in
            let result = Result { () throws -> [ProToolsController.AuxTrack] in
                let selected = Set(try controller.selectedTrackNames())
                guard !selected.isEmpty else { throw PTError.auxFailed("No tracks selected — select aux tracks in Pro Tools first") }
                return try controller.auxInputs(readColours: false).filter { selected.contains($0.track) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                switch result {
                case .success(let auxes) where !auxes.isEmpty:
                    let index = self.sendsPageIndex()
                    var page = self.config.pages[index]
                    var added: [String] = []
                    for aux in auxes {
                        if page.contains(where: { $0?.padKind == .send && $0?.menuPath.lowercased() == aux.track.lowercased() }) { continue }
                        guard let free = page.firstIndex(where: { $0 == nil }) else {
                            self.log(.warning, "SENDS page is full")
                            break
                        }
                        page[free] = PluginSlot(name: aux.track, kind: .send, menuPath: aux.track, color: self.config.sendColour)
                        added.append(aux.track)
                    }
                    self.config.pages[index] = page
                    self.showPage(index)
                    self.log(added.isEmpty ? .info : .success,
                             added.isEmpty ? "Those aux tracks are already on the SENDS page" : "Added to SENDS: " + added.joined(separator: ", "))
                case .success:
                    self.log(.warning, "None of the selected tracks is an aux track")
                case .failure(let error):
                    self.log(.error, error.localizedDescription)
                }
            }
        }
    }

    // MARK: SENDS page file

    private struct SendsFile: Codable {
        var name: String
        var pads: [PluginSlot?]
    }

    /// Where SENDS page files go: the Pro Tools session folder if known, else ~/Documents/Pro Tools.
    private func sendsFolder() -> URL {
        if let folder = proTools.sessionFolder() { return folder }
        let documents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Pro Tools")
        return FileManager.default.fileExists(atPath: documents.path) ? documents
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
    }

    /// Saves the SENDS page as a file, by default in the Pro Tools session folder.
    func saveSendsPage() {
        guard let index = config.pages.indices.first(where: { pageName($0).lowercased() == "sends" }) else {
            log(.warning, "There's no SENDS page to save")
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save SENDS Page"
        panel.directoryURL = sendsFolder()
        let session = proTools.sessionName().map { " – \($0)" } ?? ""
        panel.nameFieldStringValue = "Pluginsert SENDS\(session).json"
        panel.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(SendsFile(name: "SENDS", pads: config.pages[index]))
            try Bounded.run(5) { try data.write(to: url, options: .atomic) }
            log(.success, "SENDS page saved: \(url.path)")
        } catch {
            log(.error, "Couldn't save the SENDS page: \(error.localizedDescription)")
        }
    }

    /// Loads a SENDS page file, replacing the current SENDS page.
    func loadSendsPage() {
        let panel = NSOpenPanel()
        panel.title = "Load SENDS Page"
        panel.directoryURL = sendsFolder()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try JSONDecoder().decode(SendsFile.self, from: Bounded.run(5) { try Data(contentsOf: url) })
            let index = sendsPageIndex()
            let parts = AppConfig.split(file.pads)
            config.pages[index] = parts[0]
            showPage(index)
            if parts.count > 1 { log(.warning, "Only the first \(AppConfig.padsPerPage) sends fit on the SENDS page") }
            log(.success, "SENDS page loaded from \(url.lastPathComponent)")
        } catch {
            log(.error, "That isn't a Pluginsert SENDS page file (\(error.localizedDescription))")
        }
    }

    /// Saves a full diagnostics file (Pro Tools windows, Memory Locations, menus) and shows it.
    func saveFullDiagnostics() {
        log(.info, "Saving diagnostics from Pro Tools…")
        let controller = proTools
        worker.async { [weak self] in
            let result = Result { try controller.fullDiagnostics() }
            DispatchQueue.main.async {
                switch result {
                case .success(let text):
                    let path = ConfigStore.saveDiagnostic(text, name: "pluginsert-diagnostics.txt")
                    self?.log(.success, "Diagnostics saved: \(path) — shown in Finder")
                case .failure(let error):
                    let path = ConfigStore.saveDiagnostic("Failed: \(error.localizedDescription)", name: "pluginsert-diagnostics.txt")
                    self?.log(.error, "\(error.localizedDescription) (saved to \(path))")
                }
            }
        }
    }

    /// Opens the folder with Pluginsert's diagnostic files.
    func revealDiagnostics() {
        NSWorkspace.shared.open(ConfigStore.diagnostics)
    }

    /// Quits and reopens Pluginsert (macOS applies new permissions only after a restart).
    func restart() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; open \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }

    // MARK: New stereo aux

    /// Creates a stereo aux track and routes the outputs of the selected tracks to it.
    /// Asks for the new aux's name first (empty = Pro Tools names it).
    /// Opens the name sheet in the Pluginsert window.
    func askForAuxName() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        askingAuxName = true
    }

    /// Creates a stereo aux track named `name` (empty = Pro Tools names it) and routes
    /// the outputs of the selected tracks to it.
    func createAuxFromSelection(name: String?) {
        guard !busy else { return }
        busy = true
        log(.info, "Creating a stereo aux for the selected tracks…")
        let controller = proTools
        worker.async { [weak self] in
            let result = Result { () throws -> (aux: String, failures: [String], routed: [String]) in
                let selected = try controller.selectedTrackNames()
                guard !selected.isEmpty else { throw PTError.auxFailed("No tracks selected — select tracks in Pro Tools first") }
                let made = try controller.createStereoAux(named: name, routing: selected) { message in
                    DispatchQueue.main.async { self?.log(.warning, message) }
                }
                return (made.aux, made.failures, selected)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                switch result {
                case .success(let made):
                    let failed = Set(made.failures.map { $0.components(separatedBy: ":").first ?? "" })
                    let ok = made.routed.filter { !failed.contains($0) && $0 != made.aux }
                    self.log(.success, "New aux “\(made.aux)”\(ok.isEmpty ? "" : " ← " + ok.joined(separator: ", "))")
                    made.failures.forEach { self.log(.error, $0) }
                    self.refreshTracks()
                case .failure(let error):
                    self.log(.error, error.localizedDescription)
                }
            }
        }
    }

    // MARK: iPad page

    private func startRemote() {
        guard config.remoteEnabled else { return }
        if config.remoteToken.isEmpty {
            config.remoteToken = WebRemote.randomToken()
        }
        let remote = WebRemote(port: UInt16(clamping: config.remotePort))

        remote.handler = { [weak self] (_: String, path: String, query: [String: String]) -> WebRemote.Response in
            guard let self else {
                return (status: 500, contentType: "text/plain; charset=utf-8", body: Data())
            }
            return self.handleRemote(path: path, query: query)
        }
        do {
            try remote.start()
            webRemote = remote
            updateRemoteURL()
        } catch {
            remoteError = "Couldn't start on port \(config.remotePort) — is another copy of Pluginsert running? (\(error.localizedDescription))"
            log(.error, "iPad page couldn't start on port \(config.remotePort): \(error.localizedDescription) — quit any other copy of Pluginsert")
        }
    }

    private func updateRemoteURL() {
        guard webRemote != nil, let ip = WebRemote.localIPAddress() else {
            if remoteURL != nil { remoteURL = nil }
            return
        }
        let url = "http://\(ip):\(config.remotePort)/?t=\(config.remoteToken)"
        if url != remoteURL { remoteURL = url }
    }

    private func handleRemote(path: String, query: [String: String]) -> WebRemote.Response {
        if path == "/icon.png" { return (200, "image/png", WebRemote.icon(purple: config.purpleLook)) }
        guard query["t"] == config.remoteToken else {
            return (403, "text/plain; charset=utf-8", Data("Wrong link. Open the address shown in Pluginsert.".utf8))
        }
        lastRemoteHit = Date()
        switch path {
        case "/":
            return (200, "text/html; charset=utf-8", Data(WebRemote.page(purple: config.purpleLook).utf8))
        case "/state":
            break
        case "/pad":
            if let i = Int(query["i"] ?? ""), let plugin = slot(page: page, index: i), isPad(plugin, query["id"]) {
                insert(plugin, padIndex: i, asking: true)
            }
        case "/find":
            // Search on the iPad is its own; this only reads the pads of a type or page.
            return (200, "application/json", (try? JSONSerialization.data(withJSONObject: remoteFind(query))) ?? Data("{}".utf8))
        case "/insertFound":
            if let pad = remotePad(query["key"] ?? "") { insert(pad, padIndex: nil, slot: Int(query["slot"] ?? ""), asking: true) }
        case "/undo":
            // The id: a second tap mustn't undo the next thing.
            if query["id"] == undoID { undo() }
        case "/replace":
            if let question = replaceQuestion, query["id"] == question.id.uuidString { replaceSlot() }
        case "/keep":
            if let question = replaceQuestion, query["id"] == question.id.uuidString { keepSlot() }
        case "/movePad":
            if let from = Int(query["from"] ?? ""), let to = Int(query["to"] ?? "") {
                if let type = query["type"] { movePad(inType: type, id: UUID(uuidString: query["id"] ?? ""), from: from, to: to) }
                else if let pad = slot(page: page, index: from), isPad(pad, query["id"]) { movePad(from: from, to: to) }
            }
        case "/dropPad":
            // A search result dropped on a pad, a type button or a page tab.
            if let pad = remotePad(query["key"] ?? "") {
                let to = Int(query["to"] ?? "")
                if let type = query["type"] { place(pad, on: .type(type), page: 0, at: to) }
                else if let n = Int(query["page"] ?? "") { place(pad, on: .page, page: n, at: to) }
            }
        case "/pinPad":
            if let id = UUID(uuidString: query["id"] ?? "") { togglePin(id) }
        case "/starPad":
            if let id = UUID(uuidString: query["id"] ?? "") { toggleStar(id) }
        case "/deletePad":
            if let id = UUID(uuidString: query["id"] ?? "") { deletePad(id) }
        case "/page":
            if let n = Int(query["n"] ?? ""), config.pages.indices.contains(n) { page = n; showing = .page }
        case "/type":
            // The Mac window and every iPad show the same type or page. Text in the Mac's search field stays.
            if let type = query["name"], padTypes.contains(type) { showing = .type(type) }
        case "/slot":
            if let i = Int(query["i"] ?? "") { toggleSlot(i) }
        case "/key":
            if let key = TransportKey(rawValue: query["k"] ?? "") {
                if key == .click { toggleClick() }
                else if key == .nextMarker || key == .prevMarker { stepMarker(key == .nextMarker ? 1 : -1) }
                else {
                    DispatchQueue.global(qos: .userInteractive).async { TransportController.send(key) }
                }
            }
        case "/auxPicked":
            if query["cancel"] != nil { answerAuxPicker(tracks: nil) }
            else { answerAuxPicker(tracks: Set((query["tracks"] ?? "").components(separatedBy: "\n").filter { !$0.isEmpty })) }
        case "/aux":
            let name = (query["name"] ?? "").trimmingCharacters(in: .whitespaces)
            createAuxFromSelection(name: name.isEmpty ? nil : name)
        case "/markers":
            refreshMarkers()
        case "/tempo":
            let bpm = Double(query["bpm"] ?? "").flatMap { (20...999).contains($0) ? $0 : nil }
            let newMeter = (query["meter"] ?? "").isEmpty ? nil : query["meter"]
            // here=1: at the playhead (the iPad doesn't know the bar when the counter shows Min:Sec).
            let bar: Int? = query["here"] == "1" ? nil
                : (Int(query["bar"] ?? "").flatMap { (1...9999).contains($0) ? $0 : nil } ?? 1)
            whenIdle { [weak self] in self?.setTempo(bpm, meter: newMeter, bar: bar) }
        case "/locate":
            if let bar = Int(query["bar"] ?? ""), (1...9999).contains(bar) { whenIdle { [weak self] in self?.locate(bar, unit: .bars) } }
            else if let sec = Int(query["sec"] ?? ""), (0...86_400).contains(sec) { whenIdle { [weak self] in self?.locate(sec, unit: .seconds) } }
        case "/diag":
            // Writes pluginsert-diagnostics.txt (all Pro Tools windows) without showing Finder.
            let controller = proTools
            worker.async {
                let text = (try? controller.fullDiagnostics()) ?? "Failed to read Pro Tools"
                ConfigStore.saveDiagnosticQuietly(text, name: "pluginsert-diagnostics.txt")
            }
        case "/sessionEnd":
            measureSessionEnd()
        case "/marker":
            if let n = Int(query["n"] ?? "") { recallMarker(n) }
        case "/scroll":
            let dx = Int(Double(query["dx"] ?? "") ?? 0)
            let dy = Int(Double(query["dy"] ?? "") ?? 0)
            if dx != 0 || dy != 0 {
                DispatchQueue.global(qos: .userInteractive).async { TransportController.scrollEditWindow(dx: dx, dy: dy) }
            }
        default:
            return (404, "text/plain; charset=utf-8", Data("Not found".utf8))
        }
        let json = (try? JSONSerialization.data(withJSONObject: remoteState())) ?? Data("{}".utf8)
        return (200, "application/json", json)
    }

    /// The Mac may have switched pages just before a tap on the iPad: then it isn't that pad any more.
    private func isPad(_ pad: PluginSlot, _ id: String?) -> Bool { id == nil || id == pad.id.uuidString }

    private func remoteState() -> [String: Any] {
        var pads: [Any] = []
        for i in 0..<AppConfig.padsPerPage {
            if let plugin = slot(page: page, index: i) {
                let entry: [String: Any] = ["name": plugin.name, "color": plugin.color.hex, "light": plugin.color.isLight, "id": plugin.id.uuidString,
                                            "send": plugin.padKind == .send, "pinned": plugin.pinned == true,
                                            "starred": config.isStarred(plugin)]
                pads.append(entry)
            } else {
                pads.append(NSNull())
            }
        }
        var pageNames: [String] = []
        for i in config.pages.indices { pageNames.append(pageName(i)) }

        var state: [String: Any] = [:]
        state["page"] = page
        state["pages"] = pageNames
        if let sends = config.sendsPage { state["sends"] = ["page": sends, "color": config.sendColour.hex, "edge": config.sendColour.edge.hex, "light": config.sendColour.isLight] as [String: Any] }
        state["hidden"] = config.pages.indices.filter(config.isPluginPage)
        state["revision"] = configRevision
        state["purple"] = config.purpleLook
        if case .type(let type) = shown { state["type"] = type }
        state["pads"] = pads
        state["slotCount"] = AppConfig.insertCount
        state["sendsPage"] = isSendsPage
        if let auxChoices {
            state["auxChoices"] = auxChoices.map { ["track": $0.track, "input": $0.input, "include": $0.include] as [String: Any] }
        }
        if let pendingSlot { state["slot"] = pendingSlot } else { state["slot"] = NSNull() }
        if let busyPad { state["busyPad"] = busyPad } else { state["busyPad"] = NSNull() }
        let last = logEntries.last { !$0.message.hasPrefix("Settings: ") }
        state["message"] = last?.message ?? "Select tracks in Pro Tools, then tap a pad"
        state["level"] = last.map { "\($0.level)" } ?? "info"
        state["types"] = padTypes.map { ["name": $0, "color": (PluginType.colours[$0] ?? RGB(r: 82, g: 84, b: 88)).hex] }
        if let undoText { state["undo"] = ["id": undoID, "text": undoText] }
        if let q = replaceQuestion { state["question"] = ["id": q.id.uuidString, "text": q.text, "slot": q.slot] as [String: Any] }
        if let busyID { state["busyKey"] = busyID }
        state["inserted"] = insertsDone
        state["build"] = Self.launchID   // the iPad page reloads itself when this changes
        state["markers"] = markers.map { ["n": $0.number, "name": $0.name] as [String: Any] }
        if let tempo { state["tempo"] = tempo }
        if let position { state["position"] = position }
        if let positionBar { state["bar"] = positionBar }
        if let sessionEnd { state["end"] = sessionEnd }
        if let positionValue { state["pos"] = positionValue }
        if let positionUnit { state["unit"] = positionUnit.rawValue }
        state["busy"] = busy
        if let meter { state["meter"] = meter }
        if let ip = WebRemote.localIPAddress() { state["ipBase"] = "\(ip):\(config.remotePort)" }
        if let host = WebRemote.localHostName() { state["hostName"] = "\(host):\(config.remotePort)" }
        return state
    }

    // MARK: Diagnostics & log

    func dumpAXTree() {
        let controller = proTools
        writeDiagnostic(named: "protools-ui-dump.txt") { try controller.dumpMixWindow() }
    }

    /// Opens one insert menu on the first ticked track (or the first track) and records what appears.
    func probeInsertMenu() {
        guard let track = tracks.first(where: selectedTracks.contains) ?? tracks.first else {
            log(.warning, "No tracks found — open the Mix window first")
            return
        }
        let controller = proTools
        log(.info, "Probing the insert menu on \(track)… don't touch the mouse")
        writeDiagnostic(named: "protools-menu-probe.txt") { try controller.probeInsertMenu(track: track) }
    }

    /// Opens one send menu on the first selected (or first) track and records what's in it.
    func probeSendMenu() {
        let controller = proTools
        log(.info, "Probing a send menu… don't touch the mouse")
        writeDiagnostic(named: "protools-send-probe.txt") {
            var track = (try? controller.selectedTrackNames())?.first
            if track == nil { track = (try controller.trackNames() ?? []).first }
            guard let name = track else { throw PTError.mixWindowNotFound }
            return try controller.probeSendMenu(track: name)
        }
    }

    private func writeDiagnostic(named name: String, _ produce: @escaping () throws -> String) {
        worker.async { [weak self] in
            let result = Result { try produce() }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let text):
                    let url = ConfigStore.directory.appendingPathComponent(name)
                    do {
                        try FileManager.default.createDirectory(at: ConfigStore.directory, withIntermediateDirectories: true)
                        try text.write(to: url, atomically: true, encoding: .utf8)
                        self.log(.info, "Wrote \(url.path)")
                    } catch {
                        self.log(.error, "Couldn't write \(name): \(error.localizedDescription)")
                    }
                case .failure(let error):
                    self.log(.error, error.localizedDescription)
                }
            }
        }
    }

    func revealConfig() {
        NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.url])
    }

    func log(_ level: LogEntry.Level, _ message: String) {
        logEntries.append(LogEntry(level: level, message: message))
        if logEntries.count > 300 { logEntries.removeFirst(logEntries.count - 300) }
    }
}
