import Foundation
import os

/// A non-blocking mailbox used to hand values from the UI thread to the audio thread.
///
/// The audio thread only ever uses `os_unfair_lock_trylock`, so it can never be blocked or
/// priority-inverted by the writer. If the writer happens to hold the lock, the audio thread
/// simply keeps the value it already has and picks the update up on the next block.
public final class RealtimeMailbox<Value>: @unchecked Sendable {
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var pending: Value?

    public init() {
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    /// Called from a non-realtime thread. Blocks only against other writers / a reader.
    public func post(_ value: Value) {
        os_unfair_lock_lock(lock)
        pending = value
        os_unfair_lock_unlock(lock)
    }

    /// Audio-thread send. Drops the value rather than waiting if the lock is busy.
    /// `merge` folds it into a value the reader has not collected yet.
    public func tryPost(_ value: Value, merge: (_ unread: Value, _ new: Value) -> Value) {
        guard os_unfair_lock_trylock(lock) else { return }
        pending = pending.map { merge($0, value) } ?? value
        os_unfair_lock_unlock(lock)
    }

    /// Called from the audio thread. Returns `nil` if there is nothing new or the lock was busy.
    public func take() -> Value? {
        guard os_unfair_lock_trylock(lock) else { return nil }
        defer { os_unfair_lock_unlock(lock) }
        let value = pending
        pending = nil
        return value
    }
}

/// A one-pole exponential smoother for continuous parameters.
///
/// Used so that dragging a band in the UI never steps a coefficient discontinuously.
public struct Smoothed {
    public var current: Double
    public var target: Double
    /// Per-update smoothing coefficient in `(0, 1]`; 1 means "jump immediately".
    public var alpha: Double

    public init(_ value: Double, alpha: Double = 0.2) {
        current = value
        target = value
        self.alpha = alpha
    }

    public var isSettled: Bool { abs(target - current) < 1e-9 }

    public mutating func snap(to value: Double) {
        current = value
        target = value
    }

    /// Advances one step and returns the new value.
    @inlinable
    public mutating func step() -> Double {
        let delta = target - current
        if abs(delta) < 1e-9 {
            current = target
        } else {
            current += delta * alpha
        }
        return current
    }

    /// Computes the per-update coefficient for a given time constant.
    /// - Parameters:
    ///   - timeConstant: seconds to reach ~63 % of the way to the target.
    ///   - updateRate: how many times per second `step()` is called.
    public static func coefficient(timeConstant: Double, updateRate: Double) -> Double {
        guard timeConstant > 0, updateRate > 0 else { return 1.0 }
        return 1.0 - exp(-1.0 / (timeConstant * updateRate))
    }
}

/// Single-producer / single-consumer buffer that always exposes the most recent `window` samples.
///
/// The producer (audio thread) accumulates into a staging block and publishes whole windows with a
/// try-lock. The consumer (display timer / UI) copies the published window out. Dropping a publish
/// under contention is harmless for a visualiser and keeps the audio thread wait-free.
public final class AnalyzerFeed: @unchecked Sendable {
    /// Number of samples kept, and the size of the block handed to the consumer.
    public let window: Int
    /// How many new samples trigger the next publish. Smaller means a smoother display.
    public let hop: Int

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let staging: UnsafeMutablePointer<Float>
    private let published: UnsafeMutablePointer<Float>
    /// Samples accumulated so far, saturating at `window`.
    private var stagingFill: Int = 0
    private var sinceLastPublish: Int = 0
    private var hasPublished = false
    /// Incremented on every successful publish so the consumer can tell "new" from "stale".
    private var generation: UInt64 = 0

    public init(window: Int = 8192, hop: Int? = nil) {
        precondition(window > 0 && window % 2 == 0, "window must be positive and even")
        self.window = window
        self.hop = max(1, min(hop ?? window / 8, window))
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        staging = UnsafeMutablePointer<Float>.allocate(capacity: window)
        staging.initialize(repeating: 0, count: window)
        published = UnsafeMutablePointer<Float>.allocate(capacity: window)
        published.initialize(repeating: 0, count: window)
    }

    deinit {
        staging.deinitialize(count: window); staging.deallocate()
        published.deinitialize(count: window); published.deallocate()
        lock.deinitialize(count: 1); lock.deallocate()
    }

    /// Audio-thread entry point. `samples` is a mono-summed block of any length.
    ///
    /// Staging behaves as a sliding window holding the most recent `window` samples; a publish
    /// happens every `hop` samples once the window is full.
    public func write(_ samples: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }

        if count >= window {
            // The block alone is longer than the window: keep only its tail.
            staging.update(from: samples + (count - window), count: window)
            stagingFill = window
        } else {
            let free = window - stagingFill
            if count > free {
                // Slide out whatever no longer fits. The regions overlap, so memmove is required.
                let shift = count - free
                memmove(staging, staging + shift, (window - shift) * MemoryLayout<Float>.stride)
                stagingFill -= shift
            }
            (staging + stagingFill).update(from: samples, count: count)
            stagingFill += count
        }

        sinceLastPublish += count
        guard stagingFill == window, sinceLastPublish >= hop else { return }
        sinceLastPublish = 0

        if os_unfair_lock_trylock(lock) {
            published.update(from: staging, count: window)
            hasPublished = true
            generation &+= 1
            os_unfair_lock_unlock(lock)
        }
    }

    /// Consumer entry point. Returns the current generation, or 0 if nothing is ready yet.
    ///
    /// The window is only copied when its generation differs from `lastSeen`.
    @discardableResult
    public func read(into destination: UnsafeMutablePointer<Float>, unlessGeneration lastSeen: UInt64 = 0) -> UInt64 {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        guard hasPublished else { return 0 }
        if generation != lastSeen { destination.update(from: published, count: window) }
        return generation
    }

    public func clear() {
        os_unfair_lock_lock(lock)
        staging.update(repeating: 0, count: window)
        published.update(repeating: 0, count: window)
        stagingFill = 0
        sinceLastPublish = 0
        hasPublished = false
        generation = 0
        os_unfair_lock_unlock(lock)
    }
}
