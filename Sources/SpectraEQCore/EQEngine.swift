import Foundation

/// The complete parameter set the audio thread needs.
public struct EQParameters: Equatable, Sendable {
    /// Always exactly `EQEngine.bandCount` entries.
    public var bands: [EQBand]
    /// Profile preamp, applied ahead of the filters to leave headroom for boosts.
    public var preampDB: Double
    /// The most gain a preamp may add. Imported files and old settings are held to it too.
    public static let maxPreampDB: Double = 12
    /// User-facing output boost, applied after the filters.
    public var outputBoostDB: Double
    /// When true the signal is passed through untouched (still metered).
    public var isBypassed: Bool
    /// Soft-knee peak limiter on the output stage.
    public var limiterEnabled: Bool
    /// Stereo balance: -1 is left only, 0 is centered, +1 is right only. Attenuates the quieter
    /// channel linearly; the louder channel stays at its own level. Has no effect below two channels.
    public var balance: Double

    public init(
        bands: [EQBand] = EQBand.defaultBands(),
        preampDB: Double = 0,
        outputBoostDB: Double = 0,
        isBypassed: Bool = false,
        limiterEnabled: Bool = true,
        balance: Double = 0
    ) {
        self.bands = EQParameters.normalised(bands)
        self.preampDB = min(preampDB, EQParameters.maxPreampDB)
        self.outputBoostDB = outputBoostDB
        self.isBypassed = isBypassed
        self.limiterEnabled = limiterEnabled
        self.balance = min(max(balance, -1), 1)
    }

    /// Pads or truncates to the fixed band count so the audio thread can rely on the size.
    public static func normalised(_ bands: [EQBand]) -> [EQBand] {
        var result = bands
        if result.count > EQEngine.bandCount {
            result = Array(result.prefix(EQEngine.bandCount))
        }
        while result.count < EQEngine.bandCount {
            let index = result.count
            let freq = index < EQBand.defaultFrequencies.count
                ? EQBand.defaultFrequencies[index] : 1000
            result.append(EQBand(isEnabled: false, type: .peak, frequency: freq, gainDB: 0, q: 1.41))
        }
        return result
    }

    /// Total gain in decibels applied outside of the filters.
    public var staticGainDB: Double { preampDB + outputBoostDB }
}

/// Level metering snapshot produced by the audio thread.
public struct LevelSnapshot: Equatable, Sendable {
    public var inputPeak: Float = 0
    public var outputPeak: Float = 0
    public var limiterReductionDB: Float = 0
    public init() {}

    /// The loudest peaks and deepest limiting of two snapshots.
    func holdingPeaks(of other: LevelSnapshot) -> LevelSnapshot {
        var result = self
        result.inputPeak = max(inputPeak, other.inputPeak)
        result.outputPeak = max(outputPeak, other.outputPeak)
        result.limiterReductionDB = min(limiterReductionDB, other.limiterReductionDB)
        return result
    }
}

/// Real-time parametric equaliser: ten bands, preamp, output boost and a safety limiter.
///
/// Thread model
/// ------------
/// * `update(_:)` is called from the UI and posts into a `RealtimeMailbox`.
/// * `process(...)` runs on the Core Audio IO thread and never allocates, locks or blocks.
///
/// Continuous parameters (frequency, gain, Q) are exponentially smoothed and the coefficients are
/// redesigned once per 32-sample sub-block, so every intermediate filter is a valid, stable design
/// rather than an interpolation between two coefficient sets.
///
/// Discrete changes (filter type, enabling a non-gain filter shape) are applied on a second filter
/// chain which is then crossfaded in linearly over `crossfadeSeconds`, which keeps type switches
/// free of clicks.
public final class EQEngine: @unchecked Sendable {
    public static let bandCount = 10

    /// Coefficients are redesigned every this many frames while parameters are moving.
    private static let subBlock = 32
    private static let smoothingTimeConstant = 0.015 // seconds
    private static let crossfadeSeconds = 0.020

    // MARK: Configuration

    public private(set) var sampleRate: Double = 48_000
    public private(set) var channelCount: Int = 2
    public private(set) var maxFrames: Int = 4096

    // MARK: Parameter plumbing

    private let mailbox = RealtimeMailbox<EQParameters>()
    /// Last value handed to the audio thread; also what `currentParameters` reports.
    private var liveParameters = EQParameters()

    // MARK: Analyser feeds

    public let preFeed: AnalyzerFeed
    public let postFeed: AnalyzerFeed

    // MARK: Runtime state

    /// One smoothing set per band.
    private struct BandRuntime {
        var type: FilterType = .peak
        var isActive: Bool = false
        var logFrequency = Smoothed(log(1000.0))
        var gainDB = Smoothed(0)
        var logQ = Smoothed(log(1.41))
        var coefficients: BiquadCoefficients = .identity
        var needsRedesign = true
    }

    /// Two chains so discrete changes can be crossfaded.
    private struct Chain {
        var bands: [BandRuntime]
        /// `states[band * channelCount + channel]`
        var states: [BiquadState]
    }

    private var chainA: Chain
    private var chainB: Chain
    /// 0 = A fully active, 1 = B fully active.
    private var crossfade: Double = 0
    private var crossfadeTarget: Double = 0
    private var crossfadeStep: Double = 1
    private var activeIsA = true

    private var gain = Smoothed(1.0)
    private var bypassMix = Smoothed(0.0) // 0 = processed, 1 = dry
    /// Per-channel multiplier derived from `EQParameters.balance`; only channels 0 and 1 use these.
    private var balanceLeft = Smoothed(1.0)
    private var balanceRight = Smoothed(1.0)
    private var limiterEnabled = true
    private var limiterEnvelope: Double = 1.0

    // Scratch storage (allocated once in `prepare`).
    private var dryScratch: UnsafeMutablePointer<Float>
    private var monoScratch: UnsafeMutablePointer<Float>
    private var altScratch: UnsafeMutablePointer<Float>
    private var scratchCapacity: Int

    private let levelMailbox = RealtimeMailbox<LevelSnapshot>()

    // MARK: Init

    /// - Parameters:
    ///   - analyzerWindow: how many samples the analyser feeds retain. It must be at least as long
    ///     as the largest FFT the UI offers.
    ///   - analyzerHop: how many new samples trigger a publish; this sets the display refresh rate.
    public init(analyzerWindow: Int = 8192, analyzerHop: Int = 1024) {
        preFeed = AnalyzerFeed(window: analyzerWindow, hop: analyzerHop)
        postFeed = AnalyzerFeed(window: analyzerWindow, hop: analyzerHop)

        let emptyBands = [BandRuntime](repeating: BandRuntime(), count: EQEngine.bandCount)
        chainA = Chain(bands: emptyBands, states: [BiquadState](repeating: BiquadState(), count: EQEngine.bandCount * 2))
        chainB = chainA

        scratchCapacity = 4096 * 2
        dryScratch = UnsafeMutablePointer<Float>.allocate(capacity: scratchCapacity)
        dryScratch.initialize(repeating: 0, count: scratchCapacity)
        altScratch = UnsafeMutablePointer<Float>.allocate(capacity: scratchCapacity)
        altScratch.initialize(repeating: 0, count: scratchCapacity)
        monoScratch = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
        monoScratch.initialize(repeating: 0, count: 4096)

        applyImmediately(EQParameters())
    }

    deinit {
        dryScratch.deinitialize(count: scratchCapacity); dryScratch.deallocate()
        altScratch.deinitialize(count: scratchCapacity); altScratch.deallocate()
        monoScratch.deinitialize(count: maxFramesAllocated); monoScratch.deallocate()
    }

    private var maxFramesAllocated = 4096

    // MARK: Lifecycle

    /// Reallocates scratch space and resets filter state. Must not be called while `process` runs.
    public func prepare(sampleRate: Double, channelCount: Int, maxFrames: Int) {
        self.sampleRate = max(8_000, sampleRate)
        self.channelCount = max(1, channelCount)
        self.maxFrames = max(32, maxFrames)

        let needed = self.maxFrames * self.channelCount
        if needed > scratchCapacity {
            dryScratch.deinitialize(count: scratchCapacity); dryScratch.deallocate()
            altScratch.deinitialize(count: scratchCapacity); altScratch.deallocate()
            scratchCapacity = needed
            dryScratch = UnsafeMutablePointer<Float>.allocate(capacity: scratchCapacity)
            dryScratch.initialize(repeating: 0, count: scratchCapacity)
            altScratch = UnsafeMutablePointer<Float>.allocate(capacity: scratchCapacity)
            altScratch.initialize(repeating: 0, count: scratchCapacity)
        }
        if self.maxFrames > maxFramesAllocated {
            monoScratch.deinitialize(count: maxFramesAllocated); monoScratch.deallocate()
            maxFramesAllocated = self.maxFrames
            monoScratch = UnsafeMutablePointer<Float>.allocate(capacity: maxFramesAllocated)
            monoScratch.initialize(repeating: 0, count: maxFramesAllocated)
        }

        let stateCount = EQEngine.bandCount * self.channelCount
        chainA.states = [BiquadState](repeating: BiquadState(), count: stateCount)
        chainB.states = [BiquadState](repeating: BiquadState(), count: stateCount)

        let rate = Smoothed.coefficient(
            timeConstant: EQEngine.smoothingTimeConstant,
            updateRate: self.sampleRate / Double(EQEngine.subBlock)
        )
        for index in chainA.bands.indices {
            chainA.bands[index].logFrequency.alpha = rate
            chainA.bands[index].gainDB.alpha = rate
            chainA.bands[index].logQ.alpha = rate
            chainA.bands[index].needsRedesign = true
            chainB.bands[index].logFrequency.alpha = rate
            chainB.bands[index].gainDB.alpha = rate
            chainB.bands[index].logQ.alpha = rate
            chainB.bands[index].needsRedesign = true
        }
        gain.alpha = Smoothed.coefficient(timeConstant: 0.030, updateRate: self.sampleRate / Double(EQEngine.subBlock))
        bypassMix.alpha = Smoothed.coefficient(timeConstant: 0.015, updateRate: self.sampleRate / Double(EQEngine.subBlock))
        balanceLeft.alpha = gain.alpha
        balanceRight.alpha = gain.alpha
        crossfadeStep = Double(EQEngine.subBlock) / (EQEngine.crossfadeSeconds * self.sampleRate)

        applyImmediately(liveParameters)
        reset()
    }

    /// Clears filter memory without touching parameters.
    public func reset() {
        for index in chainA.states.indices { chainA.states[index].reset() }
        for index in chainB.states.indices { chainB.states[index].reset() }
        limiterEnvelope = 1.0
        _ = levelMailbox.take()
        preFeed.clear()
        postFeed.clear()
    }

    // MARK: Parameter updates

    /// UI-thread entry point.
    public func update(_ parameters: EQParameters) {
        mailbox.post(parameters)
    }

    /// Applies parameters synchronously, snapping all smoothers. Use only when audio is stopped.
    public func applyImmediately(_ parameters: EQParameters) {
        liveParameters = parameters
        configure(chain: &chainA, with: parameters, snap: true)
        configure(chain: &chainB, with: parameters, snap: true)
        activeIsA = true
        crossfade = 0
        crossfadeTarget = 0
        gain.snap(to: pow(10.0, parameters.staticGainDB / 20.0))
        bypassMix.snap(to: parameters.isBypassed ? 1.0 : 0.0)
        let balanceGains = EQEngine.balanceGains(parameters.balance)
        balanceLeft.snap(to: balanceGains.left)
        balanceRight.snap(to: balanceGains.right)
        limiterEnabled = parameters.limiterEnabled
    }

    /// Per-channel multipliers for a balance value: the channel the balance leans away from is
    /// attenuated linearly to silence at the extreme, while the other stays at unity.
    private static func balanceGains(_ balance: Double) -> (left: Double, right: Double) {
        let clamped = min(max(balance, -1), 1)
        return (left: clamped <= 0 ? 1 : 1 - clamped, right: clamped >= 0 ? 1 : 1 + clamped)
    }

    public var currentParameters: EQParameters { liveParameters }

    /// Most recent metering snapshot, consumed by the UI.
    public func takeLevels() -> LevelSnapshot? { levelMailbox.take() }

    /// Writes `parameters` into `chain`, optionally snapping the smoothers to their targets.
    private func configure(chain: inout Chain, with parameters: EQParameters, snap: Bool) {
        for index in 0..<EQEngine.bandCount {
            let band = parameters.bands[index]
            let effectiveGain = band.type.usesGain ? (band.isEnabled ? band.gainDB : 0) : band.gainDB
            // Gain-shaped filters are neutral at 0 dB, so enabling/disabling them is a gain ramp.
            let active = band.type.usesGain ? true : band.isEnabled

            chain.bands[index].type = band.type
            chain.bands[index].isActive = active
            chain.bands[index].logFrequency.target = log(BiquadDesign.clampFrequency(band.frequency, sampleRate: sampleRate))
            chain.bands[index].gainDB.target = BiquadDesign.clampGain(effectiveGain)
            chain.bands[index].logQ.target = log(BiquadDesign.clampQ(band.q))
            chain.bands[index].needsRedesign = true

            if snap {
                chain.bands[index].logFrequency.snap(to: chain.bands[index].logFrequency.target)
                chain.bands[index].gainDB.snap(to: chain.bands[index].gainDB.target)
                chain.bands[index].logQ.snap(to: chain.bands[index].logQ.target)
            }
        }
        redesign(chain: &chain)
    }

    private func redesign(chain: inout Chain) {
        for index in chain.bands.indices {
            guard chain.bands[index].isActive else {
                chain.bands[index].coefficients = .identity
                continue
            }
            chain.bands[index].coefficients = BiquadDesign.coefficients(
                type: chain.bands[index].type,
                frequency: exp(chain.bands[index].logFrequency.current),
                gainDB: chain.bands[index].gainDB.current,
                q: exp(chain.bands[index].logQ.current),
                sampleRate: sampleRate
            )
        }
    }

    /// Pulls a pending parameter update, deciding between smooth retarget and crossfade.
    private func pollParameters() {
        guard let parameters = mailbox.take() else { return }

        let needsCrossfade = parameterChangeRequiresCrossfade(from: liveParameters, to: parameters)
        liveParameters = parameters

        gain.target = pow(10.0, parameters.staticGainDB / 20.0)
        bypassMix.target = parameters.isBypassed ? 1.0 : 0.0
        let balanceGains = EQEngine.balanceGains(parameters.balance)
        balanceLeft.target = balanceGains.left
        balanceRight.target = balanceGains.right
        limiterEnabled = parameters.limiterEnabled

        if needsCrossfade && crossfade == crossfadeTarget {
            // Configure the idle chain, reset its memory, then fade over to it.
            if activeIsA {
                configure(chain: &chainB, with: parameters, snap: true)
                for index in chainB.states.indices { chainB.states[index].reset() }
                crossfadeTarget = 1
            } else {
                configure(chain: &chainA, with: parameters, snap: true)
                for index in chainA.states.indices { chainA.states[index].reset() }
                crossfadeTarget = 0
            }
        } else {
            // Retarget both chains; the inactive one tracks so it is ready for a future fade.
            configure(chain: &chainA, with: parameters, snap: !activeIsA && crossfade == crossfadeTarget)
            configure(chain: &chainB, with: parameters, snap: activeIsA && crossfade == crossfadeTarget)
        }
    }

    private func parameterChangeRequiresCrossfade(from old: EQParameters, to new: EQParameters) -> Bool {
        for index in 0..<EQEngine.bandCount {
            let a = old.bands[index], b = new.bands[index]
            if a.type != b.type { return true }
            // Toggling a shape that cannot be neutralised by gain needs a fade.
            if a.isEnabled != b.isEnabled && !b.type.usesGain { return true }
        }
        return false
    }

    // MARK: Processing

    /// Processes a channel-major planar block in place.
    ///
    /// Layout: `buffer[channel * frames + frame]`.
    ///
    /// - Parameters:
    ///   - buffer: interleaved-by-channel-plane audio, modified in place.
    ///   - frames: frames per channel.
    ///   - channels: must match the value passed to `prepare`.
    public func process(planar buffer: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        guard frames > 0, channels > 0 else { return }
        guard frames <= maxFrames, channels == channelCount else {
            // Configuration drifted; fail safe by leaving the audio untouched.
            return
        }

        pollParameters()

        let total = frames * channels

        // Keep a dry copy for bypass crossfading and input metering.
        dryScratch.update(from: buffer, count: total)

        var inputPeak: Float = 0
        for index in 0..<total { inputPeak = max(inputPeak, abs(dryScratch[index])) }

        // Feed the pre-EQ analyser with a mono sum of the untouched input.
        monoSum(from: dryScratch, frames: frames, channels: channels, into: monoScratch)
        preFeed.write(monoScratch, count: frames)

        // ---- Filtering -------------------------------------------------------------------
        let fading = crossfade != crossfadeTarget
        if fading {
            altScratch.update(from: buffer, count: total)
            runChain(&chainA, buffer: buffer, frames: frames, channels: channels)
            runChain(&chainB, buffer: altScratch, frames: frames, channels: channels)
            mixCrossfade(primary: buffer, secondary: altScratch, frames: frames, channels: channels)
        } else {
            if activeIsA {
                runChain(&chainA, buffer: buffer, frames: frames, channels: channels)
            } else {
                runChain(&chainB, buffer: buffer, frames: frames, channels: channels)
            }
        }

        // ---- Output stage ----------------------------------------------------------------
        applyGainBypassAndLimiter(buffer: buffer, frames: frames, channels: channels)

        var outputPeak: Float = 0
        for index in 0..<total { outputPeak = max(outputPeak, abs(buffer[index])) }

        monoSum(from: buffer, frames: frames, channels: channels, into: monoScratch)
        postFeed.write(monoScratch, count: frames)

        var levels = LevelSnapshot()
        levels.inputPeak = inputPeak
        levels.outputPeak = outputPeak
        levels.limiterReductionDB = Float(20.0 * log10(max(limiterEnvelope, 1e-6)))
        // Blocks arrive faster than the screen reads them, so hold the peaks until it does.
        levelMailbox.tryPost(levels) { $1.holdingPeaks(of: $0) }
    }

    private func monoSum(
        from source: UnsafePointer<Float>,
        frames: Int,
        channels: Int,
        into destination: UnsafeMutablePointer<Float>
    ) {
        let scale = 1.0 / Float(channels)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels { sum += source[channel * frames + frame] }
            destination[frame] = sum * scale
        }
    }

    /// Runs one filter chain over the block, redesigning coefficients every sub-block.
    private func runChain(
        _ chain: inout Chain,
        buffer: UnsafeMutablePointer<Float>,
        frames: Int,
        channels: Int
    ) {
        var offset = 0
        while offset < frames {
            let count = min(EQEngine.subBlock, frames - offset)

            // Advance smoothers and redesign only the bands that actually moved.
            for index in chain.bands.indices {
                guard chain.bands[index].isActive else {
                    chain.bands[index].coefficients = .identity
                    continue
                }
                let settled = chain.bands[index].logFrequency.isSettled
                    && chain.bands[index].gainDB.isSettled
                    && chain.bands[index].logQ.isSettled
                if settled && !chain.bands[index].needsRedesign { continue }

                let f = exp(chain.bands[index].logFrequency.step())
                let g = chain.bands[index].gainDB.step()
                let q = exp(chain.bands[index].logQ.step())
                chain.bands[index].coefficients = BiquadDesign.coefficients(
                    type: chain.bands[index].type,
                    frequency: f,
                    gainDB: g,
                    q: q,
                    sampleRate: sampleRate
                )
                chain.bands[index].needsRedesign = !(
                    chain.bands[index].logFrequency.isSettled
                        && chain.bands[index].gainDB.isSettled
                        && chain.bands[index].logQ.isSettled
                )
            }

            for channel in 0..<channels {
                let plane = buffer + channel * frames + offset
                for band in 0..<EQEngine.bandCount {
                    guard chain.bands[band].isActive else { continue }
                    let coefficients = chain.bands[band].coefficients
                    if coefficients == .identity { continue }
                    let stateIndex = band * channels + channel
                    var state = chain.states[stateIndex]
                    for frame in 0..<count {
                        plane[frame] = Float(state.process(Double(plane[frame]), coefficients))
                    }
                    state.flushDenormals()
                    chain.states[stateIndex] = state
                }
            }

            offset += count
        }
    }

    private func mixCrossfade(
        primary: UnsafeMutablePointer<Float>,
        secondary: UnsafePointer<Float>,
        frames: Int,
        channels: Int
    ) {
        var offset = 0
        while offset < frames {
            let count = min(EQEngine.subBlock, frames - offset)
            if crossfadeTarget > crossfade {
                crossfade = min(crossfadeTarget, crossfade + crossfadeStep)
            } else if crossfadeTarget < crossfade {
                crossfade = max(crossfadeTarget, crossfade - crossfadeStep)
            }
            // Both chains carry the same signal, so a linear fade holds the level steady. An
            // equal-power fade would swell by 3 dB halfway through.
            let wB = Float(crossfade)
            let wA = 1 - wB
            for channel in 0..<channels {
                let a = primary + channel * frames + offset
                let b = secondary + channel * frames + offset
                for frame in 0..<count {
                    a[frame] = a[frame] * wA + b[frame] * wB
                }
            }
            offset += count
        }
        if crossfade == crossfadeTarget {
            activeIsA = crossfadeTarget == 0
        }
    }

    private func applyGainBypassAndLimiter(
        buffer: UnsafeMutablePointer<Float>,
        frames: Int,
        channels: Int
    ) {
        // -1 dBFS soft knee; above this the curve compresses asymptotically toward full scale.
        let threshold = 0.8912509381337456
        let releaseCoefficient = exp(-1.0 / (0.050 * sampleRate / Double(EQEngine.subBlock)))

        var offset = 0
        while offset < frames {
            let count = min(EQEngine.subBlock, frames - offset)
            let g = Float(gain.step())
            let dry = Float(bypassMix.step())
            let wet = 1 - dry
            // Balance only means something with a left and a right channel; anything beyond that
            // (or a mono stream) passes through at the plain output gain.
            let left = Float(balanceLeft.step())
            let right = Float(balanceRight.step())

            for channel in 0..<channels {
                let channelGain: Float
                if channels >= 2 && channel == 0 { channelGain = g * left }
                else if channels >= 2 && channel == 1 { channelGain = g * right }
                else { channelGain = g }
                let out = buffer + channel * frames + offset
                let dryPlane = dryScratch + channel * frames + offset
                for frame in 0..<count {
                    out[frame] = out[frame] * channelGain * wet + dryPlane[frame] * dry
                }
            }

            // Full bypass must leave the signal exactly as it came in.
            if limiterEnabled && dry < 1 {
                var blockPeak: Double = 0
                for channel in 0..<channels {
                    let out = buffer + channel * frames + offset
                    for frame in 0..<count { blockPeak = max(blockPeak, Double(abs(out[frame]))) }
                }
                var targetEnvelope = 1.0
                if blockPeak > threshold {
                    // Map the overshoot through a tanh knee and derive the required gain.
                    let over = (blockPeak - threshold) / (1.0 - threshold)
                    let shaped = threshold + (1.0 - threshold) * tanh(over)
                    targetEnvelope = shaped / blockPeak
                }
                if targetEnvelope < limiterEnvelope {
                    limiterEnvelope = targetEnvelope // instant attack
                } else {
                    limiterEnvelope = targetEnvelope + (limiterEnvelope - targetEnvelope) * releaseCoefficient
                    limiterEnvelope = min(1.0, limiterEnvelope)
                }
                let envelope = Float(limiterEnvelope)
                for channel in 0..<channels {
                    let out = buffer + channel * frames + offset
                    for frame in 0..<count {
                        var value = out[frame] * envelope
                        // Final hard safety clamp; the knee should make this a no-op.
                        if value > 1.0 { value = 1.0 } else if value < -1.0 { value = -1.0 }
                        out[frame] = value
                    }
                }
            } else {
                limiterEnvelope = 1.0
            }

            offset += count
        }
    }
}

// MARK: - Offline / analysis helpers

public extension EQEngine {
    /// Combined magnitude response of a parameter set, in decibels, including preamp and boost.
    ///
    /// Pure function — safe to call from the UI thread. To evaluate many frequencies, use
    /// `responseFunction(for:sampleRate:)`, which designs the filters only once.
    static func magnitudeDB(
        of parameters: EQParameters,
        at frequency: Double,
        sampleRate: Double,
        includeStaticGain: Bool = true
    ) -> Double {
        guard !parameters.isBypassed else { return 0 }
        let staticGain = includeStaticGain ? parameters.staticGainDB : 0
        return staticGain + responseFunction(for: parameters.bands, sampleRate: sampleRate)(frequency)
    }

    /// Designs the enabled bands once and returns their combined response in dB at a frequency.
    static func responseFunction(for bands: [EQBand], sampleRate: Double) -> (Double) -> Double {
        let designs = bands.filter(\.isEnabled).map { coefficients(for: $0, sampleRate: sampleRate) }
        return { frequency in
            designs.reduce(0) { $0 + $1.magnitudeDB(at: frequency, sampleRate: sampleRate) }
        }
    }

    private static func coefficients(for band: EQBand, sampleRate: Double) -> BiquadCoefficients {
        BiquadDesign.coefficients(
            type: band.type,
            frequency: band.frequency,
            gainDB: band.type.usesGain ? band.gainDB : 0,
            q: band.q,
            sampleRate: sampleRate
        )
    }

    /// Magnitude response of a single band in decibels.
    static func magnitudeDB(
        ofBand band: EQBand,
        at frequency: Double,
        sampleRate: Double
    ) -> Double {
        responseFunction(for: [band], sampleRate: sampleRate)(frequency)
    }

    /// Suggests a preamp that keeps the composite curve at or below 0 dB.
    static func suggestedPreampDB(for bands: [EQBand], sampleRate: Double = 48_000) -> Double {
        let response = responseFunction(for: EQParameters.normalised(bands), sampleRate: sampleRate)
        var peak = 0.0
        // 1/24-octave scan across the audible band.
        let steps = 24 * 10
        for index in 0...steps {
            let t = Double(index) / Double(steps)
            let frequency = 20.0 * pow(1000.0, t)
            let value = response(min(frequency, sampleRate * 0.49))
            peak = max(peak, value)
        }
        return peak > 0 ? -peak : 0
    }
}
