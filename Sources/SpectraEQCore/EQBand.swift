import Foundation

/// One band of the parametric equaliser.
public struct EQBand: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var isEnabled: Bool
    public var type: FilterType
    /// Centre / corner frequency in hertz, constrained to 20 Hz – 20 kHz.
    public var frequency: Double
    /// Band gain in decibels (ignored by shapes where `type.usesGain` is false).
    public var gainDB: Double
    /// Quality factor.
    public var q: Double

    public init(
        id: UUID = UUID(),
        isEnabled: Bool = true,
        type: FilterType = .peak,
        frequency: Double = 1000,
        gainDB: Double = 0,
        q: Double = 1.0
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.type = type
        self.frequency = frequency
        self.gainDB = gainDB
        self.q = q
    }

    /// Returns a copy with every parameter clamped into its legal range.
    public func clamped(sampleRate: Double = 48_000) -> EQBand {
        var copy = self
        copy.frequency = BiquadDesign.clampFrequency(frequency, sampleRate: sampleRate)
        copy.q = BiquadDesign.clampQ(q)
        copy.gainDB = BiquadDesign.clampGain(gainDB)
        return copy
    }

    public func coefficients(sampleRate: Double) -> BiquadCoefficients {
        guard isEnabled else { return .identity }
        return BiquadDesign.coefficients(
            type: type,
            frequency: frequency,
            gainDB: type.usesGain ? gainDB : 0,
            q: q,
            sampleRate: sampleRate
        )
    }

    /// Human readable frequency, e.g. `120 Hz` or `3.15 kHz`.
    public var frequencyLabel: String {
        if frequency >= 1000 {
            let k = frequency / 1000
            return k >= 10
                ? String(format: "%.1f kHz", k)
                : String(format: "%.2f kHz", k)
        }
        return String(format: "%.0f Hz", frequency)
    }

    /// Codable with tolerant defaults so older saved presets keep loading.
    private enum CodingKeys: String, CodingKey {
        case id, isEnabled, type, frequency, gainDB, q
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        isEnabled = (try? c.decode(Bool.self, forKey: .isEnabled)) ?? true
        type = (try? c.decode(FilterType.self, forKey: .type)) ?? .peak
        frequency = (try? c.decode(Double.self, forKey: .frequency)) ?? 1000
        gainDB = (try? c.decode(Double.self, forKey: .gainDB)) ?? 0
        q = (try? c.decode(Double.self, forKey: .q)) ?? 1.0
    }
}

public extension EQBand {
    /// The ten default band centres, spread logarithmically across the audible range.
    static let defaultFrequencies: [Double] = [
        31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000,
    ]

    /// A flat ten-band starting point: shelves on the ends, peaks in between.
    static func defaultBands(count: Int = EQEngine.bandCount) -> [EQBand] {
        (0..<count).map { index in
            let freq = index < defaultFrequencies.count
                ? defaultFrequencies[index]
                : 1000.0
            let type: FilterType
            if index == 0 { type = .lowShelf }
            else if index == count - 1 { type = .highShelf }
            else { type = .peak }
            return EQBand(isEnabled: true, type: type, frequency: freq, gainDB: 0, q: type == .peak ? 1.41 : 0.71)
        }
    }
}
