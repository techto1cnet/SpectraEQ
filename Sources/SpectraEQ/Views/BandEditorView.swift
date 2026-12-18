import SwiftUI
import SpectraEQCore

/// Ten vertical band strips plus a detail inspector for the selected band.
struct BandEditorView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(Array(state.settings.bands.enumerated()), id: \.element.id) { index, band in
                    BandStrip(index: index, band: band)
                }
            }
            Divider().overlay(theme.gridColor)
            BandInspector()
        }
    }
}

/// One band's compact column: enable toggle, gain slider, numeric readouts.
private struct BandStrip: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.theme) private var theme

    let index: Int
    let band: EQBand

    private var isSelected: Bool { state.selectedBandIndex == index }

    var body: some View {
        VStack(spacing: 5) {
            Text("\(index + 1)")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(isSelected ? theme.backgroundColor : theme.secondaryTextColor)
                .frame(width: 16, height: 16)
                .background(
                    Circle().fill(isSelected ? theme.accentColor : theme.gridColor.opacity(0.5))
                )

            Text(band.type.rawValue)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(theme.secondaryTextColor)

            // Vertical gain slider. Disabled shapes that ignore gain show a dash instead.
            if band.type.usesGain {
                Slider(
                    value: Binding(
                        get: { band.gainDB },
                        set: { newValue in
                            state.updateBand(at: index) { $0.gainDB = newValue }
                        }
                    ),
                    in: BiquadDesign.minGainDB...BiquadDesign.maxGainDB
                )
                .controlSize(.mini)
                // Lay out horizontally at full length, rotate, then reserve the upright footprint.
                .frame(width: 96)
                .rotationEffect(.degrees(-90))
                .frame(width: 44, height: 96)
                .help("Gain for band \(index + 1)")
            } else {
                Rectangle()
                    .fill(theme.gridColor.opacity(0.4))
                    .frame(width: 2, height: 96)
                    .frame(width: 44)
            }

            Text(band.type.usesGain ? String(format: "%+.1f", band.gainDB) : "—")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(band.isEnabled ? theme.textColor : theme.secondaryTextColor)

            Text(band.frequencyLabel)
                .font(.system(size: 9, design: .rounded))
                .foregroundStyle(theme.secondaryTextColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Toggle("", isOn: Binding(
                get: { band.isEnabled },
                set: { newValue in state.updateBand(at: index) { $0.isEnabled = newValue } }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help(band.isEnabled ? "Disable band \(index + 1)" : "Enable band \(index + 1)")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? theme.accentColor.opacity(0.12) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { state.selectedBandIndex = index }
    }
}

/// Numeric editor for whichever band is selected.
private struct BandInspector: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.theme) private var theme

    private var index: Int { min(max(state.selectedBandIndex, 0), EQEngine.bandCount - 1) }
    private var band: EQBand { state.settings.bands[index] }

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text("BAND \(index + 1)")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(theme.secondaryTextColor)
                Text(band.type.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textColor)
            }
            .frame(width: 110, alignment: .leading)

            // A Menu rather than a Picker: the native popup draws its label in a system colour that
            // disappears on light themes. Menu labels take the theme colours directly.
            Menu {
                ForEach(FilterType.allCases) { type in
                    Button(type.displayName) {
                        state.updateBand(at: index) { $0.type = type }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(band.type.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.textColor)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(theme.accentColor)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.backgroundColor.opacity(0.6))
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: 130, alignment: .leading)

            numericField(
                title: "Freq",
                value: band.frequency,
                range: BiquadDesign.minFrequency...BiquadDesign.maxFrequency,
                format: band.frequency >= 1000 ? "%.0f" : "%.1f",
                unit: "Hz",
                step: 1
            ) { newValue in
                state.updateBand(at: index) { $0.frequency = newValue }
            }

            numericField(
                title: "Gain",
                value: band.gainDB,
                range: BiquadDesign.minGainDB...BiquadDesign.maxGainDB,
                format: "%.1f",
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
                format: "%.2f",
                unit: "",
                step: 0.01
            ) { newValue in
                state.updateBand(at: index) { $0.q = newValue }
            }

            Spacer()

            Button {
                state.updateBand(at: index) { band in
                    band.gainDB = 0
                    band.q = band.type.usesGain ? 1.41 : 0.71
                }
            } label: {
                Label("Reset Band", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func numericField(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        format: String,
        unit: String,
        step: Double,
        isEnabled: Bool = true,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(theme.secondaryTextColor)
            HStack(spacing: 4) {
                TextField(
                    title,
                    value: Binding(
                        get: { value },
                        set: { onChange(min(max($0, range.lowerBound), range.upperBound)) }
                    ),
                    format: .number.precision(.fractionLength(step < 0.1 ? 2 : 1))
                )
                .textFieldStyle(.roundedBorder)
                .frame(width: 66)
                .disabled(!isEnabled)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 10))
                        .foregroundStyle(theme.secondaryTextColor)
                }
                Stepper(title, value: Binding(
                    get: { value },
                    set: { onChange(min(max($0, range.lowerBound), range.upperBound)) }
                ), in: range, step: step)
                .labelsHidden()
                .disabled(!isEnabled)
            }
        }
        .opacity(isEnabled ? 1 : 0.4)
    }
}
