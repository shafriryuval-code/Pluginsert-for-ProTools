import Foundation

/// The kind of a plug-in (EQ, Dynamics…), as Pro Tools has it. Pro Tools writes a text file about
/// every plug-in it has loaded; value 21 in it is the plug-in's AAX category, a set of flags.
enum PluginType {
    static let cacheFolder = URL(fileURLWithPath: "/Users/Shared/Pro Tools/AAXPlugInCache", isDirectory: true)
    static let other = "Other"

    /// Today's name for a type in a settings or page file from before.
    static func renamed(_ type: String?) -> String? { type == "Harmonic" ? "Saturation" : type }

    /// The type of the plug-in in `file` ("FabFilter Pro-Q 3", without extension).
    /// One that Pro Tools hasn't loaded yet is judged by its name.
    static func type(ofFile file: String, cache: URL = cacheFolder) -> String {
        for suffix in ["_Pro Tools", "_pluginrunner"] {
            let url = cache.appendingPathComponent("\(file).aaxplugin\(suffix).plugincache.txt")
            guard let data = try? Data(contentsOf: url), let flags = category(in: String(decoding: data, as: UTF8.self))
            else { continue }
            return name(flags)
        }
        return guess(file)
    }

    /// The names Pro Tools' insert menu has for the plug-in in `file` ("UADx LA-3A Compressor").
    static func menuNames(ofFile file: String, cache: URL = cacheFolder) -> [String] {
        for suffix in ["_Pro Tools", "_pluginrunner"] {
            let url = cache.appendingPathComponent("\(file).aaxplugin\(suffix).plugincache.txt")
            guard let data = try? Data(contentsOf: url) else { continue }
            let names = data.split(separator: 10).filter { $0.starts(with: nameStart) }
                .map { String(decoding: $0.dropFirst(nameStart.count), as: UTF8.self).trimmingCharacters(in: .whitespaces) }
            if !names.isEmpty { return names }
        }
        return []
    }
    private static let nameStart = Data("\t\tname: ".utf8)

    /// One colour per type, for pages made by type.
    static let colours: [String: RGB] = [
        "Dynamics": RGB(r: 118, g: 32, b: 32), "EQ": RGB(r: 26, g: 74, b: 122), "Channel Strip": RGB(r: 14, g: 84, b: 80),
        "Reverb": RGB(r: 82, g: 44, b: 118), "Delay": RGB(r: 26, g: 100, b: 44), "Modulation": RGB(r: 118, g: 40, b: 88),
        "Saturation": RGB(r: 122, g: 68, b: 16), "Pitch Shift": RGB(r: 118, g: 104, b: 24), "Instrument": RGB(r: 30, g: 36, b: 100),
        "MIDI": RGB(r: 74, g: 96, b: 120), "Effect": RGB(r: 84, g: 104, b: 40), "Sound Field": RGB(r: 70, g: 48, b: 30),
        "Dither": RGB(r: 100, g: 84, b: 92), "Noise Reduction": RGB(r: 20, g: 52, b: 58), other: RGB(r: 62, g: 64, b: 70),
    ]

    static func category(in text: String) -> Int? {
        guard let line = text.range(of: "\n\t\t\t21: [0-9]+", options: .regularExpression) else { return nil }
        return Int(text[line].dropFirst("\n\t\t\t21: ".count))
    }

    /// One type for a set of flags. Many plug-ins have several; the first match here wins.
    static func name(_ flags: Int) -> String {
        let eq = 1, dynamics = 2, pitch = 4, reverb = 8, delay = 0x10, modulation = 0x20, harmonic = 0x40
        let noise = 0x80, dither = 0x100, field = 0x200, instrument = 0x800, effect = 0x2000, midi = 0x10000
        func has(_ flag: Int) -> Bool { flags & flag != 0 }
        // Bits Avid doesn't define: not a category at all.
        guard flags < 0x100000 else { return other }
        if has(instrument) { return "Instrument" }
        if has(midi) { return "MIDI" }
        // Racks such as EffectRack do a bit of everything.
        if [eq, dynamics, pitch, reverb, delay, modulation, harmonic, field].filter(has).count >= 4 && !has(dynamics) { return "Effect" }
        if has(eq) && has(dynamics) { return "Channel Strip" }
        let order = [(reverb, "Reverb"), (delay, "Delay"), (pitch, "Pitch Shift"), (modulation, "Modulation"),
                     (dynamics, "Dynamics"), (harmonic, "Saturation"), (eq, "EQ"), (field, "Sound Field"),
                     (noise, "Noise Reduction"), (dither, "Dither"), (effect, "Effect")]
        return order.first { has($0.0) }?.1 ?? other
    }

    static func guess(_ file: String) -> String {
        let name = file.lowercased()
        let words: [(String, [String])] = [
            ("Instrument", ["kontakt", "synth", "piano", "vg-", "vb-", "vd-", "vk-", "vp-"]),
            ("Channel Strip", ["channel strip", "channelstrip", "channel_strip", "console"]),
            ("Reverb", ["verb", "plate", "room", "hall"]),
            ("Delay", ["delay", "echo"]),
            ("Dynamics", ["comp", "limiter", "gate", "de-ess", "deess", "1176", "la-2", "la-3", "fairchild"]),
            ("Saturation", ["dist", "drive", "fuzz", "satur", "tape", "amp"]),
            ("Modulation", ["chorus", "flang", "phase", "tremol", "wah"]),
            ("EQ", ["eq", "filter"]),
            ("Pitch Shift", ["pitch", "tune"]),
        ]
        return words.first { $0.1.contains { name.contains($0) } }?.0 ?? other
    }
}
