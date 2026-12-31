import Foundation

/// A plug-in found by the search, dropped on a pad (Mac and iPad).
extension AppConfig {
    enum DropResult: Equatable {
        case placed
        case full
        /// Sends have no type.
        case sendInType
        /// Shown in the type, but it's on one of your own pages, so it can't be moved here.
        case onOwnPage(Int)
    }

    private func spot(of pad: PluginSlot, onPage page: Int) -> Int? {
        let id = QuickFind.id(of: pad)
        return pages[page].firstIndex { $0.map { QuickFind.id(of: $0) == id } ?? false }
    }

    /// On a page: the pad takes the spot, the ones there move right. A plug-in that is already on the page moves.
    /// `index` nil: the first empty spot.
    mutating func dropPad(_ pad: PluginSlot, onPage page: Int, at index: Int?, known: [String: PluginScanner.Found]) -> DropResult {
        guard pages.indices.contains(page) else { return .full }
        if let from = spot(of: pad, onPage: page) {
            if let index { movePad(page: page, from: from, to: index) }
            return .placed
        }
        guard let free = pages[page].firstIndex(where: { $0 == nil }) else { return .full }
        if starredPage == page, pad.padKind == .plugin {
            // Only linked copies belong there, so the plug-in needs a pad of its own.
            let original = pages.joined().compactMap { $0 }.first { $0.starOf == nil && QuickFind.id(of: $0) == QuickFind.id(of: pad) }
                ?? store(pad, type: QuickFind.type(of: pad, known: known))
            guard case .starred = toggleStar(original) else { return .full }
        } else {
            var copy = pad
            copy.id = UUID()
            copy.fromScan = nil   // the scan leaves your own pages alone
            copy.pinned = nil
            copy.starOf = nil
            pages[page][free] = copy
        }
        if let index { movePad(page: page, from: free, to: index) }
        return .placed
    }

    /// In a type, where each plug-in is shown once: a new pad, or the one it has, moved here from its other type.
    /// `index` nil: at the end.
    mutating func dropPad(_ pad: PluginSlot, inType type: String, at index: Int?, known: [String: PluginScanner.Found]) -> DropResult {
        guard pad.padKind == .plugin else { return .sendInType }
        let id = QuickFind.id(of: pad)
        let target: PluginSlot
        if let old = QuickFind.uniquePads(self).first(where: { QuickFind.id(of: $0) == id }), let spot = spot(of: old.id) {
            let oldType = QuickFind.type(of: old, known: known)
            if !isPluginPage(spot.page), oldType == type { return .onOwnPage(spot.page) }
            if oldType != type {
                pages[spot.page][spot.index]?.type = type
                if old.color == PluginType.colours[oldType], let colour = PluginType.colours[type] { pages[spot.page][spot.index]?.color = colour }
            }
            target = old
        } else {
            target = store(pad, type: type)
        }
        let spots = padsByType(known: known).first { $0.type == type }?.spots ?? []
        if let from = spots.firstIndex(where: { pages[$0.page][$0.index]?.id == target.id }) {
            _ = movePad(inType: spots, from: from, to: min(index ?? .max, spots.count - 1))
        }
        return .placed
    }

    /// Puts a new pad on the pages behind the types.
    private mutating func store(_ pad: PluginSlot, type: String) -> PluginSlot {
        var new = pad
        new.id = UUID()
        new.fromScan = true   // keeps the page one of those behind the types
        new.pinned = nil
        new.starOf = nil
        if scanLayout == .type, let colour = PluginType.colours[type] { new.color = colour }
        new.type = type
        for page in pages.indices.reversed() where isPluginPage(page) {
            if let free = pages[page].firstIndex(where: { $0 == nil }) {
                pages[page][free] = new
                return new
            }
        }
        let names = Set(pages.indices.map { pageName($0).uppercased() })
        let number = (1...).first { !names.contains("PLUGINS \($0)") }!
        insertPage(named: "PLUGINS \(number)", at: pages.count)
        pages[pages.count - 1][0] = new
        return new
    }
}
