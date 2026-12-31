import AppKit
import ApplicationServices
import Foundation

enum PTError: LocalizedError {
    case accessibilityNotGranted
    case notRunning
    case mixWindowNotFound
    case trackNotFound(String)
    case noInsertButtons(String)
    case noFreeInsert(String)
    case noSendButtons(String)
    case noFreeSend(String)
    case slotUnavailable(String, Int)
    case menuDidNotOpen
    case clickOutsideTrack(String)
    case pluginChooserIsDialog
    case notInserted(String)
    case emptyMenuPath
    case menuItemNotFound(String, available: [String])
    case menuItemDisabled(String)
    case auxFailed(String)
    case tooSlow
    case menuOpen
    case slotUsed(String, Int, String)
    case notReplaced(String, Int, String)
    case slotChanged(String, Int, String)
    case notRemoved(String, Int, String)

    var errorDescription: String? {
        switch self {
        case .accessibilityNotGranted:
            return "Accessibility access not granted (System Settings › Privacy & Security › Accessibility)."
        case .notRunning:
            return "Pro Tools is not running."
        case .mixWindowNotFound:
            return "Open the Mix (⌘=) or Edit window in Pro Tools. If a message is open there, close it first."
        case .trackNotFound(let t):
            return "Track “\(t)” isn't visible in the Mix or Edit window."
        case .noInsertButtons(let t):
            return "No inserts showing on “\(t)”. Show View › Mix (or Edit) Window Views › Inserts A–E."
        case .noFreeInsert(let t):
            return "No free insert on “\(t)” in the visible insert views."
        case .noSendButtons(let t):
            return "No sends showing on “\(t)”. Show View › Mix (or Edit) Window Views › Sends A–E."
        case .noFreeSend(let t):
            return "No free send on “\(t)” in the visible send views."
        case .slotUnavailable(let t, let slot):
            return "Insert \(InsertSlot.letter(slot)) isn't visible on “\(t)” (show Inserts F–J for slots F–J)."
        case .menuDidNotOpen:
            return "The insert menu did not open."
        case .notInserted(let name):
            return "Clicked “\(name)” but the insert slot stayed empty."
        case .pluginChooserIsDialog:
            return "Pro Tools opened its plug-in chooser as a window — choose Tools › Save Diagnostics for Support and send the result so this can be supported."
        case .clickOutsideTrack(let t):
            return "Didn't click: the insert button's reported position isn't inside “\(t)” in the Mix window."
        case .emptyMenuPath:
            return "This pad has no menu path."
        case .menuItemNotFound(let name, let available):
            let list = available.prefix(25).joined(separator: ", ")
            return "Menu item “\(name)” not found. Available here: \(list)\(available.count > 25 ? ", …" : "")"
        case .tooSlow:
            return "Pro Tools answered too slowly to read its plug-in menu — stop playback and try again."
        case .menuOpen:
            return "A menu is open in Pro Tools. Close it, then try again."
        case .slotUsed(let t, let slot, let name):
            return "Insert \(InsertSlot.letter(slot)) on “\(t)” has \(name) in it now — nothing was replaced. Try again."
        case .notReplaced(let t, let slot, let name):
            return "Insert \(InsertSlot.letter(slot)) on “\(t)” still has \(name) — it wasn't replaced."
        case .slotChanged(let t, let slot, let name):
            return name.isEmpty ? "Insert \(InsertSlot.letter(slot)) on “\(t)” is already empty."
                                : "Insert \(InsertSlot.letter(slot)) on “\(t)” has \(name) in it now — left alone."
        case .notRemoved(let t, let slot, let name):
            return "\(name) is still in insert \(InsertSlot.letter(slot)) on “\(t)”."
        case .auxFailed(let message):
            return message
        case .menuItemDisabled(let name):
            return "“\(name)” is disabled in the menu (wrong channel format for this track?)."
        }
    }
}

/// Drives Pro Tools through its accessibility (UI) tree, the same way tools like
/// SoundFlow do: find the channel strip in the Mix window, open an insert
/// selector, and walk the plug-in menu. Stateless; create one per operation.
/// All methods block and must be called off the main thread.
struct ProToolsController {
    /// Which kind of slot this operation works on; set per pad.
    var kind: PadKind = .plugin
    static let bundleID = "com.avid.ProTools"
    /// Where the last tempo/meter dialog put its event ("  57| 1| 000"); only used on the worker queue.
    static var lastConductorLocation: String?

    var matching: AXMatching
    var closePluginWindow: Bool
    /// Look for the native UADx version of a UAD plug-in first.
    var preferUADNative = false

    /// Whether a pad's plug-in name is a UAD plug-in (e.g. "UAD UA 1176 Rev A", "uaudio_la2a").
    static func isUAD(_ name: String) -> Bool {
        let l = name.lowercased()
        return l.contains("uad") || l.contains("uaudio")
    }

    struct InsertResult {
        let slot: Int
        let menuItem: String
        /// Where the plug-in was found below the "plugin" menu, e.g. ["Dynamics", "BF-76 (mono)"].
        /// Remembered so the next insert can go straight there.
        let learnedPath: [String]?
        /// The plug-in that was in the slot before, if any.
        let replaced: String?
        /// What Pro Tools shows in the slot now; nil when it can't be read. Undo checks it's still there.
        let contents: String?
    }

    struct Strip {
        let name: String
        let element: AXElement
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static var runningApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
            ?? NSWorkspace.shared.runningApplications.first { $0.localizedName?.hasPrefix("Pro Tools") == true }
    }

    // MARK: Tracks

    /// `background`: give up as soon as a plug-in job is waiting (returns nil).
    func trackNames(background: Bool = false) throws -> [String]? {
        let (_, app) = try application()
        let windows = workWindows(app)
        guard !windows.isEmpty else { throw PTError.mixWindowNotFound }
        let stop: (() -> Bool)? = background ? { AXElement.jobWaiting.get() } : nil
        for window in windows {
            let names = strips(in: window, stop: stop).map(\.name)
            if let stop, stop() { return nil }
            if !names.isEmpty { return names }
        }
        return []
    }

    /// macOS ignores a plain activate() from an app that isn't in front itself (e.g. a tap on the
    /// iPad while another app is in front); setting it through Accessibility works.
    static func bringToFront(_ running: NSRunningApplication) {
        AXElement(ref: AXUIElementCreateApplication(running.processIdentifier)).set(kAXFrontmostAttribute, kCFBooleanTrue)
        running.activate(options: [.activateIgnoringOtherApps])
    }

    private func application() throws -> (NSRunningApplication, AXElement) {
        guard Self.isTrusted else { throw PTError.accessibilityNotGranted }
        guard let running = Self.runningApp else { throw PTError.notRunning }
        let app = AXElement(ref: AXUIElementCreateApplication(running.processIdentifier))
        app.setTimeout(3)
        return (running, app)
    }

    /// The Mix and Edit windows, whichever is in front first.
    private func workWindows(_ app: AXElement) -> [AXElement] {
        let all = app.windows.filter {
            $0.title.hasPrefix(matching.mixWindowPrefix) || $0.title.hasPrefix(matching.editWindowPrefix)
        }
        guard let front = app.element(kAXMainWindowAttribute) ?? app.element(kAXFocusedWindowAttribute) else { return all }
        return all.filter { $0.isSame(as: front) } + all.filter { !$0.isSame(as: front) }
    }

    private func mixWindow(_ app: AXElement) throws -> AXElement {
        guard let window = workWindows(app).first else { throw PTError.mixWindowNotFound }
        return window
    }

    private var selectorKeyword: String {
        kind == .send ? matching.sendSelectorKeyword : matching.insertSelectorKeyword
    }

    private var assignmentKeyword: String {
        kind == .send ? matching.sendAssignmentKeyword : matching.insertAssignmentKeyword
    }

    /// Channel strips are AXGroups titled "<track name> - <kind> Track".
    /// The elements that hold the channel strips, per window title. Walking a whole Mix window
    /// costs thousands of AX calls (very slow when Pro Tools is busy); re-reading only these
    /// containers' children is a handful. Only touched on the worker queue.
    private static var stripContainers: [String: [AXElement]] = [:]

    /// Roles that never hold channel strips: don't look inside them. The Track/Group lists alone
    /// are hundreds of rows × cells, and every element costs Pro Tools a main-thread round trip.
    private static let leafRoles: Set<String> = [
        "AXTable", "AXOutline", "AXList", "AXRow", "AXColumn", "AXCell", "AXButton", "AXStaticText",
        "AXTextField", "AXTextArea", "AXSlider", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXImage", "AXValueIndicator", "AXScrollBar", "AXIncrementor", "AXMenu",
        "AXMenuBar", "AXMenuItem", "AXDisclosureTriangle", "AXLevelIndicator", "AXProgressIndicator",
    ]

    /// Full search for strip groups: one role read per element, title only for groups,
    /// never inside strips or leaf controls.
    private static func findStrips(in window: AXElement, suffixes: [String], stop: (() -> Bool)?) -> [AXElement] {
        var found: [AXElement] = []
        func isStrip(_ role: String, _ rawTitle: String) -> Bool {
            guard role == kAXGroupRole else { return false }
            let title = rawTitle.trimmingCharacters(in: .whitespaces).lowercased()
            return suffixes.contains { title.hasSuffix($0) } || (title.contains(" - ") && title.hasSuffix(" track"))
        }
        // Pro Tools 26 keeps the strips directly under the window: one level is enough.
        var inner: [AXElement] = []
        for child in window.children {
            if let stop, stop() { return found }
            let info = child.roleAndTitle
            if isStrip(info.role, info.title) { found.append(child) }
            else if !leafRoles.contains(info.role) { inner.append(child) }
        }
        if !found.isEmpty { return found }
        func walk(_ element: AXElement, depth: Int) {
            for child in element.children {
                if let stop, stop() { return }
                let info = child.roleAndTitle
                if isStrip(info.role, info.title) { found.append(child); continue }
                if depth < 6 && !leafRoles.contains(info.role) { walk(child, depth: depth + 1) }
            }
        }
        inner.forEach { walk($0, depth: 2) }
        return found
    }

    private func strips(in window: AXElement, stop: (() -> Bool)? = nil) -> [Strip] {
        let suffixes = matching.stripTitleSuffixes.map { $0.lowercased() }
        let isStrip: (AXElement) -> Bool = { element in
            let info = element.roleAndTitle
            guard info.role == kAXGroupRole else { return false }
            let title = info.title.trimmingCharacters(in: .whitespaces).lowercased()
            // Known kinds, plus any "<name> - <something> Track" (e.g. "Aux Input Track").
            return suffixes.contains { title.hasSuffix($0) } || (title.contains(" - ") && title.hasSuffix(" track"))
        }
        let key = window.title
        var groups: [AXElement] = []
        if let containers = Self.stripContainers[key] {
            groups = containers.flatMap { $0.children.filter(isStrip) }
        }
        if groups.isEmpty {
            groups = Self.findStrips(in: window, suffixes: suffixes, stop: stop)
            if !(stop?() ?? false) {
                var parents: [AXElement] = []
                for g in groups {
                    if let p = g.element(kAXParentAttribute), !parents.contains(where: { $0.isSame(as: p) }) { parents.append(p) }
                }
                Self.stripContainers[key] = parents.isEmpty ? nil : parents
            }
        }
        return groups.compactMap { group in
            let title = group.title.trimmingCharacters(in: .whitespaces)
            guard let dash = title.range(of: " - ", options: .backwards) else { return nil }
            return Strip(name: title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces), element: group)
        }
    }

    // MARK: Pro Tools selection

    /// Tracks currently selected in Pro Tools. The channel strips carry no selection
    /// state, so this reads the highlighted rows of the Tracks list (Mix or Edit window).
    func selectedTrackNames() throws -> [String] {
        let (_, app) = try application()
        // The Track List names the selected tracks by itself: no need to read every strip.
        let windows = workWindows(app)
        for window in windows {
            for table in trackTables(in: window) where table.title == "Track List" {
                let found = selectedRows(of: table).compactMap(rowTrackName)
                if !found.isEmpty { return found }
            }
        }
        let names = try trackNames() ?? []
        var selected = Set<String>()
        for window in windows {
            for table in trackTables(in: window) {
                for row in selectedRows(of: table) {
                    let texts = rowTexts(row)
                    if let name = names.first(where: { texts.contains($0) }) { selected.insert(name) }
                }
            }
            if !selected.isEmpty { break }
        }
        return names.filter(selected.contains)
    }

    /// Tracks list cells read like "Selected. Audio 2 - Audio Track" or "Shown. Audio 2";
    /// strip the state words and the track type to get "Audio 2".
    static func trackName(fromListText text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let states = ["Selected. ", "Shown. ", "Hidden. ", "Inactive. ", "Active. "]
        var stripped = true
        while stripped {
            stripped = false
            for state in states where t.hasPrefix(state) {
                t.removeFirst(state.count)
                stripped = true
            }
        }
        if let dash = t.range(of: " - ", options: .backwards),
           t[dash.upperBound...].trimmingCharacters(in: .whitespaces).hasSuffix("Track") {
            t = String(t[..<dash.lowerBound])
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private func trackTables(in window: AXElement) -> [AXElement] {
        let isTable: (AXElement) -> Bool = { [kAXTableRole, kAXOutlineRole].contains($0.role) }
        // Directly under the window in Pro Tools 26; a full search reads thousands of elements.
        let direct = window.children.filter(isTable)
        return direct.isEmpty ? window.findAll(maxDepth: 6, descendIntoMatches: false, where: isTable) : direct
    }

    /// The track a Track List row stands for; nil for hidden tracks (they have no strip to work on).
    private func rowTrackName(_ row: AXElement) -> String? {
        let texts = row.findAll(maxDepth: 4) { _ in true }.map { e -> String in
            let t = e.title
            return (t.isEmpty ? e.valueString : t).trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        if texts.contains(where: { $0.hasPrefix("Hidden. ") }) { return nil }
        // "ALBUM - Audio Track" is the full name; "Shown. ALBUM" also works.
        let full = texts.first { $0.contains(" - ") && $0.hasSuffix("Track") } ?? texts.first { $0.contains(". ") }
        return full.map(Self.trackName(fromListText:)).flatMap { $0.isEmpty ? nil : $0 }
    }

    private func selectedRows(of table: AXElement) -> [AXElement] {
        if let rows = table.value(kAXSelectedRowsAttribute) as? [AXUIElement], !rows.isEmpty {
            return rows.map(AXElement.init)
        }
        let rows = (table.value(kAXRowsAttribute) as? [AXUIElement])?.map(AXElement.init) ?? []
        return rows.filter { ($0.value(kAXSelectedAttribute) as? Bool) == true }
    }

    private func rowTexts(_ row: AXElement) -> Set<String> {
        var texts = Set<String>()
        func add(_ e: AXElement) {
            for t in [e.title, e.valueString, e.axDescription] where !t.isEmpty {
                texts.insert(t.trimmingCharacters(in: .whitespacesAndNewlines))
                texts.insert(Self.trackName(fromListText: t))
            }
        }
        add(row)
        row.findAll(maxDepth: 4) { _ in true }.forEach(add)
        return texts
    }

    // MARK: Open menus

    /// Throws when a menu is open in Pro Tools: working under it can hang Pro Tools.
    private func checkNoMenu(_ app: AXElement) throws {
        if findOpenMenu(app) != nil { throw PTError.menuOpen }
    }

    /// Closes a menu left open in Pro Tools, which must be the front app (Escape goes there).
    func closeOpenMenu() {
        guard let (running, app) = try? application(), running.isActive else { return }
        app.setTimeout(0.5)
        guard findOpenMenu(app) != nil else { return }
        closeMenus(app)
        Thread.sleep(forTimeInterval: 0.2)
    }

    // MARK: Insert

    /// Inserts `plugin` on `track`. `slot` nil means the first free insert.
    /// Returns the insert index used (0 = A) and the menu item that was clicked.
    /// `mayReplace`: the plug-in that may be replaced; anything else in the slot stops the insert.
    /// Without it (`.anything`) a used slot is replaced.
    @discardableResult
    func insert(_ plugin: PluginSlot, onTrack track: String, slot requestedSlot: Int?,
                knownPath: [String]? = nil, mayReplace: Replacing = .anything) throws -> InsertResult {
        if plugin.padKind != kind {
            var forPad = self
            forPad.kind = plugin.padKind
            return try forPad.insert(plugin, onTrack: track, slot: requestedSlot, knownPath: knownPath, mayReplace: mayReplace)
        }
        let path = plugin.pathComponents
        guard !path.isEmpty else { throw PTError.emptyMenuPath }
        // Older versions remembered blank names; those lead nowhere.
        let knownPath = knownPath.flatMap { $0.isEmpty || $0.contains("") ? nil : $0 }
        var mark = Date()
        var steps: [String] = []
        func step(_ name: String) {
            steps.append("\(name) \(String(format: "%.2f", Date().timeIntervalSince(mark)))s")
            mark = Date()
        }
        defer { step("end"); Self.recordTiming("\(plugin.name) → \(track): " + steps.joined(separator: ", ")) }

        let (running, app) = try application()
        try checkNoMenu(app)
        if !running.isActive {
            Self.bringToFront(running)
            _ = poll(timeout: 0.5, interval: 0.02) { running.isActive ? true : nil }
            Thread.sleep(forTimeInterval: 0.05)
        }

        let target = try findSlots(of: track, app: app)
        let mix = target.window
        let strip = target.strip
        let selectors = target.selectors
        bringToFront(mix)
        let assignments = buttons(in: strip, keyword: assignmentKeyword)

        let slot: Int
        if let requestedSlot {
            guard requestedSlot < selectors.count else { throw PTError.slotUnavailable(track, requestedSlot) }
            slot = requestedSlot
        } else {
            guard let free = selectors.indices.first(where: {
                !isOccupied($0, selectors: selectors, assignments: assignments)
            }) else { throw kind == .send ? PTError.noFreeSend(track) : PTError.noFreeInsert(track) }
            slot = free
        }

        step("find slot")
        let windowsBefore = app.windows
        let assignment = slot < assignments.count ? assignments[slot] : nil
        let slotIsFree = !isOccupied(slot, selectors: selectors, assignments: assignments)
        let before = slotIsFree ? nil : contents(slot, selectors: selectors, assignments: assignments)
        if case .only(let name) = mayReplace, let before, before != name { throw PTError.slotUsed(track, slot, before) }
        let menu = try openMenu(selector: selectors[slot], assignment: slotIsFree ? assignment : nil,
                                strip: strip, mix: mix, app: app) { menu in
            path.count == 1 ? !availableRoots(in: menu).isEmpty || isPluginList(menu)
                            : bestMatch(path[0], in: menuItems(menu), fuzzy: true) != nil
        }
        step("open menu")
        let chain: [String]
        do {
            chain = kind == .send && path.count == 1
                ? try chooseSend(path[0], in: menu, app: app)
                : try choose(path, in: menu, app: app, knownPath: knownPath)
        } catch {
            closeMenus(app)
            throw error
        }
        step("pick plug-in")
        let clicked = chain.last ?? ""
        // Send menus differ between mono and stereo tracks, so don't remember a path for them.
        let learned: [String]? = path.count == 1 && kind != .send ? Array(chain.dropFirst()) : nil
        closeMenus(app)
        // Check Pro Tools actually filled the slot.
        if let assignment {
            let empties = Set((matching.emptyInsertValues + ["", "unassigned", "no send"]).map { $0.lowercased() })
            let filled = poll(timeout: 2.0, interval: 0.02) { () -> Bool? in
                empties.contains(assignment.valueString.trimmingCharacters(in: .whitespaces).lowercased()) ? nil : true
            }
            if filled == nil { throw PTError.notInserted(clicked) }
            // A used slot is never empty, so also see that the plug-in changed (unless it's the same one again).
            if let before, !sameName(before, clicked) {
                let changed = poll(timeout: 2.0, interval: 0.02) { () -> Bool? in
                    let now = assignment.valueString.trimmingCharacters(in: .whitespaces)
                    return now == before || empties.contains(now.lowercased()) ? nil : true
                }
                if changed == nil { throw PTError.notReplaced(track, slot, before) }
            }
        }
        if closePluginWindow { closeNewWindows(app, before: windowsBefore) }
        return InsertResult(slot: slot, menuItem: clicked, learnedPath: learned, replaced: before,
                            contents: assignment?.valueString.trimmingCharacters(in: .whitespaces))
    }

    enum Replacing {
        case anything
        /// This plug-in, or with nil none at all.
        case only(String?)
    }

    /// The track's strip and insert (or send) selectors, in whichever of the Mix/Edit windows
    /// is in front; falls back to the other.
    private func findSlots(of track: String, app: AXElement) throws -> (window: AXElement, strip: Strip, selectors: [AXElement]) {
        let windows = workWindows(app)
        guard !windows.isEmpty else { throw PTError.mixWindowNotFound }
        var sawTrack = false
        for window in windows {
            guard let strip = strips(in: window).first(where: { $0.name == track }) else { continue }
            sawTrack = true
            let found = buttons(in: strip, keyword: selectorKeyword)
            if !found.isEmpty { return (window, strip, found) }
        }
        if !sawTrack { throw PTError.trackNotFound(track) }
        throw kind == .send ? PTError.noSendButtons(track) : PTError.noInsertButtons(track)
    }

    private func contents(_ slot: Int, selectors: [AXElement], assignments: [AXElement]) -> String {
        (slot < assignments.count ? assignments[slot] : selectors[slot]).valueString.trimmingCharacters(in: .whitespaces)
    }

    /// Pro Tools may show less of the name in the slot than in the menu.
    private func sameName(_ shown: String, _ menuItem: String) -> Bool {
        let a = PluginScanner.key(normalized(shown)), b = PluginScanner.key(normalized(menuItem))
        return !a.isEmpty && !b.isEmpty && (a.hasPrefix(b) || b.hasPrefix(a))
    }

    /// The plug-in in insert `slot`, nil when it's empty. Only reads: Pro Tools stays where it is.
    func pluginInSlot(_ slot: Int, onTrack track: String) throws -> String? {
        let (_, app) = try application()
        let target = try findSlots(of: track, app: app)
        guard slot < target.selectors.count else { throw PTError.slotUnavailable(track, slot) }
        let assignments = buttons(in: target.strip, keyword: assignmentKeyword)
        guard isOccupied(slot, selectors: target.selectors, assignments: assignments) else { return nil }
        return contents(slot, selectors: target.selectors, assignments: assignments)
    }

    /// Empties insert `slot` with the menu's "no insert" (Pro Tools' own Undo doesn't cover plug-ins),
    /// but only while `expected` is still in it.
    func removePlugin(fromSlot slot: Int, onTrack track: String, expected: String) throws {
        let (running, app) = try application()
        try checkNoMenu(app)
        let target = try findSlots(of: track, app: app)
        guard slot < target.selectors.count else { throw PTError.slotUnavailable(track, slot) }
        let assignments = buttons(in: target.strip, keyword: assignmentKeyword)
        func now() -> String? {
            isOccupied(slot, selectors: target.selectors, assignments: assignments)
                ? contents(slot, selectors: target.selectors, assignments: assignments) : nil
        }
        guard now() == expected else { throw PTError.slotChanged(track, slot, now() ?? "") }
        if !running.isActive {
            Self.bringToFront(running)
            _ = poll(timeout: 0.5, interval: 0.02) { running.isActive ? true : nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
        bringToFront(target.window)
        func noInsert(_ menu: AXElement) -> AXElement? { bestMatch("no insert", in: menuItems(menu), fuzzy: false) }
        let menu = try openMenu(selector: target.selectors[slot], assignment: nil, strip: target.strip,
                                mix: target.window, app: app) { noInsert($0) != nil }
        defer { closeMenus(app) }
        guard let item = noInsert(menu) else { throw PTError.menuItemNotFound("no insert", available: menuItems(menu).map(\.title)) }
        _ = try pressChain([item], app: app)
        guard poll(timeout: 2.0, interval: 0.02, until: { now() == nil ? true : nil }) != nil else {
            throw PTError.notRemoved(track, slot, expected)
        }
    }

    /// Plug-in windows left open from earlier inserts can sit in front of the Mix
    /// window and stop the insert menu from opening, so bring the Mix window forward.
    private func bringToFront(_ mix: AXElement) {
        if (mix.value(kAXMainAttribute) as? Bool) == true { return }
        mix.perform("AXRaise")
        mix.set(kAXMainAttribute, kCFBooleanTrue)
        mix.set(kAXFocusedAttribute, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.08)
    }

    private func buttons(in strip: Strip, keyword: String) -> [AXElement] {
        let key = keyword.lowercased()
        guard !key.isEmpty else { return [] }
        // They sit in the strip's "Inserts A-E" / "Sends A-E" groups: read only those.
        var direct: [AXElement] = []
        for child in strip.element.children {
            let info = child.roleAndTitle
            guard info.role == kAXGroupRole, info.title.lowercased().hasPrefix(kind == .send ? "sends" : "inserts") else { continue }
            direct += child.children.filter {
                let b = $0.roleAndTitle
                return b.role == kAXButtonRole && b.title.lowercased().contains(key)
            }
        }
        if !direct.isEmpty { return direct }
        return strip.element.findAll(maxDepth: 6) { element in
            element.role == kAXButtonRole
                && (element.title.lowercased().contains(key) || element.axDescription.lowercased().contains(key))
        }
    }

    private func isOccupied(_ index: Int, selectors: [AXElement], assignments: [AXElement]) -> Bool {
        let element = index < assignments.count ? assignments[index] : selectors[index]
        let value = element.valueString.trimmingCharacters(in: .whitespaces).lowercased()
        let empties = Set((matching.emptyInsertValues + ["", "unassigned", "no send", "no insert"]).map { $0.lowercased() })
        let keywords = [matching.insertSelectorKeyword, matching.insertAssignmentKeyword,
                        matching.sendSelectorKeyword, matching.sendAssignmentKeyword].map { $0.lowercased() }
        if empties.contains(value) || Int(value) != nil { return false }
        return !keywords.contains { !$0.isEmpty && value.contains($0) }
    }

    // MARK: Menus

    /// Ways to open an insert's plug-in menu, tried in order. Pro Tools 26 lists
    /// AXShowMenu on the selector. Screen coordinates it reports aren't reliable,
    /// so no mouse clicks. Pressing the assignment button is only offered for an
    /// empty slot; on a used one it would open the plug-in window instead.
    private func menuAttempts(selector: AXElement, assignment: AXElement?) -> [(name: String, element: AXElement, action: String)] {
        var attempts: [(name: String, element: AXElement, action: String)]
        if kind == .send {
            // On a send, "show menu" opens the which-sends-to-display menu (All / None / Send A…);
            // a plain press opens the destination menu.
            attempts = [("selector AXPress", selector, kAXPressAction)]
            if let assignment { attempts.append(("assignment AXPress", assignment, kAXPressAction)) }
            attempts.append(("selector AXShowMenu", selector, "AXShowMenu"))
            if let assignment { attempts.append(("assignment AXShowMenu", assignment, "AXShowMenu")) }
        } else {
            attempts = [
                ("selector AXShowMenu", selector, "AXShowMenu"),
                ("selector AXPress", selector, kAXPressAction),
            ]
            if let assignment {
                attempts += [
                    ("assignment AXShowMenu", assignment, "AXShowMenu"),
                    ("assignment AXPress", assignment, kAXPressAction),
                ]
            }
        }
        return attempts.filter { $0.element.actionNames.contains($0.action) }
    }

    /// Opens the slot's menu, trying each way in turn. A menu that doesn't have what
    /// we need (e.g. the send-view menu "All / None / Send A…") is closed and the next way tried.
    private func openMenu(selector: AXElement, assignment: AXElement?, strip: Strip, mix: AXElement,
                          app: AXElement, isUseful: (AXElement) -> Bool) throws -> AXElement {
        var wrongMenu: [String] = []
        func check(_ menu: AXElement) -> AXElement? {
            if isUseful(menu) { return menu }
            wrongMenu = menuItems(menu).map(\.title)
            ConfigStore.saveDiagnosticQuietly("\(Date()) \(strip.name)\n"
                + titledItems(menu).map { "\($0.title)  enabled=\($0.element.isEnabled)" }.joined(separator: "\n"),
                name: "pluginsert-wrong-menu.txt")
            closeMenus(app)
            Thread.sleep(forTimeInterval: 0.15)
            return nil
        }
        for attempt in menuAttempts(selector: selector, assignment: assignment) {
            let before = app.windows
            // Showing a pop-up blocks until the menu closes, so barely wait on it.
            attempt.element.setTimeout(0.12)
            attempt.element.perform(attempt.action)
            if let menu = poll(timeout: matching.menuTimeout, interval: 0.02, until: { newMenu(app, before: before) }),
               let useful = check(menu) {
                return useful
            }
        }
        // Last resort: a real click on the selector, as you would do by hand.
        let before = app.windows
        if try clickSelector(selector, strip: strip, mix: mix),
           let menu = poll(timeout: matching.menuTimeout, until: { newMenu(app, before: before) }),
           let useful = check(menu) {
            return useful
        }
        if !wrongMenu.isEmpty {
            throw PTError.menuItemNotFound(rootMenuNames.first ?? "menu", available: wrongMenu)
        }
        throw PTError.menuDidNotOpen
    }

    /// Clicks the centre of the insert selector, but only after checking the point
    /// lies inside this track's strip and the Mix window, with the Mix window in front.
    @discardableResult
    private func clickSelector(_ selector: AXElement, strip: Strip, mix: AXElement) throws -> Bool {
        guard let frame = selector.frame, let stripFrame = strip.element.frame, let mixFrame = mix.frame else { return false }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard frame.width > 0, frame.height > 0, stripFrame.contains(point), mixFrame.contains(point) else {
            throw PTError.clickOutsideTrack(strip.name)
        }
        mix.perform("AXRaise")
        Thread.sleep(forTimeInterval: 0.15)
        SyntheticInput.click(at: point)
        return true
    }

    /// Pro Tools 26 shows the insert menu as an untitled dialog window whose
    /// children are menu items, with each submenu nested as another dialog.
    /// Older versions use a regular AXMenu.
    private func isMenuContainer(_ element: AXElement) -> Bool {
        if element.role == kAXMenuRole { return true }
        guard element.role == kAXWindowRole, element.subrole == "AXDialog" else { return false }
        guard element.children.contains(where: { $0.role == kAXMenuItemRole }) else { return false }
        Self.menusAreDialogs = true
        return true
    }

    private func newMenu(_ app: AXElement, before: [AXElement]) -> AXElement? {
        for window in app.windows where !before.contains(where: { $0.isSame(as: window) }) {
            if isMenuContainer(window) { return window }
        }
        return findOpenMenu(app)
    }

    /// Set once a Pro Tools 26 style menu (a dialog window) has been seen.
    private static var menusAreDialogs = false

    private func findOpenMenu(_ app: AXElement) -> AXElement? {
        var others: [(AXElement, String)] = []
        for child in app.children {
            let info = child.roleAndTitle
            if info.role == kAXMenuBarRole { continue }
            if info.role == kAXMenuRole { return child }
            if info.title.isEmpty && isMenuContainer(child) { return child }
            others.append((child, info.title))
        }
        // Searching inside every open plug-in window is slow, and never needed when menus are dialogs.
        for (child, title) in Self.menusAreDialogs ? [] : others {
            let isMainWindow = title.hasPrefix(matching.mixWindowPrefix) || title.hasPrefix("Edit:")
            if isMainWindow {
                if let menu = child.children.first(where: { $0.role == kAXMenuRole }) { return menu }
            } else if let menu = child.findAll(maxDepth: 3, descendIntoMatches: false, where: { $0.role == kAXMenuRole }).first {
                return menu
            }
        }
        if let focused = app.element(kAXFocusedUIElementAttribute) {
            if focused.role == kAXMenuRole { return focused }
            if focused.role == kAXMenuItemRole, let parent = focused.element(kAXParentAttribute), isMenuContainer(parent) {
                return parent
            }
        }
        return nil
    }

    private func closeMenus(_ app: AXElement) {
        // Only send Escape while a menu is open: in Pro Tools, Esc otherwise cycles edit tools.
        for _ in 0..<4 {
            guard findOpenMenu(app) != nil else { return }
            SyntheticInput.escape()
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    /// Finds the item and clicks it. Returns the titles of the menu items clicked through.
    private func choose(_ path: [String], in menu: AXElement, app: AXElement, knownPath: [String]?) throws -> [String] {
        if path.count == 1 {
            func go(_ titles: [String]) throws -> [String]? {
                for root in availableRoots(in: menu) {
                    if let submenu = openSubmenu(root), let chain = follow(titles, in: submenu) {
                        return try pressChain([root] + chain, app: app)
                    }
                }
                // The menu opened straight on the plug-in list, without the "plug-in" level.
                if isPluginList(menu), let chain = follow(titles, in: menu) {
                    return [""] + (try pressChain(chain, app: app))   // "" = the missing root
                }
                return nil
            }
            // Straight to where this plug-in was last time.
            if let knownPath, let done = try go(knownPath) { return done }
            guard !availableRoots(in: menu).isEmpty || isPluginList(menu) else {
                throw PTError.menuItemNotFound(rootMenuNames.first ?? "plugin", available: menuItems(menu).map(\.title))
            }
            // UAD native first: same plug-in, but the UADx version (falls back to the DSP one).
            let wantNative = kind == .plugin && preferUADNative && Self.isUAD(path[0])
            // Otherwise look it up in the saved list of the whole plug-in menu; the menu itself is
            // only read through when there's no list yet, or the plug-in isn't in it.
            for fresh in [false, true] {
                if fresh { try readPluginMenu(menu) }
                for titles in candidates(for: path[0], native: wantNative) {
                    if let done = try go(titles) { return done }
                }
            }
            throw PTError.menuItemNotFound(path[0], available: similar(to: path[0]))
        }
        var current = menu
        var chain: [AXElement] = []
        for (i, name) in path.enumerated() {
            let items = menuItems(current)
            guard let item = bestMatch(name, in: items, fuzzy: true) else {
                throw PTError.menuItemNotFound(name, available: items.map(\.title))
            }
            chain.append(item)
            if i == path.count - 1 {
                if kind == .send { chain += expandSendItem(item, name: name).dropFirst() }
                return try pressChain(chain, app: app)
            }
            guard let submenu = openSubmenu(item) else {
                throw PTError.menuItemNotFound(name, available: items.map(\.title))
            }
            current = submenu
        }
        throw PTError.emptyMenuPath
    }

    /// Finds a send destination. On a stereo track it's a plain item; on a mono track
    /// Pro Tools can show a stereo bus or track as a submenu (the whole path and its
    /// left/right halves), so the item may need opening first.
    private func chooseSend(_ name: String, in menu: AXElement, app: AXElement) throws -> [String] {
        let roots = availableRoots(in: menu)
        guard !roots.isEmpty else {
            throw PTError.menuItemNotFound(rootMenuNames.first ?? "bus", available: menuItems(menu).map(\.title))
        }
        var seen: [String] = []
        for fuzzy in [false, true] {
            for root in roots {
                guard let submenu = openSubmenu(root) else { continue }
                if !fuzzy { seen += menuItems(submenu).map(\.title) }
                if let chain = findSend(name, in: submenu, depth: 2, fuzzy: fuzzy) {
                    return try pressChain([root] + chain, app: app)
                }
            }
        }
        throw PTError.menuItemNotFound(name, available: Array(seen.prefix(12)))
    }

    private func findSend(_ name: String, in menu: AXElement, depth: Int, fuzzy: Bool) -> [AXElement]? {
        let items = menuItems(menu)
        // A similar name isn't good enough for a send ("PLATE" once went to a bus called "plate 1"):
        // the loose pass only lets "Bus 1" find the pair "Bus 1-2".
        let target = normalized(name)
        let pair = { (title: String) -> Bool in
            let t = normalized(title)
            return t.hasPrefix(target) && t.dropFirst(target.count).range(of: "^ ?- ?[0-9]+$", options: .regularExpression) != nil
        }
        if let item = bestMatch(name, in: items, fuzzy: false) ?? (fuzzy ? items.first { pair($0.title) } : nil) {
            return expandSendItem(item, name: name)
        }
        guard depth > 0 else { return nil }
        for item in items where hasSubmenu(item) {
            if let submenu = openSubmenu(item), let found = findSend(name, in: submenu, depth: depth - 1, fuzzy: fuzzy) {
                return [item] + found
            }
        }
        return nil
    }

    /// If a send destination is a submenu, goes in and picks the whole (stereo) path.
    private func expandSendItem(_ item: AXElement, name: String) -> [AXElement] {
        var chain = [item]
        var current = item
        for _ in 0..<3 {
            guard hasSubmenu(current), let submenu = openSubmenu(current) else { break }
            let choices = menuItems(submenu).filter(\.isEnabled)
            guard let next = choices.first(where: { $0.title.lowercased().contains("stereo") })
                    ?? bestMatch(name, in: choices, fuzzy: false)
                    ?? choices.first else { break }
            chain.append(next)
            current = next
        }
        return chain
    }

    private var rootMenuNames: [String] {
        if kind == .send {
            // Send pads are made from aux tracks, so a track wins over a bus of the same name.
            var names = ["track"] + matching.sendRootMenus.map { normalized($0) }.filter { $0 != "track" }
            for extra in ["bus", "track", "output", "interface"] where !names.contains(extra) { names.append(extra) }
            return names
        }
        var names = matching.pluginRootMenus.map { normalized($0) }
        for extra in ["plugin", "multichannel plugin", "multi-mono plugin"] where !names.contains(extra) {
            names.append(extra)
        }
        return names
    }

    /// Searches the plug-in submenus: an exact name anywhere wins over a partial match.
    /// Returns the chain of submenu items leading to the plug-in, ending with the plug-in itself.
    private func availableRoots(in menu: AXElement) -> [AXElement] {
        let topItems = menuItems(menu)
        return rootMenuNames.compactMap { rootName in
            topItems.first { normalized($0.title) == rootName && $0.isEnabled }
        }
    }

    /// True when the menu is the plug-in list itself ("EQ", "Dynamics", … "Pro-Q 3 (mono)"),
    /// which Pro Tools sometimes shows instead of a menu with a "plug-in" submenu.
    private func isPluginList(_ menu: AXElement) -> Bool {
        guard kind == .plugin, availableRoots(in: menu).isEmpty else { return false }
        let titles = Set(titledItems(menu).map { normalized($0.title) })
        return titles.intersection(["eq", "dynamics", "reverb", "delay", "modulation", "harmonic", "pitch shift"]).count >= 2
    }

    /// Walks a remembered path (exact names, ignoring the mono/stereo suffix).
    private func follow(_ titles: [String], in menu: AXElement) -> [AXElement]? {
        var current = menu
        var chain: [AXElement] = []
        for (i, title) in titles.enumerated() {
            let items = titledItems(current)
            let raw = title.trimmingCharacters(in: .whitespaces).lowercased()
            let target = normalized(title)
            guard !target.isEmpty,
                  let item = (items.first { $0.title.trimmingCharacters(in: .whitespaces).lowercased() == raw }
                              ?? items.first { normalized($0.title) == target })?.element else { return nil }
            chain.append(item)
            if i == titles.count - 1 { return item.isEnabled ? chain : nil }
            guard let submenu = openSubmenu(item) else { return nil }
            current = submenu
        }
        return nil
    }

    // MARK: The saved plug-in list

    /// Every plug-in in Pro Tools' insert menu, as the titles leading to it (without the root menu).
    /// Kept on this Mac only: the two Macs have different plug-ins. Only touched on the worker queue.
    private static var pluginMenu: [[String]] = {
        guard let data = try? Data(contentsOf: pluginMenuURL) else { return [] }
        return (try? JSONDecoder().decode([[String]].self, from: data)) ?? []
    }()
    private static var pluginMenuURL: URL { ConfigStore.directory.appendingPathComponent("plugin-menu.json") }

    /// Shows a message in the app's log while a job runs.
    static var note: ((String) -> Void)?

    private static var timings: [String] = []
    static func recordTiming(_ line: String) {
        timings = Array((timings + ["\(Date()) \(line)"]).suffix(60))
        ConfigStore.saveDiagnosticQuietly(timings.joined(separator: "\n"), name: "pluginsert-insert-times.txt")
    }

    /// Reads the whole plug-in menu once and saves it.
    private func readPluginMenu(_ menu: AXElement) throws {
        Self.note?("Reading Pro Tools' plug-in menu — once, then it's remembered…")
        let started = Date()
        var found: [[String]] = []
        func walk(_ menu: AXElement, path: [String], depth: Int) throws {
            for item in titledItems(menu) {
                guard Date().timeIntervalSince(started) < 90 else { throw PTError.tooSlow }
                if hasSubmenu(item.element) {
                    if depth > 0, let submenu = openSubmenu(item.element) {
                        try walk(submenu, path: path + [item.title], depth: depth - 1)
                    }
                } else {
                    found.append(path + [item.title])
                }
            }
        }
        for root in availableRoots(in: menu) {
            if let submenu = openSubmenu(root) { try walk(submenu, path: [], depth: matching.searchDepth) }
        }
        if isPluginList(menu) { try walk(menu, path: [], depth: matching.searchDepth) }
        // Mono and stereo tracks list different plug-ins, so add to what's known.
        var seen = Set<String>()
        Self.pluginMenu = (found + Self.pluginMenu).filter { seen.insert($0.map(normalized).joined(separator: "\u{1}")).inserted }
        if let data = try? JSONEncoder().encode(Self.pluginMenu) { try? data.write(to: Self.pluginMenuURL, options: .atomic) }
        Self.recordTiming("read plug-in menu: \(found.count) items in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
    }

    /// Where `name` may be in the plug-in menu, best first: the UADx version if wanted, then the
    /// exact name, a name starting with it, and a word-by-word match ("uaudio_ua_1176_rev_a"
    /// finds "UAD UA 1176 Rev A (mono)").
    private func candidates(for name: String, native: Bool) -> [[String]] {
        let all = Self.pluginMenu.compactMap { path in path.last.map { (path: path, title: normalized($0), words: tokens($0)) } }
        var result: [[String]] = []
        func score(_ target: [String], _ words: [String]) -> (hits: Int, score: Double) {
            guard !target.isEmpty, !words.isEmpty else { return (0, 0) }
            let hits = target.filter(Set(words).contains).count
            // "Pro-L 2" is not "Pro-C 2", "Rev A" is not "Rev E": a short word must never be the one missing.
            if target.contains(where: { $0.count <= 2 && $0 != "ua" && !words.contains($0) }) { return (0, 0) }
            return (hits, Double(hits) / Double(target.count) * 0.8 + Double(hits) / Double(words.count) * 0.2)
        }
        /// Every word must match, allowing one miss in names of four words or more.
        func ranked(_ target: [String], _ allowed: ([String], Int, Double) -> Bool) -> [[String]] {
            all.map { ($0.path, $0.words, score(target, $0.words)) }
                .filter { allowed($0.1, $0.2.hits, $0.2.score) }
                .enumerated().sorted { ($0.element.2.score, -$0.offset) > ($1.element.2.score, -$1.offset) }
                .prefix(4).map(\.element.0)
        }
        if native {
            let core = tokens(name).filter { !["uad", "ua", "uadx", "uaudio"].contains($0) }
            let target = ["uadx"] + core
            let needed = target.count >= 4 ? target.count - 1 : target.count
            if !core.isEmpty {
                result += ranked(target) { words, hits, score in words.contains("uadx") && (hits >= needed || score >= 0.75) }
            }
        }
        let target = normalized(name)
        result += all.filter { $0.title == target }.prefix(3).map(\.path)
        result += all.filter { $0.title.hasPrefix(target) }.prefix(3).map(\.path)
        // Same name with different spaces or hyphens: "LittlePlate" / "Little Plate", "LA3A" / "LA-3A".
        let key = PluginScanner.key(target)
        if key.count >= 4 {
            let keyed = all.map { (path: $0.path, key: PluginScanner.key($0.title)) }
            result += keyed.filter { $0.key == key }.prefix(3).map(\.path)
            result += keyed.filter { $0.key.hasPrefix(key) }.prefix(3).map(\.path)
        }
        let words = tokens(name)
        let needed = words.count >= 4 ? words.count - 1 : words.count
        result += ranked(words) { _, hits, _ in hits > 0 && hits >= needed }
        var seen = Set<[String]>()
        return result.filter { seen.insert($0).inserted }
    }

    /// Plug-ins sharing words with `name`, for the "not found" message.
    private func similar(to name: String) -> [String] {
        let words = Set(tokens(name))
        let near = Self.pluginMenu.compactMap(\.last).map { ($0, words.intersection(tokens($0)).count) }.filter { $0.1 > 0 }
        var seen = Set<String>()
        let titles = near.sorted { $0.1 > $1.1 }.map(\.0).filter { seen.insert($0).inserted }.prefix(6)
        return titles.isEmpty ? ["(nothing similar)"] : Array(titles)
    }

    /// Words of a name, lower-cased, without the (mono)/(stereo) suffix or punctuation.
    private func tokens(_ text: String) -> [String] {
        normalized(text).split { !$0.isLetter && !$0.isNumber }.map { word in
            let w = String(word)
            return w == "uaudio" ? "uad" : w   // UA's file names say "uaudio", the menu says "UAD"
        }
    }

    private func menuItems(_ menu: AXElement) -> [AXElement] {
        titledItems(menu).map(\.element)
    }

    private func titledItems(_ menu: AXElement) -> [(element: AXElement, title: String)] {
        menu.children.compactMap { child in
            let info = child.roleAndTitle
            return info.role == kAXMenuItemRole && !info.title.isEmpty ? (child, info.title) : nil
        }
    }

    private func hasSubmenu(_ item: AXElement) -> Bool {
        item.children.contains { isMenuContainer($0) }
    }

    private func openSubmenu(_ item: AXElement) -> AXElement? {
        func loaded() -> AXElement? {
            guard let menu = item.children.first(where: { isMenuContainer($0) }),
                  !menuItems(menu).isEmpty else { return nil }
            return menu
        }
        if let menu = loaded() { return menu }
        item.setTimeout(0.5)
        item.press()
        return poll(timeout: matching.menuTimeout, until: loaded)
    }

    /// Lower-cases a menu title and drops the channel-format suffix Pro Tools adds,
    /// e.g. "EQ3 7-Band (mono)" → "eq3 7-band"; "plug-in" and "plugin" compare equal.
    private func normalized(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasSuffix(")"), let open = t.range(of: "(", options: .backwards) {
            let inside = t[open.upperBound...]
            if inside.contains("mono") || inside.contains("stereo") || inside.contains("channel") {
                t = String(t[..<open.lowerBound])
            }
        }
        t = t.replacingOccurrences(of: "plug-in", with: "plugin").replacingOccurrences(of: "_", with: " ")
        return t.split(separator: " ").joined(separator: " ")
    }

    private func bestMatch(_ name: String, in items: [AXElement], fuzzy: Bool) -> AXElement? {
        let rawTarget = name.trimmingCharacters(in: .whitespaces).lowercased()
        let target = normalized(name)
        let titled = items.map { ($0, $0.title.trimmingCharacters(in: .whitespaces).lowercased()) }
        if let exact = titled.first(where: { $0.1 == rawTarget }) { return exact.0 }
        if let exact = titled.first(where: { normalized($0.1) == target }) { return exact.0 }
        guard fuzzy else { return nil }
        return titled.first(where: { normalized($0.1).hasPrefix(target) })?.0
    }

    /// Clicks the last item of `chain`. If the menu doesn't close, opens each
    /// submenu along the way (as you would with the mouse) and clicks again.
    /// Returns the titles, read beforehand: once the menu closes they come back blank.
    private func pressChain(_ chain: [AXElement], app: AXElement) throws -> [String] {
        let titles = chain.map(\.title)
        guard let leaf = chain.last else { throw PTError.emptyMenuPath }
        guard leaf.isEnabled else { throw PTError.menuItemDisabled(leaf.title) }
        let closed = { () -> Bool? in findOpenMenu(app) == nil ? true : nil }
        leaf.setTimeout(1)
        leaf.press()
        if poll(timeout: 1.0, interval: 0.02, until: closed) != nil { return titles }
        for parent in chain.dropLast() {
            parent.setTimeout(0.5)
            parent.press()
            Thread.sleep(forTimeInterval: 0.25)
        }
        leaf.press()
        _ = poll(timeout: 1.0, interval: 0.02, until: closed)
        return titles
    }

    /// Pro Tools opens the new plug-in's window on insert; close it so the next
    /// insert (and the Mix window) stay unobstructed.
    private func closeNewWindows(_ app: AXElement, before: [AXElement]) {
        let newWindows = poll(timeout: 1.0) { () -> [AXElement]? in
            let fresh = app.windows.filter { window in !before.contains { $0.isSame(as: window) } }
            return fresh.isEmpty ? nil : fresh
        } ?? []
        for window in newWindows where !window.title.hasPrefix(matching.mixWindowPrefix) && !window.title.hasPrefix("Edit:") {
            window.element(kAXCloseButtonAttribute)?.press()
        }
    }

    // MARK: Diagnostics

    // MARK: Send destinations

    /// Aux tracks and the bus feeding each one (its input), read from the channel strips.
    /// The Mix window shows the inputs (View › Mix Window Views › I/O); the Edit window too if its I/O column is shown.
    struct AuxTrack {
        let track: String
        let input: String
        /// Hues of the colour bars seen on the strip; nil when the strip wasn't on screen
        /// or the screen couldn't be read.
        let hues: [Double]?
    }

    /// Every strip's title in the Mix/Edit windows, for the log.
    func stripTitles() -> [String] {
        guard let (_, app) = try? application() else { return [] }
        var titles: [String] = []
        for window in workWindows(app) {
            let prefix = window.title.hasPrefix(matching.editWindowPrefix) ? "Edit" : "Mix"
            titles += strips(in: window).map { "\(prefix): \($0.element.title)" }
        }
        return titles
    }

    /// Aux tracks with an input, and the colours seen on their strips.
    func auxInputs(readColours: Bool) throws -> [AuxTrack] {
        let (running, app) = try application()
        let windows = workWindows(app)
        guard !windows.isEmpty else { throw PTError.mixWindowNotFound }
        var best: [(track: String, input: String, strip: AXElement)] = []
        var bestWindow: AXElement?
        for window in windows {
            var found: [(track: String, input: String, strip: AXElement)] = []
            for strip in strips(in: window) {
                let kind = strip.element.title.lowercased()
                // Aux tracks ("… - Aux Track", "… - Aux Input Track"); also any track fed from a bus.
                let isAuxTitle = kind.contains("aux")
                if !isAuxTitle && !kind.hasSuffix("audio track") { continue }
                // Mix window or Edit window (the Edit window's strips sit deeper in the tree).
                let selector = strip.element.findAll(maxDepth: 8, where: {
                    ($0.title + " " + $0.axDescription).lowercased().contains("input path selector")
                }).first
                var input = selector?.valueString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if input.isEmpty, let selector {
                    // The title's second line holds the path name, e.g. "Audio Input Path selector\n"Bus 1-2"".
                    let lines = selector.title.components(separatedBy: "\n")
                    if lines.count > 1 {
                        input = lines[1].trimmingCharacters(in: CharacterSet(charactersIn: "\" ").union(.whitespaces))
                    }
                }
                if !isAuxTitle && !input.lowercased().contains("bus") { continue }
                // No I/O showing (or no input): still offer the aux, labelled with its own name.
                if input.isEmpty || input.lowercased() == "no input" { input = strip.name }
                found.append((strip.name, input, strip.element))
            }
            if found.count > best.count { bestWindow = window }
            // Combine both windows (one may show only some tracks); keep a real input name over a fallback.
            for item in found {
                if let i = best.firstIndex(where: { $0.track == item.track }) {
                    if best[i].input == best[i].track && item.input != item.track { best[i] = item }
                } else {
                    best.append(item)
                }
            }
        }
        guard readColours, let window = bestWindow, !best.isEmpty else {
            return best.map { AuxTrack(track: $0.track, input: $0.input, hues: nil) }
        }
        // The strips must be visible to read their colour: bring Pro Tools and this window to the front.
        if !running.isActive {
            Self.bringToFront(running)
            _ = poll(timeout: 0.5, interval: 0.02) { running.isActive ? true : nil }
        }
        window.perform("AXRaise")
        Thread.sleep(forTimeInterval: 0.35)
        let windowFrame = window.frame ?? .null
        return best.map { aux in
            guard let frame = aux.strip.frame?.intersection(windowFrame), !frame.isNull, frame.width >= 4, frame.height >= 4 else {
                return AuxTrack(track: aux.track, input: aux.input, hues: nil)
            }
            return AuxTrack(track: aux.track, input: aux.input, hues: TrackColour.barHues(in: frame))
        }
    }

    /// Names of the buses offered in a send menu, read by opening one send menu and closing it again.
    func busNames() throws -> [String] {
        var sends = self
        sends.kind = .send
        return try sends.readSendDestinations()
    }

    private func readSendDestinations() throws -> [String] {
        let (running, app) = try application()
        if !running.isActive {
            Self.bringToFront(running)
            _ = poll(timeout: 0.5, interval: 0.02) { running.isActive ? true : nil }
        }
        let windows = workWindows(app)
        guard !windows.isEmpty else { throw PTError.mixWindowNotFound }
        for window in windows {
            for strip in strips(in: window) {
                guard let selector = buttons(in: strip, keyword: selectorKeyword).first else { continue }
                bringToFront(window)
                let menu = try openMenu(selector: selector, assignment: nil, strip: strip, mix: window, app: app) { menu in
                    !availableRoots(in: menu).isEmpty
                }
                defer { closeMenus(app) }
                var names: [String] = []
                for rootName in ["bus", "track"] where names.isEmpty {
                    guard let root = menuItems(menu).first(where: { normalized($0.title) == rootName }),
                          let submenu = openSubmenu(root) else { continue }
                    collectLeaves(submenu, depth: 2, into: &names)
                }
                var seen = Set<String>()
                return names.map(Self.withoutFormat).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            }
        }
        throw PTError.noSendButtons("any track")
    }

    private func collectLeaves(_ menu: AXElement, depth: Int, into names: inout [String]) {
        for item in menuItems(menu) {
            if hasSubmenu(item) {
                if depth > 0, let submenu = openSubmenu(item) { collectLeaves(submenu, depth: depth - 1, into: &names) }
            } else if item.isEnabled {
                names.append(item.title)
            }
        }
    }

    /// "Reverb (Stereo)" → "Reverb", keeping the original capitals.
    static func withoutFormat(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix(")"), let open = t.range(of: "(", options: .backwards) {
            let inside = t[open.upperBound...].lowercased()
            if inside.contains("mono") || inside.contains("stereo") || inside.contains("channel") {
                t = String(t[..<open.lowerBound])
            }
        }
        return t
    }

    /// Presses one insert selector on `track` and records what appears, so we
    /// can see how this Pro Tools version presents its insert menu.
    /// Same as `probeInsertMenu`, for a send slot.
    func probeSendMenu(track: String) throws -> String {
        var sends = self
        sends.kind = .send
        return try sends.probeInsertMenu(track: track)
    }

    func probeInsertMenu(track: String) throws -> String {
        let (running, app) = try application()
        if !running.isActive {
            Self.bringToFront(running)
            Thread.sleep(forTimeInterval: 0.4)
        }
        let mix = try mixWindow(app)
        guard let strip = strips(in: mix).first(where: { $0.name == track }) else { throw PTError.trackNotFound(track) }
        let selectors = buttons(in: strip, keyword: selectorKeyword)
        guard !selectors.isEmpty else { throw kind == .send ? PTError.noSendButtons(track) : PTError.noInsertButtons(track) }
        let assignments = buttons(in: strip, keyword: assignmentKeyword)
        guard let slot = selectors.indices.first(where: { !isOccupied($0, selectors: selectors, assignments: assignments) }) else {
            throw kind == .send ? PTError.noFreeSend(track) : PTError.noFreeInsert(track)
        }
        let assignment = slot < assignments.count ? assignments[slot] : nil

        var out = "Pluginsert \(kind == .send ? "send" : "insert")-menu probe 4 — track “\(track)”, slot \(InsertSlot.letter(slot))\n\n"
        out += "Selector: \(selectors[slot].summary)  actions=\(selectors[slot].actionNames)\n"
        if let assignment { out += "Assignment: \(assignment.summary)  actions=\(assignment.actionNames)\n" }

        out += "Selector frame: \(selectors[slot].frame.map { "\($0)" } ?? "none")\n"
        out += "Strip frame: \(strip.element.frame.map { "\($0)" } ?? "none")\n"
        out += "Mix window frame: \(mix.frame.map { "\($0)" } ?? "none")\n"

        for attempt in menuAttempts(selector: selectors[slot], assignment: assignment) {
            let windowsBefore = app.windows
            attempt.element.setTimeout(0.5)
            let started = Date()
            let result = attempt.element.perform(attempt.action)
            let elapsed = Date().timeIntervalSince(started)
            let newWindows = poll(timeout: 1.5) { () -> [AXElement]? in
                let fresh = app.windows.filter { w in !windowsBefore.contains { $0.isSame(as: w) } }
                return fresh.isEmpty ? nil : fresh
            } ?? []
            out += "\n== \(attempt.name): result \(result.rawValue) after \(String(format: "%.2f", elapsed))s\n"
            out += "Top-level: " + app.children.map(\.summary).joined(separator: " | ") + "\n"
            if let focused = app.element(kAXFocusedUIElementAttribute) { out += "Focused: \(focused.summary)\n" }
            if !newWindows.isEmpty {
                for window in newWindows {
                    out += "NEW WINDOW: \(window.summary)  frame=\(window.frame.map { "\($0)" } ?? "none")\n"
                    out += window.dump(maxDepth: 10, maxLines: 400) + "\n"
                }
                // Close what we opened (Escape only while that window is still there).
                for _ in 0..<3 {
                    guard app.windows.contains(where: { w in newWindows.contains { $0.isSame(as: w) } }) else { break }
                    SyntheticInput.escape()
                    Thread.sleep(forTimeInterval: 0.3)
                }
                return out
            }
            out += "No new window.\n"
            Thread.sleep(forTimeInterval: 0.5)
        }
        out += "\nNo method opened a detectable menu.\n"
        return out
    }

    func dumpMixWindow() throws -> String {
        let (running, app) = try application()
        var out = "Pluginsert accessibility dump — \(running.localizedName ?? "Pro Tools") \(running.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String } ?? "")\n\n"
        out += "Windows:\n" + app.windows.map { "  \($0.title)" }.joined(separator: "\n") + "\n\n"
        let mix = try mixWindow(app)
        let found = strips(in: mix)
        out += "Detected channel strips (\(found.count)):\n"
        for strip in found {
            let selectors = buttons(in: strip, keyword: matching.insertSelectorKeyword).count
            let assignments = buttons(in: strip, keyword: matching.insertAssignmentKeyword).count
            let sends = buttons(in: strip, keyword: matching.sendSelectorKeyword).count
            out += "  \(strip.name)  [\(strip.element.title.trimmingCharacters(in: .whitespacesAndNewlines))]  inserts=\(selectors)/\(assignments) sends=\(sends)\n"
        }

        // Anything in the whole Mix window that mentions inserts or plug-ins,
        // with the chain of containers above it.
        out += "\nInsert/plug-in related elements anywhere in the Mix window:\n"
        var hits = 0
        func walk(_ element: AXElement, ancestors: [String], depth: Int) {
            guard hits < 80, depth < 25 else { return }
            for child in element.children {
                let label = "\(child.role) \"\(child.title)\" desc=\"\(child.axDescription)\""
                let text = (child.title + " " + child.axDescription + " " + child.valueString).lowercased()
                if text.contains("insert") || text.contains("plug") || text.contains("send") {
                    hits += 1
                    out += "  \(label) value=\"\(child.valueString)\"\n      in: \(ancestors.suffix(3).joined(separator: " › "))\n"
                }
                walk(child, ancestors: ancestors + ["\(child.role) \"\(child.title.prefix(40))\""], depth: depth + 1)
            }
        }
        walk(mix, ancestors: ["Mix window"], depth: 0)
        if hits == 0 { out += "  (none found)\n" }

        out += "\nTracks list (select some tracks in Pro Tools before dumping):\n"
        out += "  Detected selection: \((try? selectedTrackNames()) ?? [])\n"
        for window in app.windows where window.title.hasPrefix(matching.mixWindowPrefix) || window.title.hasPrefix("Edit:") {
            for table in trackTables(in: window) {
                let rows = (table.value(kAXRowsAttribute) as? [AXUIElement])?.map(AXElement.init) ?? []
                out += "  \(window.title) › \(table.summary): \(rows.count) rows, selectedRows=\(selectedRows(of: table).count)\n"
                for row in rows.prefix(4) {
                    out += "    row selected=\(row.describe(kAXSelectedAttribute)) texts=\(rowTexts(row).sorted())\n"
                }
            }
        }

        let example = found.first { $0.element.title.lowercased().contains("audio track") } ?? found.first
        if let example {
            out += "\nTree of “\(example.name)”:\n" + example.element.dump(maxDepth: 15)
        } else {
            out += "\nNo strips matched; Mix window tree:\n" + mix.dump(maxDepth: 8)
        }
        return out
    }
}

// MARK: - New stereo aux from the selected tracks

extension ProToolsController {
    /// Creates a stereo aux track (Track › New…) and routes the outputs of `tracks` to it.
    /// Returns the new aux track's name and any per-track routing failures.
    func createStereoAux(named requestedName: String?, routing tracks: [String],
                         notify: @escaping (String) -> Void) throws -> (aux: String, failures: [String]) {
        let (running, app) = try application()
        try bringForward(running, app)
        guard let window = workWindows(app).first else { throw PTError.mixWindowNotFound }
        let before = Set(strips(in: window).map(\.name))

        // 1. Open the New Tracks dialog (⇧⌘N).
        let windowsBefore = app.windows
        SyntheticInput.key(45, flags: [.maskCommand, .maskShift])
        guard let dialog = poll(timeout: 2.5, interval: 0.05, until: { () -> AXElement? in
            app.windows.first { $0.title.lowercased().contains("new track") }
                ?? app.windows.first { w in
                    !windowsBefore.contains { $0.isSame(as: w) } && w.subrole == "AXDialog" && !isMenuContainer(w)
                }
        }) else { throw PTError.auxFailed("The New Tracks dialog didn't open (Track › New…).") }
        Thread.sleep(forTimeInterval: 0.15)

        // 2. Pro Tools can crash when its New Tracks dialog is driven through Accessibility,
        //    so it's only *read* that way and set with the keyboard, as you would by hand:
        //    ⌘← / ⌘→ change the format (Mono, Stereo…), ⌘↑ / ⌘↓ the track type.
        func readTexts() -> [String] {
            dialog.findAll(maxDepth: 10) { e in
                e.role == kAXPopUpButtonRole || e.role == kAXMenuButtonRole || e.role == kAXButtonRole
                    || e.role == kAXStaticTextRole || e.role == kAXTextFieldRole
            }.map { controlText($0).lowercased() }
        }
        let otherFormats = ["mono", "lcr", "quad", "5.0", "5.1", "7.1", "atmos"]
        let otherTypes = ["audio track", "midi track", "instrument track", "master fader", "vca master",
                          "video track", "routing folder", "basic folder"]
        // Unreadable counts as fine: Pro Tools' remembered settings are trusted and the new track checked afterwards.
        func stereo(_ t: [String]) -> Bool { t.contains("stereo") || !t.contains { x in otherFormats.contains { x.hasPrefix($0) } } }
        func aux(_ t: [String]) -> Bool { t.contains { $0.hasPrefix("aux input") } || !t.contains { x in otherTypes.contains { x.hasPrefix($0) } } }

        // Count: the field has focus with its number selected, so typing replaces it.
        if readTexts().contains(where: { Int($0) != nil && $0 != "1" }) {
            SyntheticInput.type("1")
            Thread.sleep(forTimeInterval: 0.1)
        }
        // Format → Stereo: Mono is first in the list, so step right; then try left in case it's past it.
        for key: CGKeyCode in [124, 123] {
            for _ in 0..<8 where !stereo(readTexts()) {
                SyntheticInput.key(key, flags: [.maskCommand])
                Thread.sleep(forTimeInterval: 0.15)
            }
        }
        // Type → Aux Input.
        for key: CGKeyCode in [125, 126] {
            for _ in 0..<10 where !aux(readTexts()) {
                SyntheticInput.key(key, flags: [.maskCommand])
                Thread.sleep(forTimeInterval: 0.15)
            }
        }
        let texts = readTexts()
        let isStereo = stereo(texts)
        let isAux = aux(texts)
        let countIsOne = !texts.contains { Int($0) != nil && $0 != "1" }

        let wanted = requestedName?.trimmingCharacters(in: .whitespaces) ?? ""
        let nameIsIn = wanted.isEmpty || enterAuxName(wanted, in: dialog)

        if isStereo && isAux && countIsOne && nameIsIn {
            SyntheticInput.key(36)   // Return = Create
            guard poll(timeout: 3, interval: 0.05, until: { () -> Bool? in
                app.windows.contains { $0.isSame(as: dialog) } ? nil : true
            }) != nil else { throw PTError.auxFailed("The New Tracks dialog didn't close — check it in Pro Tools.") }
        } else {
            ConfigStore.saveDiagnostic(dialog.dump(maxDepth: 10), name: "pluginsert-new-tracks-dump.txt")
            NSSound.beep()
            notify(nameIsIn
                ? "Set the New Tracks window to 1 new Stereo Aux Input and press Create — Pluginsert then routes the selected tracks. Pro Tools remembers it, so next time it's automatic."
                : "Pro Tools didn't take the name “\(wanted)” — type it in the New Tracks window (1 new Stereo Aux Input) and press Create. Pluginsert then routes the selected tracks.")
            guard poll(timeout: 60, interval: 0.2, until: { () -> Bool? in
                app.windows.contains { $0.isSame(as: dialog) } ? nil : true
            }) != nil else { throw PTError.auxFailed("The New Tracks dialog is still open.") }
        }
        let made = try finishAux(before: before, routing: tracks, app: app)
        if !wanted.isEmpty, made.aux.caseInsensitiveCompare(wanted) != .orderedSame {
            notify("Pro Tools named the new aux “\(made.aux)” instead of “\(wanted)”.")
        }
        return made
    }

    /// Puts `name` in the New Tracks dialog's name box with keyboard and mouse only, and reads the
    /// box back to be sure. False when the box is there but didn't take the name. The name is pasted:
    /// Pro Tools can ignore typed characters, and pasting works with any keyboard language.
    private func enterAuxName(_ name: String, in dialog: AXElement) -> Bool {
        let fields = dialog.findAll(maxDepth: 10) { $0.role == kAXTextFieldRole || $0.role == kAXTextAreaRole }
        let count = fields.first { Int($0.valueString.trimmingCharacters(in: .whitespaces)) != nil }
        let box = fields.first { f in count.map { !$0.isSame(as: f) } ?? true }

        let board = NSPasteboard.general
        let saved = (board.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        board.clearContents()
        board.setString(name, forType: .string)
        defer {
            Thread.sleep(forTimeInterval: 0.2)
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
        }
        func selectAll() {
            Thread.sleep(forTimeInterval: 0.1)
            SyntheticInput.key(0, flags: [.maskCommand])   // ⌘A
            Thread.sleep(forTimeInterval: 0.05)
        }
        func paste() { SyntheticInput.key(9, flags: [.maskCommand]) }   // ⌘V
        func took() -> Bool {
            poll(timeout: 0.6, interval: 0.05) { box?.valueString.trimmingCharacters(in: .whitespaces) == name ? true : nil } != nil
        }
        SyntheticInput.key(48)   // Tab: count → name
        selectAll(); paste()
        guard box != nil else {
            // The box can't be read: carry on, the new track's name is checked afterwards.
            ConfigStore.saveDiagnosticQuietly(dialog.dump(maxDepth: 10), name: "pluginsert-new-tracks-dump.txt")
            Thread.sleep(forTimeInterval: 0.2)
            return true
        }
        var done = took()
        if !done, let frame = box?.frame, frame.width > 0 {
            SyntheticInput.click(at: CGPoint(x: frame.midX, y: frame.midY))
            selectAll(); paste()
            done = took()
            if !done {
                selectAll()
                SyntheticInput.type(name)
                done = took()
            }
        }
        // The count must still be 1 (in case a paste landed there).
        if let count, count.valueString.trimmingCharacters(in: .whitespaces) != "1" { return false }
        return done
    }

    private func finishAux(before: Set<String>, routing tracks: [String], app: AXElement) throws -> (aux: String, failures: [String]) {
        // 5. Find the new aux track.
        guard let newAux = poll(timeout: 3, interval: 0.1, until: { () -> String? in
            guard let w = workWindows(app).first else { return nil }
            let added = strips(in: w).filter { !before.contains($0.name) }
            return (added.first { $0.element.title.lowercased().contains("aux track") } ?? added.first)?.name
        }) else { throw PTError.auxFailed("Created the aux, but couldn't find it in the Mix/Edit window.") }
        let isAux = workWindows(app).first.map { w in
            strips(in: w).contains { $0.name == newAux && $0.element.title.lowercased().contains("aux track") }
        } ?? false
        if !isAux {
            throw PTError.auxFailed("Pro Tools made “\(newAux)”, but not as an aux track — in Track › New… set Stereo + Aux Input once by hand (Pro Tools remembers it), delete “\(newAux)” and try again.")
        }

        // 6. Route each track's output to it.
        var failures: [String] = []
        for track in tracks where track != newAux {
            do { try routeOutput(of: track, toTrack: newAux, app: app) } catch {
                failures.append("\(track): \(error.localizedDescription)")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return (newAux, failures)
    }

    /// The text a control shows: its value, else its title, else its description.
    private func controlText(_ e: AXElement) -> String {
        for text in [e.valueString, e.title, e.axDescription] {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return ""
    }

    /// Sets a track's output to another track (output selector › track › name).
    private func routeOutput(of track: String, toTrack destination: String, app: AXElement) throws {
        var output = self
        output.kind = .send   // plain press opens the destination menu, like a send
        for window in workWindows(app) {
            guard let strip = strips(in: window).first(where: { $0.name == track }) else { continue }
            guard let selector = strip.element.findAll(maxDepth: 8, where: {
                let t = ($0.title + " " + $0.axDescription).lowercased()
                return t.contains("output path selector")
            }).first else { continue }
            output.bringToFront(window)
            let menu = try output.openMenu(selector: selector, assignment: nil, strip: strip, mix: window, app: app) { menu in
                output.menuItems(menu).contains { output.normalized($0.title) == "track" }
            }
            do {
                guard let root = output.menuItems(menu).first(where: { output.normalized($0.title) == "track" }),
                      let submenu = output.openSubmenu(root) else {
                    throw PTError.menuItemNotFound("track", available: output.menuItems(menu).map(\.title))
                }
                guard let chain = output.findSend(destination, in: submenu, depth: 2, fuzzy: false)
                        ?? output.findSend(destination, in: submenu, depth: 2, fuzzy: true) else {
                    throw PTError.menuItemNotFound(destination, available: output.menuItems(submenu).map(\.title))
                }
                _ = try output.pressChain([root] + chain, app: app)
            } catch {
                output.closeMenus(app)
                throw error
            }
            output.closeMenus(app)
            return
        }
        throw PTError.auxFailed("No output selector on “\(track)” — show I/O in the Mix or Edit window (View › Mix/Edit Window Views › I/O).")
    }
}

// MARK: - Markers (memory locations)

extension ProToolsController {
    struct Marker: Hashable, Identifiable {
        let number: Int
        let name: String
        var id: Int { number }
    }

    /// Reads the markers from Pro Tools' Memory Locations window, opening it (⌘5)
    /// and closing it again if it wasn't already open.
    /// The Edit window's Markers ruler table (a full search of the Edit window — slow in big sessions; cache it).
    func markersTable() -> AXElement? {
        guard let (_, app) = try? application() else { return nil }
        for window in app.windows where window.title.hasPrefix(matching.editWindowPrefix) {
            if let t = window.findAll(maxDepth: 6, descendIntoMatches: false, where: {
                $0.role == kAXTableRole && $0.title.lowercased().hasPrefix("markers")
            }).first { return t }
        }
        return nil
    }

    /// Marker names in a Markers ruler table, left to right (cheap: only walks the table). nil if the table is gone.
    static func markerNames(in table: AXElement) -> [String]? {
        guard table.role == kAXTableRole else { return nil }
        var seen = Set<String>()
        var found: [(String, CGFloat)] = []
        for text in table.findAll(maxDepth: 5, where: { $0.role == kAXStaticTextRole }) {
            var name = (text.valueString.isEmpty ? text.title : text.valueString).trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = name.range(of: " (Double press to edit)") { name = String(name[..<r.lowerBound]) }
            guard !name.isEmpty, let frame = text.frame, seen.insert(name).inserted else { continue }
            found.append((name, frame.minX))
        }
        return found.sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// Marker cells in the Edit window's Markers ruler, left to right, with their names.
    func rulerMarkers() -> [(name: String, cell: AXElement)] {
        guard let (_, app) = try? application() else { return [] }
        for window in app.windows where window.title.hasPrefix(matching.editWindowPrefix) {
            let tables = window.findAll(maxDepth: 6, descendIntoMatches: false) {
                $0.role == kAXTableRole && $0.title.lowercased().hasPrefix("markers")
            }
            var seen = Set<String>()
            var found: [(name: String, cell: AXElement, x: CGFloat)] = []
            for table in tables {
                for text in table.findAll(maxDepth: 5, where: { $0.role == kAXStaticTextRole }) {
                    var name = (text.valueString.isEmpty ? text.title : text.valueString)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let r = name.range(of: " (Double press to edit)") { name = String(name[..<r.lowerBound]) }
                    guard !name.isEmpty, let frame = text.frame else { continue }
                    // Each marker appears more than once (row and column views): keep one per position.
                    let key = "\(name)@\(Int(frame.minX))"
                    if seen.insert(key).inserted { found.append((name, text, frame.minX)) }
                }
            }
            var byName: [String: (name: String, cell: AXElement, x: CGFloat)] = [:]
            for f in found where byName[f.name] == nil { byName[f.name] = f }
            let ordered = byName.values.sorted { $0.x < $1.x }
            if !ordered.isEmpty { return ordered.map { ($0.name, $0.cell) } }
        }
        return []
    }

    /// Jumps to marker `number` (1-based, left to right): click it in the Markers ruler, check the
    /// Main Counter moved, else Pro Tools' keypad recall (. number .). Saves pluginsert-marker-jump.txt on failure.
    func jumpToMarker(_ number: Int) throws {
        let (running, app) = try application()
        try bringForward(running, app)
        let field = mainCounterField()
        let before = field?.valueString ?? ""
        func moved() -> Bool { field.map { $0.valueString != before } ?? false }
        let list = rulerMarkers()
        var notes = ["markers: \(list.map { "\($0.name) frame=\(String(describing: $0.cell.frame))" })", "counter before: \(before)"]
        if list.indices.contains(number - 1), let frame = list[number - 1].cell.frame {
            SyntheticInput.click(at: CGPoint(x: frame.midX, y: frame.midY))
            if poll(timeout: 0.8, interval: 0.05, until: { moved() ? true : nil }) != nil { return }
            notes.append("click at \(frame) didn't move it: \(field?.valueString ?? "?")")
        }
        // Keypad recall: "." number "." (memory location number).
        let keypad: [Character: CGKeyCode] = ["0": 82, "1": 83, "2": 84, "3": 85, "4": 86,
                                              "5": 87, "6": 88, "7": 89, "8": 91, "9": 92]
        SyntheticInput.key(65, flags: [.maskNumericPad])
        for digit in String(number) { if let code = keypad[digit] { SyntheticInput.key(code, flags: [.maskNumericPad]) } }
        SyntheticInput.key(65, flags: [.maskNumericPad])
        if poll(timeout: 0.8, interval: 0.05, until: { moved() ? true : nil }) != nil { return }
        notes.append("keypad recall didn't move it either: \(field?.valueString ?? "?")")
        ConfigStore.saveDiagnosticQuietly(notes.joined(separator: "\n"), name: "pluginsert-marker-jump.txt")
        // Already at that marker counts as done.
    }

    /// Jumps to the `index`-th marker (0-based, left to right) by clicking it in the Markers ruler.
    func clickMarker(at index: Int) -> Bool {
        let list = rulerMarkers()
        guard list.indices.contains(index), let frame = list[index].cell.frame,
              let running = Self.runningApp else { return false }
        if !running.isActive {
            Self.bringToFront(running)
            _ = poll(timeout: 0.8, interval: 0.02) { running.isActive ? true : nil }
        }
        SyntheticInput.click(at: CGPoint(x: frame.midX, y: frame.midY))
        return true
    }

    func markers() throws -> [Marker] {
        // The Edit window's Markers ruler lists them directly.
        let ruler = rulerMarkers()
        if !ruler.isEmpty {
            return ruler.enumerated().map { Marker(number: $0.offset + 1, name: $0.element.name) }
        }
        let (running, app) = try application()
        func memoryWindow() -> AXElement? {
            app.windows.first { $0.title.lowercased().hasPrefix("memory locations") }
        }
        var openedHere = false
        var existing = memoryWindow()
        if existing == nil {
            if !running.isActive {
                Self.bringToFront(running)
                _ = poll(timeout: 0.8, interval: 0.02) { running.isActive ? true : nil }
            }
            if let item = menuBarItem(app, keywords: ["memory locations"]) { item.press() }
            else { SyntheticInput.key(23, flags: [.maskCommand]) }   // ⌘5
            openedHere = true
            existing = poll(timeout: 2, interval: 0.05) { memoryWindow() }
        }
        guard let window = existing else { throw PTError.auxFailed("Couldn't open the Memory Locations window (Window › Memory Locations, ⌘5).") }
        defer {
            // Hide it again the way it was opened (the menu item toggles it).
            if openedHere, let item = menuBarItem(app, keywords: ["memory locations"]) { item.press() }
        }

        var found: [Int: String] = [:]
        let tables = window.findAll(maxDepth: 8, descendIntoMatches: false) {
            $0.role == kAXTableRole || $0.role == kAXOutlineRole
        }
        for table in tables {
            let rows = (table.value(kAXRowsAttribute) as? [AXUIElement])?.map(AXElement.init)
                ?? table.children.filter { $0.role == kAXRowRole }
            for row in rows {
                // Texts in reading order: the number column, then the name.
                var texts: [String] = []
                for e in [row] + row.findAll(maxDepth: 4, where: { _ in true }) {
                    for t in [e.valueString, e.title] {
                        let clean = t.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty && !texts.contains(clean) { texts.append(clean) }
                    }
                }
                guard let number = texts.compactMap({ Int($0) }).first(where: { $0 > 0 }) else { continue }
                let name = texts.first { Int($0) == nil && !$0.contains(":") && $0.count > 0 } ?? "Marker \(number)"
                if found[number] == nil { found[number] = name }
            }
        }
        if found.isEmpty {
            // Save what the Memory Locations window looks like, so reading it can be fixed.
            ConfigStore.saveDiagnostic("Pluginsert markers diagnostics — window “\(window.title)”\n\n" + window.dump(maxDepth: 12),
                                       name: "pluginsert-markers-dump.txt")
        }
        return found.keys.sorted().map { Marker(number: $0, name: found[$0] ?? "") }
    }
}

// MARK: - Session folder

extension ProToolsController {
    /// The folder of the open Pro Tools session, if Pro Tools reports its document.
    func sessionFolder() -> URL? {
        guard let (_, app) = try? application() else { return nil }
        for element in [app] + app.windows {
            if let raw = element.string(kAXDocumentAttribute), !raw.isEmpty {
                let url: URL? = raw.hasPrefix("file:") ? URL(string: raw) : URL(fileURLWithPath: raw)
                if let url { return url.hasDirectoryPath ? url : url.deletingLastPathComponent() }
            }
        }
        return nil
    }

    enum SessionState: Equatable { case open(String), closed, unknown }

    /// Whether a session is open. "Closed" only when Pro Tools is in front and answers that it has no
    /// Edit or Mix window (windows on another Space aren't listed, and a busy Pro Tools doesn't answer).
    func sessionState() -> SessionState {
        guard Self.runningApp != nil else { return .closed }
        // Pro Tools' scripting interface knows for sure; the windows are only the fallback.
        switch ProToolsScripting.session() {
        case .open(let name): return .open(name)
        case .closed: return .closed
        case .unknown: break
        }
        guard Self.isTrusted else { return .unknown }
        if let name = sessionName() { return .open(name) }
        guard let (running, app) = try? application(), running.isActive,
              app.value(kAXWindowsAttribute) != nil else { return .unknown }
        return workWindows(app).isEmpty ? .closed : .unknown
    }

    /// The session name from the Edit/Mix window title ("Edit: My Song" → "My Song").
    func sessionName() -> String? {
        guard let (_, app) = try? application() else { return nil }
        for window in app.windows {
            for prefix in [matching.editWindowPrefix, matching.mixWindowPrefix] where window.title.hasPrefix(prefix) {
                let name = window.title.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { return name }
            }
        }
        return nil
    }
}

// MARK: - Tempo and meter

extension ProToolsController {
    /// Tempo and meter as Pro Tools shows them (Edit window MIDI controls / Transport window),
    /// if they can be read.
    func tempoAndMeter() -> (bpm: Double?, meter: String?) {
        guard let (_, app) = try? application() else { return (nil, nil) }
        var bpm: Double?
        var meter: String?
        let windows = app.windows.filter {
            $0.title.hasPrefix(matching.editWindowPrefix) || $0.title.lowercased().hasPrefix("transport")
        }
        for window in windows {
            for e in window.findAll(maxDepth: 9, where: { _ in true }) {
                let label = (e.title + " " + e.axDescription).lowercased()
                let value = e.valueString.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = value.isEmpty ? e.title : value
                if bpm == nil, label.contains("tempo"),
                   let number = Self.firstNumber(in: text), (20...999).contains(number) {
                    bpm = number
                }
                if meter == nil, label.contains("meter"),
                   let match = text.range(of: #"\d{1,2}\s*/\s*\d{1,2}"#, options: .regularExpression) {
                    meter = text[match].replacingOccurrences(of: " ", with: "")
                }
                if bpm != nil && meter != nil { return (bpm, meter) }
            }
        }
        return (bpm, meter)
    }

    private static func firstNumber(in text: String) -> Double? {
        guard let r = text.range(of: #"\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
        return Double(text[r])
    }

    /// Sets the session tempo by replacing the tempo event at bar 1 (tested in Pro Tools 26.4):
    /// Return (back to the session start) → the Tempo ruler's "+" (Add Tempo Change) →
    /// "Tempo Change" dialog at 1|1|000 with the BPM box focused and its whole-number part
    /// selected → type the digits as real key presses → Return = OK.
    /// Don't double-click the Tempo ruler: in 26.4 that only selects the range between events.
    /// `startBar` nil = at the playhead: no Return, the dialog opens at the playhead (Snap To Bar on).
    func setTempo(_ bpm: Double, startBar: Int? = 1) throws {
        let value = bpm == bpm.rounded() ? String(Int(bpm)) : String(format: "%.2f", bpm)
        let (app, dialog) = try openConductorWindow(what: "tempo", buttonTitle: "add tempo change",
                                                    menuKeywords: ["tempo change", "add tempo"], rtz: startBar == 1)
        Self.lastConductorLocation = nil
        let fields = sortedTextFields(dialog)
        func isLocation(_ v: String) -> Bool { v.contains("|") || v.contains(":") }
        guard let location = fields.first(where: { isLocation($0.valueString) }),
              let bpmField = fields.first(where: { !isLocation($0.valueString) }) else {
            SyntheticInput.escape()
            let path = ConfigStore.saveDiagnostic(dialog.dump(maxDepth: 10), name: "pluginsert-tempo-dialog.txt")
            throw PTError.auxFailed("Pro Tools' tempo dialog didn't look as expected. Its layout is saved in \(path) — please send it.")
        }
        func cancel() {
            if let c = dialog.findAll(maxDepth: 4, where: { $0.role == kAXButtonRole && $0.title == "Cancel" }).first { c.press() }
            else { SyntheticInput.escape() }
        }
        // A later bar (tested by hand in 26.4): click the Location box (selects its bar number),
        // type the bar, then click the BPM box (selects its whole-number part) and type the BPM.
        if startBar != 1 {
            func barOf(_ v: String) -> String { v.split(separator: "|").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "" }
            if let startBar {
                guard typeIntoBox(location, String(startBar), until: { barOf($0) == String(startBar) }) else {
                    cancel()
                    throw PTError.auxFailed("Couldn't type bar \(startBar) into Pro Tools' Tempo Change dialog, so nothing was changed.")
                }
            }
            Self.lastConductorLocation = location.valueString.trimmingCharacters(in: .whitespaces)
            guard typeIntoBox(bpmField, value, until: { v in
                guard let n = Self.firstNumber(in: v) else { return false }
                return abs(n - bpm) < 0.01
            }) else {
                cancel()
                throw PTError.auxFailed("Couldn't type \(value) BPM into Pro Tools' Tempo Change dialog, so nothing was changed.")
            }
            SyntheticInput.key(36)   // Return = OK
            guard poll(timeout: 2, interval: 0.05, until: { () -> Bool? in
                app.windows.contains { $0.isSame(as: dialog) } ? nil : true
            }) != nil else { throw PTError.auxFailed("The tempo dialog is still open — check it in Pro Tools.") }
            return
        }
        // Bar 1: only ever replace the bar-1 tempo, never add a stray tempo event somewhere else.
        guard Self.isBarOne(location.valueString) else {
            SyntheticInput.escape()
            let at = location.valueString.trimmingCharacters(in: .whitespaces)
            throw PTError.auxFailed("Pro Tools wasn't at the session start (the tempo dialog opened at \(at)), so nothing was changed. Press Return in the Edit window and try again.")
        }
        if (bpmField.value(kAXFocusedAttribute) as? Bool) != true, let f = bpmField.frame {
            SyntheticInput.click(at: CGPoint(x: f.midX, y: f.midY))
            Thread.sleep(forTimeInterval: 0.15)
        }
        SyntheticInput.typeKeys(value)
        Thread.sleep(forTimeInterval: 0.15)
        SyntheticInput.key(36)   // Return = OK
        guard poll(timeout: 2, interval: 0.05, until: { () -> Bool? in
            app.windows.contains { $0.isSame(as: dialog) } ? nil : true
        }) != nil else { throw PTError.auxFailed("The tempo dialog is still open — check it in Pro Tools.") }
    }

    /// Sets the meter from bar 1 to the end of the session (tested in Pro Tools 26.4):
    /// the Meter ruler's "+" (Add Meter Change) opens the floating "Time Operations" window in
    /// Change Meter mode → click each New Meter box and type → Starting at bar 1 → "apply change"
    /// pop-up set to "to session end" (the pointer must hover the item before clicking) → Apply → close.
    /// `startBar` nil = at the playhead (no Return; the dialog opens there).
    func setMeter(numerator: Int, denominator: Int, startBar: Int? = 1) throws {
        let (app, window) = try openConductorWindow(what: "meter", buttonTitle: "add meter change",
                                                    menuKeywords: ["change meter"], rtz: startBar == 1)
        Self.lastConductorLocation = nil
        func closeWindow() {
            if let close = window.findAll(maxDepth: 2, where: { $0.subrole == "AXCloseButton" }).first, let cf = close.frame {
                SyntheticInput.click(at: CGPoint(x: cf.midX, y: cf.midY))
            }
        }
        func fail(_ message: String) -> Error {
            let path = ConfigStore.saveDiagnostic(window.dump(maxDepth: 10), name: "pluginsert-meter-dialog.txt")
            closeWindow()
            return PTError.auxFailed("\(message) Its layout is saved in \(path) — please send it.")
        }
        let fields = sortedTextFields(window)

        // With no selection (just the playhead) the "+" opens the small "Meter Change" dialog
        // instead: Location (1| 1| 000), numerator box, denominator box (stacked), OK.
        if let location = fields.first(where: { $0.valueString.contains("|") || $0.valueString.contains(":") }) {
            guard startBar != 1 || Self.isBarOne(location.valueString) else {
                SyntheticInput.escape()
                let at = location.valueString.trimmingCharacters(in: .whitespaces)
                throw PTError.auxFailed("Pro Tools wasn't at the session start (the meter dialog opened at \(at)), so nothing was changed. Press Return in the Edit window and try again.")
            }
            let boxes = fields.filter { !$0.isSame(as: location) }
            guard boxes.count >= 2 else {
                SyntheticInput.escape()
                let path = ConfigStore.saveDiagnostic(window.dump(maxDepth: 10), name: "pluginsert-meter-dialog.txt")
                throw PTError.auxFailed("Pro Tools' Meter Change dialog didn't look as expected. Its layout is saved in \(path) — please send it.")
            }
            // Keystrokes only reach the dialog while Pro Tools is frontmost and the dialog is key.
            if let (running, _) = try? application(), !running.isActive { app.set(kAXFrontmostAttribute, kCFBooleanTrue) }
            window.perform("AXRaise")
            window.set(kAXMainAttribute, kCFBooleanTrue)
            window.set(kAXFocusedAttribute, kCFBooleanTrue)
            Thread.sleep(forTimeInterval: 0.15)
            // A later bar: click the Location box (the click selects its bar number) and type it.
            if let startBar, startBar != 1, let lf = location.frame {
                let wanted = String(startBar)
                func barOf(_ v: String) -> String { v.split(separator: "|").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "" }
                var moved = false
                for _ in 0..<2 where !moved {
                    location.set(kAXFocusedAttribute, kCFBooleanTrue)
                    SyntheticInput.click(at: CGPoint(x: lf.midX, y: lf.midY))
                    Thread.sleep(forTimeInterval: 0.2)
                    SyntheticInput.typeKeys(wanted)
                    moved = poll(timeout: 0.6, interval: 0.05) { barOf(location.valueString) == wanted ? true : nil } != nil
                }
                if !moved {
                    if let cancel = window.findAll(maxDepth: 4, where: { $0.role == kAXButtonRole && $0.title == "Cancel" }).first {
                        cancel.press()
                    } else { SyntheticInput.escape() }
                    throw PTError.auxFailed("Couldn't type bar \(startBar) into Pro Tools' Meter Change dialog, so nothing was changed.")
                }
            }
            Self.lastConductorLocation = location.valueString.trimmingCharacters(in: .whitespaces)
            for (field, text) in [(boxes[0], String(numerator)), (boxes[1], String(denominator))] {
                guard let f = field.frame else { continue }
                var landed = false
                for _ in 0..<2 where !landed {
                    field.set(kAXFocusedAttribute, kCFBooleanTrue)
                    SyntheticInput.click(at: CGPoint(x: f.midX, y: f.midY))
                    Thread.sleep(forTimeInterval: 0.2)
                    SyntheticInput.typeKeys(text)
                    landed = poll(timeout: 0.6, interval: 0.05) {
                        field.valueString.trimmingCharacters(in: .whitespaces) == text ? true : nil
                    } != nil
                }
                if !landed {
                    // Let the user see what happened; nothing is applied without OK.
                    if let cancel = window.findAll(maxDepth: 4, where: { $0.role == kAXButtonRole && $0.title == "Cancel" }).first {
                        cancel.press()
                    } else { SyntheticInput.escape() }
                    let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
                    throw PTError.auxFailed("Couldn't type the meter into Pro Tools' Meter Change dialog (front app: \(front)), so nothing was changed. Click in Pro Tools once and try again.")
                }
            }
            // OK: a real click, else press it through Accessibility.
            let ok = window.findAll(maxDepth: 4, where: { $0.role == kAXButtonRole && $0.title == "OK" }).first
            if let ok, let of = ok.frame { SyntheticInput.click(at: CGPoint(x: of.midX, y: of.midY)) } else { SyntheticInput.key(36) }
            var closed = poll(timeout: 1.5, interval: 0.05, until: { () -> Bool? in
                app.windows.contains { $0.isSame(as: window) } ? nil : true
            }) != nil
            if !closed, let ok {
                ok.press()
                closed = poll(timeout: 1.5, interval: 0.05, until: { () -> Bool? in
                    app.windows.contains { $0.isSame(as: window) } ? nil : true
                }) != nil
            }
            guard closed else { throw PTError.auxFailed("The meter dialog is still open — check it in Pro Tools.") }
            return
        }

        // Time Operations window (opened when there's a selection).
        // Text boxes top to bottom: numerator, denominator (same row), Starting at bar, …
        guard fields.count >= 3 else { throw fail("Pro Tools' Change Meter window didn't look as expected.") }
        var entries = [(fields[0], String(numerator)), (fields[1], String(denominator))]
        if let startBar { entries.append((fields[2], String(startBar))) }
        for (field, text) in entries {
            guard let f = field.frame else { continue }
            SyntheticInput.click(at: CGPoint(x: f.midX, y: f.midY))
            Thread.sleep(forTimeInterval: 0.15)
            SyntheticInput.typeKeys(text)
            Thread.sleep(forTimeInterval: 0.12)
        }

        // "apply change:" → "to session end".
        func popupText(_ e: AXElement) -> String { (e.title + " " + e.valueString).lowercased() }
        let rangePopup = window.findAll(maxDepth: 10) { $0.role == kAXPopUpButtonRole }.first { e in
            let t = popupText(e)
            return t.contains("selected range") || t.contains("session end") || t.contains("next bar")
        }
        if let popup = rangePopup, !popupText(popup).contains("session end"), let pf = popup.frame {
            let before = app.windows
            SyntheticInput.click(at: CGPoint(x: pf.midX, y: pf.midY))
            let menu = poll(timeout: 1.5, interval: 0.05) { newMenu(app, before: before) }
            let item = menu?.findAll(maxDepth: 3) { $0.role == kAXMenuItemRole && $0.title.lowercased().contains("session end") }.first
            guard let item, let itemFrame = item.frame else {
                closeMenus(app)
                throw fail("Couldn't choose “to session end” in the Change Meter window.")
            }
            let point = CGPoint(x: itemFrame.midX, y: itemFrame.midY)
            SyntheticInput.move(to: CGPoint(x: point.x - 4, y: point.y - 4))
            Thread.sleep(forTimeInterval: 0.12)
            SyntheticInput.move(to: point)
            Thread.sleep(forTimeInterval: 0.12)
            SyntheticInput.click(at: point)
            Thread.sleep(forTimeInterval: 0.3)
            guard poll(timeout: 1, interval: 0.05, until: { popupText(popup).contains("session end") ? true : nil }) != nil else {
                closeMenus(app)
                throw fail("Couldn't choose “to session end” in the Change Meter window.")
            }
        }

        guard let apply = window.findAll(maxDepth: 4, where: { $0.role == kAXButtonRole && $0.title.lowercased() == "apply" }).first,
              let af = apply.frame else { throw fail("Couldn't find the Apply button in the Change Meter window.") }
        SyntheticInput.click(at: CGPoint(x: af.midX, y: af.midY))
        Thread.sleep(forTimeInterval: 0.5)
        closeWindow()
    }

    /// Focuses a Pro Tools number box, clicks it (selecting the part under the click) and types
    /// `text` as real key presses; retries once. True when the box's value passes `until`.
    private func typeIntoBox(_ field: AXElement, _ text: String, until ok: @escaping (String) -> Bool) -> Bool {
        guard let f = field.frame else { return false }
        for _ in 0..<2 {
            field.set(kAXFocusedAttribute, kCFBooleanTrue)
            SyntheticInput.click(at: CGPoint(x: f.midX, y: f.midY))
            Thread.sleep(forTimeInterval: 0.2)
            SyntheticInput.typeKeys(text)
            if poll(timeout: 0.6, interval: 0.05, until: { ok(field.valueString) ? true : nil }) != nil { return true }
        }
        return false
    }

    // MARK: Session position (iPad timeline)

    /// The Edit window's Main Counter text field ("   12| 3| 240").
    func mainCounterField() -> AXElement? {
        guard let (_, app) = try? application(),
              let edit = app.windows.first(where: { $0.title.hasPrefix(matching.editWindowPrefix) }) else { return nil }
        return edit.findAll(maxDepth: 4, descendIntoMatches: false) {
            $0.role == kAXTextFieldRole && $0.title == "Main Counter"
        }.first
    }

    /// "   12| 3| 240" → 12 (nil when the counter isn't showing Bars|Beats).
    static func bar(ofCounter text: String) -> Int? {
        let parts = text.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3 else { return nil }
        return Int(parts[0])
    }

    /// "0:36.815" or "1:02:03.500" (Min:Sec counter) → seconds (nil for other counter formats).
    static func seconds(ofCounter text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.contains("|") else { return nil }
        let parts = t.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
        guard (2...3).contains(parts.count), let last = Double(parts.last!) else { return nil }
        var total = last
        var factor = 60.0
        for p in parts.dropLast().reversed() {
            guard let v = Int(p) else { return nil }
            total += Double(v) * factor
            factor *= 60
        }
        return total
    }

    /// Timeline position in the counter's own unit: bars (Bars|Beats) or whole seconds (Min:Sec).
    enum CounterUnit: String { case bars, seconds }
    static func counterPosition(_ text: String) -> (value: Int, unit: CounterUnit)? {
        if let b = bar(ofCounter: text) { return (b, .bars) }
        if let s = seconds(ofCounter: text) { return (Int(s), .seconds) }
        return nil
    }

    /// Brings Pro Tools forward even when Pluginsert is in the background (iPad commands).
    private func bringForward(_ running: NSRunningApplication, _ app: AXElement) throws {
        guard !running.isActive else { return }
        app.set(kAXFrontmostAttribute, kCFBooleanTrue)
        Self.bringToFront(running)
        guard poll(timeout: 1.5, interval: 0.03, until: { running.isActive ? true : nil }) != nil else {
            throw PTError.auxFailed("Couldn't bring Pro Tools to the front. Click in Pro Tools once and try again.")
        }
        Thread.sleep(forTimeInterval: 0.15)
    }

    /// Moves the playhead to the start of `bar`: keypad * puts the Main Counter into entry mode
    /// with its bar part selected → type the bar → Return. Falls back to clicking the counter.
    func locate(bar: Int) throws {
        let (running, app) = try application()
        try bringForward(running, app)
        guard let field = mainCounterField() else {
            throw PTError.auxFailed("Couldn't find Pro Tools' main counter — open the Edit window.")
        }
        let target = max(1, bar)
        func landed() -> Bool { Self.bar(ofCounter: field.valueString) == target }
        if landed() { return }
        SyntheticInput.key(67, flags: [.maskNumericPad])   // keypad *: main counter entry
        Thread.sleep(forTimeInterval: 0.15)
        SyntheticInput.typeKeys("\(target)")
        Thread.sleep(forTimeInterval: 0.1)
        SyntheticInput.key(36)
        if poll(timeout: 0.8, interval: 0.05, until: { landed() ? true : nil }) != nil { return }
        // Fallback: click the bar part (left side) of the counter and type.
        if let f = field.frame {
            SyntheticInput.click(at: CGPoint(x: f.minX + f.width * 0.25, y: f.midY))
            Thread.sleep(forTimeInterval: 0.2)
            SyntheticInput.typeKeys("\(target)")
            Thread.sleep(forTimeInterval: 0.1)
            SyntheticInput.key(36)
            if poll(timeout: 0.8, interval: 0.05, until: { landed() ? true : nil }) != nil { return }
        }
        ConfigStore.saveDiagnosticQuietly(field.dump(maxDepth: 2) + "\nvalue now: \(field.valueString)", name: "pluginsert-locate.txt")
        throw PTError.auxFailed("Couldn't move the playhead to bar \(target) (the counter shows \(field.valueString.trimmingCharacters(in: .whitespaces))).")
    }

    /// Moves the playhead to `seconds` when the counter shows Min:Sec: keypad * → minutes,
    /// "." to the seconds field, seconds, "." , 000 → Return. Falls back to clicking the counter.
    func locate(seconds: Int) throws {
        let (running, app) = try application()
        try bringForward(running, app)
        guard let field = mainCounterField() else {
            throw PTError.auxFailed("Couldn't find Pro Tools' main counter — open the Edit window.")
        }
        let target = max(0, seconds)
        func landed() -> Bool {
            guard let now = Self.seconds(ofCounter: field.valueString) else { return false }
            return abs(now - Double(target)) < 1
        }
        if landed() { return }
        let entry = "\(target / 60).\(String(format: "%02d", target % 60)).000"
        SyntheticInput.key(67, flags: [.maskNumericPad])   // keypad *: main counter entry
        Thread.sleep(forTimeInterval: 0.15)
        SyntheticInput.typeKeys(entry)
        Thread.sleep(forTimeInterval: 0.1)
        SyntheticInput.key(36)
        if poll(timeout: 0.8, interval: 0.05, until: { landed() ? true : nil }) != nil { return }
        if let f = field.frame {
            SyntheticInput.click(at: CGPoint(x: f.minX + f.width * 0.2, y: f.midY))
            Thread.sleep(forTimeInterval: 0.2)
            SyntheticInput.typeKeys(entry)
            Thread.sleep(forTimeInterval: 0.1)
            SyntheticInput.key(36)
            if poll(timeout: 0.8, interval: 0.05, until: { landed() ? true : nil }) != nil { return }
        }
        ConfigStore.saveDiagnosticQuietly(field.dump(maxDepth: 2) + "\ntyped: \(entry)\nvalue now: \(field.valueString)", name: "pluginsert-locate.txt")
        throw PTError.auxFailed("Couldn't move the playhead to \(target / 60):\(String(format: "%02d", target % 60)) (the counter shows \(field.valueString.trimmingCharacters(in: .whitespaces))).")
    }

    /// Moves the playhead to `value` in the counter's unit.
    func locate(_ value: Int, unit: CounterUnit) throws {
        switch unit {
        case .bars: try locate(bar: value)
        case .seconds: try locate(seconds: value)
        }
    }

    /// The session's end in the counter's unit: Option-Return (go to session end), read the counter, then go back.
    func sessionEnd() throws -> (value: Int, unit: CounterUnit) {
        let (running, app) = try application()
        try bringForward(running, app)
        guard let field = mainCounterField() else {
            throw PTError.auxFailed("Couldn't find Pro Tools' main counter — open the Edit window.")
        }
        let beforeText = field.valueString
        guard let before = Self.counterPosition(beforeText) else {
            throw PTError.auxFailed("Pro Tools' main counter shows “\(beforeText.trimmingCharacters(in: .whitespaces))” — set it to Bars|Beats or Min:Sec.")
        }
        SyntheticInput.key(36, flags: [.maskAlternate])
        var previous = beforeText
        let end = poll(timeout: 2, interval: 0.15) { () -> Int? in
            let now = field.valueString
            defer { previous = now }
            guard now != beforeText, now == previous, let p = Self.counterPosition(now), p.unit == before.unit else { return nil }
            return before.unit == .seconds ? Int((Self.seconds(ofCounter: now) ?? 0).rounded(.up)) : p.value
        } ?? before.value
        try? locate(before.value, unit: before.unit)
        return (max(end, 1), before.unit)
    }

    /// "  1| 1| 000" → true.
    static func isBarOne(_ location: String) -> Bool {
        let parts = location.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.count == 3 && parts[0] == "1" && parts[1] == "1" && Int(parts[2]) == 0
    }

    private func sortedTextFields(_ window: AXElement) -> [AXElement] {
        window.findAll(maxDepth: 10) { $0.role == kAXTextFieldRole && $0.frame != nil }
            .sorted { a, b in
                let fa = a.frame!, fb = b.frame!
                if abs(fa.midY - fb.midY) > 6 { return fa.midY < fb.midY }
                return fa.minX < fb.minX
            }
    }

    /// A dialog that appeared since `before`: a new window with text fields (not a menu or tooltip).
    private func newDialog(_ app: AXElement, before: [AXElement]) -> AXElement? {
        app.windows.first { w in
            !before.contains { $0.isSame(as: w) } && !isMenuContainer(w) && w.subrole != "AXHelpTag"
                && !w.findAll(maxDepth: 10, where: { $0.role == kAXTextFieldRole }).isEmpty
        }
    }

    /// Brings Pro Tools and its Edit window forward, goes back to the session start (Return),
    /// and opens the tempo/meter dialog with the ruler's "+" button (else the menu command).
    private func openConductorWindow(what: String, buttonTitle: String, menuKeywords: [String], rtz: Bool = true) throws -> (AXElement, AXElement) {
        let (running, app) = try application()
        if !running.isActive {
            // macOS often ignores activate() from a background app (e.g. when the iPad sends the
            // command); setting AXFrontmost through Accessibility is honoured.
            app.set(kAXFrontmostAttribute, kCFBooleanTrue)
            Self.bringToFront(running)
            guard poll(timeout: 1.5, interval: 0.03, until: { running.isActive ? true : nil }) != nil else {
                throw PTError.auxFailed("Couldn't bring Pro Tools to the front, so the \(what) wasn't changed. Click in Pro Tools once and try again.")
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        // A Time Operations window left open wouldn't count as "new": close it first.
        for w in app.windows where w.title.lowercased().hasPrefix("time operations") {
            if let close = w.findAll(maxDepth: 2, where: { $0.subrole == "AXCloseButton" }).first, let cf = close.frame {
                SyntheticInput.click(at: CGPoint(x: cf.midX, y: cf.midY))
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
        if let edit = app.windows.first(where: { $0.title.hasPrefix(matching.editWindowPrefix) }) {
            bringToFront(edit)
        }
        if rtz {
            SyntheticInput.key(36)   // Return = back to the session start (so the change lands at bar 1)
            Thread.sleep(forTimeInterval: 0.25)
        }

        var openers = editButtons(app, matching: { $0.contains(buttonTitle) })
        if let item = menuBarItem(app, keywords: menuKeywords) { openers.append(item) }
        for opener in openers {
            let before = app.windows
            if opener.role == kAXButtonRole, let f = opener.frame {
                SyntheticInput.click(at: CGPoint(x: f.midX, y: f.midY))
            } else {
                opener.setTimeout(0.3)
                opener.press()
            }
            var opened = poll(timeout: 2, interval: 0.05, until: { newDialog(app, before: before) })
            if opened == nil, opener.role == kAXButtonRole {
                // The click didn't open it: press the button through Accessibility instead.
                opener.setTimeout(0.3)
                opener.press()
                opened = poll(timeout: 2, interval: 0.05, until: { newDialog(app, before: before) })
            }
            if let opened {
                Thread.sleep(forTimeInterval: 0.2)
                ConfigStore.saveDiagnosticQuietly(opened.dump(maxDepth: 10), name: "pluginsert-\(what)-dialog.txt")
                return (app, opened)
            }
            if findOpenMenu(app) != nil { closeMenus(app) }
        }
        let file = writeDiagnostics(app, topic: what, keywords: [what])
        throw PTError.auxFailed("Couldn't open Pro Tools' \(what) change dialog. Show the \(what.capitalized) ruler in the Edit window (View › Rulers › \(what.capitalized)) and try again. Details saved to \(file) (shown in Finder) — please send it.")
    }

    /// Buttons in the Edit (and Transport) window whose title/description matches.
    func editButtons(_ app: AXElement, matching: (String) -> Bool) -> [AXElement] {
        app.windows.filter { $0.title.hasPrefix(matching_editPrefix) || $0.title.lowercased().hasPrefix("transport") }
            .flatMap { window in
                window.findAll(maxDepth: 10) { e in
                    (e.role == kAXButtonRole || e.role == kAXCheckBoxRole)
                        && matching((e.title + " " + e.axDescription + " " + (e.string(kAXHelpAttribute) ?? "")).lowercased())
                }
            }
    }

    private var matching_editPrefix: String { matching.editWindowPrefix }

    /// Writes every element whose text mentions one of `keywords` (Edit/Transport windows and
    /// the menu bar) to a file in Pluginsert's Diagnostics folder and shows it in Finder.
    /// Returns the file's path.
    func writeDiagnostics(_ app: AXElement, topic: String, keywords: [String]) -> String {
        var lines = ["Pluginsert \(topic) diagnostics", ""]
        for window in app.windows {
            for e in window.findAll(maxDepth: 10, where: { _ in true }) {
                let text = [e.title, e.axDescription, e.valueString, e.string(kAXHelpAttribute) ?? ""]
                    .joined(separator: " | ")
                if keywords.contains(where: { text.lowercased().contains($0) }) {
                    lines.append("[\(window.title)] \(e.role) \(e.subrole) — \(text) — actions: \(e.actionNames.joined(separator: ","))")
                }
            }
        }
        if topic == "tempo" || topic == "meter" || topic == "click" {
            for window in app.windows where window.title.hasPrefix(matching.editWindowPrefix) {
                lines.append("")
                lines.append("Full Edit window tree:")
                lines.append(window.dump(maxDepth: 9, maxLines: 6000))
            }
        }
        if let bar = app.element(kAXMenuBarAttribute) {
            lines.append("")
            lines.append("Menu bar:")
            for top in bar.children {
                let items = top.findAll(maxDepth: 3) { $0.role == kAXMenuItemRole && !$0.title.isEmpty }.map(\.title)
                lines.append("  \(top.title): \(items.joined(separator: ", "))")
            }
        }
        return ConfigStore.saveDiagnostic(lines.joined(separator: "\n"), name: "pluginsert-\(topic)-dump.txt")
    }

    /// Turns the click (metronome) on or off: Options menu › Click, else the click button in
    /// the Edit / Transport window, else keypad 7. Returns how it was done.
    func toggleClick() throws -> String {
        let (running, app) = try application()
        if !running.isActive {
            Self.bringToFront(running)
            _ = poll(timeout: 0.8, interval: 0.02) { running.isActive ? true : nil }
        }
        if let bar = app.element(kAXMenuBarAttribute),
           let item = bar.findAll(maxDepth: 4, where: { e in
               e.role == kAXMenuItemRole && e.isEnabled
                   && ["click", "metronome", "click/countoff"].contains(e.title.lowercased().trimmingCharacters(in: .whitespaces))
           }).first {
            item.press()
            return "menu"
        }
        if let button = editButtons(app, matching: { label in
            (label.contains("metronome") || label.contains("click")) && !label.contains("countoff") && !label.contains("options")
        }).first {
            button.setTimeout(0.3)
            button.press()
            return "button"
        }
        SyntheticInput.key(89, flags: [.maskNumericPad])   // keypad 7
        _ = writeDiagnostics(app, topic: "click", keywords: ["click", "metronome"])
        return "keypad"
    }

    /// A menu-bar item whose title contains one of `keywords` (searches submenus too).
    private func menuBarItem(_ app: AXElement, keywords: [String]) -> AXElement? {
        guard let bar = app.element(kAXMenuBarAttribute) else { return nil }
        func search(_ element: AXElement, depth: Int) -> AXElement? {
            for child in element.children {
                if child.role == kAXMenuItemRole {
                    let t = child.title.lowercased()
                    if keywords.contains(where: { t.contains($0) }) && child.isEnabled { return child }
                }
                if depth > 0, let found = search(child, depth: depth - 1) { return found }
            }
            return nil
        }
        return search(bar, depth: 6)
    }

    private func menuBarItemTitles(_ app: AXElement, menu: String) -> [String] {
        guard let bar = app.element(kAXMenuBarAttribute),
              let top = bar.children.first(where: { $0.title.lowercased() == menu }) else { return [] }
        return top.findAll(maxDepth: 2) { $0.role == kAXMenuItemRole && !$0.title.isEmpty }.map(\.title)
    }
}

// MARK: - Full diagnostics

extension ProToolsController {
    /// Everything needed to support tempo, meter and markers: every Pro Tools window's
    /// accessibility tree (the Memory Locations window opened for the occasion), and the menu bar.
    func fullDiagnostics() throws -> String {
        let (running, app) = try application()
        if !running.isActive {
            Self.bringToFront(running)
            _ = poll(timeout: 0.8, interval: 0.02) { running.isActive ? true : nil }
        }
        var out = ["Pluginsert full diagnostics", ""]
        // Open Memory Locations (⌘5) if it isn't, so its list is included.
        let hadMemory = app.windows.contains { $0.title.lowercased().hasPrefix("memory locations") }
        if !hadMemory {
            SyntheticInput.key(23, flags: [.maskCommand])
            _ = poll(timeout: 2, interval: 0.05) { app.windows.first { $0.title.lowercased().hasPrefix("memory locations") } }
        }
        out.append("Windows: " + app.windows.map { "“\($0.title)” (\($0.role)/\($0.subrole))" }.joined(separator: ", "))
        for window in app.windows {
            out.append("")
            out.append("===== Window “\(window.title)” =====")
            out.append(window.dump(maxDepth: 10, maxLines: 8000))
        }
        if !hadMemory { SyntheticInput.key(23, flags: [.maskCommand]) }
        if let bar = app.element(kAXMenuBarAttribute) {
            out.append("")
            out.append("===== Menu bar =====")
            for top in bar.children {
                let items = top.findAll(maxDepth: 4) { $0.role == kAXMenuItemRole && !$0.title.isEmpty }.map(\.title)
                out.append("\(top.title): \(items.joined(separator: " · "))")
            }
        }
        return out.joined(separator: "\n")
    }
}
