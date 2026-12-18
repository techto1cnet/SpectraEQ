import Foundation
import SpectraEQAtomics

/// Carries stereo audio between two devices that run on different clocks and sample rates.
///
/// One thread calls `write`, another calls `mix`; neither locks nor allocates. Samples are
/// converted with a windowed-sinc interpolator, and the conversion ratio is nudged by a fraction
/// of a percent to hold the buffer near its target fill, which absorbs clock drift.
public final class ResamplingRing: @unchecked Sendable {
    private static let taps = 32
    private static let phases = 256

    private let capacity: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>
    private let table: UnsafeMutablePointer<Float>
    private let written: UnsafeMutablePointer<seq_counter>
    private let consumed: UnsafeMutablePointer<seq_counter>

    private let ratio: Double
    private let targetFill: Double

    // Consumer-only state.
    private var fraction = 0.0
    private var smoothedFill: Double
    private var isPrimed = false
    public private(set) var underruns = 0
    // Producer-only state.
    public private(set) var overruns = 0

    /// - Parameter latencyFrames: input frames to keep buffered; must cover both devices' blocks.
    public init(inputRate: Double, outputRate: Double, latencyFrames: Int) {
        precondition(inputRate > 0 && outputRate > 0)
        ratio = inputRate / outputRate
        let target = max(latencyFrames, Self.taps * 2)
        targetFill = Double(target)
        smoothedFill = targetFill
        var size = 1_024
        while size < target * 8 { size <<= 1 }
        capacity = size
        mask = size - 1

        storage = .allocate(capacity: size * 2)
        storage.initialize(repeating: 0, count: size * 2)
        written = .allocate(capacity: 1)
        written.initialize(to: seq_counter())
        consumed = .allocate(capacity: 1)
        consumed.initialize(to: seq_counter())

        // Cut off below the lower of the two Nyquist limits so down-conversion does not alias.
        let cutoff = min(1, outputRate / inputRate) * 0.94
        let taps = Self.taps
        table = .allocate(capacity: (Self.phases + 1) * taps)
        table.initialize(repeating: 0, count: (Self.phases + 1) * taps)
        for phase in 0...Self.phases {
            let centre = Double(taps / 2 - 1) + Double(phase) / Double(Self.phases)
            var sum = 0.0
            var row = [Double](repeating: 0, count: taps)
            for tap in 0..<taps {
                let x = Double(tap) - centre
                let sinc = abs(x) < 1e-9 ? cutoff : sin(.pi * cutoff * x) / (.pi * x)
                let position = x / Double(taps / 2)
                let window = abs(position) >= 1
                    ? 0 : 0.42 + 0.5 * cos(.pi * position) + 0.08 * cos(2 * .pi * position)
                row[tap] = sinc * window
                sum += row[tap]
            }
            for tap in 0..<taps { table[phase * taps + tap] = Float(row[tap] / sum) }
        }
    }

    deinit {
        storage.deallocate()
        table.deallocate()
        written.deallocate()
        consumed.deallocate()
    }

    /// Producer thread. Mono is duplicated; channels beyond the first two are ignored.
    public func write(interleaved source: UnsafePointer<Float>, frames: Int, channels: Int) {
        guard frames > 0, channels > 0 else { return }
        let start = Int(seq_counter_load(written))
        let free = capacity - (start - Int(seq_counter_load(consumed)))
        guard frames <= free else {
            overruns += 1
            return
        }
        let right = channels > 1 ? 1 : 0
        for frame in 0..<frames {
            let slot = ((start + frame) & mask) * 2
            storage[slot] = source[frame * channels]
            storage[slot + 1] = source[frame * channels + right]
        }
        seq_counter_store(written, Int64(start + frames))
    }

    /// Consumer thread. Adds `frames` converted frames onto two planes (`right` may be nil).
    public func mix(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        let end = Int(seq_counter_load(written))
        var base = Int(seq_counter_load(consumed))
        var fill = end - base

        if !isPrimed {
            guard Double(fill) >= targetFill + Double(Self.taps) else { return }
            isPrimed = true
            smoothedFill = targetFill
        }
        // A long stall on this side leaves a backlog; skip it rather than play it late forever.
        if Double(fill) > targetFill * 4 {
            base = end - Int(targetFill)
            fill = end - base
            smoothedFill = targetFill
        }

        smoothedFill += (Double(fill) - smoothedFill) * 0.02
        let error = (smoothedFill - targetFill) / targetFill
        let step = ratio * (1 + min(max(error * 0.005, -0.005), 0.005))

        let needed = Int(fraction + step * Double(frames)) + Self.taps + 1
        guard fill >= needed else {
            underruns += 1
            isPrimed = false
            return
        }

        let taps = Self.taps
        for frame in 0..<frames {
            let scaled = fraction * Double(Self.phases)
            let phase = min(Int(scaled), Self.phases - 1)
            let blend = Float(scaled - Double(phase))
            let a = table + phase * taps
            let b = a + taps
            var l: Float = 0
            var r: Float = 0
            for tap in 0..<taps {
                let weight = a[tap] + (b[tap] - a[tap]) * blend
                let slot = ((base + tap) & mask) * 2
                l += storage[slot] * weight
                r += storage[slot + 1] * weight
            }
            if let right {
                left[frame] += l
                right[frame] += r
            } else {
                left[frame] += (l + r) * 0.5
            }
            fraction += step
            let whole = Int(fraction)
            base += whole
            fraction -= Double(whole)
        }
        seq_counter_store(consumed, Int64(base))
    }
}
