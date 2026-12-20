import SwiftUI
import SpectraEQCore

struct ContentView: View {
    @EnvironmentObject private var state: AppState

    private var theme: Theme { state.settings.theme }
    private var face: Faceplate { state.settings.faceplate }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 12) {
                toolbar
                // The plot takes whatever the controls leave; the controls scroll when short of room.
                AnalyzerView()
                    .frame(height: max(210, proxy.size.height - (state.showsSettings ? 620 : 604)))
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
        .background(BrushedPlate())
        .environment(\.theme, theme)
        .environment(\.faceplate, face)
        .preferredColorScheme(face.colorScheme)
        .tint(face.lamp)
        .animation(.easeInOut(duration: 0.18), value: state.showsSettings)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 14) {
            Text("SpectraEQ")
                .font(.custom("Futura-Bold", size: 17))
                .tracking(2)
                .foregroundStyle(face.ink)

            Button("Power") { state.toggleEngine() }
                .buttonStyle(KeyStyle(lit: state.engineState.isRunning))
                .help(state.engineState.isRunning
                    ? "Stop processing and return audio to the system path"
                    : "Capture system audio and apply the equaliser")

            LampKey(title: "Bypass", isOn: Binding(
                get: { state.settings.isBypassed },
                set: { state.settings.isBypassed = $0 }
            ))
            .help("Pass audio through untouched while keeping the engine running")

            ProfileMenu()

            Spacer()

            engineReadout

            LampKey(title: "Setup", isOn: $state.showsSettings)
                .help("Show appearance, device and output settings")
        }
    }

    /// The lit window showing where audio is going.
    private var engineReadout: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text((state.engineState.isRunning ? "System audio" : state.engineState.description).uppercased())
                .font(.legend(8))
                .tracking(1.2)
                .foregroundStyle(state.engineState.isRunning ? theme.accentColor : theme.secondaryTextColor)
            Text(deviceSummary)
                .font(.scale(12))
                .foregroundStyle(theme.textColor)
                .lineLimit(1)
        }
        .frame(minWidth: 150, alignment: .trailing)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .recessed(theme.backgroundColor)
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
            Lamp(isOn: state.errorMessage != nil, color: face.warning)
            if let error = state.errorMessage {
                Text(error)
                    .foregroundStyle(face.warning)
                    .textSelection(.enabled)
                    .lineLimit(2)
                Button("Dismiss") { state.errorMessage = nil }
                    .buttonStyle(KeyStyle())
            } else {
                Text(state.statusMessage
                    ?? "Drag the numbered markers to shape the curve · \(state.libraryProfileCount) profiles")
                    .foregroundStyle(face.subdued)
            }
            Spacer()
            Text(String(format: "PREAMP %+.1f dB   OUTPUT %+.0f dB", state.settings.preampDB, state.settings.outputBoostDB))
                .font(.scale(11))
                .foregroundStyle(face.subdued)
        }
        .font(.system(size: 11))
        .frame(height: 22)
    }
}
