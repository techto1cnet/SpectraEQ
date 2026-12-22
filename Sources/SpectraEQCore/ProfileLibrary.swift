import Foundation

/// Groups of profiles as presented in the picker.
public struct ProfileGroup: Identifiable, Hashable, Sendable {
    public var id: String { title }
    public var title: String
    public var profiles: [EQProfile]
}

/// Owns every profile the app knows about: built-ins, the bundled AutoEq catalogue, user imports
/// and user-saved presets.
///
/// Disk layout
/// -----------
/// * Bundled AutoEq profiles: `<Resources>/Profiles/<Category>/<Name>.txt`
/// * Imported profiles:       `~/Library/Application Support/SpectraEQ/Imported/<Name>.txt`
/// * Saved user presets:      `~/Library/Application Support/SpectraEQ/Presets/<Name>.json`
public final class ProfileLibrary {
    public private(set) var builtIn: [EQProfile] = []
    public private(set) var autoEq: [EQProfile] = []
    public private(set) var imported: [EQProfile] = []
    public private(set) var userPresets: [EQProfile] = []

    /// Non-fatal problems hit during the last `reload()`, surfaced in the UI.
    public private(set) var loadWarnings: [String] = []
    /// Where the bundled catalogue came from, e.g. `"https://github.com/… @ 7ae0f56"`.
    public private(set) var catalogueProvenance: String?

    private let bundledDirectory: URL?
    private let supportDirectory: URL
    private let fileManager: FileManager

    public init(bundledDirectory: URL?, supportDirectory: URL, fileManager: FileManager = .default) {
        self.bundledDirectory = bundledDirectory
        self.supportDirectory = supportDirectory
        self.fileManager = fileManager
    }

    public var importedDirectory: URL { supportDirectory.appendingPathComponent("Imported", isDirectory: true) }
    public var presetsDirectory: URL { supportDirectory.appendingPathComponent("Presets", isDirectory: true) }

    /// Every profile in one flat list.
    public var allProfiles: [EQProfile] { builtIn + userPresets + imported + autoEq }

    /// Picker-ready grouping. AutoEq profiles are split by their measurement category.
    public var groups: [ProfileGroup] {
        var result: [ProfileGroup] = []
        if !builtIn.isEmpty { result.append(ProfileGroup(title: "Built-in", profiles: builtIn)) }
        if !userPresets.isEmpty { result.append(ProfileGroup(title: "My Presets", profiles: userPresets)) }
        if !imported.isEmpty { result.append(ProfileGroup(title: "Imported", profiles: imported)) }

        let byCategory = Dictionary(grouping: autoEq) { $0.category.isEmpty ? "AutoEq" : $0.category }
        for key in byCategory.keys.sorted() {
            let sorted = byCategory[key]!.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            result.append(ProfileGroup(title: key, profiles: sorted))
        }
        return result
    }

    public func profile(withID id: String) -> EQProfile? {
        allProfiles.first { $0.id == id }
    }

    /// Case- and punctuation-insensitive search across names and categories.
    public func search(_ query: String, limit: Int = 200) -> [EQProfile] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return Array(allProfiles.prefix(limit)) }
        let terms = needle.split(separator: " ").map(String.init)
        // Rank once per match rather than lowercasing names on every sort comparison.
        let matches = allProfiles.compactMap { profile -> (isPrefix: Bool, profile: EQProfile)? in
            let haystack = "\(profile.name) \(profile.category)".lowercased()
            guard terms.allSatisfy({ haystack.contains($0) }) else { return nil }
            return (haystack.hasPrefix(needle), profile)
        }
        return matches.sorted { lhs, rhs in
            if lhs.isPrefix != rhs.isPrefix { return lhs.isPrefix }
            return lhs.profile.name.localizedStandardCompare(rhs.profile.name) == .orderedAscending
        }
        .prefix(limit)
        .map(\.profile)
    }

    // MARK: - Loading

    public func reload() {
        loadWarnings = []
        catalogueProvenance = nil
        builtIn = BuiltInPresets.all
        autoEq = loadBundledAutoEq()
        imported = loadImported()
        userPresets = loadUserPresets()
    }

    /// Loads every `.speqpack` in the bundled directory, then any loose `.txt` profiles beside it.
    private func loadBundledAutoEq() -> [EQProfile] {
        guard let bundledDirectory,
              fileManager.fileExists(atPath: bundledDirectory.path) else { return [] }

        var results: [EQProfile] = []

        if let entries = try? fileManager.contentsOfDirectory(
            at: bundledDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) {
            for url in entries where url.pathExtension.lowercased() == ProfilePack.fileExtension {
                do {
                    let contents = try ProfilePack.load(contentsOf: url, origin: .autoEq)
                    results.append(contentsOf: contents.profiles)
                    if let commit = contents.metadata.commit, let source = contents.metadata.source {
                        catalogueProvenance = "\(source) @ \(commit.prefix(7))"
                    }
                    // Surface at most a few record-level problems to keep the UI usable.
                    loadWarnings.append(contentsOf: contents.warnings.prefix(10))
                    if contents.warnings.count > 10 {
                        loadWarnings.append("… and \(contents.warnings.count - 10) more profile warnings")
                    }
                } catch {
                    loadWarnings.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }

        results.append(contentsOf: loadTextProfiles(in: bundledDirectory, origin: .autoEq))
        return results
    }

    private func loadImported() -> [EQProfile] {
        guard fileManager.fileExists(atPath: importedDirectory.path) else { return [] }
        return loadTextProfiles(in: importedDirectory, origin: .imported)
    }

    /// Walks a directory tree of `.txt` profiles. The containing folder becomes the category.
    private func loadTextProfiles(in directory: URL, origin: ProfileOrigin) -> [EQProfile] {
        var results: [EQProfile] = []
        var seenIDs = Set<String>()

        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "txt" else { continue }
            let category = url.deletingLastPathComponent().lastPathComponent
            let name = url.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: " ParametricEQ", with: "")
                .replacingOccurrences(of: " GraphicEQ", with: "")
            do {
                let data = try Data(contentsOf: url)
                let text = try ParametricEQText.decode(data: data)
                var profile = try ParametricEQText.parse(
                    text,
                    name: name,
                    category: category == directory.lastPathComponent ? origin.displayName : category,
                    origin: origin
                )
                // Guarantee unique IDs even if two folders hold the same model name.
                var candidate = profile.id
                var suffix = 2
                while seenIDs.contains(candidate) {
                    candidate = "\(profile.id)-\(suffix)"
                    suffix += 1
                }
                profile.id = candidate
                seenIDs.insert(candidate)
                results.append(profile)
            } catch {
                loadWarnings.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        return results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func loadUserPresets() -> [EQProfile] {
        guard fileManager.fileExists(atPath: presetsDirectory.path) else { return [] }
        var results: [EQProfile] = []
        let decoder = JSONDecoder()
        do {
            let urls = try fileManager.contentsOfDirectory(
                at: presetsDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            for url in urls where url.pathExtension.lowercased() == "json" {
                do {
                    let data = try Data(contentsOf: url)
                    var profile = try decoder.decode(EQProfile.self, from: data)
                    profile.origin = .user
                    results.append(profile)
                } catch {
                    loadWarnings.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        } catch {
            loadWarnings.append("Presets folder: \(error.localizedDescription)")
        }
        return results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Mutation

    @discardableResult
    public func importProfile(from url: URL) throws -> EQProfile {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let text = try ParametricEQText.decode(data: data)
        let name = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: " ParametricEQ", with: "")
            .replacingOccurrences(of: " GraphicEQ", with: "")

        // Validate before writing anything to disk.
        var profile = try ParametricEQText.parse(text, name: name, category: "Imported", origin: .imported)

        try fileManager.createDirectory(at: importedDirectory, withIntermediateDirectories: true)
        // Leaves room for a number, so `delete` can rebuild this exact file name from the profile's.
        let base = String(sanitise(name).prefix(115))
        var destination = importedDirectory.appendingPathComponent("\(base).txt")
        var suffix = 2
        while fileManager.fileExists(atPath: destination.path) {
            destination = importedDirectory.appendingPathComponent("\(base) \(suffix).txt")
            suffix += 1
        }
        try text.write(to: destination, atomically: true, encoding: .utf8)

        // Named after the saved file, so a second copy is told apart and deletes only itself.
        profile.name = destination.deletingPathExtension().lastPathComponent
        profile.id = "imported.\(ParametricEQText.stableIdentifier(for: profile.name))"
        imported.append(profile)
        imported.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return profile
    }

    /// Parses profile text without touching the filesystem — used by drag-and-drop and tests.
    public func parseProfile(text: String, name: String) throws -> EQProfile {
        try ParametricEQText.parse(text, name: name, category: "Imported", origin: .imported)
    }

    @discardableResult
    public func saveUserPreset(_ profile: EQProfile) throws -> EQProfile {
        var stored = profile
        stored.origin = .user
        if !stored.id.hasPrefix("user.") {
            stored.id = "user.\(ParametricEQText.stableIdentifier(for: stored.name))"
        }
        stored.category = stored.category.isEmpty ? "My Presets" : stored.category

        try fileManager.createDirectory(at: presetsDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(stored)
        let destination = presetsDirectory
            .appendingPathComponent("\(sanitise(stored.name)).json")
        try data.write(to: destination, options: .atomic)

        userPresets.removeAll { $0.id == stored.id }
        userPresets.append(stored)
        userPresets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return stored
    }

    public func delete(_ profile: EQProfile) throws {
        guard profile.origin.isDeletable else { return }
        switch profile.origin {
        case .user:
            let url = presetsDirectory.appendingPathComponent("\(sanitise(profile.name)).json")
            if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
            userPresets.removeAll { $0.id == profile.id }
        case .imported:
            let url = importedDirectory.appendingPathComponent("\(sanitise(profile.name)).txt")
            if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
            imported.removeAll { $0.id == profile.id }
        case .builtIn, .autoEq:
            break
        }
    }

    /// Writes a profile out as AutoEq-compatible `ParametricEQ.txt`.
    public func export(_ profile: EQProfile, to url: URL) throws {
        let text = ParametricEQText.serialize(profile)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func sanitise(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\u{0}")
        let cleaned = name.components(separatedBy: illegal).joined(separator: "-")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Profile" : String(trimmed.prefix(120))
    }
}
