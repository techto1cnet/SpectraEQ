import AppKit
import AVFoundation
import Combine
import Foundation
import ServiceManagement
import SpectraEQAudio
import SpectraEQCore

/// Level readings, kept apart from `AppState` so twenty updates a second redraw only the meters.
@MainActor
final class LevelMeter: ObservableObject {
    @Published var levels = LevelSnapshot()
}

/// Central view model: owns the settings, the profile library and the audio engine, and keeps the
/// three in sync.
@MainActor
final class AppState: ObservableObject {

    // MARK: Persisted state

    @Published var settings: AppSettings {
        didSet { settingsChanged(from: oldValue) }
    }

    // MARK: Runtime state

    @Published private(set) var engineState: EngineState = .stopped
    @Published private(set) var devices: [AudioOutputDevice] = []
    @Published private(set) var availableFormats: [AudioFormatDescriptor] = []
    @Published private(set) var currentFormatDescription: String = "—"
    @Published private(set) var inputDevices: [AudioInputDevice] = []
    @Published private(set) var inputStatus: String?
    @Published private(set) var launchesAtLogin = SMAppService.mainApp.status == .enabled
    @Published var showsSettings = false
    let meter = LevelMeter()

    @Published private(set) var profileGroups: [ProfileGroup] = []
    @Published private(set) var isLibraryLoading = true
    @Published private(set) var libraryProfileCount = 0
    @Published private(set) var catalogueProvenance: String?
    @Published private(set) var libraryWarnings: [String] = []

    /// Last user-facing message (import succeeded, export failed, …).
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    /// Index of the band currently selected in the editor.
    @Published var selectedBandIndex: Int = 0

    // MARK: Collaborators

    let engine = AudioTapEngine()
    let spectrum: SpectrumViewModel

    private let library: ProfileLibrary
    private let store: SettingsStore
    private var deviceObserver: AudioDeviceManager.Observer?
    private var rateObserver: AudioDeviceManager.RateObserver?
    private var meterTimer: Timer?
    private var hardwareChange: DispatchWorkItem?
    private var wakeObserver: NSObjectProtocol?
    private var activity: NSObjectProtocol?
    private var cachedProfile: EQProfile?
    /// The error the engine last put on screen, so a restart clears only its own.
    private var engineMessage: String?
    /// Whether the user wants the engine on, even while no device is available.
    private var wantsEngine = false
    private var startedOutputUID: String?
    private var startedInputUID: String?
    private let isSelfTest: Bool
    private var saveWorkItem: DispatchWorkItem?
    private let supportDirectory: URL

    // MARK: Init

    init(isSelfTest: Bool = false) {
        self.isSelfTest = isSelfTest
        let support = AppState.applicationSupportDirectory()
        supportDirectory = support
        store = SettingsStore(url: SettingsStore.defaultURL(supportDirectory: support))

        // The self-test starts from defaults so its results never depend on this Mac's settings.
        let loaded = isSelfTest ? AppSettings() : store.load()
        settings = loaded

        library = ProfileLibrary(
            bundledDirectory: AppState.bundledProfilesDirectory(),
            supportDirectory: support
        )

        spectrum = SpectrumViewModel(
            preFeed: engine.eq.preFeed,
            postFeed: engine.eq.postFeed,
            configuration: AppState.analyzerConfiguration(from: loaded),
            sampleRate: 48_000
        )

        engine.eq.applyImmediately(loaded.parameters)

        engine.stateDidChange = { [weak self] state in
            Task { @MainActor in self?.handleEngineState(state) }
        }

        refreshDevices()
        loadLibrary()

        deviceObserver = AudioDeviceManager.Observer { [weak self] in
            Task { @MainActor in self?.scheduleHardwareChange() }
        }
        // Devices often come back from sleep with a new identity or a dead stream.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, self.wantsEngine else { return }
                self.refreshDevices()
                self.startEngine()
            }
        }

        if settings.startEngineOnLaunch, !isSelfTest {
            startEngine()
        }
    }

    // MARK: Paths

    static func applicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let directory = base.appendingPathComponent("SpectraEQ", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Where the bundled AutoEq pack lives inside the app bundle.
    static func bundledProfilesDirectory() -> URL? {
        if let resources = Bundle.main.resourceURL {
            let candidate = resources.appendingPathComponent("Profiles", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            // A bare SwiftPM executable also has a "resource" folder, so require the pack itself.
            if FileManager.default.fileExists(atPath: resources.appendingPathComponent("AutoEq.speqpack").path) {
                return resources
            }
        }
        // Running from a SwiftPM build directory rather than a bundle.
        let repositoryResources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Models
            .deletingLastPathComponent()  // SpectraEQ
            .deletingLastPathComponent()  // Sources
            .deletingLastPathComponent()  // package root
            .appendingPathComponent("Resources", isDirectory: true)
        if FileManager.default.fileExists(atPath: repositoryResources.path) { return repositoryResources }
        return nil
    }

    // MARK: Profile library

    private func loadLibrary() {
        isLibraryLoading = true
        let library = self.library
        // Parsing ~9000 profiles takes long enough to be worth keeping off the main thread.
        Task.detached(priority: .userInitiated) {
            library.reload()
            let groups = library.groups
            let count = library.allProfiles.count
            let provenance = library.catalogueProvenance
            let warnings = library.loadWarnings
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.profileGroups = groups
                self.libraryProfileCount = count
                self.catalogueProvenance = provenance
                self.libraryWarnings = warnings
                self.isLibraryLoading = false
            }
        }
    }

    var selectedProfile: EQProfile? {
        // The library is rebuilt on a background thread while loading, so it must not be read then.
        guard let id = settings.selectedProfileID, !isLibraryLoading else { return nil }
        if cachedProfile?.id != id { cachedProfile = library.profile(withID: id) }
        return cachedProfile
    }

    var selectedProfileName: String {
        selectedProfile?.name ?? "Custom"
    }

    func searchProfiles(_ query: String, limit: Int = 300) -> [EQProfile] {
        library.search(query, limit: limit)
    }

    func apply(profile: EQProfile) {
        var updated = settings
        updated.bands = EQParameters.normalised(profile.bands)
        // With Auto on, recompute against the engine's real sample rate rather than trusting the
        // preset's stored value, which may have been authored (or derived) for a different rate.
        // With Auto off, the preset's own level is the point: honour it exactly.
        updated.preampDB = updated.autoPreamp
            ? EQEngine.suggestedPreampDB(for: updated.bands, sampleRate: engine.activeSampleRate)
            : min(profile.preampDB, EQParameters.maxPreampDB)
        updated.selectedProfileID = profile.id
        settings = updated
        statusMessage = "Loaded \(profile.name)"
        selectedBandIndex = min(selectedBandIndex, EQEngine.bandCount - 1)
    }

    func importProfile(from url: URL) {
        guard !isLibraryLoading else {
            errorMessage = "Profiles are still loading. Try the import again in a moment."
            return
        }
        do {
            let profile = try library.importProfile(from: url)
            profileGroups = library.groups
            libraryProfileCount = library.allProfiles.count
            apply(profile: profile)
            statusMessage = "Imported \(profile.name)"
        } catch {
            errorMessage = "Could not import \(url.lastPathComponent): \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    func exportCurrentProfile(to url: URL) {
        let profile = currentProfileSnapshot(named: selectedProfileName)
        do {
            try library.export(profile, to: url)
            statusMessage = "Exported to \(url.lastPathComponent)"
        } catch {
            errorMessage = "Could not export: \(error.localizedDescription)"
        }
    }

    func saveCurrentAsPreset(named name: String) {
        guard !isLibraryLoading else {
            errorMessage = "Profiles are still loading. Try saving again in a moment."
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Give the preset a name first."
            return
        }
        do {
            let saved = try library.saveUserPreset(currentProfileSnapshot(named: trimmed))
            profileGroups = library.groups
            libraryProfileCount = library.allProfiles.count
            settings.selectedProfileID = saved.id
            statusMessage = "Saved preset \(saved.name)"
        } catch {
            errorMessage = "Could not save preset: \(error.localizedDescription)"
        }
    }

    func deleteProfile(_ profile: EQProfile) {
        do {
            try library.delete(profile)
            profileGroups = library.groups
            libraryProfileCount = library.allProfiles.count
            if settings.selectedProfileID == profile.id {
                settings.selectedProfileID = nil
            }
            statusMessage = "Deleted \(profile.name)"
        } catch {
            errorMessage = "Could not delete: \(error.localizedDescription)"
        }
    }

    private func currentProfileSnapshot(named name: String) -> EQProfile {
        EQProfile(
            id: "user.\(ParametricEQText.stableIdentifier(for: name))",
            name: name,
            category: "My Presets",
            origin: .user,
            preampDB: settings.preampDB,
            bands: settings.bands,
            notes: nil
        )
    }

    /// Text shown by the "copy as AutoEq text" action.
    func currentProfileAsText() -> String {
        ParametricEQText.serialize(currentProfileSnapshot(named: selectedProfileName))
    }

    // MARK: Band editing

    func updateBand(at index: Int, _ transform: (inout EQBand) -> Void) {
        guard settings.bands.indices.contains(index) else { return }
        var updated = settings
        transform(&updated.bands[index])
        updated.bands[index] = updated.bands[index].clamped(sampleRate: engine.activeSampleRate)
        // Text fields write their value back when focus moves, which is not an edit.
        guard updated.bands[index] != settings.bands[index] else { return }
        // Hand-editing a band means this is no longer exactly the loaded profile.
        updated.selectedProfileID = nil
        if updated.autoPreamp {
            updated.preampDB = EQEngine.suggestedPreampDB(
                for: updated.bands, sampleRate: engine.activeSampleRate
            )
        }
        settings = updated
    }

    func resetBands() {
        var updated = settings
        updated.bands = EQBand.defaultBands()
        updated.preampDB = 0
        updated.outputBoostDB = OutputBoost.unityDB
        updated.selectedProfileID = EQProfile.flat.id
        settings = updated
        statusMessage = "Reset to flat"
    }

    func recalculatePreamp() {
        settings.preampDB = EQEngine.suggestedPreampDB(
            for: settings.bands, sampleRate: engine.activeSampleRate
        )
        statusMessage = String(format: "Preamp set to %.1f dB", settings.preampDB)
    }

    /// Composite response in dB against frequency, for the curve drawing code.
    func responseCurve() -> (Double) -> Double {
        guard !settings.isBypassed else { return { _ in 0 } }
        return EQEngine.responseFunction(for: settings.bands, sampleRate: responseSampleRate)
    }

    func bandResponseCurve(_ band: EQBand) -> (Double) -> Double {
        EQEngine.responseFunction(for: [band], sampleRate: responseSampleRate)
    }

    private var responseSampleRate: Double { max(engine.activeSampleRate, 44_100) }

    // MARK: Engine control

    func startEngine() {
        wantsEngine = true
        startedOutputUID = routedOutputUID
        startedInputUID = availableInputUID
        if let startedInputUID, AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            // Ask first; opening the device without permission would only deliver silence.
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.wantsEngine, self.startedInputUID == startedInputUID else { return }
                    if granted {
                        self.startEngine()
                    } else {
                        self.startedInputUID = nil
                        self.settings.inputSourceUID = nil
                        self.errorMessage = "Allow SpectraEQ under Privacy & Security › Microphone to use an input source."
                    }
                }
            }
            engine.start(deviceUID: startedOutputUID)
        } else {
            let exclusive = startedInputUID.map { settings.exclusiveInputUIDs.contains($0) } ?? false
            engine.start(deviceUID: startedOutputUID, inputUID: startedInputUID, exclusiveInput: exclusive)
        }
    }

    func stopEngine() {
        wantsEngine = false
        engine.stop()
    }

    func toggleEngine() {
        if engineState.isRunning || engineState == .starting {
            stopEngine()
        } else {
            startEngine()
        }
    }

    func shutdown() {
        setWindowVisible(false)
        saveWorkItem?.cancel()
        if !isSelfTest { store.save(settings) }
        engine.teardown()
    }

    private func handleEngineState(_ state: EngineState) {
        engineState = state
        switch state {
        case .running:
            spectrum.update(sampleRate: engine.activeSampleRate)
            refreshFormatDescription()
            showEngineError(
                engine.inputError.map { "System audio is running, but the input source is not: \($0)" }
                    ?? engine.exclusiveError.map {
                        "Exclusive mode is unavailable, so the input source is shared with other apps: \($0)"
                    }
            )
            inputStatus = engine.inputError == nil
                ? inputDevices.first { $0.uid == startedInputUID }.map { "Mixing in \($0.displayName)" } : nil
            watchSampleRates()
            // Keeps macOS from throttling the app while it has no window.
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                    reason: "Equalising system audio"
                )
            }
        case .failed(let reason):
            showEngineError(reason)
            spectrum.clear()
            endActivity()
        case .stopped:
            spectrum.clear()
            meter.levels = LevelSnapshot()
            inputStatus = nil
            endActivity()
        case .starting:
            break
        }
    }

    /// Shows the engine's error, or with nil removes the one it showed before. Errors from anywhere
    /// else stay until dismissed.
    private func showEngineError(_ message: String?) {
        if let message {
            errorMessage = message
        } else if errorMessage == engineMessage {
            errorMessage = nil
        }
        engineMessage = message
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    /// Connecting one Bluetooth device raises a burst of notifications; act once it settles.
    private func scheduleHardwareChange() {
        hardwareChange?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.handleHardwareChange() }
        }
        hardwareChange = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Restarts only when the route really changed. Building the engine's own private device also
    /// raises notifications, so restarting unconditionally would loop.
    private func handleHardwareChange() {
        refreshDevices()
        guard wantsEngine else { return }
        guard let target = routedOutputUID else {
            startedOutputUID = nil
            engine.stop()
            showEngineError("No output device is connected. Equalising resumes when one returns.")
            return
        }
        if target != startedOutputUID {
            startEngine()
            if let device = activeDevice {
                statusMessage = "Now playing through \(device.displayName)\(device.isBluetooth ? " (Bluetooth)" : "")"
            }
        } else if availableInputUID != startedInputUID {
            startEngine()
        }
    }

    private func watchSampleRates() {
        let input = inputDevices.first { $0.uid == startedInputUID }
        let output = activeDevice
        let inputRate = input.map { AudioDeviceManager.currentSampleRate(of: $0.id) }
        rateObserver = AudioDeviceManager.RateObserver(
            devices: [output?.id, input?.id].compactMap { $0 }
        ) { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, self.engineState.isRunning else { return }
                let outputMoved = output.map {
                    abs(AudioDeviceManager.currentSampleRate(of: $0.id) - self.engine.activeSampleRate) > 0.5
                } ?? false
                let inputMoved = input.map { AudioDeviceManager.currentSampleRate(of: $0.id) } != inputRate
                if outputMoved || inputMoved { self.startEngine() }
            }
        }
    }

    // MARK: Devices and formats

    func refreshDevices() {
        devices = AudioDeviceManager.outputDevices()
        inputDevices = AudioDeviceManager.inputDevices()
        refreshAvailableFormats()
        refreshFormatDescription()
    }

    /// The device the engine should use right now.
    private var routedOutputUID: String? {
        OutputRouting.target(
            followDefault: settings.followSystemDefaultDevice,
            pinnedUID: settings.outputDeviceUID,
            autoBluetooth: settings.autoSwitchToBluetooth,
            defaultUID: devices.first(where: \.isDefault)?.uid,
            devices: devices.map { .init(uid: $0.uid, isBluetooth: $0.isBluetooth) }
        )
    }

    /// The chosen input source, if it is connected.
    private var availableInputUID: String? {
        inputDevices.first { $0.uid == settings.inputSourceUID }?.uid
    }

    var activeDevice: AudioOutputDevice? {
        let uid = routedOutputUID
        return devices.first { $0.uid == uid }
    }

    private func refreshAvailableFormats() {
        guard let device = activeDevice else {
            availableFormats = []
            return
        }
        availableFormats = AudioDeviceManager.availableFormats(of: device.id)
    }

    private func refreshFormatDescription() {
        guard let device = activeDevice,
              let format = AudioDeviceManager.currentPhysicalFormat(of: device.id) else {
            currentFormatDescription = "—"
            return
        }
        let channels = Int(format.mChannelsPerFrame)
        if let sampleFormat = format.sampleFormat {
            let descriptor = AudioFormatDescriptor(
                sampleRate: format.mSampleRate, format: sampleFormat, channelCount: channels
            )
            currentFormatDescription = "\(descriptor.displayName) · \(descriptor.bitRateLabel)"
        } else {
            currentFormatDescription = format.shortDescription
        }
    }

    /// Applies a format to the hardware, restarting the engine so it picks up the new rate.
    func apply(format descriptor: AudioFormatDescriptor) {
        guard let device = activeDevice else {
            errorMessage = "No output device selected."
            return
        }
        let wasRunning = engineState.isRunning
        if wasRunning { engine.stop() }

        do {
            try AudioDeviceManager.apply(format: descriptor, to: device.id)
            settings.formatSettings.followDeviceFormat = false
            settings.formatSettings.requestedSampleRate = descriptor.sampleRate
            settings.formatSettings.requestedFormat = descriptor.format
            statusMessage = "Output set to \(descriptor.displayName)"
        } catch {
            errorMessage = "Could not set format: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }

        refreshAvailableFormats()
        refreshFormatDescription()
        // The HAL applies formats asynchronously, so check the result before restarting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.refreshFormatDescription()
            if let actual = AudioDeviceManager.currentPhysicalFormat(of: device.id),
               actual.sampleFormat != descriptor.format || abs(actual.mSampleRate - descriptor.sampleRate) > 0.5 {
                self.settings.formatSettings = AudioFormatSettings()
                self.statusMessage = "\(device.displayName) kept its own format: \(self.currentFormatDescription)"
            }
            if wasRunning { self.startEngine() }
        }
    }

    func followDeviceFormat() {
        settings.formatSettings = AudioFormatSettings()
        statusMessage = "Following the device's own format"
        refreshFormatDescription()
    }

    func selectDevice(uid: String?) {
        var updated = settings
        if let uid {
            updated.followSystemDefaultDevice = false
            updated.outputDeviceUID = uid
        } else {
            updated.followSystemDefaultDevice = true
            updated.outputDeviceUID = nil
        }
        settings = updated
        refreshDevices()
        if wantsEngine { startEngine() }
    }

    func selectInputSource(uid: String?) {
        settings.inputSourceUID = uid
        if wantsEngine { startEngine() }
    }

    /// Turns exclusive use on or off for the selected input source, restarting the engine so the
    /// change takes effect now.
    func setSelectedInputExclusive(_ enabled: Bool) {
        guard let uid = settings.inputSourceUID else { return }
        var exclusive = settings.exclusiveInputUIDs.filter { $0 != uid }
        if enabled { exclusive.append(uid) }
        settings.exclusiveInputUIDs = exclusive
        if wantsEngine { startEngine() }
    }

    func setAutoSwitchToBluetooth(_ enabled: Bool) {
        settings.autoSwitchToBluetooth = enabled
        handleHardwareChange()
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            errorMessage = "Could not change the login item: \(error.localizedDescription)"
        }
        let status = SMAppService.mainApp.status
        launchesAtLogin = status == .enabled
        if enabled, status == .requiresApproval {
            errorMessage = "Approve SpectraEQ under System Settings › General › Login Items."
        }
    }

    // MARK: Metering

    var isMetering: Bool { meterTimer != nil }

    /// Meters only matter while someone can see them.
    func setWindowVisible(_ visible: Bool) {
        guard visible != isMetering else { return }
        guard visible else {
            meterTimer?.invalidate()
            meterTimer = nil
            return
        }
        // Clear the engine's held peaks and the display so nothing from while hidden survives.
        _ = engine.eq.takeLevels()
        meter.levels = LevelSnapshot()
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let snapshot = self.engine.eq.takeLevels() else { return }
                self.meter.levels = snapshot
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    /// Pushes synthetic noise through the equaliser so the self-test has something to draw.
    func feedSelfTestAudio() {
        guard isSelfTest else { return }
        engine.eq.prepare(sampleRate: 48_000, channelCount: 2, maxFrames: 1_024)
        engine.eq.applyImmediately(settings.parameters)
        var pink: Float = 0
        for _ in 0..<40 {
            var block = [Float](repeating: 0, count: 2_048)
            for frame in 0..<1_024 {
                pink = pink * 0.97 + Float.random(in: -0.05...0.05)
                block[frame] = pink
                block[1_024 + frame] = pink
            }
            engine.eq.process(planar: &block, frames: 1_024, channels: 2)
        }
        engineState = .running
    }

    // MARK: Settings plumbing

    private func settingsChanged(from old: AppSettings) {
        if old.parameters != settings.parameters {
            engine.eq.update(settings.parameters)
        }
        if AppState.analyzerConfiguration(from: old) != AppState.analyzerConfiguration(from: settings) {
            spectrum.update(configuration: AppState.analyzerConfiguration(from: settings))
        }
        scheduleSave()
    }

    private func scheduleSave() {
        guard !isSelfTest else { return }
        saveWorkItem?.cancel()
        let snapshot = settings
        let store = self.store
        let work = DispatchWorkItem { store.save(snapshot) }
        saveWorkItem = work
        // Coalesce rapid slider edits into one write.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    static func analyzerConfiguration(from settings: AppSettings) -> SpectrumProcessor.Configuration {
        var configuration = SpectrumProcessor.Configuration()
        configuration.fftSize = settings.fftSize
        configuration.resolution = settings.analyzerResolution
        configuration.window = settings.analyzerWindow
        configuration.tiltDBPerOctave = settings.analyzerTiltDBPerOctave
        configuration.floorDB = settings.analyzerFloorDB
        configuration.ceilingDB = settings.analyzerCeilingDB
        return configuration
    }
}
