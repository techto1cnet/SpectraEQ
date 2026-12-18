import Foundation

/// Normalised biquad coefficients (a0 divided out).
///
/// Difference equation (transposed direct form II):
///   y[n] = b0*x[n] + s1
///   s1   = b1*x[n] - a1*y[n] + s2
///   s2   = b2*x[n] - a2*y[n]
public struct BiquadCoefficients: Equatable, Sendable {
    public var b0: Double
    public var b1: Double
    public var b2: Double
    public var a1: Double
    public var a2: Double

    public init(b0: Double = 1, b1: Double = 0, b2: Double = 0, a1: Double = 0, a2: Double = 0) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    /// Pass-through filter.
    public static let identity = BiquadCoefficients()

    /// Complex magnitude response at `frequency` for a filter running at `sampleRate`.
    ///
    /// Evaluates |H(e^jw)| using the real/imaginary expansion of the transfer function,
    /// which is numerically better behaved than naive complex division near Nyquist.
    public func magnitude(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2.0 * Double.pi * frequency / sampleRate
        let cosw = cos(w), sinw = sin(w)
        let cos2w = cos(2 * w), sin2w = sin(2 * w)

        let numRe = b0 + b1 * cosw + b2 * cos2w
        let numIm = -(b1 * sinw + b2 * sin2w)
        let denRe = 1.0 + a1 * cosw + a2 * cos2w
        let denIm = -(a1 * sinw + a2 * sin2w)

        let numMagSq = numRe * numRe + numIm * numIm
        let denMagSq = denRe * denRe + denIm * denIm
        guard denMagSq > 1e-30 else { return 0 }
        return (numMagSq / denMagSq).squareRoot()
    }

    /// Magnitude response in decibels.
    public func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        let m = magnitude(at: frequency, sampleRate: sampleRate)
        return 20.0 * log10(max(m, 1e-12))
    }

    /// Phase response in radians.
    public func phase(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2.0 * Double.pi * frequency / sampleRate
        let cosw = cos(w), sinw = sin(w)
        let cos2w = cos(2 * w), sin2w = sin(2 * w)
        let numRe = b0 + b1 * cosw + b2 * cos2w
        let numIm = -(b1 * sinw + b2 * sin2w)
        let denRe = 1.0 + a1 * cosw + a2 * cos2w
        let denIm = -(a1 * sinw + a2 * sin2w)
        return atan2(numIm, numRe) - atan2(denIm, denRe)
    }

    /// A filter is stable iff both poles sit strictly inside the unit circle,
    /// which for a real biquad is the Jury/Schur triangle test.
    public var isStable: Bool {
        guard b0.isFinite, b1.isFinite, b2.isFinite, a1.isFinite, a2.isFinite else { return false }
        return abs(a2) < 1.0 && abs(a1) < 1.0 + a2
    }
}

// MARK: - Filter design (Audio EQ Cookbook, Robert Bristow-Johnson)

public enum BiquadDesign {
    /// Lowest frequency the UI and the designer accept.
    public static let minFrequency: Double = 20.0
    /// Highest frequency the UI and the designer accept.
    public static let maxFrequency: Double = 20_000.0
    public static let minQ: Double = 0.1
    public static let maxQ: Double = 36.0
    public static let minGainDB: Double = -30.0
    public static let maxGainDB: Double = 30.0

    /// Clamps a centre frequency into the supported 20 Hz – 20 kHz range, additionally keeping it
    /// below Nyquist so the bilinear transform stays well conditioned.
    public static func clampFrequency(_ frequency: Double, sampleRate: Double) -> Double {
        let ceiling = min(maxFrequency, sampleRate * 0.499)
        let floorHz = min(minFrequency, ceiling)
        return min(max(frequency, floorHz), ceiling)
    }

    public static func clampQ(_ q: Double) -> Double { min(max(q, minQ), maxQ) }

    public static func clampGain(_ gainDB: Double) -> Double { min(max(gainDB, minGainDB), maxGainDB) }

    /// Designs the coefficients for one band.
    public static func coefficients(
        type: FilterType,
        frequency: Double,
        gainDB: Double,
        q: Double,
        sampleRate: Double
    ) -> BiquadCoefficients {
        guard sampleRate > 0 else { return .identity }

        let f0 = clampFrequency(frequency, sampleRate: sampleRate)
        let qq = clampQ(q)
        let gain = clampGain(gainDB)

        let w0 = 2.0 * Double.pi * f0 / sampleRate
        let cosw0 = cos(w0)
        let sinw0 = sin(w0)
        let alpha = sinw0 / (2.0 * qq)

        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0

        switch type {
        case .peak:
            let A = pow(10.0, gain / 40.0)
            b0 = 1.0 + alpha * A
            b1 = -2.0 * cosw0
            b2 = 1.0 - alpha * A
            a0 = 1.0 + alpha / A
            a1 = -2.0 * cosw0
            a2 = 1.0 - alpha / A

        case .lowShelf:
            let A = pow(10.0, gain / 40.0)
            let sqrtA = A.squareRoot()
            // Shelf slope expressed through Q, matching Equalizer APO / AutoEq "LSC".
            let beta = 2.0 * sqrtA * alpha
            b0 = A * ((A + 1.0) - (A - 1.0) * cosw0 + beta)
            b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosw0)
            b2 = A * ((A + 1.0) - (A - 1.0) * cosw0 - beta)
            a0 = (A + 1.0) + (A - 1.0) * cosw0 + beta
            a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosw0)
            a2 = (A + 1.0) + (A - 1.0) * cosw0 - beta

        case .highShelf:
            let A = pow(10.0, gain / 40.0)
            let sqrtA = A.squareRoot()
            let beta = 2.0 * sqrtA * alpha
            b0 = A * ((A + 1.0) + (A - 1.0) * cosw0 + beta)
            b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosw0)
            b2 = A * ((A + 1.0) + (A - 1.0) * cosw0 - beta)
            a0 = (A + 1.0) - (A - 1.0) * cosw0 + beta
            a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cosw0)
            a2 = (A + 1.0) - (A - 1.0) * cosw0 - beta

        case .lowPass:
            b0 = (1.0 - cosw0) / 2.0
            b1 = 1.0 - cosw0
            b2 = (1.0 - cosw0) / 2.0
            a0 = 1.0 + alpha
            a1 = -2.0 * cosw0
            a2 = 1.0 - alpha

        case .highPass:
            b0 = (1.0 + cosw0) / 2.0
            b1 = -(1.0 + cosw0)
            b2 = (1.0 + cosw0) / 2.0
            a0 = 1.0 + alpha
            a1 = -2.0 * cosw0
            a2 = 1.0 - alpha

        case .bandPass:
            // Constant 0 dB peak gain.
            b0 = alpha
            b1 = 0.0
            b2 = -alpha
            a0 = 1.0 + alpha
            a1 = -2.0 * cosw0
            a2 = 1.0 - alpha

        case .notch:
            b0 = 1.0
            b1 = -2.0 * cosw0
            b2 = 1.0
            a0 = 1.0 + alpha
            a1 = -2.0 * cosw0
            a2 = 1.0 - alpha

        case .allPass:
            b0 = 1.0 - alpha
            b1 = -2.0 * cosw0
            b2 = 1.0 + alpha
            a0 = 1.0 + alpha
            a1 = -2.0 * cosw0
            a2 = 1.0 - alpha
        }

        guard a0 != 0, a0.isFinite else { return .identity }
        let coeffs = BiquadCoefficients(
            b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0
        )
        return coeffs.isStable ? coeffs : .identity
    }
}

// MARK: - Runtime state

/// Per-channel delay state for a biquad in transposed direct form II.
public struct BiquadState {
    @usableFromInline var s1: Double = 0
    @usableFromInline var s2: Double = 0

    public init() {}

    public mutating func reset() { s1 = 0; s2 = 0 }

    @inlinable
    public mutating func process(_ x: Double, _ c: BiquadCoefficients) -> Double {
        let y = c.b0 * x + s1
        s1 = c.b1 * x - c.a1 * y + s2
        s2 = c.b2 * x - c.a2 * y
        return y
    }

    /// Flushes denormals that would otherwise cost significant CPU on sustained silence.
    @inlinable
    public mutating func flushDenormals() {
        if abs(s1) < 1e-25 { s1 = 0 }
        if abs(s2) < 1e-25 { s2 = 0 }
        if !s1.isFinite || !s2.isFinite { reset() }
    }
}
