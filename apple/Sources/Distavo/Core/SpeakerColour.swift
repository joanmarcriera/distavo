import SwiftUI
import AppKit
import DistavoCore

/// One place that turns a palette index (`SpeakerBands.palette`, Okabe-Ito; chosen per transcript by
/// `SpeakerColours`) into a colour, for the transcript window, the day window's bands, the live panel and the
/// small dots beside a name. The colours follow the appearance when it changes (dynamic), so a window left open
/// across a switch to dark mode stays readable. Colour is never the only sign: every use sits beside the
/// speaker's name as text.
enum SpeakerColour {

    /// The palette colour itself, for a marker, a bar or a dot. Black (index 7) is a light grey in dark mode.
    static func nsColor(_ index: Int) -> NSColor {
        let hex = rgb(index)
        let light = NSColor(srgbRed: hex.r, green: hex.g, blue: hex.b, alpha: 1)
        guard isBlack(index) else { return light }
        return dynamic(light: light, dark: NSColor(srgbRed: 0.85, green: 0.85, blue: 0.85, alpha: 1))
    }

    /// The palette colour exactly as listed, in both appearances (black stays black): for the day map's bands,
    /// which have always drawn it so.
    static func fixedColor(_ index: Int) -> Color {
        let c = rgb(index)
        return Color(red: Double(c.r), green: Double(c.g), blue: Double(c.b))
    }

    /// The same colour for SwiftUI.
    static func color(_ index: Int) -> Color { Color(nsColor: nsColor(index)) }

    /// A colour for TEXT in the same hue: darkened on a light background (the palette's yellow and sky blue
    /// are far too pale to read as text on white), lightened a little on a dark one (the deep blue).
    static func textNSColor(_ index: Int) -> NSColor {
        let c = rgb(index)
        let light = NSColor(srgbRed: c.r * 0.55, green: c.g * 0.55, blue: c.b * 0.55, alpha: 1)
        let dark: NSColor
        if isBlack(index) {
            dark = NSColor(srgbRed: 0.85, green: 0.85, blue: 0.85, alpha: 1)
        } else {
            dark = NSColor(srgbRed: c.r + (1 - c.r) * 0.2, green: c.g + (1 - c.g) * 0.2, blue: c.b + (1 - c.b) * 0.2, alpha: 1)
        }
        return dynamic(light: light, dark: dark)
    }

    static func textColor(_ index: Int) -> Color { Color(nsColor: textNSColor(index)) }

    /// A small coloured dot (with no text of its own) for beside a person's name.
    static func dot(_ index: Int, size: CGFloat = 8) -> some View {
        Circle().fill(color(index)).frame(width: size, height: size).accessibilityHidden(true)
    }

    /// The colour of a named person, the same in every meeting (`SpeakerBands.stableColourIndex`).
    static func dot(forName name: String, size: CGFloat = 8) -> some View {
        dot(SpeakerBands.stableColourIndex(name), size: size)
    }

    // MARK: Internals

    private static func isBlack(_ index: Int) -> Bool { SpeakerBands.colour(at: index).hex == "000000" }

    /// 0...1 components of "RRGGBB"; anything unreadable is mid grey.
    private static func rgb(_ index: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let hex = SpeakerBands.colour(at: index).hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return (0.5, 0.5, 0.5) }
        return (CGFloat((value >> 16) & 0xFF) / 255, CGFloat((value >> 8) & 0xFF) / 255, CGFloat(value & 0xFF) / 255)
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}
