import Foundation

/// Filter shapes supported by a single band.
///
/// Raw values match the tokens used by Equalizer APO / AutoEq `ParametricEQ.txt` files so that
/// profiles round-trip losslessly.
public enum FilterType: String, CaseIterable, Codable, Sendable, Identifiable {
    case peak = "PK"
    case lowShelf = "LSC"
    case highShelf = "HSC"
    case lowPass = "LPQ"
    case highPass = "HPQ"
    case bandPass = "BP"
    case notch = "NO"
    case allPass = "AP"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .peak: return "Peak"
        case .lowShelf: return "Low Shelf"
        case .highShelf: return "High Shelf"
        case .lowPass: return "Low Pass"
        case .highPass: return "High Pass"
        case .bandPass: return "Band Pass"
        case .notch: return "Notch"
        case .allPass: return "All Pass"
        }
    }

    /// Short glyph used in the compact band strip.
    public var symbolName: String {
        switch self {
        case .peak: return "circle.and.line.horizontal"
        case .lowShelf: return "chevron.down.square"
        case .highShelf: return "chevron.up.square"
        case .lowPass: return "arrow.down.right.circle"
        case .highPass: return "arrow.up.right.circle"
        case .bandPass: return "arrow.up.and.down.circle"
        case .notch: return "minus.circle"
        case .allPass: return "arrow.triangle.swap"
        }
    }

    /// Whether the gain parameter has any effect on this shape.
    public var usesGain: Bool {
        switch self {
        case .peak, .lowShelf, .highShelf: return true
        case .lowPass, .highPass, .bandPass, .notch, .allPass: return false
        }
    }

    /// Token written to `ParametricEQ.txt` exports.
    public var exportToken: String { rawValue }

    /// Parses the type token from an AutoEq / Equalizer APO filter line.
    ///
    /// Accepts the documented tokens plus the aliases seen across AutoEq result generations.
    public static func parse(_ token: String) -> FilterType? {
        let t = token.uppercased().trimmingCharacters(in: .whitespaces)
        switch t {
        case "PK", "PEQ", "PEAK", "BELL", "MODAL": return .peak
        case "LSC", "LS", "LOWSHELF", "LSHELF": return .lowShelf
        case "HSC", "HS", "HIGHSHELF", "HSHELF": return .highShelf
        case "LP", "LPQ", "LPF", "LOWPASS": return .lowPass
        case "HP", "HPQ", "HPF", "HIGHPASS": return .highPass
        case "BP", "BPF", "BANDPASS": return .bandPass
        case "NO", "NOTCH": return .notch
        case "AP", "APF", "ALLPASS": return .allPass
        default: return nil
        }
    }
}
