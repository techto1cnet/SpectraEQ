import Foundation

/// Reader for the bundled `.speqpack` catalogue.
///
/// A pack is UTF-8 text holding many AutoEq `ParametricEQ.txt` bodies verbatim, each introduced by
/// a tab-delimited header line:
///
/// ```
/// #SPECTRAEQ-PROFILE-PACK v1
/// #source<TAB>https://github.com/jaakkopasanen/AutoEq
/// #commit<TAB><sha>
/// #count<TAB>8850
/// @profile<TAB><category><TAB><name>
/// Preamp: -5.1 dB
/// Filter 1: ON LSC Fc 105 Hz Gain 2.6 dB Q 0.70
/// ...
/// ```
///
/// Keeping the original text means the bundled catalogue and user imports go through exactly the
/// same parser.
public enum ProfilePack {
    public static let fileExtension = "speqpack"
    public static let magic = "#SPECTRAEQ-PROFILE-PACK"

    public struct Metadata: Equatable, Sendable {
        public var version: String = "1"
        public var source: String?
        public var commit: String?
        public var declaredCount: Int?
    }

    public struct Contents: Sendable {
        public var metadata: Metadata
        public var profiles: [EQProfile]
        /// Records that failed to parse, as `"<name>: <reason>"`.
        public var warnings: [String]
    }

    public enum PackError: LocalizedError, Equatable {
        case notAPack
        case unsupportedVersion(String)

        public var errorDescription: String? {
            switch self {
            case .notAPack:
                return "The file is not a SpectraEQ profile pack."
            case .unsupportedVersion(let version):
                return "Profile pack version \(version) is newer than this build understands."
            }
        }
    }

    /// Parses pack text into profiles.
    ///
    /// - Parameter origin: the origin stamped onto every profile in the pack.
    public static func decode(_ text: String, origin: ProfileOrigin = .autoEq) throws -> Contents {
        guard text.hasPrefix(magic) else { throw PackError.notAPack }

        var metadata = Metadata()
        var profiles: [EQProfile] = []
        var warnings: [String] = []
        var seenIDs = Set<String>()

        // Accumulated state for the record currently being read.
        var currentCategory = ""
        var currentName = ""
        var currentBody = ""
        var hasRecord = false

        func flush() {
            guard hasRecord else { return }
            defer { currentBody = ""; hasRecord = false }
            let body = currentBody.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else {
                warnings.append("\(currentName): empty record")
                return
            }
            do {
                var profile = try ParametricEQText.parse(
                    body, name: currentName, category: currentCategory, origin: origin
                )
                // Category is part of the identity: two measurers may list the same model.
                var identifier = "\(origin.rawValue).\(ParametricEQText.stableIdentifier(for: "\(currentCategory) \(currentName)"))"
                var suffix = 2
                while seenIDs.contains(identifier) {
                    identifier = "\(origin.rawValue).\(ParametricEQText.stableIdentifier(for: "\(currentCategory) \(currentName)"))-\(suffix)"
                    suffix += 1
                }
                seenIDs.insert(identifier)
                profile.id = identifier
                profiles.append(profile)
            } catch {
                warnings.append("\(currentName): \(error.localizedDescription)")
            }
        }

        text.enumerateLines { line, _ in
            if line.hasPrefix("@profile\t") {
                flush()
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                currentCategory = fields.count > 1 ? fields[1] : ""
                currentName = fields.count > 2 ? fields[2] : "Untitled"
                hasRecord = true
                return
            }

            if !hasRecord, line.hasPrefix("#") {
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                let key = fields[0]
                let value = fields.count > 1 ? fields[1] : ""
                switch key {
                case magic:
                    // "#SPECTRAEQ-PROFILE-PACK v1"
                    let parts = line.split(separator: " ")
                    if parts.count > 1 { metadata.version = String(parts[1].dropFirst(parts[1].hasPrefix("v") ? 1 : 0)) }
                case "#source": metadata.source = value
                case "#commit": metadata.commit = value
                case "#count": metadata.declaredCount = Int(value)
                default: break
                }
                return
            }

            if hasRecord {
                currentBody += line
                currentBody += "\n"
            }
        }
        flush()

        guard let major = Int(metadata.version.split(separator: ".").first.map(String.init) ?? "1"),
              major <= 1 else {
            throw PackError.unsupportedVersion(metadata.version)
        }

        return Contents(metadata: metadata, profiles: profiles, warnings: warnings)
    }

    /// Writes profiles back out as a pack, mainly for tests and for exporting a user's library.
    public static func encode(_ profiles: [EQProfile], source: String? = nil, commit: String? = nil) -> String {
        var lines: [String] = ["\(magic) v1"]
        if let source { lines.append("#source\t\(source)") }
        if let commit { lines.append("#commit\t\(commit)") }
        lines.append("#count\t\(profiles.count)")
        for profile in profiles {
            let category = profile.category.replacingOccurrences(of: "\t", with: " ")
            let name = profile.name.replacingOccurrences(of: "\t", with: " ")
            lines.append("@profile\t\(category)\t\(name)")
            lines.append(ParametricEQText.serialize(profile).trimmingCharacters(in: .newlines))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Convenience loader that reports a readable error for unreadable files.
    public static func load(contentsOf url: URL, origin: ProfileOrigin = .autoEq) throws -> Contents {
        let data = try Data(contentsOf: url)
        let text = try ParametricEQText.decode(data: data)
        return try decode(text, origin: origin)
    }
}
