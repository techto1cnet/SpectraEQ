import Foundation
import SpectraEQAudio
import SpectraEQCore

/// Everything the app persists between launches.
struct AppSettings: Codable, Equatable {
    // Equaliser
    var bands: [EQBand] = EQBand.defaultBands()
    var preampDB: Double = 0
    /// Output level in decibels (0 dB = unity), moved in 1 dB steps.
    var outputBoostDB: Double = OutputBoost.unityDB
    var isBypassed: Bool = false
    var limiterEnabled: Bool = true
    var autoPreamp: Bool = true
    var selectedProfileID: String? = EQProfile.flat.id
    /// Stereo balance: -1 is left only, 0 is centered, +1 is right only.
    var balance: Double = 0

    // Appearance
    var faceplate: Faceplate = .silver
    var meterFace: MeterFace = .cream
    var themeID: String = Theme.dial.id
    var analyzerStyle: AnalyzerStyle = .gradientBars
    var analyzerResolution: AnalyzerResolution = .octaveTwelfth
    var analyzerWindow: AnalyzerWindow = .hann
    var spectrumDisplayMode: SpectrumDisplayMode = .both
    var showPeakHold: Bool = true
    var showResponseCurve: Bool = true
    var analyzerTiltDBPerOctave: Double = 3.0
    var analyzerFloorDB: Double = -96
    var analyzerCeilingDB: Double = 6
    var fftSize: Int = 4_096
    /// Vertical half-range of the EQ curve plot, in decibels.
    var curveRangeDB: Double = 18

    // Audio
    var outputDeviceUID: String?
    var followSystemDefaultDevice: Bool = true
    var formatSettings = AudioFormatSettings()
    var startEngineOnLaunch: Bool = true
    /// Let a Bluetooth system default override a pinned output while it is connected.
    var autoSwitchToBluetooth: Bool = true
    /// Extra input device mixed in ahead of the equaliser.
    var inputSourceUID: String?
    /// Input sources that SpectraEQ takes exclusively (Core Audio hog mode) while it runs.
    var exclusiveInputUIDs: [String] = []

    // Background
    var hideDockIconInBackground: Bool = true
    var openWindowOnLaunch: Bool = true

    var theme: Theme { Theme.theme(withID: themeID) }

    /// Whether the selected input source is held exclusively.
    var inputSourceIsExclusive: Bool {
        guard let inputSourceUID else { return false }
        return exclusiveInputUIDs.contains(inputSourceUID)
    }

    var parameters: EQParameters {
        EQParameters(
            bands: bands,
            preampDB: preampDB,
            outputBoostDB: outputBoostDB,
            isBypassed: isBypassed,
            limiterEnabled: limiterEnabled,
            balance: balance
        )
    }

    /// Tolerant decoding so a settings file from an older build never blocks launch.
    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func decode<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decode(T.self, forKey: key)) ?? fallback
        }
        let defaults = AppSettings()

        bands = EQParameters.normalised(decode(.bands, defaults.bands))
        preampDB = min(decode(.preampDB, defaults.preampDB), EQParameters.maxPreampDB)
        // Builds 1.2-1.3 stored the boost as a percentage of unity; convert it to the nearest dB.
        let legacy = try? decoder.container(keyedBy: LegacyKeys.self)
        if !container.contains(.outputBoostDB),
           let percent = try? legacy?.decodeIfPresent(Double.self, forKey: .outputBoostPercent) {
            outputBoostDB = OutputBoost.decibels(forLegacyPercent: percent)
        } else {
            outputBoostDB = OutputBoost.snapped(decode(.outputBoostDB, defaults.outputBoostDB))
        }
        isBypassed = decode(.isBypassed, defaults.isBypassed)
        limiterEnabled = decode(.limiterEnabled, defaults.limiterEnabled)
        autoPreamp = decode(.autoPreamp, defaults.autoPreamp)
        selectedProfileID = try? container.decodeIfPresent(String.self, forKey: .selectedProfileID)
        balance = min(max(decode(.balance, defaults.balance), -1), 1)

        faceplate = decode(.faceplate, defaults.faceplate)
        meterFace = decode(.meterFace, defaults.meterFace)
        // Settings saved before the analog front panel start on its matching dial colours.
        themeID = container.contains(.faceplate) ? decode(.themeID, defaults.themeID) : defaults.themeID
        analyzerStyle = decode(.analyzerStyle, defaults.analyzerStyle)
        analyzerResolution = decode(.analyzerResolution, defaults.analyzerResolution)
        analyzerWindow = decode(.analyzerWindow, defaults.analyzerWindow)
        spectrumDisplayMode = decode(.spectrumDisplayMode, defaults.spectrumDisplayMode)
        showPeakHold = decode(.showPeakHold, defaults.showPeakHold)
        showResponseCurve = decode(.showResponseCurve, defaults.showResponseCurve)
        analyzerTiltDBPerOctave = decode(.analyzerTiltDBPerOctave, defaults.analyzerTiltDBPerOctave)
        analyzerFloorDB = decode(.analyzerFloorDB, defaults.analyzerFloorDB)
        analyzerCeilingDB = decode(.analyzerCeilingDB, defaults.analyzerCeilingDB)
        fftSize = decode(.fftSize, defaults.fftSize)
        curveRangeDB = decode(.curveRangeDB, defaults.curveRangeDB)

        outputDeviceUID = try? container.decodeIfPresent(String.self, forKey: .outputDeviceUID)
        followSystemDefaultDevice = decode(.followSystemDefaultDevice, defaults.followSystemDefaultDevice)
        formatSettings = decode(.formatSettings, defaults.formatSettings)
        startEngineOnLaunch = decode(.startEngineOnLaunch, defaults.startEngineOnLaunch)
        autoSwitchToBluetooth = decode(.autoSwitchToBluetooth, defaults.autoSwitchToBluetooth)
        inputSourceUID = try? container.decodeIfPresent(String.self, forKey: .inputSourceUID)
        exclusiveInputUIDs = decode(.exclusiveInputUIDs, defaults.exclusiveInputUIDs)
        hideDockIconInBackground = decode(.hideDockIconInBackground, defaults.hideDockIconInBackground)
        openWindowOnLaunch = decode(.openWindowOnLaunch, defaults.openWindowOnLaunch)

        // Repair values that would break the analyser.
        if analyzerCeilingDB <= analyzerFloorDB {
            analyzerFloorDB = defaults.analyzerFloorDB
            analyzerCeilingDB = defaults.analyzerCeilingDB
        }
        fftSize = min(max(fftSize, 512), 8_192)
        curveRangeDB = min(max(curveRangeDB, 6), 30)
    }
}

/// Keys that older builds wrote and that are no longer stored.
private enum LegacyKeys: String, CodingKey {
    case outputBoostPercent
}

/// Reads and writes `AppSettings` as JSON in Application Support.
struct SettingsStore {
    let url: URL

    static func defaultURL(supportDirectory: URL) -> URL {
        supportDirectory.appendingPathComponent("settings.json")
    }

    func load() -> AppSettings {
        guard let data = try? Data(contentsOf: url) else { return AppSettings() }
        do {
            return try JSONDecoder().decode(AppSettings.self, from: data)
        } catch {
            audioLog.error("settings could not be read, starting fresh: \(error.localizedDescription, privacy: .public)")
            return AppSettings()
        }
    }

    func save(_ settings: AppSettings) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(settings).write(to: url, options: .atomic)
        } catch {
            audioLog.error("settings could not be saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}
