import JackdawKit
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Where the grid's cells are on screen, so the viewer can open out of the one tapped and
/// close back into the one for the item it ends on. Written by the cells as they move; not
/// observed, so scrolling the grid redraws nothing.
@MainActor
final class GallerySourceFrames {
    /// Global coordinates.
    var cells: [UUID: CGRect] = [:]
    /// Cells all but fully in view (not under the bars or off the edge).
    var visible: Set<UUID> = []

    func frame(_ id: UUID) -> CGRect? { visible.contains(id) ? cells[id] : nil }
}

/// The swipe down that closes the viewer, shared between the viewer and the page that
/// follows the finger. Observed only by what moves with it.
@MainActor @Observable
final class ViewerDrag {
    var translation: CGSize = .zero
    var active = false
}

/// Full-screen viewer across the library in its current order and filter: swipe between
/// items, a filmstrip to jump, and the file checked against its record as each one opens.
///
/// Opens out of the grid cell tapped and closes back into the cell of the item showing (a
/// cross-fade with Reduce Motion, or when that cell is off screen). Photos show the grid's
/// thumbnail at once and sharpen to a screen-sized decode made off the main thread; the
/// neighbours are decoded ahead. Swipe down to close.
struct GalleryView: View {
    let include: (EvidenceItem) -> Bool
    @Binding var current: UUID
    var sources: GallerySourceFrames?
    /// Removes the viewer without an animation of its own: it has already animated out.
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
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
    /// The items paged through, worked out when the library changes rather than every redraw.
    @State private var items: [EvidenceItem] = []
    /// The page the scroll view rests on; follows `current` and sets it.
    @State private var scrolled: UUID?
    @State private var images = ViewerImages()
    @State private var drag = ViewerDrag()
    @State private var zoomed = false
    @State private var stage: Stage = .opening
    /// The picture flying between the grid cell and the screen while opening or closing.
    @State private var hero: Hero?
    /// The black behind the photo: 0 while the viewer opens out of, or closes into, the grid.
    @State private var backdrop: Double = 0
    @State private var pagerOpacity: Double = 0
    @State private var bounds: CGRect = .zero

    private enum Stage { case opening, shown, closing }
    private struct Hero { var image: UIImage; var rect: CGRect }
    private static let pageGap: CGFloat = 20

    init(include: @escaping (EvidenceItem) -> Bool, current: Binding<UUID>, sources: GallerySourceFrames? = nil,
         close: @escaping () -> Void) {
        self.include = include
        _current = current
        self.sources = sources
        self.close = close
        _scrolled = State(initialValue: current.wrappedValue)
    }

    private var item: EvidenceItem? { model.items.first { $0.id == current } }

    var body: some View {
        ZStack {
            GeometryReader { geo in
                ZStack {
                    ViewerBackdrop(drag: drag, height: geo.size.height, opacity: backdrop)
                    pager(width: geo.size.width, height: geo.size.height)
                        .opacity(pagerOpacity)
                    if let hero {
                        Image(uiImage: hero.image).resizable().scaledToFill()
                            .frame(width: hero.rect.width, height: hero.rect.height)
                            .clipped()
                            .position(x: hero.rect.midX, y: hero.rect.midY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onAppear {
                    bounds = geo.frame(in: .global)
                    images.bounds = geo.size
                    images.scale = displayScale
                    open()
                }
                .onChange(of: geo.size) { _, size in
                    bounds = geo.frame(in: .global)
                    images.bounds = size
                }
            }
            .ignoresSafeArea()

            if chrome, stage == .shown, !drag.active, let item {
                VStack(spacing: 0) {
                    topBar(item)
                    Spacer()
                    bottomBar(item, items: items)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: drag.active)
        // Only the viewer is read out, not the library still drawn behind it.
        .background(ModalForAccessibility())
        .statusBarHidden(!chrome || stage != .shown)
        .preferredColorScheme(.dark)
        .accessibilityAction(.escape) { closeViewer() }
        .onChange(of: model.items, initial: true) { refreshItems() }
        .onChange(of: scrolled) { _, id in if let id, id != current { current = id } }
        .onChange(of: current) { _, id in
            PerfLog.mark("swipe")
            if !items.contains(where: { $0.id == id }) { refreshItems() }
        }
        .task(id: current) { await opened(current) }
        .onDisappear { images.clear(); PerfLog.beginFrames("grid") }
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

    // MARK: Pages

    /// A lazy, paging row of pages, each a screen wide plus a gap that sits off screen
    /// between them. Paging stops while a photo is zoomed (its own panning takes the swipe)
    /// and while it is being dragged down.
    private func pager(width: CGFloat, height: CGFloat) -> some View {
        let gap = Self.pageGap
        return ScrollViewReader { proxy in
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    GalleryPage(item: item, images: images,
                                active: item.id == current && stage == .shown && !showInfo && covering == nil,
                                chrome: chrome, onTap: toggleChrome, onZoom: { zoomed = $0 })
                        .modifier(FollowsDrag(drag: drag, height: height, applies: item.id == current))
                        .padding(.horizontal, gap / 2)
                        .frame(width: width + gap, height: height)
                        .id(item.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrolled)
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollDisabled(zoomed || drag.active)
        // A lazy stack doesn't start at the position given, and jumps (the filmstrip, a new
        // copy, a delete) are made here too.
        .onChange(of: items.map(\.id), initial: true) { proxy.scrollTo(current) }
        .onChange(of: current) { _, id in if scrolled != id { scrolled = id; proxy.scrollTo(id) } }
        }
        .frame(width: width + gap, height: height)
        .frame(width: width, height: height)
        .gesture(DismissPan(allowed: !zoomed && stage == .shown, changed: dragChanged, ended: dragEnded))
    }

    private func toggleChrome() {
        withAnimation(.easeOut(duration: 0.18)) { chrome.toggle() }
    }

    private func refreshItems() {
        items = model.items.filter { include($0) || seen.contains($0.id) || $0.id == current }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// A page has come to rest: its photo at screen size first, then its neighbours', and its
    /// file checked against its record alongside.
    private func opened(_ id: UUID) async {
        seen.insert(id)
        guard let item = model.items.first(where: { $0.id == id }) else { return }
        async let checked: Void = check(id)
        if item.kind == .photo {
            await images.load(id, url: model.mediaURL(for: item))
        }
        PerfLog.since("open", "open→sharp")
        PerfLog.since("swipe", "swipe→sharp")
        if !Task.isCancelled, let index = items.firstIndex(where: { $0.id == id }) {
            let ahead = ViewerPrefetch.neighbours(of: index, count: items.count).map { items[$0] }.filter { $0.kind == .photo }
            images.prefetch(ahead.map { (id: $0.id, url: model.mediaURL(for: $0)) })
        }
        await checked
    }

    // MARK: Opening and closing

    /// What shows of the item while it flies: the sharp photo if decoded, else the grid's.
    private func picture(_ id: UUID) -> UIImage? {
        images.ready[id] ?? ThumbnailCache.shared.cached(id)
    }

    /// The grid cell for `id`, in this view's coordinates, if it is on screen.
    private func cell(_ id: UUID) -> CGRect? {
        sources?.frame(id).map { $0.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
    }

    private func fitted(_ image: UIImage) -> CGRect {
        ViewerZoom.fitRect(aspect: image.size.width / max(image.size.height, 1), in: CGRect(origin: .zero, size: bounds.size))
    }

    private func flies(_ item: EvidenceItem?) -> Bool { item?.kind == .photo || item?.kind == .video }

    private func open() {
        PerfLog.since("open", "open→first frame")
        PerfLog.mark("open")
        if !reduceMotion, flies(item), let start = cell(current), let image = picture(current) {
            hero = Hero(image: image, rect: start)
            withAnimation(.smooth(duration: 0.34)) {
                hero?.rect = fitted(image)
                backdrop = 1
            } completion: {
                pagerOpacity = 1
                hero = nil
                stage = .shown
            }
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                backdrop = 1
                pagerOpacity = 1
            } completion: {
                stage = .shown
            }
        }
    }

    /// Closes into the grid cell of the item showing, from `from` (the photo where the finger
    /// left it) or from the photo fitted on screen.
    private func closeViewer(from: CGRect? = nil) {
        guard stage == .shown else { return }
        stage = .closing
        // Carry over how far the drag had faded the background, then let the drag go.
        backdrop *= ViewerDismiss.backgroundOpacity(dy: drag.translation.height, height: bounds.height)
        let dragged = drag.translation
        drag.translation = .zero
        drag.active = false
        if !reduceMotion, flies(item), let target = cell(current), let image = picture(current) {
            hero = Hero(image: image, rect: from ?? fitted(image))
            pagerOpacity = 0
            withAnimation(.smooth(duration: 0.32)) {
                hero?.rect = target
                backdrop = 0
            } completion: { close() }
        } else {
            // Nowhere to fly back to: fade out, carrying on down if it was being dragged.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { drag.translation = dragged }
            withAnimation(.easeOut(duration: 0.2)) {
                backdrop = 0
                pagerOpacity = 0
                if !reduceMotion, dragged.height > 0 { drag.translation.height = dragged.height + 80 }
            } completion: { close() }
        }
    }

    private func dragChanged(_ translation: CGSize) {
        if !drag.active { drag.active = true }
        drag.translation = translation
    }

    private func dragEnded(_ translation: CGSize, _ velocity: CGSize) {
        guard drag.active else { return }
        if ViewerDismiss.closes(dy: translation.height, velocityY: velocity.height, height: bounds.height) {
            closeViewer(from: draggedRect(translation))
        } else {
            withAnimation(.spring(duration: 0.3, bounce: 0.15)) { drag.translation = .zero }
            drag.active = false
        }
    }

    /// Where the photo is drawn while dragged: fitted, shrunk about its centre, moved.
    private func draggedRect(_ translation: CGSize) -> CGRect? {
        guard let image = picture(current) else { return nil }
        let fit = fitted(image)
        let scale = ViewerDismiss.scale(dy: translation.height, height: bounds.height)
        let size = CGSize(width: fit.width * scale, height: fit.height * scale)
        return CGRect(x: fit.midX + translation.width - size.width / 2, y: fit.midY + translation.height - size.height / 2,
                      width: size.width, height: size.height)
    }

    // MARK: Chrome

    private func topBar(_ item: EvidenceItem) -> some View {
        VStack(spacing: 10) {
            HStack {
                CircleButton(symbol: "xmark", label: "Close") { closeViewer() }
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

    /// Re-hashes the file and checks its Content Credentials off the main thread; the badge
    /// says it is checking until then, and the result is kept for the session. Checks run one
    /// at a time, and one for a page already swiped past before its turn is skipped; one
    /// finished after the page was swiped past is still kept.
    private func check(_ id: UUID) async {
        guard checks[id] == nil, let item = model.items.first(where: { $0.id == id }) else { return }
        let started = ContinuousClock.now
        let result = await IntegrityChecker.shared.check(url: model.mediaURL(for: item), mimeType: item.mimeType,
                                                         expectedSHA256: item.sha256)
        guard let result else { return }
        PerfLog.duration("check \(item.mimeType)", .now - started)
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
        if next == nil { closeViewer() }
    }
}

/// Keeps VoiceOver to the viewer. It is presented over the library without hiding it (so
/// the library shows as the viewer opens and closes), so while it is up, what is behind it
/// (the library sheet, the camera) is hidden from accessibility, and shown again when it goes.
private struct ModalForAccessibility: UIViewRepresentable {
    final class Marker: UIView {
        private var behind: [UIView] = []

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { return }
            // The presentation's container right under the window; the rest are behind it.
            var container: UIView = self
            while let parent = container.superview, parent !== window { container = parent }
            container.accessibilityViewIsModal = true
            for view in window.subviews where view !== container && !view.accessibilityElementsHidden {
                view.accessibilityElementsHidden = true
                behind.append(view)
            }
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            guard newWindow == nil else { return }
            for view in behind { view.accessibilityElementsHidden = false }
            behind = []
        }
    }

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.isAccessibilityElement = false
        return marker
    }

    func updateUIView(_ view: Marker, context: Context) {}
}

/// The black behind the photo, fading as the photo is dragged down. Its own view, so only it
/// redraws as the finger moves.
private struct ViewerBackdrop: View {
    let drag: ViewerDrag
    let height: CGFloat
    let opacity: Double

    var body: some View {
        Color.black.opacity(opacity * ViewerDismiss.backgroundOpacity(dy: drag.translation.height, height: height))
    }
}

/// Moves and shrinks the page showing with the finger while it drags the viewer down. Other
/// pages don't read the drag, so they don't redraw.
private struct FollowsDrag: ViewModifier {
    let drag: ViewerDrag
    let height: CGFloat
    let applies: Bool

    func body(content: Content) -> some View {
        let translation = applies ? drag.translation : .zero
        content
            .scaleEffect(ViewerDismiss.scale(dy: translation.height, height: height))
            .offset(translation)
    }
}

/// The swipe down that closes the viewer, as a UIKit pan so it can decide before the pager
/// or a zoomed photo takes the touch: it starts only on a mostly downward drag with one
/// finger, and the scroll views wait for it to fail first.
private struct DismissPan: UIGestureRecognizerRepresentable {
    var allowed: Bool
    let changed: (CGSize) -> Void
    let ended: (_ translation: CGSize, _ velocity: CGSize) -> Void

    func makeUIGestureRecognizer(context: Context) -> DownwardPan {
        let pan = DownwardPan()
        pan.maximumNumberOfTouches = 1
        pan.allowed = allowed
        return pan
    }

    func updateUIGestureRecognizer(_ pan: DownwardPan, context: Context) { pan.allowed = allowed }

    func handleUIGestureRecognizerAction(_ pan: DownwardPan, context: Context) {
        let t = pan.translation(in: pan.view)
        switch pan.state {
        case .began, .changed:
            changed(CGSize(width: t.x, height: t.y))
        case .ended:
            let v = pan.velocity(in: pan.view)
            ended(CGSize(width: t.x, height: t.y), CGSize(width: v.x, height: v.y))
        case .cancelled, .failed:
            ended(.zero, .zero)
        default:
            break
        }
    }
}

final class DownwardPan: UIPanGestureRecognizer {
    var allowed = true
    private var start: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard allowed, (event.allTouches?.count ?? 0) <= 1, let touch = touches.first else {
            state = .failed
            return
        }
        start = touch.location(in: view?.window)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible, let start, let point = touches.first?.location(in: view?.window) {
            let dx = point.x - start.x, dy = point.y - start.y
            // Decide within a few points, before the pager would have started.
            if hypot(dx, dy) >= 6, !ViewerDismiss.starts(dx: dx, dy: dy) {
                state = .failed
                return
            }
        }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        super.reset()
        start = nil
    }

    /// The pager and a zoomed photo wait to see whether this is a swipe down.
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        if other is UIPanGestureRecognizer, other.view is UIScrollView { return true }
        return super.shouldBeRequiredToFail(by: other)
    }
}

/// One item, full screen.
private struct GalleryPage: View {
    let item: EvidenceItem
    let images: ViewerImages
    let active: Bool
    let chrome: Bool
    let onTap: () -> Void
    let onZoom: (Bool) -> Void
    @Environment(AppModel.self) private var model
    @State private var playback: PlayerModel?
    @State private var peaks: [Float] = []

    var body: some View {
        Group {
            switch item.kind {
            case .photo:
                ZoomableImage(url: model.mediaURL(for: item), id: item.id, images: images, active: active,
                              onTap: onTap, onZoom: onZoom)
            case .video:
                ZStack(alignment: .bottom) {
                    Color.black.contentShape(Rectangle()).onTapGesture(perform: onTap)
                    // The grid's frame until the video draws its own, so a swipe shows a picture.
                    if let poster = ThumbnailCache.shared.cached(item.id) {
                        Image(uiImage: poster).resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    if let playback {
                        VideoSurface(player: playback.player, background: .clear).allowsHitTesting(false)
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
///
/// Shows the sharpest picture to hand: a sharper decode made once zoomed past the screen, the
/// screen-sized one, or the grid's thumbnail while that decodes.
struct ZoomableImage: View {
    let url: URL
    /// With `images`: the viewer's shared, prefetched decodes. Without: this view decodes its own.
    var id: UUID?
    var images: ViewerImages?
    /// False while another page is showing: the photo goes back to fit.
    var active = true
    var onTap: (() -> Void)?
    var onZoom: ((Bool) -> Void)?
    @Environment(\.displayScale) private var displayScale
    @State private var own: UIImage?
    @State private var detail: UIImage?
    @State private var wantsDetail = false
    @State private var zoomed = false

    /// The longest side decoded once zoomed in: full detail for most photos, without holding a
    /// 48 MP bitmap in memory.
    static let detailPixels = 6000

    var body: some View {
        let screen = id.flatMap { images?.ready[$0] } ?? own
        let shown = detail ?? screen ?? id.flatMap { ThumbnailCache.shared.cached($0) }
        GeometryReader { geo in
            ZStack {
                Color.black
                if let shown {
                    ZoomingImageView(image: shown, active: active, onTap: onTap, zoomed: $zoomed) { zoom, fitted in
                        guard detail == nil else { return }
                        let decoded = screen ?? shown
                        let pixels = CGSize(width: decoded.size.width * decoded.scale, height: decoded.size.height * decoded.scale)
                        if ViewerZoom.needsDetail(zoom: zoom, fittedPoints: fitted, scale: displayScale, decodedPixels: pixels) {
                            wantsDetail = true
                        }
                    }
                    .accessibilityLabel("Photo")
                    .accessibilityValue(zoomed ? "Zoomed in" : "")
                } else {
                    ProgressView()
                }
            }
            .task(id: url) {
                // Standalone (not in the viewer): decode its own at screen size.
                guard images == nil, own == nil else { return }
                let size = geo.size, scale = displayScale
                own = await MediaWorkGate.viewer.run { ScreenImage.decode(url, fitting: size, scale: scale) }
            }
        }
        .clipped()
        .onChange(of: zoomed) { _, zoomed in onZoom?(zoomed) }
        .task(id: wantsDetail) {
            // Full detail only once zoomed past what the screen-sized decode holds.
            guard wantsDetail, detail == nil else { return }
            let url = url, pixels = Self.detailPixels
            if let full = await MediaWorkGate.viewer.run({ ScreenImage.decode(url, maxPixel: pixels) }) { detail = full }
        }
        .onChange(of: active) { _, active in
            // Swiped away: back to fit, and the big decode is let go.
            if !active { wantsDetail = false; detail = nil }
        }
    }
}

/// The scroll view behind `ZoomableImage`. The image view is laid out at the aspect-fit size
/// for zoom 1 and centred; zoom scales it from there.
struct ZoomingImageView: UIViewRepresentable {
    let image: UIImage
    var active = true
    var onTap: (() -> Void)?
    @Binding var zoomed: Bool
    /// After a zoom settles: the zoom scale and the photo's fitted size at zoom 1, in points.
    var onZoomEnd: ((CGFloat, CGSize) -> Void)?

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
        if let old = view.imageView.image, old !== image {
            // A sharper version of the same photo keeps zoom and position; a thumbnail cropped
            // differently from the photo (a RAW's preview) is laid out again.
            view.imageView.image = image
            let oldAspect = old.size.width / max(old.size.height, 1)
            let newAspect = image.size.width / max(image.size.height, 1)
            if abs(oldAspect - newAspect) > 0.01 { view.relayout() }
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

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            guard let zoom = scrollView as? ZoomScrollView else { return }
            parent.onZoomEnd?(scale, zoom.fittedSize)
        }

        @objc func singleTap() { parent.onTap?() }

        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? ZoomScrollView else { return }
            if view.zoomScale > 1.01 {
                view.setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: view.imageView)
                view.zoom(to: ViewerZoom.rect(around: point, bounds: view.bounds.size, zoom: 2.5), animated: true)
            }
        }
    }
}

final class ZoomScrollView: UIScrollView {
    let imageView = UIImageView()
    private var laidOutFor: CGSize = .zero
    /// The photo's size at zoom 1, in points.
    private(set) var fittedSize: CGSize = .zero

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
        fittedSize = imageView.frame.size
        contentSize = imageView.frame.size
        centre()
    }

    /// Lays the photo out again from fit, for a picture of a different shape.
    func relayout() {
        laidOutFor = .zero
        setNeedsLayout()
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
