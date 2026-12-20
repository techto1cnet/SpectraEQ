import SwiftUI
import UniformTypeIdentifiers
import SpectraEQCore

/// The profile drop-down in the toolbar: grouped menu for quick picks, plus a searchable browser
/// for the full AutoEq catalogue.
struct ProfileMenu: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.faceplate) private var face

    @ViewState private var showingBrowser = false
    @ViewState private var showingSavePrompt = false
    @ViewState private var presetName = ""

    var body: some View {
        HStack(spacing: 8) {
            Button {
                showingBrowser = true
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(state.selectedProfileName)
                            .font(.system(size: 12, weight: .semibold))
                            .textCase(nil)
                            .lineLimit(1)
                        Text(
                            state.isLibraryLoading
                                ? "Loading profiles…"
                                : "\(state.libraryProfileCount) profiles"
                        )
                        .font(.system(size: 9))
                        .textCase(nil)
                        .foregroundStyle(face.subdued)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .frame(minWidth: 180, alignment: .leading)
                .padding(.vertical, 2)
            }
            .buttonStyle(KeyStyle())
            .help("Browse built-in presets and the bundled AutoEq catalogue")

            Menu {
                Section("Quick Presets") {
                    ForEach(BuiltInPresets.all) { preset in
                        Button(preset.name) { state.apply(profile: preset) }
                    }
                }
                Divider()
                Button("Browse All Profiles…") { showingBrowser = true }
                Button("Import Profile (.txt)…") { importProfile() }
                Button("Export Current as .txt…") { exportProfile() }
                Button("Copy Current as AutoEq Text") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state.currentProfileAsText(), forType: .string)
                    state.statusMessage = "Copied to the clipboard"
                }
                Divider()
                Button("Save Current as Preset…") {
                    presetName = state.selectedProfileName == "Custom" ? "" : state.selectedProfileName
                    showingSavePrompt = true
                }
                Button("Reset to Flat") { state.resetBands() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .tint(face.ink)
            .foregroundStyle(face.ink)
            .frame(width: 28)
            .help("Profile actions")
        }
        .sheet(isPresented: $showingBrowser) {
            ProfileBrowserView()
                .environmentObject(state)
                .environment(\.faceplate, face)
                .preferredColorScheme(face.colorScheme)
        }
        .alert("Save Preset", isPresented: $showingSavePrompt) {
            TextField("Preset name", text: $presetName)
            Button("Save") { state.saveCurrentAsPreset(named: presetName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current ten bands and preamp are stored in your personal preset library.")
        }
    }

    private func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .text]
        panel.allowsOtherFileTypes = true
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose an AutoEq ParametricEQ.txt or GraphicEQ.txt file"
        panel.prompt = "Import"
        if panel.runModal() == .OK, let url = panel.url {
            state.importProfile(from: url)
        }
    }

    private func exportProfile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(state.selectedProfileName) ParametricEQ.txt"
        panel.message = "Export the current settings in AutoEq ParametricEQ format"
        if panel.runModal() == .OK, let url = panel.url {
            state.exportCurrentProfile(to: url)
        }
    }
}

/// Searchable list over the whole profile library.
struct ProfileBrowserView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.faceplate) private var face
    @Environment(\.dismiss) private var dismiss

    @ViewState private var query = ""
    @ViewState private var selection: EQProfile?

    private var results: [EQProfile] {
        state.searchProfiles(query)
    }

    var body: some View {
        // Searching scans the whole catalogue, so do it once per redraw.
        let matches = query.isEmpty || state.isLibraryLoading ? [] : results

        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(face.subdued)
                TextField("Search \(state.libraryProfileCount) profiles by model or measurement source", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                Button("Done") { dismiss() }
                    .buttonStyle(KeyStyle())
                    .controlSize(.small)
            }
            .padding(12)
            .background(face.plate[1])

            Groove()

            if state.isLibraryLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading the AutoEq catalogue…")
                        .font(.system(size: 12))
                        .foregroundStyle(face.subdued)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if query.isEmpty {
                // No query: show the grouped structure so the catalogue is browsable.
                List {
                    ForEach(state.profileGroups) { group in
                        Section(group.title) {
                            ForEach(group.profiles) { profile in
                                row(profile)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            } else if matches.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 26))
                        .foregroundStyle(face.subdued)
                    Text("Nothing matched “\(query)”")
                        .foregroundStyle(face.subdued)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(matches) { profile in
                        row(profile)
                    }
                }
                .listStyle(.inset)
            }

            Groove()

            HStack {
                if let provenance = state.catalogueProvenance {
                    Text("Catalogue: \(provenance)")
                        .font(.system(size: 10))
                        .foregroundStyle(face.subdued)
                        .textSelection(.enabled)
                }
                Spacer()
                if !state.libraryWarnings.isEmpty {
                    Text("\(state.libraryWarnings.count) profile warnings")
                        .font(.system(size: 10))
                        .foregroundStyle(face.warning)
                        .help(state.libraryWarnings.prefix(8).joined(separator: "\n"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(face.plate[1])
        }
        .frame(width: 620, height: 520)
        .background(face.plate[0])
    }

    @ViewBuilder
    private func row(_ profile: EQProfile) -> some View {
        let isActive = state.settings.selectedProfileID == profile.id
        Button {
            state.apply(profile: profile)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isActive ? face.lamp : face.subdued.opacity(0.5))
                VStack(alignment: .leading, spacing: 1) {
                    Text(profile.name)
                        .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(face.ink)
                    HStack(spacing: 6) {
                        Text(profile.category.isEmpty ? profile.origin.displayName : profile.category)
                        Text("·")
                        Text("\(profile.activeBandCount) active bands")
                        Text("·")
                        Text(String(format: "preamp %.1f dB", profile.preampDB))
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(face.subdued)
                }
                Spacer()
                if profile.origin.isDeletable {
                    Button {
                        state.deleteProfile(profile)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(face.subdued)
                    .help("Delete this profile")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
