import SwiftUI
import SpectraEQCore

extension RGBA {
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}

extension Theme {
    var backgroundColor: Color { background.color }
    var surfaceColor: Color { surface.color }
    var textColor: Color { text.color }
    var secondaryTextColor: Color { secondaryText.color }
    var accentColor: Color { accent.color }
    var gridColor: Color { grid.color }
    var curveColor: Color { curve.color }
    var preSpectrumColor: Color { preSpectrum.color }
    var postSpectrumColor: Color { postSpectrum.color }
    var warningColor: Color { warning.color }

    var colorScheme: ColorScheme { isDark ? .dark : .light }

    /// Gradient used by the gradient analyser styles, laid out low → high frequency.
    var spectrumGradientColors: [Color] { spectrumGradient.map(\.color) }

    func gradient(opacity: Double = 1) -> LinearGradient {
        LinearGradient(
            colors: spectrumGradient.map { $0.withAlpha($0.alpha * opacity).color },
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

/// Makes the active theme available to every view without threading it through initialisers.
private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.midnight
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

/// A rounded, themed container used for every panel in the window.
struct Panel<Content: View>: View {
    @Environment(\.theme) private var theme
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.1)
                    .foregroundStyle(theme.secondaryTextColor)
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.surfaceColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.gridColor.opacity(0.6), lineWidth: 1)
        )
    }
}
