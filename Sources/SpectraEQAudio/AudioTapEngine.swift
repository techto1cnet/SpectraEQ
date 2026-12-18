import AudioToolbox
import CoreAudio
import Foundation
import SpectraEQCore
import os

/// Runtime state of the audio path, surfaced in the UI.
public enum EngineState: Equatable {
    case stopped
    case starting
    case running
    case failed(String)

    public var isRunning: Bool { self == .running }

    public var description: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting: return "Starting…"
        case .running: return "Running"
        case .failed(let reason): return "Error: \(reason)"
        }
    }
}

/// Captures all system audio with a Core Audio process tap, runs it through `EQEngine`, and renders
/// the result to the selected output device.
///
/// How the signal path is assembled
/// --------------------------------
/// 1. A *global* process tap is created that includes every process except this one. Its mute
///    behaviour is `.mutedWhenTapped`, so while SpectraEQ is reading, the original (dry) audio is
///    not sent to the hardware — only our processed copy is.
/// 2. A **private** aggregate device is built from the chosen output device plus that tap. Private
///    aggregates do not appear in Sound Settings, and the HAL clock-synchronises the tap against
///    the hardware with drift compensation.
/// 3. One IOProc on the aggregate reads the tap's input buffer, de-interleaves it into a planar
///    scratch buffer, processes it and writes it to the device's output buffer.
///
/// Everything inside `render` is real-time code: no allocation, no locks that can block, no
/// Objective-C messaging.
public final class AudioTapEngine {

    // MARK: Public surface

    public private(set) var state: EngineState = .stopped
    /// Called on the main queue whenever `state` changes.
    public var stateDidChange: ((EngineState) -> Void)?

    public let eq = EQEngine(analyzerWindow: 8_192, analyzerHop: 1_024)

    /// Format the engine is currently running at.
    public private(set) var activeSampleRate: Double = 48_000
    public private(set) var activeChannelCount: Int = 2
    public private(set) var activeDeviceUID: String?

    /// Counts buffers the IOProc had to skip because the layout was unexpected.
    public private(set) var droppedBufferCount: UInt64 = 0
    /// Total frames pushed through the equaliser since the engine last started.
    public private(set) var processedFrameCount: UInt64 = 0

    // MARK: Core Audio objects

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    // MARK: Render state (audio thread)

    /// Planar scratch: `[channel][frame]`, allocated in `start`.
    private var scratch: UnsafeMutablePointer<Float>?
    private var scratchFrames = 0
    private var scratchChannels = 0
    /// Index of the tap's buffer inside the IOProc's input buffer list.
    private var tapBufferIndex = 0
    private var tapChannelCount = 2

    /// Optional second source, mixed with the system audio ahead of the equaliser.
    private var capture: InputCapture?
    private var captureRing: ResamplingRing?
    /// Why the second source is not running, if it was requested and failed.
    public private(set) var inputError: String?
    /// Why exclusive use of the input source was refused, if it was requested. The source is then
    /// mixed in shared mode.
    public private(set) var exclusiveError: String?

    private let lifecycleQueue = DispatchQueue(label: "com.spectraeq.engine")

    public init() {}

    deinit {
        teardown()
    }

    // MARK: Lifecycle

    /// Starts (or restarts) the engine on `deviceUID`, or the system default when nil.
    /// - Parameter inputUID: an input device to mix in. Failing to open it does not stop system audio.
    /// - Parameter exclusiveInput: take the input source away from other apps while running.
    public func start(deviceUID: String?, inputUID: String? = nil, exclusiveInput: Bool = false) {
        lifecycleQueue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked()
            self.processedFrameCount = 0
            self.droppedBufferCount = 0
            self.setState(.starting)
            do {
                try self.startLocked(deviceUID: deviceUID, inputUID: inputUID, exclusiveInput: exclusiveInput)
                self.setState(.running)
            } catch {
                self.teardownLocked()
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                audioLog.error("engine start failed: \(message, privacy: .public)")
                self.setState(.failed(message))
            }
        }
    }

    public func stop() {
        lifecycleQueue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked()
            self.setState(.stopped)
        }
    }

    /// Synchronous teardown used by `deinit` and by app termination.
    public func teardown() {
        lifecycleQueue.sync { teardownLocked() }
    }

    private func setState(_ newState: EngineState) {
        state = newState
        let callback = stateDidChange
        DispatchQueue.main.async { callback?(newState) }
    }

    // MARK: Start / stop implementation

    private func startLocked(deviceUID: String?, inputUID: String?, exclusiveInput: Bool) throws {
        guard #available(macOS 14.2, *) else {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation: "system-wide capture requires macOS 14.2 or later"
            )
        }

        // ---- Resolve the output device -------------------------------------------------------
        let device: AudioOutputDevice
        if let deviceUID, let resolved = AudioDeviceManager.device(withUID: deviceUID) {
            device = resolved
        } else {
            let defaultID = try AudioDeviceManager.defaultOutputDeviceID()
            guard let resolved = AudioDeviceManager.outputDevices().first(where: { $0.id == defaultID })
                ?? AudioDeviceManager.outputDevices().first else {
                throw CoreAudioError(
                    status: kAudioHardwareBadDeviceError, operation: "no output device available"
                )
            }
            device = resolved
        }
        activeDeviceUID = device.uid

        // ---- Create the tap --------------------------------------------------------------------
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: try ownProcessObjectIDs())
        description.name = "SpectraEQ System Tap"
        description.uuid = UUID()
        description.isPrivate = true
        // Silence the dry path while we are reading, so only the equalised copy is heard.
        description.muteBehavior = .mutedWhenTapped

        var createdTap = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &createdTap)
        guard tapStatus == noErr, createdTap != kAudioObjectUnknown else {
            throw CoreAudioError(
                status: tapStatus,
                operation: "creating the system audio tap — grant SpectraEQ permission to record system audio in System Settings › Privacy & Security"
            )
        }
        tapID = createdTap

        let tapUID = try AudioObjectProperty.string(
            tapID, AudioObjectProperty.address(kAudioTapPropertyUID)
        )
        let tapFormat = try AudioObjectProperty.value(
            tapID,
            AudioObjectProperty.address(kAudioTapPropertyFormat),
            defaultValue: AudioStreamBasicDescription()
        )
        tapChannelCount = max(1, Int(tapFormat.mChannelsPerFrame))
        audioLog.info("tap format: \(tapFormat.shortDescription, privacy: .public)")

        guard tapFormat.isFloat, tapFormat.mBitsPerChannel == 32 else {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation: "unexpected tap sample format (\(tapFormat.shortDescription))"
            )
        }

        // ---- Build the private aggregate --------------------------------------------------------
        let aggregateUID = "\(AudioDeviceManager.aggregateUIDPrefix)\(UUID().uuidString)"
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SpectraEQ Output",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: device.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: device.uid],
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true,
                ],
            ],
        ]

        var createdAggregate = AudioObjectID(kAudioObjectUnknown)
        try checkStatus(
            AudioHardwareCreateAggregateDevice(composition as CFDictionary, &createdAggregate),
            "creating the private aggregate device"
        )
        aggregateID = createdAggregate

        // ---- Work out the buffer layout -----------------------------------------------------------
        let aggregateInputStreams = (try? AudioObjectProperty.streamChannelCounts(
            aggregateID, scope: kAudioObjectPropertyScopeInput
        )) ?? []
        let aggregateOutputStreams = (try? AudioObjectProperty.streamChannelCounts(
            aggregateID, scope: kAudioObjectPropertyScopeOutput
        )) ?? []

        // Sub-device input streams are listed before tap streams, so the tap sits just after them.
        tapBufferIndex = min(max(device.inputStreamCount, 0), max(aggregateInputStreams.count - 1, 0))
        audioLog.info("""
        aggregate layout: inputs=\(aggregateInputStreams, privacy: .public) \
        outputs=\(aggregateOutputStreams, privacy: .public) tapIndex=\(self.tapBufferIndex, privacy: .public)
        """)

        guard !aggregateInputStreams.isEmpty else {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation: "the aggregate device exposed no tap input"
            )
        }
        guard !aggregateOutputStreams.isEmpty else {
            throw CoreAudioError(
                status: kAudioHardwareUnsupportedOperationError,
                operation: "the aggregate device exposed no output"
            )
        }

        activeSampleRate = AudioDeviceManager.currentSampleRate(of: aggregateID)
        if activeSampleRate <= 0 { activeSampleRate = tapFormat.mSampleRate }
        if activeSampleRate <= 0 { activeSampleRate = 48_000 }
        activeChannelCount = max(1, aggregateOutputStreams.reduce(0, +))

        // About 10 ms whatever the rate: 512 frames at 48 kHz, 2048 at 192 kHz. Bluetooth already
        // adds its own delay, so video sync depends on keeping this short.
        var requestedFrames: UInt32 = 512
        while Double(requestedFrames) < activeSampleRate * 0.010 { requestedFrames *= 2 }
        try? AudioObjectProperty.setValue(
            aggregateID,
            AudioObjectProperty.address(kAudioDevicePropertyBufferFrameSize),
            requestedFrames
        )
        let bufferFrames = Int((try? AudioObjectProperty.value(
            aggregateID,
            AudioObjectProperty.address(kAudioDevicePropertyBufferFrameSize),
            defaultValue: requestedFrames
        )) ?? requestedFrames)

        // ---- Allocate render resources ---------------------------------------------------------
        // Headroom of 4x the reported size protects against the HAL handing us a larger block.
        scratchFrames = max(bufferFrames * 4, 8_192)
        scratchChannels = max(activeChannelCount, tapChannelCount)
        let allocation = scratchFrames * scratchChannels
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: allocation)
        buffer.initialize(repeating: 0, count: allocation)
        scratch = buffer

        eq.prepare(
            sampleRate: activeSampleRate,
            channelCount: activeChannelCount,
            maxFrames: scratchFrames
        )
        eq.applyImmediately(eq.currentParameters)

        audioLog.info("""
        engine ready: device=\(device.displayName, privacy: .public) \
        rate=\(self.activeSampleRate, privacy: .public) channels=\(self.activeChannelCount, privacy: .public) \
        buffer=\(bufferFrames, privacy: .public)
        """)

        // ---- Open the optional second source ---------------------------------------------------
        inputError = nil
        exclusiveError = nil
        if let inputUID {
            do {
                guard let input = AudioDeviceManager.inputDevices().first(where: { $0.uid == inputUID }) else {
                    throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "finding the input source")
                }
                let opened = try InputCapture(
                    device: input, outputRate: activeSampleRate, outputFrames: bufferFrames,
                    exclusive: exclusiveInput
                )
                capture = opened
                captureRing = opened.ring
                exclusiveError = opened.exclusiveError
                audioLog.info("mixing input source \(input.displayName, privacy: .public)")
            } catch {
                inputError = error.localizedDescription
                audioLog.error("input source unavailable: \(error.localizedDescription, privacy: .public)")
            }
        }

        // ---- Install and start the IOProc -------------------------------------------------------
        var procID: AudioDeviceIOProcID?
        try checkStatus(
            AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) {
                [weak self] _, inputData, _, outputData, _ in
                self?.render(input: inputData, output: outputData)
            },
            "installing the render callback"
        )
        guard let procID else {
            throw CoreAudioError(status: kAudioHardwareUnspecifiedError, operation: "render callback was not created")
        }
        ioProcID = procID

        try checkStatus(AudioDeviceStart(aggregateID, procID), "starting the aggregate device")
    }

    private func teardownLocked() {
        if aggregateID != kAudioObjectUnknown, let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        // Only after the render callback is gone, because it reads the ring.
        capture?.stop()
        capture = nil
        captureRing = nil

        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }

        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }

        if let scratch {
            scratch.deinitialize(count: scratchFrames * scratchChannels)
            scratch.deallocate()
        }
        scratch = nil
        scratchFrames = 0
        scratchChannels = 0
        activeDeviceUID = nil
    }

    /// Process object IDs to exclude from the tap, so our own output never feeds back into it.
    private func ownProcessObjectIDs() throws -> [AudioObjectID] {
        var pid = getpid()
        var address = AudioObjectProperty.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var objectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &objectID
        )
        guard status == noErr, objectID != kAudioObjectUnknown else {
            // Not fatal: we render through the aggregate rather than as a normal client, so a
            // feedback loop is unlikely even without the exclusion.
            audioLog.warning(
                "could not resolve own process object: \(CoreAudioError.describe(status), privacy: .public)"
            )
            return []
        }
        return [objectID]
    }

    // MARK: Render (audio thread)

    private func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>
    ) {
        guard let scratch else { return }

        let inputList = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: input)
        )
        let outputList = UnsafeMutableAudioBufferListPointer(output)

        // Start from silence so an early return never leaves stale audio in the hardware buffer.
        for buffer in outputList {
            if let data = buffer.mData {
                memset(data, 0, Int(buffer.mDataByteSize))
            }
        }

        guard tapBufferIndex < inputList.count else {
            droppedBufferCount &+= 1
            return
        }

        let tapBuffer = inputList[tapBufferIndex]
        let tapChannels = Int(tapBuffer.mNumberChannels)
        guard tapChannels > 0, let tapData = tapBuffer.mData else {
            droppedBufferCount &+= 1
            return
        }

        let frames = Int(tapBuffer.mDataByteSize) / (MemoryLayout<Float>.size * tapChannels)
        guard frames > 0, frames <= scratchFrames else {
            droppedBufferCount &+= 1
            return
        }

        let channels = activeChannelCount
        guard channels <= scratchChannels else {
            droppedBufferCount &+= 1
            return
        }

        let source = tapData.assumingMemoryBound(to: Float.self)

        // ---- De-interleave the tap into planar scratch -------------------------------------------
        for channel in 0..<channels {
            let plane = scratch + channel * frames
            if channel < tapChannels {
                var frame = 0
                while frame < frames {
                    plane[frame] = source[frame * tapChannels + channel]
                    frame += 1
                }
            } else {
                // More hardware channels than the tap provides: leave the extras silent rather than
                // duplicating content into a centre or LFE channel.
                memset(plane, 0, frames * MemoryLayout<Float>.size)
            }
        }

        // ---- Mix in the second source ---
        captureRing?.mix(left: scratch, right: channels > 1 ? scratch + frames : nil, frames: frames)

        // ---- Equalise -----------------------------------------------------------------------------
        eq.process(planar: scratch, frames: frames, channels: channels)
        processedFrameCount &+= UInt64(frames)

        // ---- Interleave back into the device's output buffers --------------------------------------
        var channelCursor = 0
        for buffer in outputList {
            guard let data = buffer.mData else { continue }
            let bufferChannels = Int(buffer.mNumberChannels)
            guard bufferChannels > 0 else { continue }

            let destination = data.assumingMemoryBound(to: Float.self)
            let capacityFrames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * bufferChannels)
            let writable = min(frames, capacityFrames)

            for localChannel in 0..<bufferChannels {
                let globalChannel = channelCursor + localChannel
                guard globalChannel < channels else { break }
                let plane = scratch + globalChannel * frames
                var frame = 0
                while frame < writable {
                    destination[frame * bufferChannels + localChannel] = plane[frame]
                    frame += 1
                }
            }
            channelCursor += bufferChannels
        }
    }
}
