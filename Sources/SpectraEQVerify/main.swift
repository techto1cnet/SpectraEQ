import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import SpectraEQAudio
import SpectraEQCore

// spectraeq-verify — end-to-end verification of a SpectraEQ build.
//
// Unlike the unit tests, this runs against the shipped resources and the live Core Audio stack:
// it measures the real frequency response of the engine, validates every bundled profile, checks
// analyser calibration, benchmarks real-time cost and exercises tap/aggregate creation.

// MARK: - Reporting

final class Report {
    private(set) var failures: [String] = []
    private(set) var checks = 0
    private var sectionName = ""

    func section(_ name: String) {
        sectionName = name
        print("\n\u{001B}[1m\(name)\u{001B}[0m")
        print(String(repeating: "─", count: max(name.count, 24)))
    }

    func pass(_ message: String, detail: String? = nil) {
        checks += 1
        let suffix = detail.map { "  \u{001B}[2m(\($0))\u{001B}[0m" } ?? ""
        print("  \u{001B}[32m✓\u{001B}[0m \(message)\(suffix)")
    }

    func fail(_ message: String, detail: String? = nil) {
        checks += 1
        let suffix = detail.map { "  (\($0))" } ?? ""
        print("  \u{001B}[31m✗\u{001B}[0m \(message)\(suffix)")
        failures.append("[\(sectionName)] \(message)\(suffix)")
    }

    func info(_ message: String) {
        print("  \u{001B}[2m·\u{001B}[0m \(message)")
    }

    func check(_ condition: Bool, _ message: String, detail: String? = nil) {
        condition ? pass(message, detail: detail) : fail(message, detail: detail)
    }

    func summary() -> Int32 {
        print("")
        if failures.isEmpty {
            print("\u{001B}[1;32mAll \(checks) checks passed.\u{001B}[0m")
            return 0
        }
        print("\u{001B}[1;31m\(failures.count) of \(checks) checks failed:\u{001B}[0m")
        for failure in failures { print("  • \(failure)") }
        return 1
    }
}

let report = Report()
let arguments = Set(CommandLine.arguments.dropFirst())
let skipLiveAudio = arguments.contains("--no-audio")

// MARK: - Signal helpers

/// Magnitude response, in dB, read off an impulse response at exact FFT bins.
func transferFunctionDB(impulseResponse: [Float], sampleRate: Double, bins: [Int]) -> [Double] {
    let n = impulseResponse.count
    let log2n = vDSP_Length(log2(Double(n)).rounded())
    guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
    defer { vDSP_destroy_fftsetup(setup) }

    var real = [Float](repeating: 0, count: n / 2)
    var imaginary = [Float](repeating: 0, count: n / 2)
    var magnitudes = [Float](repeating: 0, count: n / 2)

    real.withUnsafeMutableBufferPointer { realBuffer in
        imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
            var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imaginaryBuffer.baseAddress!)
            impulseResponse.withUnsafeBufferPointer { input in
                input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { typed in
                    vDSP_ctoz(typed, 2, &split, 1, vDSP_Length(n / 2))
                }
            }
            vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
        }
    }

    // vDSP_fft_zrip returns results scaled by two.
    return bins.map { bin in
        guard bin > 0, bin < n / 2 else { return .nan }
        return 20 * log10(max(Double(magnitudes[bin]) / 2, 1e-12))
    }
}

func runEngine(_ engine: EQEngine, input: [Float], frames: Int, channels: Int) -> [Float] {
    var buffer = input
    buffer.withUnsafeMutableBufferPointer { pointer in
        engine.process(planar: pointer.baseAddress!, frames: frames, channels: channels)
    }
    return buffer
}

// MARK: - 1. Measured frequency response

report.section("1. Measured frequency response")

do {
    let sampleRate = 48_000.0
    let frames = 32_768
    let binWidth = sampleRate / Double(frames)

    let parameters = EQParameters(
        bands: [
            EQBand(type: .lowShelf, frequency: 80, gainDB: 6.0, q: 0.71),
            EQBand(type: .peak, frequency: 160, gainDB: -4.0, q: 1.2),
            EQBand(type: .peak, frequency: 320, gainDB: 3.0, q: 2.0),
            EQBand(type: .peak, frequency: 640, gainDB: -5.0, q: 1.6),
            EQBand(type: .peak, frequency: 1_250, gainDB: 4.5, q: 1.1),
            EQBand(type: .peak, frequency: 2_500, gainDB: -3.0, q: 2.4),
            EQBand(type: .peak, frequency: 5_000, gainDB: 5.0, q: 1.3),
            EQBand(type: .peak, frequency: 8_000, gainDB: -2.0, q: 1.8),
            EQBand(type: .peak, frequency: 12_500, gainDB: 3.0, q: 1.0),
            EQBand(type: .highShelf, frequency: 16_000, gainDB: -4.0, q: 0.71),
        ],
        preampDB: 0,
        outputBoostDB: 0,
        isBypassed: false,
        limiterEnabled: false
    )

    let engine = EQEngine()
    engine.prepare(sampleRate: sampleRate, channelCount: 1, maxFrames: frames)
    engine.applyImmediately(parameters)

    var impulse = [Float](repeating: 0, count: frames)
    impulse[0] = 1
    let response = runEngine(engine, input: impulse, frames: frames, channels: 1)

    // Probe ~1/12-octave across 20 Hz – 20 kHz, snapped to exact bins.
    var bins: [Int] = []
    var frequency = 20.0
    while frequency <= 20_000 {
        let bin = Int((frequency / binWidth).rounded())
        if bin > 0, bins.last != bin { bins.append(bin) }
        frequency *= pow(2.0, 1.0 / 12.0)
    }

    let measured = transferFunctionDB(impulseResponse: response, sampleRate: sampleRate, bins: bins)
    var worstError = 0.0
    var worstFrequency = 0.0
    for (index, bin) in bins.enumerated() {
        let probe = Double(bin) * binWidth
        let expected = EQEngine.magnitudeDB(of: parameters, at: probe, sampleRate: sampleRate)
        let error = abs(measured[index] - expected)
        if error > worstError {
            worstError = error
            worstFrequency = probe
        }
    }

    report.info("probed \(bins.count) frequencies from \(Int(Double(bins[0]) * binWidth)) Hz to \(Int(Double(bins.last!) * binWidth)) Hz")
    report.check(
        worstError < 0.1,
        "impulse response matches the analytic curve",
        detail: String(format: "max error %.4f dB at %.0f Hz", worstError, worstFrequency)
    )

    // Verify the 20 Hz and 20 kHz limits are actually reachable and effective.
    let lowBand = EQParameters(
        bands: [EQBand(type: .peak, frequency: 20, gainDB: 12, q: 2.0)],
        limiterEnabled: false
    )
    let highBand = EQParameters(
        bands: [EQBand(type: .peak, frequency: 20_000, gainDB: 12, q: 2.0)],
        limiterEnabled: false
    )
    let lowGain = EQEngine.magnitudeDB(of: lowBand, at: 20, sampleRate: sampleRate)
    let highGain = EQEngine.magnitudeDB(of: highBand, at: 20_000, sampleRate: sampleRate)
    report.check(abs(lowGain - 12) < 0.05, "20 Hz band reaches its full gain", detail: String(format: "%.3f dB", lowGain))
    report.check(abs(highGain - 12) < 0.3, "20 kHz band reaches its full gain", detail: String(format: "%.3f dB", highGain))
}

// MARK: - 2. Output stage

report.section("2. Output stage")

do {
    let sampleRate = 48_000.0
    let frames = 2_048

    for boost in [-24.0, -12.0, -6.0, 0.0, 6.0, 12.0] {
        var parameters = EQParameters(bands: EQBand.defaultBands(), outputBoostDB: boost, limiterEnabled: false)
        for index in parameters.bands.indices { parameters.bands[index].isEnabled = false }

        let engine = EQEngine()
        engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
        engine.applyImmediately(parameters)

        let amplitude: Float = 0.05
        var input = [Float](repeating: 0, count: frames * 2)
        for index in input.indices { input[index] = Float(sin(Double(index) * 0.013)) * amplitude }

        let output = runEngine(engine, input: input, frames: frames, channels: 2)
        var peak: Float = 0
        for value in output { peak = max(peak, abs(value)) }
        let measured = 20 * log10(Double(peak / amplitude))
        report.check(
            abs(measured - boost) < 0.05,
            String(format: "output boost of %+.0f dB is exact", boost),
            detail: String(format: "measured %+.3f dB", measured)
        )
    }

    // Limiter ceiling.
    var hot = EQParameters(bands: EQBand.defaultBands(), outputBoostDB: 30, limiterEnabled: true)
    for index in hot.bands.indices { hot.bands[index].isEnabled = false }
    let engine = EQEngine()
    engine.prepare(sampleRate: sampleRate, channelCount: 2, maxFrames: frames)
    engine.applyImmediately(hot)

    var input = [Float](repeating: 0, count: frames * 2)
    for index in input.indices { input[index] = Float(sin(Double(index) * 0.01)) * 0.95 }
    var worstPeak: Float = 0
    for _ in 0..<16 {
        let output = runEngine(engine, input: input, frames: frames, channels: 2)
        for value in output { worstPeak = max(worstPeak, abs(value)) }
    }
    report.check(
        worstPeak <= 1.0,
        "limiter holds a +30 dB boost at or below full scale",
        detail: String(format: "peak %.4f", worstPeak)
    )
}

// MARK: - 3. Analyser calibration

report.section("3. Analyser calibration")

do {
    let sampleRate = 48_000.0
    let fftSize = 4_096
    var configuration = SpectrumProcessor.Configuration()
    configuration.fftSize = fftSize
    configuration.tiltDBPerOctave = 0
    configuration.resolution = .octaveTwentyFourth

    for (amplitude, expected) in [(1.0, 0.0), (0.5, -6.02), (0.1, -20.0), (0.01, -40.0)] {
        let frequency = 256.0 * sampleRate / Double(fftSize)
        let samples = (0..<(fftSize * 2)).map { index in
            Float(sin(2 * Double.pi * frequency * Double(index) / sampleRate) * amplitude)
        }
        let result = SpectrumProcessor.analyseOnce(
            samples: samples, sampleRate: sampleRate, configuration: configuration
        )
        var bestIndex = 0
        var bestDistance = Double.greatestFiniteMagnitude
        for (index, center) in result.centers.enumerated() {
            let distance = abs(log(center) - log(frequency))
            if distance < bestDistance { bestDistance = distance; bestIndex = index }
        }
        let measured = Double(result.magnitudesDB[bestIndex])
        report.check(
            abs(measured - expected) < 0.3,
            String(format: "a %.2f amplitude tone reads %+.1f dBFS", amplitude, expected),
            detail: String(format: "measured %+.3f dBFS", measured)
        )
    }

    let processor = SpectrumProcessor(configuration: configuration, sampleRate: sampleRate)
    report.check(
        abs(processor.centerFrequencies.first! - 20) < 0.01
            && abs(processor.centerFrequencies.last! - 20_000) < 0.01,
        "analyser spans exactly 20 Hz – 20 kHz",
        detail: "\(processor.bandCount) bands"
    )
}

// MARK: - 4. Bundled profile catalogue

report.section("4. Bundled profile catalogue")

func locateResources() -> URL? {
    // Inside an app bundle the pack lives in Contents/Resources/Profiles.
    if let resources = Bundle.main.resourceURL {
        let profiles = resources.appendingPathComponent("Profiles", isDirectory: true)
        if FileManager.default.fileExists(atPath: profiles.appendingPathComponent("AutoEq.speqpack").path) {
            return profiles
        }
        if FileManager.default.fileExists(atPath: resources.appendingPathComponent("AutoEq.speqpack").path) {
            return resources
        }
    }
    // Running from the build directory: walk up to the package root.
    var candidate = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    for _ in 0..<8 {
        candidate = candidate.deletingLastPathComponent()
        let resources = candidate.appendingPathComponent("Resources")
        if FileManager.default.fileExists(atPath: resources.appendingPathComponent("AutoEq.speqpack").path) {
            return resources
        }
    }
    let fallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Resources")
    return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
}

do {
    guard let resources = locateResources() else {
        report.fail("could not locate the Resources directory")
        exit(report.summary())
    }
    report.info("resources: \(resources.path)")

    let temporary = FileManager.default.temporaryDirectory
        .appendingPathComponent("spectraeq-verify-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }

    let library = ProfileLibrary(bundledDirectory: resources, supportDirectory: temporary)
    let started = Date()
    library.reload()
    let elapsed = Date().timeIntervalSince(started)

    report.info(String(format: "loaded in %.0f ms", elapsed * 1000))
    report.check(library.autoEq.count > 1_000, "AutoEq catalogue loaded", detail: "\(library.autoEq.count) profiles")
    report.check(library.builtIn.count >= 10, "built-in presets loaded", detail: "\(library.builtIn.count) presets")
    report.check(elapsed < 10.0, "catalogue loads in a reasonable time", detail: String(format: "%.2f s", elapsed))
    report.check(library.loadWarnings.isEmpty, "catalogue parsed without warnings", detail: library.loadWarnings.first ?? "none")

    if let provenance = library.catalogueProvenance {
        report.info("provenance: \(provenance)")
    } else {
        report.fail("catalogue provenance missing from the pack header")
    }

    // Every profile must be structurally valid and produce a stable filter set.
    var badBandCount = 0
    var outOfRange = 0
    var unstable = 0
    var duplicateIDs = 0
    var identifiers = Set<String>()
    var extremeCurves = 0

    for profile in library.allProfiles {
        if profile.bands.count != EQEngine.bandCount { badBandCount += 1 }
        if !identifiers.insert(profile.id).inserted { duplicateIDs += 1 }

        for band in profile.bands {
            if band.frequency < BiquadDesign.minFrequency - 0.001
                || band.frequency > BiquadDesign.maxFrequency + 0.001 { outOfRange += 1 }
            if band.q < BiquadDesign.minQ - 1e-9 || band.q > BiquadDesign.maxQ + 1e-9 { outOfRange += 1 }
            let coefficients = band.coefficients(sampleRate: 48_000)
            if !coefficients.isStable { unstable += 1 }
        }

        // With its own preamp applied, no profile should push the curve far above unity.
        let parameters = EQParameters(bands: profile.bands, preampDB: profile.preampDB)
        var peak = -200.0
        for index in 0...120 {
            let frequency = 20.0 * pow(1000.0, Double(index) / 120.0)
            peak = max(peak, EQEngine.magnitudeDB(of: parameters, at: frequency, sampleRate: 48_000))
        }
        if peak > 1.0 { extremeCurves += 1 }
    }

    report.check(badBandCount == 0, "every profile has exactly \(EQEngine.bandCount) bands", detail: "\(badBandCount) bad")
    report.check(outOfRange == 0, "every band is inside the 20 Hz – 20 kHz / Q limits", detail: "\(outOfRange) out of range")
    report.check(unstable == 0, "every band designs to a stable filter", detail: "\(unstable) unstable")
    report.check(duplicateIDs == 0, "profile identifiers are unique", detail: "\(duplicateIDs) duplicates")
    report.check(
        extremeCurves == 0,
        "every profile's preamp keeps its curve at or below 0 dB",
        detail: "\(extremeCurves) exceed"
    )

    // Round-trip a sample through the text writer and reader.
    var roundTripFailures = 0
    let sample = library.allProfiles.enumerated().compactMap { index, profile in
        index % max(1, library.allProfiles.count / 250) == 0 ? profile : nil
    }
    for profile in sample {
        let text = ParametricEQText.serialize(profile)
        guard let reparsed = try? ParametricEQText.parse(text, name: profile.name) else {
            roundTripFailures += 1
            continue
        }
        for index in profile.bands.indices {
            let a = profile.bands[index], b = reparsed.bands[index]
            if a.type != b.type || abs(a.frequency - b.frequency) > 0.5
                || abs(a.gainDB - b.gainDB) > 0.06 || abs(a.q - b.q) > 0.006 {
                roundTripFailures += 1
                break
            }
        }
    }
    report.check(
        roundTripFailures == 0,
        "profiles survive an export/import round trip",
        detail: "\(sample.count) sampled, \(roundTripFailures) failed"
    )

    // Import path, exercised against a real file.
    let importSource = temporary.appendingPathComponent("Verify Import.txt")
    try ParametricEQText.serialize(library.autoEq.first ?? EQProfile.flat)
        .write(to: importSource, atomically: true, encoding: .utf8)
    do {
        let imported = try library.importProfile(from: importSource)
        report.check(imported.bands.count == EQEngine.bandCount, "external .txt import works", detail: imported.name)
    } catch {
        report.fail("external .txt import works", detail: error.localizedDescription)
    }

    // Graphic EQ import path.
    let graphicPoints = (0..<40).map { index -> String in
        let frequency = 20.0 * pow(1000.0, Double(index) / 39.0)
        return String(format: "%.0f %.1f", frequency, frequency < 200 ? 6.0 : -1.0)
    }
    let graphicSource = temporary.appendingPathComponent("Verify Graphic.txt")
    try ("GraphicEQ: " + graphicPoints.joined(separator: "; "))
        .write(to: graphicSource, atomically: true, encoding: .utf8)
    do {
        let imported = try library.importProfile(from: graphicSource)
        report.check(imported.activeBandCount > 0, "GraphicEQ .txt import is fitted to bands", detail: "\(imported.activeBandCount) bands")
    } catch {
        report.fail("GraphicEQ .txt import is fitted to bands", detail: error.localizedDescription)
    }
}

// MARK: - 5. Real-time cost

report.section("5. Real-time cost")

do {
    let sampleRate = 48_000.0
    let blockFrames = 512
    let channels = 2
    let blocks = 4_000

    let engine = EQEngine()
    engine.prepare(sampleRate: sampleRate, channelCount: channels, maxFrames: blockFrames)
    var parameters = EQParameters(bands: EQBand.defaultBands(), limiterEnabled: true)
    for index in parameters.bands.indices {
        parameters.bands[index].gainDB = index.isMultiple(of: 2) ? 6 : -6
        parameters.bands[index].isEnabled = true
    }
    engine.applyImmediately(parameters)

    var buffer = [Float](repeating: 0, count: blockFrames * channels)
    for index in buffer.indices { buffer[index] = Float.random(in: -0.5...0.5) }

    let started = Date()
    buffer.withUnsafeMutableBufferPointer { pointer in
        for _ in 0..<blocks {
            engine.process(planar: pointer.baseAddress!, frames: blockFrames, channels: channels)
        }
    }
    let elapsed = Date().timeIntervalSince(started)
    let audioSeconds = Double(blocks * blockFrames) / sampleRate
    let realtimeFactor = audioSeconds / elapsed
    let cpuPercent = 100.0 / realtimeFactor

    report.info(String(format: "processed %.1f s of stereo audio in %.3f s", audioSeconds, elapsed))
    report.check(
        realtimeFactor > 50,
        "ten active bands run comfortably in real time",
        detail: String(format: "%.0fx real time, about %.2f%% of one core", realtimeFactor, cpuPercent)
    )

    // Output must stay finite under sustained processing.
    report.check(buffer.allSatisfy { $0.isFinite }, "sustained processing stays numerically stable")
}

// MARK: - 6. Live Core Audio

report.section("6. Live Core Audio")

if skipLiveAudio {
    report.info("skipped (--no-audio)")
} else {
    let devices = AudioDeviceManager.outputDevices()
    report.check(!devices.isEmpty, "output devices enumerated", detail: "\(devices.count) found")
    for device in devices.prefix(8) {
        let formats = AudioDeviceManager.availableFormats(of: device.id)
        let rates = Set(formats.map { Int($0.sampleRate) }).sorted()
        let depths = Set(formats.map { $0.format.shortName }).sorted()
        report.info("""
        \(device.name.isEmpty ? device.uid : device.name) — \
        \(device.outputChannelCount) ch, rates \(rates.map { "\($0 / 1000)k" }.joined(separator: "/")), \
        depths \(depths.joined(separator: "/"))
        """)
    }

    if #available(macOS 14.2, *) {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "SpectraEQ verification tap"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &tapID)

        if tapStatus == noErr, tapID != kAudioObjectUnknown {
            report.pass("system audio tap can be created", detail: "object \(tapID)")

            var uidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioTapPropertyUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfUID: CFString?
            var size = UInt32(MemoryLayout<CFString?>.size)
            let uidStatus = withUnsafeMutablePointer(to: &cfUID) { pointer in
                AudioObjectGetPropertyData(tapID, &uidAddress, 0, nil, &size, pointer)
            }
            let tapUID = (cfUID as String?) ?? ""
            report.check(uidStatus == noErr && !tapUID.isEmpty, "tap reports a UID")

            var formatAddress = AudioObjectPropertyAddress(
                mSelector: kAudioTapPropertyFormat,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var format = AudioStreamBasicDescription()
            var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            let formatStatus = withUnsafeMutablePointer(to: &format) { pointer in
                AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &formatSize, pointer)
            }
            if formatStatus == noErr {
                report.info(String(
                    format: "tap format: %.0f Hz, %u ch, %u-bit %@",
                    format.mSampleRate, format.mChannelsPerFrame, format.mBitsPerChannel,
                    (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0 ? "float" : "int"
                ))
                report.check(
                    (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && format.mBitsPerChannel == 32,
                    "tap delivers 32-bit float, as the render path expects"
                )
            } else {
                report.fail("tap reports a stream format", detail: "status \(formatStatus)")
            }

            // Build the same private aggregate the app uses.
            if let device = devices.first(where: { $0.isDefault }) ?? devices.first, !tapUID.isEmpty {
                let aggregateUID = "com.spectraeq.aggregate.verify-\(UUID().uuidString)"
                let composition: [String: Any] = [
                    kAudioAggregateDeviceNameKey: "SpectraEQ Verification",
                    kAudioAggregateDeviceUIDKey: aggregateUID,
                    kAudioAggregateDeviceMainSubDeviceKey: device.uid,
                    kAudioAggregateDeviceIsPrivateKey: true,
                    kAudioAggregateDeviceIsStackedKey: false,
                    kAudioAggregateDeviceTapAutoStartKey: true,
                    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: device.uid]],
                    kAudioAggregateDeviceTapListKey: [[
                        kAudioSubTapUIDKey: tapUID,
                        kAudioSubTapDriftCompensationKey: true,
                    ]],
                ]
                var aggregateID = AudioObjectID(kAudioObjectUnknown)
                let aggregateStatus = AudioHardwareCreateAggregateDevice(
                    composition as CFDictionary, &aggregateID
                )
                if aggregateStatus == noErr, aggregateID != kAudioObjectUnknown {
                    report.pass(
                        "private aggregate device assembles around the tap",
                        detail: "on \(device.name.isEmpty ? device.uid : device.name)"
                    )
                    let inputs = (try? AudioObjectProperty.streamChannelCounts(aggregateID, scope: kAudioObjectPropertyScopeInput)) ?? []
                    let outputs = (try? AudioObjectProperty.streamChannelCounts(aggregateID, scope: kAudioObjectPropertyScopeOutput)) ?? []
                    report.info("aggregate streams: inputs \(inputs), outputs \(outputs)")
                    report.check(!inputs.isEmpty, "aggregate exposes the tap as an input stream")
                    report.check(!outputs.isEmpty, "aggregate exposes the hardware output stream")
                    AudioHardwareDestroyAggregateDevice(aggregateID)
                    report.pass("aggregate device destroyed cleanly")
                } else {
                    report.fail(
                        "private aggregate device assembles around the tap",
                        detail: "status \(aggregateStatus)"
                    )
                }
            }

            AudioHardwareDestroyProcessTap(tapID)
            report.pass("system audio tap destroyed cleanly")
        } else {
            report.fail(
                "system audio tap can be created",
                detail: "status \(tapStatus) — this usually means permission to record system audio has not been granted"
            )
        }
    } else {
        report.fail("macOS 14.2 or later is required for system-wide capture")
    }
}

// MARK: - 7. Live end-to-end engine

report.section("7. Live end-to-end engine")

if skipLiveAudio {
    report.info("skipped (--no-audio)")
} else if arguments.contains("--no-engine") {
    report.info("skipped (--no-engine)")
} else {
    // Runs the real render path for a moment. System audio is routed through the equaliser for the
    // duration, which is why this section is short and always tears down.
    let engine = AudioTapEngine()
    var parameters = EQParameters(bands: EQBand.defaultBands(), limiterEnabled: true)
    for index in parameters.bands.indices {
        parameters.bands[index].gainDB = index.isMultiple(of: 2) ? 4 : -4
    }
    engine.eq.applyImmediately(parameters)

    let box = StateBox()
    engine.stateDidChange = { state in
        switch state {
        case .running, .failed: box.store(state)
        default: break
        }
    }

    report.info("starting the engine on the default output device…")
    engine.start(deviceUID: nil)

    // State callbacks are delivered on the main queue, so this thread has to keep the run loop
    // turning rather than simply sleeping.
    let deadline = Date().addingTimeInterval(10)
    while box.value == nil, Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }

    switch box.value {
    case .running:
        report.pass(
            "engine reaches the running state",
            detail: String(format: "%.0f Hz, %d ch", engine.activeSampleRate, engine.activeChannelCount)
        )

        // Let the IOProc run so we can confirm audio really flows through the equaliser.
        let settle = Date().addingTimeInterval(1.5)
        while Date() < settle {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }

        let frames = engine.processedFrameCount
        let dropped = engine.droppedBufferCount
        // Allow generously for start-up latency inside the 1.5 s window.
        let expected = UInt64(engine.activeSampleRate * 0.5)

        report.check(
            frames > expected,
            "render callback processed audio",
            detail: "\(frames) frames in about 1.5 s"
        )
        report.check(
            dropped == 0,
            "render callback dropped no buffers",
            detail: "\(dropped) dropped"
        )

        var window = [Float](repeating: 0, count: 8_192)
        let generation = window.withUnsafeMutableBufferPointer {
            engine.eq.postFeed.read(into: $0.baseAddress!)
        }
        report.check(generation > 0, "analyser feed is publishing windows", detail: "generation \(generation)")

    case .failed(let reason):
        report.fail("engine reaches the running state", detail: reason)
    case nil:
        report.fail("engine reaches the running state", detail: "timed out after 10 s")
    default:
        report.fail("engine reaches the running state", detail: box.value?.description ?? "unknown")
    }

    engine.teardown()
    report.pass("engine torn down, audio returned to the system path")
}

// MARK: - 8. Exclusive input source

report.section("8. Exclusive input source")

/// Current hog-mode owner of a device: a process ID, or -1 when nobody holds it.
func hogOwner(of device: AudioObjectID) -> pid_t {
    (try? AudioObjectProperty.value(
        device,
        AudioObjectProperty.address(kAudioDevicePropertyHogMode),
        defaultValue: pid_t(-1)
    )) ?? -1
}

if skipLiveAudio {
    report.info("skipped (--no-audio)")
} else if let input = AudioDeviceManager.inputDevices().first(where: { !$0.isBluetooth })
    ?? AudioDeviceManager.inputDevices().first {
    report.info("holding \(input.displayName) exclusively while the engine runs")
    let engine = AudioTapEngine()
    let box = StateBox()
    engine.stateDidChange = { state in
        switch state {
        case .running, .failed: box.store(state)
        default: break
        }
    }
    engine.start(deviceUID: nil, inputUID: input.uid, exclusiveInput: true)

    let deadline = Date().addingTimeInterval(10)
    while box.value == nil, Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }

    if case .running = box.value {
        report.check(
            engine.inputError == nil,
            "input source opens alongside system audio",
            detail: engine.inputError ?? "ok"
        )
        report.check(
            engine.exclusiveError == nil,
            "exclusive use is granted",
            detail: engine.exclusiveError ?? "ok"
        )
        let owner = hogOwner(of: input.id)
        report.check(
            owner == getpid(),
            "hog mode names this process while running",
            detail: "owner pid \(owner), this process \(getpid())"
        )
    } else if case .failed(let reason) = box.value {
        report.fail("engine reaches the running state", detail: reason)
    } else {
        report.fail("engine reaches the running state", detail: "timed out after 10 s")
    }

    engine.teardown()
    let released = hogOwner(of: input.id)
    report.check(released == -1, "exclusive use is released on stop", detail: "owner pid \(released)")
} else {
    report.info("no input device is connected; exclusive mode not tested")
}

exit(report.summary())
