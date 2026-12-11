import JackdawCore
import SwiftUI

/// The camera's manual controls: focus, shutter, ISO, white balance and exposure
/// compensation, each a chip that opens a dial. What is set by hand reads bright; what the
/// camera chooses reads dim, live, so the photographer always sees the exposure.
struct ManualPanel: View {
    enum Control: String, CaseIterable, Identifiable {
        case focus, shutter, iso, whiteBalance, bias
        var id: String { rawValue }
        var caption: String {
            switch self {
            case .focus: "FOCUS"
            case .shutter: "SHUTTER"
            case .iso: "ISO"
            case .whiteBalance: "WB"
            case .bias: "EV"
            }
        }
    }

    let camera: CameraController
    @Binding var selected: Control?
    /// The focus dial is moving: the viewfinder magnifies while it does.
    @Binding var focusing: Bool

    var body: some View {
        VStack(spacing: 10) {
            if let selected, let readout = camera.readout {
                dial(for: selected, readout: readout)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 4) {
                ForEach(Control.allCases) { control in
                    chip(control)
                }
            }
            .padding(4)
            .glass(Capsule())
        }
        .animation(.snappy(duration: 0.28), value: selected)
    }

    // MARK: Chips

    private func chip(_ control: Control) -> some View {
        let on = selected == control
        let manual = isManual(control)
        return Button {
            selected = on ? nil : control
        } label: {
            VStack(spacing: 2) {
                Text(control.caption)
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(on ? Theme.onPale.opacity(0.7) : Theme.tertiary)
                Text(value(control))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(on ? Theme.onPale : manual ? Theme.primary : Theme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .background { if on { Capsule().fill(Theme.eye) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!available(control))
        .opacity(available(control) ? 1 : 0.4)
        .accessibilityLabel(accessibilityName(control))
        .accessibilityValue("\(value(control)), \(manual ? "set by hand" : "automatic")")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { Text("\(control.caption) \(value(control))") }
    }

    private func isManual(_ control: Control) -> Bool {
        switch control {
        case .focus: camera.manual.lensPosition != nil
        case .shutter: camera.manual.shutter != nil
        case .iso: camera.manual.iso != nil
        case .whiteBalance: camera.manual.kelvin != nil
        case .bias: camera.exposureBias != 0
        }
    }

    private func available(_ control: Control) -> Bool {
        guard let readout = camera.readout else { return false }
        switch control {
        case .focus: return readout.canFocusManually
        case .shutter, .iso: return readout.canExposeManually
        case .whiteBalance: return readout.canLockWhiteBalance
        // Compensation adjusts the camera's own exposure; by hand, there is none to adjust.
        case .bias: return !camera.manual.exposureIsManual
        }
    }

    /// The value set by hand, or the camera's own, live.
    private func value(_ control: Control) -> String {
        let r = camera.readout
        switch control {
        case .focus:
            if let p = camera.manual.lensPosition { return Self.focusLabel(p) }
            return "AF"
        case .shutter:
            return r.map { ManualExposure.shutterLabel($0.duration) } ?? "–"
        case .iso:
            return r.map { ManualExposure.isoLabel($0.iso) } ?? "–"
        case .whiteBalance:
            if let k = camera.manual.kelvin { return ManualExposure.kelvinLabel(k) }
            return "AWB"
        case .bias:
            return camera.exposureBias == 0 ? "±0" : String(format: "%+.1f", camera.exposureBias)
        }
    }

    private func accessibilityName(_ control: Control) -> String {
        switch control {
        case .focus: "Focus"
        case .shutter: "Shutter speed"
        case .iso: "ISO"
        case .whiteBalance: "White balance"
        case .bias: "Exposure compensation"
        }
    }

    /// Labelled stops on the shutter and ISO dials.
    static let majorShutters: Set<Double> = [1.0 / 8000, 1.0 / 1000, 1.0 / 125, 1.0 / 30, 1.0 / 4, 1.0]
    static let majorISOs: Set<Double> = [50, 100, 200, 400, 800, 1600, 3200, 6400]

    static func focusLabel(_ position: Float) -> String {
        position >= 0.995 ? "∞" : String(format: "%.2f", position)
    }

    // MARK: Dials

    @ViewBuilder private func dial(for control: Control, readout: CameraReadout) -> some View {
        switch control {
        case .focus:
            let steps = (0...100).map { Double($0) / 100 }
            ScaleDial(values: steps,
                      current: Double(camera.manual.lensPosition ?? readout.lensPosition),
                      isAuto: camera.manual.lensPosition == nil,
                      autoTitle: "AF",
                      label: { Self.focusLabel(Float($0)) },
                      major: { Int(($0 * 100).rounded()) % 10 == 0 },
                      ends: ("camera.macro", "mountain.2"),
                      moving: $focusing,
                      set: { camera.setLensPosition($0.map(Float.init)) })
        case .shutter:
            let values = ManualExposure.values(ManualExposure.shutterSpeeds, within: readout.durations)
            ScaleDial(values: values,
                      current: camera.manual.shutter ?? readout.duration,
                      isAuto: camera.manual.shutter == nil,
                      label: ManualExposure.shutterLabel,
                      major: { Self.majorShutters.contains($0) },
                      set: { camera.setShutter($0) })
        case .iso:
            let values = ManualExposure.values(ManualExposure.isoValues, within: readout.isos)
            ScaleDial(values: values,
                      current: camera.manual.iso ?? readout.iso,
                      isAuto: camera.manual.iso == nil,
                      label: ManualExposure.isoLabel,
                      major: { Self.majorISOs.contains($0) },
                      set: { camera.setISO($0) })
        case .whiteBalance:
            ScaleDial(values: ManualExposure.kelvinValues,
                      current: camera.manual.kelvin ?? readout.kelvin,
                      isAuto: camera.manual.kelvin == nil,
                      autoTitle: "AWB",
                      label: ManualExposure.kelvinLabel,
                      major: { Int($0) % 1000 == 0 },
                      ends: ("lightbulb", "cloud.sun"),
                      set: { camera.setWhiteBalance($0) })
        case .bias:
            let low = max(Double(camera.biasRange.lowerBound), -3), high = min(Double(camera.biasRange.upperBound), 3)
            let values = stride(from: (low * 3).rounded(.up), through: (high * 3).rounded(.down), by: 1).map { $0 / 3 }
            ScaleDial(values: values,
                      current: Double(camera.exposureBias),
                      isAuto: camera.exposureBias == 0,
                      autoTitle: "±0",
                      label: { $0 == 0 ? "±0" : String(format: "%+.1f", $0) },
                      major: { abs($0 - $0.rounded()) < 0.01 },
                      set: { camera.setExposureBias(Float($0 ?? 0)) })
        }
    }
}

/// A scale of stops that scrolls under a fixed index, with the system's own momentum and a
/// click at every stop. The value under the index is applied as it passes; AUTO hands the
/// setting back to the camera.
struct ScaleDial: View {
    let values: [Double]
    /// The value in use now (set by hand, or the camera's own), shown when the dial opens.
    let current: Double
    let isAuto: Bool
    var autoTitle = "AUTO"
    let label: (Double) -> String
    let major: (Double) -> Bool
    /// Symbols at the dial's two ends (near and far, warm and cool).
    var ends: (String, String)?
    var moving: Binding<Bool>?
    /// A value to hold, or nil for automatic.
    let set: (Double?) -> Void

    @State private var position: Int?
    /// The dial was moved to `current` by the app, not by a finger: don't apply that.
    @State private var settingFromApp = true
    private static let pitch: CGFloat = 11

    var body: some View {
        HStack(spacing: 8) {
            Button {
                set(nil)
                UISelectionFeedbackGenerator().selectionChanged()
            } label: {
                Text(autoTitle)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(isAuto ? Theme.onPale : Theme.primary)
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background { if isAuto { Capsule().fill(Theme.eye) } }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Automatic")
            .accessibilityAddTraits(isAuto ? .isSelected : [])

            if let ends {
                Image(systemName: ends.0).font(.system(size: 11)).foregroundStyle(Theme.tertiary).accessibilityHidden(true)
            }

            GeometryReader { proxy in
                ZStack {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 0) {
                            ForEach(values.indices, id: \.self) { index in
                                tick(index).frame(width: Self.pitch).id(index)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .contentMargins(.horizontal, proxy.size.width / 2 - Self.pitch / 2, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned)
                    .scrollPosition(id: $position, anchor: .center)
                    .onScrollPhaseChange { _, phase in
                        moving?.wrappedValue = phase == .interacting || phase == .decelerating
                    }
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                                 .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                                         startPoint: .leading, endPoint: .trailing))
                    // The index, and the value under it.
                    VStack(spacing: 2) {
                        Text(position.map { label(values[$0]) } ?? "")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(isAuto ? Theme.secondary : Theme.primary)
                            .contentTransition(.numericText())
                        Capsule().fill(Theme.eye).frame(width: 2, height: 18)
                    }
                    .offset(y: -6)
                    .allowsHitTesting(false)
                }
            }
            .frame(height: 44)

            if let ends {
                Image(systemName: ends.1).font(.system(size: 11)).foregroundStyle(Theme.tertiary).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 52)
        .glass(Capsule())
        .sensoryFeedback(.selection, trigger: position)
        .onAppear {
            settingFromApp = true
            position = ManualExposure.nearest(current, in: values)
        }
        .onChange(of: position) { _, index in
            if settingFromApp { settingFromApp = false; return }
            guard let index, values.indices.contains(index) else { return }
            set(values[index])
        }
        .accessibilityElement()
        .accessibilityLabel(isAuto ? "Automatic, \(label(current))" : label(position.map { values[$0] } ?? current))
        .accessibilityAdjustableAction { direction in
            let now = position ?? ManualExposure.nearest(current, in: values)
            let next = direction == .increment ? min(now + 1, values.count - 1) : max(now - 1, 0)
            position = next
        }
    }

    private func tick(_ index: Int) -> some View {
        let big = major(values[index])
        return VStack(spacing: 3) {
            Spacer(minLength: 0)
            Rectangle()
                .fill(big ? Theme.primary : Theme.tertiary)
                .frame(width: 1, height: big ? 14 : 8)
            Text(big ? label(values[index]) : " ")
                .font(.system(size: 7, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.tertiary)
                .fixedSize()
                .frame(width: Self.pitch)
        }
        .frame(height: 30)
    }
}

/// A small live histogram on glass, with clipped highlights and shadows marked at its ends.
struct HistogramView: View {
    let camera: CameraController
    private var histogram: FrameAnalysis.Histogram { camera.histogram }

    var body: some View {
        Canvas { context, size in
            let bins = histogram.bins
            guard let top = bins.max(), top > 0 else { return }
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height))
            for (i, value) in bins.enumerated() {
                let x = size.width * CGFloat(i) / CGFloat(max(bins.count - 1, 1))
                // Square root, so a dark or bright scene still shows its shape.
                let y = size.height * (1 - CGFloat((value / top).squareRoot()))
                path.addLine(to: CGPoint(x: x, y: y))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
            context.fill(path, with: .color(Theme.primary.opacity(0.75)))
            if histogram.clippedHighlights > 0.01 {
                context.fill(Path(CGRect(x: size.width - 3, y: 0, width: 3, height: size.height)), with: .color(Theme.attention))
            }
            if histogram.clippedShadows > 0.01 {
                context.fill(Path(CGRect(x: 0, y: 0, width: 3, height: size.height)), with: .color(Theme.attention))
            }
        }
        .frame(width: 96, height: 36)
        .padding(6)
        .glass(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Histogram")
        .accessibilityValue(clippingDescription)
    }

    private var clippingDescription: String {
        switch (histogram.clippedHighlights > 0.01, histogram.clippedShadows > 0.01) {
        case (true, true): "Highlights and shadows clipped"
        case (true, false): "Highlights clipped"
        case (false, true): "Shadows clipped"
        default: "Nothing clipped"
        }
    }
}

/// Focus peaking: amber where the frame's edges are sharp, drawn over the viewfinder at the
/// preview's own fill.
struct PeakingOverlay: View {
    let camera: CameraController

    var body: some View {
        Canvas { context, size in
            guard let grid = camera.peaking, grid.columns > 0, grid.rows > 0 else { return }
            // The preview fills the view, cropping the frame's longer side: do the same.
            let scale = max(size.width / CGFloat(grid.columns), size.height / CGFloat(grid.rows))
            let originX = (size.width - CGFloat(grid.columns) * scale) / 2
            let originY = (size.height - CGFloat(grid.rows) * scale) / 2
            var path = Path()
            for row in 0..<grid.rows {
                for column in 0..<grid.columns where grid.mask[row * grid.columns + column] != 0 {
                    path.addRect(CGRect(x: originX + CGFloat(column) * scale + scale * 0.25,
                                        y: originY + CGFloat(row) * scale + scale * 0.25,
                                        width: scale * 0.5, height: scale * 0.5))
                }
            }
            context.fill(path, with: .color(Theme.attention))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
