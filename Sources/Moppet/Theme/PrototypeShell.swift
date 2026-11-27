import SwiftUI

/// Local to the main shell and dashboard. Feature pages keep their existing styles.
enum PrototypeShell {
    static let ink = Airi.dynamicColor(light: "#22262D", dark: "#F1F3F6")
    static let muted = Airi.dynamicColor(light: "#555F6C", dark: "#C2C9D3")
    static let chrome = Airi.dynamicColor(light: "#EEF0F3", dark: "#23262C")
    static let canvas = Airi.dynamicColor(light: "#F5F6F8", dark: "#25282E")
    static let surface = Airi.dynamicColor(light: "#FFFFFF", dark: "#343840")
    static let warning = Airi.dynamicColor(light: "#896018", dark: "#E5C184")
    static let danger = Airi.dynamicColor(light: "#AD3242", dark: "#FFA9B3")
    static let selection = Color.accentColor.opacity(0.15)
    static let hover = ink.opacity(0.055)

    static let controlRadius: CGFloat = 8
    static let panelRadius: CGFloat = 12

    static func separator(increasedContrast: Bool) -> Color {
        ink.opacity(increasedContrast ? 0.54 : 0.16)
    }

    // Shell-only copy, using the same resolved language as L().
    static func text(_ english: String, _ chinese: String) -> String {
        L10n.locale.identifier.hasPrefix("zh") ? chinese : english
    }
}
