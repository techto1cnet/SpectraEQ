import SwiftUI
import SpectraEQCore

/// Ten vertical band strips plus a detail inspector for the selected band.
struct BandEditorView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.faceplate) private var face

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                ForEach(Array(state.settings.bands.enumerated()), id: \.element.id) { index, band in
                    BandStrip(index: index, band: band)
                }
            }
            Groove()
            BandInspector()
        }
    }
}

/// One band's compact column: enable toggle, gain slider, numeric readouts.
private struct BandStrip: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.faceplate) private var face

    let index: Int
    let band: EQBand

    private var isSelected: Bool { state.selectedBandIndex == index }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Text("\(index + 1)").font(.scale(12))
                // The same shapes the inspector offers, pickable without selecting the band first.
                Menu {
                    ForEach(FilterType.allCases) { type in
                        Button(type.displayName) {
                            state.selectedBandIndex = index
                            state.updateBand(at: index) { $0.type = type }
                        }
                    }
                } label: {
                    // A menu label would otherwise take the system accent colour, not the panel ink.
                    Text(band.type.rawValue)
                        .font(.legend(8))
                        .foregroundStyle(isSelected ? face.ink : face.subdued)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Filter shape for band \(index + 1)")
                .accessibilityLabel("Band \(index + 1) filter type")
            }
            .foregroundStyle(isSelected ? face.ink : face.subdued)

            // Shapes that ignore gain have no fader to move.
            if band.type.usesGain {
                Fader(
                    title: "Gain for band \(index + 1)",
                    value: band.gainDB,
                    range: BiquadDesign.minGainDB...BiquadDesign.maxGainDB
                ) { newValue in
                    state.selectedBandIndex = index
                    state.updateBand(at: index) { $0.gainDB = newValue }
                }
            } else {
                Legend(text: "no gain", size: 7).rotationEffect(.degrees(-90)).frame(width: 40, height: 118)
            }

            Text(band.type.usesGain ? String(format: "%+.1f", band.gainDB) : "—")
                .font(.scale(12))
                .foregroundStyle(band.isEnabled ? face.ink : face.subdued)

            // Side by side so the strip keeps the height it had with a plain frequency label.
            HStack(spacing: 3) {
                StripField(
                    title: "Frequency for band \(index + 1)",
                    value: band.frequency,
                    range: BiquadDesign.minFrequency...BiquadDesign.maxFrequency,
                    fractionDigits: 0
                ) { newValue in
                    state.selectedBandIndex = index
                    state.updateBand(at: index) { $0.frequency = newValue }
                }

                StripField(
                    title: "Q for band \(index + 1)",
                    value: band.q,
                    range: BiquadDesign.minQ...BiquadDesign.maxQ,
                    fractionDigits: 2
                ) { newValue in
                    state.selectedBandIndex = index
                    state.updateBand(at: index) { $0.q = newValue }
                }
            }

            Button {
                state.updateBand(at: index) { $0.isEnabled.toggle() }
            } label: {
                Lamp(isOn: band.isEnabled)
            }
            .buttonStyle(KeyStyle())
            .help(band.isEnabled ? "Disable band \(index + 1)" : "Enable band \(index + 1)")
            .accessibilityLabel("Band \(index + 1) enabled")
            .accessibilityValue(band.isEnabled ? "On" : "Off")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(isSelected ? Color.black.opacity(face.isDark ? 0.35 : 0.09) : Color.clear)
        .overlay(alignment: .trailing) { face.groove.frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { state.selectedBandIndex = index }
    }
}

/// Narrow readout window inside a band strip that accepts a typed value.
private struct StripField: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let fractionDigits: Int
    let onChange: (Double) -> Void

    var body: some View {
        TextField(
            title,
            value: Binding(
                get: { value },
                set: { onChange(min(max($0, range.lowerBound), range.upperBound)) }
            ),
            format: .number.precision(.fractionLength(fractionDigits)).grouping(.never)
        )
        .textFieldStyle(.plain)
        .font(.scale(10))
        .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.42))
        .multilineTextAlignment(.center)
        .tint(Color(red: 1, green: 0.78, blue: 0.42))
        .padding(.vertical, 2)
        .frame(width: 44)
        .recessed(Color(white: 0.08))
        .accessibilityLabel(title)
    }
}

/// Numeric editor for whichever band is selected.
private struct BandInspector: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.faceplate) private var face

    private var index: Int { min(max(state.selectedBandIndex, 0), EQEngine.bandCount - 1) }
    private var band: EQBand { state.settings.bands[index] }

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Legend(text: "Band")
                Text("\(index + 1)")
                    .font(.scale(28))
                    .foregroundStyle(face.ink)
            }
            .frame(width: 44, alignment: .leading)

            // A Menu rather than a Picker: the native popup draws its label in a system colour that
            // disappears on light themes. Menu labels take the theme colours directly.
            Menu {
                ForEach(FilterType.allCases) { type in
                    Button(type.displayName) {
                        state.updateBand(at: index) { $0.type = type }
                    }
                }
            } label: {
                Text(band.type.displayName.uppercased())
                    .font(.legend(10))
                    .foregroundStyle(face.ink)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: 130, alignment: .leading)

            numericField(
                title: "Freq",
                logarithmic: true,
                value: band.frequency,
                range: BiquadDesign.minFrequency...BiquadDesign.maxFrequency,
                unit: "Hz",
                step: 1
            ) { newValue in
                state.updateBand(at: index) { $0.frequency = newValue }
            }

            numericField(
                title: "Gain",
                value: band.gainDB,
                range: BiquadDesign.minGainDB...BiquadDesign.maxGainDB,
                unit: "dB",
                step: 0.1,
                isEnabled: band.type.usesGain
            ) { newValue in
                state.updateBand(at: index) { $0.gainDB = newValue }
            }

            numericField(
                title: "Q",
                value: band.q,
                range: BiquadDesign.minQ...BiquadDesign.maxQ,
                unit: "",
                step: 0.01
            ) { newValue in
                state.updateBand(at: index) { $0.q = newValue }
            }

            Spacer()

            Button("Reset Band") {
                state.updateBand(at: index) { band in
                    band.gainDB = 0
                    band.q = band.type.usesGain ? 1.41 : 0.71
                }
            }
            .buttonStyle(KeyStyle())
        }
    }

    /// A knob for turning and a readout window for typing an exact value.
    private func numericField(
        title: String,
        logarithmic: Bool = false,
        value: Double,
        range: ClosedRange<Double>,
        unit: String,
        step: Double,
        isEnabled: Bool = true,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        let clamped: (Double) -> Void = { onChange(min(max($0, range.lowerBound), range.upperBound)) }
        return HStack(spacing: 4) {
            Knob(title: title, value: value, range: range, logarithmic: logarithmic, diameter: 40, onChange: clamped)
            VStack(alignment: .leading, spacing: 3) {
                Legend(text: unit.isEmpty ? title : "\(title) \(unit)")
                TextField(
                    title,
                    value: Binding(get: { value }, set: clamped),
                    format: .number.precision(.fractionLength(step < 0.1 ? 2 : 1)).grouping(.never)
                )
                .textFieldStyle(.plain)
                .font(.scale(14))
                .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.42))
                .multilineTextAlignment(.trailing)
                .tint(Color(red: 1, green: 0.78, blue: 0.42))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(width: 70)
                .recessed(Color(white: 0.08))
            }
        }
        .disabled(!isEnabled)
        .allowsHitTesting(isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
    }
}
