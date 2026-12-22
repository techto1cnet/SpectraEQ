import Accelerate
import Foundation
import Testing
@testable import SpectraEQCore

/// Exercises the real-time engine: measured behaviour versus the analytic response, plus the
/// output stage (preamp, boost, bypass, limiter) and numerical robustness.
@Suite final class EQEngineTests {
    let sampleRate = 48_000.0

    // MARK: Helpers

    /// Runs a planar block through the engine and returns it.
    private func run(
        engine: EQEngine,
        input: [Float],
        frames: Int,
        channels: Int
    ) -> [Float] {
        var buffer = input
        buffer.withUnsafeMutableBufferPointer { pointer in
            engine.process(planar: pointer.baseAddress!, frames: frames, channels: channels)
        }
        return buffer
    }

    /// Independent cascade that mirrors how the engine interprets a parameter set.
    private func referenceCascade(_ parameters: EQParameters, sampleRate: Double) -> [BiquadCoefficients] {
        parameters.bands.compactMap { band in
            let usesGain = band.type.usesGain
            let active = usesGain ? true : band.isEnabled
            guard active else { return nil }
            let gain = usesGain ? (band.isEnabled ? band.gainDB : 0) : band.gainDB
            return BiquadDesign.coefficients(
                type: band.type,
                frequency: band.frequency,
                gainDB: gain,
                q: band.q,
                sampleRate: sampleRate
            )
        }
    }

    private func testParameters() -> EQParameters {
        EQParameters(
            bands: [
                EQBand(type: .lowShelf, frequency: 90, gainDB: 5.5, q: 0.71),
                EQBand(type: .peak, frequency: 180, gainDB: -3.0, q: 1.2),
                EQBand(type: .peak, frequency: 420, gainDB: 2.0, q: 2.0),
                EQBand(type: .peak, frequency: 900, gainDB: -4.5, q: 1.6),
                EQBand(type: .peak, frequency: 1_800, gainDB: 3.5, q: 1.1),
                EQBand(type: .peak, frequency: 3_200, gainDB: -2.0, q: 2.4),
                EQBand(type: .peak, frequency: 5_400, gainDB: 4.0, q: 1.3),
                EQBand(type: .peak, frequency: 8_200, gainDB: -1.5, q: 1.8),
                EQBand(type: .peak, frequency: 12_000, gainDB: 2.5, q: 1.0),
                EQBand(type: .highShelf, frequency: 15_000, gainDB: -3.0, q: 0.71),
            ],
            preampDB: 0,
            outputBoostDB: 0,
            isBypassed: false,
            limiterEnabled: false
        )
    }

    /// FFT magnitude response, in dB, of an impulse response.
    private func transferFunction(impulseResponse: [Float], sampleRate: Double, at frequencies: [Double]) -> [Double] {
        let n = impulseResponse.count
        let log2n = vDSP_Length(log2(Double(n)).rounded())
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }

        var real = [Float](repeating: 0, count: n / 2)
        var imaginary = [Float](repeating: 0, count: n / 2)
        var magnitudes = [Float](repeating: 0, count: n / 2)

        real.withUnsafeMutableBufferPointer { realBuffer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
                var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imaginaryBuffer.baseAddress!)
                impulseResponse.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { typed in
                        vDSP_ctoz(typed, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
            }
        }

        // vDSP_fft_zrip scales its output by two; undo that to get |H(w)| directly.
        let binWidth = sampleRate / Double(n)
        return frequencies.map { frequency in
            let bin = Int((frequency / binWidth).rounded())
            guard bin > 0, bin < n / 2 else { return .nan }
            return 20 * log10(max(Double(magnitudes[bin]) / 2, 1e-12))
        }
    }

    // MARK: Measured versus analytic

    @Test func testImpulseResponseMatchesAnalyticMagnitude() {
        let parameters = testParameters()
        let frames = 32_768
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
        engine.applyImmediately(parameters)

        var impulse = [Float](repeating: 0, count: frames)
        impulse[0] = 1
        let response = run(engine: engine, input: impulse, frames: frames, channels: 1)

        // Only probe frequencies that land on an exact FFT bin to avoid scalloping error.
        let binWidth = sampleRate / Double(frames)
        let probes = stride(from: 1, through: 300, by: 1).map { Double($0 * 44) * binWidth }
            .filter { $0 >= 25 && $0 <= 19_000 }

        let measured = transferFunction(impulseResponse: response, sampleRate: sampleRate, at: probes)
        XCTAssertEqual(measured.count, probes.count)

        var worst = 0.0
        var worstFrequency = 0.0
        for (index, frequency) in probes.enumerated() {
            let expected = EQEngine.magnitudeDB(of: parameters, at: frequency, sampleRate: sampleRate)
            let error = abs(measured[index] - expected)
            if error > worst { worst = error; worstFrequency = frequency }
        }
        XCTAssertLessThan(
            worst, 0.1,
            "largest magnitude error \(String(format: "%.4f", worst)) dB at \(Int(worstFrequency)) Hz"
        )
    }

    @Test func testSteadyStateSineGainMatchesAnalyticResponse() {
        let parameters = testParameters()
        let frames = 4_096
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
        engine.applyImmediately(parameters)

        for frequency in [60.0, 120.0, 250.0, 500.0, 1_000.0, 2_000.0, 4_000.0, 8_000.0, 16_000.0] {
            engine.reset()
            let amplitude = 0.25
            var phase = 0.0
            let increment = 2 * Double.pi * frequency / sampleRate

            // RMS rather than peak: at 16 kHz there are only three samples per cycle, so a peak
            // reading would under-report the true amplitude by over a decibel.
            var inputEnergy = 0.0
            var outputEnergy = 0.0

            for block in 0..<12 {
                var input = [Float](repeating: 0, count: frames)
                for index in 0..<frames {
                    input[index] = Float(sin(phase) * amplitude)
                    phase += increment
                }
                let output = run(engine: engine, input: input, frames: frames, channels: 1)
                if block >= 8 {
                    for index in 0..<frames {
                        inputEnergy += Double(input[index]) * Double(input[index])
                        outputEnergy += Double(output[index]) * Double(output[index])
                    }
                }
            }

            let measured = 10 * log10(outputEnergy / inputEnergy)
            let expected = EQEngine.magnitudeDB(of: parameters, at: frequency, sampleRate: sampleRate)
            XCTAssertEqual(measured, expected, accuracy: 0.15, "sine gain at \(frequency) Hz")
        }
    }

    @Test func testEngineOutputMatchesAnIndependentCascade() {
        let parameters = testParameters()
        let frames = 2_048
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
        engine.applyImmediately(parameters)

        var input = [Float](repeating: 0, count: frames)
        var generator = SystemRandomNumberGenerator()
        for index in 0..<frames {
            input[index] = Float.random(in: -0.4...0.4, using: &generator)
        }

        let output = run(engine: engine, input: input, frames: frames, channels: 1)

        let cascade = referenceCascade(parameters, sampleRate: sampleRate)
        var states = [BiquadState](repeating: BiquadState(), count: cascade.count)
        var reference = [Float](repeating: 0, count: frames)
        for index in 0..<frames {
            var value = Double(input[index])
            for stage in cascade.indices {
                value = states[stage].process(value, cascade[stage])
            }
            reference[index] = Float(value)
        }

        var worst: Float = 0
        for index in 0..<frames {
            worst = max(worst, abs(output[index] - reference[index]))
        }
        XCTAssertLessThan(worst, 1e-5, "engine deviates from the reference cascade by \(worst)")
    }

    // MARK: Output stage

    @Test func testBypassPassesAudioThroughUnchanged() {
        var parameters = testParameters()
        parameters.isBypassed = true
        let frames = 1_024
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        engine.applyImmediately(parameters)

        var input = [Float](repeating: 0, count: frames * 2)
        for index in input.indices { input[index] = Float(sin(Double(index) * 0.05) * 0.3) }

        let output = run(engine: engine, input: input, frames: frames, channels: 2)
        for index in input.indices {
            XCTAssertEqual(output[index], input[index], accuracy: 1e-6, "bypass must be bit-transparent")
        }
    }

    @Test func testOutputBoostAppliesTheRequestedGain() {
        for boost in [-12.0, -6.0, 0.0, 6.0, 12.0] {
            var parameters = EQParameters(
                bands: EQBand.defaultBands(), preampDB: 0, outputBoostDB: boost,
                isBypassed: false, limiterEnabled: false
            )
            // Disable every filter so only the output stage is under test.
            for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }

            let frames = 1_024
            let engine = EQEngine()
            engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
            engine.applyImmediately(parameters)

            let amplitude: Float = 0.1
            var input = [Float](repeating: 0, count: frames)
            for index in input.indices { input[index] = Float(sin(Double(index) * 0.03)) * amplitude }

            let output = run(engine: engine, input: input, frames: frames, channels: 1)
            var peak: Float = 0
            for value in output { peak = max(peak, abs(value)) }
            let measured = 20 * log10(Double(peak / amplitude))
            XCTAssertEqual(measured, boost, accuracy: 0.05, "output boost \(boost) dB")
        }
    }

    @Test func testPreampAndBoostCombine() {
        var parameters = EQParameters(
            bands: EQBand.defaultBands(), preampDB: -6, outputBoostDB: 3,
            isBypassed: false, limiterEnabled: false
        )
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }
        XCTAssertEqual(parameters.staticGainDB, -3, accuracy: 1e-9)

        let frames = 512
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
        engine.applyImmediately(parameters)

        var input = [Float](repeating: 0, count: frames)
        for index in input.indices { input[index] = Float(sin(Double(index) * 0.1)) * 0.2 }
        let output = run(engine: engine, input: input, frames: frames, channels: 1)
        var peak: Float = 0
        for value in output { peak = max(peak, abs(value)) }
        XCTAssertEqual(20 * log10(Double(peak / 0.2)), -3, accuracy: 0.05)
    }

    // MARK: Balance

    /// Peak of one channel plane within a two-channel planar buffer.
    private func channelPeak(_ buffer: [Float], frames: Int, channel: Int) -> Float {
        var peak: Float = 0
        for frame in 0..<frames { peak = max(peak, abs(buffer[channel * frames + frame])) }
        return peak
    }

    @Test func testCenteredBalanceLeavesBothChannelsUnchanged() {
        var parameters = EQParameters(bands: EQBand.defaultBands(), limiterEnabled: false, balance: 0)
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }

        let frames = 1_024
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        engine.applyImmediately(parameters)

        var input = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let sample = Float(sin(Double(frame) * 0.05)) * 0.4
            input[frame] = sample
            input[frames + frame] = sample
        }
        let output = run(engine: engine, input: input, frames: frames, channels: 2)
        XCTAssertEqual(channelPeak(output, frames: frames, channel: 0), 0.4, accuracy: 1e-5)
        XCTAssertEqual(channelPeak(output, frames: frames, channel: 1), 0.4, accuracy: 1e-5)
    }

    @Test func testFullBalanceSilencesTheOppositeChannel() {
        let frames = 1_024
        var input = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let sample = Float(sin(Double(frame) * 0.05)) * 0.4
            input[frame] = sample
            input[frames + frame] = sample
        }

        // Full left: the right channel is silenced, the left is untouched.
        var left = EQParameters(bands: EQBand.defaultBands(), limiterEnabled: false, balance: -1)
        for index in left.bands.indices { left.bands[index].isEnabled = false }
        let leftEngine = EQEngine()
        leftEngine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        leftEngine.applyImmediately(left)
        let leftOutput = run(engine: leftEngine, input: input, frames: frames, channels: 2)
        XCTAssertEqual(channelPeak(leftOutput, frames: frames, channel: 0), 0.4, accuracy: 1e-5)
        XCTAssertEqual(channelPeak(leftOutput, frames: frames, channel: 1), 0, accuracy: 1e-6)

        // Full right: the mirror image.
        var right = EQParameters(bands: EQBand.defaultBands(), limiterEnabled: false, balance: 1)
        for index in right.bands.indices { right.bands[index].isEnabled = false }
        let rightEngine = EQEngine()
        rightEngine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        rightEngine.applyImmediately(right)
        let rightOutput = run(engine: rightEngine, input: input, frames: frames, channels: 2)
        XCTAssertEqual(channelPeak(rightOutput, frames: frames, channel: 0), 0, accuracy: 1e-6)
        XCTAssertEqual(channelPeak(rightOutput, frames: frames, channel: 1), 0.4, accuracy: 1e-5)
    }

    @Test func testPartialBalanceAttenuatesLinearly() {
        var parameters = EQParameters(bands: EQBand.defaultBands(), limiterEnabled: false, balance: 0.5)
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }

        let frames = 1_024
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        engine.applyImmediately(parameters)

        var input = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let sample = Float(sin(Double(frame) * 0.05)) * 0.4
            input[frame] = sample
            input[frames + frame] = sample
        }
        let output = run(engine: engine, input: input, frames: frames, channels: 2)
        // Balance of +0.5 leans toward the right: the right stays put, the left is halved.
        XCTAssertEqual(channelPeak(output, frames: frames, channel: 0), 0.2, accuracy: 1e-5)
        XCTAssertEqual(channelPeak(output, frames: frames, channel: 1), 0.4, accuracy: 1e-5)
    }

    @Test func testBalanceHasNoEffectOnAMonoStream() {
        var parameters = EQParameters(bands: EQBand.defaultBands(), limiterEnabled: false, balance: -1)
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }

        let frames = 1_024
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
        engine.applyImmediately(parameters)

        var input = [Float](repeating: 0, count: frames)
        for frame in 0..<frames { input[frame] = Float(sin(Double(frame) * 0.05)) * 0.4 }
        let output = run(engine: engine, input: input, frames: frames, channels: 1)
        XCTAssertEqual(channelPeak(output, frames: frames, channel: 0), 0.4, accuracy: 1e-5)
    }

    @Test func testBalanceClampsToItsRange() {
        XCTAssertEqual(EQParameters(balance: -4).balance, -1)
        XCTAssertEqual(EQParameters(balance: 4).balance, 1)
        XCTAssertEqual(EQParameters(balance: 0.3).balance, 0.3, accuracy: 1e-9)
    }

    @Test func testLimiterKeepsOutputWithinFullScale() {
        var parameters = EQParameters(
            bands: EQBand.defaultBands(), preampDB: 0, outputBoostDB: 24,
            isBypassed: false, limiterEnabled: true
        )
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }

        let frames = 2_048
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        engine.applyImmediately(parameters)

        var input = [Float](repeating: 0, count: frames * 2)
        for index in input.indices { input[index] = Float(sin(Double(index) * 0.02)) * 0.9 }

        for _ in 0..<8 {
            let output = run(engine: engine, input: input, frames: frames, channels: 2)
            for value in output {
                XCTAssertLessThanOrEqual(abs(value), 1.0, "limiter must prevent full-scale overs")
                XCTAssertTrue(value.isFinite)
            }
        }
    }

    @Test func testWithTheLimiterDisabledGainIsNotClamped() {
        // With the limiter off the engine must pass the boosted value straight through, even above
        // full scale, so that users who prefer an external limiter are not silently altered.
        var parameters = EQParameters(
            bands: EQBand.defaultBands(), preampDB: 0, outputBoostDB: 12,
            isBypassed: false, limiterEnabled: false
        )
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }

        let frames = 256
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
        engine.applyImmediately(parameters)

        let input = [Float](repeating: 0.5, count: frames)
        let output = run(engine: engine, input: input, frames: frames, channels: 1)
        XCTAssertEqual(Double(output[frames - 1]), 0.5 * pow(10, 12.0 / 20.0), accuracy: 0.01)
    }

    // MARK: Channels and configuration

    @Test func testChannelsAreProcessedIndependently() {
        let parameters = testParameters()
        let frames = 1_024
        let channels = 2
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: channels, maxFrames: frames)
        engine.applyImmediately(parameters)

        // Left carries a signal, right is silent.
        var input = [Float](repeating: 0, count: frames * channels)
        for index in 0..<frames { input[index] = Float(sin(Double(index) * 0.07) * 0.5) }

        let output = run(engine: engine, input: input, frames: frames, channels: channels)
        for index in 0..<frames {
            XCTAssertEqual(output[frames + index], 0, accuracy: 1e-9, "silent channel must stay silent")
        }
        var leftPeak: Float = 0
        for index in 0..<frames { leftPeak = max(leftPeak, abs(output[index])) }
        XCTAssertGreaterThan(leftPeak, 0.1)
    }

    @Test func testMonoAndStereoProduceTheSameResultPerChannel() {
        let parameters = testParameters()
        let frames = 1_024

        var signal = [Float](repeating: 0, count: frames)
        for index in 0..<frames { signal[index] = Float(sin(Double(index) * 0.031) * 0.4) }

        let monoEngine = EQEngine()
        monoEngine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
        monoEngine.applyImmediately(parameters)
        let monoOutput = run(engine: monoEngine, input: signal, frames: frames, channels: 1)

        let stereoEngine = EQEngine()
        stereoEngine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        stereoEngine.applyImmediately(parameters)
        let stereoOutput = run(engine: stereoEngine, input: signal + signal, frames: frames, channels: 2)

        for index in 0..<frames {
            XCTAssertEqual(stereoOutput[index], monoOutput[index], accuracy: 1e-6)
            XCTAssertEqual(stereoOutput[frames + index], monoOutput[index], accuracy: 1e-6)
        }
    }

    @Test func testProcessIsANoOpWhenTheBlockExceedsTheConfiguredSize() {
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: 256)
        engine.applyImmediately(testParameters())

        let input = [Float](repeating: 0.25, count: 1_024 * 2)
        let output = run(engine: engine, input: input, frames: 1_024, channels: 2)
        XCTAssertEqual(output, input, "an oversized block must be left untouched rather than overrun")
    }

    @Test func testProcessIsANoOpOnChannelMismatch() {
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: 512)
        engine.applyImmediately(testParameters())
        let input = [Float](repeating: 0.25, count: 512)
        let output = run(engine: engine, input: input, frames: 512, channels: 1)
        XCTAssertEqual(output, input)
    }

    @Test func testEngineWorksAtEverySupportedSampleRate() {
        for rate in StandardSampleRate.allCases.map(\.rawValue) {
            let frames = 1_024
            let engine = EQEngine()
            engine.prepare(sampleRate: rate, channelCount: 2, maxFrames: frames)
            engine.applyImmediately(testParameters())

            var input = [Float](repeating: 0, count: frames * 2)
            for index in input.indices { input[index] = Float(sin(Double(index) * 0.05) * 0.3) }

            let output = run(engine: engine, input: input, frames: frames, channels: 2)
            for value in output {
                XCTAssertTrue(value.isFinite, "non-finite output at \(rate) Hz")
                XCTAssertLessThanOrEqual(abs(value), 4.0)
            }
            XCTAssertEqual(engine.sampleRate, rate)
        }
    }

    // MARK: Robustness

    @Test func testExtremeSettingsNeverProduceNaNOrInfinity() {
        let frames = 1_024
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)

        var generator = SystemRandomNumberGenerator()
        for iteration in 0..<200 {
            var bands: [EQBand] = []
            for _ in 0..<EQEngine.bandCount {
                bands.append(EQBand(
                    isEnabled: Bool.random(using: &generator),
                    type: FilterType.allCases.randomElement(using: &generator)!,
                    frequency: Double.random(in: 10...30_000, using: &generator),
                    gainDB: Double.random(in: -40...40, using: &generator),
                    q: Double.random(in: 0.05...50, using: &generator)
                ))
            }
            let parameters = EQParameters(
                bands: bands,
                preampDB: Double.random(in: -30...30, using: &generator),
                outputBoostDB: Double.random(in: -30...30, using: &generator),
                isBypassed: Bool.random(using: &generator),
                limiterEnabled: true
            )
            engine.applyImmediately(parameters)

            var input = [Float](repeating: 0, count: frames * 2)
            for index in input.indices { input[index] = Float.random(in: -1...1, using: &generator) }

            let output = run(engine: engine, input: input, frames: frames, channels: 2)
            for value in output {
                XCTAssertTrue(value.isFinite, "non-finite output on iteration \(iteration)")
                XCTAssertLessThanOrEqual(abs(value), 1.0001)
            }
        }
    }

    @Test func testNonFiniteInputDoesNotPoisonTheFilterState() {
        let frames = 512
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
        engine.applyImmediately(testParameters())

        var poisoned = [Float](repeating: 0, count: frames)
        poisoned[10] = .infinity
        poisoned[11] = .nan
        _ = run(engine: engine, input: poisoned, frames: frames, channels: 1)

        // After a reset the engine must be clean again.
        engine.reset()
        var input = [Float](repeating: 0, count: frames)
        for index in input.indices { input[index] = Float(sin(Double(index) * 0.05) * 0.2) }
        let output = run(engine: engine, input: input, frames: frames, channels: 1)
        for value in output { XCTAssertTrue(value.isFinite) }
    }

    @Test func testSilenceStaysSilent() {
        let frames = 1_024
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        engine.applyImmediately(testParameters())
        let silence = [Float](repeating: 0, count: frames * 2)
        for _ in 0..<10 {
            let output = run(engine: engine, input: silence, frames: frames, channels: 2)
            for value in output { XCTAssertEqual(value, 0, accuracy: 1e-12) }
        }
    }

    // MARK: Smoothing behaviour

    @Test func testParameterChangesAreSmoothedRatherThanStepped() {
        let frames = 256
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)

        var flat = EQParameters(bands: EQBand.defaultBands(), limiterEnabled: false)
        for index in flat.bands.indices { flat.bands[index].isEnabled = false }
        engine.applyImmediately(flat)

        var boosted = flat
        boosted.outputBoostDB = 18
        engine.update(boosted)

        let dc = [Float](repeating: 0.05, count: frames)
        var previous: Float = 0.05
        var largestStep: Float = 0
        for _ in 0..<40 {
            let output = run(engine: engine, input: dc, frames: frames, channels: 1)
            for value in output {
                largestStep = max(largestStep, abs(value - previous))
                previous = value
            }
        }
        // A hard switch would jump by ~0.35 in a single sample; smoothing keeps steps tiny.
        XCTAssertLessThan(largestStep, 0.01, "output gain changed too abruptly")
        // And it must actually arrive at the target.
        XCTAssertEqual(Double(previous), 0.05 * pow(10, 18.0 / 20.0), accuracy: 0.01)
    }

    @Test func testFilterTypeChangeIsCrossfadedWithoutDiscontinuity() {
        let frames = 128
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)

        var parameters = EQParameters(bands: EQBand.defaultBands(), limiterEnabled: false)
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }
        parameters.bands[0] = EQBand(isEnabled: true, type: .peak, frequency: 1_000, gainDB: 0, q: 1)
        engine.applyImmediately(parameters)

        var switched = parameters
        switched.bands[0].type = .notch
        switched.bands[0].isEnabled = true

        // Steady 100 Hz tone, well below the filter, so both shapes are near unity there.
        var phase = 0.0
        let increment = 2 * Double.pi * 100 / sampleRate
        var previous: Float = 0
        var largestStep: Float = 0
        var posted = false

        for block in 0..<60 {
            var input = [Float](repeating: 0, count: frames)
            for index in 0..<frames {
                input[index] = Float(sin(phase) * 0.3)
                phase += increment
            }
            if block == 10 && !posted {
                engine.update(switched)
                posted = true
            }
            let output = run(engine: engine, input: input, frames: frames, channels: 1)
            for value in output {
                if block > 0 { largestStep = max(largestStep, abs(value - previous)) }
                previous = value
                XCTAssertTrue(value.isFinite)
            }
        }
        // The natural sample-to-sample step of a 100 Hz sine at 48 kHz is about 0.004.
        XCTAssertLessThan(largestStep, 0.02, "type change produced a click")
    }

    @Test func testSuggestedPreampCompensatesBoosts() {
        var bands = EQBand.defaultBands()
        for index in bands.indices { bands[index].isEnabled = false }
        bands[0] = EQBand(isEnabled: true, type: .peak, frequency: 1_000, gainDB: 9, q: 1.0)
        let preamp = EQEngine.suggestedPreampDB(for: bands)
        XCTAssertEqual(preamp, -9, accuracy: 0.2)

        // A pure cut needs no preamp.
        bands[0].gainDB = -9
        XCTAssertEqual(EQEngine.suggestedPreampDB(for: bands), 0, accuracy: 0.01)
    }

    @Test func testLevelMeteringReportsInputAndOutputPeaks() {
        let frames = 512
        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
        var parameters = EQParameters(bands: EQBand.defaultBands(), outputBoostDB: -6, limiterEnabled: false)
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }
        engine.applyImmediately(parameters)

        let input = [Float](repeating: 0.5, count: frames)
        _ = run(engine: engine, input: input, frames: frames, channels: 1)

        let levels = engine.takeLevels()
        XCTAssertNotNil(levels)
        XCTAssertEqual(levels!.inputPeak, 0.5, accuracy: 1e-5)
        XCTAssertEqual(Double(levels!.outputPeak), 0.5 * pow(10, -6.0 / 20.0), accuracy: 0.01)
    }

    @Test func testMetersHoldThePeakUntilRead() {
        let engine = EQEngine()
        var loud = [Float](repeating: 0.8, count: 1_024)
        var quiet = [Float](repeating: 0.1, count: 1_024)
        engine.process(planar: &loud, frames: 512, channels: 2)
        engine.process(planar: &quiet, frames: 512, channels: 2)
        XCTAssertEqual(engine.takeLevels()?.inputPeak ?? 0, 0.8, accuracy: 1e-6)
    }

    @Test func testBypassLeavesFullScaleAudioAlone() {
        let engine = EQEngine()
        engine.applyImmediately(EQParameters(isBypassed: true, limiterEnabled: true))
        var block = [Float](repeating: 1, count: 1_024)
        engine.process(planar: &block, frames: 512, channels: 2)
        XCTAssertEqual(block, [Float](repeating: 1, count: 1_024))
    }

    @Test func testPreampCannotExceedItsCeiling() {
        XCTAssertEqual(EQParameters(preampDB: 30).preampDB, EQParameters.maxPreampDB)
        XCTAssertEqual(EQParameters(preampDB: -40).preampDB, -40)
    }

    @Test func testAnalyzerFeedsReceiveAudio() {
        let frames = 4_096
        let engine = EQEngine(analyzerWindow: 4_096, analyzerHop: 4_096)
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        var parameters = EQParameters(bands: EQBand.defaultBands(), outputBoostDB: -6, limiterEnabled: false)
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }
        engine.applyImmediately(parameters)

        var input = [Float](repeating: 0, count: frames * 2)
        for index in 0..<frames {
            let value = Float(sin(Double(index) * 0.05) * 0.4)
            input[index] = value
            input[frames + index] = value
        }
        _ = run(engine: engine, input: input, frames: frames, channels: 2)

        var pre = [Float](repeating: 0, count: 4_096)
        var post = [Float](repeating: 0, count: 4_096)
        let preGeneration = pre.withUnsafeMutableBufferPointer { engine.preFeed.read(into: $0.baseAddress!) }
        let postGeneration = post.withUnsafeMutableBufferPointer { engine.postFeed.read(into: $0.baseAddress!) }

        XCTAssertGreaterThan(preGeneration, 0)
        XCTAssertGreaterThan(postGeneration, 0)

        var prePeak: Float = 0, postPeak: Float = 0
        for value in pre { prePeak = max(prePeak, abs(value)) }
        for value in post { postPeak = max(postPeak, abs(value)) }
        XCTAssertEqual(prePeak, 0.4, accuracy: 0.01)
        // Post feed sees the -6 dB output stage.
        XCTAssertEqual(Double(postPeak), 0.4 * pow(10, -6.0 / 20.0), accuracy: 0.02)
    }
}
