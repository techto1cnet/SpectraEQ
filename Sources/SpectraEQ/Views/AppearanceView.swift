import SwiftUI
import SpectraEQCore

/// Theme, analyser style and analyser calibration controls.
struct AppearanceView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.faceplate) private var face

    private static let fftSizes = [1_024, 2_048, 4_096, 8_192]
    private static let curveRanges: [Double] = [6, 12, 18, 24, 30]

    var body: some View {
        Panel(title: "Appearance & Analyser") {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(
                    columns: [GridItem(.flexible()), GridItem(.flexible())],
                    alignment: .leading,
                    spacing: 10
                ) {
                    labelled("Faceplate") {
                        Picker("", selection: Binding(
                            get: { state.settings.faceplate },
                            set: { state.settings.faceplate = $0 }
                        )) {
                            ForEach(Faceplate.allCases) { finish in
                                Text(finish.rawValue).tag(finish)
                            }
                        }
                        .labelsHidden()
                    }

                    labelled("VU Meters") {
                        Picker("", selection: Binding(
                            get: { state.settings.meterFace },
                            set: { state.settings.meterFace = $0 }
                        )) {
                            ForEach(MeterFace.allCases) { meter in
                                Text(meter.rawValue).tag(meter)
                            }
                        }
                        .labelsHidden()
                    }

                    labelled("Display Colours") {
                        Picker("", selection: Binding(
                            get: { state.settings.themeID },
                            set: { state.settings.themeID = $0 }
                        )) {
                            ForEach(Theme.all) { item in
                                Text(item.name).tag(item.id)
                            }
                        }
                        .labelsHidden()
                    }

                    labelled("Analyser Style") {
                        Picker("", selection: Binding(
                            get: { state.settings.analyzerStyle },
                            set: { state.settings.analyzerStyle = $0 }
                        )) {
                            ForEach(AnalyzerStyle.allCases) { style in
                                Label(style.displayName, systemImage: style.symbolName).tag(style)
                            }
                        }
                        .labelsHidden()
                    }

                    labelled("Spectra Shown") {
                        Picker("", selection: Binding(
                            get: { state.settings.spectrumDisplayMode },
                            set: { state.settings.spectrumDisplayMode = $0 }
                        )) {
                            ForEach(SpectrumDisplayMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                    }

                    labelled("Resolution") {
                        Picker("", selection: Binding(
                            get: { state.settings.analyzerResolution },
                            set: { state.settings.analyzerResolution = $0 }
                        )) {
                            ForEach(AnalyzerResolution.allCases) { resolution in
                                Text(resolution.displayName).tag(resolution)
                            }
                        }
                        .labelsHidden()
                    }

                    labelled("FFT Window") {
                        Picker("", selection: Binding(
                            get: { state.settings.analyzerWindow },
                            set: { state.settings.analyzerWindow = $0 }
                        )) {
                            ForEach(AnalyzerWindow.allCases) { window in
                                Text(window.rawValue).tag(window)
                            }
                        }
                        .labelsHidden()
                    }

                    labelled("FFT Size") {
                        Picker("", selection: Binding(
                            get: { state.settings.fftSize },
                            set: { state.settings.fftSize = $0 }
                        )) {
                            ForEach(Self.fftSizes, id: \.self) { size in
                                Text(verbatim: "\(size)").tag(size)
                            }
                        }
                        .labelsHidden()
                    }

                    labelled("Curve Range") {
                        Picker("", selection: Binding(
                            get: { state.settings.curveRangeDB },
                            set: { state.settings.curveRangeDB = $0 }
                        )) {
                            ForEach(Self.curveRanges, id: \.self) { range in
                                Text("± \(Int(range)) dB").tag(range)
                            }
                        }
                        .labelsHidden()
                    }

                    labelled("Tilt") {
                        HStack(spacing: 6) {
                            Slider(
                                value: Binding(
                                    get: { state.settings.analyzerTiltDBPerOctave },
                                    set: { state.settings.analyzerTiltDBPerOctave = $0 }
                                ),
                                in: 0...6
                            )
                            .controlSize(.small)
                            Text(String(format: "%.1f dB/oct", state.settings.analyzerTiltDBPerOctave))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(face.subdued)
                                .frame(width: 74, alignment: .trailing)
                        }
                        .help("3 dB per octave renders pink noise as a flat line.")
                    }
                }

                HStack(spacing: 16) {
                    Toggle("Peak hold", isOn: Binding(
                        get: { state.settings.showPeakHold },
                        set: { state.settings.showPeakHold = $0 }
                    ))
                    Toggle("Response curve", isOn: Binding(
                        get: { state.settings.showResponseCurve },
                        set: { state.settings.showResponseCurve = $0 }
                    ))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)

                HStack(spacing: 10) {
                    Text("Analyser floor")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(face.ink)
                    Slider(
                        value: Binding(
                            get: { state.settings.analyzerFloorDB },
                            set: { state.settings.analyzerFloorDB = min($0, state.settings.analyzerCeilingDB - 12) }
                        ),
                        in: -120...(-30)
                    )
                    .controlSize(.small)
                    Text(String(format: "%.0f dB", state.settings.analyzerFloorDB))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(face.subdued)
                        .frame(width: 56, alignment: .trailing)
                }
            }
        }
    }

    @ViewBuilder
    private func labelled<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Legend(text: title)
            content()
        }
    }
}
