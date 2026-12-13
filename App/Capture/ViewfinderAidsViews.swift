import JackdawKit
import SwiftUI

// MARK: - Over the picture

/// Everything the aids draw on the picture: the re-take overlay, false colour and the frame
/// guide, in that order (the guide stays readable on top). Nothing here takes touches, so
/// tap to focus and pinch keep working through it.
struct ViewfinderAidsOverlay: View {
    let aids: ViewfinderAids
    let camera: CameraController
    let mode: CaptureMode
    let orientation: DeviceOrientation
    let falseColour: Bool

    var body: some View {
        if mode != .audio {
            ZStack {
                if let retake = aids.retake { RetakeOverlay(aids: aids, retake: retake, mode: mode, orientation: orientation) }
                if falseColour, mode == .photo { FalseColourOverlay(camera: camera) }
                FrameGuideOverlay(guide: aids.guide(for: mode), mode: mode, orientation: orientation)
            }
            .allowsHitTesting(false)
        }
    }
}

/// The chosen crop's outline on the picture: Eye Pale over a dark hairline, so it reads on a
/// bright sky and in the dark alike. Outline only: what lies outside is still captured.
struct FrameGuideOverlay: View {
    let guide: FrameGuide
    let mode: CaptureMode
    let orientation: DeviceOrientation

    var body: some View {
        GeometryReader { proxy in
            let picture = ViewfinderAids.picture(mode: mode, in: proxy.size)
            if let rect = guide.rect(in: picture, landscape: orientation.isLandscape) {
                ZStack {
                    // Inside the outline's frame, so the frame is exactly the guide.
                    Rectangle().strokeBorder(Color.black.opacity(0.35), lineWidth: 3)
                    Rectangle().strokeBorder(Theme.eye.opacity(0.9), lineWidth: 1).padding(1)
                }
                .frame(width: rect.width, height: rect.height)
                // Said to VoiceOver, so a guide on screen is never a secret.
                .accessibilityElement()
                .accessibilityLabel("Frame guide")
                .accessibilityValue(guide.label)
                .accessibilityIdentifier("frame-guide")
                .position(x: rect.midX, y: rect.midY)
                .motion(.control, value: orientation.isLandscape)
            }
        }
        .allowsHitTesting(false)
    }
}

/// False colour: each analysed cell in its brightness band's colour, the rest of the picture
/// as it is. Bands only say how bright, so they use the state colours by meaning: red where
/// detail is lost, amber where it is about to be, green at mid grey.
struct FalseColourOverlay: View {
    let camera: CameraController

    var body: some View {
        GeometryReader { proxy in
            if let grid = camera.falseColour, let image = Self.image(grid) {
                let rect = grid.shown(in: proxy.size)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.low)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func color(_ band: LumaBand) -> Color? {
        switch band {
        case .other: nil
        case .clippedShadows, .clippedHighlights: Theme.live
        case .nearShadows, .nearHighlights: Theme.attention
        case .midGrey: Theme.intact
        }
    }

    /// The band grid as an image a pixel per cell; nil when no cell is in a band.
    static func image(_ grid: MaskGrid) -> CGImage? {
        guard grid.columns > 0, grid.rows > 0, grid.mask.count == grid.columns * grid.rows,
              grid.mask.contains(where: { $0 != 0 }) else { return nil }
        // Premultiplied RGBA for each band, at 85 % so the scene still shows under it.
        var palette = [[UInt8]](repeating: [0, 0, 0, 0], count: 256)
        for band in LumaBand.allCases {
            guard let color = color(band) else { continue }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
            let alpha = 0.85 * a
            palette[Int(band.rawValue)] = [r, g, b].map { UInt8(min(max($0 * alpha, 0), 1) * 255) } + [UInt8(alpha * 255)]
        }
        var pixels = [UInt8](repeating: 0, count: grid.mask.count * 4)
        for (i, band) in grid.mask.enumerated() where band != 0 {
            pixels.replaceSubrange(i * 4..<(i * 4 + 4), with: palette[Int(band)])
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: grid.columns, height: grid.rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: grid.columns * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The earlier photo laid over the picture, turned to stay upright as the phone turns, so
/// the same view can be lined up again. On the screen only: the capture never sees it.
struct RetakeOverlay: View {
    let aids: ViewfinderAids
    let retake: ViewfinderAids.Retake
    let mode: CaptureMode
    let orientation: DeviceOrientation

    var body: some View {
        GeometryReader { proxy in
            let picture = ViewfinderAids.picture(mode: mode, in: proxy.size)
            let turns = FrameAnalysis.quarterTurns(captureAngle: orientation.captureAngle)
            let frame = FrameAnalysis.overlayFrame(imageWidth: Double(retake.photo.width), imageHeight: Double(retake.photo.height),
                                                   quarterTurns: turns, in: picture)
            let showEdges = aids.edgesOnly && retake.edges != nil
            Image(decorative: showEdges ? retake.edges! : retake.photo, scale: 1)
                .resizable()
                .interpolation(showEdges ? .medium : .high)
                .frame(width: frame.width, height: frame.height)
                .rotationEffect(.degrees(Double(turns) * 90))
                .position(x: frame.midX, y: frame.midY)
                .opacity(showEdges ? min(1, aids.retakeOpacity * 1.6) : aids.retakeOpacity)
                .motion(.control, value: turns)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Above the picture

/// Under the HUD: the re-take controls while an earlier photo is shown, the false-colour
/// legend while that is on, and the lens hint when a check finds smudge.
struct ViewfinderAidsBar: View {
    let aids: ViewfinderAids
    let mode: CaptureMode
    let falseColour: Bool
    let discreet: Bool

    var body: some View {
        if !discreet, mode != .audio {
            VStack(spacing: 6) {
                if aids.smudgeHint, mode == .photo { SmudgeHint().transition(.opacity) }
                if falseColour, mode == .photo {
                    HStack { FalseColourLegend(); Spacer() }.transition(.opacity)
                }
                if aids.retake != nil { RetakeControls(aids: aids).transition(.opacity) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .motion(.control, value: aids.smudgeHint)
            .motion(.control, value: aids.retake != nil)
        }
    }
}

/// "Lens may be smudged — wipe it": brief, amber, and said aloud to VoiceOver.
private struct SmudgeHint: View {
    var body: some View {
        Label(ViewfinderAids.smudgeText, systemImage: "drop.triangle")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(Theme.attention, in: Capsule())
            .accessibilityElement(children: .combine)
    }
}

/// What each false colour means, on a brightness ramp from black to white so it is plain
/// which end a band belongs to.
struct FalseColourLegend: View {
    private static let entries: [(String, LumaBand)] = [("Clipped", .clippedHighlights), ("Near clip", .nearHighlights), ("Mid grey", .midGrey)]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Canvas { context, size in
                context.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 2),
                             with: .linearGradient(Gradient(colors: [.black, .white]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                for band in LumaBand.allCases {
                    guard let range = band.range, let color = FalseColourOverlay.color(band) else { continue }
                    let x0 = size.width * CGFloat(range.lowerBound) / 256, x1 = size.width * CGFloat(Int(range.upperBound) + 1) / 256
                    context.fill(Path(CGRect(x: x0, y: 0, width: max(2, x1 - x0), height: size.height)), with: .color(color))
                }
            }
            .frame(width: 132, height: 8)
            HStack(spacing: 8) {
                ForEach(Self.entries, id: \.0) { name, band in
                    HStack(spacing: 3) {
                        Circle().fill(FalseColourOverlay.color(band) ?? .clear).frame(width: 6, height: 6)
                        Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.primary)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .glass(RoundedRectangle(cornerRadius: 10, style: .continuous), tint: Theme.ground)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("False colour")
        .accessibilityValue("Red: detail lost at black or white. Amber: about to clip. Green: mid grey.")
    }
}

/// Opacity, edges only, and the way out, on dark glass like the manual strip.
private struct RetakeControls: View {
    @Bindable var aids: ViewfinderAids

    var body: some View {
        HStack(spacing: 4) {
            Button { aids.edgesOnly.toggle() } label: {
                Image(systemName: "square.on.square.dashed")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(aids.edgesOnly ? Theme.eye : Theme.primary)
                    .frame(width: 44, height: 44)
                    .overlay { if aids.edgesOnly { Circle().strokeBorder(Theme.eye, lineWidth: 2).padding(4) } }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(aids.retake?.edges == nil)
            .accessibilityLabel("Edges only")
            .accessibilityValue(aids.edgesOnly ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)
            .accessibilityHint("Shows only the earlier photo's outlines")

            Slider(value: $aids.retakeOpacity, in: 0.1...0.9)
                .tint(Theme.eye)
                .frame(minHeight: 44)
                .accessibilityLabel("Earlier photo opacity")
                .accessibilityValue("\(Int((aids.retakeOpacity * 100).rounded())) percent")

            Button { withMotion(.exit) { aids.stopRetake() } } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop re-taking")
            .accessibilityHint("Removes the earlier photo from the viewfinder")
        }
        .padding(.horizontal, 6)
        .glass(Capsule(), tint: Theme.ground)
        .frame(maxWidth: 420)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Re-take a view")
    }
}

// MARK: - Choosing

/// The aids' entries in the capture screen's format menu: the frame guide for this mode,
/// and "Re-take a view…".
struct ViewfinderAidsMenu: View {
    let aids: ViewfinderAids
    let mode: CaptureMode
    let pickRetake: () -> Void

    var body: some View {
        Picker("Frame guide", systemImage: "rectangle.dashed", selection: Binding(get: { aids.guide(for: mode) },
                                                                                  set: { aids.setGuide($0, for: mode) })) {
            ForEach(FrameGuide.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.menu)
        // Photo only: video has no frame analysis.
        if mode == .photo {
            Toggle("False colour", systemImage: "circle.lefthalf.filled",
                   isOn: Binding(get: { aids.falseColour }, set: { aids.falseColour = $0 }))
        }
        Button(aids.retake == nil ? "Re-take a view…" : "Re-take another view…", systemImage: "square.on.square", action: pickRetake)
    }
}

/// The library's photos, to pick the one whose view is taken again. Originals only: a copy
/// is not a capture, and the new photo names the capture it matched.
struct RetakePicker: View {
    let pick: (EvidenceItem) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 4)]

    private var photos: [EvidenceItem] { model.items.filter { $0.kind == .photo && $0.derivedFrom == nil } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("The photo shows over the viewfinder so the same view can be lined up again. It is not part of the new photo; the new photo's credentials name the one it matches.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                    if photos.isEmpty {
                        Text("No photos in the library yet.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(photos) { item in
                                Button {
                                    pick(item)
                                    dismiss()
                                } label: {
                                    Thumbnail(item: item)
                                        .aspectRatio(1, contentMode: .fill)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.rim, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Photo, \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                .accessibilityHint("Shows it over the viewfinder")
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.ground)
            .navigationTitle("Re-take a view")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

// MARK: - Wiring

/// Hooks the aids into the capture screen: the photo picker, "Re-take this view" from a
/// photo's details, the lens checks, and clearing what must not outlive a lock or a wipe.
struct ViewfinderAidsHost: ViewModifier {
    @Bindable var aids: ViewfinderAids
    let camera: CameraController
    let busy: Bool
    /// The capture screen is in front (no library, settings or PIN over it).
    let front: Bool
    @Binding var showLibrary: Bool
    @Environment(AppModel.self) private var model
    @Environment(CaptureRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    private var lensCheckWanted: Bool {
        router.mode == .photo && scenePhase == .active && front && !busy && camera.state == .ready && camera.isStreaming
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $aids.showPicker) {
                RetakePicker { item in show(item) }
            }
            .alert("Couldn't show the photo", isPresented: Binding(get: { aids.retakeError != nil }, set: { if !$0 { aids.retakeError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(aids.retakeError ?? "") }
            .onChange(of: RetakeRouter.shared.requested) { _, id in
                guard let id else { return }
                RetakeRouter.shared.requested = nil
                guard !busy, let item = model.items.first(where: { $0.id == id }) else { return }
                showLibrary = false
                show(item)
            }
            .task(id: lensCheckWanted) {
                if lensCheckWanted { await aids.runLensChecks(camera: camera) }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .background else { return }
                aids.forgetLensCheck()
                // A library photo must not sit on the viewfinder of a locked app.
                if model.appLock.isEnabled { aids.stopRetake() }
            }
            // Deleted or wiped (a second PIN, hold to clear): the overlay goes with it.
            .onChange(of: model.items.map(\.id)) { _, ids in
                if let shown = aids.retake?.itemID, !ids.contains(shown) { aids.stopRetake() }
            }
    }

    private func show(_ item: EvidenceItem) {
        if router.mode == .audio, !busy { router.mode = .photo }
        let url = model.mediaURL(for: item)
        Task { await aids.startRetake(item, url: url) }
    }
}
