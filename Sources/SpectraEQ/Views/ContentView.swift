import SwiftUI
import SpectraEQCore

struct ContentView: View {
    @EnvironmentObject private var state: AppState

    private var theme: Theme { state.settings.theme }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 12) {
                toolbar
                // The plot takes whatever the controls leave; the controls scroll when short of room.
                AnalyzerView()
                    .frame(height: max(200, proxy.size.height - (state.showsSettings ? 640 : 620)))
                ScrollView {
                    VStack(spacing: 12) {
                        if state.showsSettings {
                            HStack(alignment: .top, spacing: 12) {
                                AppearanceView()
                                AudioSettingsView().frame(width: 400)
                            }
                        }
                        Panel(title: "Parametric Bands") { BandEditorView() }
                        OutputSectionView()
                    }
                }
                statusBar
            }
            .padding(14)
        }
        .frame(minWidth: 940, minHeight: 620)
        .background(theme.backgroundColor)
        .environment(\.theme, theme)
        .preferredColorScheme(theme.colorScheme)
        .tint(theme.accentColor)
        .animation(.easeInOut(duration: 0.18), value: state.showsSettings)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button {
                state.toggleEngine()
            } label: {
                Label(
                    state.engineState.isRunning ? "Equalising" : "Start",
                    systemImage: state.engineState.isRunning ? "power.circle.fill" : "power.circle"
                )
                .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(state.engineState.isRunning ? theme.accentColor : theme.secondaryTextColor)
            .help(state.engineState.isRunning
                ? "Stop processing and return audio to the system path"
                : "Capture system audio and apply the equaliser")

            Toggle(isOn: Binding(
                get: { state.settings.isBypassed },
                set: { state.settings.isBypassed = $0 }
            )) {
                Label("Bypass", systemImage: "arrow.triangle.branch")
            }
            .toggleStyle(.button)
            .help("Pass audio through untouched while keeping the engine running")

            Divider().frame(height: 22).overlay(theme.gridColor)

            ProfileMenu()

            Spacer()

            engineBadge

            Button {
                state.showsSettings.toggle()
            } label: {
                Label("Settings", systemImage: state.showsSettings ? "chevron.up" : "gearshape")
            }
            .buttonStyle(.bordered)
            .help("Show appearance, device and output settings")
        }
    }

    private var engineBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(badgeColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(state.engineState.isRunning ? "System audio" : state.engineState.description)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.textColor)
                Text(deviceSummary)
                    .font(.system(size: 9))
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(theme.surfaceColor))
    }

    private var badgeColor: Color {
        switch state.engineState {
        case .running: return theme.accentColor
        case .starting: return theme.warningColor
        case .stopped: return theme.secondaryTextColor
        case .failed: return theme.warningColor
        }
    }

    private var deviceSummary: String {
        guard let device = state.activeDevice else { return "No output device" }
        let rate = state.engine.activeSampleRate
        if state.engineState.isRunning, rate > 0 {
            return String(format: "%@ · %.1f kHz", device.displayName, rate / 1000)
        }
        return device.displayName
    }

    // MARK: Status bar

    private var statusBar: some View {
        HStack(spacing: 10) {
            if let error = state.errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.warningColor)
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.warningColor)
                    .textSelection(.enabled)
                    .lineLimit(2)
                Button("Dismiss") { state.errorMessage = nil }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            } else if let message = state.statusMessage {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(theme.accentColor)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.secondaryTextColor)
            } else {
                Text("Drag the numbered handles to shape the curve · \(state.libraryProfileCount) profiles available")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.secondaryTextColor)
            }
            Spacer()
            Text(String(format: "Preamp %+.1f dB · Boost %.0f%%", state.settings.preampDB, state.settings.outputBoostPercent))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(theme.secondaryTextColor)
        }
        .frame(height: 18)
    }
}
