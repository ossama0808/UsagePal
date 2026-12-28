/// One color theme: light and dark values as 0xRRGGBB. It lives here, not in the app, so tests can check that every text color is readable.
public struct ThemePalette: Identifiable, Sendable {
    public struct Tone: Sendable {
        public var canvas, surface, ink, secondary, action, claude: UInt32
        init(_ canvas: UInt32, _ surface: UInt32, _ ink: UInt32, _ secondary: UInt32, _ action: UInt32, _ claude: UInt32) {
            self.canvas = canvas; self.surface = surface; self.ink = ink; self.secondary = secondary; self.action = action; self.claude = claude
        }
    }
    public var id: String
    public var name: String
    public var light: Tone
    public var dark: Tone

    /// Warnings look the same in every theme, so no accent below is amber or red.
    public static let warning: (light: UInt32, dark: UInt32) = (0x8A5200, 0xF2B957)
    public static let critical: (light: UInt32, dark: UInt32) = (0xB3261E, 0xFF9C91)

    public static let all: [ThemePalette] = [
        .init(id: "harbor", name: "Harbor", light: .init(0xEDF3F3, 0xFFFFFF, 0x12292F, 0x486067, 0x0B6670, 0x6B4A9C),
              dark: .init(0x132A31, 0x1C3840, 0xEAF3F2, 0xA9C0C4, 0x74D0D2, 0xC6AEF0)),
        .init(id: "ocean", name: "Ocean", light: .init(0xEDF2FB, 0xFFFFFF, 0x10213F, 0x47587A, 0x1B57C4, 0x8A3FA0),
              dark: .init(0x0F1B33, 0x1A2A49, 0xE9F0FC, 0xA6B7D6, 0x85B4FF, 0xE0A8F0)),
        .init(id: "forest", name: "Forest", light: .init(0xEEF4EC, 0xFFFFFF, 0x16291A, 0x47604C, 0x1F6B3A, 0x7A4A9E),
              dark: .init(0x12241A, 0x1C3526, 0xE8F4EA, 0xA5C2AC, 0x7FD69A, 0xCDB2F2)),
        .init(id: "violet", name: "Violet", light: .init(0xF3F0FB, 0xFFFFFF, 0x231A3D, 0x5A5175, 0x6A3FC0, 0x0F6C74),
              dark: .init(0x1C1630, 0x2A2245, 0xF0ECFB, 0xB9AFD6, 0xBFA3FF, 0x6FD3D6)),
        .init(id: "rose", name: "Rose", light: .init(0xFBF0F5, 0xFFFFFF, 0x351523, 0x73505F, 0xA62A78, 0x3F5AA8),
              dark: .init(0x2B1521, 0x3C2130, 0xFCECF3, 0xD3AFC0, 0xF59AD4, 0xA9BEFA)),
        .init(id: "sand", name: "Sand", light: .init(0xF6F1E7, 0xFFFDF8, 0x2B2417, 0x655B47, 0x1F6470, 0x7A4488),
              dark: .init(0x241F17, 0x332C21, 0xF5EFE2, 0xC5B9A0, 0x7CCBD3, 0xD9AEE6)),
        .init(id: "graphite", name: "Graphite", light: .init(0xF0F0F2, 0xFFFFFF, 0x1B1B1F, 0x55555E, 0x44546A, 0x8A3F93),
              dark: .init(0x1B1C1F, 0x28292D, 0xF1F1F3, 0xB0B1B8, 0xA9C4DE, 0xE0A3EC)),
        .init(id: "midnight", name: "Midnight", light: .init(0xFFFFFF, 0xF3F4F6, 0x000000, 0x4A4D55, 0x0050C8, 0x8A1FA0),
              dark: .init(0x000000, 0x16181C, 0xFFFFFF, 0xB6BAC2, 0x6FB5FF, 0xE39BFF)),
    ]
}
