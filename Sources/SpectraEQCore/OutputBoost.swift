import Foundation

/// The output boost control, expressed as a percentage of unity gain.
///
/// 100 % is unity (0 dB). The control moves in steps of 10 %, and each step is an amplitude
/// ratio: 110 % is about +0.8 dB, 200 % is about +6.0 dB, 50 % is about -6.0 dB.
public enum OutputBoost {
    public static let unityPercent: Double = 100
    public static let minimumPercent: Double = 10
    public static let maximumPercent: Double = 300
    public static let stepPercent: Double = 10

    /// Snaps a value to the nearest 10 % step and clamps it into the supported range.
    public static func snapped(_ percent: Double) -> Double {
        guard percent.isFinite else { return unityPercent }
        let stepped = (percent / stepPercent).rounded() * stepPercent
        return min(max(stepped, minimumPercent), maximumPercent)
    }

    /// Gain in decibels for a percentage, after snapping to the supported range.
    public static func decibels(forPercent percent: Double) -> Double {
        20 * log10(snapped(percent) / 100)
    }

    /// Percentage for a gain in decibels, for migrating settings saved in dB.
    public static func percent(forDecibels decibels: Double) -> Double {
        guard decibels.isFinite else { return unityPercent }
        return snapped(100 * pow(10, decibels / 20))
    }
}
