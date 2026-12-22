import Foundation
import Testing
@testable import SpectraEQCore

@Suite final class AudioFormatTests {

    @Test func testBitRateMath() {
        let cd = AudioFormatDescriptor(sampleRate: 44_100, format: .int16, channelCount: 2)
        XCTAssertEqual(cd.bitRate, 1_411_200, accuracy: 1)
        XCTAssertEqual(cd.bitRateLabel, "1411 kbps")

        let studio = AudioFormatDescriptor(sampleRate: 96_000, format: .int24, channelCount: 2)
        XCTAssertEqual(studio.bitRate, 4_608_000, accuracy: 1)
        XCTAssertEqual(studio.bitRateLabel, "4608 kbps")

        let extreme = AudioFormatDescriptor(sampleRate: 384_000, format: .float32, channelCount: 8)
        XCTAssertEqual(extreme.bitRate, 98_304_000, accuracy: 1)
        XCTAssertTrue(extreme.bitRateLabel.hasSuffix("Mbps"))
    }

    @Test func testDisplayNames() {
        XCTAssertEqual(
            AudioFormatDescriptor(sampleRate: 44_100, format: .int16).displayName,
            "16-bit · 44.1 kHz · 2 ch"
        )
        XCTAssertEqual(
            AudioFormatDescriptor(sampleRate: 48_000, format: .float32).displayName,
            "32f-bit · 48 kHz · 2 ch"
        )
    }

    @Test func testSampleFormatProperties() {
        XCTAssertEqual(SampleFormat.int24.bitsPerChannel, 24)
        XCTAssertFalse(SampleFormat.int24.isFloat)
        XCTAssertTrue(SampleFormat.float32.isFloat)
        XCTAssertEqual(SampleFormat.int16.theoreticalDynamicRangeDB, 98.08, accuracy: 0.01)
        XCTAssertGreaterThan(SampleFormat.float32.theoreticalDynamicRangeDB, 1_000)
    }

    @Test func testSampleFormatRoundTripFromCoreAudioValues() {
        XCTAssertEqual(SampleFormat.from(bitsPerChannel: 16, isFloat: false), .int16)
        XCTAssertEqual(SampleFormat.from(bitsPerChannel: 20, isFloat: false), .int20)
        XCTAssertEqual(SampleFormat.from(bitsPerChannel: 24, isFloat: false), .int24)
        XCTAssertEqual(SampleFormat.from(bitsPerChannel: 32, isFloat: false), .int32)
        XCTAssertEqual(SampleFormat.from(bitsPerChannel: 32, isFloat: true), .float32)
        XCTAssertNil(SampleFormat.from(bitsPerChannel: 64, isFloat: true))
        XCTAssertNil(SampleFormat.from(bitsPerChannel: 8, isFloat: false))
    }

    @Test func testStandardSampleRateLabels() {
        XCTAssertEqual(StandardSampleRate.r44100.displayName, "44.1 kHz")
        XCTAssertEqual(StandardSampleRate.r48000.displayName, "48 kHz")
        XCTAssertEqual(StandardSampleRate.r176400.displayName, "176.4 kHz")
        XCTAssertEqual(StandardSampleRate.allCases.count, 8)
    }

    private let catalogue: [AudioFormatDescriptor] = [
        .init(sampleRate: 44_100, format: .int16),
        .init(sampleRate: 44_100, format: .int24),
        .init(sampleRate: 48_000, format: .int16),
        .init(sampleRate: 48_000, format: .int24),
        .init(sampleRate: 48_000, format: .float32),
        .init(sampleRate: 96_000, format: .int24),
    ]

    @Test func testFollowingTheDeviceFormatMakesNoRequest() {
        let settings = AudioFormatSettings(requestedSampleRate: 48_000, requestedFormat: .int24, followDeviceFormat: true)
        XCTAssertNil(settings.bestMatch(among: catalogue))
    }

    @Test func testExactFormatMatchIsPreferred() {
        let settings = AudioFormatSettings(requestedSampleRate: 48_000, requestedFormat: .float32, followDeviceFormat: false)
        let match = settings.bestMatch(among: catalogue)
        XCTAssertEqual(match?.sampleRate, 48_000)
        XCTAssertEqual(match?.format, .float32)
    }

    @Test func testFallsBackToTheNearestDepthAtTheRequestedRate() {
        let settings = AudioFormatSettings(requestedSampleRate: 96_000, requestedFormat: .int16, followDeviceFormat: false)
        let match = settings.bestMatch(among: catalogue)
        XCTAssertEqual(match?.sampleRate, 96_000)
        XCTAssertEqual(match?.format, .int24, "96 kHz is only offered as 24-bit")
    }

    @Test func testFallsBackToTheNearestRateAtTheRequestedDepth() {
        let settings = AudioFormatSettings(requestedSampleRate: 192_000, requestedFormat: .float32, followDeviceFormat: false)
        let match = settings.bestMatch(among: catalogue)
        XCTAssertEqual(match?.format, .float32)
        XCTAssertEqual(match?.sampleRate, 48_000)
    }

    @Test func testEmptyCatalogueYieldsNoMatch() {
        let settings = AudioFormatSettings(requestedSampleRate: 48_000, requestedFormat: .int24, followDeviceFormat: false)
        XCTAssertNil(settings.bestMatch(among: []))
    }

    @Test func testSettingsAreCodable() throws {
        let settings = AudioFormatSettings(requestedSampleRate: 96_000, requestedFormat: .int24, followDeviceFormat: false)
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AudioFormatSettings.self, from: data)
        XCTAssertEqual(decoded, settings)
    }
}

@Suite final class ThemeTests {

    @Test func testEveryThemeIsRegisteredAndUnique() {
        XCTAssertGreaterThanOrEqual(Theme.all.count, 8)
        var ids = Set<String>()
        var names = Set<String>()
        for theme in Theme.all {
            XCTAssertTrue(ids.insert(theme.id).inserted, "duplicate theme id \(theme.id)")
            XCTAssertTrue(names.insert(theme.name).inserted, "duplicate theme name \(theme.name)")
            XCTAssertFalse(theme.spectrumGradient.isEmpty, "\(theme.name) has no gradient")
        }
    }

    @Test func testThemeLookupFallsBackToMidnight() {
        XCTAssertEqual(Theme.theme(withID: "nord").id, "nord")
        XCTAssertEqual(Theme.theme(withID: "does-not-exist").id, "midnight")
    }

    /// Hue in degrees (0-360) of an RGBA colour, ignoring alpha.
    private func hue(_ c: RGBA) -> Double {
        let maxC = max(c.red, c.green, c.blue), minC = min(c.red, c.green, c.blue)
        let delta = maxC - minC
        guard delta > 1e-9 else { return 0 }
        var h: Double
        if maxC == c.red {
            h = 60 * ((c.green - c.blue) / delta).truncatingRemainder(dividingBy: 6)
        } else if maxC == c.green {
            h = 60 * ((c.blue - c.red) / delta + 2)
        } else {
            h = 60 * ((c.red - c.green) / delta + 4)
        }
        return h < 0 ? h + 360 : h
    }

    @Test func testParolaIsARedTheme() {
        let parola = Theme.theme(withID: "parola")
        XCTAssertEqual(parola.name, "Parola")
        XCTAssertTrue(parola.isDark)
        // The accent, curve and every gradient stop sit in the red arc (under 25° or over 340°).
        let reds = [parola.accent, parola.curve, parola.postSpectrum] + parola.spectrumGradient
        for colour in reds {
            let h = hue(colour)
            XCTAssertTrue(h < 25 || h > 340, "Parola colour hue \(h) is not red")
        }
        // The background is tinted red too, not neutral grey.
        XCTAssertGreaterThan(parola.background.red, parola.background.green * 2)
        XCTAssertGreaterThan(parola.background.red, parola.background.blue * 2)
    }

    @Test func testEmberFamilyStaysInRedOrangeYellow() {
        for id in ["ember", "wildfire", "citrus"] {
            let theme = Theme.theme(withID: id)
            // The warm arc: red through orange to yellow, before green starts at 90°.
            let colours = [theme.accent, theme.curve, theme.postSpectrum] + theme.spectrumGradient
            for colour in colours {
                let h = hue(colour)
                XCTAssertTrue(h < 65 || h > 345, "\(theme.name) colour hue \(h) is outside red/orange/yellow")
            }
        }
    }

    @Test func testMulticolourThemesSpanSeveralHues() {
        for id in ["prism", "aurora", "sunset"] {
            let theme = Theme.theme(withID: id)
            XCTAssertGreaterThanOrEqual(theme.spectrumGradient.count, 5, "\(theme.name) needs a multi-stop palette")
            // Count distinct 30-degree hue buckets among the saturated stops.
            let buckets = Set(theme.spectrumGradient
                .filter { hue($0) >= 0 && max($0.red, $0.green, $0.blue) - min($0.red, $0.green, $0.blue) > 0.2 }
                .map { Int(hue($0) / 30) })
            XCTAssertGreaterThanOrEqual(buckets.count, 4, "\(theme.name) spans only \(buckets.count) hue families")
        }
        // Prism is the full rainbow: at least six distinct hue families.
        let prismBuckets = Set(Theme.prism.spectrumGradient.map { Int(hue($0) / 30) })
        XCTAssertGreaterThanOrEqual(prismBuckets.count, 6)
    }

    @Test func testGradientStopsInterpolateAcrossEveryTheme() {
        for theme in Theme.all {
            // Sampling the gradient across its length must never leave the stop colours' range.
            for step in 0...10 {
                let colour = theme.gradientColor(at: Double(step) / 10)
                XCTAssertTrue(colour.red.isFinite && colour.alpha >= 0 && colour.alpha <= 1)
            }
        }
    }

    @Test func testLightAndDarkThemesBothExist() {
        XCTAssertTrue(Theme.all.contains { $0.isDark })
        XCTAssertTrue(Theme.all.contains { !$0.isDark })
        XCTAssertTrue(Theme.solarizedLight.isDark == false)
        XCTAssertTrue(Theme.midnight.isDark)
    }

    @Test func testThemesHaveReadableContrast() {
        for theme in Theme.all {
            let delta = abs(theme.text.luminance - theme.background.luminance)
            XCTAssertGreaterThan(delta, 0.4, "\(theme.name) text is hard to read on its background")
        }
    }

    @Test func testHexInitialiser() {
        let colour = RGBA(hex: 0xFF8000)
        XCTAssertEqual(colour.red, 1.0, accuracy: 1e-9)
        XCTAssertEqual(colour.green, 128.0 / 255.0, accuracy: 1e-9)
        XCTAssertEqual(colour.blue, 0, accuracy: 1e-9)
        XCTAssertEqual(colour.alpha, 1, accuracy: 1e-9)
    }

    @Test func testBlending() {
        let black = RGBA(0, 0, 0)
        let white = RGBA(1, 1, 1)
        XCTAssertEqual(black.blended(with: white, amount: 0.5).red, 0.5, accuracy: 1e-9)
        XCTAssertEqual(black.blended(with: white, amount: -1).red, 0, accuracy: 1e-9)
        XCTAssertEqual(black.blended(with: white, amount: 2).red, 1, accuracy: 1e-9)
    }

    @Test func testGradientSamplingCoversTheWholeRange() {
        for theme in Theme.all {
            let start = theme.gradientColor(at: 0)
            let end = theme.gradientColor(at: 1)
            XCTAssertEqual(start, theme.spectrumGradient.first!)
            XCTAssertEqual(end, theme.spectrumGradient.last!)
            // Out-of-range positions clamp rather than crash.
            XCTAssertEqual(theme.gradientColor(at: -5), start)
            XCTAssertEqual(theme.gradientColor(at: 5), end)
        }
    }

    @Test func testAnalyzerStyleAndDisplayModeCoverage() {
        XCTAssertEqual(AnalyzerStyle.allCases.count, 6)
        for style in AnalyzerStyle.allCases {
            XCTAssertFalse(style.displayName.isEmpty)
            XCTAssertFalse(style.symbolName.isEmpty)
        }
        XCTAssertTrue(SpectrumDisplayMode.both.showsPre)
        XCTAssertTrue(SpectrumDisplayMode.both.showsPost)
        XCTAssertTrue(SpectrumDisplayMode.preOnly.showsPre)
        XCTAssertFalse(SpectrumDisplayMode.preOnly.showsPost)
        XCTAssertFalse(SpectrumDisplayMode.off.showsPre)
        XCTAssertFalse(SpectrumDisplayMode.off.showsPost)
    }

    @Test func testThemeIsCodable() throws {
        let data = try JSONEncoder().encode(Theme.dracula)
        let decoded = try JSONDecoder().decode(Theme.self, from: data)
        XCTAssertEqual(decoded, Theme.dracula)
    }
}

@Suite final class ProfileLibraryTests {
    private var root: URL!
    private var bundled: URL!
    private var support: URL!
    private var library: ProfileLibrary!

    /// swift-testing builds a fresh suite instance per test, so this is the setUp equivalent.
    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpectraEQTests-\(UUID().uuidString)", isDirectory: true)
        bundled = root.appendingPathComponent("Resources/Profiles", isDirectory: true)
        support = root.appendingPathComponent("Support", isDirectory: true)
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        library = ProfileLibrary(bundledDirectory: bundled, supportDirectory: support)
    }

    deinit {
        if let root, FileManager.default.fileExists(atPath: root.path) {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func writeProfile(name: String, category: String, gain: Double = 3.0) throws -> URL {
        let directory = bundled.appendingPathComponent(category, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(name).txt")
        let text = """
        Preamp: -\(abs(gain)) dB
        Filter 1: ON PK Fc 105 Hz Gain \(gain) dB Q 0.70
        Filter 2: ON PK Fc 2000 Hz Gain -2.0 dB Q 1.20
        """
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func testLoadsBuiltInPresetsEvenWithNoFilesOnDisk() {
        library.reload()
        XCTAssertEqual(library.builtIn.count, BuiltInPresets.all.count)
        XCTAssertTrue(library.autoEq.isEmpty)
        XCTAssertTrue(library.imported.isEmpty)
        XCTAssertTrue(library.userPresets.isEmpty)
        XCTAssertTrue(library.loadWarnings.isEmpty)
    }

    @Test func testLoadsBundledProfilesAndUsesTheFolderAsCategory() throws {
        _ = try writeProfile(name: "Sennheiser HD 600", category: "Over-Ear")
        _ = try writeProfile(name: "Moondrop Blessing 2", category: "In-Ear")
        _ = try writeProfile(name: "AKG K371", category: "Over-Ear")
        library.reload()

        XCTAssertEqual(library.autoEq.count, 3)
        XCTAssertEqual(library.autoEq.first { $0.name == "AKG K371" }?.category, "Over-Ear")
        XCTAssertEqual(library.autoEq.first { $0.name == "Moondrop Blessing 2" }?.category, "In-Ear")
        XCTAssertTrue(library.loadWarnings.isEmpty)

        let titles = library.groups.map(\.title)
        XCTAssertTrue(titles.contains("Built-in"))
        XCTAssertTrue(titles.contains("Over-Ear"))
        XCTAssertTrue(titles.contains("In-Ear"))
    }

    @Test func testStripsAutoEqFilenameSuffixes() throws {
        _ = try writeProfile(name: "Focal Clear ParametricEQ", category: "Over-Ear")
        library.reload()
        XCTAssertEqual(library.autoEq.first?.name, "Focal Clear")
    }

    @Test func testBadFilesBecomeWarningsRatherThanFailures() throws {
        _ = try writeProfile(name: "Good One", category: "Over-Ear")
        let directory = bundled.appendingPathComponent("Over-Ear", isDirectory: true)
        try "this is not a profile".write(
            to: directory.appendingPathComponent("Broken.txt"), atomically: true, encoding: .utf8
        )
        library.reload()

        XCTAssertEqual(library.autoEq.count, 1)
        XCTAssertEqual(library.loadWarnings.count, 1)
        XCTAssertTrue(library.loadWarnings[0].contains("Broken.txt"))
    }

    @Test func testDuplicateNamesGetDistinctIdentifiers() throws {
        _ = try writeProfile(name: "Same Name", category: "Over-Ear")
        _ = try writeProfile(name: "Same Name", category: "In-Ear")
        library.reload()
        XCTAssertEqual(library.autoEq.count, 2)
        XCTAssertEqual(Set(library.autoEq.map(\.id)).count, 2)
    }

    @Test func testImportCopiesTheFileAndRegistersTheProfile() throws {
        let source = root.appendingPathComponent("External Headphone.txt")
        try """
        Preamp: -5.0 dB
        Filter 1: ON LSC Fc 105 Hz Gain 5.0 dB Q 0.70
        Filter 2: ON PK Fc 3000 Hz Gain -3.0 dB Q 2.00
        """.write(to: source, atomically: true, encoding: .utf8)

        library.reload()
        let imported = try library.importProfile(from: source)

        XCTAssertEqual(imported.name, "External Headphone")
        XCTAssertEqual(imported.origin, .imported)
        XCTAssertEqual(imported.preampDB, -5.0, accuracy: 1e-9)
        XCTAssertEqual(imported.bands[0].type, .lowShelf)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: library.importedDirectory.appendingPathComponent("External Headphone.txt").path
        ))
        XCTAssertEqual(library.imported.count, 1)

        // A fresh library instance must see it on disk.
        let reloaded = ProfileLibrary(bundledDirectory: bundled, supportDirectory: support)
        reloaded.reload()
        XCTAssertEqual(reloaded.imported.count, 1)
        XCTAssertEqual(reloaded.imported[0].name, "External Headphone")
    }

    @Test func testImportingTwiceKeepsBothCopies() throws {
        let source = root.appendingPathComponent("Dup.txt")
        try "Filter 1: ON PK Fc 1000 Hz Gain 2 dB Q 1".write(to: source, atomically: true, encoding: .utf8)
        library.reload()
        _ = try library.importProfile(from: source)
        _ = try library.importProfile(from: source)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: library.importedDirectory.appendingPathComponent("Dup.txt").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: library.importedDirectory.appendingPathComponent("Dup 2.txt").path
        ))
    }

    @Test func testDeletingASecondCopyLeavesTheFirst() throws {
        let source = root.appendingPathComponent("Dup.txt")
        try "Filter 1: ON PK Fc 1000 Hz Gain 2 dB Q 1".write(to: source, atomically: true, encoding: .utf8)
        library.reload()
        _ = try library.importProfile(from: source)
        let second = try library.importProfile(from: source)
        try library.delete(second)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: library.importedDirectory.appendingPathComponent("Dup.txt").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: library.importedDirectory.appendingPathComponent("Dup 2.txt").path
        ))
    }

    @Test func testImportRejectsInvalidFilesWithoutWritingAnything() throws {
        let source = root.appendingPathComponent("Nonsense.txt")
        try "nothing useful in here".write(to: source, atomically: true, encoding: .utf8)
        library.reload()

        XCTAssertThrowsError(try library.importProfile(from: source))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: library.importedDirectory.appendingPathComponent("Nonsense.txt").path
        ))
        XCTAssertTrue(library.imported.isEmpty)
    }

    @Test func testImportAcceptsGraphicEQFiles() throws {
        var points: [String] = []
        for index in 0..<30 {
            let frequency = 20.0 * pow(1000.0, Double(index) / 29.0)
            points.append(String(format: "%.0f %.1f", frequency, frequency < 300 ? 5.0 : -1.0))
        }
        let source = root.appendingPathComponent("Graphic Headphone.txt")
        try ("GraphicEQ: " + points.joined(separator: "; ")).write(to: source, atomically: true, encoding: .utf8)

        library.reload()
        let imported = try library.importProfile(from: source)
        XCTAssertEqual(imported.name, "Graphic Headphone")
        XCTAssertGreaterThan(imported.activeBandCount, 0)
    }

    @Test func testSaveAndDeleteUserPresets() throws {
        library.reload()
        var profile = EQProfile(name: "My Tuning", bands: EQBand.defaultBands())
        profile.bands[0].gainDB = 4
        profile.preampDB = -4

        let saved = try library.saveUserPreset(profile)
        XCTAssertEqual(saved.origin, .user)
        XCTAssertTrue(saved.id.hasPrefix("user."))
        XCTAssertEqual(library.userPresets.count, 1)

        let reloaded = ProfileLibrary(bundledDirectory: bundled, supportDirectory: support)
        reloaded.reload()
        XCTAssertEqual(reloaded.userPresets.count, 1)
        XCTAssertEqual(reloaded.userPresets[0].name, "My Tuning")
        XCTAssertEqual(reloaded.userPresets[0].bands[0].gainDB, 4, accuracy: 1e-9)

        try reloaded.delete(reloaded.userPresets[0])
        XCTAssertTrue(reloaded.userPresets.isEmpty)

        let afterDelete = ProfileLibrary(bundledDirectory: bundled, supportDirectory: support)
        afterDelete.reload()
        XCTAssertTrue(afterDelete.userPresets.isEmpty)
    }

    @Test func testSavingTheSameNameOverwritesRatherThanDuplicating() throws {
        library.reload()
        var profile = EQProfile(name: "Overwrite Me", bands: EQBand.defaultBands())
        _ = try library.saveUserPreset(profile)
        profile.bands[0].gainDB = 9
        _ = try library.saveUserPreset(profile)
        XCTAssertEqual(library.userPresets.count, 1)
        XCTAssertEqual(library.userPresets[0].bands[0].gainDB, 9, accuracy: 1e-9)
    }

    @Test func testBuiltInProfilesCannotBeDeleted() throws {
        library.reload()
        let count = library.builtIn.count
        try library.delete(EQProfile.flat)
        XCTAssertEqual(library.builtIn.count, count)
        XCTAssertFalse(ProfileOrigin.builtIn.isDeletable)
        XCTAssertFalse(ProfileOrigin.autoEq.isDeletable)
        XCTAssertTrue(ProfileOrigin.imported.isDeletable)
        XCTAssertTrue(ProfileOrigin.user.isDeletable)
    }

    @Test func testExportWritesParsableText() throws {
        library.reload()
        let destination = root.appendingPathComponent("exported.txt")
        try library.export(BuiltInPresets.all[1], to: destination)

        let text = try String(contentsOf: destination, encoding: .utf8)
        let reparsed = try ParametricEQText.parse(text, name: "Round")
        XCTAssertEqual(reparsed.bands.count, EQEngine.bandCount)
    }

    @Test func testSearchMatchesNamesAndCategories() throws {
        _ = try writeProfile(name: "Sennheiser HD 600", category: "Over-Ear")
        _ = try writeProfile(name: "Sennheiser HD 650", category: "Over-Ear")
        _ = try writeProfile(name: "Moondrop Blessing 2", category: "In-Ear")
        library.reload()

        XCTAssertEqual(library.search("sennheiser").count, 2)
        XCTAssertEqual(library.search("hd 650").count, 1)
        XCTAssertEqual(library.search("moondrop blessing").count, 1)
        XCTAssertTrue(library.search("in-ear").contains { $0.name == "Moondrop Blessing 2" })
        XCTAssertTrue(library.search("zzzz").isEmpty)
        // An empty query returns a capped slice of everything.
        XCTAssertFalse(library.search("").isEmpty)
    }

    @Test func testProfileLookupByIdentifier() {
        library.reload()
        let flat = library.profile(withID: "builtin.flat")
        XCTAssertEqual(flat?.name, "Flat")
        XCTAssertNil(library.profile(withID: "nope"))
    }

    @Test func testSanitisationKeepsPathsInsideTheLibrary() throws {
        library.reload()
        let profile = EQProfile(name: "../../escape attempt", bands: EQBand.defaultBands())
        let saved = try library.saveUserPreset(profile)
        XCTAssertEqual(library.userPresets.count, 1)
        XCTAssertEqual(saved.name, "../../escape attempt")

        let contents = try FileManager.default.contentsOfDirectory(
            at: library.presetsDirectory, includingPropertiesForKeys: nil
        )
        XCTAssertEqual(contents.count, 1)
        // The written file must live directly inside the presets folder.
        XCTAssertEqual(
            contents[0].deletingLastPathComponent().standardizedFileURL,
            library.presetsDirectory.standardizedFileURL
        )
    }
}
