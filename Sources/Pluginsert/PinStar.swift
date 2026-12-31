import Foundation

/// Pinned pads stay at the top of their page; starred pads also have a linked copy on the Starred page.
extension AppConfig {
    static let starredName = "★ Starred"

    // MARK: Pins

    /// Pins the pad (after the ones pinned before it) or lets it go, just below the pinned ones.
    mutating func togglePin(page: Int, index: Int) {
        guard pages.indices.contains(page), pages[page].indices.contains(index), var pad = pages[page][index] else { return }
        let top = pages[page].prefix { $0?.pinned == true }.count
        let pin = pad.pinned != true
        pad.pinned = pin ? true : nil
        if pin || index < top {
            pages[page].remove(at: index)
            pages[page].insert(pad, at: pin ? top : top - 1)
        } else {
            pages[page][index] = pad
        }
    }

    // MARK: Dragging

    /// Puts the pad at `from` on the spot `to`. A pad that is there moves right, with the ones after it,
    /// up to the first empty spot. Pinned pads stay in front of the others. Returns where the pad went.
    @discardableResult
    mutating func movePad(page: Int, from: Int, to: Int) -> Int? {
        guard pages.indices.contains(page), pages[page].indices.contains(from), pages[page].indices.contains(to),
              let pad = pages[page][from] else { return nil }
        var pads = pages[page]
        let top = pads.prefix { $0?.pinned == true }.count
        if from < top {
            // Among the pinned pads.
            let spot = min(to, top - 1)
            pads.insert(pads.remove(at: from), at: spot)
            pages[page] = pads
            return spot
        }
        let spot = max(to, top)
        guard spot != from else { return from }
        pads[from] = nil
        if let free = pads[spot...].firstIndex(where: { $0 == nil }) {
            pads.remove(at: free)
            pads.insert(pad, at: spot)
        } else {
            // Full to the end: the ones before it close the gap instead.
            pads.remove(at: from)
            pads.insert(pad, at: spot)
        }
        pages[page] = pads
        return spot
    }

    // MARK: Stars

    /// The Starred page: the one with the linked copies, else an empty one by that name.
    var starredPage: Int? {
        pages.indices.first { pages[$0].contains { $0?.starOf != nil } }
            ?? pages.indices.first { pageName($0) == Self.starredName }
    }

    /// `pad` can be the original or its copy.
    func isStarred(_ pad: PluginSlot) -> Bool {
        pad.starOf != nil || pages.joined().contains { $0?.starOf == pad.id }
    }

    enum StarResult { case starred(newPageAt: Int?), unstarred, full }

    /// Call `syncStarred()` afterwards (AppState does, on every change).
    mutating func toggleStar(_ pad: PluginSlot) -> StarResult {
        let original = pad.starOf ?? pad.id
        if isStarred(pad) {
            for p in pages.indices {
                for i in pages[p].indices where pages[p][i]?.starOf == original { pages[p][i] = nil }
            }
            return .unstarred
        }
        var copy = pad
        copy.id = UUID()
        copy.starOf = original
        copy.fromScan = nil   // the scan must leave the copy alone
        copy.pinned = nil
        if let page = starredPage {
            guard let free = pages[page].firstIndex(where: { $0 == nil }) else { return .full }
            pages[page][free] = copy
            return .starred(newPageAt: nil)
        }
        insertPage(named: Self.starredName, at: 0)
        pages[0][0] = copy
        return .starred(newPageAt: 0)
    }

    /// Makes the copies match their originals, drops those whose original is gone, and removes the
    /// Starred page when it's empty. Returns where that page was.
    @discardableResult
    mutating func syncStarred() -> Int? {
        let page = starredPage
        guard let page else { return nil }
        var originals: [UUID: PluginSlot] = [:]
        for pad in pages.joined() { if let pad, pad.starOf == nil { originals[pad.id] = pad } }
        for p in pages.indices {
            for i in pages[p].indices {
                guard var copy = pages[p][i], let id = copy.starOf else { continue }
                if let original = originals[id] {
                    copy.name = original.name
                    copy.kind = original.kind
                    copy.menuPath = original.menuPath
                    copy.color = original.color
                    copy.maker = original.maker
                    copy.type = original.type
                    if copy != pages[p][i] { pages[p][i] = copy }
                } else {
                    pages[p][i] = nil
                }
            }
        }
        guard pages.count > 1, pageName(page) == Self.starredName, pages[page].allSatisfy({ $0 == nil }) else { return nil }
        while pageNames.count < pages.count { pageNames.append("") }
        pages.remove(at: page)
        pageNames.remove(at: page)
        return page
    }

    /// Saves an edited pad. Editing a copy on the Starred page edits the original.
    mutating func setPad(_ pad: PluginSlot?, page: Int, index: Int) {
        guard pages.indices.contains(page), pages[page].indices.contains(index) else { return }
        pages[page][index] = pad
        guard let pad, let original = pad.starOf else { return }
        for p in pages.indices {
            for i in pages[p].indices where pages[p][i]?.id == original {
                pages[p][i]?.name = pad.name
                pages[p][i]?.kind = pad.kind
                pages[p][i]?.menuPath = pad.menuPath
                pages[p][i]?.color = pad.color
            }
        }
    }
}
