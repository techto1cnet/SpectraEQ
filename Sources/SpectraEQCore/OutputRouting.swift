import Foundation

/// Decides which output device the engine should render to. Pure, so it can be tested without
/// Bluetooth hardware.
public enum OutputRouting {
    public struct Candidate: Equatable, Sendable {
        public var uid: String
        public var isBluetooth: Bool
        public init(uid: String, isBluetooth: Bool) {
            self.uid = uid
            self.isBluetooth = isBluetooth
        }
    }

    /// - A Bluetooth system default wins over a pinned device when `autoBluetooth` is on, so
    ///   connecting headphones moves the sound and disconnecting them moves it back.
    /// - A pinned device that is missing falls back to the system default until it returns.
    public static func target(
        followDefault: Bool,
        pinnedUID: String?,
        autoBluetooth: Bool,
        defaultUID: String?,
        devices: [Candidate]
    ) -> String? {
        let systemDefault = devices.first { $0.uid == defaultUID }
        if followDefault { return systemDefault?.uid ?? devices.first?.uid }
        if autoBluetooth, let systemDefault, systemDefault.isBluetooth { return systemDefault.uid }
        if let pinnedUID, devices.contains(where: { $0.uid == pinnedUID }) { return pinnedUID }
        return systemDefault?.uid ?? devices.first?.uid
    }
}
