import JackdawCore
import SwiftUI

/// The camera's manual controls: focus, shutter, ISO, white balance and exposure
/// compensation, each a chip that opens a dial. Every chip shows the value in use, live: set by
/// hand it reads Frost; chosen by the camera it reads Steel after a dim "A", the same on every
/// control. A dial takes the strip's place in the same band: the chip it came from at the left
/// with the value large, the scale with its index in the middle, AUTO at the right.
struct ManualPanel: View {
    enum Control: String, CaseIterable, Identifiable {
        case focus, shutter, iso, whiteBalance, bias
        var id: String { rawValue }
        var caption: String {
            switch self {
            case .focus: "Focus"
            case .shutter: "Shutter"
            case .iso: "ISO"
            case .whiteBalance: "WB"
            case .bias: "EV"
            }
        }
        var name: String {
            switch self {
            case .focus: "Focus"
            case .shutter: "Shutter speed"
            case .iso: "ISO"
            case .whiteBalance: "White balance"
            case .bias: "Exposure compensation"
            }
        }
    }

    let camera: CameraController
    @Binding var selected: Control?
    /// The focus dial is moving: the viewfinder magnifies while it does.
    @Binding var focusing: Bool

    /// The width of the dial's two ends, the same so its index sits in the middle.
    static let dialEnd: CGFloat = 76

    /// One band at a time: the strip of chips, or the open dial in its place.
    var body: some View {
        Group {
            if let selected, let readout = camera.readout {
                HStack(spacing: 4) {
                    Button { self.selected = nil } label: {
                        chipFace(selected, on: true).frame(width: Self.dialEnd)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("All controls")
                    .accessibilityHint("Closes the \(selected.name.lowercased()) dial")
                    dial(for: selected, readout: readout)
                }
                .transition(Self.faceChange)
            } else {
                HStack(spacing: 2) {
                    ForEach(Control.allCases) { chip($0) }
                }
                .transition(Self.faceChange)
            }
        }
        .padding(4)
        .glass(Capsule(), tint: Theme.ground)
        .motion(.control, value: selected)
    }

    /// Strip and dial never show together: the face going fades out quickly, then the one
    /// coming fades in (both faces fading at once smeared them into a double image).
    private static var faceChange: AnyTransition {
        .asymmetric(insertion: .opacity.animation(Theme.Motion.control.resolved(reduceMotion: Theme.Motion.reduceMotion).delay(0.07)),
                    removal: .opacity.animation(.easeOut(duration: 0.07)))
    }

    // MARK: Chips

    private func chip(_ control: Control) -> some View {
        let manual = isManual(control)
        return Button { selected = control } label: {
            chipFace(control, on: false).frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(!available(control))
        .opacity(available(control) ? 1 : 0.4)
        .accessibilityLabel(control.name)
        .accessibilityValue("\(spokenValue(control)), \(manual ? "set by hand" : "automatic")")
        .accessibilityHint(available(control) ? CaptureReadout.spoken(CaptureReadout.hint(forControl: control.rawValue) ?? "")
                           : "Shutter and ISO are both set by hand: there is no automatic exposure to adjust")
        .accessibilityShowsLargeContentViewer { Text("\(control.caption) \(value(control))") }
    }

    /// A caption over the value. In the strip the value is the HUD's value size; leading an
    /// open dial it is larger, as the one reading that matters while the dial turns.
    private func chipFace(_ control: Control, on: Bool) -> some View {
        VStack(spacing: 0) {
            Text(control.caption)
                .font(Theme.TypeScale.hudCaption)
                .foregroundStyle(on ? Theme.onPale.opacity(0.7) : Theme.secondary)
            valueText(control, on: on)
                .font(.system(size: on ? 17 : 15, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, Theme.Space.xs)
        .background { if on { Capsule().fill(Theme.eye) } }
        .contentShape(Capsule())
    }

    /// Hand-set values plain; what the camera chooses marked "A", dimmer, on every control but
    /// compensation (which has no automatic value: zero is the camera's own).
    private func valueText(_ control: Control, on: Bool) -> Text {
        let manual = isManual(control)
        let color = on ? Theme.onPale : manual ? Theme.primary : Theme.secondary
        let value = Text(value(control)).foregroundStyle(color)
        guard !manual, control != .bias else { return value }
        return Text("A ").foregroundStyle(on ? Theme.onPale.opacity(0.55) : Theme.tertiary) + value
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
        // Compensation moves the camera's own exposure, or in a priority mode the value that
        // follows; with both set by hand there is nothing for it to move.
        case .bias: return camera.manual.shutter == nil || camera.manual.iso == nil
        }
    }

    /// The value set by hand, or the camera's own, live.
    private func value(_ control: Control) -> String {
        let r = camera.readout
        switch control {
        case .focus:
            if let p = camera.manual.lensPosition { return Self.focusLabel(p) }
            return r.map { Self.focusLabel($0.lensPosition) } ?? "–"
        case .shutter:
            return r.map { ManualExposure.shutterLabel($0.duration) } ?? "–"
        case .iso:
            return r.map { ManualExposure.isoLabel($0.iso) } ?? "–"
        case .whiteBalance:
            if let k = camera.manual.kelvin { return ManualExposure.kelvinLabel(k) }
            return r.map { ManualExposure.kelvinLabel($0.kelvin) } ?? "–"
        case .bias:
            return camera.exposureBias == 0 ? "±0" : String(format: "%+.1f", camera.exposureBias)
        }
    }

    private func spokenValue(_ control: Control) -> String {
        switch control {
        case .focus: camera.manual.lensPosition == nil ? "autofocus, \(value(control))" : value(control)
        case .whiteBalance: camera.manual.kelvin == nil ? "automatic white balance, \(value(control))" : value(control)
        default: value(control)
        }
    }

    /// Labelled stops on the shutter and ISO dials.
    static let majorShutters: Set<Double> = [1.0 / 8000, 1.0 / 1000, 1.0 / 125, 1.0 / 30, 1.0 / 4, 1.0]
    static let majorISOs: Set<Double> = [50, 100, 200, 400, 800, 1600, 3200, 6400]

    static func focusLabel(_ position: Float) -> String {
        position >= 0.995 ? "∞" : String(format: "%.2f", position)
    }

    /// The hand-set values in a line, for the viewfinder tag: "1/20 · 5600K".
    static func summary(_ camera: CameraController) -> String {
        var parts: [String] = []
        if let s = camera.manual.shutter { parts.append(ManualExposure.shutterLabel(s)) }
        if let i = camera.manual.iso { parts.append("ISO \(ManualExposure.isoLabel(i))") }
        if let p = camera.manual.lensPosition { parts.append("MF \(focusLabel(p))") }
        if let k = camera.manual.kelvin { parts.append(ManualExposure.kelvinLabel(k)) }
        guard !parts.isEmpty else { return "MANUAL" }
        return parts.count > 2 ? parts.prefix(2).joined(separator: " · ") + " …" : parts.joined(separator: " · ")
    }

    // MARK: Dials

    @ViewBuilder private func dial(for control: Control, readout: CameraReadout) -> some View {
        switch control {
        case .focus:
            let steps = (0...100).map { Double($0) / 100 }
            ScaleDial(name: control.name, values: steps,
                      current: Double(camera.manual.lensPosition ?? readout.lensPosition),
                      isAuto: camera.manual.lensPosition == nil,
                      label: { Self.focusLabel(Float($0)) },
                      major: { Int(($0 * 100).rounded()) % 10 == 0 },
                      ends: ("camera.macro", "mountain.2"),
                      moving: $focusing,
                      set: { camera.setLensPosition($0.map(Float.init)) })
        case .shutter:
            let values = ManualExposure.values(ManualExposure.shutterSpeeds, within: readout.durations)
            ScaleDial(name: control.name, values: values,
                      current: camera.manual.shutter ?? readout.duration,
                      isAuto: camera.manual.shutter == nil,
                      label: ManualExposure.shutterLabel,
                      major: { Self.majorShutters.contains($0) },
                      set: { camera.setShutter($0) })
        case .iso:
            let values = ManualExposure.values(ManualExposure.isoValues, within: readout.isos)
            ScaleDial(name: control.name, values: values,
                      current: camera.manual.iso ?? readout.iso,
                      isAuto: camera.manual.iso == nil,
                      label: ManualExposure.isoLabel,
                      major: { Self.majorISOs.contains($0) },
                      set: { camera.setISO($0) })
        case .whiteBalance:
            ScaleDial(name: control.name, values: ManualExposure.kelvinValues,
                      current: camera.manual.kelvin ?? readout.kelvin,
                      isAuto: camera.manual.kelvin == nil,
                      label: ManualExposure.kelvinLabel,
                      major: { Int($0) % 1000 == 0 },
                      ends: ("lightbulb", "cloud.sun"),
                      set: { camera.setWhiteBalance($0) })
        case .bias:
            let low = max(Double(camera.biasRange.lowerBound), -3), high = min(Double(camera.biasRange.upperBound), 3)
            let values = stride(from: (low * 3).rounded(.up), through: (high * 3).rounded(.down), by: 1).map { $0 / 3 }
            ScaleDial(name: control.name, values: values,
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
/// click at every stop a finger moves it past. The value under the index is applied as it
/// passes (the chip leading the dial shows it large); while automatic, the dial follows the
/// camera. AUTO hands the setting back. Crisp 1 pt ticks, the major ones labelled, under a
/// 2 pt index in the dial's middle.
struct ScaleDial: View {
    let name: String
    let values: [Double]
    /// The value in use now (set by hand, or the camera's own).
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
    /// A finger is on the dial, or it is still gliding from one: only then do its changes
    /// count, so following the camera never sets anything by hand.
    @State private var scrolling = false
    private static let pitch: CGFloat = 12

    var body: some View {
        HStack(spacing: 6) {
            if let ends {
                Image(systemName: ends.0).font(.system(size: 12)).foregroundStyle(Theme.secondary).accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    ZStack {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 0) {
                                ForEach(values.indices, id: \.self) { index in
                                    tick(index, width: proxy.size.width).frame(width: Self.pitch).id(index)
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .contentMargins(.horizontal, proxy.size.width / 2 - Self.pitch / 2, for: .scrollContent)
                        .scrollTargetBehavior(.viewAligned)
                        .scrollPosition(id: $position, anchor: .center)
                        .onScrollPhaseChange { _, phase in
                            scrolling = phase == .interacting || phase == .decelerating
                            moving?.wrappedValue = scrolling
                        }
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.15),
                                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                                             startPoint: .leading, endPoint: .trailing))
                        // The index, in the middle of the dial (its two ends are the same width).
                        Capsule().fill(Theme.eye).frame(width: 2, height: 24)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .padding(.top, 2)
                            .allowsHitTesting(false)
                    }
                }
                .frame(height: 44)
            }
            // The ticks run far past the visible dial; their union would make the dial's
            // accessibility frame wider than the screen. One element laid exactly over what
            // shows stands for the dial.
            .accessibilityHidden(true)
            .overlay {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel(name)
                    .accessibilityValue("\(label(shownValue)), \(isAuto ? "automatic" : "set by hand")")
                    .accessibilityAdjustableAction { direction in
                        let now = position ?? ManualExposure.nearest(current, in: values)
                        let next = direction == .increment ? min(now + 1, values.count - 1) : max(now - 1, 0)
                        position = next
                        set(values[next])
                    }
            }
            if let ends {
                Image(systemName: ends.1).font(.system(size: 12)).foregroundStyle(Theme.secondary).accessibilityHidden(true)
            }
            Button {
                set(nil)
                Theme.Haptic.selection.play()
            } label: {
                Text(autoTitle)
                    .font(Theme.TypeScale.hudTag)
                    .foregroundStyle(isAuto ? Theme.onPale : Theme.primary)
                    .frame(width: ManualPanel.dialEnd, height: 44)
                    .background { if isAuto { Capsule().fill(Theme.eye) } }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Automatic \(name.lowercased())")
            .accessibilityAddTraits(isAuto ? .isSelected : [])
        }
        .sensoryFeedback(Theme.Haptic.selection.feedback, trigger: position) { _, _ in scrolling }
        .onAppear { position = ManualExposure.nearest(current, in: values) }
        // Automatic: the dial follows the camera, without setting anything.
        .onChange(of: current) { _, now in
            guard isAuto, !scrolling else { return }
            let index = ManualExposure.nearest(now, in: values)
            if index != position { position = index }
        }
        .onChange(of: position) { _, index in
            guard scrolling, let index, values.indices.contains(index) else { return }
            set(values[index])
        }
    }

    private var shownValue: Double {
        isAuto ? current : position.map { values[$0] } ?? current
    }

    /// A tick, labelled at a major stop. Labels give way under the index, where the readout
    /// above already shows the value, and fade before the dial's ends cut them.
    private func tick(_ index: Int, width: CGFloat) -> some View {
        let big = major(values[index])
        return VStack(spacing: Theme.Space.xs) {
            Rectangle()
                .fill(big ? Theme.primary : Theme.tertiary)
                .frame(width: 1, height: big ? 16 : 9)
                .frame(height: 16, alignment: .top)
            Text(big ? label(values[index]) : " ")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.secondary)
                .fixedSize()
                .frame(width: Self.pitch)
                .visualEffect { content, proxy in
                    let x = proxy.frame(in: .scrollView).midX
                    let fromIndex = abs(x - width / 2), fromEnd = min(x, width - x)
                    return content.opacity(min(max((fromIndex - 14) / 14, 0), 1) * min(max((fromEnd - 16) / 16, 0), 1))
                }
        }
        .padding(.top, 6)
        .frame(height: 44, alignment: .top)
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
        .glass(RoundedRectangle(cornerRadius: 10, style: .continuous), tint: Theme.ground)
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

/// Focus peaking: amber traced along the edges that are sharp, over the picture. The grid is
/// drawn as a small image and smoothed as it is scaled, so edges read as soft lines rather
/// than a field of dots.
struct PeakingOverlay: View {
    let camera: CameraController

    var body: some View {
        GeometryReader { proxy in
            if let grid = camera.peaking, let image = grid.image(Theme.attention) {
                let rect = grid.shown(in: proxy.size)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Zebras: diagonal stripes over highlights about to clip to white, while an exposure dial
/// is open, so a blown sky or face shows before the shot. Dark stripes, since they lie on
/// white.
struct ZebraOverlay: View {
    let camera: CameraController

    var body: some View {
        Canvas { context, size in
            guard let grid = camera.zebras, let cells = grid.cells(in: size) else { return }
            context.clip(to: cells)
            var stripes = Path()
            let pitch: CGFloat = 7
            var x = -size.height
            while x < size.width {
                stripes.move(to: CGPoint(x: x, y: size.height))
                stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += pitch
            }
            context.stroke(stripes, with: .color(Theme.onPale.opacity(0.75)), lineWidth: 2.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension MaskGrid {
    /// Where the frame, and so the grid, shows in a viewfinder of `size`.
    func shown(in size: CGSize) -> CGRect {
        FrameAnalysis.shown(frameWidth: Double(frameWidth), frameHeight: Double(frameHeight),
                            in: Double(size.width), Double(size.height))
    }

    /// The marked cells as one path over a viewfinder of `size`. Nil when nothing is marked.
    func cells(in size: CGSize) -> Path? {
        guard columns > 0, rows > 0, mask.count == columns * rows, mask.contains(where: { $0 != 0 }) else { return nil }
        let rect = shown(in: size)
        let cellW = rect.width / CGFloat(columns), cellH = rect.height / CGFloat(rows)
        var path = Path()
        for row in 0..<rows {
            for column in 0..<columns where mask[row * columns + column] != 0 {
                path.addRect(CGRect(x: rect.minX + CGFloat(column) * cellW, y: rect.minY + CGFloat(row) * cellH,
                                    width: cellW, height: cellH))
            }
        }
        return path
    }

    /// The grid as an image a pixel per cell: `color` where marked, clear elsewhere. Nil when
    /// nothing is marked.
    func image(_ color: Color) -> CGImage? {
        guard columns > 0, rows > 0, mask.count == columns * rows, mask.contains(where: { $0 != 0 }) else { return nil }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        // Premultiplied RGBA.
        let alpha = 0.95 * a
        let marked: [UInt8] = [r, g, b].map { UInt8(min(max($0 * alpha, 0), 1) * 255) } + [UInt8(alpha * 255)]
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
        for i in 0..<mask.count where mask[i] != 0 {
            pixels.replaceSubrange(i * 4..<(i * 4 + 4), with: marked)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
