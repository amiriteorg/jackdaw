import JackdawKit
import SwiftUI
import UIKit.UIGestureRecognizerSubclass
@preconcurrency import VisionKit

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

/// Files handed to the share sheet together.
struct ShareItems: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// Full-screen viewer across the library in its current order and filter: swipe between
/// items, a filmstrip to scrub, and the file checked against its record as each one opens.
/// Swipe up (or Details) for an item's facts; filter, search, select and play a slideshow
/// without leaving it.
///
/// Opens out of the grid cell tapped and closes back into the cell of the item showing (a
/// cross-fade with Reduce Motion, or when that cell is off screen); the controls fade in with
/// the flight. Photos show the grid's thumbnail at once and sharpen to a screen-sized decode
/// made off the main thread; the neighbours are decoded ahead. Swipe down to close.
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
    /// The controls' opacity: 0 until the viewer opens, fading in with the flight from the grid.
    @State private var chromeShown: Double = 0
    @State private var showInfo = false
    @State private var showFilters = false
    @State private var covering: EvidenceItem?
    @State private var trimming: EvidenceItem?
    @State private var rotating: EvidenceItem?
    @State private var confirmDelete = false
    @State private var confirmBatchDelete = false
    @State private var shareURL: URL?
    @State private var shareItems: ShareItems?
    @State private var exporting = false
    @State private var actionError: String?
    @State private var checks = ViewerChecks()
    @State private var commands = ViewerCommands()
    @State private var filter = GalleryFilter()
    /// Checks the items not yet checked while a signature filter is on.
    @State private var checkingAll: Task<Void, Never>?
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var slideshow: Task<Void, Never>?
    @State private var showHistogram = false
    @State private var photoCommand: PhotoCommand?
    @State private var commandCount = 0
    /// A short note over the viewer, and whether it reports something done (a check mark).
    @State private var toast: String?
    @State private var toastDone = true
    /// Where the bars end (global), so pages keep their controls clear of them.
    @State private var topBarBottom: CGFloat = 120
    @State private var bottomBarTop: CGFloat?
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

    /// Room the bars take at the top and bottom of the screen.
    private var insets: EdgeInsets {
        let bottom = bottomBarTop.map { max(0, bounds.maxY - $0) } ?? 150
        return EdgeInsets(top: max(0, topBarBottom - bounds.minY), leading: 0, bottom: bottom, trailing: 0)
    }

    var body: some View {
        ZStack {
            GeometryReader { geo in
                ZStack {
                    ViewerBackdrop(drag: drag, height: geo.size.height, opacity: backdrop)
                    // Under the flying picture the pages are all but transparent, not hidden: UIKit
                    // skips views under 1 % for touches, and a swipe or double-tap made while the
                    // controls fade in must reach the page.
                    pager(width: geo.size.width, height: geo.size.height)
                        .opacity(stage == .opening ? max(pagerOpacity, 0.012) : pagerOpacity)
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

            // Hidden controls leave the hierarchy, so VoiceOver can't land on them either.
            if let item, chrome {
                chromeLayer(item)
                    .opacity(drag.active ? 0 : chromeShown)
                    // Usable from the moment they show, while the flight is still landing.
                    .allowsHitTesting(!drag.active && stage != .closing)
                    .transition(.opacity)
            }
            if let toast {
                VStack {
                    Chip(toast, symbol: toastDone ? "checkmark" : nil, mono: false)
                        .accessibilityIdentifier("viewer.toast")
                        .padding(.top, insets.top + Theme.Space.s)
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .motion(.feedback, value: drag.active)
        // Only the viewer is read out, not the library still drawn behind it.
        .background(ModalForAccessibility())
        .statusBarHidden(!chrome || stage != .shown)
        .preferredColorScheme(.dark)
        .accessibilityAction(.escape) { selecting ? stopSelecting() : closeViewer() }
        .onChange(of: model.items, initial: true) { refreshItems() }
        .onChange(of: scrolled) { _, id in if let id, id != current { current = id } }
        .onChange(of: current) { _, id in
            PerfLog.mark("swipe")
            if !items.contains(where: { $0.id == id }) { refreshItems() }
        }
        .onChange(of: filter) { old, new in filterChanged(from: old, to: new) }
        .task(id: current) { await opened(current) }
        .onDisappear {
            images.clear()
            slideshow?.cancel()
            checkingAll?.cancel()
            PerfLog.beginFrames("grid")
        }
        .sheet(isPresented: $showInfo) {
            ViewerInfoPanel(id: current, checks: checks, commands: commands)
        }
        .sheet(isPresented: $showFilters) {
            ViewerFilterSheet(filter: $filter, folders: model.folders, shown: matchCount, unchecked: unchecked)
        }
        .fullScreenCover(item: $covering) { item in
            CoverAreasView(item: item) { copy in current = copy.id }
        }
        .fullScreenCover(item: $rotating) { item in
            RotateCropView(item: item) { copy in
                current = copy.id
                showToast("Saved as a signed copy")
            }
        }
        .sheet(item: $trimming) { item in
            EditCopyView(item: item) { copy in current = copy.id }
        }
        .sheet(item: $shareURL, onDismiss: model.cleanUpTemporaryFiles) { url in ShareSheet(items: [url]) }
        .sheet(item: $shareItems, onDismiss: model.cleanUpTemporaryFiles) { share in ShareSheet(items: share.urls) }
        .confirmationDialog("Delete this item? The signed original is removed from this device.",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete([current]) } }
        }
        .confirmationDialog(selection.count == 1 ? "Delete 1 item? The signed original is removed from this device."
                                : "Delete \(selection.count) items? The signed originals are removed from this device.",
                            isPresented: $confirmBatchDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete(selection) } }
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
                                active: item.id == current && stage == .shown && covering == nil && rotating == nil,
                                chrome: chrome, insets: insets, commands: commands, photoCommand: photoCommand,
                                selected: selecting ? selection.contains(item.id) : nil,
                                onTap: { pageTapped(item.id) }, onZoom: { zoomed = $0 }, onToast: { showToast($0, done: $1) },
                                onCopy: { copy, note in
                                    current = copy.id
                                    showToast(note)
                                })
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
        .gesture(VerticalPan(allowed: !zoomed && stage == .shown && !selecting && slideshow == nil,
                             changed: dragChanged, ended: dragEnded, info: { showInfo = true }))
    }

    private func pageTapped(_ id: UUID) {
        if slideshow != nil { stopSlideshow(); return }
        if selecting { toggleSelected(id); return }
        withMotion(.control) { chrome.toggle() }
    }

    private func refreshItems() {
        let pool = model.items.filter { include($0) || seen.contains($0.id) || $0.id == current }
        items = filter.apply(pool, states: checks.signatures, keep: seen.union([current]))
    }

    /// How many items match the viewer's filter (the page kept on screen not counted).
    private var matchCount: Int {
        filter.apply(model.items.filter(include), states: checks.signatures).count
    }

    /// Unchecked items the signature filter is still waiting on.
    private var unchecked: Int {
        guard filter.signature != nil else { return 0 }
        return model.items.filter { include($0) && checks.state($0.id) == nil }.count
    }

    /// A new filter starts the viewer's list again from what matches, keeping the page
    /// showing when it still matches and moving to the newest match when it doesn't.
    private func filterChanged(from old: GalleryFilter, to new: GalleryFilter) {
        seen = []
        let matching = new.apply(model.items.filter(include), states: checks.signatures)
        if !matching.contains(where: { $0.id == current }), let first = matching.first { current = first.id }
        refreshItems()
        if old.signature != new.signature { checkAllForFilter() }
    }

    /// Checks, one at a time off the main thread, every item a signature filter has yet to
    /// see; each shows (or not) as its check lands.
    private func checkAllForFilter() {
        checkingAll?.cancel()
        guard filter.signature != nil else { checkingAll = nil; return }
        let targets = model.items.filter { include($0) && checks.state($0.id) == nil }.map(\.id)
        checkingAll = Task {
            for id in targets {
                guard !Task.isCancelled else { return }
                await check(id)
                refreshItems()
            }
            checkingAll = nil
        }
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

    /// The flight out of the grid and the controls fading in share one curve (`media`).
    private func open() {
        PerfLog.since("open", "open→first frame")
        PerfLog.mark("open")
        if !reduceMotion, flies(item), let start = cell(current), let image = picture(current) {
            hero = Hero(image: image, rect: start)
            withAnimation(Theme.Motion.media.animation) {
                hero?.rect = fitted(image)
                backdrop = 1
                chromeShown = 1
            } completion: {
                pagerOpacity = 1
                hero = nil
                stage = .shown
            }
        } else {
            withAnimation(Theme.Motion.reduced) {
                backdrop = 1
                pagerOpacity = 1
                chromeShown = 1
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
        slideshow?.cancel()
        slideshow = nil
        // Carry over how far the drag had faded the background, then let the drag go.
        backdrop *= ViewerDismiss.backgroundOpacity(dy: drag.translation.height, height: bounds.height)
        let dragged = drag.translation
        drag.translation = .zero
        drag.active = false
        if !reduceMotion, flies(item), let target = cell(current), let image = picture(current) {
            hero = Hero(image: image, rect: from ?? fitted(image))
            pagerOpacity = 0
            withAnimation(Theme.Motion.media.animation) {
                hero?.rect = target
                backdrop = 0
                chromeShown = 0
            } completion: { close() }
        } else {
            // Nowhere to fly back to: fade out, carrying on down if it was being dragged.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { drag.translation = dragged }
            withAnimation(Theme.Motion.reduced) {
                backdrop = 0
                pagerOpacity = 0
                chromeShown = 0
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
            withAnimation(Theme.Motion.panel.resolved(reduceMotion: reduceMotion)) { drag.translation = .zero }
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

    private func chromeLayer(_ item: EvidenceItem) -> some View {
        VStack(spacing: 0) {
            Group {
                if selecting { selectBar } else { topBar(item) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { topBarBottom = $0 }
            if showHistogram, item.kind == .photo, !selecting {
                HStack { HistogramOverlay(url: model.mediaURL(for: item)); Spacer() }
                    .padding(.horizontal, Theme.Space.l)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
            bottomBar(item)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { bottomBarTop = $0 }
        }
    }

    private func topBar(_ item: EvidenceItem) -> some View {
        VStack(spacing: Theme.Space.s) {
            HStack(spacing: 0) {
                IconButton(symbol: "xmark", label: "Close") { closeViewer() }
                Spacer()
                IconButton(symbol: filter.isActive ? "line.3.horizontal.decrease" : "magnifyingglass",
                           label: "Filter and search") { showFilters = true }
                moreMenu(item)
            }
            .overlay {
                // The title, centred on the screen: SF, the date and the time as the info
                // panel writes them.
                VStack(spacing: Theme.Space.xxs) {
                    Text(ViewerTime.date(item.createdAt))
                        .font(Theme.TypeScale.body.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                    Text(ViewerTime.time(item.createdAt))
                        .font(Theme.TypeScale.support.monospacedDigit())
                        .foregroundStyle(Theme.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 104)
            }
            HStack(spacing: Theme.Space.xs) {
                Button { showInfo = true } label: { stateChip(item) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows what was checked")
                if item.derivedFrom != nil {
                    Chip("COPY", tone: .quiet).accessibilityAddTraits(.isStaticText)
                }
                if filter.isActive {
                    let count = matchCount
                    Button { showFilters = true } label: {
                        Chip(count == 1 ? "1 shown" : "\(count) shown", symbol: "line.3.horizontal.decrease",
                             tone: .selected, mono: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(count == 1 ? "Filtered, 1 shown" : "Filtered, \(count) shown")
                    .accessibilityIdentifier("viewer.filtered")
                }
            }
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.top, Theme.Space.xs)
        .padding(.bottom, Theme.Space.l)
        .background(LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    /// One chip for the signature state, the same words as before.
    private func stateChip(_ item: EvidenceItem) -> some View {
        let state = checks.state(item.id)
        let text: String = switch state {
        case .intact: "INTACT"
        case .altered: "ALTERED"
        case .unchecked: "CAN'T CHECK"
        case .changedBeforeSigning: "CHANGED BEFORE SIGNING"
        case .unknown, nil: "CHECKING"
        }
        let tone: Chip.Tone = switch state {
        case .intact: .intact
        case .altered: .live
        case .unchecked, .changedBeforeSigning: .attention
        case .unknown, nil: .quiet
        }
        return Chip(text, symbol: state == nil ? "circle.dotted" : nil, tone: tone)
    }

    private func moreMenu(_ item: EvidenceItem) -> some View {
        Menu {
            Button { startSelecting() } label: { Label("Select", systemImage: "checkmark.circle") }
            if items.contains(where: { $0.kind == .photo }) {
                Button { startSlideshow() } label: { Label("Slideshow", systemImage: "play.rectangle") }
            }
            if item.kind == .photo {
                Section("Photo") {
                    Toggle(isOn: Binding(get: { showHistogram }, set: { on in withMotion(.control) { showHistogram = on } })) {
                        Label("Histogram", systemImage: "chart.bar.xaxis")
                    }
                    Button { send(.actualSize, to: item) } label: { Label("Actual pixels (100%)", systemImage: "1.magnifyingglass") }
                    Button { send(.copySubject, to: item) } label: { Label("Copy subject", systemImage: "person.crop.rectangle") }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .frame(width: 44, height: 44)
                .glass(Circle(), interactive: true)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More")
    }

    private func send(_ action: PhotoCommand.Action, to item: EvidenceItem) {
        commandCount += 1
        photoCommand = PhotoCommand(item: item.id, action: action, token: commandCount)
    }

    private func bottomBar(_ item: EvidenceItem) -> some View {
        VStack(spacing: Theme.Space.s) {
            Filmstrip(items: items, current: $current, selection: selecting ? $selection : nil)
            HStack(spacing: 0) {
                if selecting { selectActions } else { actions(item) }
            }
            .padding(.horizontal, Theme.Space.l)
        }
        .padding(.top, Theme.Space.xl)
        .padding(.bottom, Theme.Space.xs)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    /// Icons only, as in Photos; each says its name to VoiceOver and in the large content viewer.
    @ViewBuilder private func actions(_ item: EvidenceItem) -> some View {
        Menu {
            if item.kind != .log {
                Button { Task { await shareClean(item) } } label: {
                    Label("Clean copy (no location or device)", systemImage: "eye.slash")
                }
            }
            Section {
                Button { shareURL = model.mediaURL(for: item) } label: { Label("Original file", systemImage: "doc") }
                Button { Task { await export([item]) } } label: { Label("Signed bundle (zip)", systemImage: "archivebox") }
            } header: {
                Text("Send these as files (AirDrop, Files, Mail). Messaging and social apps often re-encode media and drop its credentials.")
            }
        } label: {
            BarIcon(symbol: exporting ? "hourglass" : "square.and.arrow.up", label: "Share")
        }
        .disabled(exporting)
        Spacer(minLength: 0)
        Button { Task { await model.star([item.id], !item.isStarred) } } label: {
            BarIcon(symbol: item.isStarred ? "star.fill" : "star", label: item.isStarred ? "Unstar" : "Star")
        }
        Spacer(minLength: 0)
        Button { showInfo = true } label: { BarIcon(symbol: "info.circle", label: "Details") }
        Spacer(minLength: 0)
        switch item.kind {
        case .photo:
            Button { covering = item } label: { BarIcon(symbol: "rectangle.dashed.badge.record", label: "Hide areas") }
            Spacer(minLength: 0)
            Button { rotating = item } label: { BarIcon(symbol: "crop.rotate", label: "Rotate and crop") }
            Spacer(minLength: 0)
        case .audio, .video:
            let editable = item.mimeType == MediaFormat.wav.mimeType || item.mimeType == MediaFormat.quickTime.mimeType
            Button { trimming = item } label: { BarIcon(symbol: "scissors", label: "Trim") }
                .disabled(!editable)
                .opacity(editable ? 1 : 0.3)
            Spacer(minLength: 0)
        case .log:
            EmptyView()
        }
        FolderMenu(ids: [item.id]) { BarIcon(symbol: item.folder == nil ? "folder" : "folder.fill", label: "Folder") }
        Spacer(minLength: 0)
        Button(role: .destructive) { confirmDelete = true } label: { BarIcon(symbol: "trash", label: "Delete") }
    }

    // MARK: Select

    private var selectBar: some View {
        let all = !items.isEmpty && selection.isSuperset(of: items.map(\.id))
        return HStack {
            Button("Done") { stopSelecting() }
                .font(Theme.TypeScale.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
            Spacer()
            Text(selection.isEmpty ? "Select items" : "\(selection.count) selected")
                .font(Theme.TypeScale.headline)
                .foregroundStyle(Theme.primary)
                .accessibilityIdentifier("viewer.selectedCount")
            Spacer()
            Button(all ? "Select none" : "Select all") {
                selection = all ? [] : Set(items.map(\.id))
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .foregroundStyle(Theme.primary)
        .padding(.horizontal, Theme.Space.l)
        .padding(.top, Theme.Space.xs)
        .padding(.bottom, Theme.Space.l)
        .background(LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    @ViewBuilder private var selectActions: some View {
        let chosen = items.filter { selection.contains($0.id) }
        let allStarred = !chosen.isEmpty && chosen.allSatisfy(\.isStarred)
        Button { shareItems = ShareItems(urls: chosen.map { model.mediaURL(for: $0) }) } label: {
            BarIcon(symbol: "square.and.arrow.up", label: "Share selected")
        }
        .disabled(chosen.isEmpty)
        Spacer(minLength: 0)
        Button { Task { await export(chosen) } } label: {
            BarIcon(symbol: exporting ? "hourglass" : "archivebox", label: "Export selected")
        }
        .disabled(chosen.isEmpty || exporting)
        Spacer(minLength: 0)
        FolderMenu(ids: selection) { BarIcon(symbol: "folder", label: "File selected in a folder") }
        Spacer(minLength: 0)
        Button { Task { await model.star(selection, !allStarred) } } label: {
            BarIcon(symbol: allStarred ? "star.slash" : "star", label: allStarred ? "Unstar selected" : "Star selected")
        }
        .disabled(chosen.isEmpty)
        Spacer(minLength: 0)
        Button(role: .destructive) { confirmBatchDelete = true } label: { BarIcon(symbol: "trash", label: "Delete selected") }
            .disabled(chosen.isEmpty)
    }

    private func startSelecting() {
        stopSlideshow()
        selection = [current]
        withMotion(.control) { selecting = true; chrome = true }
    }

    private func stopSelecting() {
        withMotion(.control) { selecting = false }
        selection = []
    }

    private func toggleSelected(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    // MARK: Slideshow

    /// The photos from here on, each for three seconds, cross-fading; a tap stops it.
    private func startSlideshow() {
        stopSelecting()
        slideshow?.cancel()
        withMotion(.control) { chrome = false }
        UIAccessibility.post(notification: .announcement, argument: "Slideshow. Tap to stop.")
        slideshow = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let next = nextPhoto() else { break }
                withAnimation(Theme.Motion.exit.animation) { pagerOpacity = 0 }
                try? await Task.sleep(for: .seconds(Theme.Motion.exit.duration))
                guard !Task.isCancelled else { break }
                current = next
                withAnimation(Theme.Motion.exit.animation) { pagerOpacity = 1 }
            }
            if !Task.isCancelled { stopSlideshow() }
        }
    }

    private func nextPhoto() -> UUID? {
        guard let index = items.firstIndex(where: { $0.id == current }) else { return nil }
        return items[(index + 1)...].first { $0.kind == .photo }?.id
    }

    private func stopSlideshow() {
        guard let running = slideshow else { return }
        running.cancel()
        slideshow = nil
        pagerOpacity = 1
        withMotion(.control) { chrome = true }
    }

    // MARK: Actions

    private func showToast(_ text: String, done: Bool = true) {
        toastDone = done
        withMotion(.feedback) { toast = text }
        UIAccessibility.post(notification: .announcement, argument: text)
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            if toast == text { withMotion(.exit) { toast = nil } }
        }
    }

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

    /// Re-hashes the file and checks its Content Credentials off the main thread; the chip
    /// says it is checking until then, and the result (and the report, for the info panel)
    /// is kept for the session. Checks run one at a time, and one for a page already swiped
    /// past before its turn is skipped; one finished after the page was swiped past is kept.
    private func check(_ id: UUID) async {
        guard checks.state(id) == nil, let item = model.items.first(where: { $0.id == id }) else { return }
        let started = ContinuousClock.now
        let result = await IntegrityChecker.shared.inspect(url: model.mediaURL(for: item), mimeType: item.mimeType,
                                                           expectedSHA256: item.sha256)
        guard let result else { return }
        PerfLog.duration("check \(item.mimeType)", .now - started)
        checks.keep(id, verdict: result.verdict, report: result.report)
    }

    private func export(_ chosen: [EvidenceItem]) async {
        exporting = true
        defer { exporting = false }
        do { shareURL = try await model.exportBundle(chosen) } catch { actionError = error.localizedDescription }
    }

    /// Deletes `ids` and moves to the nearest item left, or closes when none is.
    private func delete(_ ids: Set<UUID>) async {
        let list = items
        guard let index = list.firstIndex(where: { $0.id == current }) else { return }
        let after = list[index...].first { !ids.contains($0.id) }
        let before = list[..<index].last { !ids.contains($0.id) }
        let next = (ids.contains(current) ? (after ?? before) : list[index])?.id
        if let next { current = next }
        await model.delete(ids)
        selection.subtract(ids)
        if selecting, selection.isEmpty { stopSelecting() }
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

/// The vertical swipes on a page, as a UIKit pan so it can decide before the pager or a
/// zoomed photo takes the touch: down closes the viewer (the page follows the finger), up
/// opens the info panel. It starts only on a mostly vertical drag with one finger, never on
/// something that scrolls vertically itself (a transcript, a long chart), and the scroll views
/// wait for it to fail first.
private struct VerticalPan: UIGestureRecognizerRepresentable {
    var allowed: Bool
    let changed: (CGSize) -> Void
    let ended: (_ translation: CGSize, _ velocity: CGSize) -> Void
    let info: () -> Void

    func makeUIGestureRecognizer(context: Context) -> VerticalSwipe {
        let pan = VerticalSwipe()
        pan.maximumNumberOfTouches = 1
        pan.allowed = allowed
        return pan
    }

    func updateUIGestureRecognizer(_ pan: VerticalSwipe, context: Context) { pan.allowed = allowed }

    func handleUIGestureRecognizerAction(_ pan: VerticalSwipe, context: Context) {
        let t = pan.translation(in: pan.view)
        let v = pan.velocity(in: pan.view)
        switch (pan.direction, pan.state) {
        case (.down, .began), (.down, .changed):
            changed(CGSize(width: t.x, height: t.y))
        case (.down, .ended):
            ended(CGSize(width: t.x, height: t.y), CGSize(width: v.x, height: v.y))
        case (.down, .cancelled), (.down, .failed):
            ended(.zero, .zero)
        case (.up, .ended):
            if ViewerInfoSwipe.opens(dy: t.y, velocityY: v.y) { info() }
        default:
            break
        }
    }
}

final class VerticalSwipe: UIPanGestureRecognizer {
    enum Direction { case undecided, down, up }
    var allowed = true
    private(set) var direction: Direction = .undecided
    private var start: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard allowed, (event.allTouches?.count ?? 0) <= 1, let touch = touches.first, !Self.inVerticalScroller(touch.view, below: view) else {
            state = .failed
            return
        }
        start = touch.location(in: view?.window)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible, let start, let point = touches.first?.location(in: view?.window) {
            let dx = point.x - start.x, dy = point.y - start.y
            // Decide within a few points, before the pager would have started.
            if hypot(dx, dy) >= 6 {
                if ViewerDismiss.starts(dx: dx, dy: dy) {
                    direction = .down
                } else if ViewerInfoSwipe.starts(dx: dx, dy: dy) {
                    direction = .up
                } else {
                    state = .failed
                    return
                }
            }
        }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        super.reset()
        start = nil
        direction = .undecided
    }

    /// The pager and a zoomed photo wait to see whether this is a vertical swipe.
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        if other is UIPanGestureRecognizer, let scroller = other.view as? UIScrollView, !Self.scrollsVertically(scroller) { return true }
        return super.shouldBeRequiredToFail(by: other)
    }

    /// A touch on something that scrolls up and down itself belongs to it.
    static func inVerticalScroller(_ hit: UIView?, below root: UIView?) -> Bool {
        var view = hit
        while let current = view, current !== root {
            if let scroller = current as? UIScrollView, scrollsVertically(scroller) { return true }
            view = current.superview
        }
        return false
    }

    static func scrollsVertically(_ scroller: UIScrollView) -> Bool {
        !(scroller is ZoomScrollView) && scroller.isScrollEnabled && scroller.contentSize.height > scroller.bounds.height + 1
    }
}

/// One item, full screen.
private struct GalleryPage: View {
    let item: EvidenceItem
    let images: ViewerImages
    let active: Bool
    let chrome: Bool
    let insets: EdgeInsets
    let commands: ViewerCommands
    let photoCommand: PhotoCommand?
    /// In select mode, whether this item is selected; nil otherwise.
    let selected: Bool?
    let onTap: () -> Void
    let onZoom: (Bool) -> Void
    let onToast: (String, Bool) -> Void
    let onCopy: (EvidenceItem, String) -> Void
    @Environment(AppModel.self) private var model
    @State private var playback: PlayerModel?
    @State private var copyError: String?

    var body: some View {
        Group {
            switch item.kind {
            case .photo:
                ZoomableImage(url: model.mediaURL(for: item), id: item.id, images: images, active: active,
                              onTap: onTap, onZoom: onZoom, command: photoCommand, liveText: true,
                              isRaw: item.mimeType == MediaFormat.dng.mimeType, chrome: chrome, insets: insets, onToast: onToast)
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
                            ViewerVideoControls(model: playback, url: model.mediaURL(for: item), markers: item.markers ?? [],
                                                saveFrame: { seconds, fps in await saveFrame(seconds, fps) })
                                .padding(.vertical, Theme.Space.s)
                                .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                                .padding(.bottom, insets.bottom)
                                .transition(.opacity)
                        }
                    }
                }
            case .audio:
                ZStack {
                    Color.black.contentShape(Rectangle()).onTapGesture(perform: onTap)
                    RecordingPlayerPanel(id: item.id, active: active, commands: commands, inline: true)
                        .padding(.top, insets.top)
                        .padding(.bottom, insets.bottom)
                }
            case .log:
                ZStack {
                    Color.black.contentShape(Rectangle()).onTapGesture(perform: onTap)
                    ScrollView {
                        NoiseLogChartView(url: model.mediaURL(for: item)).padding(.horizontal, Theme.Space.l)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .padding(.top, insets.top)
                    .padding(.bottom, insets.bottom)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(selected ? Theme.onPale : Theme.primary, selected ? Theme.eye : .clear)
                    .frame(width: 44, height: 44)
                    .padding(.top, insets.top)
                    .padding(.trailing, Theme.Space.l)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // Selection is said on the filmstrip; a value here would replace the page's own (a
        // photo's "Zoomed in").
        .onDisappear { playback?.stop() }
        .task(id: active) {
            guard active else { playback?.stop(); return }
            if item.kind == .video, playback == nil { playback = PlayerModel(url: model.mediaURL(for: item)) }
        }
        .onChange(of: commands.seek) { _, request in
            guard let request, request.item == item.id, let playback else { return }
            playback.seek(to: request.time)
            if !playback.isPlaying { playback.toggle() }
        }
        .alert("Couldn't save the frame", isPresented: Binding(get: { copyError != nil }, set: { if !$0 { copyError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(copyError ?? "") }
    }

    private func saveFrame(_ seconds: Double, _ fps: Double) async {
        do {
            let copy = try await model.makeFrameCopy(of: item, at: seconds, fps: fps)
            onCopy(copy, "Frame saved as a signed copy")
        } catch {
            copyError = error.localizedDescription
        }
    }
}

/// A photo with pinch to zoom, double-tap to zoom where tapped, and pan once zoomed, on a
/// UIScrollView: panning stops at the photo's edges, zoom follows the fingers, and the photo
/// stays inside its page. While not zoomed the scroll view has nothing to scroll, so swipes go
/// to the pager.
///
/// Shows the sharpest picture to hand: a sharper decode made once zoomed past the screen (a
/// RAW developed from its sensor data, said so on screen), the screen-sized one (a RAW's
/// embedded preview), or the grid's thumbnail while that decodes. In the viewer it also has
/// Live Text, zoom to actual pixels and copying the subject.
struct ZoomableImage: View {
    let url: URL
    /// With `images`: the viewer's shared, prefetched decodes. Without: this view decodes its own.
    var id: UUID?
    var images: ViewerImages?
    /// False while another page is showing: the photo goes back to fit.
    var active = true
    var onTap: (() -> Void)?
    var onZoom: ((Bool) -> Void)?
    /// The viewer's menu: actual pixels, copy subject.
    var command: PhotoCommand?
    /// Text and codes in the photo can be selected, copied and acted on (on this iPhone).
    var liveText = false
    var isRaw = false
    var chrome = true
    var insets = EdgeInsets()
    /// A note for the viewer to show, and whether it reports something done.
    var onToast: ((String, Bool) -> Void)?
    @Environment(\.displayScale) private var displayScale
    @State private var own: UIImage?
    @State private var detail: UIImage?
    /// The long side wanted for the sharper decode; 0 while the screen-sized one is enough.
    @State private var detailPixels = 0
    @State private var developing = false
    @State private var zoomed = false
    @State private var analysis: ImageAnalysis?
    /// The photo's own size in pixels, upright, from its header.
    @State private var original: CGSize = .zero
    @State private var actualSizeRequest = 0

    /// The longest side decoded once zoomed in: full detail for most photos, without holding a
    /// 48 MP bitmap in memory. Actual pixels asks for up to `actualPixelsLimit`.
    static let detailPixels = 6000
    static let actualPixelsLimit = 8192

    var body: some View {
        let screen = id.flatMap { images?.ready[$0] } ?? own
        let shown = detail ?? screen ?? id.flatMap { ThumbnailCache.shared.cached($0) }
        GeometryReader { geo in
            ZStack {
                Color.black
                if let shown {
                    ZoomingImageView(image: shown, active: active, onTap: onTap, zoomed: $zoomed, analysis: analysis,
                                     liveTextHidden: !chrome, actualSizeRequest: actualSizeRequest, original: original) { zoom, fitted in
                        let decoded = detail ?? screen ?? shown
                        let pixels = CGSize(width: decoded.size.width * decoded.scale, height: decoded.size.height * decoded.scale)
                        if ViewerZoom.needsDetail(zoom: zoom, fittedPoints: fitted, scale: displayScale, decodedPixels: pixels) {
                            detailPixels = max(detailPixels, Self.detailPixels)
                        }
                    }
                    .accessibilityLabel("Photo")
                    .accessibilityValue(zoomed ? "Zoomed in" : "")
                    .accessibilityActions {
                        // The text Live Text found, for VoiceOver (its selection is visual).
                        if let text = analysis?.transcript, !text.isEmpty {
                            Button("Copy text in photo") { UIPasteboard.general.string = text }
                        }
                    }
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
        .overlay(alignment: .topTrailing) {
            if isRaw, zoomed, chrome {
                RawStateChip(state: developing ? .developing : detail == nil ? .preview : .developed)
                    .padding(.top, insets.top)
                    .padding(.trailing, Theme.Space.l)
                    .transition(.opacity)
            }
        }
        .onChange(of: zoomed) { _, zoomed in onZoom?(zoomed) }
        .task(id: detailPixels) {
            // Full detail only once zoomed past what the screen-sized decode holds; a RAW is
            // developed from its sensor data here, not shown from its embedded preview.
            guard detailPixels > 0 else { return }
            if let detail, Int(max(detail.size.width, detail.size.height) * detail.scale) >= detailPixels { return }
            let url = url, pixels = detailPixels
            developing = isRaw
            defer { developing = false }
            if let full = await MediaWorkGate.viewer.run({ ScreenImage.decode(url, maxPixel: pixels) }) { detail = full }
        }
        .task(id: "\(url.path)|\(active)") {
            // The photo's own pixel size, from its header (no decode), for actual pixels.
            guard active, original == .zero else { return }
            let url = url
            original = await Task.detached(priority: .utility) { () -> CGSize in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
                else { return .zero }
                return ScreenImage.pixelSize(source)
            }.value
        }
        .task(id: "\(active)|\(screen != nil)") {
            // Live Text: analysed once the photo is showing and sharp, kept for a few photos.
            guard liveText, active, let screen, let id else {
                if !active { analysis = nil }
                return
            }
            try? await Task.sleep(for: .milliseconds(250))  // let a swipe settle first
            guard !Task.isCancelled else { return }
            analysis = await LiveText.shared.analysis(for: id, image: screen)
        }
        .onChange(of: command) { _, command in
            guard let command, command.item == id else { return }
            switch command.action {
            case .actualSize:
                detailPixels = max(detailPixels, min(Self.actualPixelsLimit, Int(max(original.width, original.height))))
                actualSizeRequest += 1
            case .copySubject:
                Task { await copySubject(from: detail ?? screen ?? shown) }
            }
        }
        .onChange(of: active) { _, active in
            // Swiped away: back to fit, and the big decode is let go.
            if !active { detailPixels = 0; detail = nil }
        }
    }

    /// Lifts the subject from the photo on this iPhone and puts it on the clipboard.
    private func copySubject(from image: UIImage?) async {
        guard let cg = image?.cgImage else { onToast?("No subject found", false); return }
        let box = UncheckedBox(cg)
        let lifted = await Task.detached(priority: .userInitiated) { SubjectLift.subject(of: box.value).map(UncheckedBox.init) }.value
        if let lifted {
            UIPasteboard.general.image = UIImage(cgImage: lifted.value)
            onToast?("Subject copied", true)
        } else {
            onToast?("No subject found", false)
        }
    }
}

/// The scroll view behind `ZoomableImage`. The image view is laid out at the aspect-fit size
/// for zoom 1 and centred; zoom scales it from there. Live Text sits on the image view.
struct ZoomingImageView: UIViewRepresentable {
    let image: UIImage
    var active = true
    var onTap: (() -> Void)?
    @Binding var zoomed: Bool
    var analysis: ImageAnalysis?
    var liveTextHidden = false
    /// Bumped to zoom to one photo pixel per screen pixel.
    var actualSizeRequest = 0
    var original: CGSize = .zero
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
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap(_:)))
        single.require(toFail: double)
        view.addGestureRecognizer(double)
        view.addGestureRecognizer(single)
        context.coordinator.lastActualRequest = actualSizeRequest
        context.coordinator.zoomTap = double
        return view
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if let old = view.imageView.image, old !== image {
            // A sharper version of the same photo keeps zoom and position; a thumbnail cropped
            // differently from the photo (a RAW's preview) is laid out again.
            view.imageView.image = image
            let oldAspect = old.size.width / max(old.size.height, 1)
            let newAspect = image.size.width / max(image.size.height, 1)
            if abs(oldAspect - newAspect) > 0.01 { view.relayout() }
        }
        if !active, view.zoomScale > 1 { view.setZoomScale(1, animated: false) }
        coordinator.attach(analysis, to: view.imageView, hidden: liveTextHidden)
        if actualSizeRequest != coordinator.lastActualRequest {
            coordinator.lastActualRequest = actualSizeRequest
            coordinator.zoomToActualPixels(view)
        }
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomingImageView
        var lastActualRequest = 0
        /// The double-tap that zooms; Live Text's own double-taps wait for it to fail, so a
        /// double-tap on text zooms, as in Photos (long-press selects text).
        weak var zoomTap: UITapGestureRecognizer?
        private var interaction: ImageAnalysisInteraction?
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

        /// Live Text on the image view: select and copy text, and act on what it detects
        /// (links, numbers, dates). No Look Up.
        func attach(_ analysis: ImageAnalysis?, to imageView: UIImageView, hidden: Bool) {
            guard LiveText.isSupported else { return }
            if analysis != nil, interaction == nil {
                let made = ImageAnalysisInteraction()
                made.preferredInteractionTypes = [.textSelection, .dataDetectors]
                imageView.addInteraction(made)
                imageView.isUserInteractionEnabled = true
                interaction = made
            }
            guard let interaction else { return }
            if interaction.analysis !== analysis {
                interaction.analysis = analysis
                interaction.preferredInteractionTypes = analysis == nil ? [] : [.textSelection, .dataDetectors]
            }
            interaction.setSupplementaryInterfaceHidden(hidden, animated: true)
            yieldDoubleTaps(in: imageView)
            // Live Text's own elements would turn the photo into a container and lose its zoom
            // value; VoiceOver gets the text as an action on the photo instead (ZoomableImage).
            imageView.accessibilityElementsHidden = true
        }

        /// Live Text adds its recognizers once it has an analysis, on the image view and views
        /// it places inside it: each double-tap among them waits for the zoom's to fail.
        private func yieldDoubleTaps(in view: UIView) {
            guard let zoomTap else { return }
            for case let tap as UITapGestureRecognizer in view.gestureRecognizers ?? []
            where tap !== zoomTap && tap.numberOfTapsRequired >= 2 {
                tap.require(toFail: zoomTap)
            }
            for subview in view.subviews { yieldDoubleTaps(in: subview) }
        }

        /// One photo pixel per screen pixel, about the middle of what is showing.
        func zoomToActualPixels(_ view: ZoomScrollView) {
            let fitted = view.fittedSize
            guard fitted.width > 0, parent.original.width > 0 else { return }
            let screenScale = view.window?.screen.scale ?? view.traitCollection.displayScale
            let scale = max(1, parent.original.width / (fitted.width * screenScale))
            view.maximumZoomScale = max(8, scale * 1.5)
            let centre = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: view.imageView)
            view.zoom(to: ViewerZoom.rect(around: centre, bounds: view.bounds.size, zoom: scale), animated: true)
        }

        @objc func singleTap(_ gesture: UITapGestureRecognizer) {
            // A tap on selected text or a detected link belongs to Live Text.
            if let interaction {
                let point = gesture.location(in: gesture.view)
                if interaction.hasActiveTextSelection || interaction.hasInteractiveItem(at: point) { return }
            }
            parent.onTap?()
        }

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

/// Thumbnails along the bottom, as in Photos: drag the strip and the item at its centre shows;
/// tap a thumbnail to go to it. The item showing is outlined. In select mode a tap picks.
private struct Filmstrip: View {
    let items: [EvidenceItem]
    @Binding var current: UUID
    /// The selection while selecting; nil otherwise.
    var selection: Binding<Set<UUID>>?
    @State private var centred: UUID?
    @State private var scrolling = false

    private static let size = CGSize(width: 32, height: 44)

    var body: some View {
        GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: Theme.Space.xxs) {
                    ForEach(items) { item in cell(item) }
                }
                .scrollTargetLayout()
            }
            // Room either side so the first and last can sit in the middle.
            .contentMargins(.horizontal, max(0, geo.size.width / 2 - Self.size.width / 2), for: .scrollContent)
            .scrollPosition(id: $centred, anchor: .center)
            .scrollTargetBehavior(.viewAligned)
            // A finger on the strip and the fling it leaves; never the strip moving to follow
            // the viewer, which would feed back into the viewer.
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { scrolling = true }
                if phase == .idle { scrolling = false }
            }
            .onChange(of: centred) { _, id in
                // Only a finger moving the strip moves the viewer; the viewer moving the strip
                // is the other way round.
                if scrolling, let id, id != current { current = id }
            }
            .onAppear { centred = current }
            .onChange(of: current) { _, id in
                guard !scrolling, centred != id else { return }
                withMotion(.control) { centred = id }
            }
        }
        .frame(height: Self.size.height)
    }

    private func cell(_ item: EvidenceItem) -> some View {
        let showing = item.id == current
        let picked = selection?.wrappedValue.contains(item.id) == true
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.thumb / 2, style: .continuous)
        return Thumbnail(item: item)
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.primary, lineWidth: showing ? 1.5 : 0))
            .overlay(alignment: .bottomTrailing) {
                if selection != nil {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(picked ? Theme.onPale : Theme.primary, picked ? Theme.eye : .clear)
                        .padding(2)
                        .accessibilityHidden(true)
                }
            }
            .opacity(selection != nil && !picked ? 0.6 : 1)
            .contentShape(Rectangle())
            .id(item.id)
            .onTapGesture {
                if let selection {
                    if picked { selection.wrappedValue.remove(item.id) } else { selection.wrappedValue.insert(item.id) }
                } else {
                    current = item.id
                }
            }
            .accessibilityLabel("\(item.kind.rawValue), \(Theme.clockTime(item.createdAt))")
            .accessibilityValue(selection == nil ? "" : picked ? "Selected" : "Not selected")
            .accessibilityAddTraits(showing ? [.isButton, .isSelected] : .isButton)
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

/// A bar action: an icon, no caption, as in Photos. Its name is what VoiceOver says and what
/// the large content viewer shows.
private struct BarIcon: View {
    let symbol: String
    let label: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .regular))
            .foregroundStyle(Theme.primary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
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
        case MediaFormat.svg.mimeType: "SVG noise log"
        default: item.mimeType
        }
    }
}
