import Foundation
import Testing
@testable import SpectraEQCore

/// Verifies the filter designer against closed-form expectations from the EQ cookbook.
@Suite final class BiquadTests {
    let sampleRate = 48_000.0

    // MARK: Peaking

    @Test func testPeakGainIsExactAtCentreFrequency() {
        for gain in [-24.0, -12.0, -6.0, -3.0, 3.0, 6.0, 12.0, 24.0] {
            for frequency in [31.5, 100.0, 440.0, 1_000.0, 5_000.0, 12_000.0] {
                let coefficients = BiquadDesign.coefficients(
                    type: .peak, frequency: frequency, gainDB: gain, q: 1.41, sampleRate: sampleRate
                )
                let measured = coefficients.magnitudeDB(at: frequency, sampleRate: sampleRate)
                XCTAssertEqual(
                    measured, gain, accuracy: 0.01,
                    "peak \(gain) dB @ \(frequency) Hz measured \(measured)"
                )
            }
        }
    }

    @Test func testPeakWithZeroGainIsTransparent() {
        let coefficients = BiquadDesign.coefficients(
            type: .peak, frequency: 1_000, gainDB: 0, q: 2.0, sampleRate: sampleRate
        )
        for frequency in stride(from: 20.0, through: 20_000.0, by: 137.0) {
            XCTAssertEqual(
                coefficients.magnitudeDB(at: frequency, sampleRate: sampleRate),
                0, accuracy: 1e-9
            )
        }
    }

    @Test func testPeakIsSymmetricInGain() {
        let boost = BiquadDesign.coefficients(type: .peak, frequency: 2_000, gainDB: 9, q: 1.0, sampleRate: sampleRate)
        let cut = BiquadDesign.coefficients(type: .peak, frequency: 2_000, gainDB: -9, q: 1.0, sampleRate: sampleRate)
        for frequency in [200.0, 1_000.0, 2_000.0, 4_000.0, 16_000.0] {
            let sum = boost.magnitudeDB(at: frequency, sampleRate: sampleRate)
                + cut.magnitudeDB(at: frequency, sampleRate: sampleRate)
            XCTAssertEqual(sum, 0, accuracy: 0.02, "boost and cut should mirror at \(frequency) Hz")
        }
    }

    @Test func testPeakBandwidthMatchesQ() {
        // For a peaking filter the half-gain points sit at f0 * 2^(±BW/2) where BW = 1/Q octaves.
        let f0 = 1_000.0
        let q = 2.0
        let gain = 12.0
        let coefficients = BiquadDesign.coefficients(
            type: .peak, frequency: f0, gainDB: gain, q: q, sampleRate: sampleRate
        )
        // Bandwidth in octaves from Q, per the cookbook relation.
        let bandwidth = asinh(1.0 / (2.0 * q)) * 2.0 / log(2.0)
        let upper = f0 * pow(2.0, bandwidth / 2)
        let lower = f0 * pow(2.0, -bandwidth / 2)
        XCTAssertEqual(coefficients.magnitudeDB(at: upper, sampleRate: sampleRate), gain / 2, accuracy: 0.15)
        XCTAssertEqual(coefficients.magnitudeDB(at: lower, sampleRate: sampleRate), gain / 2, accuracy: 0.15)
    }

    // MARK: Shelves

    @Test func testLowShelfReachesFullGainInTheBassAndUnityOnTop() {
        let gain = 8.0
        let coefficients = BiquadDesign.coefficients(
            type: .lowShelf, frequency: 200, gainDB: gain, q: 0.7071, sampleRate: sampleRate
        )
        XCTAssertEqual(coefficients.magnitudeDB(at: 20, sampleRate: sampleRate), gain, accuracy: 0.35)
        // Midpoint of the shelf sits at the corner frequency.
        XCTAssertEqual(coefficients.magnitudeDB(at: 200, sampleRate: sampleRate), gain / 2, accuracy: 0.2)
        XCTAssertEqual(coefficients.magnitudeDB(at: 8_000, sampleRate: sampleRate), 0, accuracy: 0.2)
    }

    @Test func testHighShelfReachesFullGainOnTopAndUnityInTheBass() {
        let gain = -7.0
        let coefficients = BiquadDesign.coefficients(
            type: .highShelf, frequency: 6_000, gainDB: gain, q: 0.7071, sampleRate: sampleRate
        )
        XCTAssertEqual(coefficients.magnitudeDB(at: 19_000, sampleRate: sampleRate), gain, accuracy: 0.6)
        XCTAssertEqual(coefficients.magnitudeDB(at: 6_000, sampleRate: sampleRate), gain / 2, accuracy: 0.3)
        XCTAssertEqual(coefficients.magnitudeDB(at: 100, sampleRate: sampleRate), 0, accuracy: 0.2)
    }

    @Test func testShelfWithZeroGainIsTransparent() {
        for type in [FilterType.lowShelf, .highShelf] {
            let coefficients = BiquadDesign.coefficients(
                type: type, frequency: 500, gainDB: 0, q: 0.9, sampleRate: sampleRate
            )
            for frequency in [20.0, 100.0, 500.0, 5_000.0, 19_000.0] {
                XCTAssertEqual(
                    coefficients.magnitudeDB(at: frequency, sampleRate: sampleRate),
                    0, accuracy: 1e-9, "\(type) should be flat at 0 dB"
                )
            }
        }
    }

    // MARK: Pass / reject shapes

    @Test func testButterworthLowPassIsMinusThreeDBAtCutoff() {
        let coefficients = BiquadDesign.coefficients(
            type: .lowPass, frequency: 1_000, gainDB: 0, q: 0.7071, sampleRate: sampleRate
        )
        XCTAssertEqual(coefficients.magnitudeDB(at: 1_000, sampleRate: sampleRate), -3.01, accuracy: 0.1)
        XCTAssertEqual(coefficients.magnitudeDB(at: 100, sampleRate: sampleRate), 0, accuracy: 0.1)

        // The two-pole roll-off is 12 dB per octave, but the bilinear transform warps the response
        // as it approaches Nyquist and steepens the measured slope. Check the asymptote at a high
        // sample rate where that warping is negligible.
        let wideband = BiquadDesign.coefficients(
            type: .lowPass, frequency: 1_000, gainDB: 0, q: 0.7071, sampleRate: 192_000
        )
        let oneOctaveUp = wideband.magnitudeDB(at: 4_000, sampleRate: 192_000)
        let twoOctavesUp = wideband.magnitudeDB(at: 8_000, sampleRate: 192_000)
        XCTAssertEqual(twoOctavesUp - oneOctaveUp, -12.0, accuracy: 0.3)

        // Warping only ever steepens the slope; confirm that is what happens at 48 kHz.
        let nearNyquist = coefficients.magnitudeDB(at: 8_000, sampleRate: sampleRate)
            - coefficients.magnitudeDB(at: 4_000, sampleRate: sampleRate)
        XCTAssertLessThan(nearNyquist, -12.0)
    }

    @Test func testButterworthHighPassIsMinusThreeDBAtCutoff() {
        let coefficients = BiquadDesign.coefficients(
            type: .highPass, frequency: 80, gainDB: 0, q: 0.7071, sampleRate: sampleRate
        )
        XCTAssertEqual(coefficients.magnitudeDB(at: 80, sampleRate: sampleRate), -3.01, accuracy: 0.1)
        XCTAssertEqual(coefficients.magnitudeDB(at: 2_000, sampleRate: sampleRate), 0, accuracy: 0.1)
        XCTAssertLessThan(coefficients.magnitudeDB(at: 20, sampleRate: sampleRate), -20)
    }

    @Test func testNotchRejectsAtCentre() {
        let coefficients = BiquadDesign.coefficients(
            type: .notch, frequency: 1_000, gainDB: 0, q: 8, sampleRate: sampleRate
        )
        XCTAssertLessThan(coefficients.magnitudeDB(at: 1_000, sampleRate: sampleRate), -60)
        XCTAssertEqual(coefficients.magnitudeDB(at: 200, sampleRate: sampleRate), 0, accuracy: 0.3)
        XCTAssertEqual(coefficients.magnitudeDB(at: 5_000, sampleRate: sampleRate), 0, accuracy: 0.3)
    }

    @Test func testBandPassPeaksAtCentre() {
        let coefficients = BiquadDesign.coefficients(
            type: .bandPass, frequency: 1_000, gainDB: 0, q: 4, sampleRate: sampleRate
        )
        XCTAssertEqual(coefficients.magnitudeDB(at: 1_000, sampleRate: sampleRate), 0, accuracy: 0.01)
        XCTAssertLessThan(coefficients.magnitudeDB(at: 100, sampleRate: sampleRate), -15)
        XCTAssertLessThan(coefficients.magnitudeDB(at: 10_000, sampleRate: sampleRate), -15)
    }

    @Test func testAllPassHasUnityMagnitudeEverywhere() {
        let coefficients = BiquadDesign.coefficients(
            type: .allPass, frequency: 1_000, gainDB: 0, q: 1.2, sampleRate: sampleRate
        )
        for frequency in stride(from: 25.0, through: 19_000.0, by: 211.0) {
            XCTAssertEqual(
                coefficients.magnitudeDB(at: frequency, sampleRate: sampleRate),
                0, accuracy: 0.001, "all-pass must not change magnitude at \(frequency) Hz"
            )
        }
        // It must still rotate phase.
        XCTAssertNotEqual(coefficients.phase(at: 1_000, sampleRate: sampleRate), 0, accuracy: 0.1)
    }

    // MARK: Robustness

    @Test func testEveryDesignIsStableAcrossTheParameterSpace() {
        let rates = [44_100.0, 48_000.0, 88_200.0, 96_000.0, 176_400.0, 192_000.0, 352_800.0, 384_000.0]
        var checked = 0
        for rate in rates {
            for type in FilterType.allCases {
                for frequency in [20.0, 50.0, 200.0, 1_000.0, 7_000.0, 19_000.0, 20_000.0] {
                    for q in [0.1, 0.5, 0.7071, 1.41, 6.0, 18.0, 36.0] {
                        for gain in [-30.0, -12.0, 0.0, 12.0, 30.0] {
                            let coefficients = BiquadDesign.coefficients(
                                type: type, frequency: frequency, gainDB: gain, q: q, sampleRate: rate
                            )
                            XCTAssertTrue(
                                coefficients.isStable,
                                "unstable: \(type) f=\(frequency) q=\(q) g=\(gain) sr=\(rate)"
                            )
                            checked += 1
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 10_000)
    }

    @Test func testFrequencyIsClampedToTheAudibleRange() {
        XCTAssertEqual(BiquadDesign.clampFrequency(5, sampleRate: 48_000), 20)
        XCTAssertEqual(BiquadDesign.clampFrequency(44_000, sampleRate: 48_000), 20_000)
        XCTAssertEqual(BiquadDesign.clampFrequency(1_234, sampleRate: 48_000), 1_234)
        // Never allowed above Nyquist even at low sample rates.
        XCTAssertLessThan(BiquadDesign.clampFrequency(20_000, sampleRate: 22_050), 11_025)
    }

    @Test func testDesignRejectsNonsenseSampleRate() {
        XCTAssertEqual(
            BiquadDesign.coefficients(type: .peak, frequency: 1_000, gainDB: 6, q: 1, sampleRate: 0),
            .identity
        )
    }

    @Test func testStabilityPredicateCatchesDivergentCoefficients() {
        XCTAssertFalse(BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 1.5).isStable)
        XCTAssertFalse(BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: -2.5, a2: 0.9).isStable)
        XCTAssertFalse(BiquadCoefficients(b0: .nan, b1: 0, b2: 0, a1: 0, a2: 0).isStable)
        XCTAssertTrue(BiquadCoefficients(b0: 1, b1: -1.2, b2: 0.4, a1: -1.1, a2: 0.3).isStable)
    }

    // MARK: Direct-form execution

    @Test func testBiquadStateMatchesTheDifferenceEquation() {
        let coefficients = BiquadDesign.coefficients(
            type: .peak, frequency: 1_000, gainDB: 6, q: 1.0, sampleRate: sampleRate
        )
        var state = BiquadState()
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

        for index in 0..<2_000 {
            let input = sin(Double(index) * 0.07) * 0.5 + (index == 0 ? 1 : 0)
            let fast = state.process(input, coefficients)
            // Direct form I reference.
            let reference = coefficients.b0 * input + coefficients.b1 * x1 + coefficients.b2 * x2
                - coefficients.a1 * y1 - coefficients.a2 * y2
            x2 = x1; x1 = input
            y2 = y1; y1 = reference
            XCTAssertEqual(fast, reference, accuracy: 1e-9, "sample \(index)")
        }
    }

    @Test func testDenormalFlushKeepsStateFinite() {
        var state = BiquadState()
        _ = state.process(1e-30, .identity)
        state.flushDenormals()
        XCTAssertEqual(state.s1, 0)
        XCTAssertEqual(state.s2, 0)
    }
}
