import Foundation

/// Lists the AAX plug-ins in Pro Tools' active plug-in folder (Tools › Scan Plug-ins…). "Plug-Ins (Unused)" and other folders are never read. No plug-in is loaded.
enum PluginScanner {
    struct Found {
        /// Shown on the pad.
        let name: String
        /// What is looked up in Pro Tools' plug-in menu.
        let menuPath: String
        /// Pads are grouped and coloured by maker.
        let maker: String
        /// EQ, Dynamics…
        var type = PluginType.other
        /// What Pro Tools' own list of loaded plug-ins calls it.
        var menuNames: [String] = []
    }

    static let folder = URL(fileURLWithPath: "/Library/Application Support/Avid/Audio/Plug-Ins", isDirectory: true)

    /// Every plug-in: the maker with the most plug-ins first, then by name. Call off the main thread.
    static func scan(folder: URL = folder) -> [Found] {
        var found: [Found] = []
        for bundle in bundles(in: folder, depth: 3) {
            let file = bundle.deletingPathExtension().lastPathComponent
            // A WaveShell is only a container: the Waves plug-ins themselves aren't in this folder.
            if !file.hasPrefix("WaveShell") && !audioSuiteOnly.contains(file) {
                let maker = Self.maker(of: bundle)
                let type = PluginType.type(ofFile: file)
                if let several = stockNames[file] {
                    found += several.map { Found(name: $0.name, menuPath: $0.menuPath, maker: maker, type: type) }
                } else {
                    let title = Self.title(forFile: file)
                    found.append(Found(name: title, menuPath: title, maker: maker, type: type,
                                       menuNames: PluginType.menuNames(ofFile: file)))
                }
            }
        }
        // The same plug-in can be there twice (in two folders).
        var seen = Set<String>()
        let unique = found.filter { seen.insert(key($0.menuPath)).inserted }
        let count = Dictionary(grouping: unique, by: \.maker).mapValues(\.count)
        return unique.sorted {
            let (first, second) = (count[$0.maker] ?? 0, count[$1.maker] ?? 0)
            if first != second { return first > second }
            let order = $0.maker.localizedStandardCompare($1.maker)
            return order == .orderedSame ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                                         : order == .orderedAscending
        }
    }

    /// Letters and digits only, so "D-Verb", "DVerb" and "d verb" compare equal.
    static func key(_ name: String) -> String {
        String(name.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// The .aaxplugin bundles in `folder`; subfolders ("Soundtoys", "Universal Audio") come first.
    private static func bundles(in folder: URL, depth: Int) -> [URL] {
        let items = ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let here = items.filter { $0.pathExtension.lowercased() == "aaxplugin" }
        guard depth > 0 else { return here }
        let inside = items.filter { $0.pathExtension.lowercased() != "aaxplugin" }
            .flatMap { bundles(in: $0, depth: depth - 1) }
        return inside + here
    }

    /// The file's name written the way Pro Tools shows it.
    static func title(forFile file: String) -> String {
        if file.hasPrefix("uaudio_") {
            // "uaudio_ua_1176_rev_a" → "UADx 1176 Rev A"
            var words = file.dropFirst("uaudio_".count).components(separatedBy: "_").filter { !$0.isEmpty }
            if words.first == "ua" && words.count > 1 { words.removeFirst() }
            if words.last == "m" { words[words.count - 1] = "mastering" }
            let shown = words.map { word -> String in
                let hasDigit = word.contains { $0.isNumber }
                return hasDigit || word == "dbx" ? word.uppercased() : word.prefix(1).uppercased() + word.dropFirst()
            }
            return "UADx " + shown.joined(separator: " ")
        }
        var title = file.replacingOccurrences(of: "_", with: " ")
        // "SSL Native Drumstrip v6" is "SSL Native Drumstrip" in the menu.
        if let version = title.range(of: " v[0-9]+$", options: .regularExpression) { title.removeSubrange(version) }
        return title.trimmingCharacters(in: .whitespaces)
    }

    /// Maker, from the bundle identifier ("com.fabfilter.Pro-Q.AAX.3" → "fabfilter").
    private static func maker(of bundle: URL) -> String {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        let info = NSDictionary(contentsOf: plist)
        let parts = ((info?["CFBundleIdentifier"] as? String) ?? "").lowercased().components(separatedBy: ".")
        guard parts.count >= 3 else {
            // Some older files have no maker in their identifier.
            let file = bundle.deletingPathExtension().lastPathComponent
            return ["Kontakt", "Raum"].contains { file.hasPrefix($0) } ? "native-instruments" : "Other"
        }
        return sameMaker[parts[1]] ?? parts[1]
    }

    private static let sameMaker = [
        "wizoo": "avid", "pluginalliance": "plugin-alliance", "lindellaudio": "plugin-alliance",
        "lindellplugins": "plugin-alliance", "bettermaker": "plugin-alliance", "acondigital": "acon",
    ]

    /// Processing plug-ins that are only in the AudioSuite menu, so they can't go on an insert.
    private static let audioSuiteOnly: Set<String> = [
        "Normalize-Gain", "Reverse-DC Removal", "Invert-Duplicate", "Time Shift", "Pitch Shift Legacy",
    ]

    private static func same(_ names: String...) -> [(name: String, menuPath: String)] {
        names.map { (name: $0, menuPath: $0) }
    }

    /// Avid files whose name isn't what the menu shows, or that hold several plug-ins.
    private static let stockNames: [String: [(name: String, menuPath: String)]] = [
        "EQIII": same("EQ3 1-Band", "EQ3 4-Band", "EQ3 7-Band"),
        "DynamicsIII": same("Dyn3 Compressor/Limiter", "Dyn3 De-Esser", "Dyn3 Expander/Gate"),
        "ChannelStrip": same("Channel Strip"),
        "ClickII": same("Click II"),
        "DVerb": same("D-Verb"),
        "DownMixer": same("Down Mixer"),
        "LoFi": same("Lo-Fi"),
        "ModDelay_III": same("Mod Delay III"),
        "PitchII": same("Pitch II"),
        "RectiFi": same("Recti-Fi"),
        "ReelTapeFlanger": same("Reel Tape Flanger"),
        "SciFi": same("Sci-Fi"),
        "SignalGenerator": same("Signal Generator"),
        "TimeAdjuster": same("Time Adjuster"),
        "VariFi": same("Vari-Fi"),
        // The start of the menu name is enough: "moogerfooger Phaser", "moogerfooger Lowpass Filter"…
        "moogerfooger AD": [(name: "moogerfooger Delay", menuPath: "moogerfooger Analog")],
        "moogerfooger LP": [(name: "moogerfooger Low Pass", menuPath: "moogerfooger Low")],
        "moogerfooger Ph": [(name: "moogerfooger Phaser", menuPath: "moogerfooger Ph")],
        "moogerfooger RM": [(name: "moogerfooger Ring Mod", menuPath: "moogerfooger Ring")],
    ]

    /// The maker's name as shown in the scan window.
    static func makerName(_ maker: String) -> String {
        makerNames[maker] ?? maker.replacingOccurrences(of: "-", with: " ").capitalized
    }

    private static let makerNames = [
        "uaudio": "Universal Audio", "avid": "Avid", "ssl": "SSL", "fabfilter": "FabFilter", "audiothing": "AudioThing",
        "waves": "Waves", "tokyodawnlabs": "Tokyo Dawn Labs", "safaripedals": "Safari Pedals", "ujam": "UJAM", "valhalladsp": "Valhalla DSP",
        "ddmf": "DDMF", "acon": "Acon Digital", "kitplugins": "KIT Plugins", "siraudiotools": "SIR Audio Tools",
        "bleass": "BLEASS", "freakshow": "Freakshow", "kiiveaudio": "Kiive Audio", "korneffaudio": "Korneff Audio",
        "orraaudio": "Orra Audio", "process": "Process Audio", "stevenslate": "Steven Slate", "timeoffaudio": "Time Off Audio",
    ]

    /// One colour per manufacturer.
    private static let makerColours: [String: RGB] = [
        // Biggest makers first.
        "uaudio": RGB(r: 97, g: 83, b: 125),
        "avid": RGB(r: 121, g: 97, b: 24),
        "soundtoys": RGB(r: 120, g: 63, b: 23),
        "plugin-alliance": RGB(r: 113, g: 34, b: 30),
        "ssl": RGB(r: 15, g: 84, b: 77),
        "fabfilter": RGB(r: 39, g: 81, b: 121),
        "audiothing": RGB(r: 12, g: 12, b: 64),
        "tokyodawnlabs": RGB(r: 79, g: 18, b: 92),
        "voxengo": RGB(r: 24, g: 121, b: 24),
        "native-instruments": RGB(r: 64, g: 12, b: 30),
        "safaripedals": RGB(r: 85, g: 121, b: 115),
        "ujam": RGB(r: 24, g: 40, b: 121),
        "valhalladsp": RGB(r: 84, g: 107, b: 53),
        "ddmf": RGB(r: 64, g: 55, b: 12),
        "acon": RGB(r: 28, g: 46, b: 64),
        "cableguys": RGB(r: 121, g: 24, b: 89),
        "eventide": RGB(r: 92, g: 64, b: 73),
        "kitplugins": RGB(r: 18, g: 92, b: 18),
        "siraudiotools": RGB(r: 121, g: 91, b: 85),
        "bleass": RGB(r: 76, g: 54, b: 121),
        "celemony": RGB(r: 47, g: 12, b: 64),
        "freakshow": RGB(r: 12, g: 64, b: 12),
        "kiiveaudio": RGB(r: 92, g: 18, b: 55),
        "korneffaudio": RGB(r: 24, g: 105, b: 121),
        "orraaudio": RGB(r: 64, g: 44, b: 48),
        "process": RGB(r: 49, g: 41, b: 92),
        "softube": RGB(r: 105, g: 24, b: 121),
        "sonnox": RGB(r: 92, g: 79, b: 18),
        "splice": RGB(r: 24, g: 121, b: 89),
        "stevenslate": RGB(r: 121, g: 121, b: 24),
        "timeoffaudio": RGB(r: 121, g: 54, b: 76),
    ]
    /// For manufacturers that aren't in the list above.
    private static let otherColours = [
        RGB(r: 121, g: 115, b: 85), RGB(r: 121, g: 54, b: 121), RGB(r: 44, g: 64, b: 64),
        RGB(r: 30, g: 18, b: 92), RGB(r: 64, g: 64, b: 92), RGB(r: 56, g: 24, b: 121), RGB(r: 85, g: 103, b: 121), RGB(r: 92, g: 55, b: 18),
    ]

    /// The colour of each manufacturer. One that isn't listed gets a spare colour picked from its
    /// name, so it's the same on every scan, unless another maker in `found` already has it.
    static func colours(for found: [Found]) -> [String: RGB] { colours(makers: Set(found.map(\.maker))) }

    /// Every colour the scan gives; a pad with another one was coloured by hand.
    static let scanColours = Set(makerColours.values).union(otherColours).union(PluginType.colours.values)
        .union([RGB(r: 98, g: 102, b: 112)])

    static func colours(makers: Set<String>) -> [String: RGB] {
        var result: [String: RGB] = [:]
        var used = Set<RGB>()
        for maker in makers.sorted() {
            if let colour = makerColours[maker] { result[maker] = colour; continue }
            let start = maker.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            let order = otherColours.indices.map { otherColours[(start + $0) % otherColours.count] }
            let colour = order.first { !used.contains($0) } ?? order[0]
            used.insert(colour)
            result[maker] = colour
        }
        return result
    }
}
