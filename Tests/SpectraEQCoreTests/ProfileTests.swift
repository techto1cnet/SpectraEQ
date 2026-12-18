import Foundation
import Testing
@testable import SpectraEQCore

/// Covers the AutoEq `ParametricEQ.txt` reader/writer and the graphic-EQ fitter.
@Suite final class ProfileTests {

    // MARK: ParametricEQ.txt

    /// Verbatim shape of an AutoEq result file.
    private let autoEqSample = """
    Preamp: -6.8 dB
    Filter 1: ON PK Fc 21 Hz Gain 5.3 dB Q 0.72
    Filter 2: ON PK Fc 105 Hz Gain -2.0 dB Q 0.70
    Filter 3: ON PK Fc 1038 Hz Gain -1.4 dB Q 1.33
    Filter 4: ON PK Fc 2101 Hz Gain 3.5 dB Q 1.42
    Filter 5: ON PK Fc 3200 Hz Gain -4.1 dB Q 2.10
    Filter 6: ON PK Fc 5500 Hz Gain 2.2 dB Q 1.80
    Filter 7: ON PK Fc 7800 Hz Gain -3.3 dB Q 3.00
    Filter 8: ON PK Fc 10000 Hz Gain 1.9 dB Q 1.10
    Filter 9: ON PK Fc 13000 Hz Gain -2.6 dB Q 2.40
    Filter 10: ON PK Fc 16000 Hz Gain 4.0 dB Q 0.90
    """

    @Test func testParsesAnAutoEqFile() throws {
        let profile = try ParametricEQText.parse(autoEqSample, name: "Sennheiser HD 600", category: "Over-Ear", origin: .autoEq)

        XCTAssertEqual(profile.name, "Sennheiser HD 600")
        XCTAssertEqual(profile.category, "Over-Ear")
        XCTAssertEqual(profile.origin, .autoEq)
        XCTAssertEqual(profile.preampDB, -6.8, accuracy: 1e-9)
        XCTAssertEqual(profile.bands.count, EQEngine.bandCount)

        XCTAssertEqual(profile.bands[0].frequency, 21, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].gainDB, 5.3, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].q, 0.72, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].type, .peak)
        XCTAssertTrue(profile.bands[0].isEnabled)

        XCTAssertEqual(profile.bands[9].frequency, 16_000, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[9].gainDB, 4.0, accuracy: 1e-9)
    }

    @Test func testParsesShelfTokens() throws {
        let text = """
        Preamp: -3.0 dB
        Filter 1: ON LSC Fc 105 Hz Gain 5.0 dB Q 0.70
        Filter 2: ON HSC Fc 10000 Hz Gain -2.5 dB Q 0.71
        Filter 3: ON LS Fc 80 Hz Gain 2.0 dB Q 0.70
        Filter 4: ON HS Fc 8000 Hz Gain 1.0 dB Q 0.70
        """
        let profile = try ParametricEQText.parse(text, name: "Shelves")
        XCTAssertEqual(profile.bands[0].type, .lowShelf)
        XCTAssertEqual(profile.bands[1].type, .highShelf)
        XCTAssertEqual(profile.bands[2].type, .lowShelf)
        XCTAssertEqual(profile.bands[3].type, .highShelf)
        XCTAssertEqual(profile.bands[1].gainDB, -2.5, accuracy: 1e-9)
    }

    @Test func testParsesFixedSlopeShelvesWithoutQ() throws {
        // Equalizer APO's alternative spelling carries a slope instead of a Q.
        let text = """
        Preamp: 0 dB
        Filter 1: ON LS 6dB Fc 100 Hz Gain 3.0 dB
        Filter 2: ON HS 12dB Fc 9000 Hz Gain -2.0 dB
        """
        let profile = try ParametricEQText.parse(text, name: "Slopes")
        XCTAssertEqual(profile.bands[0].type, .lowShelf)
        XCTAssertEqual(profile.bands[0].frequency, 100, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].gainDB, 3.0, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].q, 0.7071, accuracy: 1e-4)
        XCTAssertEqual(profile.bands[1].type, .highShelf)
        XCTAssertEqual(profile.bands[1].gainDB, -2.0, accuracy: 1e-9)
    }

    @Test func testParsesPassAndNotchShapes() throws {
        let text = """
        Preamp: 0 dB
        Filter 1: ON HPQ Fc 30 Hz Q 0.71
        Filter 2: ON LPQ Fc 18000 Hz Q 0.71
        Filter 3: ON NO Fc 60 Hz Q 12.0
        Filter 4: ON AP Fc 500 Hz Q 1.0
        Filter 5: ON BP Fc 1000 Hz Q 2.0
        """
        let profile = try ParametricEQText.parse(text, name: "Shapes")
        XCTAssertEqual(profile.bands[0].type, .highPass)
        XCTAssertEqual(profile.bands[1].type, .lowPass)
        XCTAssertEqual(profile.bands[2].type, .notch)
        XCTAssertEqual(profile.bands[3].type, .allPass)
        XCTAssertEqual(profile.bands[4].type, .bandPass)
        XCTAssertEqual(profile.bands[2].q, 12.0, accuracy: 1e-9)
    }

    @Test func testIgnoresDisabledAndPlaceholderLines() throws {
        let text = """
        Preamp: -1.0 dB
        Filter 1: ON PK Fc 100 Hz Gain 3.0 dB Q 1.00
        Filter 2: OFF None
        Filter 3: OFF PK Fc 500 Hz Gain 2.0 dB Q 1.00
        Filter 4: None
        """
        let profile = try ParametricEQText.parse(text, name: "Mixed")
        // "OFF None" and bare "None" are dropped; "OFF PK" is kept but disabled.
        let described = profile.bands.prefix(2)
        XCTAssertEqual(described[0].frequency, 100, accuracy: 1e-9)
        XCTAssertTrue(described[0].isEnabled)
        XCTAssertEqual(described[1].frequency, 500, accuracy: 1e-9)
        XCTAssertFalse(described[1].isEnabled)
    }

    @Test func testToleratesCommentsBlankLinesAndStrayMetadata() throws {
        let text = """
        # AutoEq preset for Example Headphone
        ; another comment style

        Preamp: -4.5 dB

        Filter 1: ON PK Fc 120 Hz Gain -2.0 dB Q 1.00   # low mud
        Some unexpected metadata line
        Filter 2: ON PK Fc 2000 Hz Gain 3.0 dB Q 1.20
        """
        let profile = try ParametricEQText.parse(text, name: "Commented")
        XCTAssertEqual(profile.preampDB, -4.5, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].gainDB, -2.0, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[1].frequency, 2_000, accuracy: 1e-9)
        XCTAssertNotNil(profile.notes)
        XCTAssertTrue(profile.notes!.contains("unexpected metadata"))
    }

    @Test func testToleratesAlternativePunctuation() throws {
        let text = """
        Preamp: -2 dB
        Filter 1: ON PK Fc: 150 Hz Gain: -3 dB Q: 1.5
        Filter 2: ON PK Fc=400Hz Gain=2dB Q=0.8
        """
        let profile = try ParametricEQText.parse(text, name: "Punctuation")
        XCTAssertEqual(profile.bands[0].frequency, 150, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].gainDB, -3, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].q, 1.5, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[1].frequency, 400, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[1].gainDB, 2, accuracy: 1e-9)
    }

    @Test func testDerivesPreampWhenTheFileOmitsIt() throws {
        let text = """
        Filter 1: ON PK Fc 1000 Hz Gain 8.0 dB Q 1.00
        """
        let profile = try ParametricEQText.parse(text, name: "No preamp")
        XCTAssertEqual(profile.preampDB, -8.0, accuracy: 0.25)
    }

    @Test func testClampsOutOfRangeValues() throws {
        let text = """
        Preamp: 0 dB
        Filter 1: ON PK Fc 5 Hz Gain 99 dB Q 400
        Filter 2: ON PK Fc 48000 Hz Gain -99 dB Q 0.001
        """
        let profile = try ParametricEQText.parse(text, name: "Extremes")
        XCTAssertEqual(profile.bands[0].frequency, BiquadDesign.minFrequency, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].gainDB, BiquadDesign.maxGainDB, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[0].q, BiquadDesign.maxQ, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[1].frequency, BiquadDesign.maxFrequency, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[1].gainDB, BiquadDesign.minGainDB, accuracy: 1e-9)
        XCTAssertEqual(profile.bands[1].q, BiquadDesign.minQ, accuracy: 1e-9)
    }

    @Test func testKeepsTheMostSignificantBandsWhenAFileHasMoreThanTen() throws {
        var lines = ["Preamp: -5.0 dB"]
        // Fifteen filters, with the strongest gains in the middle.
        let gains = [0.2, 0.3, 9.0, 0.4, 8.0, 0.1, 7.0, 0.5, 6.5, 0.6, 6.0, 0.7, 5.5, 0.8, 5.0]
        for (index, gain) in gains.enumerated() {
            lines.append("Filter \(index + 1): ON PK Fc \(100 * (index + 1)) Hz Gain \(gain) dB Q 1.00")
        }
        let profile = try ParametricEQText.parse(lines.joined(separator: "\n"), name: "Too many")

        XCTAssertEqual(profile.bands.count, EQEngine.bandCount)
        let keptGains = profile.bands.map(\.gainDB)
        XCTAssertTrue(keptGains.contains(9.0))
        XCTAssertTrue(keptGains.contains(5.0))
        XCTAssertFalse(keptGains.contains(0.1), "the least significant filters should be dropped")
        // File order is preserved among the survivors.
        let frequencies = profile.bands.map(\.frequency)
        XCTAssertEqual(frequencies, frequencies.sorted())
    }

    // MARK: Errors

    @Test func testRejectsEmptyInput() {
        XCTAssertThrowsError(try ParametricEQText.parse("   \n\n ", name: "Empty")) { error in
            XCTAssertEqual(error as? ProfileParseError, .empty)
        }
    }

    @Test func testRejectsFilesWithNoFilters() {
        XCTAssertThrowsError(try ParametricEQText.parse("Preamp: -3 dB\njust prose here", name: "Prose")) { error in
            XCTAssertEqual(error as? ProfileParseError, .noFilters)
        }
    }

    @Test func testRejectsUnknownFilterTypes() {
        let text = "Filter 1: ON XYZ Fc 100 Hz Gain 3 dB Q 1"
        XCTAssertThrowsError(try ParametricEQText.parse(text, name: "Bad type")) { error in
            guard case .unknownFilterType(_, let token)? = error as? ProfileParseError else {
                return XCTFail("expected unknownFilterType, got \(error)")
            }
            XCTAssertEqual(token, "XYZ")
        }
    }

    @Test func testRejectsFilterLinesWithNoFrequency() {
        let text = "Filter 1: ON PK Gain 3 dB Q 1"
        XCTAssertThrowsError(try ParametricEQText.parse(text, name: "No Fc")) { error in
            guard case .malformedFilterLine? = error as? ProfileParseError else {
                return XCTFail("expected malformedFilterLine, got \(error)")
            }
        }
    }

    @Test func testErrorsCarryReadableDescriptions() {
        XCTAssertNotNil(ProfileParseError.empty.errorDescription)
        XCTAssertNotNil(ProfileParseError.noFilters.errorDescription)
        XCTAssertNotNil(ProfileParseError.malformedFilterLine(line: 3, text: "x").errorDescription)
        XCTAssertNotNil(ProfileParseError.unknownFilterType(line: 3, token: "x").errorDescription)
        XCTAssertNotNil(ProfileParseError.unreadableEncoding.errorDescription)
    }

    // MARK: Round trip

    @Test func testSerializeParseRoundTripIsLossless() throws {
        let original = try ParametricEQText.parse(autoEqSample, name: "Round Trip")
        let text = ParametricEQText.serialize(original)
        let reparsed = try ParametricEQText.parse(text, name: "Round Trip")

        XCTAssertEqual(reparsed.preampDB, original.preampDB, accuracy: 0.05)
        XCTAssertEqual(reparsed.bands.count, original.bands.count)
        for index in original.bands.indices {
            XCTAssertEqual(reparsed.bands[index].type, original.bands[index].type)
            XCTAssertEqual(reparsed.bands[index].isEnabled, original.bands[index].isEnabled)
            XCTAssertEqual(reparsed.bands[index].frequency, original.bands[index].frequency, accuracy: 0.5)
            XCTAssertEqual(reparsed.bands[index].gainDB, original.bands[index].gainDB, accuracy: 0.05)
            XCTAssertEqual(reparsed.bands[index].q, original.bands[index].q, accuracy: 0.005)
        }
    }

    @Test func testSerializedOutputIsValidAutoEqSyntax() throws {
        let profile = try ParametricEQText.parse(autoEqSample, name: "Syntax")
        let text = ParametricEQText.serialize(profile)
        XCTAssertTrue(text.contains("Preamp:"))
        for line in text.split(separator: "\n") where line.hasPrefix("Filter") {
            XCTAssertTrue(line.contains("Fc"), "missing Fc in: \(line)")
            XCTAssertTrue(line.contains("Hz"), "missing Hz in: \(line)")
            XCTAssertTrue(line.contains("Q"), "missing Q in: \(line)")
        }
    }

    @Test func testTextDecodingHandlesCommonEncodings() throws {
        let sample = "Preamp: -1 dB\nFilter 1: ON PK Fc 100 Hz Gain 1 dB Q 1\n"
        try XCTAssertEqual(ParametricEQText.decode(data: Data(sample.utf8)), sample)
        let utf16 = sample.data(using: .utf16)!
        try XCTAssertTrue(ParametricEQText.decode(data: utf16).contains("Preamp"))
        let latin1 = "Preamp: -1 dB\nFilter 1: ON PK Fc 100 Hz Gain 1 dB Q 1 # caf\u{e9}\n".data(using: .isoLatin1)!
        try XCTAssertTrue(ParametricEQText.decode(data: latin1).contains("Filter 1"))
    }

    @Test func testStableIdentifierIsSlugLike() {
        XCTAssertEqual(ParametricEQText.stableIdentifier(for: "Sennheiser HD 600"), "sennheiser-hd-600")
        XCTAssertEqual(ParametricEQText.stableIdentifier(for: "  Moondrop  Blessing 2: Dusk "), "moondrop-blessing-2-dusk")
        XCTAssertEqual(ParametricEQText.stableIdentifier(for: "64 Audio U12t"), "64-audio-u12t")
    }

    // MARK: Graphic EQ

    @Test func testParsesGraphicEQExports() throws {
        var points: [String] = []
        for index in 0..<40 {
            let frequency = 20.0 * pow(2.0, Double(index) / 4.0)
            // A simple bass shelf target.
            let gain = frequency < 200 ? 6.0 : (frequency < 400 ? 3.0 : 0.0)
            points.append(String(format: "%.0f %.1f", frequency, gain))
        }
        let text = "GraphicEQ: " + points.joined(separator: "; ")

        let curve = GraphicEQText.extractCurve(from: text)
        XCTAssertNotNil(curve)
        XCTAssertEqual(curve!.count, 40)

        let profile = try ParametricEQText.parse(text, name: "Graphic Import")
        XCTAssertEqual(profile.bands.count, EQEngine.bandCount)
        XCTAssertGreaterThan(profile.activeBandCount, 0)
        XCTAssertNotNil(profile.notes)
    }

    @Test func testGraphicEQFitterApproximatesItsTarget() {
        // A smooth target the ten-band fitter should track closely.
        var curve: [(frequency: Double, gainDB: Double)] = []
        for index in 0...120 {
            let frequency = 20.0 * pow(1000.0, Double(index) / 120.0)
            let gain = 4.0 * sin(log(frequency / 20.0) / log(1000.0) * .pi * 2)
            curve.append((frequency, gain))
        }

        let profile = GraphicEQFitter.fit(curve: curve, name: "Smooth target")
        let error = GraphicEQFitter.fitError(bands: profile.bands, curve: curve)
        XCTAssertLessThan(error, 1.2, "ten-band fit error was \(error) dB RMS")
        XCTAssertGreaterThan(profile.activeBandCount, 3)
    }

    @Test func testGraphicEQFitterHandlesAFlatTarget() {
        let curve = (0...40).map { index -> (frequency: Double, gainDB: Double) in
            (20.0 * pow(1000.0, Double(index) / 40.0), 0.0)
        }
        let profile = GraphicEQFitter.fit(curve: curve, name: "Flat target")
        XCTAssertEqual(profile.bands.count, EQEngine.bandCount)
        XCTAssertEqual(profile.activeBandCount, 0, "a flat target should not engage any band")
        XCTAssertEqual(profile.preampDB, 0, accuracy: 0.05)
    }

    @Test func testGraphicEQExtractionRejectsNonGraphicText() {
        XCTAssertNil(GraphicEQText.extractCurve(from: autoEqSample))
        XCTAssertNil(GraphicEQText.extractCurve(from: "GraphicEQ: 20 1"))
    }

    // MARK: Profile model

    @Test func testFlatProfileIsNeutral() {
        let flat = EQProfile.flat
        XCTAssertEqual(flat.activeBandCount, 0)
        XCTAssertEqual(flat.preampDB, 0)
        for frequency in [20.0, 100.0, 1_000.0, 10_000.0, 20_000.0] {
            let response = EQEngine.magnitudeDB(
                of: EQParameters(bands: flat.bands, preampDB: flat.preampDB),
                at: frequency, sampleRate: 48_000
            )
            XCTAssertEqual(response, 0, accuracy: 1e-9)
        }
    }

    @Test func testBuiltInPresetsAreWellFormed() {
        XCTAssertGreaterThanOrEqual(BuiltInPresets.all.count, 10)
        var seen = Set<String>()
        for preset in BuiltInPresets.all {
            XCTAssertFalse(preset.name.isEmpty)
            XCTAssertTrue(seen.insert(preset.id).inserted, "duplicate preset id \(preset.id)")
            XCTAssertEqual(preset.bands.count, EQEngine.bandCount, "\(preset.name) has the wrong band count")
            XCTAssertEqual(preset.origin, .builtIn)
            for band in preset.bands {
                XCTAssertGreaterThanOrEqual(band.frequency, BiquadDesign.minFrequency)
                XCTAssertLessThanOrEqual(band.frequency, BiquadDesign.maxFrequency)
                XCTAssertGreaterThanOrEqual(band.q, BiquadDesign.minQ)
                XCTAssertLessThanOrEqual(band.q, BiquadDesign.maxQ)
            }
            // Preamp must keep the composite curve from clipping.
            let parameters = EQParameters(bands: preset.bands, preampDB: preset.preampDB)
            for index in 0...240 {
                let frequency = 20.0 * pow(1000.0, Double(index) / 240.0)
                let response = EQEngine.magnitudeDB(of: parameters, at: frequency, sampleRate: 48_000)
                XCTAssertLessThanOrEqual(
                    response, 0.5,
                    "\(preset.name) peaks at \(response) dB near \(Int(frequency)) Hz"
                )
            }
        }
    }

    @Test func testBandFrequencyLabels() {
        XCTAssertEqual(EQBand(frequency: 100).frequencyLabel, "100 Hz")
        XCTAssertEqual(EQBand(frequency: 1_000).frequencyLabel, "1.00 kHz")
        XCTAssertEqual(EQBand(frequency: 3_150).frequencyLabel, "3.15 kHz")
        XCTAssertEqual(EQBand(frequency: 16_000).frequencyLabel, "16.0 kHz")
    }

    @Test func testBandDecodingToleratesMissingFields() throws {
        let json = Data(#"{"frequency": 250, "gainDB": -3}"#.utf8)
        let band = try JSONDecoder().decode(EQBand.self, from: json)
        XCTAssertEqual(band.frequency, 250, accuracy: 1e-9)
        XCTAssertEqual(band.gainDB, -3, accuracy: 1e-9)
        XCTAssertEqual(band.type, .peak)
        XCTAssertTrue(band.isEnabled)
        XCTAssertEqual(band.q, 1.0, accuracy: 1e-9)
    }

    @Test func testFilterTypeAliasParsing() {
        XCTAssertEqual(FilterType.parse("pk"), .peak)
        XCTAssertEqual(FilterType.parse("PEQ"), .peak)
        XCTAssertEqual(FilterType.parse(" lsc "), .lowShelf)
        XCTAssertEqual(FilterType.parse("HIGHSHELF"), .highShelf)
        XCTAssertEqual(FilterType.parse("lpf"), .lowPass)
        XCTAssertEqual(FilterType.parse("notch"), .notch)
        XCTAssertNil(FilterType.parse("wat"))
    }

    @Test func testParametersAreAlwaysNormalisedToTheEngineBandCount() {
        XCTAssertEqual(EQParameters(bands: []).bands.count, EQEngine.bandCount)
        XCTAssertEqual(EQParameters(bands: EQBand.defaultBands(count: 3)).bands.count, EQEngine.bandCount)
        let many = (0..<25).map { EQBand(frequency: Double(100 + $0 * 100)) }
        XCTAssertEqual(EQParameters(bands: many).bands.count, EQEngine.bandCount)
    }
}
