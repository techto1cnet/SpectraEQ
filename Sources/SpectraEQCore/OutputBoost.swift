import Foundation

/// The output boost control, in whole decibels.
///
/// 0 dB is unity. The control moves in 1 dB steps from -30 dB to +24 dB.
public enum OutputBoost {
    public static let unityDB: Double = 0
    public static let minimumDB: Double = -30
    public static let maximumDB: Double = 24
    public static let stepDB: Double = 1

    /// Snaps a value to the nearest whole-decibel step and clamps it into the supported range.
    public static func snapped(_ decibels: Double) -> Double {
        guard decibels.isFinite else { return unityDB }
        let stepped = (decibels / stepDB).rounded() * stepDB
        return min(max(stepped, minimumDB), maximumDB)
    }

    /// Converts a boost saved as a percentage of unity (100 % = 0 dB) by builds 1.2-1.3 into the
    /// nearest supported decibel step.
    public static func decibels(forLegacyPercent percent: Double) -> Double {
        guard percent.isFinite, percent > 0 else { return unityDB }
        return snapped(20 * log10(percent / 100))
    }
}
