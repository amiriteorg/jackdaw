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
    /// False colour on the viewfinder (ViewfinderAids.swift); nil where it isn't offered.
    var falseColour: Binding<Bool>?

    /// One band at a time: the strip of chips, or the open dial in its place.
    var body: some View {
        Group {
            if let selected, let readout = camera.readout {
                HStack(spacing: 4) {
                    Button { self.selected = nil } label: {
                        chipFace(selected, on: true).frame(width: 78)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("All controls")
                    .accessibilityHint("Closes the \(selected.name.lowercased()) dial")
                    dial(for: selected, readout: readout)
                }
                // A plain crossfade: fading and scaling both faces at once smeared them.
                .transition(.opacity)
            } else {
                HStack(spacing: 2) {
                    ForEach(Control.allCases) { chip($0) }
                    if let falseColour { falseColourChip(falseColour) }
                }
                .transition(.opacity)
            }
        }
        .padding(4)
        .glass(Capsule(), tint: Theme.ground)
        .motion(.control, value: selected)
    }

    // MARK: Chips

    /// A switch, not a dial: false colour on or off. On reads like a value set by hand.
    private func falseColourChip(_ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            VStack(spacing: 1) {
                Text("False colour")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(Theme.secondary)
                Text(on.wrappedValue ? "On" : "Off")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(on.wrappedValue ? Theme.primary : Theme.secondary)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("False colour")
        .accessibilityValue(on.wrappedValue ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityHint("Colours the picture by brightness: red clipped, amber near clipping, green mid grey")
        .accessibilityShowsLargeContentViewer { Text("False colour \(on.wrappedValue ? "on" : "off")") }
    }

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

    private func chipFace(_ control: Control, on: Bool) -> some View {
        VStack(spacing: 1) {
            Text(control.caption)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(on ? Theme.onPale.opacity(0.7) : Theme.secondary)
            valueText(control, on: on)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 4)
        .background { if on { Capsule().fill(Theme.eye) } }
        .contentShape(Capsule())
    }

    /// Hand-set values plain; what the camera chooses marked "A", dimmer.
    private func valueText(_ control: Control, on: Bool) -> Text {
        let manual = isManual(control)
        let color = on ? Theme.onPale : manual ? Theme.primary : Theme.secondary
        let value = Text(value(control)).foregroundStyle(color)
        guard !manual, control == .shutter || control == .iso else { return value }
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

    private func spokenValue(_ control: Control) -> String {
        switch control {
        case .focus: camera.manual.lensPosition == nil ? "autofocus" : value(control)
        case .whiteBalance: camera.manual.kelvin == nil ? "automatic white balance" : value(control)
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
                      autoTitle: "AF",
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
                      autoTitle: "AWB",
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
/// passes; while automatic, the dial follows the camera. AUTO hands the setting back.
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
            VStack(spacing: 2) {
                Text(readoutText)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isAuto ? Theme.secondary : Theme.primary)
                    .contentTransition(.numericText())
                    .frame(height: 18)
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
                        // The index.
                        Capsule().fill(Theme.eye).frame(width: 2, height: 20)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .allowsHitTesting(false)
                    }
                }
                .frame(height: 34)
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
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(isAuto ? Theme.onPale : Theme.primary)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 44, minHeight: 44)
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

    private var readoutText: String {
        isAuto && autoTitle == "AUTO" ? "A \(label(current))" : label(shownValue)
    }

    /// A tick, labelled at a major stop. Labels give way under the index, where the readout
    /// above already shows the value, and fade before the dial's ends cut them.
    private func tick(_ index: Int, width: CGFloat) -> some View {
        let big = major(values[index])
        return VStack(spacing: 2) {
            Rectangle()
                .fill(big ? Theme.primary : Theme.tertiary)
                .frame(width: 1, height: big ? 14 : 8)
            Text(big ? label(values[index]) : " ")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.secondary)
                .fixedSize()
                .frame(width: Self.pitch)
                .visualEffect { content, proxy in
                    let x = proxy.frame(in: .scrollView).midX
                    let fromIndex = abs(x - width / 2), fromEnd = min(x, width - x)
                    return content.opacity(min(max((fromIndex - 14) / 14, 0), 1) * min(max((fromEnd - 16) / 16, 0), 1))
                }
        }
        .frame(height: 34, alignment: .top)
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
