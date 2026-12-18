import Foundation

/// Where a profile came from, which drives grouping in the picker and whether it can be deleted.
public enum ProfileOrigin: String, Codable, Sendable, CaseIterable {
    case builtIn
    case autoEq
    case imported
    case user

    public var displayName: String {
        switch self {
        case .builtIn: return "Built-in"
        case .autoEq: return "AutoEq"
        case .imported: return "Imported"
        case .user: return "My Presets"
        }
    }

    public var isDeletable: Bool {
        switch self {
        case .builtIn, .autoEq: return false
        case .imported, .user: return true
        }
    }
}

/// A named equaliser preset.
public struct EQProfile: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    /// Sub-group within the origin, e.g. `"In-Ear"` or a measurement source.
    public var category: String
    public var origin: ProfileOrigin
    public var preampDB: Double
    public var bands: [EQBand]
    /// Free-form provenance text shown in the inspector.
    public var notes: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        category: String = "",
        origin: ProfileOrigin = .user,
        preampDB: Double = 0,
        bands: [EQBand],
        notes: String? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.origin = origin
        self.preampDB = preampDB
        self.bands = bands
        self.notes = notes
    }

    /// The neutral starting profile.
    public static var flat: EQProfile {
        EQProfile(
            id: "builtin.flat",
            name: "Flat",
            category: "Neutral",
            origin: .builtIn,
            preampDB: 0,
            bands: EQBand.defaultBands(),
            notes: "No correction applied."
        )
    }

    /// Number of bands that actually do something.
    public var activeBandCount: Int {
        bands.filter { $0.isEnabled && (!$0.type.usesGain || abs($0.gainDB) > 0.009) }.count
    }

    /// Fits the profile into the engine's fixed band count, keeping the most impactful filters.
    public func fittedToEngine() -> EQProfile {
        var copy = self
        if copy.bands.count > EQEngine.bandCount {
            // Rank by how much the filter moves the curve; ties fall back to file order.
            let ranked = copy.bands.enumerated().sorted { lhs, rhs in
                let lhsWeight = lhs.element.type.usesGain ? abs(lhs.element.gainDB) : Double.greatestFiniteMagnitude
                let rhsWeight = rhs.element.type.usesGain ? abs(rhs.element.gainDB) : Double.greatestFiniteMagnitude
                if lhsWeight == rhsWeight { return lhs.offset < rhs.offset }
                return lhsWeight > rhsWeight
            }
            let kept = ranked.prefix(EQEngine.bandCount).sorted { $0.offset < $1.offset }.map(\.element)
            copy.bands = kept
        }
        copy.bands = EQParameters.normalised(copy.bands)
        return copy
    }
}

// MARK: - Parsing errors

public enum ProfileParseError: LocalizedError, Equatable {
    case empty
    case noFilters
    case malformedFilterLine(line: Int, text: String)
    case unknownFilterType(line: Int, token: String)
    case unreadableEncoding

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "The file is empty."
        case .noFilters:
            return "No usable filter lines were found. Expected AutoEq 'ParametricEQ.txt' or 'GraphicEQ.txt' content."
        case .malformedFilterLine(let line, let text):
            return "Line \(line) is not a valid filter definition: \"\(text)\""
        case .unknownFilterType(let line, let token):
            return "Line \(line) uses an unsupported filter type \"\(token)\"."
        case .unreadableEncoding:
            return "The file could not be decoded as UTF-8, UTF-16 or Latin-1 text."
        }
    }
}

// MARK: - ParametricEQ.txt

/// Reader/writer for the Equalizer APO `ParametricEQ.txt` dialect that AutoEq publishes.
///
/// Example input:
/// ```
/// Preamp: -6.8 dB
/// Filter 1: ON PK Fc 21 Hz Gain 5.3 dB Q 0.72
/// Filter 2: ON LSC Fc 105 Hz Gain -2.0 dB Q 0.70
/// Filter 3: OFF None
/// ```
public enum ParametricEQText {
    /// Parses profile text. Tolerates blank lines, comments, `OFF None` entries, extra columns and
    /// the fixed-slope `LS 6dB` / `HS 6dB` spellings.
    public static func parse(
        _ text: String,
        name: String,
        category: String = "",
        origin: ProfileOrigin = .imported
    ) throws -> EQProfile {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProfileParseError.empty }

        // A GraphicEQ export is a legitimate alternative input; convert it on the fly.
        if let graphic = GraphicEQText.extractCurve(from: text) {
            return GraphicEQFitter.fit(curve: graphic, name: name, category: category, origin: origin)
        }

        var preamp: Double?
        var bands: [EQBand] = []
        var notes: [String] = []

        let lines = text.components(separatedBy: .newlines)
        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("#") || line.hasPrefix(";") || line.hasPrefix("//") {
                notes.append(String(line.drop(while: { "#;/".contains($0) })).trimmingCharacters(in: .whitespaces))
                continue
            }

            // Strip trailing comments.
            if let hashIndex = line.firstIndex(of: "#") {
                line = String(line[line.startIndex..<hashIndex]).trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
            }

            let lower = line.lowercased()

            if lower.hasPrefix("preamp") {
                if let value = firstNumber(in: line) { preamp = value }
                continue
            }

            if lower.hasPrefix("filter") {
                if let band = try parseFilterLine(line, lineNumber: lineNumber) {
                    bands.append(band)
                }
                continue
            }

            // Anything else is treated as metadata rather than an error.
            notes.append(line)
        }

        guard !bands.isEmpty else { throw ProfileParseError.noFilters }

        let profile = EQProfile(
            id: "\(origin.rawValue).\(stableIdentifier(for: name))",
            name: name,
            category: category,
            origin: origin,
            preampDB: preamp ?? EQEngine.suggestedPreampDB(for: bands),
            bands: bands,
            notes: notes.isEmpty ? nil : notes.joined(separator: "\n")
        )
        return profile.fittedToEngine()
    }

    /// Returns `nil` for `OFF None` style placeholder lines.
    private static func parseFilterLine(_ line: String, lineNumber: Int) throws -> EQBand? {
        // Normalise separators so `Fc:` / `Gain=` style variants tokenise the same way.
        let normalised = line
            .replacingOccurrences(of: ":", with: " ")
            .replacingOccurrences(of: "=", with: " ")
            .replacingOccurrences(of: ",", with: " ")
        let tokens = normalised.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard tokens.count >= 3 else { throw ProfileParseError.malformedFilterLine(line: lineNumber, text: line) }

        // tokens[0] == "Filter", tokens[1] == index
        var cursor = 2
        var isEnabled = true
        if cursor < tokens.count {
            let state = tokens[cursor].uppercased()
            if state == "ON" { isEnabled = true; cursor += 1 }
            else if state == "OFF" { isEnabled = false; cursor += 1 }
        }

        guard cursor < tokens.count else { throw ProfileParseError.malformedFilterLine(line: lineNumber, text: line) }

        let typeToken = tokens[cursor]
        if typeToken.uppercased() == "NONE" { return nil }
        guard let type = FilterType.parse(typeToken) else {
            throw ProfileParseError.unknownFilterType(line: lineNumber, token: typeToken)
        }

        let frequency = keyedNumber(tokens, key: "FC") ?? keyedNumber(tokens, key: "FREQ")
        guard let frequency else { throw ProfileParseError.malformedFilterLine(line: lineNumber, text: line) }

        let gain = keyedNumber(tokens, key: "GAIN") ?? 0
        // Fixed-slope shelves (`LS 6dB`) carry no Q; Butterworth is the conventional default.
        let q = keyedNumber(tokens, key: "Q") ?? (type.usesGain ? 0.7071 : 0.7071)

        var band = EQBand(
            isEnabled: isEnabled,
            type: type,
            frequency: frequency,
            gainDB: gain,
            q: q
        )
        band = band.clamped()
        return band
    }

    /// Finds the numeric token that immediately follows `key` (case-insensitive).
    private static func keyedNumber(_ tokens: [String], key: String) -> Double? {
        for (index, token) in tokens.enumerated() where token.uppercased() == key {
            let next = index + 1
            guard next < tokens.count else { continue }
            if let value = number(from: tokens[next]) { return value }
        }
        return nil
    }

    private static func number(from token: String) -> Double? {
        if let value = Double(token) { return value.isFinite ? value : nil }
        // Tolerate values glued to their unit, e.g. "105Hz" or "-2.0dB".
        let filtered = token.prefix { "+-0123456789.eE".contains($0) }
        if !filtered.isEmpty, let value = Double(filtered) { return value.isFinite ? value : nil }
        return nil
    }

    private static func firstNumber(in line: String) -> Double? {
        let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == ":" }).map(String.init)
        for token in tokens.dropFirst() {
            if let value = number(from: token) { return value }
        }
        return nil
    }

    /// Writes a profile back out in AutoEq-compatible form.
    public static func serialize(_ profile: EQProfile) -> String {
        var lines: [String] = []
        lines.append("# \(profile.name)")
        if !profile.category.isEmpty { lines.append("# Category: \(profile.category)") }
        lines.append("# Generated by SpectraEQ")
        lines.append(String(format: "Preamp: %.1f dB", profile.preampDB))
        for (index, band) in profile.bands.enumerated() {
            let state = band.isEnabled ? "ON" : "OFF"
            if band.type.usesGain {
                lines.append(String(
                    format: "Filter %d: %@ %@ Fc %.0f Hz Gain %.1f dB Q %.2f",
                    index + 1, state, band.type.exportToken, band.frequency, band.gainDB, band.q
                ))
            } else {
                lines.append(String(
                    format: "Filter %d: %@ %@ Fc %.0f Hz Q %.2f",
                    index + 1, state, band.type.exportToken, band.frequency, band.q
                ))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Lowercased, punctuation-free identifier used to de-duplicate profiles.
    public static func stableIdentifier(for name: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let scalars = name.lowercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        return String(scalars)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
    }

    /// Decodes profile text from raw bytes, trying the encodings seen in the wild.
    ///
    /// UTF-16 is only attempted when a byte-order mark says so: decoding arbitrary bytes as UTF-16
    /// almost always "succeeds" and yields mojibake, which would starve the Latin-1 fallback.
    public static func decode(data: Data) throws -> String {
        let bytes = [UInt8](data)

        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            if let utf8 = String(data: data.dropFirst(3), encoding: .utf8) { return utf8 }
        }
        let hasUTF16BOM = bytes.count >= 2
            && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF))
        if hasUTF16BOM {
            // `.utf16` honours the mark and strips it from the result.
            if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        // Latin-1 maps every byte to a scalar, so this is the last resort that cannot fail.
        if let latin1 = String(data: data, encoding: .isoLatin1) { return latin1 }
        throw ProfileParseError.unreadableEncoding
    }
}

// MARK: - GraphicEQ.txt

/// Reader for AutoEq's `GraphicEQ.txt` ("GraphicEQ: 20 -1.2; 21 -1.3; ...").
public enum GraphicEQText {
    /// Extracts `(frequency, gainDB)` pairs, or `nil` when the text is not a graphic export.
    public static func extractCurve(from text: String) -> [(frequency: Double, gainDB: Double)]? {
        guard let range = text.range(of: "GraphicEQ", options: [.caseInsensitive]) else { return nil }
        var payload = String(text[range.upperBound...])
        if let colon = payload.firstIndex(of: ":") {
            payload = String(payload[payload.index(after: colon)...])
        }
        // The payload runs to the end of the line.
        if let newline = payload.firstIndex(where: { $0.isNewline }) {
            payload = String(payload[payload.startIndex..<newline])
        }

        var curve: [(Double, Double)] = []
        for pair in payload.split(separator: ";") {
            let parts = pair.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2,
                  let frequency = Double(parts[0]),
                  let gain = Double(parts[1]),
                  frequency.isFinite, gain.isFinite else { continue }
            curve.append((frequency, gain))
        }
        guard curve.count >= 4 else { return nil }
        return curve.sorted { $0.0 < $1.0 }.map { (frequency: $0.0, gainDB: $0.1) }
    }
}

/// Approximates an arbitrary target curve with the engine's fixed number of bands.
///
/// Strategy: greedily place a peaking filter at the frequency of largest remaining error, estimate
/// its Q from the local width of that error lobe, then refine every gain with a few rounds of
/// coordinate descent against the residual.
public enum GraphicEQFitter {
    public static func fit(
        curve: [(frequency: Double, gainDB: Double)],
        name: String,
        category: String = "",
        origin: ProfileOrigin = .imported,
        bandCount: Int = EQEngine.bandCount,
        sampleRate: Double = 48_000
    ) -> EQProfile {
        // Resample the target onto a 1/12-octave log grid inside the supported range.
        let grid = logGrid(pointsPerOctave: 12)
        let target = grid.map { interpolate(curve: curve, at: $0) }
        var residual = target

        var bands: [EQBand] = []
        for _ in 0..<bandCount {
            guard let peakIndex = indexOfLargestMagnitude(residual) else { break }
            let frequency = grid[peakIndex]
            let amplitude = residual[peakIndex]
            if abs(amplitude) < 0.05 { break }

            let q = estimateQ(residual: residual, grid: grid, peakIndex: peakIndex)
            var band = EQBand(isEnabled: true, type: .peak, frequency: frequency, gainDB: amplitude, q: q)
            band = band.clamped(sampleRate: sampleRate)
            bands.append(band)

            let shape = responseCurve(for: band, grid: grid, sampleRate: sampleRate)
            for index in residual.indices { residual[index] -= shape[index] }
        }

        if bands.isEmpty {
            bands = EQBand.defaultBands(count: bandCount).map { band in
                var copy = band
                copy.isEnabled = false
                return copy
            }
        }

        bands = refineGains(bands: bands, grid: grid, target: target, sampleRate: sampleRate)
        bands.sort { $0.frequency < $1.frequency }

        let preamp = EQEngine.suggestedPreampDB(for: bands, sampleRate: sampleRate)
        let profile = EQProfile(
            id: "\(origin.rawValue).\(ParametricEQText.stableIdentifier(for: name))",
            name: name,
            category: category,
            origin: origin,
            preampDB: preamp,
            bands: bands,
            notes: "Fitted from a graphic EQ curve with \(curve.count) points."
        )
        return profile.fittedToEngine()
    }

    /// Residual error of a fit, in dB RMS — exposed so tests can assert fit quality.
    public static func fitError(
        bands: [EQBand],
        curve: [(frequency: Double, gainDB: Double)],
        sampleRate: Double = 48_000
    ) -> Double {
        let grid = logGrid(pointsPerOctave: 12)
        let target = grid.map { interpolate(curve: curve, at: $0) }
        var sum = 0.0
        for (index, frequency) in grid.enumerated() {
            var modelled = 0.0
            for band in bands {
                modelled += EQEngine.magnitudeDB(ofBand: band, at: frequency, sampleRate: sampleRate)
            }
            let error = modelled - target[index]
            sum += error * error
        }
        return (sum / Double(grid.count)).squareRoot()
    }

    static func logGrid(pointsPerOctave: Int) -> [Double] {
        let octaves = log2(BiquadDesign.maxFrequency / BiquadDesign.minFrequency)
        let count = Int(octaves * Double(pointsPerOctave)) + 1
        return (0..<count).map { BiquadDesign.minFrequency * pow(2.0, Double($0) / Double(pointsPerOctave)) }
    }

    static func interpolate(curve: [(frequency: Double, gainDB: Double)], at frequency: Double) -> Double {
        guard let first = curve.first, let last = curve.last else { return 0 }
        if frequency <= first.frequency { return first.gainDB }
        if frequency >= last.frequency { return last.gainDB }
        var low = 0, high = curve.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if curve[mid].frequency <= frequency { low = mid } else { high = mid }
        }
        let f0 = curve[low].frequency, f1 = curve[high].frequency
        let g0 = curve[low].gainDB, g1 = curve[high].gainDB
        guard f1 > f0 else { return g0 }
        // Interpolate in log-frequency, which matches how the curve was sampled.
        let t = (log(frequency) - log(f0)) / (log(f1) - log(f0))
        return g0 + (g1 - g0) * t
    }

    private static func indexOfLargestMagnitude(_ values: [Double]) -> Int? {
        var best: Int?
        var bestValue = 0.0
        for (index, value) in values.enumerated() where abs(value) > bestValue {
            bestValue = abs(value)
            best = index
        }
        return best
    }

    /// Width of the error lobe at half amplitude, converted to a Q.
    private static func estimateQ(residual: [Double], grid: [Double], peakIndex: Int) -> Double {
        let amplitude = residual[peakIndex]
        let half = amplitude / 2
        var lower = peakIndex
        var upper = peakIndex
        let crossed: (Double) -> Bool = { amplitude > 0 ? $0 < half : $0 > half }
        while lower > 0 && !crossed(residual[lower]) { lower -= 1 }
        while upper < residual.count - 1 && !crossed(residual[upper]) { upper += 1 }
        let bandwidthOctaves = max(log2(grid[upper] / grid[lower]), 0.1)
        // Standard bandwidth-to-Q conversion.
        let ratio = pow(2.0, bandwidthOctaves)
        let q = ratio.squareRoot() / (ratio - 1.0)
        return BiquadDesign.clampQ(q.isFinite ? q : 1.41)
    }

    private static func responseCurve(for band: EQBand, grid: [Double], sampleRate: Double) -> [Double] {
        let coefficients = BiquadDesign.coefficients(
            type: band.type,
            frequency: band.frequency,
            gainDB: band.gainDB,
            q: band.q,
            sampleRate: sampleRate
        )
        return grid.map { coefficients.magnitudeDB(at: $0, sampleRate: sampleRate) }
    }

    /// Coordinate descent on each band's gain to minimise squared error against the target.
    private static func refineGains(
        bands: [EQBand],
        grid: [Double],
        target: [Double],
        sampleRate: Double
    ) -> [EQBand] {
        var working = bands
        // Unit-gain basis: a peak filter's dB response scales almost linearly with its gain, so a
        // 1 dB probe gives a reusable shape for the least-squares step.
        var basis: [[Double]] = working.map { band in
            var probe = band
            probe.gainDB = 1.0
            return responseCurve(for: probe, grid: grid, sampleRate: sampleRate)
        }

        for _ in 0..<12 {
            for index in working.indices {
                var modelled = [Double](repeating: 0, count: grid.count)
                for (other, band) in working.enumerated() where other != index {
                    let shape = basis[other]
                    for point in grid.indices { modelled[point] += shape[point] * band.gainDB }
                }
                var numerator = 0.0
                var denominator = 0.0
                for point in grid.indices {
                    let want = target[point] - modelled[point]
                    numerator += basis[index][point] * want
                    denominator += basis[index][point] * basis[index][point]
                }
                guard denominator > 1e-12 else { continue }
                working[index].gainDB = BiquadDesign.clampGain(numerator / denominator)
            }
        }

        // Re-derive the basis once at the final gains so clamping is reflected, then drop
        // filters that ended up doing nothing.
        basis = working.map { band in
            var probe = band
            probe.gainDB = 1.0
            return responseCurve(for: probe, grid: grid, sampleRate: sampleRate)
        }
        for index in working.indices where abs(working[index].gainDB) < 0.05 {
            working[index].isEnabled = false
        }
        return working
    }
}
