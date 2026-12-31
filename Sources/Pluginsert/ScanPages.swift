import Foundation

/// The pads made by Tools › Scan Plug-ins, on pages named after their manufacturers or types.
extension AppConfig {
    /// The plug-ins (`PluginScanner.key`) that have a pad made by the scan.
    var scannedKeys: Set<String> {
        Set(pages.joined().compactMap { pad in
            guard let pad, pad.fromScan == true else { return nil }
            return PluginScanner.key(pad.menuPath)
        })
    }

    /// A page with scanned pads and nothing else: the scan may replace it.
    private func isScanPage(_ index: Int) -> Bool {
        let pads = pages[index].compactMap { $0 }
        return !pads.isEmpty && pads.allSatisfy { $0.fromScan == true }
    }

    /// The empty "PLUGINS 1" a new install starts with (or an emptied one).
    private func isPlaceholder(_ index: Int) -> Bool {
        pages[index].allSatisfy { $0 == nil } && pageName(index).uppercased().hasPrefix("PLUGINS ")
            && Int(pageName(index).dropFirst(8)) != nil
    }

    /// Removes every page, your own too, and starts over with one empty page (and SENDS if there was one).
    mutating func clearAllPages() {
        let hadSends = pages.indices.contains { pageName($0).lowercased() == "sends" }
        pages = [AppConfig.emptyPage]
        pageNames = ["PLUGINS 1"]
        if hadSends { insertPage(named: "SENDS", at: 1) }
    }

    /// A plug-in scan starts from nothing: every page goes, your own too, but the sends stay.
    mutating func clearForPluginScan() {
        let sends = pages.indices.first { pageName($0).lowercased() == "sends" }.map { pages[$0] }
        clearAllPages()
        if let sends, let index = pages.indices.first(where: { pageName($0).lowercased() == "sends" }) { pages[index] = sends }
    }

    /// A sends scan starts from nothing: the SENDS page is emptied and send pads elsewhere go too.
    mutating func clearForSendsScan() {
        for p in pages.indices {
            if pageName(p).lowercased() == "sends" { pages[p] = AppConfig.emptyPage; continue }
            for i in pages[p].indices where pages[p][i]?.padKind == .send { pages[p][i] = nil }
        }
    }

    private struct PadGroup {
        let name: String
        let pads: [PluginSlot]
    }

    /// The groups one after the other, the biggest first and "Other" last (Most Used: full pages, sorted by type).
    private static func inGroupOrder(_ pads: [(group: String, pad: PluginSlot)]) -> [(group: String, pad: PluginSlot)] {
        sortedGroups(pads).flatMap { group in group.pads.map { (group: group.name, pad: $0) } }
    }

    private static func sortedGroups(_ pads: [(group: String, pad: PluginSlot)]) -> [PadGroup] {
        var byGroup: [String: [PluginSlot]] = [:]
        for item in pads { byGroup[item.group, default: []].append(item.pad) }
        return byGroup.map { PadGroup(name: $0.key, pads: $0.value) }.sorted { (a: PadGroup, b: PadGroup) -> Bool in
            if (a.name == PluginType.other) != (b.name == PluginType.other) { return b.name == PluginType.other }
            if a.pads.count != b.pads.count { return a.pads.count > b.pads.count }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Pages for `pads`, the group (manufacturer or type) with the most plug-ins first and "Other"
    /// last. Each page is filled up with the next groups that still fit whole; only a group with more
    /// than a page of plug-ins is split. With `ownPage` groups never share a page.
    static func groupedPages(_ pads: [(group: String, pad: PluginSlot)], ownPage: Bool = false) -> [(name: String, pads: [PluginSlot?])] {
        var groups = sortedGroups(pads)
        var result: [(name: String, pads: [PluginSlot?])] = []
        if ownPage {
            for group in groups {
                let count = (group.pads.count + padsPerPage - 1) / padsPerPage
                for n in 0..<count {
                    let part = group.pads.dropFirst(n * padsPerPage).prefix(padsPerPage)
                    result.append((count > 1 ? "\(group.name) \(n + 1)" : group.name, normalized(part.map { Optional($0) })))
                }
            }
            return result
        }
        while !groups.isEmpty {
            var page: [PluginSlot] = []
            var names: [String] = []
            var left: [PadGroup] = []
            for group in groups {
                let room = padsPerPage - page.count
                if group.pads.count <= room {
                    page += group.pads
                    names.append(group.name)
                } else if page.isEmpty {
                    // Bigger than a page: the rest starts the next one.
                    page = Array(group.pads.prefix(padsPerPage))
                    names.append(group.name)
                    left.append(PadGroup(name: group.name, pads: Array(group.pads.dropFirst(padsPerPage))))
                } else {
                    left.append(group)
                }
            }
            let pinnedFirst = page.filter { $0.pinned == true } + page.filter { $0.pinned != true }
            result.append((pageLabel(names), normalized(pinnedFirst.map { Optional($0) })))
            groups = left
        }
        return result
    }

    /// The makers or types on a page, biggest first: all of them up to four, else three and how many more.
    static func pageLabel(_ makers: [String]) -> String {
        let shown = makers.prefix(makers.count > 4 ? 3 : 4).joined(separator: " · ")
        return makers.count > 4 ? "\(shown) +\(makers.count - 3)" : shown
    }

    /// Makes the scanned pads match what was ticked and lays them out by manufacturer or type (`scanLayout`).
    /// Pads coloured by hand keep their colour.
    /// Pages with a pad of your own never move or change, apart from the colours of scanned pads and unticked ones on them.
    /// Scanned pads of plug-ins that aren't in `found` (the other Mac's) stay.
    /// Returns the page to show (nil if there are no scanned pages).
    mutating func setScannedPads(found: [PluginScanner.Found], ticked: Set<String>) -> (added: Int, removed: Int, page: Int?) {
        let have = scannedKeys
        var order: [String: Int] = [:]
        var makers: [String: String] = [:]
        var types: [String: String] = [:]
        for (n, plugin) in found.enumerated() {
            let key = PluginScanner.key(plugin.menuPath)
            order[key] = n
            makers[key] = plugin.maker
            types[key] = plugin.type
        }

        var removed = 0
        var kept: [PluginSlot] = []
        var old: [Int] = []
        for p in pages.indices {
            let ours = isScanPage(p)
            if ours || isPlaceholder(p) { old.append(p) }
            for i in pages[p].indices {
                guard var pad = pages[p][i], pad.fromScan == true else { continue }
                let key = PluginScanner.key(pad.menuPath)
                if order[key] != nil && !ticked.contains(key) {
                    pages[p][i] = nil
                    removed += 1
                } else if ours {
                    pad.maker = pad.maker ?? makers[key] ?? "Other"
                    pad.type = types[key] ?? pad.type ?? PluginType.other
                    kept.append(pad)
                }
            }
        }

        // Most Used: a scan page you put a pad on yourself stays as it is, but its free spots are filled.
        let mixed = !scanMostUsed ? [] : pages.indices.filter { p in
            !isScanPage(p) && pages[p].contains { $0?.fromScan == true }
        }
        let own = Set(mixed.flatMap { pages[$0].compactMap { $0 } }.map { PluginScanner.key($0.menuPath) })
        let new = found.filter {
            let key = PluginScanner.key($0.menuPath)
            return ticked.contains(key) && !have.contains(key) && !own.contains(key)
        }.map { item in
            PluginSlot(name: item.name, menuPath: item.menuPath,
                       color: RGB(r: 98, g: 102, b: 112),   // set below
                       fromScan: true, maker: item.maker, type: item.type)
        }
        // In the scan's order; pads it doesn't know keep their order after the others.
        var ranked: [(rank: Int, pad: PluginSlot)] = []
        for pad in kept + new {
            // Pinned pads first, in the order they had.
            let rank = pad.pinned == true ? ranked.count - 1_000_000 : order[PluginScanner.key(pad.menuPath)] ?? found.count + ranked.count
            ranked.append((rank, pad))
        }
        ranked.sort { $0.rank < $1.rank }
        // Pads you renamed keep your name.
        let names = Dictionary(found.map { (PluginScanner.key($0.menuPath), $0) }, uniquingKeysWith: { a, _ in a })
        let short = PadNames.short(ranked.compactMap { names[PluginScanner.key($0.pad.menuPath)] },
                                   besides: mixed.flatMap { pages[$0].compactMap { $0?.name } })
        let layout = scanLayout
        let colours = PluginScanner.colours(makers: Set(found.map(\.maker) + kept.map { $0.maker ?? "Other" }))
        // Scanned pads on pages with a pad of your own stay where they are but get the chosen colours too.
        for p in pages.indices where !old.contains(p) {
            for i in pages[p].indices {
                guard let pad = pages[p][i], pad.fromScan == true, PluginScanner.scanColours.contains(pad.color) else { continue }
                let key = PluginScanner.key(pad.menuPath)
                let colour = layout == .type ? PluginType.colours[types[key] ?? pad.type ?? PluginType.other]
                    : colours[makers[key] ?? pad.maker ?? "Other"]
                if let colour { pages[p][i]?.color = colour }
            }
        }
        var all = ranked.map { item -> (group: String, pad: PluginSlot) in
            var pad = item.pad
            let key = PluginScanner.key(pad.menuPath)
            if let plugin = names[key], [plugin.name, PadNames.short(plugin.name, maker: plugin.maker)].contains(pad.name) {
                pad.name = short[key] ?? pad.name
            }
            let type = pad.type ?? PluginType.other
            let maker = pad.maker ?? "Other"
            if PluginScanner.scanColours.contains(pad.color) {
                pad.color = (layout == .type ? PluginType.colours[type] : colours[maker]) ?? pad.color
            }
            return (layout == .type ? type : PluginScanner.makerName(maker), pad)
        }

        if scanMostUsed { all = Self.inGroupOrder(all) }
        for p in mixed {
            for i in ((pages[p].lastIndex { $0 != nil } ?? -1) + 1)..<pages[p].count where !all.isEmpty {
                pages[p][i] = all.removeFirst().pad
            }
        }

        while pageNames.count < pages.count { pageNames.append("") }
        for p in old.reversed() {
            pages.remove(at: p)
            pageNames.remove(at: p)
        }
        // Where they were before, else in front of the SENDS page.
        let start = old.first ?? pages.indices.first { pageName($0).lowercased() == "sends" } ?? pages.count
        var fresh: [(name: String, pads: [PluginSlot?])] = []
        if scanMostUsed {
            for from in stride(from: 0, to: all.count, by: Self.padsPerPage) {
                let part = all.dropFirst(from).prefix(Self.padsPerPage).map(\.pad)
                let pinnedFirst = part.filter { $0.pinned == true } + part.filter { $0.pinned != true }
                fresh.append(("", Self.normalized(pinnedFirst.map { Optional($0) })))
            }
        } else {
            fresh = Self.groupedPages(all, ownPage: layout == .type)
        }
        let empty = fresh.isEmpty
        // PLUGINS 1, 2… around the pages that stay and have such a name.
        let named = pages.indices.filter { pageName($0).uppercased().hasPrefix("PLUGINS ") }
        let taken = Set(named.map { pageName($0).uppercased() })
        var number = 0
        func next() -> String {
            repeat { number += 1 } while taken.contains("PLUGINS \(number)")
            return "PLUGINS \(number)"
        }
        if scanMostUsed {
            for n in fresh.indices { fresh[n].name = next() }
            // Then an empty page for your own pads, unless there is a page with only those.
            let hasOwn = named.contains { !pages[$0].contains { $0?.fromScan == true } }
            if !(all.isEmpty && scannedKeys.isEmpty) && !hasOwn { fresh.append((next(), Self.emptyPage)) }
        }
        if fresh.isEmpty && !old.isEmpty { fresh.append((next(), Self.emptyPage)) }
        for (n, page) in fresh.enumerated() {
            insertPage(named: page.name, at: start + n)
            pages[start + n] = page.pads
        }
        // The Starred page goes when nothing starred is left; the pages after it move up.
        let gone = syncStarred()
        let shown = gone.map { $0 < start ? start - 1 : start } ?? start
        return (new.count, removed, empty ? (new.isEmpty ? nil : mixed.first) : shown)
    }
}
