import SwiftUI
import AppKit

public enum CoolDownTheme {
    // Darker in light mode so small readings stay legible on white.
    public static let accent = adaptive(light: (0.03, 0.44, 0.55), dark: (0.30, 0.74, 0.84))
    public static let warning = adaptive(light: (0.71, 0.36, 0.00), dark: (0.98, 0.65, 0.28))
    public static let danger = adaptive(light: (0.74, 0.13, 0.11), dark: (1.00, 0.47, 0.42))
    public static let calm = adaptive(light: (0.05, 0.48, 0.28), dark: (0.36, 0.82, 0.59))

    private static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        })
    }

    /// Supporting text. The system's secondary gray is too faint for small text
    /// in the menu bar panel.
    public static let secondaryText = Color(nsColor: .textColor).opacity(0.84)

    // A tinted panel behind solid cards, so the sections are easy to tell apart.
    public static let panelBackground = adaptive(light: (0.91, 0.92, 0.93), dark: (0.09, 0.09, 0.10))
    public static let cardBackground = adaptive(light: (1.00, 1.00, 1.00), dark: (0.17, 0.17, 0.18))
    public static let cardBorder = Color(nsColor: .textColor).opacity(0.14)

    public static func temperatureColor(_ celsius: Double?) -> Color {
        guard let celsius, celsius.isFinite else { return secondaryText }
        switch celsius {
        case ..<60: return calm
        case ..<75: return accent
        case ..<85: return warning
        default: return danger
        }
    }
}

public extension View {
    /// Applies Apple's official `.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)`
    /// on macOS 26.0+, falling back gracefully to standard bordered styles on earlier releases.
    @ViewBuilder
    func liquidGlassButtonStyle(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            legacyButtonStyle(prominent: prominent)
        }
        #else
        legacyButtonStyle(prominent: prominent)
        #endif
    }

    @ViewBuilder
    private func legacyButtonStyle(prominent: Bool) -> some View {
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}
