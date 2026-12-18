import Foundation

/// A colour in sRGB with straight alpha, kept framework-free so the core stays testable.
public struct RGBA: Equatable, Hashable, Codable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// Builds a colour from a `0xRRGGBB` literal.
    public init(hex: UInt32, alpha: Double = 1) {
        self.init(
            Double((hex >> 16) & 0xFF) / 255.0,
            Double((hex >> 8) & 0xFF) / 255.0,
            Double(hex & 0xFF) / 255.0,
            alpha
        )
    }

    public func withAlpha(_ newAlpha: Double) -> RGBA {
        RGBA(red, green, blue, newAlpha)
    }

    /// Linear blend in sRGB space; good enough for UI gradients.
    public func blended(with other: RGBA, amount: Double) -> RGBA {
        let t = min(max(amount, 0), 1)
        return RGBA(
            red + (other.red - red) * t,
            green + (other.green - green) * t,
            blue + (other.blue - blue) * t,
            alpha + (other.alpha - alpha) * t
        )
    }

    /// Relative luminance, used to decide whether a theme is light or dark.
    public var luminance: Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }
}

/// A complete look for the application.
public struct Theme: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    /// Window and canvas background.
    public var background: RGBA
    /// Raised surfaces: toolbars, cards, popovers.
    public var surface: RGBA
    /// Primary text.
    public var text: RGBA
    /// Secondary text and axis labels.
    public var secondaryText: RGBA
    /// Interactive accent: handles, switches, selection.
    public var accent: RGBA
    /// Grid lines in the analyser.
    public var grid: RGBA
    /// The composite EQ response curve.
    public var curve: RGBA
    /// Pre-EQ spectrum.
    public var preSpectrum: RGBA
    /// Post-EQ spectrum.
    public var postSpectrum: RGBA
    /// Gradient stops used by the gradient analyser styles, low frequency first.
    public var spectrumGradient: [RGBA]
    /// Warning / limiter colour.
    public var warning: RGBA

    public var isDark: Bool { background.luminance < 0.4 }

    public init(
        id: String,
        name: String,
        background: RGBA,
        surface: RGBA,
        text: RGBA,
        secondaryText: RGBA,
        accent: RGBA,
        grid: RGBA,
        curve: RGBA,
        preSpectrum: RGBA,
        postSpectrum: RGBA,
        spectrumGradient: [RGBA],
        warning: RGBA
    ) {
        self.id = id
        self.name = name
        self.background = background
        self.surface = surface
        self.text = text
        self.secondaryText = secondaryText
        self.accent = accent
        self.grid = grid
        self.curve = curve
        self.preSpectrum = preSpectrum
        self.postSpectrum = postSpectrum
        self.spectrumGradient = spectrumGradient
        self.warning = warning
    }

    /// Colour for a normalised position across the spectrum (0 = lowest band, 1 = highest).
    public func gradientColor(at position: Double) -> RGBA {
        guard !spectrumGradient.isEmpty else { return accent }
        guard spectrumGradient.count > 1 else { return spectrumGradient[0] }
        let clamped = min(max(position, 0), 1)
        let scaled = clamped * Double(spectrumGradient.count - 1)
        let lower = Int(scaled)
        let upper = min(lower + 1, spectrumGradient.count - 1)
        return spectrumGradient[lower].blended(with: spectrumGradient[upper], amount: scaled - Double(lower))
    }
}

public extension Theme {
    static let midnight = Theme(
        id: "midnight",
        name: "Midnight",
        background: RGBA(hex: 0x0B1020),
        surface: RGBA(hex: 0x161C33),
        text: RGBA(hex: 0xE8ECFF),
        secondaryText: RGBA(hex: 0x8C96BF),
        accent: RGBA(hex: 0x5AC8FA),
        grid: RGBA(hex: 0x2A3252),
        curve: RGBA(hex: 0x7DF9FF),
        preSpectrum: RGBA(hex: 0x4A5684, alpha: 0.85),
        postSpectrum: RGBA(hex: 0x5AC8FA, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0x3A4FD8), RGBA(hex: 0x5AC8FA), RGBA(hex: 0x7DF9D9)],
        warning: RGBA(hex: 0xFF6B6B)
    )

    static let obsidian = Theme(
        id: "obsidian",
        name: "Obsidian",
        background: RGBA(hex: 0x0A0A0B),
        surface: RGBA(hex: 0x1A1A1D),
        text: RGBA(hex: 0xF2F2F3),
        secondaryText: RGBA(hex: 0x8A8A90),
        accent: RGBA(hex: 0xE0A458),
        grid: RGBA(hex: 0x2A2A2E),
        curve: RGBA(hex: 0xF5C77E),
        preSpectrum: RGBA(hex: 0x4A4A50, alpha: 0.9),
        postSpectrum: RGBA(hex: 0xE0A458, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0x6B4B2A), RGBA(hex: 0xE0A458), RGBA(hex: 0xFFE9B0)],
        warning: RGBA(hex: 0xE05858)
    )

    static let nord = Theme(
        id: "nord",
        name: "Nord",
        background: RGBA(hex: 0x2E3440),
        surface: RGBA(hex: 0x3B4252),
        text: RGBA(hex: 0xECEFF4),
        secondaryText: RGBA(hex: 0x9BA7BD),
        accent: RGBA(hex: 0x88C0D0),
        grid: RGBA(hex: 0x4C566A),
        curve: RGBA(hex: 0xA3BE8C),
        preSpectrum: RGBA(hex: 0x5E6B85, alpha: 0.9),
        postSpectrum: RGBA(hex: 0x88C0D0, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0x5E81AC), RGBA(hex: 0x88C0D0), RGBA(hex: 0xA3BE8C)],
        warning: RGBA(hex: 0xBF616A)
    )

    static let dracula = Theme(
        id: "dracula",
        name: "Dracula",
        background: RGBA(hex: 0x282A36),
        surface: RGBA(hex: 0x343746),
        text: RGBA(hex: 0xF8F8F2),
        secondaryText: RGBA(hex: 0xA9ADC1),
        accent: RGBA(hex: 0xBD93F9),
        grid: RGBA(hex: 0x44475A),
        curve: RGBA(hex: 0x50FA7B),
        preSpectrum: RGBA(hex: 0x6272A4, alpha: 0.9),
        postSpectrum: RGBA(hex: 0xFF79C6, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0xBD93F9), RGBA(hex: 0xFF79C6), RGBA(hex: 0x8BE9FD)],
        warning: RGBA(hex: 0xFF5555)
    )

    static let synthwave = Theme(
        id: "synthwave",
        name: "Synthwave",
        background: RGBA(hex: 0x1A0B2E),
        surface: RGBA(hex: 0x2B1055),
        text: RGBA(hex: 0xFDF4FF),
        secondaryText: RGBA(hex: 0xB487D9),
        accent: RGBA(hex: 0xFF2E97),
        grid: RGBA(hex: 0x4A2080),
        curve: RGBA(hex: 0x00F0FF),
        preSpectrum: RGBA(hex: 0x6B3FA0, alpha: 0.9),
        postSpectrum: RGBA(hex: 0xFF2E97, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0x7A1FFF), RGBA(hex: 0xFF2E97), RGBA(hex: 0xFFD166)],
        warning: RGBA(hex: 0xFF4D4D)
    )

    static let forest = Theme(
        id: "forest",
        name: "Forest",
        background: RGBA(hex: 0x0F1A14),
        surface: RGBA(hex: 0x1A2A20),
        text: RGBA(hex: 0xE6F0E8),
        secondaryText: RGBA(hex: 0x8AA895),
        accent: RGBA(hex: 0x6FCF97),
        grid: RGBA(hex: 0x2A3F32),
        curve: RGBA(hex: 0xBFE36A),
        preSpectrum: RGBA(hex: 0x3E5A48, alpha: 0.9),
        postSpectrum: RGBA(hex: 0x6FCF97, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0x2D6A4F), RGBA(hex: 0x6FCF97), RGBA(hex: 0xD8F3A3)],
        warning: RGBA(hex: 0xE2A23B)
    )

    static let solarizedLight = Theme(
        id: "solarized-light",
        name: "Solarized Light",
        background: RGBA(hex: 0xFDF6E3),
        surface: RGBA(hex: 0xEEE8D5),
        text: RGBA(hex: 0x073642),
        secondaryText: RGBA(hex: 0x657B83),
        accent: RGBA(hex: 0x268BD2),
        grid: RGBA(hex: 0xD9D2BF),
        curve: RGBA(hex: 0xD33682),
        preSpectrum: RGBA(hex: 0xC3BCA6, alpha: 0.95),
        postSpectrum: RGBA(hex: 0x268BD2, alpha: 0.75),
        spectrumGradient: [RGBA(hex: 0x268BD2), RGBA(hex: 0x2AA198), RGBA(hex: 0x859900)],
        warning: RGBA(hex: 0xDC322F)
    )

    static let mono = Theme(
        id: "mono",
        name: "Monochrome",
        background: RGBA(hex: 0x121212),
        surface: RGBA(hex: 0x1F1F1F),
        text: RGBA(hex: 0xFAFAFA),
        secondaryText: RGBA(hex: 0x9E9E9E),
        accent: RGBA(hex: 0xFFFFFF),
        grid: RGBA(hex: 0x333333),
        curve: RGBA(hex: 0xFFFFFF),
        preSpectrum: RGBA(hex: 0x555555, alpha: 0.9),
        postSpectrum: RGBA(hex: 0xDDDDDD, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0x555555), RGBA(hex: 0xAAAAAA), RGBA(hex: 0xFFFFFF)],
        warning: RGBA(hex: 0xBBBBBB)
    )

    /// Deep crimson with ember highlights. Every surface sits in the red family, so the analyser
    /// reads as a single warm glow.
    static let parola = Theme(
        id: "parola",
        name: "Parola",
        background: RGBA(hex: 0x1A0708),
        surface: RGBA(hex: 0x2B0E11),
        text: RGBA(hex: 0xFFECEA),
        secondaryText: RGBA(hex: 0xB98A86),
        accent: RGBA(hex: 0xE53935),
        grid: RGBA(hex: 0x4D1C20),
        curve: RGBA(hex: 0xFF6F61),
        preSpectrum: RGBA(hex: 0x7A3A3E, alpha: 0.9),
        postSpectrum: RGBA(hex: 0xE53935, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0x6E0A12), RGBA(hex: 0xE53935), RGBA(hex: 0xFF8A80)],
        warning: RGBA(hex: 0xFFD54F)
    )

    /// Full-spectrum palette: each band takes a different hue across the rainbow.
    static let prism = Theme(
        id: "prism",
        name: "Prism",
        background: RGBA(hex: 0x0E0E14),
        surface: RGBA(hex: 0x1B1B26),
        text: RGBA(hex: 0xF5F5FA),
        secondaryText: RGBA(hex: 0x8E8EA8),
        accent: RGBA(hex: 0xFF4FA3),
        grid: RGBA(hex: 0x2C2C3D),
        curve: RGBA(hex: 0xFFFFFF),
        preSpectrum: RGBA(hex: 0x4A4A66, alpha: 0.85),
        postSpectrum: RGBA(hex: 0xFF4FA3, alpha: 0.9),
        spectrumGradient: [
            RGBA(hex: 0xFF3B3B), RGBA(hex: 0xFFA31A), RGBA(hex: 0xFFFF33),
            RGBA(hex: 0x3DDC84), RGBA(hex: 0x2E8BFF), RGBA(hex: 0xB65CFF),
        ],
        warning: RGBA(hex: 0xFF3B3B)
    )

    /// Northern-lights greens and blues, shading into violet at the top of the range.
    static let aurora = Theme(
        id: "aurora",
        name: "Aurora",
        background: RGBA(hex: 0x071A1F),
        surface: RGBA(hex: 0x0F2B33),
        text: RGBA(hex: 0xE6FFF9),
        secondaryText: RGBA(hex: 0x7FB5A8),
        accent: RGBA(hex: 0x2EE6A6),
        grid: RGBA(hex: 0x1D4A52),
        curve: RGBA(hex: 0xA7FFEB),
        preSpectrum: RGBA(hex: 0x2C5D66, alpha: 0.9),
        postSpectrum: RGBA(hex: 0x2EE6A6, alpha: 0.9),
        spectrumGradient: [
            RGBA(hex: 0x1E3A8A), RGBA(hex: 0x0EA5E9), RGBA(hex: 0x2EE6A6),
            RGBA(hex: 0xA3E635), RGBA(hex: 0xE879F9),
        ],
        warning: RGBA(hex: 0xFFB020)
    )

    /// Dusk palette running from plum through coral and amber to pale gold.
    static let sunset = Theme(
        id: "sunset",
        name: "Sunset",
        background: RGBA(hex: 0x1A0F1F),
        surface: RGBA(hex: 0x2A1830),
        text: RGBA(hex: 0xFFF1E6),
        secondaryText: RGBA(hex: 0xC4A0B0),
        accent: RGBA(hex: 0xFF8C42),
        grid: RGBA(hex: 0x4B2D4F),
        curve: RGBA(hex: 0xFFD166),
        preSpectrum: RGBA(hex: 0x5B3A5E, alpha: 0.9),
        postSpectrum: RGBA(hex: 0xFF8C42, alpha: 0.9),
        spectrumGradient: [
            RGBA(hex: 0x6A0572), RGBA(hex: 0xD1495B), RGBA(hex: 0xEDAE49),
            RGBA(hex: 0xFF8C42), RGBA(hex: 0xFFD166),
        ],
        warning: RGBA(hex: 0xFF4D6D)
    )

    /// Glowing coals: deep red background shading up through orange to an amber curve.
    static let ember = Theme(
        id: "ember",
        name: "Ember",
        background: RGBA(hex: 0x1A0A05),
        surface: RGBA(hex: 0x2B140A),
        text: RGBA(hex: 0xFFEEDD),
        secondaryText: RGBA(hex: 0xC99872),
        accent: RGBA(hex: 0xFF5E1A),
        grid: RGBA(hex: 0x4A2512),
        curve: RGBA(hex: 0xFFB347),
        preSpectrum: RGBA(hex: 0x7A4228, alpha: 0.9),
        postSpectrum: RGBA(hex: 0xFF5E1A, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0x8C1C06), RGBA(hex: 0xFF5E1A), RGBA(hex: 0xFFC94D)],
        warning: RGBA(hex: 0xFFD54F)
    )

    /// Bright marigold on a cream page: red, orange and yellow with none of the usual blues.
    static let marigold = Theme(
        id: "marigold",
        name: "Marigold",
        background: RGBA(hex: 0xFFF4E0),
        surface: RGBA(hex: 0xFFFFFF),
        text: RGBA(hex: 0x3A1F05),
        secondaryText: RGBA(hex: 0x8A5A26),
        accent: RGBA(hex: 0xF59E0B),
        grid: RGBA(hex: 0xEAD7B0),
        curve: RGBA(hex: 0xB45309),
        preSpectrum: RGBA(hex: 0xE3C699, alpha: 0.95),
        postSpectrum: RGBA(hex: 0xF59E0B, alpha: 0.8),
        spectrumGradient: [RGBA(hex: 0xB91C1C), RGBA(hex: 0xF59E0B), RGBA(hex: 0xFACC15)],
        warning: RGBA(hex: 0xB91C1C)
    )

    /// A dark, high-contrast blaze running from blood red through tangerine to a pale gold curve.
    static let wildfire = Theme(
        id: "wildfire",
        name: "Wildfire",
        background: RGBA(hex: 0x210A00),
        surface: RGBA(hex: 0x3A1400),
        text: RGBA(hex: 0xFFF2E0),
        secondaryText: RGBA(hex: 0xD99766),
        accent: RGBA(hex: 0xFF4500),
        grid: RGBA(hex: 0x5A2300),
        curve: RGBA(hex: 0xFFD23F),
        preSpectrum: RGBA(hex: 0x8A3D1A, alpha: 0.9),
        postSpectrum: RGBA(hex: 0xFF4500, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0x7F0000), RGBA(hex: 0xFF4500), RGBA(hex: 0xFFD23F)],
        warning: RGBA(hex: 0xFFE082)
    )

    /// Soft honey tones: a pale yellow page with amber and burnt-orange accents.
    static let honeycomb = Theme(
        id: "honeycomb",
        name: "Honeycomb",
        background: RGBA(hex: 0xFFFBEA),
        surface: RGBA(hex: 0xFFF3C4),
        text: RGBA(hex: 0x4A3200),
        secondaryText: RGBA(hex: 0x9C7A2E),
        accent: RGBA(hex: 0xE8A400),
        grid: RGBA(hex: 0xEADFA0),
        curve: RGBA(hex: 0xB7791F),
        preSpectrum: RGBA(hex: 0xDCC684, alpha: 0.95),
        postSpectrum: RGBA(hex: 0xE8A400, alpha: 0.8),
        spectrumGradient: [RGBA(hex: 0xC2410C), RGBA(hex: 0xE8A400), RGBA(hex: 0xFDE047)],
        warning: RGBA(hex: 0xC2410C)
    )

    /// Zesty citrus: a near-black page with crimson, amber and lemon in the analyser.
    static let citrus = Theme(
        id: "citrus",
        name: "Citrus",
        background: RGBA(hex: 0x200E00),
        surface: RGBA(hex: 0x331700),
        text: RGBA(hex: 0xFFF6DD),
        secondaryText: RGBA(hex: 0xD2A765),
        accent: RGBA(hex: 0xFFA000),
        grid: RGBA(hex: 0x4F2A06),
        curve: RGBA(hex: 0xFFEE58),
        preSpectrum: RGBA(hex: 0x8A5A20, alpha: 0.9),
        postSpectrum: RGBA(hex: 0xFFA000, alpha: 0.9),
        spectrumGradient: [RGBA(hex: 0xD32F2F), RGBA(hex: 0xFFA000), RGBA(hex: 0xFFEE58)],
        warning: RGBA(hex: 0xFFEE58)
    )

    /// Every theme shipped with the app, in menu order.
    static let all: [Theme] = [
        .midnight, .obsidian, .nord, .dracula, .synthwave, .forest, .solarizedLight, .mono,
        .parola, .prism, .aurora, .sunset,
        .ember, .marigold, .wildfire, .honeycomb, .citrus,
    ]

    static func theme(withID id: String) -> Theme {
        all.first { $0.id == id } ?? .midnight
    }
}

/// How the analyser draws its spectrum.
public enum AnalyzerStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case bars = "Bars"
    case gradientBars = "Gradient Bars"
    case line = "Line"
    case filled = "Filled"
    case mirror = "Mirror"
    case dots = "Dots"

    public var id: String { rawValue }
    public var displayName: String { rawValue }

    public var symbolName: String {
        switch self {
        case .bars: return "chart.bar.fill"
        case .gradientBars: return "chart.bar.xaxis"
        case .line: return "waveform.path"
        case .filled: return "chart.line.uptrend.xyaxis"
        case .mirror: return "waveform"
        case .dots: return "circle.grid.3x3.fill"
        }
    }

    /// Whether the style should fill under the curve.
    public var isFilled: Bool {
        switch self {
        case .bars, .gradientBars, .filled, .mirror: return true
        case .line, .dots: return false
        }
    }
}

/// Which spectra to overlay.
public enum SpectrumDisplayMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case both = "Pre + Post"
    case preOnly = "Pre-EQ"
    case postOnly = "Post-EQ"
    case off = "Off"

    public var id: String { rawValue }
    public var displayName: String { rawValue }
    public var showsPre: Bool { self == .both || self == .preOnly }
    public var showsPost: Bool { self == .both || self == .postOnly }
}
