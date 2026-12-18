import Foundation

/// Sample encodings SpectraEQ can request from the output device.
public enum SampleFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case int16
    case int20
    case int24
    case int32
    case float32

    public var id: String { rawValue }

    /// Bits actually carried per sample.
    public var bitsPerChannel: Int {
        switch self {
        case .int16: return 16
        case .int20: return 20
        case .int24: return 24
        case .int32: return 32
        case .float32: return 32
        }
    }

    public var isFloat: Bool { self == .float32 }

    public var displayName: String {
        switch self {
        case .int16: return "16-bit Integer"
        case .int20: return "20-bit Integer"
        case .int24: return "24-bit Integer"
        case .int32: return "32-bit Integer"
        case .float32: return "32-bit Float"
        }
    }

    public var shortName: String {
        switch self {
        case .float32: return "32f"
        default: return "\(bitsPerChannel)"
        }
    }

    /// Dynamic range available from the quantiser, ignoring dither.
    public var theoreticalDynamicRangeDB: Double {
        isFloat ? 1528 : 6.02 * Double(bitsPerChannel) + 1.76
    }

    public static func from(bitsPerChannel: Int, isFloat: Bool) -> SampleFormat? {
        if isFloat { return bitsPerChannel == 32 ? .float32 : nil }
        switch bitsPerChannel {
        case 16: return .int16
        case 20: return .int20
        case 24: return .int24
        case 32: return .int32
        default: return nil
        }
    }
}

/// Standard sample rates offered in the UI.
public enum StandardSampleRate: Double, CaseIterable, Codable, Sendable, Identifiable {
    case r44100 = 44100
    case r48000 = 48000
    case r88200 = 88200
    case r96000 = 96000
    case r176400 = 176400
    case r192000 = 192000
    case r352800 = 352800
    case r384000 = 384000

    public var id: Double { rawValue }

    public var displayName: String {
        let khz = rawValue / 1000
        return khz == khz.rounded()
            ? String(format: "%.0f kHz", khz)
            : String(format: "%.1f kHz", khz)
    }
}

/// A concrete stream format: rate + encoding + channel count.
public struct AudioFormatDescriptor: Equatable, Hashable, Codable, Sendable, Identifiable {
    public var sampleRate: Double
    public var format: SampleFormat
    public var channelCount: Int

    public init(sampleRate: Double, format: SampleFormat, channelCount: Int = 2) {
        self.sampleRate = sampleRate
        self.format = format
        self.channelCount = channelCount
    }

    public var id: String { "\(Int(sampleRate))-\(format.rawValue)-\(channelCount)" }

    /// Uncompressed PCM bit rate in bits per second.
    public var bitRate: Double {
        sampleRate * Double(format.bitsPerChannel) * Double(channelCount)
    }

    /// e.g. `1411 kbps`
    public var bitRateLabel: String {
        let kbps = bitRate / 1000
        if kbps >= 10_000 {
            return String(format: "%.2f Mbps", kbps / 1000)
        }
        return String(format: "%.0f kbps", kbps)
    }

    /// e.g. `24-bit · 96 kHz · 2 ch`
    public var displayName: String {
        let rate = sampleRate / 1000
        let rateText = rate == rate.rounded()
            ? String(format: "%.0f kHz", rate)
            : String(format: "%.1f kHz", rate)
        return "\(format.shortName)-bit · \(rateText) · \(channelCount) ch"
    }

    public var detailLabel: String {
        "\(format.displayName) · \(bitRateLabel)"
    }
}

/// User-selected output format preferences plus the internal processing precision.
public struct AudioFormatSettings: Equatable, Codable, Sendable {
    /// `nil` means "follow whatever the device is already set to".
    public var requestedSampleRate: Double?
    public var requestedFormat: SampleFormat?
    /// When true SpectraEQ will not reconfigure the hardware stream format.
    public var followDeviceFormat: Bool

    public init(
        requestedSampleRate: Double? = nil,
        requestedFormat: SampleFormat? = nil,
        followDeviceFormat: Bool = true
    ) {
        self.requestedSampleRate = requestedSampleRate
        self.requestedFormat = requestedFormat
        self.followDeviceFormat = followDeviceFormat
    }

    /// Picks the best available device format for the current preferences.
    ///
    /// Preference order: exact match, same rate / nearest depth, same depth / nearest rate,
    /// then the highest-quality format on offer.
    public func bestMatch(among available: [AudioFormatDescriptor]) -> AudioFormatDescriptor? {
        guard !available.isEmpty else { return nil }
        guard !followDeviceFormat else { return nil }

        if let rate = requestedSampleRate, let format = requestedFormat {
            if let exact = available.first(where: { $0.sampleRate == rate && $0.format == format }) {
                return exact
            }
        }
        if let rate = requestedSampleRate {
            let sameRate = available.filter { $0.sampleRate == rate }
            if !sameRate.isEmpty {
                if let format = requestedFormat {
                    return sameRate.min {
                        abs($0.format.bitsPerChannel - format.bitsPerChannel)
                            < abs($1.format.bitsPerChannel - format.bitsPerChannel)
                    }
                }
                return sameRate.max { $0.format.bitsPerChannel < $1.format.bitsPerChannel }
            }
        }
        if let format = requestedFormat {
            let sameFormat = available.filter { $0.format == format }
            if !sameFormat.isEmpty {
                if let rate = requestedSampleRate {
                    return sameFormat.min { abs($0.sampleRate - rate) < abs($1.sampleRate - rate) }
                }
                return sameFormat.max { $0.sampleRate < $1.sampleRate }
            }
        }
        return available.max {
            ($0.sampleRate, Double($0.format.bitsPerChannel)) < ($1.sampleRate, Double($1.format.bitsPerChannel))
        }
    }
}
