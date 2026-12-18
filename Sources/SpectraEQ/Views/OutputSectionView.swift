import SwiftUI
import SpectraEQAudio
import SpectraEQCore

/// Preamp, output boost, limiter and level meters.
struct OutputSectionView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var meter: LevelMeter
    @Environment(\.theme) private var theme

    var body: some View {
        Panel(title: "Output") {
            VStack(alignment: .leading, spacing: 14) {
                gainRow(
                    title: "Preamp",
                    help: "Applied before the filters to leave headroom for boosts.",
                    value: Binding(
                        get: { state.settings.preampDB },
                        set: { state.settings.preampDB = $0 }
                    ),
                    range: -30...12,
                    accessory: AnyView(
                        Toggle("Auto", isOn: Binding(
                            get: { state.settings.autoPreamp },
                            set: { newValue in
                                state.settings.autoPreamp = newValue
                                if newValue { state.recalculatePreamp() }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .help("Keep the preamp set so the composite curve never exceeds 0 dB.")
                    )
                )

                boostRow
                balanceRow

                Divider().overlay(theme.gridColor)

                HStack(spacing: 18) {
                    levelBar(title: "In", value: meter.levels.inputPeak)
                    levelBar(title: "Out", value: meter.levels.outputPeak)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("LIMITER")
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(theme.secondaryTextColor)
                        Text(
                            meter.levels.limiterReductionDB < -0.05
                                ? String(format: "%.1f dB", meter.levels.limiterReductionDB)
                                : "—"
                        )
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(
                            meter.levels.limiterReductionDB < -1
                                ? theme.warningColor
                                : theme.textColor
                        )
                    }
                }
            }
        }
    }

    /// Output boost as a percentage of unity, moved in 10 % steps. Shows the decibel equivalent
    /// alongside so the amplitude ratio stays visible.
    @ViewBuilder
    private var boostRow: some View {
        let percent = Binding<Double>(
            get: { state.settings.outputBoostPercent },
            set: { state.settings.outputBoostPercent = OutputBoost.snapped($0) }
        )
        let unity = percent.wrappedValue == OutputBoost.unityPercent
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Output Boost")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.textColor)
                Spacer()
                Text(String(format: "%.0f%%  ·  %+.1f dB", percent.wrappedValue, state.settings.outputBoostDB))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.secondaryTextColor)
                Toggle("Limiter", isOn: Binding(
                    get: { state.settings.limiterEnabled },
                    set: { state.settings.limiterEnabled = $0 }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help("Soft-knee peak limiter that prevents the boost from clipping.")
            }
            HStack(spacing: 8) {
                Slider(
                    value: percent,
                    in: OutputBoost.minimumPercent...OutputBoost.maximumPercent,
                    step: OutputBoost.stepPercent
                )
                .controlSize(.small)
                Stepper(
                    "Output boost",
                    value: percent,
                    in: OutputBoost.minimumPercent...OutputBoost.maximumPercent,
                    step: OutputBoost.stepPercent
                )
                .labelsHidden()
                Button("100%") { state.settings.outputBoostPercent = OutputBoost.unityPercent }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(unity)
                    .help("Return the output to unity gain.")
            }
            .help("Overall level after equalisation. Each step is 10%; 100% leaves the level unchanged.")
        }
    }

    /// Stereo balance between the left and right channels. The channel the slider leans away from
    /// is attenuated; the other stays at its own level, so centring it never changes the level.
    @ViewBuilder
    private var balanceRow: some View {
        let value = Binding<Double>(
            get: { state.settings.balance },
            set: { state.settings.balance = min(max($0, -1), 1) }
        )
        let centered = abs(value.wrappedValue) < 0.005
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Balance")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.textColor)
                Spacer()
                Text(balanceLabel(value.wrappedValue))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.secondaryTextColor)
            }
            HStack(spacing: 8) {
                Text("L")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.secondaryTextColor)
                Slider(value: value, in: -1...1, step: 0.05)
                    .controlSize(.small)
                Text("R")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.secondaryTextColor)
                Button("Center") { state.settings.balance = 0 }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(centered)
                    .help("Return balance to center.")
            }
            .help("Shifts level between the left and right channels; the louder side stays unchanged.")
        }
    }

    private func balanceLabel(_ value: Double) -> String {
        if abs(value) < 0.005 { return "Center" }
        let percent = Int((abs(value) * 100).rounded())
        return value < 0 ? "L \(percent)%" : "R \(percent)%"
    }

    @ViewBuilder
    private func gainRow(
        title: String,
        help: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        accessory: AnyView
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.textColor)
                Spacer()
                Text(String(format: "%+.1f dB", value.wrappedValue))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.secondaryTextColor)
                accessory
            }
            Slider(value: value, in: range)
                .controlSize(.small)
                .help(help)
        }
    }

    /// Peak meter with a decibel scale; silence collapses to nothing rather than to -∞.
    @ViewBuilder
    private func levelBar(title: String, value: Float) -> some View {
        let db = value > 0 ? 20 * log10(Double(value)) : -120.0
        let normalised = min(max((db + 60) / 60, 0), 1)

        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(theme.secondaryTextColor)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.gridColor.opacity(0.5))
                    Capsule()
                        .fill(db > -0.2 ? theme.warningColor : theme.accentColor)
                        .frame(width: proxy.size.width * normalised)
                }
            }
            .frame(width: 120, height: 7)
            Text(db > -119 ? String(format: "%.1f dBFS", db) : "-∞")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(theme.secondaryTextColor)
        }
    }
}

/// Output device and stream format controls.
struct AudioSettingsView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.theme) private var theme

    var body: some View {
        Panel(title: "Audio Device") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Output", selection: Binding(
                    get: { state.settings.followSystemDefaultDevice ? nil : state.settings.outputDeviceUID },
                    set: { state.selectDevice(uid: $0) }
                )) {
                    OutputDeviceOptions(state: state)
                }
                .frame(maxWidth: 320)

                Toggle("Switch to Bluetooth when it becomes the Mac's output", isOn: Binding(
                    get: { state.settings.autoSwitchToBluetooth },
                    set: { state.setAutoSwitchToBluetooth($0) }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .disabled(state.settings.followSystemDefaultDevice)

                Picker("Input source", selection: Binding(
                    get: { state.settings.inputSourceUID },
                    set: { state.selectInputSource(uid: $0) }
                )) { InputSourceOptions(state: state) }
                .frame(maxWidth: 320)
                .help("Mixes a Bluetooth or other input device with the system audio before the equaliser.")

                Toggle("Exclusive mode", isOn: Binding(
                    get: { state.settings.inputSourceIsExclusive },
                    set: { state.setSelectedInputExclusive($0) }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .disabled(state.settings.inputSourceUID == nil)
                .help("Takes the selected input source away from other apps while SpectraEQ is equalising. Released when it stops.")

                Text(inputNote)
                    .font(.system(size: 10))
                    .foregroundStyle(theme.secondaryTextColor)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Text("Current")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.secondaryTextColor)
                    Text(state.currentFormatDescription)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(theme.textColor)
                        .textSelection(.enabled)
                }

                if state.availableFormats.isEmpty {
                    Text("This device does not publish selectable stream formats.")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.secondaryTextColor)
                } else {
                    HStack(spacing: 10) {
                        Picker("Format", selection: Binding<AudioFormatDescriptor?>(
                            get: { matchingFormat },
                            set: { if let format = $0 { state.apply(format: format) } }
                        )) {
                            Text("Follow device").tag(AudioFormatDescriptor?.none)
                            Divider()
                            ForEach(state.availableFormats) { format in
                                Text("\(format.displayName)  ·  \(format.bitRateLabel)")
                                    .tag(AudioFormatDescriptor?.some(format))
                            }
                        }
                        .frame(maxWidth: 320)

                        Button("Follow Device") { state.followDeviceFormat() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(state.settings.formatSettings.followDeviceFormat)
                    }

                    Text("Changing the hardware format restarts the audio engine.")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.secondaryTextColor)
                }

                Divider().overlay(theme.gridColor)

                Toggle("Open at login", isOn: Binding(
                    get: { state.launchesAtLogin },
                    set: { state.setLaunchesAtLogin($0) }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                Toggle("Show this window at launch", isOn: $state.settings.openWindowOnLaunch)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                Toggle("Hide the Dock icon when the window is closed", isOn: $state.settings.hideDockIconInBackground)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                Toggle("Start equalising when SpectraEQ launches", isOn: Binding(
                    get: { state.settings.startEngineOnLaunch },
                    set: { state.settings.startEngineOnLaunch = $0 }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
            }
        }
    }

    private var inputNote: String {
        if let status = state.inputStatus { return status }
        if state.inputDevices.isEmpty { return "No Bluetooth or other input devices are connected." }
        return "Choosing a headset's own microphone makes macOS drop that headset to call quality."
    }

    /// The format entry that corresponds to the user's current request, if any.
    private var matchingFormat: AudioFormatDescriptor? {
        guard !state.settings.formatSettings.followDeviceFormat else { return nil }
        let settings = state.settings.formatSettings
        return state.availableFormats.first {
            $0.sampleRate == settings.requestedSampleRate && $0.format == settings.requestedFormat
        }
    }
}
