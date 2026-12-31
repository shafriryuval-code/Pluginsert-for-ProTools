import AppKit
import Foundation

/// What the pads show: a page, or one type of plug-in from all pages.
enum Showing: Equatable {
    case page
    case type(String)
}

/// Asked in the status line when the chosen slot already has a plug-in.
struct ReplaceQuestion: Equatable {
    struct Used: Equatable {
        let track: String
        let name: String
    }
    let id = UUID()
    let plugin: PluginSlot
    let padIndex: Int?
    let slot: Int
    /// All the tracks the plug-in goes to; `used` are those where the slot isn't empty.
    let tracks: [String]
    let used: [Used]
    let fromFind: Bool

    var text: String {
        let letter = InsertSlot.letter(slot)
        guard tracks.count > 1 else {
            return "Slot \(letter) has \(used[0].name). Replace it with \(plugin.name)? Its settings and Pro Tools' undo history will be lost."
        }
        let list = used.map { "\($0.track) (\($0.name))" }.joined(separator: ", ")
        return "Slot \(letter) is used on \(used.count) of \(tracks.count) tracks: \(list). Replace with \(plugin.name)? "
            + "The old settings and Pro Tools' undo history will be lost."
    }
}

/// The last plug-in inserted, for Undo.
struct LastInsert: Equatable {
    struct Place: Equatable {
        let track: String
        let slot: Int
        /// What Pro Tools showed in the slot right after the insert.
        let contents: String
    }
    let id = UUID()
    let name: String
    let places: [Place]

    var whereText: String { places.map { "\($0.track) [\(InsertSlot.letter($0.slot))]" }.joined(separator: ", ") }
}

/// A page made with +. `from` is the page shown before.
struct AddedPage: Equatable {
    let index: Int
    let from: Int
}

extension AppState {
    // MARK: Find

    /// What is typed in the find field: the slot, if one was typed, and the plug-ins found.
    var finding: (slot: Int?, name: String, hits: [QuickFind.Hit])? { find(findText) }

    func find(_ text: String) -> (slot: Int?, name: String, hits: [QuickFind.Hit])? {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let names = knownPlugins.map(\.name) + config.pages.joined().compactMap { $0?.name }
        let (slot, name) = QuickFind.split(text, names: names)
        return (slot, name, QuickFind.hits(name, config: config, plugins: knownPlugins, used: usedPlugins))
    }

    /// Return in the find field.
    func insertFound() {
        // Return doesn't answer the Replace question: a second press must not replace anything.
        guard replaceQuestion == nil, let finding else { return }
        guard finding.hits.indices.contains(findChoice) else {
            log(.warning, "No plug-in called “\(finding.name)”")
            return
        }
        insertFound(finding.hits[findChoice].pad, slot: finding.slot)
    }

    func insertFound(_ pad: PluginSlot, slot: Int?) {
        insert(pad, padIndex: nil, slot: slot, asking: true, fromFind: true)
    }

    /// Arrow keys in the find field.
    func moveFindChoice(_ step: Int) {
        guard let count = finding?.hits.count, count > 0 else { return }
        let next = findChoice + step
        if (0..<count).contains(next) { findChoice = next }
        else if step == AppConfig.columns, findChoice / step < (count - 1) / step { findChoice = count - 1 }
    }

    /// Esc: first the question, then the text.
    func escapeFind() {
        if replaceQuestion != nil { keepSlot() }
        else if !findText.isEmpty { findText = "" }
    }

    // MARK: Types

    func show(_ what: Showing) {
        findText = ""
        showing = what
    }

    /// What the pads really show: the pages of the plug-in pads aren't shown themselves, their types are.
    var shown: Showing {
        if case .type(let type) = showing, padTypes.contains(type) { return showing }
        if showing == .page, !config.isPluginPage(page) { return .page }
        let types = padTypes
        return .type(lastType.flatMap { types.contains($0) ? $0 : nil } ?? types.first ?? "")
    }

    func showPage(_ index: Int) {
        findText = ""
        showing = .page
        page = index
    }

    /// The pads for a type.
    var filteredPads: [PluginSlot] {
        if case .type(let type) = shown { return pads(ofType: type) }
        return []
    }

    func pads(ofType type: String) -> [PluginSlot] {
        spots(ofType: type).compactMap { slot(page: $0.page, index: $0.index) }
    }

    func spots(ofType type: String) -> [PadSpot] { typeList.first { $0.type == type }?.spots ?? [] }

    var padTypes: [String] { typeList.map(\.type) }

    private var typeList: [(type: String, spots: [PadSpot])] {
        if let typesMemo { return typesMemo }
        let list = config.padsByType(known: QuickFind.byKey(knownPlugins))
        typesMemo = list
        return list
    }

    /// Drag-and-drop in a type (Mac and iPad). `id` makes sure it's still that pad.
    func movePad(inType type: String, id: UUID? = nil, from: Int, to: Int) {
        let spots = spots(ofType: type)
        guard from != to, spots.indices.contains(from), let pad = slot(page: spots[from].page, index: spots[from].index),
              id == nil || id == pad.id else { return }
        var updated = config   // changed in one go, so it's saved once
        guard let spot = updated.movePad(inType: spots, from: from, to: to) else {
            log(.info, "\(pad.name) is on your page \(pageName(spots[from].page)) — move it there")
            return
        }
        guard spot != from else { return }
        config = updated
        log(.info, "Moved \(pad.name) to spot \(spot + 1)")
    }

    // MARK: Replace and Undo

    func replaceSlot() {
        guard let question = replaceQuestion else { return }
        guard !busy else {
            log(.warning, "Still working in Pro Tools — press Replace again in a moment")
            return
        }
        replaceQuestion = nil
        run(question.plugin, on: question.tracks, slot: question.slot, padIndex: question.padIndex,
            agreed: question.used, fromFind: question.fromFind)
    }

    func keepSlot() {
        guard let question = replaceQuestion else { return }
        replaceQuestion = nil
        log(.info, question.used.count == 1 ? "Kept \(question.used[0].name) in slot \(InsertSlot.letter(question.slot))"
                                            : "Kept slot \(InsertSlot.letter(question.slot)) as it was")
    }

    /// What Undo would do now, or nil.
    var undoText: String? {
        if undoPage != nil { return "Remove the page you just added" }
        return lastInsert.map { "Remove \($0.name) from \($0.whereText). This clears Pro Tools' undo history." }
    }

    var undoID: String { undoPage.map { "page \($0.index)" } ?? lastInsert?.id.uuidString ?? "" }

    /// The added page, while it's still the last one and empty. One with pads on it stays.
    private var undoPage: AddedPage? {
        guard let added = addedPage, config.pages.count > 1, added.index == config.pages.count - 1,
              config.pages[added.index].allSatisfy({ $0 == nil }) else { return nil }
        return added
    }

    func undo() {
        guard let added = undoPage else { return undoInsert() }
        var updated = config   // changed in one go, so it's saved once
        let name = updated.pageName(added.index)
        updated.pages.remove(at: added.index)
        if updated.pageNames.indices.contains(added.index) { updated.pageNames.remove(at: added.index) }
        if page == added.index { page = min(added.from, updated.pages.count - 1) }
        config = updated
        log(.success, "Undo: removed the new page \(name)")
    }

    // MARK: The iPad's search

    func remoteFind(_ query: [String: String]) -> [String: Any] {
        func entry(_ pad: PluginSlot, _ onPage: Bool) -> [String: Any] {
            ["key": QuickFind.id(of: pad), "name": pad.name, "color": pad.color.hex, "send": pad.padKind == .send,
             "starred": config.isStarred(pad), "noPad": !onPage, "id": pad.id.uuidString, "pinned": onPage && pad.pinned == true]
        }
        // For dropping a search result: any page, without showing it on the Mac.
        if let n = Int(query["page"] ?? ""), config.pages.indices.contains(n) {
            return ["pads": config.pages[n].map { $0.map { entry($0, true) as Any } ?? NSNull() }]
        }
        if let type = query["type"] { return ["pads": pads(ofType: type).map { entry($0, true) }] }
        guard let found = find(query["q"] ?? "") else { return ["pads": [Any]()] }
        var answer: [String: Any] = ["name": found.name, "pads": found.hits.map { entry($0.pad, $0.onPage) }]
        if let slot = found.slot { answer["slot"] = slot }
        return answer
    }

    func remotePad(_ key: String) -> PluginSlot? {
        QuickFind.uniquePads(config).first { QuickFind.id(of: $0) == key }
            ?? knownPlugins.lazy.map { QuickFind.pad(for: $0, config: self.config) }.first { QuickFind.id(of: $0) == key }
    }

    /// Takes the last inserted plug-in out again, on every track it went to.
    func undoInsert() {
        guard let last = lastInsert else { return }
        guard !busy else {
            log(.warning, "Still working in Pro Tools — press Undo again in a moment")
            return
        }
        busy = true
        replaceQuestion = nil
        log(.info, "Removing \(last.name) from \(last.whereText)…")
        let controller = proTools
        worker.async { [weak self] in
            var removed: [LastInsert.Place] = [], left: [LastInsert.Place] = [], failures: [String] = []
            for place in last.places {
                do {
                    try controller.removePlugin(fromSlot: place.slot, onTrack: place.track, expected: place.contents)
                    removed.append(place)
                } catch {
                    failures.append(error.localizedDescription)
                    // Changed by hand: not ours to undo any more. Anything else can be tried again.
                    if case PTError.slotChanged = error {} else { left.append(place) }
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if self.lastInsert == last { self.lastInsert = left.isEmpty ? nil : LastInsert(name: last.name, places: left) }
                if !removed.isEmpty {
                    self.log(.success, "Undo: removed \(last.name) from \(LastInsert(name: last.name, places: removed).whereText)")
                }
                failures.forEach { self.log(.error, "Undo: \($0)") }
            }
        }
    }

    // MARK: The window

    static let shortcutText = "⌃⌥⌘P"

    /// The main window (not the Transport panel or a sheet).
    static weak var window: NSWindow?

    func startFind() {
        SyntheticInput.makeWay = Self.makeWay
        HotKey.pressed = { [weak self] in self?.shortcutPressed() }
        if !HotKey.register() {
            log(.warning, "The shortcut \(Self.shortcutText) is used by another app, so it doesn't open Pluginsert")
        }
    }

    /// Pro Tools can hang when it loses the keyboard with one of its slot menus open and gets other clicks
    /// before that menu is gone, so an open menu is closed first.
    private func shortcutPressed() {
        guard !busy, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == ProToolsController.bundleID else { return bringForward() }
        let controller = proTools
        worker.async { [weak self] in
            controller.closeOpenMenu()
            DispatchQueue.main.async { self?.bringForward() }
        }
    }

    /// Pluginsert in front, with the cursor in the find field.
    func bringForward() {
        NSApp.activate(ignoringOtherApps: true)
        guard let window = Self.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if window.attachedSheet == nil { focusFind += 1 }
    }

    private static var wayTimer: Timer?

    /// Lets the mouse through a window kept on top for a moment: Pro Tools may be under it.
    /// `hide`: also out of sight, for reading track colours from the screen.
    private static func makeWay(hide: Bool) {
        var wasInTheWay = false
        let change = {
            guard let window = Self.window, window.level != .normal, window.isVisible else { return }
            window.ignoresMouseEvents = true
            if hide {
                wasInTheWay = window.alphaValue > 0
                window.alphaValue = 0
            }
            wayTimer?.invalidate()
            wayTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in
                window.ignoresMouseEvents = false
                window.alphaValue = 1
            }
        }
        if Thread.isMainThread { change() } else { DispatchQueue.main.sync(execute: change) }
        if wasInTheWay { usleep(120_000) }
    }
}
