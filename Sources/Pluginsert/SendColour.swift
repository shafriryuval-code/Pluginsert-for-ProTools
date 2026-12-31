import Foundation

/// The colour of the SENDS tab and of the send pads.
extension AppConfig {
    /// Pro Tools' own Color Palette (3 rows of 23), as Pro Tools 26.11 gives it through its scripting interface (GetColorPalette, 156).
    static let sendsColumns = 23
    static let sendsColours: [RGB] = [
        0x2C00FC, 0x5600FC, 0x8800FC, 0xBF00FC, 0xBE00C0, 0xBD0088, 0xBD0054, 0xBC000D, 0xBD1E0D, 0xBD520E, 0xBE8911, 0xC0C514, 0x89C511, 0x57C610, 0x2EC60F, 0x1CC60E, 0x1EC654, 0x20C488, 0x23C3C1, 0x27C1FD, 0x2184FC, 0x1C4AFC, 0x1900FC,
        0x1E00A3, 0x3700A3, 0x5500A3, 0x7400A4, 0x7C0089, 0x7B0066, 0x7A0046, 0x7A000B, 0x7A120B, 0x7A310C, 0x7B510D, 0x898010, 0x66800E, 0x48800D, 0x2D800C, 0x18800C, 0x158033, 0x167F51, 0x1A8C7E, 0x1D8DA4, 0x1969A4, 0x1646A3, 0x1423A3,
        0x14005F, 0x21005F, 0x31005F, 0x41005F, 0x4B0057, 0x470042, 0x470031, 0x47000B, 0x470C0B, 0x471C0B, 0x472C0C, 0x574D0F, 0x424A0C, 0x324A0C, 0x234A0C, 0x154B0B, 0x0F4A1D, 0x0F4A2C, 0x14594C, 0x16595F, 0x14475F, 0x13355F, 0x11225F,
    ].map { hex in
        func part(_ shift: Int) -> Int { ((hex >> shift & 255) * 127 + 127) / 255 }
        return RGB(r: part(16), g: part(8), b: part(0))
    }
    static let standardSendColour = RGB(r: 62, g: 29, b: 118)
    /// What send pads had before the colour could be chosen.
    static let oldSendColour = RGB(r: 56, g: 18, b: 80)

    var sendColour: RGB { sendsColour ?? Self.standardSendColour }

    /// All send pads get it, on every page.
    mutating func setSendColour(_ colour: RGB) {
        sendsColour = colour
        for p in pages.indices {
            for i in pages[p].indices where pages[p][i]?.padKind == .send { pages[p][i]?.color = colour }
        }
    }

    var sendsPage: Int? { pages.indices.first { isSends($0) } }
    func isSends(_ page: Int) -> Bool { pageName(page).lowercased() == "sends" }
}

extension RGB {
    /// For an outline on the dark window: the colour itself, or a lighter one when it's too dark to see there.
    var edge: RGB {
        let light = (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) / 127
        guard light < 0.25 else { return self }
        func up(_ v: Int) -> Int { v + (127 - v) * 35 / 100 }
        return RGB(r: up(r), g: up(g), b: up(b))
    }
}
