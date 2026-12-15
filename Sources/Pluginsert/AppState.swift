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
        didSet { ConfigStore.save(config); configDate = ConfigStore.modificationDate() }
    }
    /// When the settings file was last written or read here (to notice edits from the other Mac).
    private var configDate: Date?
    @Published var tracks: [String] = []
    /// Channels ticked in the Mac sidebar. When empty, inserts go to the tracks selected in Pro Tools.
    @Published var selectedTracks: Set<String> = []
    @Published var page = 0
    /// Insert slot chosen for the next plug-in only (0 = A … 9 = J); nil = first free slot.
    @Published var pendingSlot: Int? = nil
    @Published var proToolsRunning = false
    @Published var axTrusted = false
    @Published var busyPad: Int? = nil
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

    private(set) var busy = false {
        // A job is starting: any background track read in front of it on the worker gives up.
        didSet { AXElement.jobWaiting.set(busy) }
    }
    private var webRemote: WebRemote?
    private let worker = DispatchQueue(label: "Pluginsert.ProTools", qos: .userInitiated)
    private var timer: Timer?

    private var proTools: ProToolsController {
        var controller = ProToolsController(matching: config.matching, closePluginWindow: config.closePluginWindow)
        controller.preferUADNative = config.preferUADNative
        return controller
    }

    init() {
        config = ConfigStore.load()
        ConfigStore.save(config)   // first run with Google Drive: puts this Mac's settings there
        configDate = ConfigStore.modificationDate()
        startRemote()
        pollStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.pollStatus() }
        startPositionTimer()
        log(.info, "Settings: \(ConfigStore.url.path)")
    }

    // MARK: Status

    private var trackPoll = 0

    private func pollStatus() {
        // Settings changed on the other Mac (synced by Google Drive): load them.
        if let date = ConfigStore.modificationDate(), date != configDate {
            // Only take the new file once it reads cleanly (Drive may still be writing it);
            // otherwise try again on the next poll.
            if let fresh = ConfigStore.loadIfValid() {
                configDate = date
                config = fresh
                configDate = ConfigStore.modificationDate()
                log(.info, "Settings updated from Google Drive")
            }
        }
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
        config.pages[page][index] = slot
        // A new or edited pad gets looked up afresh next time.
        if let slot { config.learnedMenuPaths[AppConfig.learnKey(slot)] = nil }
    }

    func pageName(_ index: Int) -> String { config.pageName(index) }

    /// Drag-and-drop from the iPad: the pad at `from` swaps places with whatever is at `to`
    /// (a pad, or an empty spot) on the current page. Saved straight away.
    /// True when the current page is the SENDS page.
    var isSendsPage: Bool { pageName(page).lowercased() == "sends" }

    func movePad(from: Int, to: Int) {
        guard from != to, config.pages.indices.contains(page) else { return }
        var pads = config.pages[page]
        guard pads.indices.contains(from), pads.indices.contains(to), pads[from] != nil else { return }
        pads.swapAt(from, to)
        config.pages[page] = pads
        let name = pads[to]?.name ?? "Pad"
        log(.info, "Moved \(name) to spot \(to + 1)")
    }

    func renamePage(_ index: Int, to name: String) {
        config.setPageName(name, at: index)
    }

    func addPage() {
        config.pages.append(AppConfig.emptyPage)
        config.setPageName("", at: config.pages.count - 1)
        page = config.pages.count - 1
    }

    func removeCurrentPage() {
        guard config.pages.count > 1 else { return }
        let removed = page
        page = max(0, page - 1)
        config.pages.remove(at: removed)
        if config.pageNames.indices.contains(removed) { config.pageNames.remove(at: removed) }
    }

    /// Tapping a slot arms it for the next plug-in; tapping it again goes back to "first free".
    func toggleSlot(_ index: Int) {
        guard (0..<AppConfig.insertCount).contains(index) else { return }
        pendingSlot = pendingSlot == index ? nil : index
    }

    // MARK: Inserting

    /// Inserts on the ticked channels, or on the tracks selected in Pro Tools when none are ticked.
    func insert(_ plugin: PluginSlot, padIndex: Int?) {
        guard !busy else {
            log(.warning, "Still inserting — wait for the previous plug-in to finish")
            return
        }
        // The chosen slot applies to this plug-in only.
        let slot = pendingSlot
        pendingSlot = nil

        let ticked = tracks.filter(selectedTracks.contains)
        if !ticked.isEmpty {
            run(plugin, on: ticked, slot: slot, padIndex: padIndex)
            return
        }
        busy = true
        busyPad = padIndex
        let controller = proTools
        worker.async { [weak self] in
            let selected = (try? controller.selectedTrackNames()) ?? []
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyPad = nil
                guard !selected.isEmpty else {
                    self.log(.warning, "No tracks selected — select tracks in Pro Tools first")
                    return
                }
                self.run(plugin, on: selected, slot: slot, padIndex: padIndex)
            }
        }
    }

    private func run(_ plugin: PluginSlot, on targets: [String], slot: Int?, padIndex: Int?) {
        busy = true
        busyPad = padIndex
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
            for track in targets {
                do {
                    let result = try controller.insert(plugin, onTrack: track, slot: slot, knownPath: learned)
                    if let path = result.learnedPath, !path.isEmpty { learned = path }
                    done.append("\(track) [\(InsertSlot.letter(result.slot))]")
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
                if let learned, learned != known { self.config.learnedMenuPaths[key] = learned }
                if !done.isEmpty { self.log(.success, "\(label) done on \(done.joined(separator: ", ")) (\(took))") }
                failures.forEach { self.log(.error, $0) }
            }
        }
    }

    // MARK: Clearing pads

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
        config.pages[index] = AppConfig.emptyPage
        log(.success, "Cleared \(pageName(index))")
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
    func createSendsPage() {
        guard !busy else { return }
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
                case .failure(let error):
                    self.log(.error, error.localizedDescription)
                }
            }
        }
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
            guard let free = pads.firstIndex(where: { $0 == nil }) else { break }
            pads[free] = PluginSlot(name: name, kind: .send, menuPath: name, color: RGB(r: 56, g: 18, b: 80))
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
        let padColour = RGB(r: 56, g: 18, b: 80)
        for (i, aux) in picked.prefix(AppConfig.padsPerPage).enumerated() {
            newPage[i] = PluginSlot(name: aux.track, kind: .send, menuPath: aux.track, color: padColour)
        }
        // Replace an existing SENDS page rather than adding another.
        if let existing = config.pages.indices.first(where: { pageName($0).lowercased() == "sends" }) {
            config.pages[existing] = newPage
            config.setPageName("SENDS", at: existing)
            page = existing
        } else {
            config.pages.append(newPage)
            config.setPageName("SENDS", at: config.pages.count - 1)
            page = config.pages.count - 1
        }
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
                        page[free] = PluginSlot(name: aux.track, kind: .send, menuPath: aux.track, color: RGB(r: 56, g: 18, b: 80))
                        added.append(aux.track)
                    }
                    self.config.pages[index] = page
                    self.page = index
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
            try data.write(to: url, options: .atomic)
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
            let file = try JSONDecoder().decode(SendsFile.self, from: Data(contentsOf: url))
            let index = sendsPageIndex()
            config.pages[index] = AppConfig.normalized(file.pads)
            page = index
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
        if path == "/icon.png" { return (200, "image/png", WebRemote.iconPNG) }
        guard query["t"] == config.remoteToken else {
            return (403, "text/plain; charset=utf-8", Data("Wrong link. Open the address shown in Pluginsert.".utf8))
        }
        lastRemoteHit = Date()
        switch path {
        case "/":
            return (200, "text/html; charset=utf-8", Data(WebRemote.page.utf8))
        case "/state":
            break
        case "/pad":
            if let i = Int(query["i"] ?? ""), let plugin = slot(page: page, index: i) {
                insert(plugin, padIndex: i)
            }
        case "/movePad":
            if let from = Int(query["from"] ?? ""), let to = Int(query["to"] ?? "") { movePad(from: from, to: to) }
        case "/page":
            if let n = Int(query["n"] ?? ""), config.pages.indices.contains(n) { page = n }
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
        case "/addAuxToSends":
            whenIdle { [weak self] in self?.createSendsPage() }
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

    private func remoteState() -> [String: Any] {
        var pads: [Any] = []
        for i in 0..<AppConfig.padsPerPage {
            if let plugin = slot(page: page, index: i) {
                let entry: [String: Any] = ["name": plugin.name, "color": plugin.color.hex, "light": plugin.color.isLight,
                                            "send": plugin.padKind == .send]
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
        state["pads"] = pads
        state["slotCount"] = AppConfig.insertCount
        state["sendsPage"] = isSendsPage
        if let auxChoices {
            state["auxChoices"] = auxChoices.map { ["track": $0.track, "input": $0.input, "include": $0.include] as [String: Any] }
        }
        if let pendingSlot { state["slot"] = pendingSlot } else { state["slot"] = NSNull() }
        if let busyPad { state["busyPad"] = busyPad } else { state["busyPad"] = NSNull() }
        state["message"] = logEntries.last?.message ?? ""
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
        ConfigStore.save(config)
        NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.url])
    }

    func log(_ level: LogEntry.Level, _ message: String) {
        logEntries.append(LogEntry(level: level, message: message))
        if logEntries.count > 300 { logEntries.removeFirst(logEntries.count - 300) }
    }
}
