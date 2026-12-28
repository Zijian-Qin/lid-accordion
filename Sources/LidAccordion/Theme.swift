import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }
}

/// Strict monochrome palette: paper white, ink black and a few honest greys.
enum Palette {
    static let background = Color.white
    static let ink = Color(hex: 0x0A0A0A)
    static let inkSoft = Color(hex: 0x4D4D4D)
    static let inkMuted = Color(hex: 0x8A8A8A)
    static let inkFaint = Color(hex: 0xB8B8B8)

    static let panel = Color(hex: 0x0A0A0A)
    static let panelSoft = Color(hex: 0x1A1A1A)
    static let panelLine = Color(hex: 0x3A3A3A)
    static let panelTextMuted = Color(hex: 0x9A9A9A)
    static let white = Color(hex: 0xFAFAFA)
    static let foldGray = Color(hex: 0xC9C9C9)

    static let hairline = Color(hex: 0xE3E3E3)
    static let keyWhite = Color.white
    static let keyHover = Color(hex: 0xF2F2F2)
    static let keyActiveWhite = Color(hex: 0xC2C2C2)
    static let keyPressedBlack = Color(hex: 0x7A7A7A)
    static let keyBlackHover = Color(hex: 0x2A2A2A)
}

enum FontBook {
    /// All interface type is system sans-serif; the angle uses a thin weight.
    static func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func numeral(_ size: CGFloat) -> Font {
        .system(size: size, weight: .thin, design: .default)
    }

    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
