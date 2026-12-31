import Foundation

/// Where a pad is stored.
struct PadSpot: Equatable {
    let page: Int
    let index: Int
}

/// The plug-in pads are shown by type. The "PLUGINS n" pages (and other pages made by the scan) are only
/// where they are stored, so those have no tab; SENDS, Starred and your own pages do.
extension AppConfig {
    func isPluginPage(_ index: Int) -> Bool {
        guard pages.indices.contains(index) else { return false }
        let pads = pages[index].compactMap { $0 }
        guard pads.allSatisfy({ $0.padKind == .plugin && $0.starOf == nil }) else { return false }
        let name = pageName(index).uppercased()
        return name.hasPrefix("PLUGINS ") && Int(name.dropFirst(8)) != nil
            || !pads.isEmpty && pads.allSatisfy { $0.fromScan == true }
    }

    func spot(of id: UUID) -> PadSpot? {
        for p in pages.indices {
            if let i = pages[p].firstIndex(where: { $0?.id == id }) { return PadSpot(page: p, index: i) }
        }
        return nil
    }

    /// The pads of each type, each plug-in once: pinned ones first, those on your own pages last.
    func padsByType(known: [String: PluginScanner.Found]) -> [(type: String, spots: [PadSpot])] {
        var spots: [UUID: PadSpot] = [:]
        for p in pages.indices { for i in pages[p].indices { if let pad = pages[p][i] { spots[pad.id] = PadSpot(page: p, index: i) } } }
        let stored = pages.indices.map(isPluginPage)
        let pads = QuickFind.uniquePads(self).filter { $0.padKind == .plugin }
        var byType: [String: [(rank: Int, spot: PadSpot)]] = [:]
        for (n, pad) in pads.enumerated() {
            guard let spot = spots[pad.id] else { continue }
            let rank = (stored[spot.page] ? 0 : 2_000_000) + (pad.pinned == true ? 0 : 1_000_000) + n
            byType[QuickFind.type(of: pad, known: known), default: []].append((rank, spot))
        }
        return QuickFind.types(pads, known: known).map { type in
            (type, (byType[type] ?? []).sorted { $0.rank < $1.rank }.map(\.spot))
        }
    }

    /// Dragging in a type: the pad takes the spot and the others move over. Pads on your own pages don't move
    /// and pinned pads stay first. Returns the pad's new place in the type.
    mutating func movePad(inType spots: [PadSpot], from: Int, to: Int) -> Int? {
        let movable = Array(spots.prefix { isPluginPage($0.page) })
        guard movable.indices.contains(from), spots.indices.contains(to) else { return nil }
        var pads = movable.map { pages[$0.page][$0.index] }
        let pinned = pads.prefix { $0?.pinned == true }.count
        let spot = from < pinned ? min(to, pinned - 1) : min(max(to, pinned), pads.count - 1)
        guard spot != from else { return from }
        pads.insert(pads.remove(at: from), at: spot)
        let places = movable.sorted { ($0.page, $0.index) < ($1.page, $1.index) }
        for (place, pad) in zip(places, pads) { pages[place.page][place.index] = pad }
        return spot
    }
}
