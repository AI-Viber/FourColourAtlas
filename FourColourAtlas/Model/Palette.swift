import SwiftUI
import CoreGraphics

#if os(macOS)
import AppKit
typealias PlatformColor = NSColor
#else
import UIKit
typealias PlatformColor = UIColor
#endif

/// An sRGB colour that can be used by SwiftUI, Core Graphics and SceneKit alike.
struct RGB: Equatable {
    var r: Double, g: Double, b: Double

    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
    init(hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: 1) }
    func cgColor(alpha: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: alpha) }
    var platformColor: PlatformColor { PlatformColor(red: r, green: g, blue: b, alpha: 1) }

    func mixed(with other: RGB, _ t: Double) -> RGB {
        RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }
}

struct Palette: Identifiable {
    let id: String
    let name: String
    /// Six colours; the first four are used for a four-colour map.
    let colours: [RGB]

    static let all: [Palette] = [
        Palette(id: "atlas", name: "Atlas", colours: hexes([0xF3C86B, 0xEE9A84, 0xA9D39A, 0xBFA9E0, 0xF6E3A1, 0x8FD0C8])),
        Palette(id: "pastel", name: "Pastel", colours: hexes([0xFBD5C8, 0xCFE8C4, 0xDCD3F3, 0xFDEAA7, 0xF6C9DE, 0xC8E6E9])),
        Palette(id: "bold", name: "Bold", colours: hexes([0xF08A4B, 0xF6C548, 0x7FBF7F, 0xA08EE6, 0xE86A7C, 0x5FB7C9])),
        Palette(id: "grey", name: "Greyscale", colours: hexes([0xF4F4F1, 0xD3D3CC, 0xB3B3AB, 0x93938B, 0xE4E4DF, 0xC3C3BC])),
    ]

    private static func hexes(_ values: [UInt32]) -> [RGB] { values.map { RGB(hex: $0) } }

    static func named(_ id: String) -> Palette {
        all.first { $0.id == id } ?? all[0]
    }
}

/// Colours for everything on the map that isn't a country.
struct MapTheme {
    let isDark: Bool
    let background: RGB
    let sea: RGB
    let gridRGB: RGB
    let gridAlpha: Double
    let coast: RGB
    let border: RGB
    let ink: RGB
    let accent: RGB
    let haloAlpha: Double
    let hoverAlpha: Double

    var grid: Color { gridRGB.color.opacity(gridAlpha) }
    var halo: Color { Color.white.opacity(haloAlpha) }
    var hover: Color { Color.white.opacity(hoverAlpha) }

    static let light = MapTheme(
        isDark: false,
        background: RGB(hex: 0xBCD9E6), sea: RGB(hex: 0xCFE5EE),
        gridRGB: RGB(hex: 0x1E5069), gridAlpha: 0.14,
        coast: RGB(hex: 0x5B8EA4), border: RGB(hex: 0x1D2A31),
        ink: RGB(hex: 0x14212A), accent: RGB(hex: 0xD4452A),
        haloAlpha: 0.85, hoverAlpha: 0.32)

    static let dark = MapTheme(
        isDark: true,
        background: RGB(hex: 0x0B1D28), sea: RGB(hex: 0x10293A),
        gridRGB: RGB(hex: 0xAAD7F0), gridAlpha: 0.10,
        coast: RGB(hex: 0x4F8AA5), border: RGB(hex: 0x061016),
        ink: RGB(hex: 0x0F1A20), accent: RGB(hex: 0xFF7A5C),
        haloAlpha: 0.6, hoverAlpha: 0.2)
}
