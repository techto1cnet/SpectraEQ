import CoreAudio
import Foundation
import SpectraEQCore

/// A hardware output device as presented in the UI.
public struct AudioOutputDevice: Identifiable, Hashable {
    public var id: AudioObjectID
    public var uid: String
    public var name: String
    public var manufacturer: String
    public var outputChannelCount: Int
    /// Input streams the device itself owns; needed to locate the tap inside the aggregate's
    /// input buffer list.
    public var inputStreamCount: Int
    public var isDefault: Bool
    public var isBluetooth: Bool

    public var displayName: String { name.isEmpty ? uid : name }
}

/// A device that delivers audio into the Mac.
public struct AudioInputDevice: Identifiable, Hashable {
    public var id: AudioObjectID
    public var uid: String
    public var name: String
    public var isBluetooth: Bool
    public var displayName: String { name.isEmpty ? uid : name }
}

/// Enumerates output devices and reads/writes their stream formats.
///
/// All calls here are synchronous Core Audio HAL calls and must be made off the audio thread.
public final class AudioDeviceManager {

    /// UID prefix used by the private aggregate devices SpectraEQ builds. Devices carrying it are
    /// hidden from the output picker so the app can never target its own render graph.
    public static let aggregateUIDPrefix = "com.spectraeq.aggregate."

    // MARK: Device discovery

    public static func defaultOutputDeviceID() throws -> AudioObjectID {
        try AudioObjectProperty.value(
            AudioObjectID(kAudioObjectSystemObject),
            AudioObjectProperty.address(kAudioHardwarePropertyDefaultOutputDevice),
            defaultValue: AudioObjectID(kAudioObjectUnknown)
        )
    }

    /// Every device that can play audio, newest HAL ordering preserved.
    public static func outputDevices() -> [AudioOutputDevice] {
        let defaultID = (try? defaultOutputDeviceID()) ?? AudioObjectID(kAudioObjectUnknown)

        let ids: [AudioObjectID]
        do {
            ids = try AudioObjectProperty.array(
                AudioObjectID(kAudioObjectSystemObject),
                AudioObjectProperty.address(kAudioHardwarePropertyDevices),
                of: AudioObjectID.self
            )
        } catch {
            audioLog.error("failed to list devices: \(error.localizedDescription, privacy: .public)")
            return []
        }

        return ids.compactMap { id -> AudioOutputDevice? in
            let outputChannels = ((try? AudioObjectProperty.streamChannelCounts(
                id, scope: kAudioObjectPropertyScopeOutput
            )) ?? []).reduce(0, +)
            guard outputChannels > 0 else { return nil }

            let inputStreams = ((try? AudioObjectProperty.streamChannelCounts(
                id, scope: kAudioObjectPropertyScopeInput
            )) ?? []).count

            let uid = (try? AudioObjectProperty.string(
                id, AudioObjectProperty.address(kAudioDevicePropertyDeviceUID)
            )) ?? ""
            guard !uid.isEmpty else { return nil }

            // Private aggregates created by this app (or others) must never be offered as targets.
            if uid.hasPrefix(AudioDeviceManager.aggregateUIDPrefix) { return nil }

            let name = (try? AudioObjectProperty.string(
                id, AudioObjectProperty.address(kAudioObjectPropertyName)
            )) ?? ""
            let manufacturer = (try? AudioObjectProperty.string(
                id, AudioObjectProperty.address(kAudioObjectPropertyManufacturer)
            )) ?? ""

            return AudioOutputDevice(
                id: id,
                uid: uid,
                name: name,
                manufacturer: manufacturer,
                outputChannelCount: outputChannels,
                inputStreamCount: inputStreams,
                isDefault: id == defaultID,
                isBluetooth: isBluetooth(id)
            )
        }
    }

    public static func isBluetooth(_ device: AudioObjectID) -> Bool {
        let transport = (try? AudioObjectProperty.value(
            device,
            AudioObjectProperty.address(kAudioDevicePropertyTransportType),
            defaultValue: UInt32(0)
        )) ?? 0
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// Devices that can feed audio into the equaliser, Bluetooth first.
    public static func inputDevices() -> [AudioInputDevice] {
        let ids = (try? AudioObjectProperty.array(
            AudioObjectID(kAudioObjectSystemObject),
            AudioObjectProperty.address(kAudioHardwarePropertyDevices),
            of: AudioObjectID.self
        )) ?? []
        let devices = ids.compactMap { id -> AudioInputDevice? in
            let channels = (try? AudioObjectProperty.streamChannelCounts(
                id, scope: kAudioObjectPropertyScopeInput
            )) ?? []
            guard channels.reduce(0, +) > 0,
                  let uid = try? AudioObjectProperty.string(
                      id, AudioObjectProperty.address(kAudioDevicePropertyDeviceUID)
                  ),
                  !uid.isEmpty, !uid.hasPrefix(aggregateUIDPrefix) else { return nil }
            let name = (try? AudioObjectProperty.string(
                id, AudioObjectProperty.address(kAudioObjectPropertyName)
            )) ?? ""
            return AudioInputDevice(id: id, uid: uid, name: name, isBluetooth: isBluetooth(id))
        }
        return devices.filter(\.isBluetooth) + devices.filter { !$0.isBluetooth }
    }

    public static func device(withUID uid: String) -> AudioOutputDevice? {
        outputDevices().first { $0.uid == uid }
    }

    // MARK: Formats

    /// Output stream object IDs for a device.
    public static func outputStreams(of device: AudioObjectID) -> [AudioObjectID] {
        (try? AudioObjectProperty.array(
            device,
            AudioObjectProperty.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput),
            of: AudioObjectID.self
        )) ?? []
    }

    public static func currentPhysicalFormat(of device: AudioObjectID) -> AudioStreamBasicDescription? {
        guard let stream = outputStreams(of: device).first else { return nil }
        return try? AudioObjectProperty.value(
            stream,
            AudioObjectProperty.address(kAudioStreamPropertyPhysicalFormat),
            defaultValue: AudioStreamBasicDescription()
        )
    }

    public static func currentSampleRate(of device: AudioObjectID) -> Double {
        (try? AudioObjectProperty.value(
            device,
            AudioObjectProperty.address(kAudioDevicePropertyNominalSampleRate),
            defaultValue: Double(0)
        )) ?? 0
    }

    /// Distinct formats the device's first output stream advertises.
    public static func availableFormats(of device: AudioObjectID) -> [AudioFormatDescriptor] {
        guard let stream = outputStreams(of: device).first else { return [] }

        let ranged = (try? AudioObjectProperty.array(
            stream,
            AudioObjectProperty.address(kAudioStreamPropertyAvailablePhysicalFormats),
            of: AudioStreamRangedDescription.self
        )) ?? []

        var seen = Set<String>()
        var results: [AudioFormatDescriptor] = []

        for entry in ranged {
            let description = entry.mFormat
            guard let format = description.sampleFormat else { continue }
            let channels = Int(description.mChannelsPerFrame)
            guard channels > 0 else { continue }

            // A zero sample rate means "any rate in the range"; expand it over the standard list.
            var rates: [Double] = []
            if description.mSampleRate > 0 {
                rates = [description.mSampleRate]
            } else {
                let low = entry.mSampleRateRange.mMinimum
                let high = entry.mSampleRateRange.mMaximum
                rates = StandardSampleRate.allCases
                    .map(\.rawValue)
                    .filter { $0 >= low && $0 <= high }
            }

            for rate in rates {
                let descriptor = AudioFormatDescriptor(sampleRate: rate, format: format, channelCount: channels)
                if seen.insert(descriptor.id).inserted { results.append(descriptor) }
            }
        }

        return results.sorted {
            ($0.sampleRate, $0.format.bitsPerChannel) < ($1.sampleRate, $1.format.bitsPerChannel)
        }
    }

    /// Sample rates the device will accept, independent of bit depth.
    public static func availableSampleRates(of device: AudioObjectID) -> [Double] {
        let ranges = (try? AudioObjectProperty.array(
            device,
            AudioObjectProperty.address(kAudioDevicePropertyAvailableNominalSampleRates),
            of: AudioValueRange.self
        )) ?? []

        var rates = Set<Double>()
        for range in ranges {
            if range.mMinimum == range.mMaximum {
                rates.insert(range.mMinimum)
            } else {
                for candidate in StandardSampleRate.allCases.map(\.rawValue)
                where candidate >= range.mMinimum && candidate <= range.mMaximum {
                    rates.insert(candidate)
                }
            }
        }
        return rates.sorted()
    }

    /// Applies a format to the device.
    ///
    /// The nominal sample rate is set first so the HAL re-publishes its stream formats, then the
    /// physical format is written to every output stream.
    public static func apply(
        format descriptor: AudioFormatDescriptor,
        to device: AudioObjectID
    ) throws {
        let rateAddress = AudioObjectProperty.address(kAudioDevicePropertyNominalSampleRate)
        if AudioObjectProperty.isSettable(device, rateAddress),
           abs(currentSampleRate(of: device) - descriptor.sampleRate) > 0.5 {
            try AudioObjectProperty.setValue(device, rateAddress, descriptor.sampleRate)
            // Give the HAL a moment to settle before changing the physical format.
            Thread.sleep(forTimeInterval: 0.08)
        }

        let streams = outputStreams(of: device)
        guard !streams.isEmpty else {
            throw CoreAudioError(status: kAudioHardwareUnsupportedOperationError, operation: "no output streams")
        }

        var lastError: Error?
        var applied = false
        for stream in streams {
            let address = AudioObjectProperty.address(kAudioStreamPropertyPhysicalFormat)
            guard AudioObjectProperty.isSettable(stream, address) else { continue }

            // Use one of the stream's own formats: containers and alignment differ per device, and
            // the HAL quietly substitutes something else for a layout it does not offer.
            let offered = (try? AudioObjectProperty.array(
                stream,
                AudioObjectProperty.address(kAudioStreamPropertyAvailablePhysicalFormats),
                of: AudioStreamRangedDescription.self
            )) ?? []
            guard var description = offered.first(where: {
                $0.mFormat.sampleFormat == descriptor.format
                    // Non-mixable formats would lock every other app out of the device.
                    && $0.mFormat.mFormatFlags & kAudioFormatFlagIsNonMixable == 0
                    && Int($0.mFormat.mChannelsPerFrame) == descriptor.channelCount
                    && $0.mSampleRateRange.mMinimum <= descriptor.sampleRate
                    && $0.mSampleRateRange.mMaximum >= descriptor.sampleRate
            })?.mFormat else { continue }
            description.mSampleRate = descriptor.sampleRate

            do {
                try AudioObjectProperty.setValue(stream, address, description)
                applied = true
            } catch {
                lastError = error
                audioLog.error(
                    "could not set physical format on stream \(stream): \(error.localizedDescription, privacy: .public)"
                )
            }
        }

        if !applied, let lastError { throw lastError }
        if !applied {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation: "device does not allow its physical format to be changed"
            )
        }
    }

    // MARK: Change notifications

    /// Reports sample-rate changes on specific devices. Bluetooth headsets change rate whenever
    /// an app opens their microphone.
    public final class RateObserver {
        // Listener blocks cannot be removed reliably from Swift because each bridged closure is a
        // new block, so the observer is silenced through this flag instead.
        private final class Gate { var handler: (() -> Void)? }
        private let gate = Gate()

        public init(devices: [AudioObjectID], handler: @escaping () -> Void) {
            gate.handler = handler
            for device in devices {
                var address = AudioObjectProperty.address(kAudioDevicePropertyNominalSampleRate)
                AudioObjectAddPropertyListenerBlock(device, &address, .main) { [weak gate] _, _ in
                    gate?.handler?()
                }
            }
        }
    }

    /// Observes default-device and device-list changes on a serial queue.
    public final class Observer {
        private let queue = DispatchQueue(label: "com.spectraeq.device-observer")
        private var blocks: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
        private let handler: () -> Void

        public init(handler: @escaping () -> Void) {
            self.handler = handler
            observe(kAudioHardwarePropertyDefaultOutputDevice)
            observe(kAudioHardwarePropertyDevices)
        }

        deinit {
            let system = AudioObjectID(kAudioObjectSystemObject)
            for (address, block) in blocks {
                var address = address
                AudioObjectRemovePropertyListenerBlock(system, &address, queue, block)
            }
        }

        private func observe(_ selector: AudioObjectPropertySelector) {
            var address = AudioObjectProperty.address(selector)
            let callback = handler
            let block: AudioObjectPropertyListenerBlock = { _, _ in callback() }
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, queue, block
            )
            if status == noErr {
                blocks.append((address, block))
            } else {
                audioLog.error(
                    "failed to observe \(fourCharacterCode(selector), privacy: .public): \(CoreAudioError.describe(status), privacy: .public)"
                )
            }
        }
    }
}
