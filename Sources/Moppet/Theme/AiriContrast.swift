import Foundation

/// WCAG 2.x contrast math for colour tokens written as hex strings.
///
/// The palette is authored as hex (`Airi.dynamicColor(light:dark:)`), so the
/// smoke suite can assert the pairs that matter without resolving `NSColor`
/// through an appearance. Pure functions only — no AppKit, no display state.
enum AiriContrast {

    /// WCAG relative luminance of an sRGB hex colour (`#RGB`, `#RRGGBB`, or
    /// `#RRGGBBAA`; a missing `#` is accepted). Alpha is ignored: the callers
    /// compare opaque text and opaque bubble fills.
    static func relativeLuminance(hex: String) -> Double? {
        guard let rgb = rgbComponents(hex) else { return nil }
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928
                ? channel / 12.92
                : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.0) + 0.7152 * linear(rgb.1) + 0.0722 * linear(rgb.2)
    }

    /// WCAG contrast ratio in `1...21`, or nil for an unparseable hex string.
    static func contrastRatio(_ foregroundHex: String, on backgroundHex: String) -> Double? {
        guard let foreground = relativeLuminance(hex: foregroundHex),
              let background = relativeLuminance(hex: backgroundHex) else { return nil }
        let lighter = max(foreground, background)
        let darker = min(foreground, background)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Whether the pair reaches WCAG AA for normal text (4.5:1 by default).
    static func passesAA(_ foregroundHex: String, on backgroundHex: String,
                         minimum: Double = 4.5) -> Bool {
        guard let ratio = contrastRatio(foregroundHex, on: backgroundHex) else { return false }
        return ratio >= minimum
    }

    private static func rgbComponents(_ hex: String) -> (Double, Double, Double)? {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 3 || value.count == 6 || value.count == 8,
              let number = UInt64(value, radix: 16) else { return nil }

        let red: Double
        let green: Double
        let blue: Double
        switch value.count {
        case 3:
            red = Double((number >> 8) & 0xF) / 15
            green = Double((number >> 4) & 0xF) / 15
            blue = Double(number & 0xF) / 15
        case 6:
            red = Double((number >> 16) & 0xFF) / 255
            green = Double((number >> 8) & 0xFF) / 255
            blue = Double(number & 0xFF) / 255
        default:
            red = Double((number >> 24) & 0xFF) / 255
            green = Double((number >> 16) & 0xFF) / 255
            blue = Double((number >> 8) & 0xFF) / 255
        }
        return (red, green, blue)
    }
}
