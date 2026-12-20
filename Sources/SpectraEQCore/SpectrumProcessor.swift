import Accelerate
import Foundation

/// Display resolution of the analyser, expressed as fractional-octave bands.
public enum AnalyzerResolution: String, CaseIterable, Codable, Sendable, Identifiable {
    case octaveThird = "1/3 oct"
    case octaveSixth = "1/6 oct"
    case octaveTwelfth = "1/12 oct"
    case octaveTwentyFourth = "1/24 oct"
    case fine = "Fine"

    public var id: String { rawValue }

    public var bandsPerOctave: Int {
        switch self {
        case .octaveThird: return 3
        case .octaveSixth: return 6
        case .octaveTwelfth: return 12
        case .octaveTwentyFourth: return 24
        case .fine: return 48
        }
    }

    public var displayName: String { rawValue }
}

/// FFT window shapes.
public enum AnalyzerWindow: String, CaseIterable, Codable, Sendable, Identifiable {
    case hann = "Hann"
    case hamming = "Hamming"
    case blackman = "Blackman"
    case rectangular = "Rectangular"

    public var id: String { rawValue }

    /// Coherent gain — the factor a windowed sinusoid's amplitude is scaled by.
    var coherentGain: Double {
        switch self {
        case .hann: return 0.5
        case .hamming: return 0.54
        case .blackman: return 0.42
        case .rectangular: return 1.0
        }
    }

    func makeCoefficients(count: Int) -> [Float] {
        switch self {
        case .rectangular:
            return [Float](repeating: 1, count: count)
        case .hann:
            var values = [Float](repeating: 0, count: count)
            vDSP_hann_window(&values, vDSP_Length(count), Int32(vDSP_HANN_DENORM))
            return values
        case .hamming:
            var values = [Float](repeating: 0, count: count)
            vDSP_hamm_window(&values, vDSP_Length(count), 0)
            return values
        case .blackman:
            var values = [Float](repeating: 0, count: count)
            vDSP_blkman_window(&values, vDSP_Length(count), 0)
            return values
        }
    }
}

/// Converts a window of time-domain samples into smoothed, log-spaced magnitude bands.
///
/// One instance drives one curve (pre-EQ or post-EQ). Everything runs on the UI/display side —
/// the audio thread only ever hands over raw samples through an `AnalyzerFeed`.
public final class SpectrumProcessor {
    public struct Configuration: Equatable, Sendable {
        public var fftSize: Int = 4096
        public var resolution: AnalyzerResolution = .octaveTwelfth
        public var window: AnalyzerWindow = .hann
        public var minFrequency: Double = 20
        public var maxFrequency: Double = 20_000
        /// Seconds for the display to rise toward a louder reading.
        public var attackTime: Double = 0.012
        /// Seconds for the display to fall toward a quieter reading.
        public var releaseTime: Double = 0.220
        /// How long a peak marker stays put before it starts falling.
        public var peakHoldTime: Double = 1.0
        public var peakDecayDBPerSecond: Double = 20
        /// Spectral tilt in dB/octave; 3 dB/oct renders pink noise as a flat line.
        public var tiltDBPerOctave: Double = 3.0
        public var floorDB: Double = -96
        public var ceilingDB: Double = 6

        public init() {}
    }

    public private(set) var configuration: Configuration

    /// Smoothed magnitudes in dBFS, one per display band.
    public private(set) var magnitudesDB: [Float]
    /// Decaying peak markers in dBFS.
    public private(set) var peaksDB: [Float]
    /// Centre frequency of each display band.
    public private(set) var centerFrequencies: [Double]
    /// The FFT length actually in use after rounding up to a power of two.
    public private(set) var fftWindowSize: Int = 4096

    private var sampleRate: Double
    private var fftSetup: FFTSetup?
    private var log2n: vDSP_Length = 0
    private var windowCoefficients: [Float] = []
    private var timeBuffer: [Float] = []
    /// Staging for the feed's full window, which may be longer than the FFT.
    private var feedBuffer: [Float] = []
    private var windowedBuffer: [Float] = []
    private var realPart: [Float] = []
    private var imaginaryPart: [Float] = []
    private var binMagnitudes: [Float] = []
    /// Inclusive bin range feeding each display band.
    private var bandBinRanges: [(lower: Int, upper: Int)] = []
    private var bandTiltDB: [Float] = []
    private var peakHoldRemaining: [Double] = []
    private var lastGeneration: UInt64 = 0

    public init(configuration: Configuration = Configuration(), sampleRate: Double = 48_000) {
        self.configuration = configuration
        self.sampleRate = sampleRate
        magnitudesDB = []
        peaksDB = []
        centerFrequencies = []
        rebuild()
    }

    deinit {
        if let fftSetup { vDSP_destroy_fftsetup(fftSetup) }
    }

    public var bandCount: Int { centerFrequencies.count }

    public func update(configuration: Configuration) {
        guard configuration != self.configuration else { return }
        let sizeChanged = configuration.fftSize != self.configuration.fftSize
        let mappingChanged = configuration.resolution != self.configuration.resolution
            || configuration.minFrequency != self.configuration.minFrequency
            || configuration.maxFrequency != self.configuration.maxFrequency
            || configuration.tiltDBPerOctave != self.configuration.tiltDBPerOctave
        let windowChanged = configuration.window != self.configuration.window
        self.configuration = configuration
        if sizeChanged || mappingChanged || windowChanged { rebuild() }
    }

    public func update(sampleRate: Double) {
        guard sampleRate > 0, sampleRate != self.sampleRate else { return }
        self.sampleRate = sampleRate
        rebuild()
    }

    /// Drops the display back to silence, e.g. when the audio engine stops.
    public func clear() {
        for index in magnitudesDB.indices { magnitudesDB[index] = Float(configuration.floorDB) }
        for index in peaksDB.indices { peaksDB[index] = Float(configuration.floorDB) }
        for index in peakHoldRemaining.indices { peakHoldRemaining[index] = 0 }
        lastGeneration = 0
    }

    private func rebuild() {
        let size = max(256, nextPowerOfTwo(configuration.fftSize))
        fftWindowSize = size
        log2n = vDSP_Length(log2(Double(size)).rounded())
        if let fftSetup { vDSP_destroy_fftsetup(fftSetup) }
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))

        windowCoefficients = configuration.window.makeCoefficients(count: size)
        timeBuffer = [Float](repeating: 0, count: size)
        windowedBuffer = [Float](repeating: 0, count: size)
        realPart = [Float](repeating: 0, count: size / 2)
        imaginaryPart = [Float](repeating: 0, count: size / 2)
        binMagnitudes = [Float](repeating: 0, count: size / 2)

        buildBandMapping(fftSize: size)
        // The spectrum is now empty, so the next tick has to transform even unchanged audio.
        lastGeneration = 0
    }

    private func buildBandMapping(fftSize: Int) {
        let low = max(1.0, configuration.minFrequency)
        let high = min(configuration.maxFrequency, sampleRate * 0.5)
        guard high > low else {
            centerFrequencies = []
            bandBinRanges = []
            magnitudesDB = []
            peaksDB = []
            bandTiltDB = []
            peakHoldRemaining = []
            return
        }

        let octaves = log2(high / low)
        let perOctave = Double(configuration.resolution.bandsPerOctave)
        // Round the band count up, then spread the bands evenly so the first centre is exactly
        // `low` and the last is exactly `high`. Rounding down would leave the top of the display
        // empty at coarse resolutions; rounding up without rescaling would place bands above
        // 20 kHz — or above Nyquist at low sample rates.
        let count = max(4, Int((octaves * perOctave).rounded(.up)) + 1)
        let stepOctaves = octaves / Double(count - 1)

        var centers: [Double] = []
        centers.reserveCapacity(count)
        for index in 0..<count {
            centers.append(low * pow(2.0, Double(index) * stepOctaves))
        }
        // Guard against the last value drifting past `high` through floating-point error.
        centers[count - 1] = min(centers[count - 1], high)
        centerFrequencies = centers

        let binWidth = sampleRate / Double(fftSize)
        let halfStep = pow(2.0, stepOctaves / 2.0)
        bandBinRanges = centers.map { center in
            let lowEdge = center / halfStep
            let highEdge = center * halfStep
            var lowerBin = Int((lowEdge / binWidth).rounded(.down))
            var upperBin = Int((highEdge / binWidth).rounded(.up))
            lowerBin = max(1, min(lowerBin, fftSize / 2 - 1))
            upperBin = max(lowerBin, min(upperBin, fftSize / 2 - 1))
            return (lowerBin, upperBin)
        }

        // Pre-compute the tilt so the hot loop stays cheap.
        let reference = 1000.0
        bandTiltDB = centers.map { center in
            Float(configuration.tiltDBPerOctave * log2(center / reference))
        }

        magnitudesDB = [Float](repeating: Float(configuration.floorDB), count: count)
        peaksDB = [Float](repeating: Float(configuration.floorDB), count: count)
        peakHoldRemaining = [Double](repeating: 0, count: count)
    }

    /// Pulls the newest window from `feed`, transforms it and advances the ballistics.
    ///
    /// - Parameter deltaTime: seconds since the previous call, used for the decay rates.
    /// - Returns: `true` when a new audio window was consumed.
    @discardableResult
    public func process(feed: AnalyzerFeed, deltaTime: Double) -> Bool {
        guard fftSetup != nil, !centerFrequencies.isEmpty else { return false }

        let size = timeBuffer.count
        var consumedNewData = false

        // The feed's window may be longer than the FFT; in that case transform its newest `size`
        // samples. A feed shorter than the FFT cannot be used at all.
        guard feed.window >= size else {
            decayOnly(deltaTime: deltaTime)
            return false
        }

        if feedBuffer.count != feed.window {
            feedBuffer = [Float](repeating: 0, count: feed.window)
        }

        let generation = feedBuffer.withUnsafeMutableBufferPointer { pointer -> UInt64 in
            feed.read(into: pointer.baseAddress!, unlessGeneration: lastGeneration)
        }
        guard generation != 0 else {
            // Nothing has ever been published; let the display decay to the floor.
            decayOnly(deltaTime: deltaTime)
            return false
        }
        if generation != lastGeneration {
            lastGeneration = generation
            consumedNewData = true
            transform()
        }
        // The display refreshes faster than audio arrives; between windows only the ballistics move.
        advanceBallistics(deltaTime: deltaTime)
        return consumedNewData
    }

    /// Fills `binMagnitudes` from the newest samples in `feedBuffer`.
    private func transform() {
        guard let fftSetup else { return }
        let size = timeBuffer.count
        timeBuffer.withUnsafeMutableBufferPointer { destination in
            feedBuffer.withUnsafeBufferPointer { source in
                destination.baseAddress!.update(
                    from: source.baseAddress! + (source.count - size), count: size
                )
            }
        }

        // Window the block.
        vDSP_vmul(timeBuffer, 1, windowCoefficients, 1, &windowedBuffer, 1, vDSP_Length(size))

        // Real-to-complex forward transform.
        realPart.withUnsafeMutableBufferPointer { realBuffer in
            imaginaryPart.withUnsafeMutableBufferPointer { imaginaryBuffer in
                var split = DSPSplitComplex(
                    realp: realBuffer.baseAddress!,
                    imagp: imaginaryBuffer.baseAddress!
                )
                windowedBuffer.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) { typed in
                        vDSP_ctoz(typed, 2, &split, 1, vDSP_Length(size / 2))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                // zrip packs DC in realp[0] and Nyquist in imagp[0]; neither is a usable band.
                realBuffer[0] = 0
                imaginaryBuffer[0] = 0
                vDSP_zvabs(&split, 1, &binMagnitudes, 1, vDSP_Length(size / 2))
            }
        }

        // vDSP_fft_zrip returns results scaled by 2, and a windowed sinusoid of amplitude A has a
        // peak bin of A * coherentGain * N / 2. Undo both so a full-scale sine reads 0 dBFS.
        let normalisation = Float(1.0 / (configuration.window.coherentGain * Double(size)))
        var scale = normalisation
        vDSP_vsmul(binMagnitudes, 1, &scale, &binMagnitudes, 1, vDSP_Length(size / 2))
    }

    private func advanceBallistics(deltaTime: Double) {
        let floorDB = Float(configuration.floorDB)
        let attack = Float(1 - exp(-deltaTime / max(configuration.attackTime, 1e-4)))
        let release = Float(1 - exp(-deltaTime / max(configuration.releaseTime, 1e-4)))
        let peakDecay = Float(configuration.peakDecayDBPerSecond * deltaTime)

        for band in centerFrequencies.indices {
            let range = bandBinRanges[band]
            // Peak-pick inside the band so a pure tone reads its true level.
            var magnitude: Float = 0
            for bin in range.lower...range.upper {
                let value = binMagnitudes[bin]
                if value > magnitude { magnitude = value }
            }

            var db = magnitude > 0 ? 20 * log10f(magnitude) : floorDB
            db += bandTiltDB[band]
            if !db.isFinite || db < floorDB { db = floorDB }

            let previous = magnitudesDB[band]
            let coefficient = db > previous ? attack : release
            var smoothed = previous + (db - previous) * coefficient
            if !smoothed.isFinite { smoothed = floorDB }
            magnitudesDB[band] = max(smoothed, floorDB)

            if magnitudesDB[band] >= peaksDB[band] {
                peaksDB[band] = magnitudesDB[band]
                peakHoldRemaining[band] = configuration.peakHoldTime
            } else if peakHoldRemaining[band] > 0 {
                peakHoldRemaining[band] -= deltaTime
            } else {
                peaksDB[band] = max(peaksDB[band] - peakDecay, magnitudesDB[band])
            }
        }
    }

    private func decayOnly(deltaTime: Double) {
        let floorDB = Float(configuration.floorDB)
        let release = Float(1 - exp(-deltaTime / max(configuration.releaseTime, 1e-4)))
        let peakDecay = Float(configuration.peakDecayDBPerSecond * deltaTime)
        for band in magnitudesDB.indices {
            magnitudesDB[band] = max(magnitudesDB[band] + (floorDB - magnitudesDB[band]) * release, floorDB)
            if peakHoldRemaining[band] > 0 {
                peakHoldRemaining[band] -= deltaTime
            } else {
                peaksDB[band] = max(peaksDB[band] - peakDecay, magnitudesDB[band])
            }
        }
    }

    /// Normalised 0...1 plot height for a band, mapped from the configured dB window.
    public func normalisedLevel(forBand index: Int) -> Double {
        guard magnitudesDB.indices.contains(index) else { return 0 }
        return normalise(Double(magnitudesDB[index]))
    }

    public func normalisedPeak(forBand index: Int) -> Double {
        guard peaksDB.indices.contains(index) else { return 0 }
        return normalise(Double(peaksDB[index]))
    }

    private func normalise(_ db: Double) -> Double {
        let span = configuration.ceilingDB - configuration.floorDB
        guard span > 0 else { return 0 }
        return min(max((db - configuration.floorDB) / span, 0), 1)
    }

    private func nextPowerOfTwo(_ value: Int) -> Int {
        var result = 256
        while result < value { result <<= 1 }
        return result
    }
}

/// Convenience used by tests and the verification tool: one-shot magnitude spectrum of a buffer.
public extension SpectrumProcessor {
    /// Runs a single buffer through the processor by way of a temporary feed, returning the
    /// settled band magnitudes in dBFS.
    static func analyseOnce(
        samples: [Float],
        sampleRate: Double,
        configuration: Configuration = Configuration()
    ) -> (centers: [Double], magnitudesDB: [Float]) {
        var config = configuration
        config.fftSize = min(config.fftSize, max(256, samples.count))
        // Remove the ballistics so a single pass lands exactly on the measured value.
        config.attackTime = 1e-5
        config.releaseTime = 1e-5

        let processor = SpectrumProcessor(configuration: config, sampleRate: sampleRate)
        let feed = AnalyzerFeed(window: processor.fftWindowSize, hop: processor.fftWindowSize)
        samples.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            feed.write(base, count: pointer.count)
        }
        processor.process(feed: feed, deltaTime: 1.0)
        return (processor.centerFrequencies, processor.magnitudesDB)
    }
}
