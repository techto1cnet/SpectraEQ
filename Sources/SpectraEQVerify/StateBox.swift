import Foundation
import SpectraEQAudio

/// Thread-safe one-shot holder for the engine state reported from the main queue.
final class StateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: EngineState?

    /// Records the first terminal state seen. Returns true when this call set it.
    @discardableResult
    func store(_ state: EngineState) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard stored == nil else { return false }
        stored = state
        return true
    }

    var value: EngineState? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
