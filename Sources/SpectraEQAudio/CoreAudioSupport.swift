import CoreAudio
import Foundation
import SpectraEQCore
import os

public let audioLog = Logger(subsystem: "com.spectraeq.app", category: "audio")

/// Error wrapper that keeps the original `OSStatus` around for logging.
public struct CoreAudioError: LocalizedError {
    public let status: OSStatus
    public let operation: String

    public init(status: OSStatus, operation: String) {
        self.status = status
        self.operation = operation
    }

    public var errorDescription: String? {
        "\(operation) failed (\(CoreAudioError.describe(status)))"
    }

    /// Renders an OSStatus as its four-character code when printable, otherwise as a number.
    public static func describe(_ status: OSStatus) -> String {
        let value = UInt32(bitPattern: status)
        let bytes = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return "'\(String(bytes: bytes, encoding: .ascii) ?? "????")' (\(status))"
        }
        return "\(status)"
    }
}

@discardableResult
public func checkStatus(_ status: OSStatus, _ operation: String) throws -> OSStatus {
    guard status == noErr else { throw CoreAudioError(status: status, operation: operation) }
    return status
}

/// Thin, type-safe wrappers over the `AudioObject` property API.
public enum AudioObjectProperty {

    public static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    public static func dataSize(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress
    ) throws -> UInt32 {
        var address = address
        var size: UInt32 = 0
        try checkStatus(
            AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size),
            "AudioObjectGetPropertyDataSize(\(fourCharacterCode(address.mSelector)))"
        )
        return size
    }

    public static func exists(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(object, &address)
    }

    public static func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(object, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    /// Reads a fixed-size value.
    public static func value<T>(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        defaultValue: T
    ) throws -> T {
        var address = address
        var size = UInt32(MemoryLayout<T>.size)
        var result = defaultValue
        try checkStatus(
            withUnsafeMutablePointer(to: &result) { pointer in
                AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
            },
            "AudioObjectGetPropertyData(\(fourCharacterCode(address.mSelector)))"
        )
        return result
    }

    /// Reads a variable-length array of trivially copyable values.
    public static func array<T>(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        of type: T.Type
    ) throws -> [T] {
        let size = try dataSize(object, address)
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }

        var address = address
        var mutableSize = size
        var buffer = [T](unsafeUninitializedCapacity: count) { _, initialised in initialised = count }
        _ = try buffer.withUnsafeMutableBufferPointer { pointer in
            try checkStatus(
                AudioObjectGetPropertyData(object, &address, 0, nil, &mutableSize, pointer.baseAddress!),
                "AudioObjectGetPropertyData(\(fourCharacterCode(address.mSelector)))"
            )
        }
        let actual = Int(mutableSize) / MemoryLayout<T>.stride
        return Array(buffer.prefix(actual))
    }

    public static func string(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress
    ) throws -> String {
        var address = address
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        try checkStatus(
            withUnsafeMutablePointer(to: &value) { pointer in
                AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
            },
            "AudioObjectGetPropertyData(\(fourCharacterCode(address.mSelector)))"
        )
        return value as String? ?? ""
    }

    public static func setValue<T>(
        _ object: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        _ value: T
    ) throws {
        var address = address
        var value = value
        try checkStatus(
            withUnsafeMutablePointer(to: &value) { pointer in
                AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), pointer)
            },
            "AudioObjectSetPropertyData(\(fourCharacterCode(address.mSelector)))"
        )
    }

    /// Reads an `AudioBufferList`-shaped property such as a stream configuration.
    ///
    /// - Returns: channel counts, one entry per stream.
    public static func streamChannelCounts(
        _ object: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) throws -> [Int] {
        let address = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        let size = try dataSize(object, address)
        guard size > 0 else { return [] }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }

        var mutableAddress = address
        var mutableSize = size
        try checkStatus(
            AudioObjectGetPropertyData(object, &mutableAddress, 0, nil, &mutableSize, raw),
            "AudioObjectGetPropertyData(stream configuration)"
        )

        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }
}

public func fourCharacterCode(_ value: UInt32) -> String {
    let bytes = [
        UInt8((value >> 24) & 0xFF),
        UInt8((value >> 16) & 0xFF),
        UInt8((value >> 8) & 0xFF),
        UInt8(value & 0xFF),
    ]
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }
    return "0x\(String(value, radix: 16))"
}

extension AudioStreamBasicDescription {
    public var isFloat: Bool { mFormatFlags & kAudioFormatFlagIsFloat != 0 }
    public var isInterleaved: Bool { mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 }

    /// Maps the description onto the app's user-facing format list.
    public var sampleFormat: SampleFormat? {
        SampleFormat.from(bitsPerChannel: Int(mBitsPerChannel), isFloat: isFloat)
    }

    public var shortDescription: String {
        let kind = isFloat ? "float" : "int"
        let layout = isInterleaved ? "interleaved" : "planar"
        return String(
            format: "%.0f Hz, %u ch, %u-bit %@ %@",
            mSampleRate, mChannelsPerFrame, mBitsPerChannel, kind, layout
        )
    }
}
