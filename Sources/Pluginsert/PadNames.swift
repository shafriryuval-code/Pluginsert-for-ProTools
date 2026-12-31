import Foundation

/// Names on pads, and finding a plug-in from the first letters typed in the pad editor.
enum PadNames {
    /// Brands at the start of plug-in names, longest first. Not here: names that mean nothing without
    /// the brand ("Fairchild 670", "Pultec EQP-1A", "Helios Type 69").
    private static let brands: [String: [String]] = [
        "uaudio": ["UADx ", "UAD ", "UA ", "Empirical Labs ", "Teletronix ", "Manley ", "Chandler Limited ", "Little Labs ",
                   "Lexicon ", "Roland ", "Ampex ", "AMS ", "MXR ", "Fuchs "],
        "fabfilter": ["FabFilter "], "ssl": ["SSL Native ", "SSL "], "tokyodawnlabs": ["TDR "],
        "plugin-alliance": ["Black Box Analog Design ", "Shadow Hills ", "Bettermaker ", "Millennia ", "Lindell ", "Vertigo ",
                            "NEOLD ", "Maag ", "ADA ", "bx "],
        "valhalladsp": ["Valhalla"], "softube": ["Weiss "], "bleass": ["BLEASS "], "orraaudio": ["Orra "],
    ]

    /// "UADx Teletronix LA-2A Gray" → "LA-2A Gray"
    static func short(_ name: String, maker: String) -> String {
        var rest = name
        for brand in brands[maker] ?? [] where rest.hasPrefix(brand) && rest.count >= brand.count + 2 {
            rest.removeFirst(brand.count)
        }
        return rest
    }

    /// Names for a set of plug-ins (by `PluginScanner.key`), without the manufacturer. If two would get the
    /// same name, or one of `besides`, only one does (the UAD-2 version before the UADx one); the other keeps its full name.
    static func short(_ plugins: [PluginScanner.Found], besides: [String] = []) -> [String: String] {
        // A short name mustn't be another plug-in's full one (there are two Ampeg SVTVRs).
        var taken = Set(plugins.map { PluginScanner.key($0.name) } + besides.map(PluginScanner.key))
        var result: [String: String] = [:]
        let native = { (plugin: PluginScanner.Found) in plugin.name.hasPrefix("UADx ") }
        for plugin in plugins.filter({ !native($0) }) + plugins.filter(native) {
            let name = short(plugin.name, maker: plugin.maker)
            result[PluginScanner.key(plugin.menuPath)] = name == plugin.name || taken.insert(PluginScanner.key(name)).inserted ? name : plugin.name
        }
        return result
    }

    /// Plug-ins for the typed letters, the best first: names that start with them (with or without the
    /// manufacturer), then a word that does, then the letters anywhere. Used plug-ins go before others.
    static func matches(_ typed: String, in plugins: [PluginScanner.Found], used: Set<String>, most: Int = 6) -> [PluginScanner.Found] {
        let text = PluginScanner.key(typed)
        guard !text.isEmpty else { return [] }
        let words = typed.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var ranked: [(score: Int, order: Int, plugin: PluginScanner.Found)] = []
        for (order, plugin) in plugins.enumerated() {
            let full = PluginScanner.key(plugin.name)
            var score: Int
            if PluginScanner.key(short(plugin.name, maker: plugin.maker)).hasPrefix(text) || full.hasPrefix(text) {
                score = 0
            } else {
                let parts = plugin.name.split { !$0.isLetter && !$0.isNumber }.map(String.init)
                if parts.indices.contains(where: { PluginScanner.key(parts[$0...].joined()).hasPrefix(text) }) {
                    score = 2
                } else if full.contains(text) || words.allSatisfy({ full.contains($0) }) {
                    score = 4
                } else {
                    continue
                }
            }
            if !used.contains(PluginScanner.key(plugin.menuPath)) { score += 1 }
            ranked.append((score, order, plugin))
        }
        ranked.sort { $0.score == $1.score ? $0.order < $1.order : $0.score < $1.score }
        return ranked.prefix(most).map(\.plugin)
    }

    /// What to put after the typed letters: "pro-q" → " 3". Nil if the name doesn't start that way.
    static func completion(of typed: String, with plugin: PluginScanner.Found) -> String? {
        for name in [short(plugin.name, maker: plugin.maker), plugin.name] {
            if let start = name.range(of: typed, options: [.anchored, .caseInsensitive]) { return String(name[start.upperBound...]) }
        }
        return nil
    }
}

extension AppConfig {
    /// The colour a scan would give the plug-in's pad.
    func scanColour(of plugin: PluginScanner.Found) -> RGB {
        (scanLayout == .type ? PluginType.colours[plugin.type] : PluginScanner.colours(makers: [plugin.maker])[plugin.maker])
            ?? RGB(r: 98, g: 102, b: 112)
    }
}
