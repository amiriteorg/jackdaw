import JackdawKit
import SwiftUI

/// Full-screen viewer across the library in its current order and filter: swipe between
/// items, a filmstrip to jump, and the file checked against its record as each one opens.
struct GalleryView: View {
    let include: (EvidenceItem) -> Bool
    @State var current: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var chrome = true
    @State private var showInfo = false
    @State private var covering: EvidenceItem?
    @State private var trimming: EvidenceItem?
    @State private var confirmDelete = false
    @State private var shareURL: URL?
    @State private var exporting = false
    @State private var actionError: String?
    @State private var checks: [UUID: StateBadge.State] = [:]
    /// Items opened in this viewer stay in it even once they stop matching the library's
    /// filter (moved to another folder, a covered copy that fails the search), so the page
    /// shown is always the item the bar acts on.
    @State private var seen: Set<UUID> = []

    private var items: [EvidenceItem] {
        model.items.filter { include($0) || seen.contains($0.id) || $0.id == current }.sorted { $0.createdAt > $1.createdAt }
    }
    private var item: EvidenceItem? { model.items.first { $0.id == current } }

    var body: some View {
        let items = items
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(items) { item in
                    GalleryPage(item: item, active: item.id == current && !showInfo && covering == nil, chrome: chrome) {
                        withAnimation(.easeOut(duration: 0.18)) { chrome.toggle() }
                    }
                    .tag(item.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            if chrome, let item {
                VStack(spacing: 0) {
                    topBar(item)
                    Spacer()
                    bottomBar(item, items: items)
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!chrome)
        .preferredColorScheme(.dark)
        .task(id: current) { seen.insert(current); await check(current) }
        .sheet(isPresented: $showInfo) {
            NavigationStack {
                EvidenceDetailView(id: current)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Close") { showInfo = false } } }
                    .navigationDestination(for: UUID.self) { id in EvidenceDetailView(id: id) }
            }
        }
        .fullScreenCover(item: $covering) { item in
            CoverAreasView(item: item) { copy in current = copy.id }
        }
        .sheet(item: $trimming) { item in
            EditCopyView(item: item) { copy in current = copy.id }
        }
        .sheet(item: $shareURL, onDismiss: model.cleanUpTemporaryFiles) { url in ShareSheet(items: [url]) }
        .confirmationDialog("Delete this item? The signed original is removed from this device.",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete() } }
        }
        .alert("Couldn't finish", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(actionError ?? "") }
    }

    // MARK: Chrome

    private func topBar(_ item: EvidenceItem) -> some View {
        VStack(spacing: 10) {
            HStack {
                CircleButton(symbol: "xmark", label: "Close") { dismiss() }
                Spacer()
                VStack(spacing: 3) {
                    Theme.clockText(Theme.clockTime(item.createdAt), size: 20).foregroundStyle(Theme.primary)
                    Text(item.createdAt, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
                        .font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                CircleButton(symbol: "info", label: "Details") { showInfo = true }
            }
            HStack(spacing: 6) {
                Button { showInfo = true } label: {
                    StateBadge(state: checks[item.id] ?? .unknown, verifying: checks[item.id] == nil)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows what was checked")
                Tag(text: ItemFormat.label(item))
                if let link = item.sequence { Tag(text: "#\(link.number)") }
                if item.derivedFrom != nil { Tag(text: "COPY") }
                if let folder = item.folder { Tag(text: folder, symbol: "folder") }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 18)
        .background(LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    private func bottomBar(_ item: EvidenceItem, items: [EvidenceItem]) -> some View {
        VStack(spacing: 10) {
            Filmstrip(items: items, current: $current)
            HStack {
                Menu {
                    Button { Task { await shareClean(item) } } label: {
                        Label("Clean copy (no location or device)", systemImage: "eye.slash")
                    }
                    Section {
                        Button { shareURL = model.mediaURL(for: item) } label: { Label("Original file", systemImage: "doc") }
                        Button { Task { await export(item) } } label: { Label("Signed bundle (zip)", systemImage: "archivebox") }
                    } header: {
                        Text("Send these as files (AirDrop, Files, Mail). Messaging and social apps often re-encode media and drop its credentials.")
                    }
                } label: {
                    BarIcon(symbol: exporting ? "hourglass" : "square.and.arrow.up", label: "Share")
                }
                .disabled(exporting)
                Spacer()
                if item.kind == .photo {
                    Button { covering = item } label: { BarIcon(symbol: "rectangle.dashed.badge.record", label: "Cover") }
                } else {
                    let editable = item.mimeType == MediaFormat.wav.mimeType || item.mimeType == MediaFormat.quickTime.mimeType
                    Button { trimming = item } label: { BarIcon(symbol: "scissors", label: "Trim") }
                        .disabled(!editable)
                        .opacity(editable ? 1 : 0.3)
                }
                Spacer()
                FolderMenu(ids: [item.id]) { BarIcon(symbol: item.folder == nil ? "folder" : "folder.fill", label: "Folder") }
                Spacer()
                Button { Task { await model.star([item.id], !item.isStarred) } } label: {
                    BarIcon(symbol: item.isStarred ? "star.fill" : "star", label: item.isStarred ? "Starred" : "Star")
                }
                .accessibilityLabel(item.isStarred ? "Unstar" : "Star")
                Spacer()
                Button(role: .destructive) { confirmDelete = true } label: { BarIcon(symbol: "trash", label: "Delete") }
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 24)
        .padding(.bottom, 4)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    // MARK: Actions

    /// Makes a clean copy, moves the viewer to it, and opens the share sheet on it.
    private func shareClean(_ item: EvidenceItem) async {
        exporting = true
        defer { exporting = false }
        do {
            let copy = try await model.makeCleanCopy(of: item)
            current = copy.id
            shareURL = model.mediaURL(for: copy)
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Re-hashes the file and checks its Content Credentials; the result is kept for the
    /// session. Checks run one at a time, and one for a page already swiped past is skipped.
    private func check(_ id: UUID) async {
        guard checks[id] == nil, let item = model.items.first(where: { $0.id == id }) else { return }
        let result = await IntegrityChecker.shared.check(url: model.mediaURL(for: item), mimeType: item.mimeType,
                                                         expectedSHA256: item.sha256)
        guard let result, !Task.isCancelled else { return }
        checks[id] = StateBadge.State(result)
    }

    private func export(_ item: EvidenceItem) async {
        exporting = true
        defer { exporting = false }
        do { shareURL = try await model.exportBundle([item]) } catch { actionError = error.localizedDescription }
    }

    private func delete() async {
        let list = items
        guard let index = list.firstIndex(where: { $0.id == current }) else { return }
        let next = list.indices.contains(index + 1) ? list[index + 1].id : (index > 0 ? list[index - 1].id : nil)
        let gone = current
        if let next { current = next }
        await model.delete([gone])
        if next == nil { dismiss() }
    }
}

/// One item, full screen.
private struct GalleryPage: View {
    let item: EvidenceItem
    let active: Bool
    let chrome: Bool
    let onTap: () -> Void
    @Environment(AppModel.self) private var model
    @State private var playback: PlayerModel?
    @State private var peaks: [Float] = []

    var body: some View {
        Group {
            switch item.kind {
            case .photo:
                ZoomableImage(url: model.mediaURL(for: item), active: active, onTap: onTap)
            case .video:
                ZStack(alignment: .bottom) {
                    Color.black.contentShape(Rectangle()).onTapGesture(perform: onTap)
                    if let playback {
                        VideoSurface(player: playback.player).allowsHitTesting(false)
                        if chrome {
                            controls(playback, video: true)
                        }
                    }
                }
            case .audio:
                VStack(spacing: 16) {
                    Spacer()
                    Theme.clockText(CaptureScreen.clock(playback.map { $0.time } ?? 0), size: 52)
                        .foregroundStyle(Theme.primary)
                        .accessibilityLabel("Position")
                        .accessibilityValue("\(CaptureScreen.spoken(playback?.time ?? 0)) of \(CaptureScreen.spoken(item.duration ?? 0))")
                    Text("of \(CaptureScreen.clock(item.duration ?? 0))").font(Theme.mono(.caption)).foregroundStyle(Theme.secondary)
                        .accessibilityHidden(true)  // the position above says it
                    if let playback, let marks = item.markers, !marks.isEmpty {
                        MarkerChips(markers: marks) { playback.seek(to: $0) }
                    }
                    if let text = item.transcript?.text, !text.isEmpty {
                        Text(text).font(.subheadline).foregroundStyle(Theme.secondary).lineLimit(4)
                            .multilineTextAlignment(.center).padding(.horizontal, 32)
                    } else if !item.notes.isEmpty {
                        Text(item.notes).font(.subheadline).foregroundStyle(Theme.secondary).lineLimit(3)
                            .multilineTextAlignment(.center).padding(.horizontal, 32)
                    }
                    Spacer()
                    if let playback { controls(playback, video: false) }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)
            case .log:
                VStack {
                    Spacer()
                    NoiseLogPreview(url: model.mediaURL(for: item)).padding(.horizontal, 16)
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)
            }
        }
        .onDisappear { playback?.stop() }
        .task(id: active) {
            guard active else { playback?.stop(); return }
            let url = model.mediaURL(for: item)
            if item.kind == .video || item.kind == .audio, playback == nil { playback = PlayerModel(url: url) }
            if item.kind == .audio, peaks.isEmpty { peaks = await Waveform.peaks(of: url) }
        }
    }

    private func controls(_ playback: PlayerModel, video: Bool) -> some View {
        VStack(spacing: 6) {
            if video, let marks = item.markers, !marks.isEmpty {
                MarkerChips(markers: marks) { playback.seek(to: $0) }
            }
            Timeline(model: playback, peaks: video ? [] : peaks, markers: item.markers ?? [])
            Transport(model: playback, video: video)
        }
        .padding(.horizontal, 16)
        // Clear of the filmstrip and actions below.
        .padding(.bottom, chrome ? 128 : 28)
    }
}

/// A photo with pinch to zoom, double-tap to zoom where tapped, and pan once zoomed, on a
/// UIScrollView: panning stops at the photo's edges, zoom follows the fingers, and the photo
/// stays inside its page. While not zoomed the scroll view has nothing to scroll, so swipes go
/// to the pager.
struct ZoomableImage: View {
    let url: URL
    /// False while another page is showing: the photo goes back to fit.
    var active = true
    var onTap: (() -> Void)?
    @State private var image: UIImage?
    @State private var zoomed = false
    @State private var detailed = false

    var body: some View {
        ZStack {
            Color.black
            if let image {
                ZoomingImageView(image: image, active: active, onTap: onTap, zoomed: $zoomed)
                    .accessibilityLabel("Photo")
            } else {
                ProgressView()
            }
        }
        .clipped()
        // Pages next to the one showing load too; one decode at a time, and a page swiped
        // past before its turn is skipped.
        .task(id: url) {
            detailed = false
            if let first = await MediaWorkGate.viewer.run({ await Self.load(url, maxPixel: 2400) }) { image = first }
        }
        .task(id: zoomed) {
            // Full detail only once someone zooms in, to keep swiping light.
            guard zoomed, !detailed else { return }
            if let full = await MediaWorkGate.viewer.run({ await Self.load(url, maxPixel: 6000) }) { image = full; detailed = true }
        }
    }

    /// Decodes at most `maxPixel` on the long side. Call off the main actor.
    nonisolated static func load(_ url: URL, maxPixel: Int) async -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// The scroll view behind `ZoomableImage`. The image view is laid out at the aspect-fit size
/// for zoom 1 and centred; zoom scales it from there.
struct ZoomingImageView: UIViewRepresentable {
    let image: UIImage
    var active = true
    var onTap: (() -> Void)?
    @Binding var zoomed: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView()
        view.delegate = context.coordinator
        view.maximumZoomScale = 8
        view.minimumZoomScale = 1
        view.showsHorizontalScrollIndicator = false
        view.showsVerticalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.decelerationRate = .fast
        view.backgroundColor = .clear
        view.imageView.image = image
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: double)
        view.addGestureRecognizer(double)
        view.addGestureRecognizer(single)
        return view
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        context.coordinator.parent = self
        if view.imageView.image !== image {
            // A sharper version of the same photo: same aspect, so keep zoom and position.
            view.imageView.image = image
        }
        if !active, view.zoomScale > 1 { view.setZoomScale(1, animated: false) }
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomingImageView
        init(_ parent: ZoomingImageView) { self.parent = parent }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? ZoomScrollView)?.imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? ZoomScrollView)?.centre()
            let isZoomed = scrollView.zoomScale > 1.01
            if parent.zoomed != isZoomed { parent.zoomed = isZoomed }
        }

        @objc func singleTap() { parent.onTap?() }

        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? ZoomScrollView else { return }
            if view.zoomScale > 1.01 {
                view.setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: view.imageView)
                let scale: CGFloat = 2.5
                let size = CGSize(width: view.bounds.width / scale, height: view.bounds.height / scale)
                view.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}

final class ZoomScrollView: UIScrollView {
    let imageView = UIImageView()
    private var laidOutFor: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutFor, bounds.width > 0, bounds.height > 0 else { return }
        laidOutFor = bounds.size
        // Rotation or first layout: start again from the whole photo.
        zoomScale = 1
        let size = imageView.image?.size ?? bounds.size
        let fit = min(bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
        imageView.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
        contentSize = imageView.frame.size
        centre()
    }

    /// Keeps the photo centred while it is smaller than the view along either axis.
    func centre() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }
}

/// Thumbnails along the bottom; the current one is wider and outlined.
private struct Filmstrip: View {
    let items: [EvidenceItem]
    @Binding var current: UUID

    var body: some View {
        GeometryReader { geo in
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 2) {
                    ForEach(items) { item in
                        let selected = item.id == current
                        Thumbnail(item: item)
                            .frame(width: selected ? 44 : 30, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.primary, lineWidth: selected ? 1.5 : 0))
                            .padding(.horizontal, selected ? 4 : 0)
                            .id(item.id)
                            .onTapGesture { current = item.id }
                            .accessibilityLabel("\(item.kind.rawValue), \(Theme.clockTime(item.createdAt))")
                            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, 16)
                // Centred while the strip is shorter than the screen.
                .frame(minWidth: geo.size.width)
            }
            .onAppear { proxy.scrollTo(current, anchor: .center) }
            .onChange(of: current) { _, id in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
        }
        }
        .frame(height: 44)
    }
}

/// Markers dropped while recording, as buttons that jump there.
struct MarkerChips: View {
    let markers: [TimeInterval]
    let jump: (TimeInterval) -> Void

    var body: some View {
        // Centred when they fit, scrolling when there are many.
        ViewThatFits(in: .horizontal) {
            chips.padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) { chips.padding(.horizontal, 16) }
        }
    }

    private var chips: some View {
        HStack(spacing: 6) {
            ForEach(Array(markers.enumerated()), id: \.offset) { index, time in
                Button { jump(time) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "flag.fill").font(.system(size: 9, weight: .semibold))
                        Text("\(index + 1) · \(CaptureScreen.clock(time))")
                    }
                    .font(Theme.mono(.caption, weight: .semibold))
                    .foregroundStyle(Theme.attention)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .glass(Capsule(), interactive: true)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Marker \(index + 1), at \(CaptureScreen.spoken(time))")
                .accessibilityHint("Jumps there")
            }
        }
    }
}

struct CircleButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.primary)
                .frame(width: 44, height: 44)
                .glass(Circle(), interactive: true)
        }
        .accessibilityLabel(label)
    }
}

private struct BarIcon: View {
    let symbol: String
    let label: String

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 19, weight: .regular)).frame(height: 24)
            Text(label).font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(Theme.primary)
        .frame(width: 56, height: 44)
        .contentShape(Rectangle())
        .accessibilityShowsLargeContentViewer {
            Image(systemName: symbol)
            Text(label)
        }
    }
}

/// A small mono tag on a dark capsule, the same height as the state badge.
struct Tag: View {
    let text: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
            Text(text).lineLimit(1)
        }
        .font(Theme.mono(.caption, weight: .semibold))
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .glass(Capsule())
    }
}

enum ItemFormat {
    static func label(_ item: EvidenceItem) -> String {
        switch item.mimeType {
        case MediaFormat.dng.mimeType: "DNG RAW"
        case MediaFormat.jpeg.mimeType: "JPEG"
        case MediaFormat.quickTime.mimeType: "MOV"
        case MediaFormat.wav.mimeType: "WAV 24/48"
        case MediaFormat.m4a.mimeType: "M4A"
        default: item.mimeType
        }
    }
}
