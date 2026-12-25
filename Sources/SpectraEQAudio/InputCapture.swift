import CoreAudio
import Foundation
import SpectraEQCore

/// Reads an input device (for example a Bluetooth source) into a `ResamplingRing`.
final class InputCapture {
    let ring: ResamplingRing
    private let deviceID: AudioObjectID
    private var procID: AudioDeviceIOProcID?
    /// True while this process holds the device exclusively (Core Audio hog mode).
    private(set) var isExclusive = false
    /// Why exclusive use was refused. The capture still runs, in shared mode.
    private(set) var exclusiveError: String?

    /// - Parameter exclusive: take the device away from other apps until `stop()`.
    init(device: AudioInputDevice, outputRate: Double, outputFrames: Int, exclusive: Bool = false) throws {
        deviceID = device.id
        let streams: [AudioObjectID] = try AudioObjectProperty.array(
            device.id,
            AudioObjectProperty.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput),
            of: AudioObjectID.self
        )
        guard let stream = streams.first else {
            throw CoreAudioError(status: kAudioHardwareBadStreamError, operation: "\(device.displayName) has no input stream")
        }
        let format = try AudioObjectProperty.value(
            stream,
            AudioObjectProperty.address(kAudioStreamPropertyVirtualFormat),
            defaultValue: AudioStreamBasicDescription()
        )
        // The render block reads only the first buffer, so planar (per-channel) input would lose channels.
        guard format.isFloat, format.mBitsPerChannel == 32, format.mSampleRate > 0, format.isInterleaved else {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation: "reading \(device.displayName) (\(format.shortDescription))"
            )
        }
        let inputFrames = try AudioObjectProperty.value(
            device.id,
            AudioObjectProperty.address(kAudioDevicePropertyBufferFrameSize),
            defaultValue: UInt32(512)
        )
        let outputBlock = Double(outputFrames) * format.mSampleRate / outputRate
        // Two blocks of whichever side is larger, and never under 20 ms: Bluetooth arrives in bursts.
        let latency = max(max(Double(inputFrames), outputBlock) * 2, format.mSampleRate * 0.02)
        ring = ResamplingRing(inputRate: format.mSampleRate, outputRate: outputRate, latencyFrames: Int(latency))

        let ring = self.ring
        var created: AudioDeviceIOProcID?
        try checkStatus(
            AudioDeviceCreateIOProcIDWithBlock(&created, device.id, nil) { _, input, _, _, _ in
                let buffer = input.pointee.mBuffers
                guard input.pointee.mNumberBuffers > 0, buffer.mNumberChannels > 0,
                      let data = buffer.mData else { return }
                let channels = Int(buffer.mNumberChannels)
                ring.write(
                    interleaved: data.assumingMemoryBound(to: Float.self),
                    frames: Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels),
                    channels: channels
                )
            },
            "opening \(device.displayName)"
        )
        procID = created
        // Claimed before the device starts, so no other app can begin using it first.
        if exclusive { claimExclusive(displayName: device.displayName) }
        do {
            try checkStatus(AudioDeviceStart(device.id, created), "starting \(device.displayName)")
        } catch {
            stop()
            throw error
        }
    }

    deinit { stop() }

    func stop() {
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
            self.procID = nil
        }
        releaseExclusive()
    }

    // MARK: Exclusive use

    /// Core Audio hog mode: the owning process has the device to itself, and other apps cannot
    /// use it until the owner releases it (-1). The value is read back to confirm the claim.
    private func claimExclusive(displayName: String) {
        let address = AudioObjectProperty.address(kAudioDevicePropertyHogMode)
        let me = getpid()
        let owner = (try? AudioObjectProperty.value(deviceID, address, defaultValue: pid_t(-1))) ?? -1
        guard owner == -1 || owner == me else {
            exclusiveError = "\(displayName) is already in use by another app"
            audioLog.error("exclusive claim refused: owner pid \(owner, privacy: .public)")
            return
        }
        do {
            try AudioObjectProperty.setValue(deviceID, address, me)
            let confirmed = (try? AudioObjectProperty.value(deviceID, address, defaultValue: pid_t(-1))) ?? -1
            guard confirmed == me else {
                exclusiveError = "\(displayName) did not grant exclusive use"
                return
            }
            isExclusive = true
            audioLog.info("holding \(displayName, privacy: .public) exclusively")
        } catch {
            exclusiveError = "\(displayName): \(error.localizedDescription)"
            audioLog.error("exclusive claim failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func releaseExclusive() {
        guard isExclusive else { return }
        isExclusive = false
        try? AudioObjectProperty.setValue(
            deviceID, AudioObjectProperty.address(kAudioDevicePropertyHogMode), pid_t(-1)
        )
    }
}
