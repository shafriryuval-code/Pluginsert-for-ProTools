import Foundation

/// The find field on the Mac: "pro q", or an insert letter and a name, "b pro-q".
enum QuickFind {
    struct Hit: Equatable {
        let pad: PluginSlot
        /// False for a plug-in that is installed but isn't on any page.
        let onPage: Bool
    }

    /// What was typed, split into the insert (0 = A) and the name. `names` are the plug-ins there are:
    /// "a type" is the plug-in "A Type Multiband", not "type" in insert A.
    static func split(_ text: String, names: [String]) -> (slot: Int?, name: String) {
        let clean = text.trimmingCharacters(in: .whitespaces)
        let parts = clean.split(maxSplits: 1, whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, parts[0].count == 1,
              let slot = Array("abcdefghij").firstIndex(of: Character(parts[0].lowercased())),
              slot < AppConfig.insertCount, !PluginScanner.key(parts[1]).isEmpty else { return (nil, clean) }
        let whole = PluginScanner.key(clean)
        let isName = names.contains { name in
            guard PluginScanner.key(name).hasPrefix(whole) else { return false }
            // The name itself must start with a one-letter word ("c la2a" isn't "CLA-2A").
            return name.split { !$0.isLetter && !$0.isNumber }.first.map { $0.lowercased() == parts[0].lowercased() } ?? false
        }
        return isName ? (nil, clean) : (slot, parts[1])
    }

    /// Every pad once: a plug-in on two pages, or its copy on the Starred page, isn't repeated.
    static func uniquePads(_ config: AppConfig) -> [PluginSlot] {
        // The pads behind the types win from copies on your own pages.
        let order = config.pages.indices.filter(config.isPluginPage) + config.pages.indices.filter { !config.isPluginPage($0) }
        let pads = order.flatMap { config.pages[$0].compactMap { $0 } }
        var seen = Set<String>()
        return (pads.filter { $0.starOf == nil } + pads.filter { $0.starOf != nil }).filter { seen.insert(id(of: $0)).inserted }
    }

    static func id(of pad: PluginSlot) -> String { pad.padKind.rawValue + ":" + PluginScanner.key(pad.menuPath) }

    /// Pads first, then the other plug-ins. Names come before manufacturers.
    static func hits(_ name: String, config: AppConfig, plugins: [PluginScanner.Found], used: Set<String>, most: Int = 48) -> [Hit] {
        let text = PluginScanner.key(name)
        guard !text.isEmpty else { return [] }
        let known = byKey(plugins)
        let pads = uniquePads(config)
        // A pad is found by the name on it and by the plug-in's full name.
        let named = pads.map { PluginScanner.Found(name: $0.name, menuPath: id(of: $0), maker: "") }
            + pads.compactMap { pad in
                guard pad.padKind == .plugin, let plugin = known[PluginScanner.key(pad.menuPath)] else { return nil }
                return PluginScanner.Found(name: plugin.name, menuPath: id(of: pad), maker: plugin.maker)
            }
        let onPages = Set(pads.filter { $0.padKind == .plugin }.map { PluginScanner.key($0.menuPath) })
        let others = plugins.filter { !onPages.contains(PluginScanner.key($0.menuPath)) }
        let padsByID = Dictionary(pads.map { (id(of: $0), $0) }, uniquingKeysWith: { a, _ in a })
        func maker(_ key: String?) -> Bool {
            guard let key, !key.isEmpty else { return false }
            return PluginScanner.key(PluginScanner.makerName(key)).hasPrefix(text) || PluginScanner.key(key).hasPrefix(text)
        }

        var found = PadNames.matches(name, in: named, used: [], most: named.count).compactMap { padsByID[$0.menuPath] }
        found += pads.filter { maker($0.maker ?? known[PluginScanner.key($0.menuPath)]?.maker) }
        var rest = PadNames.matches(name, in: others, used: used, most: others.count)
        rest += others.filter { maker($0.maker) }

        var seen = Set<String>()
        let all = found.map { Hit(pad: $0, onPage: true) } + rest.map { Hit(pad: pad(for: $0, config: config), onPage: false) }
        return Array(all.filter { seen.insert(id(of: $0.pad)).inserted }.prefix(most))
    }

    /// A pad for a plug-in that has none.
    static func pad(for plugin: PluginScanner.Found, config: AppConfig) -> PluginSlot {
        PluginSlot(name: PadNames.short(plugin.name, maker: plugin.maker), menuPath: plugin.menuPath,
                   color: config.scanColour(of: plugin), maker: plugin.maker, type: plugin.type)
    }

    static func byKey(_ plugins: [PluginScanner.Found]) -> [String: PluginScanner.Found] {
        Dictionary(plugins.map { (PluginScanner.key($0.menuPath), $0) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Types

    static func type(of pad: PluginSlot, known: [String: PluginScanner.Found]) -> String {
        pad.type ?? known[PluginScanner.key(pad.menuPath)]?.type ?? PluginType.other
    }

    /// The types of the plug-in pads, the one with the most pads first and Other last.
    static func types(_ pads: [PluginSlot], known: [String: PluginScanner.Found]) -> [String] {
        let counts = pads.filter { $0.padKind == .plugin }.reduce(into: [String: Int]()) { $0[type(of: $1, known: known), default: 0] += 1 }
        return counts.keys.sorted { a, b in
            if (a == PluginType.other) != (b == PluginType.other) { return b == PluginType.other }
            return counts[a]! == counts[b]! ? a < b : counts[a]! > counts[b]!
        }
    }
}
