import SwiftUI
import SpectraEQCore

/// Maps between frequency/decibel values and view coordinates.
struct PlotGeometry {
    var size: CGSize
    var minFrequency: Double = 20
    var maxFrequency: Double = 20_000
    var rangeDB: Double = 18

    private var logMin: Double { log10(minFrequency) }
    private var logMax: Double { log10(maxFrequency) }

    func x(forFrequency frequency: Double) -> CGFloat {
        let clamped = min(max(frequency, minFrequency), maxFrequency)
        let t = (log10(clamped) - logMin) / (logMax - logMin)
        return CGFloat(t) * size.width
    }

    func frequency(forX x: CGFloat) -> Double {
        let t = min(max(Double(x / max(size.width, 1)), 0), 1)
        return pow(10, logMin + t * (logMax - logMin))
    }

    /// Vertical position for a gain value on the EQ curve scale.
    func y(forDB db: Double) -> CGFloat {
        let clamped = min(max(db, -rangeDB), rangeDB)
        let t = (clamped + rangeDB) / (2 * rangeDB)
        return size.height * CGFloat(1 - t)
    }

    func db(forY y: CGFloat) -> Double {
        let t = min(max(Double(1 - y / max(size.height, 1)), 0), 1)
        return t * 2 * rangeDB - rangeDB
    }

    /// Vertical position for a normalised (0…1) spectrum level.
    func y(forLevel level: Double) -> CGFloat {
        size.height * CGFloat(1 - min(max(level, 0), 1))
    }
}

/// Spectrum analyser, EQ response curve and draggable band handles.
struct AnalyzerView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.theme) private var theme

    /// Band being dragged, if any.
    @ViewState private var dragBand: Int?
    /// Set once a press has moved far enough to count as a drag.
    @ViewState private var isDragging = false
    @ViewState private var hoverPoint: CGPoint?

    private static let gridFrequencies: [Double] = [
        20, 30, 50, 100, 200, 300, 500, 1_000, 2_000, 3_000, 5_000, 10_000, 20_000,
    ]

    var body: some View {
        GeometryReader { proxy in
            let geometry = PlotGeometry(
                size: proxy.size,
                rangeDB: state.settings.curveRangeDB
            )

            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !state.engineState.isRunning)) { timeline in
                    Canvas(opaque: false, rendersAsynchronously: false) { context, size in
                        let plot = PlotGeometry(size: size, rangeDB: state.settings.curveRangeDB)
                        state.spectrum.tick(at: timeline.date)
                        drawSpectra(context: context, plot: plot)
                    }
                }
                Canvas { context, size in
                    let plot = PlotGeometry(size: size, rangeDB: state.settings.curveRangeDB)
                    drawGrid(context: context, plot: plot)
                    if state.settings.showResponseCurve {
                        drawResponseCurve(context: context, plot: plot)
                    }
                    drawHandles(context: context, plot: plot)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(geometry: geometry))
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoverPoint = point
                case .ended: hoverPoint = nil
                }
            }
            .overlay(alignment: .topLeading) { readout(geometry: geometry) }
        }
        .background(theme.backgroundColor)
        // Lamp light falling from the top of the dial, then the reflection on the glass.
        .overlay(
            LinearGradient(colors: [theme.accentColor.opacity(0.12), .clear], startPoint: .top, endPoint: .center)
                .allowsHitTesting(false)
        )
        .overlay(
            LinearGradient(
                stops: [.init(color: .white.opacity(0.07), location: 0), .init(color: .clear, location: 0.35)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .allowsHitTesting(false)
        )
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color(white: 0.08), lineWidth: 5))
        .shadow(color: .white.opacity(0.45), radius: 0, y: 1)
    }

    // MARK: Interaction

    private func dragGesture(geometry: PlotGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let index = dragBand ?? nearestBand(to: value.startLocation, geometry: geometry)
                dragBand = index
                guard let index else { return }
                state.selectedBandIndex = index
                // A click only selects; values change once the pointer has really moved.
                guard isDragging || hypot(value.translation.width, value.translation.height) >= 2 else { return }
                isDragging = true

                let frequency = geometry.frequency(forX: value.location.x)
                let gain = geometry.db(forY: value.location.y)
                state.updateBand(at: index) { band in
                    band.isEnabled = true
                    band.frequency = frequency
                    if band.type.usesGain { band.gainDB = gain }
                }
            }
            .onEnded { _ in
                dragBand = nil
                isDragging = false
            }
    }

    /// Finds the closest enabled-or-not band handle within a generous hit radius.
    private func nearestBand(to point: CGPoint, geometry: PlotGeometry) -> Int? {
        var best: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, band) in state.settings.bands.enumerated() {
            let position = handlePosition(for: band, geometry: geometry)
            let distance = hypot(position.x - point.x, position.y - point.y)
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        return bestDistance <= 44 ? best : nil
    }

    private func handlePosition(for band: EQBand, geometry: PlotGeometry) -> CGPoint {
        CGPoint(
            x: geometry.x(forFrequency: band.frequency),
            y: geometry.y(forDB: band.type.usesGain ? band.gainDB : 0)
        )
    }

    // MARK: Readout

    @ViewBuilder
    private func readout(geometry: PlotGeometry) -> some View {
        if let hoverPoint {
            let frequency = geometry.frequency(forX: hoverPoint.x)
            let db = state.responseCurve()(frequency)
            HStack(spacing: 10) {
                Label(formatFrequency(frequency), systemImage: "waveform")
                Text(String(format: "%+.1f dB", db))
            }
            .font(.scale(12))
            .foregroundStyle(theme.textColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Rectangle().fill(theme.surfaceColor.opacity(0.95))
            )
            .padding(12)
        }
    }

    private func formatFrequency(_ frequency: Double) -> String {
        frequency >= 1000
            ? String(format: "%.2f kHz", frequency / 1000)
            : String(format: "%.0f Hz", frequency)
    }

    // MARK: Drawing

    private func drawGrid(context: GraphicsContext, plot: PlotGeometry) {
        let gridColor = theme.gridColor
        let labelColor = theme.secondaryTextColor

        for frequency in Self.gridFrequencies {
            let x = plot.x(forFrequency: frequency)
            var path = Path()
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: plot.size.height))
            let isDecade = frequency == 20 || frequency == 100 || frequency == 1_000 || frequency == 10_000
            context.stroke(path, with: .color(gridColor.opacity(isDecade ? 0.85 : 0.35)), lineWidth: 1)

            let label = frequency >= 1000
                ? "\(Int(frequency / 1000))k"
                : "\(Int(frequency))"
            context.draw(
                Text(label)
                    .font(.scale(10))
                    .foregroundStyle(labelColor),
                at: CGPoint(x: max(x + 2, 8), y: plot.size.height - 12),
                anchor: .leading
            )
        }

        // Horizontal decibel rules on the EQ scale.
        let range = plot.rangeDB
        let step: Double = range > 20 ? 12 : (range > 12 ? 6 : 3)
        var db = -range
        while db <= range + 0.001 {
            let y = plot.y(forDB: db)
            var path = Path()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: plot.size.width, y: y))
            let isZero = abs(db) < 0.001
            context.stroke(
                path,
                with: .color(gridColor.opacity(isZero ? 0.9 : 0.3)),
                lineWidth: isZero ? 1.5 : 1
            )
            if !isZero, abs(db) < range {
                context.draw(
                    Text(String(format: "%+.0f", db))
                        .font(.scale(10))
                        .foregroundStyle(labelColor),
                    at: CGPoint(x: 9, y: y - 7),
                    anchor: .leading
                )
            }
            db += step
        }
    }

    private func drawSpectra(context: GraphicsContext, plot: PlotGeometry) {
        let mode = state.settings.spectrumDisplayMode
        guard mode != .off else { return }

        if mode.showsPre {
            draw(
                processor: state.spectrum.pre,
                context: context,
                plot: plot,
                baseColor: theme.preSpectrum,
                useGradient: false,
                drawPeaks: false
            )
        }
        if mode.showsPost {
            draw(
                processor: state.spectrum.post,
                context: context,
                plot: plot,
                baseColor: theme.postSpectrum,
                useGradient: state.settings.analyzerStyle == .gradientBars,
                drawPeaks: state.settings.showPeakHold
            )
        }
    }

    private func draw(
        processor: SpectrumProcessor,
        context: GraphicsContext,
        plot: PlotGeometry,
        baseColor: RGBA,
        useGradient: Bool,
        drawPeaks: Bool
    ) {
        let count = processor.bandCount
        guard count > 1 else { return }
        let centers = processor.centerFrequencies
        let style = state.settings.analyzerStyle
        let height = plot.size.height

        switch style {
        case .bars, .gradientBars:
            // Bars touch each other, so derive the width from the gap between neighbours.
            for index in 0..<count {
                let level = processor.normalisedLevel(forBand: index)
                guard level > 0.001 else { continue }
                let centerX = plot.x(forFrequency: centers[index])
                let leftEdge = index > 0
                    ? (centerX + plot.x(forFrequency: centers[index - 1])) / 2
                    : centerX - 2
                let rightEdge = index < count - 1
                    ? (centerX + plot.x(forFrequency: centers[index + 1])) / 2
                    : centerX + 2
                let width = max(rightEdge - leftEdge - 0.5, 0.75)
                let top = plot.y(forLevel: level)
                let rect = CGRect(x: leftEdge, y: top, width: width, height: height - top)

                let color: Color = useGradient
                    ? theme.gradientColor(at: Double(index) / Double(count - 1)).color
                    : baseColor.color
                context.fill(Path(rect), with: .color(color))
            }
            // Slice the bars into lamp segments.
            var gaps = Path()
            for y in stride(from: height - 5, through: 0, by: -5) {
                gaps.addRect(CGRect(x: 0, y: y, width: plot.size.width, height: 1.5))
            }
            context.fill(gaps, with: .color(theme.backgroundColor))

        case .line, .filled:
            var path = Path()
            for index in 0..<count {
                let point = CGPoint(
                    x: plot.x(forFrequency: centers[index]),
                    y: plot.y(forLevel: processor.normalisedLevel(forBand: index))
                )
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            if style == .filled {
                var filled = path
                filled.addLine(to: CGPoint(x: plot.size.width, y: height))
                filled.addLine(to: CGPoint(x: 0, y: height))
                filled.closeSubpath()
                context.fill(filled, with: .color(baseColor.withAlpha(baseColor.alpha * 0.45).color))
            }
            context.stroke(path, with: .color(baseColor.color), lineWidth: 1.6)

        case .mirror:
            let middle = height / 2
            var upper = Path()
            var lower = Path()
            for index in 0..<count {
                let level = processor.normalisedLevel(forBand: index)
                let x = plot.x(forFrequency: centers[index])
                let offset = CGFloat(level) * middle
                let top = CGPoint(x: x, y: middle - offset)
                let bottom = CGPoint(x: x, y: middle + offset)
                if index == 0 {
                    upper.move(to: top)
                    lower.move(to: bottom)
                } else {
                    upper.addLine(to: top)
                    lower.addLine(to: bottom)
                }
            }
            var shape = upper
            shape.addPath(lower)
            context.stroke(shape, with: .color(baseColor.color), lineWidth: 1.4)

            var fill = upper
            for index in stride(from: count - 1, through: 0, by: -1) {
                let level = processor.normalisedLevel(forBand: index)
                let x = plot.x(forFrequency: centers[index])
                fill.addLine(to: CGPoint(x: x, y: middle + CGFloat(level) * middle))
            }
            fill.closeSubpath()
            context.fill(fill, with: .color(baseColor.withAlpha(baseColor.alpha * 0.3).color))

        case .dots:
            for index in 0..<count {
                let level = processor.normalisedLevel(forBand: index)
                guard level > 0.001 else { continue }
                let point = CGPoint(
                    x: plot.x(forFrequency: centers[index]),
                    y: plot.y(forLevel: level)
                )
                let rect = CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3)
                context.fill(Path(ellipseIn: rect), with: .color(baseColor.color))
            }
        }

        if drawPeaks {
            var path = Path()
            for index in 0..<count {
                let peak = processor.normalisedPeak(forBand: index)
                guard peak > 0.002 else { continue }
                let x = plot.x(forFrequency: centers[index])
                let y = plot.y(forLevel: peak)
                path.move(to: CGPoint(x: x - 1.5, y: y))
                path.addLine(to: CGPoint(x: x + 1.5, y: y))
            }
            context.stroke(path, with: .color(theme.textColor.opacity(0.55)), lineWidth: 1.2)
        }
    }

    private func drawResponseCurve(context: GraphicsContext, plot: PlotGeometry) {
        let width = Int(plot.size.width)
        guard width > 2 else { return }

        // Per-band ghost curves first, so the composite sits on top.
        for (index, band) in state.settings.bands.enumerated() where band.isEnabled {
            guard abs(band.gainDB) > 0.05 || !band.type.usesGain else { continue }
            var path = Path()
            var started = false
            let response = state.bandResponseCurve(band)
            for pixel in stride(from: 0, through: width, by: 3) {
                let db = response(plot.frequency(forX: CGFloat(pixel)))
                let point = CGPoint(x: CGFloat(pixel), y: plot.y(forDB: db))
                if started { path.addLine(to: point) } else { path.move(to: point); started = true }
            }
            let isSelected = index == state.selectedBandIndex
            context.stroke(
                path,
                with: .color(theme.accentColor.opacity(isSelected ? 0.55 : 0.22)),
                lineWidth: isSelected ? 1.5 : 1
            )
        }

        var path = Path()
        var started = false
        let response = state.responseCurve()
        for pixel in stride(from: 0, through: width, by: 2) {
            let db = response(plot.frequency(forX: CGFloat(pixel)))
            let point = CGPoint(x: CGFloat(pixel), y: plot.y(forDB: db))
            if started { path.addLine(to: point) } else { path.move(to: point); started = true }
        }

        var filled = path
        filled.addLine(to: CGPoint(x: CGFloat(width), y: plot.y(forDB: 0)))
        filled.addLine(to: CGPoint(x: 0, y: plot.y(forDB: 0)))
        filled.closeSubpath()
        context.fill(filled, with: .color(theme.curveColor.opacity(0.14)))

        let dimmed = state.settings.isBypassed
        context.stroke(
            path,
            with: .color(theme.curveColor.opacity(dimmed ? 0.3 : 1)),
            style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round, dash: dimmed ? [5, 4] : [])
        )
    }

    private func drawHandles(context: GraphicsContext, plot: PlotGeometry) {
        for (index, band) in state.settings.bands.enumerated() {
            let position = handlePosition(for: band, geometry: plot)
            let isSelected = index == state.selectedBandIndex
            let radius: CGFloat = isSelected ? 8 : 6

            let fill: Color = band.isEnabled
                ? (isSelected ? theme.accentColor : theme.curveColor.opacity(0.75))
                : theme.secondaryTextColor.opacity(0.45)

            let circle = Path(ellipseIn: CGRect(
                x: position.x - radius, y: position.y - radius,
                width: radius * 2, height: radius * 2
            ))
            context.fill(circle, with: .color(fill))
            context.stroke(circle, with: .color(theme.backgroundColor.opacity(0.9)), lineWidth: 1.5)

            context.draw(
                Text("\(index + 1)")
                    .font(.scale(9))
                    .foregroundStyle(theme.backgroundColor),
                at: position
            )
        }
    }
}
