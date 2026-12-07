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
    @State private var confirmDelete = false
    @State private var shareURL: URL?
    @State private var exporting = false
    @State private var actionError: String?
    @State private var checks: [UUID: StateBadge.State] = [:]

    private var items: [EvidenceItem] { model.items.filter(include).sorted { $0.createdAt > $1.createdAt } }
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
        .task(id: current) { await check(current) }
        .sheet(isPresented: $showInfo) {
            NavigationStack {
                EvidenceDetailView(id: current)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Close") { showInfo = false } } }
            }
        }
        .fullScreenCover(item: $covering) { item in
            CoverAreasView(item: item) { copy in current = copy.id }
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
                    Theme.dotText(Theme.clockTime(item.createdAt), size: 20).foregroundStyle(Theme.primary)
                    Text(item.createdAt, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
                        .font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                CircleButton(symbol: "info", label: "Details") { showInfo = true }
            }
            HStack(spacing: 6) {
                StateBadge(state: checks[item.id] ?? .unknown, verifying: checks[item.id] == nil)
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
                    Button { shareURL = model.mediaURL(for: item) } label: { Label("Original file", systemImage: "doc") }
                    Button { Task { await export(item) } } label: { Label("Signed bundle (zip)", systemImage: "archivebox") }
                } label: {
                    BarIcon(symbol: exporting ? "hourglass" : "square.and.arrow.up", label: "Share")
                }
                .disabled(exporting)
                Spacer()
                Button { covering = item } label: { BarIcon(symbol: "rectangle.dashed.badge.record", label: "Cover") }
                    .disabled(item.kind != .photo)
                    .opacity(item.kind == .photo ? 1 : 0.3)
                Spacer()
                FolderMenu(ids: [item.id]) { BarIcon(symbol: item.folder == nil ? "folder" : "folder.fill", label: "Folder") }
                Spacer()
                Button(role: .destructive) { confirmDelete = true } label: { BarIcon(symbol: "trash", label: "Delete") }
            }
            .padding(.horizontal, 28)
        }
        .padding(.top, 24)
        .padding(.bottom, 4)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    // MARK: Actions

    /// Re-hashes the file and checks its Content Credentials; the result is kept for the session.
    private func check(_ id: UUID) async {
        guard checks[id] == nil, let item = model.items.first(where: { $0.id == id }) else { return }
        let url = model.mediaURL(for: item)
        let mime = item.mimeType
        let expected = item.sha256
        let state = await Task.detached(priority: .utility) { () -> StateBadge.State in
            guard let hash = try? Hashing.sha256Hex(ofFileAt: url), hash == expected,
                  let report = try? ProvenanceVerifier.verify(fileAt: url, mimeType: mime),
                  report.state == .valid || report.state == .trusted else { return .altered }
            return .intact
        }.value
        if !Task.isCancelled { checks[id] = state }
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
                ZoomableImage(url: model.mediaURL(for: item), onTap: onTap)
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
                VStack(spacing: 18) {
                    Spacer()
                    Image(systemName: "waveform").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.secondary)
                    Theme.dotText(CaptureScreen.clock(item.duration ?? 0), size: 52).foregroundStyle(Theme.primary)
                    Text(ItemFormat.label(item)).font(Theme.mono(.caption)).foregroundStyle(Theme.secondary)
                    if !item.notes.isEmpty {
                        Text(item.notes).font(.subheadline).foregroundStyle(Theme.secondary).lineLimit(3)
                            .multilineTextAlignment(.center).padding(.horizontal, 32)
                    }
                    Spacer()
                    if let playback { controls(playback, video: false) }
                }
                .contentShape(Rectangle())
            }
        }
        .task(id: active) {
            guard active else { playback?.stop(); return }
            let url = model.mediaURL(for: item)
            if item.kind != .photo, playback == nil { playback = PlayerModel(url: url) }
            if item.kind == .audio, peaks.isEmpty { peaks = await Waveform.peaks(of: url) }
        }
    }

    private func controls(_ playback: PlayerModel, video: Bool) -> some View {
        VStack(spacing: 6) {
            Timeline(model: playback, peaks: video ? [] : peaks, markers: item.markers ?? [])
            Transport(model: playback, video: video)
        }
        .padding(.horizontal, 16)
        // Clear of the filmstrip and actions below.
        .padding(.bottom, chrome ? 128 : 28)
    }
}

/// A photo with pinch to zoom, double-tap to zoom, and pan once zoomed. While not zoomed,
/// horizontal swipes pass through to the pager.
struct ZoomableImage: View {
    let url: URL
    var onTap: (() -> Void)?
    @State private var image: UIImage?
    @State private var detailed = false
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .accessibilityLabel("Photo")
            } else {
                ProgressView()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            withAnimation(.easeOut(duration: 0.2)) {
                if scale > 1 { scale = 1; offset = .zero } else { scale = 2.5 }
                lastScale = scale; lastOffset = offset
            }
        }
        .onTapGesture { onTap?() }
        .gesture(MagnifyGesture()
            .onChanged { scale = max(1, min(8, lastScale * $0.magnification)) }
            .onEnded { _ in
                lastScale = scale
                if scale == 1 { withAnimation(.easeOut(duration: 0.15)) { offset = .zero }; lastOffset = .zero }
            })
        .gesture(DragGesture()
            .onChanged { value in
                offset = CGSize(width: lastOffset.width + value.translation.width, height: lastOffset.height + value.translation.height)
            }
            .onEnded { _ in lastOffset = offset },
            including: scale > 1 ? .all : .subviews)
        .task(id: url) { image = await Self.load(url, maxPixel: 2400) }
        .task(id: scale > 1.8) {
            // Full detail only once someone zooms in, to keep swiping light.
            guard scale > 1.8, !detailed else { return }
            if let full = await Self.load(url, maxPixel: 6000) { image = full; detailed = true }
        }
    }

    static func load(_ url: URL, maxPixel: Int) async -> UIImage? {
        let cg = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ] as CFDictionary)
        }.value
        return cg.map { UIImage(cgImage: $0) }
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

struct CircleButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.primary)
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.5), in: Circle())
                .overlay(Circle().stroke(Theme.hairline))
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
        .background(.white.opacity(0.08), in: Capsule())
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
