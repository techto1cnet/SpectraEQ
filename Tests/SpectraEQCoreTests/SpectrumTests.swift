import Foundation
import Testing
@testable import SpectraEQCore

/// Checks the analyser's absolute calibration, frequency mapping and ballistics.
@Suite final class SpectrumTests {
    let sampleRate = 48_000.0

    /// Generates a sine that lands exactly on an FFT bin, which removes scalloping loss.
    private func binAlignedSine(bin: Int, fftSize: Int, amplitude: Double, count: Int) -> [Float] {
        let frequency = Double(bin) * sampleRate / Double(fftSize)
        return (0..<count).map { index in
            Float(sin(2 * Double.pi * frequency * Double(index) / sampleRate) * amplitude)
        }
    }

    private func flatConfiguration(fftSize: Int = 4_096) -> SpectrumProcessor.Configuration {
        var config = SpectrumProcessor.Configuration()
        config.fftSize = fftSize
        config.tiltDBPerOctave = 0 // measure absolute levels
        config.resolution = .octaveTwentyFourth
        return config
    }

    // MARK: Calibration

    @Test func testFullScaleSineReadsZeroDBFS() {
        let fftSize = 4_096
        let bin = 256 // exactly 3 kHz at 48 kHz
        let samples = binAlignedSine(bin: bin, fftSize: fftSize, amplitude: 1.0, count: fftSize * 2)

        let result = SpectrumProcessor.analyseOnce(
            samples: samples, sampleRate: sampleRate, configuration: flatConfiguration(fftSize: fftSize)
        )

        let frequency = Double(bin) * sampleRate / Double(fftSize)
        let index = nearestBand(to: frequency, in: result.centers)
        XCTAssertEqual(
            Double(result.magnitudesDB[index]), 0, accuracy: 0.3,
            "a full-scale sine should read 0 dBFS, got \(result.magnitudesDB[index])"
        )
    }

    @Test func testLevelScalesCorrectlyWithAmplitude() {
        let fftSize = 4_096
        let bin = 256
        for (amplitude, expected) in [(1.0, 0.0), (0.5, -6.02), (0.25, -12.04), (0.1, -20.0), (0.01, -40.0)] {
            let samples = binAlignedSine(bin: bin, fftSize: fftSize, amplitude: amplitude, count: fftSize * 2)
            let result = SpectrumProcessor.analyseOnce(
                samples: samples, sampleRate: sampleRate, configuration: flatConfiguration(fftSize: fftSize)
            )
            let frequency = Double(bin) * sampleRate / Double(fftSize)
            let index = nearestBand(to: frequency, in: result.centers)
            XCTAssertEqual(
                Double(result.magnitudesDB[index]), expected, accuracy: 0.3,
                "amplitude \(amplitude) should read \(expected) dBFS"
            )
        }
    }

    @Test func testEveryWindowShapeIsCalibrated() {
        let fftSize = 4_096
        let bin = 256
        for window in AnalyzerWindow.allCases {
            var config = flatConfiguration(fftSize: fftSize)
            config.window = window
            let samples = binAlignedSine(bin: bin, fftSize: fftSize, amplitude: 1.0, count: fftSize * 2)
            let result = SpectrumProcessor.analyseOnce(
                samples: samples, sampleRate: sampleRate, configuration: config
            )
            let frequency = Double(bin) * sampleRate / Double(fftSize)
            let index = nearestBand(to: frequency, in: result.centers)
            XCTAssertEqual(
                Double(result.magnitudesDB[index]), 0, accuracy: 0.6,
                "\(window.rawValue) window mis-calibrated: \(result.magnitudesDB[index]) dBFS"
            )
        }
    }

    @Test func testToneEnergyStaysInItsOwnBand() {
        let fftSize = 4_096
        let bin = 256
        let samples = binAlignedSine(bin: bin, fftSize: fftSize, amplitude: 1.0, count: fftSize * 2)
        let result = SpectrumProcessor.analyseOnce(
            samples: samples, sampleRate: sampleRate, configuration: flatConfiguration(fftSize: fftSize)
        )
        let frequency = Double(bin) * sampleRate / Double(fftSize)
        let peakIndex = nearestBand(to: frequency, in: result.centers)

        // Two octaves away the level must have collapsed.
        let lowIndex = nearestBand(to: frequency / 4, in: result.centers)
        let highIndex = nearestBand(to: frequency * 4, in: result.centers)
        XCTAssertLessThan(Double(result.magnitudesDB[lowIndex]), -60)
        XCTAssertLessThan(Double(result.magnitudesDB[highIndex]), -60)
        XCTAssertGreaterThan(Double(result.magnitudesDB[peakIndex]), -1)
    }

    @Test func testSilenceReadsTheFloor() {
        let config = flatConfiguration()
        let samples = [Float](repeating: 0, count: 8_192)
        let result = SpectrumProcessor.analyseOnce(samples: samples, sampleRate: sampleRate, configuration: config)
        for value in result.magnitudesDB {
            XCTAssertEqual(Double(value), config.floorDB, accuracy: 0.001)
        }
    }

    // MARK: Band mapping

    @Test func testBandCentresSpanTheAudibleRange() {
        for resolution in AnalyzerResolution.allCases {
            var config = flatConfiguration()
            config.resolution = resolution
            let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)
            let centers = processor.centerFrequencies

            XCTAssertGreaterThan(centers.count, 10)
            // The mapping spans exactly 20 Hz to 20 kHz at every resolution.
            XCTAssertEqual(centers.first!, 20, accuracy: 0.01)
            XCTAssertEqual(centers.last!, 20_000, accuracy: 0.01)

            // Strictly increasing, uniform in log-frequency, and at least as dense as requested.
            let requestedRatio = pow(2.0, 1.0 / Double(resolution.bandsPerOctave))
            let actualRatio = centers[1] / centers[0]
            XCTAssertLessThanOrEqual(actualRatio, requestedRatio + 1e-9)
            for index in 1..<centers.count {
                XCTAssertGreaterThan(centers[index], centers[index - 1])
                XCTAssertEqual(centers[index] / centers[index - 1], actualRatio, accuracy: 1e-9)
            }
        }
    }

    @Test func testBandCountGrowsWithResolution() {
        var previous = 0
        for resolution in [AnalyzerResolution.octaveThird, .octaveSixth, .octaveTwelfth, .octaveTwentyFourth, .fine] {
            var config = flatConfiguration()
            config.resolution = resolution
            let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)
            XCTAssertGreaterThan(processor.bandCount, previous)
            previous = processor.bandCount
        }
    }

    @Test func testMappingRespectsNyquistAtLowSampleRates() {
        let processor = SpectrumProcessor(configuration: flatConfiguration(), sampleRate: 44_100)
        XCTAssertLessThanOrEqual(processor.centerFrequencies.last!, 20_000.01)

        // At 22.05 kHz the display must stop at Nyquist rather than at 20 kHz.
        let narrow = SpectrumProcessor(configuration: flatConfiguration(), sampleRate: 22_050)
        XCTAssertLessThanOrEqual(narrow.centerFrequencies.last!, 11_025.01)
        XCTAssertEqual(narrow.centerFrequencies.last!, 11_025, accuracy: 0.01)
        XCTAssertGreaterThan(narrow.bandCount, 10)
    }

    @Test func testFFTSizeIsRoundedUpToAPowerOfTwo() {
        var config = flatConfiguration(fftSize: 3_000)
        let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)
        XCTAssertEqual(processor.fftWindowSize, 4_096)

        config.fftSize = 1_024
        processor.update(configuration: config)
        XCTAssertEqual(processor.fftWindowSize, 1_024)
    }

    @Test func testTiltRaisesHighFrequenciesRelativeToLow() {
        var config = flatConfiguration()
        config.tiltDBPerOctave = 3.0
        let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)
        // The tilt is referenced to 1 kHz, so 2 kHz gains 3 dB and 500 Hz loses 3 dB.
        let feed = AnalyzerFeed(window: processor.fftWindowSize)
        let samples = binAlignedSine(bin: 256, fftSize: processor.fftWindowSize, amplitude: 1.0, count: processor.fftWindowSize)
        samples.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        processor.process(feed: feed, deltaTime: 10)

        let index = nearestBand(to: 3_000, in: processor.centerFrequencies)
        // 3 kHz is log2(3) octaves above the 1 kHz reference.
        XCTAssertEqual(
            Double(processor.magnitudesDB[index]), 3.0 * log2(3.0), accuracy: 0.4
        )
    }

    // MARK: Ballistics

    @Test func testDisplayDecaysTowardTheFloorWhenAudioStops() {
        var config = flatConfiguration()
        config.releaseTime = 0.05
        config.peakDecayDBPerSecond = 60
        let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)

        let feed = AnalyzerFeed(window: processor.fftWindowSize)
        let samples = binAlignedSine(bin: 256, fftSize: processor.fftWindowSize, amplitude: 1.0, count: processor.fftWindowSize)
        samples.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        processor.process(feed: feed, deltaTime: 10)

        let index = nearestBand(to: 3_000, in: processor.centerFrequencies)
        let loud = processor.magnitudesDB[index]
        XCTAssertGreaterThan(Double(loud), -3)

        // Feed silence; the published window becomes quiet and the display must fall.
        let silence = [Float](repeating: 0, count: processor.fftWindowSize)
        silence.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        for _ in 0..<40 { processor.process(feed: feed, deltaTime: 0.05) }
        XCTAssertLessThan(Double(processor.magnitudesDB[index]), -60)
    }

    @Test func testPeakHoldSitsAtOrAboveTheLiveLevel() {
        var config = flatConfiguration()
        config.peakHoldTime = 1.0
        let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)
        let feed = AnalyzerFeed(window: processor.fftWindowSize)
        let samples = binAlignedSine(bin: 256, fftSize: processor.fftWindowSize, amplitude: 1.0, count: processor.fftWindowSize)
        samples.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        processor.process(feed: feed, deltaTime: 0.016)

        let silence = [Float](repeating: 0, count: processor.fftWindowSize)
        silence.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        for _ in 0..<10 { processor.process(feed: feed, deltaTime: 0.016) }

        for index in 0..<processor.bandCount {
            XCTAssertGreaterThanOrEqual(
                processor.peaksDB[index], processor.magnitudesDB[index],
                "peak marker fell below the live level in band \(index)"
            )
        }
    }

    @Test func testClearResetsToTheFloor() {
        let config = flatConfiguration()
        let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)
        let feed = AnalyzerFeed(window: processor.fftWindowSize)
        let samples = binAlignedSine(bin: 256, fftSize: processor.fftWindowSize, amplitude: 1.0, count: processor.fftWindowSize)
        samples.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        processor.process(feed: feed, deltaTime: 10)
        processor.clear()
        for value in processor.magnitudesDB { XCTAssertEqual(Double(value), config.floorDB, accuracy: 1e-6) }
        for value in processor.peaksDB { XCTAssertEqual(Double(value), config.floorDB, accuracy: 1e-6) }
    }

    @Test func testNormalisedLevelMapsTheDBWindowToUnitRange() {
        var config = flatConfiguration()
        config.floorDB = -90
        config.ceilingDB = 10
        let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)
        // Nothing fed yet: everything sits on the floor, i.e. 0.
        XCTAssertEqual(processor.normalisedLevel(forBand: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(processor.normalisedLevel(forBand: 9_999), 0, accuracy: 1e-9)
        XCTAssertEqual(processor.normalisedPeak(forBand: 9_999), 0, accuracy: 1e-9)
    }

    // MARK: Feed plumbing

    @Test func testAnalyzerFeedPublishesOnlyOnceTheWindowIsFull() {
        let feed = AnalyzerFeed(window: 1_024, hop: 256)
        var destination = [Float](repeating: 0, count: 1_024)

        // Nothing published yet.
        XCTAssertEqual(destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }, 0)

        // A partial fill must not publish, even though it exceeds the hop.
        let partial = [Float](repeating: 1, count: 512)
        partial.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        XCTAssertEqual(destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }, 0)

        // Completing the window publishes generation 1.
        partial.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        let generation = destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }
        XCTAssertEqual(generation, 1)
        XCTAssertTrue(destination.allSatisfy { $0 == 1 })
    }

    @Test func testAnalyzerFeedSlidesByTheHopSize() {
        let feed = AnalyzerFeed(window: 8, hop: 4)
        let first: [Float] = [1, 2, 3, 4, 5, 6, 7, 8]
        first.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: 8) }

        var destination = [Float](repeating: 0, count: 8)
        XCTAssertEqual(destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }, 1)
        XCTAssertEqual(destination, first)

        // Four more samples slide the window and trigger the next publish.
        let second: [Float] = [9, 10, 11, 12]
        second.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: 4) }
        XCTAssertEqual(destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }, 2)
        XCTAssertEqual(destination, [5, 6, 7, 8, 9, 10, 11, 12])
    }

    @Test func testAnalyzerFeedPublishesAtTheHopRate() {
        let feed = AnalyzerFeed(window: 16, hop: 4)
        var destination = [Float](repeating: 0, count: 16)

        // Prime the window.
        let prime = (0..<16).map { Float($0) }
        prime.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: 16) }
        XCTAssertEqual(destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }, 1)

        // Writes smaller than the hop accumulate rather than publishing every time.
        let pair: [Float] = [100, 101]
        pair.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: 2) }
        XCTAssertEqual(destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }, 1)
        pair.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: 2) }
        XCTAssertEqual(destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }, 2)
        XCTAssertEqual(Array(destination.suffix(4)), [100, 101, 100, 101])
    }

    @Test func testAnalyzerFeedHandlesWritesLargerThanTheWindow() {
        let feed = AnalyzerFeed(window: 16, hop: 4)
        let burst = (0..<100).map { Float($0) }
        burst.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: 100) }
        var destination = [Float](repeating: 0, count: 16)
        let generation = destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }
        XCTAssertGreaterThan(generation, 0)
        // Only the tail of the burst is retained.
        XCTAssertEqual(destination, (84..<100).map { Float($0) })
    }

    @Test func testAnalyzerFeedClearResetsState() {
        let feed = AnalyzerFeed(window: 8, hop: 4)
        let ones = [Float](repeating: 1, count: 8)
        ones.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: 8) }
        feed.clear()
        var destination = [Float](repeating: 9, count: 8)
        XCTAssertEqual(destination.withUnsafeMutableBufferPointer { feed.read(into: $0.baseAddress!) }, 0)
    }

    @Test func testProcessorAcceptsAFeedLongerThanTheFFT() {
        var config = flatConfiguration(fftSize: 1_024)
        config.resolution = .octaveTwelfth
        let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)
        XCTAssertEqual(processor.fftWindowSize, 1_024)

        // An 8192-sample feed must still drive a 1024-point FFT, using the newest samples.
        let feed = AnalyzerFeed(window: 8_192, hop: 1_024)
        let samples = binAlignedSine(bin: 64, fftSize: 1_024, amplitude: 1.0, count: 8_192)
        samples.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        XCTAssertTrue(processor.process(feed: feed, deltaTime: 10))

        let frequency = 64.0 * sampleRate / 1_024.0
        let index = nearestBand(to: frequency, in: processor.centerFrequencies)
        XCTAssertEqual(Double(processor.magnitudesDB[index]), 0, accuracy: 0.4)
    }

    @Test func testProcessorRejectsAFeedShorterThanTheFFT() {
        let processor = SpectrumProcessor(configuration: flatConfiguration(fftSize: 4_096), sampleRate: sampleRate)
        let feed = AnalyzerFeed(window: 1_024, hop: 256)
        let samples = [Float](repeating: 0.5, count: 4_096)
        samples.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        XCTAssertFalse(processor.process(feed: feed, deltaTime: 0.016))
    }

    // MARK: Smoothing helper

    @Test func testSmoothedApproachesItsTargetMonotonically() {
        var smoothed = Smoothed(0, alpha: 0.1)
        smoothed.target = 1
        var previous = -1.0
        for _ in 0..<500 {
            let value = smoothed.step()
            XCTAssertGreaterThanOrEqual(value, previous)
            XCTAssertLessThanOrEqual(value, 1.0)
            previous = value
        }
        XCTAssertEqual(previous, 1.0, accuracy: 1e-6)
        XCTAssertTrue(smoothed.isSettled)
    }

    @Test func testSmoothedCoefficientMatchesTheRequestedTimeConstant() {
        let updateRate = 1_000.0
        let alpha = Smoothed.coefficient(timeConstant: 0.010, updateRate: updateRate)
        var smoothed = Smoothed(0, alpha: alpha)
        smoothed.target = 1
        // After one time constant the value should be at roughly 1 - 1/e.
        for _ in 0..<10 { _ = smoothed.step() }
        XCTAssertEqual(smoothed.current, 1 - exp(-1), accuracy: 0.02)
    }

    @Test func testRealtimeMailboxDeliversOnceAndThenReportsEmpty() {
        let mailbox = RealtimeMailbox<Int>()
        XCTAssertNil(mailbox.take())
        mailbox.post(42)
        XCTAssertEqual(mailbox.take(), 42)
        XCTAssertNil(mailbox.take())
        mailbox.post(1)
        mailbox.post(2)
        XCTAssertEqual(mailbox.take(), 2, "the newest value wins")
    }

    @Test func testRebuildTransformsUnchangedAudioAgain() {
        let processor = SpectrumProcessor(configuration: flatConfiguration(), sampleRate: 48_000)
        let feed = AnalyzerFeed(window: 4_096, hop: 4_096)
        let tone = (0..<4_096).map { Float(sin(2 * Double.pi * 1_000 * Double($0) / 48_000)) }
        tone.withUnsafeBufferPointer { feed.write($0.baseAddress!, count: $0.count) }
        processor.process(feed: feed, deltaTime: 1)

        var changed = processor.configuration
        changed.resolution = .octaveThird
        processor.update(configuration: changed)
        // No new audio has arrived, but the rebuilt display must not stay empty.
        processor.process(feed: feed, deltaTime: 1)

        XCTAssertGreaterThan(processor.magnitudesDB.max() ?? -200, -20)
    }

    // MARK: Helpers

    private func nearestBand(to frequency: Double, in centers: [Double]) -> Int {
        var bestIndex = 0
        var bestDistance = Double.greatestFiniteMagnitude
        for (index, center) in centers.enumerated() {
            let distance = abs(log(center) - log(frequency))
            if distance < bestDistance { bestDistance = distance; bestIndex = index }
        }
        return bestIndex
    }
}
