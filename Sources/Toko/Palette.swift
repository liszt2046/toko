import AppKit
import TokoCore
import SwiftUI

/// A warm palette around terracotta. Each color has a light and a dark form,
/// with at least 3:1 contrast to the bar's track in both, and a stronger form
/// of each for people who turn on Increase Contrast.
enum Palette {
    static let clay = dynamic(0xAE5538, 0xD97857, stronger: 0x7A3520, 0xF2A585)
    static let gold = dynamic(0x9A6100, 0xE6A61A, stronger: 0x664000, 0xFFD166)
    /// Leans to rose, to stay apart from the everyday terracotta.
    static let red = dynamic(0xBE123C, 0xFF4F6D, stronger: 0x8A0A2A, 0xFF97A8)
    /// For figures that may be out of date.
    static let grey = dynamic(0x6E6E73, 0x98989D, stronger: 0x48484A, 0xC7C7CC)
    /// Small text. The system's secondary color is too pale for it.
    static let note = dynamic(0x000000, 0xFFFFFF, stronger: 0x000000, 0xFFFFFF, alpha: 0.66, strongerAlpha: 0.85)
    /// Around the bar's track, only with Increase Contrast.
    static let edge = dynamic(0x000000, 0xFFFFFF, stronger: 0x000000, 0xFFFFFF, alpha: 0, strongerAlpha: 0.7)
    /// For buttons with white text, in both modes.
    static let clayDeep = Color(nsColor: color(0xB85C3D))

    static func color(for level: Level, isStale: Bool = false) -> Color {
        switch level {
        case .normal: return isStale ? grey : clay
        case .warning: return gold
        case .critical: return red
        }
    }

    private static func dynamic(
        _ light: Int, _ dark: Int, stronger strongLight: Int, _ strongDark: Int,
        alpha: CGFloat = 1, strongerAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [
                .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
            ]) {
            case .darkAqua: return color(dark, alpha)
            case .accessibilityHighContrastAqua: return color(strongLight, strongerAlpha)
            case .accessibilityHighContrastDarkAqua: return color(strongDark, strongerAlpha)
            default: return color(light, alpha)
            }
        })
    }

    private static func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha
        )
    }
}
