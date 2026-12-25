import SwiftUI
import SpectraEQAudio
import SpectraEQCore

/// Level meters beside the preamp, output and balance knobs.
struct OutputSectionView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var meter: LevelMeter
    @Environment(\.faceplate) private var face

    var body: some View {
        Panel(title: "Output") {
            HStack(alignment: .top, spacing: 0) {
                HStack(spacing: 10) {
                    NeedleMeter(title: "Input", peak: meter.levels.inputPeak, meterFace: state.settings.meterFace)
                    NeedleMeter(title: "Output", peak: meter.levels.outputPeak, meterFace: state.settings.meterFace)
                }
                .padding(.top, 6)
                Spacer(minLength: 8)
                preampControl
                Spacer(minLength: 8)
                boostControl
                Spacer(minLength: 8)
                balanceControl
            }
        }
    }

    private var preampControl: some View {
        control(
            "Preamp",
            reading: String(format: "%+.1f dB", state.settings.preampDB),
            knob: Knob(title: "Preamp", value: state.settings.preampDB, range: -30...EQParameters.maxPreampDB, resetValue: 0) {
                // Setting it by hand takes over from Auto, which would otherwise overwrite it.
                state.settings.autoPreamp = false
                state.settings.preampDB = $0
            }
        ) {
            LampKey(title: "Auto", isOn: Binding(
                get: { state.settings.autoPreamp },
                set: { newValue in
                    state.settings.autoPreamp = newValue
                    if newValue { state.recalculatePreamp() }
                }
            ))
            .help("Keep the preamp set so the composite curve never exceeds 0 dB.")
        }
        .help("Applied before the filters to leave headroom for boosts.")
    }

    /// Output boost in whole decibels, moved in 1 dB steps.
    private var boostControl: some View {
        control(
            "Output",
            reading: String(format: "%+.0f dB", state.settings.outputBoostDB),
            knob: Knob(
                title: "Output boost",
                value: state.settings.outputBoostDB,
                range: OutputBoost.minimumDB...OutputBoost.maximumDB,
                resetValue: OutputBoost.unityDB
            ) { state.settings.outputBoostDB = OutputBoost.snapped($0) }
        ) {
            HStack(spacing: 6) {
                LampKey(title: "Limiter", isOn: Binding(
                    get: { state.settings.limiterEnabled },
                    set: { state.settings.limiterEnabled = $0 }
                ))
                .help("Soft-knee peak limiter that prevents the boost from clipping.")
                // Lights when the limiter is pulling the level down, or the output goes over full scale.
                Lamp(
                    isOn: meter.levels.limiterReductionDB < -0.5 || meter.levels.outputPeak > 1.0,
                    color: face.warning
                )
                .help(String(format: "Peak warning. Limiting %.1f dB", meter.levels.limiterReductionDB))
                Legend(text: "Peak", size: 7)
            }
        }
        .help("Overall level after equalisation. Each step is 1 dB; 0 dB leaves the level unchanged.")
    }

    /// Stereo balance between the left and right channels. The channel the knob leans away from
    /// is attenuated; the other stays at its own level, so centring it never changes the level.
    private var balanceControl: some View {
        control(
            "Balance",
            reading: balanceLabel(state.settings.balance),
            knob: Knob(title: "Balance", value: state.settings.balance, range: -1...1, resetValue: 0) {
                state.settings.balance = min(max(($0 * 20).rounded() / 20, -1), 1)
            }
        ) {
            Button("Center") { state.settings.balance = 0 }
                .buttonStyle(KeyStyle())
                .disabled(abs(state.settings.balance) < 0.005)
        }
        .help("Shifts level between the left and right channels; the louder side stays unchanged.")
    }

    private func balanceLabel(_ value: Double) -> String {
        if abs(value) < 0.005 { return "Center" }
        let percent = Int((abs(value) * 100).rounded())
        return value < 0 ? "L \(percent)%" : "R \(percent)%"
    }

    private func control<Accessory: View>(
        _ title: String,
        reading: String,
        knob: Knob,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        VStack(spacing: 3) {
            Legend(text: title)
            knob
            Text(reading)
                .font(.scale(12))
                .foregroundStyle(face.ink)
            accessory()
        }
        .frame(width: 112)
    }
}

/// Output device and stream format controls.
struct AudioSettingsView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.faceplate) private var face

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
                    .foregroundStyle(face.subdued)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Text("Current")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(face.subdued)
                    Text(state.currentFormatDescription)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(face.ink)
                        .textSelection(.enabled)
                }

                if state.availableFormats.isEmpty {
                    Text("This device does not publish selectable stream formats.")
                        .font(.system(size: 11))
                        .foregroundStyle(face.subdued)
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
                        .foregroundStyle(face.subdued)
                }

                Groove()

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
