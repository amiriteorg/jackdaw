import JackdawKit
import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<UUID>()
    @State private var editMode = EditMode.inactive
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var exportError: String?
    @State private var confirmDelete: Set<UUID>?
    @State private var path: [UUID] = []
    @State private var verifyURL: URL?
    /// The Verify a file pickers, opened from the tools menu.
    @State private var verifyFromFiles = false
    @State private var verifyFromPhotos = false
    @State private var showConnections = false
    @State private var showTools = false
    @State private var beWitness = false
    @State private var filter: Filter = .all
    @State private var query = ""
    @State private var folder: String?
    @State private var starredOnly = false
    @State private var gallery: GalleryStart?
    /// The item the viewer shows, so the grid can keep its cell in view to close back into.
    @State private var galleryItem: UUID?
    @State private var cellFrames = GallerySourceFrames()
    @AppStorage("libraryGrid") private var showGrid = false
    // Library tools: timeline, proof report, comparison (LibraryTools.swift).
    @State private var tool: LibraryTool?
    @AppStorage("exportProofReport") private var exportReport = false

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", photo = "Photo", video = "Video", audio = "Audio"
        var id: String { rawValue }
        var kind: EvidenceItem.Kind? {
            switch self {
            case .all: nil
            case .photo: .photo
            case .video: .video
            case .audio: .audio
            }
        }
    }

    private var visible: [EvidenceItem] {
        model.items.filter { item in
            (filter.kind == nil || item.kind == filter.kind) && (folder == nil || item.folder == folder)
                && (!starredOnly || item.isStarred) && matches(item)
        }
    }

    private func matches(_ item: EvidenceItem) -> Bool { Self.matches(item, query) }

    static func matches(_ item: EvidenceItem, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        // caseText: title, notes, transcript and text read from a photo.
        return [item.caseText, item.sha256, item.folder ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(q) }
    }

    /// Items grouped by calendar day, newest first.
    private var days: [(day: Date, items: [EvidenceItem])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: visible) { calendar.startOfDay(for: $0.createdAt) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.createdAt > $1.createdAt }) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if showGrid { grid } else { list }
            }
            .background(Theme.ground)
            .searchable(text: $query, prompt: "Notes, transcripts, hashes")
            .safeAreaInset(edge: .top) {
                VStack(spacing: 8) {
                    Picker("Type", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if !model.folders.isEmpty || model.items.contains(where: \.isStarred) || starredOnly {
                        FolderChips(folders: model.folders, selection: $folder, starredOnly: $starredOnly)
                    }
                    if !model.items.isEmpty { SequenceStatus(audit: SequenceAudit(items: model.items), totalBytes: model.items.reduce(0) { $0 + $1.byteCount }) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .background(Theme.ground)
            }
            .overlay {
                if model.items.isEmpty && model.pendingCount == 0 {
                    ContentUnavailableView {
                        Label("Nothing here yet", systemImage: "camera.aperture")
                    } description: {
                        Text("Photos, video and recordings appear here, signed when taken. To check a file someone sent you, use Verify a file.")
                    } actions: {
                        Button("Take a photo") { dismiss() }
                            .buttonStyle(PillButtonStyle())
                            .frame(maxWidth: 220)
                    }
                } else if visible.isEmpty && !model.items.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle(editMode.isEditing ? (selection.isEmpty ? "Select items" : "\(selection.count) selected") : "Library")
            // Inline: on iOS 26 the large title sat hidden behind the filter bar inset.
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in EvidenceDetailView(id: id) }
            .environment(\.editMode, $editMode)
            .toolbar {
                // Selecting: the leading slot selects all (or none) in place of Done, so the
                // bottom bar keeps to the actions and nothing is cut off.
                ToolbarItem(placement: .topBarLeading) {
                    if editMode.isEditing {
                        Button(selection.count == visible.count ? "Select none" : "Select all") {
                            selection = selection.count == visible.count ? [] : Set(visible.map(\.id))
                        }
                    } else {
                        Button("Done") { dismiss() }
                    }
                }
                // While selecting, the tools step aside, so the count has room.
                if !editMode.isEditing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            // Verify sits with the tools, so the bar keeps room for its title.
                            VerifyMenuItems(importing: $verifyFromFiles, showPhotos: $verifyFromPhotos)
                            Button { showConnections = true } label: {
                                Label("Connections", systemImage: "point.3.connected.trianglepath.dotted")
                            }
                            Button { showTools = true } label: {
                                Label("Pocket tools", systemImage: "wrench.and.screwdriver")
                            }
                            // Field tools: open straight on Pocket tools' stack.
                            Section {
                                Button { FieldTools.shared.open([.walkthroughs]); showTools = true } label: {
                                    Label("Walkthroughs", systemImage: "checklist")
                                }
                                Button { FieldTools.shared.open([.soundLevel]); showTools = true } label: {
                                    Label("Sound level", systemImage: "waveform.badge.magnifyingglass")
                                }
                            }
                            Button { tool = .timeline } label: {
                                Label("Timeline", systemImage: "calendar.day.timeline.leading")
                            }
                            Button {
                                tool = .report(items: visible, scope: ProofReportScope.library(folder: folder, kind: filter.kind,
                                                                                               starredOnly: starredOnly, query: query))
                            } label: {
                                Label("Proof report (PDF)", systemImage: "doc.text.magnifyingglass")
                            }
                            .disabled(visible.isEmpty)
                            Button { beWitness = true } label: {
                                Label("Be a witness", systemImage: "person.2.wave.2")
                            }
                        } label: {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                        }
                        .accessibilityLabel("Case tools")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showGrid.toggle() } label: { Image(systemName: showGrid ? "list.bullet" : "square.grid.3x3") }
                        .accessibilityLabel(showGrid ? "Show as list" : "Show as grid")
                }
                // An explicit toggle, not EditButton: a toolbar EditButton reads the navigation
                // stack's edit mode, not this list's, and on iOS 26 it toggled nothing visible.
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editMode.isEditing ? "Cancel" : "Select") {
                        withAnimation {
                            if editMode.isEditing { editMode = .inactive; selection = [] } else { editMode = .active }
                        }
                    }
                    .fontWeight(editMode.isEditing ? .semibold : .regular)
                    .disabled(model.items.isEmpty)
                }
                if editMode.isEditing {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button(role: .destructive) { confirmDelete = selection } label: { Image(systemName: "trash") }
                            .disabled(selection.isEmpty)
                            .accessibilityLabel("Delete selected")
                        FolderMenu(ids: selection) { Image(systemName: "folder") }
                            .accessibilityLabel("File selected in a folder")
                        Button { Task { await model.star(selection, !allStarred(selection)) } } label: {
                            Image(systemName: allStarred(selection) ? "star.slash" : "star")
                        }
                        .disabled(selection.isEmpty)
                        .accessibilityLabel(allStarred(selection) ? "Unstar selected" : "Star selected")
                        SelectionToolsMenu(selected: visible.filter { selection.contains($0.id) }, tool: $tool)
                        Spacer()
                        ExportMenu(count: selection.count, includeReport: $exportReport, exporting: exporting) {
                            Task { await export(model.items.filter { selection.contains($0.id) }) }
                        }
                    }
                }
            }
            .confirmationDialog(
                deletePrompt,
                isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    let ids = confirmDelete ?? []
                    Task { await model.delete(ids); selection.subtract(ids); if selection.isEmpty { editMode = .inactive } }
                }
            }
            .sheet(item: $exportURL, onDismiss: model.cleanUpTemporaryFiles) { url in ShareSheet(items: [url]) }
            .sheet(item: $verifyURL, onDismiss: model.cleanUpTemporaryFiles) { url in VerifyFileView(url: url) }
            .verifySources(importing: $verifyFromFiles, showPhotos: $verifyFromPhotos, target: $verifyURL)
            .sheet(isPresented: $showConnections) { CaseView() }
            .sheet(isPresented: $showTools) { PocketToolsView() }
            // The camera's walkthrough and noise log tags open the library on a field tool.
            .onAppear { if !FieldTools.shared.pending.isEmpty { showTools = true } }
            .libraryTools($tool)
            .sheet(isPresented: $beWitness) { BeWitnessSheet() }
            // Presented and removed without the system's slide: the viewer animates itself out
            // of the grid cell and back, with the library showing behind it.
            .fullScreenCover(item: $gallery) { start in
                let kind = filter.kind, folder = folder, query = query, starredOnly = starredOnly
                GalleryView(include: { item in
                    (kind == nil || item.kind == kind) && (folder == nil || item.folder == folder)
                        && (!starredOnly || item.isStarred) && Self.matches(item, query)
                }, current: Binding(get: { galleryItem ?? start.id }, set: { galleryItem = $0 }),
                   sources: cellFrames, close: { withoutAnimation { gallery = nil; galleryItem = nil } })
                .presentationBackground(.clear)
            }
            .onChange(of: model.folders) { _, folders in if let f = folder, !folders.contains(f) { folder = nil } }
            // Actions apply to what is selected and showing: drop picks hidden by a filter.
            .onChange(of: visible.map(\.id)) { _, ids in selection.formIntersection(ids) }
            .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(exportError ?? "") }
            .refreshable { await model.processInbox(); await model.reload() }
        }
        // Export copies whose share sheet never showed (the library closed first) go now.
        // Closing the library locks it again: the PIN opens it once, not until the app leaves.
        .onDisappear { model.cleanUpTemporaryFiles(); model.appLock.relock() }
    }

    // Selection only while editing; otherwise rows navigate normally.
    private var list: some View {
            List(selection: editMode.isEditing ? $selection : nil) {
                if model.pendingCount > 0 {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("\(model.pendingCount) waiting to be signed").font(.subheadline)
                        }
                        if let error = model.lastSigningError {
                            Text(error).font(.caption).foregroundStyle(Theme.live)
                        }
                    } footer: {
                        Text("Signing needs the device unlocked. Captures are kept safely until then.")
                    }
                }
                ForEach(days, id: \.day) { group in
                    Section {
                        ForEach(group.items) { item in
                            NavigationLink(value: item.id) { EvidenceRow(item: item) }
                                .listRowBackground(Theme.surface)
                                .swipeActions(edge: .leading) {
                                    Button { Task { await model.star([item.id], !item.isStarred) } } label: {
                                        Label(item.isStarred ? "Unstar" : "Star", systemImage: item.isStarred ? "star.slash" : "star.fill")
                                    }
                                    .tint(Theme.attention)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) { confirmDelete = [item.id] } label: { Label("Delete", systemImage: "trash") }
                                    Button { Task { await export([item]) } } label: { Label("Export", systemImage: "square.and.arrow.up") }
                                        .tint(Theme.raised)
                                }
                        }
                    } header: {
                        DayHeader(day: group.day, items: group.items)
                    }
                }
            }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    private var grid: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if model.pendingCount > 0 {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("\(model.pendingCount) waiting to be signed").font(.subheadline)
                    }
                    .padding(.horizontal, 16)
                }
                ForEach(days, id: \.day) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        DayHeader(day: group.day, items: group.items)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 16)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 3)], spacing: 3) {
                            ForEach(group.items) { item in
                                let chosen = selection.contains(item.id)
                                Button {
                                    if editMode.isEditing {
                                        if chosen { selection.remove(item.id) } else { selection.insert(item.id) }
                                    } else {
                                        PerfLog.mark("open")
                                        PerfLog.beginFrames("viewer")
                                        galleryItem = item.id
                                        withoutAnimation { gallery = GalleryStart(id: item.id) }
                                    }
                                } label: {
                                    GridCell(item: item, selecting: editMode.isEditing, selected: chosen)
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cellFrames.cells[item.id] = $0 }
                                .onScrollVisibilityChange(threshold: 0.95) { shown in
                                    if shown { cellFrames.visible.insert(item.id) } else { cellFrames.visible.remove(item.id) }
                                }
                                .accessibilityAddTraits(chosen ? .isSelected : [])
                                .contextMenu {
                                    Button { path.append(item.id) } label: { Label("Details", systemImage: "info.circle") }
                                    Button { Task { await model.star([item.id], !item.isStarred) } } label: {
                                        Label(item.isStarred ? "Unstar" : "Star", systemImage: item.isStarred ? "star.slash" : "star")
                                    }
                                    Button { Task { await export([item]) } } label: { Label("Export", systemImage: "square.and.arrow.up") }
                                    Button(role: .destructive) { confirmDelete = [item.id] } label: { Label("Delete", systemImage: "trash") }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 8)
        }
        // While the viewer is open, keep the cell of the item it shows in view, so closing
        // flies back into it.
        .onChange(of: galleryItem) { _, id in
            guard let id, gallery != nil, !cellFrames.visible.contains(id) else { return }
            proxy.scrollTo(id, anchor: .center)
        }
        }
        .onAppear { PerfLog.beginFrames("grid") }
        .onDisappear { PerfLog.endFrames() }
    }

    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    private func allStarred(_ ids: Set<UUID>) -> Bool {
        let chosen = model.items.filter { ids.contains($0.id) }
        return !chosen.isEmpty && chosen.allSatisfy(\.isStarred)
    }

    private var deletePrompt: String {
        let count = confirmDelete?.count ?? 0
        return "Delete \(count == 1 ? "this item" : "\(count) items")? The signed originals are removed from this device. Exported bundles are not affected."
    }

    private func export(_ items: [EvidenceItem]) async {
        guard !items.isEmpty else { return }
        exporting = true
        defer { exporting = false }
        do { exportURL = try await model.exportBundle(items, proofReport: exportReport) } catch { exportError = error.localizedDescription }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

private struct DayHeader: View {
    let day: Date
    let items: [EvidenceItem]

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text("\(items.count)").monospacedDigit()
        }
    }

    private var label: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated).year())
    }
}

struct EvidenceRow: View {
    let item: EvidenceItem
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Thumbnail(item: item)
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                if let duration = item.duration {
                    Text(CaptureScreen.clock(duration))
                        .accessibilityLabel(CaptureScreen.spoken(duration))
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 3).padding(.vertical, 1)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 2))
                        .padding(2)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                // At accessibility sizes the format drops under the time instead of
                // squeezing it.
                let tags = Group {
                    Text(formatLabel).font(.caption2.weight(.semibold).monospaced()).foregroundStyle(Theme.secondary)
                    if item.derivedFrom != nil {
                        Text("COPY").font(.caption2.weight(.semibold).monospaced()).foregroundStyle(Theme.attention)
                    }
                }
                if typeSize.isAccessibilitySize {
                    Theme.clockText(Theme.clockTime(item.createdAt), size: 17).foregroundStyle(Theme.primary)
                    HStack(spacing: 6) { tags }
                } else {
                    HStack(spacing: 6) {
                        Theme.clockText(Theme.clockTime(item.createdAt), size: 17).foregroundStyle(Theme.primary)
                        tags
                    }
                }
                Text(subtitle)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                if !item.notes.isEmpty {
                    Text(item.notes).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            StatusGlyphs(item: item)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var formatLabel: String {
        switch item.mimeType {
        case MediaFormat.dng.mimeType: "DNG"
        case MediaFormat.jpeg.mimeType: "JPEG"
        case MediaFormat.quickTime.mimeType: "MOV"
        case MediaFormat.wav.mimeType: "WAV"
        case MediaFormat.svg.mimeType: "Noise log"
        default: item.mimeType
        }
    }

    private var subtitle: String {
        let size = ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file)
        let place = item.folder.map { " · \($0)" } ?? ""
        return "\(item.sha256.prefix(8).uppercased()) · \(size)\(place)"
    }
}

/// Status at a glance: signed, timestamped, transcribed, marked, exported.
struct StatusGlyphs: View {
    let item: EvidenceItem

    var body: some View {
        HStack(spacing: 5) {
            if item.isStarred { glyph("star.fill", Theme.attention, "Starred") }
            if let marks = item.markers, !marks.isEmpty {
                Label("\(marks.count)", systemImage: "flag.fill").labelStyle(.titleAndIcon)
                    .font(.caption2.monospacedDigit()).foregroundStyle(Theme.attention)
                    .accessibilityLabel(marks.count == 1 ? "1 marker" : "\(marks.count) markers")
            }
            if item.transcript != nil { glyph("text.quote", .secondary, "Transcribed") }
            if item.custody.contains(where: { $0.action == .exported }) { glyph("arrow.up.forward.square", .secondary, "Exported") }
            glyph(item.signature.timestamped ? "clock.badge.checkmark" : "clock", item.signature.timestamped ? Theme.intact : Theme.tertiary,
                  item.signature.timestamped ? "Trusted timestamp" : "No trusted timestamp")
        }
        .font(.caption)
    }

    private func glyph(_ name: String, _ style: Color, _ label: String) -> some View {
        Image(systemName: name).foregroundStyle(style).accessibilityLabel(label)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A square thumbnail with the capture time, length and format, for the grid.
private struct GridCell: View {
    let item: EvidenceItem
    var selecting = false
    var selected = false

    var body: some View {
        // A square that takes its width from the grid column; the thumbnail fills it and is
        // cropped to it (an aspect-ratio modifier on the image alone lets it spill over).
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { Thumbnail(item: item) }
            .clipped()
            .contentShape(Rectangle())
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    Text(Theme.clockTime(item.createdAt).prefix(5))
                    if item.kind == .video { Image(systemName: "play.fill").font(.system(size: 7, weight: .bold)) }
                    if let duration = item.duration { Text(CaptureScreen.clock(duration)) }
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 4).frame(height: 18)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3))
                .padding(4)
            }
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Text(badge).font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(item.derivedFrom != nil ? Theme.attention : .white)
                        .padding(.horizontal, 4).frame(height: 16)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3)).padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.isStarred {
                    Image(systemName: "star.fill").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.attention)
                        .shadow(color: .black.opacity(0.6), radius: 2)
                        .padding(6)
                }
            }
            .overlay {
                if selecting && selected { Rectangle().fill(.black.opacity(0.35)) }
            }
            .overlay(alignment: .topLeading) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(selected ? Theme.onPale : .white, selected ? Theme.eye : .black.opacity(0.25))
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .padding(5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibility)
    }

    private var badge: String? {
        if item.derivedFrom != nil { return "COPY" }
        if item.mimeType == MediaFormat.dng.mimeType { return "RAW" }
        if !(item.markers ?? []).isEmpty { return "⚑\(item.markers?.count ?? 0)" }
        return nil
    }

    private var accessibility: String {
        var parts = ["\(item.kind.rawValue), \(Theme.clockTime(item.createdAt))"]
        if item.isStarred { parts.append("starred") }
        if let duration = item.duration { parts.append(CaptureScreen.spoken(duration)) }
        if item.derivedFrom != nil { parts.append("copy") }
        else if item.mimeType == MediaFormat.dng.mimeType { parts.append("RAW") }
        if let count = item.markers?.count, count > 0 { parts.append(count == 1 ? "1 marker" : "\(count) markers") }
        return parts.joined(separator: ", ")
    }
}

/// One line on the signing sequence: unbroken, gaps where captures were removed, or a broken
/// link where a recorded previous hash doesn't match.
private struct SequenceStatus: View {
    let audit: SequenceAudit
    /// Space the library's originals take on this device.
    var totalBytes: Int64 = 0

    var body: some View {
        if let range = audit.range {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(summary).font(Theme.mono(.caption)).foregroundStyle(Theme.secondary)
                Spacer(minLength: 0)
                Text((range.lowerBound == range.upperBound ? "#\(range.lowerBound)" : "#\(range.lowerBound)–\(range.upperBound)")
                     + " · " + ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                    .font(Theme.mono(.caption)).foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .combine)
        }
    }

    private var summary: String {
        if !audit.broken.isEmpty { return "Sequence broken at #" + audit.broken.map(String.init).joined(separator: ", #") }
        if !audit.missing.isEmpty {
            let shown = audit.missing.prefix(4).map(String.init).joined(separator: ", #")
            return "Sequence gaps: #" + shown + (audit.missing.count > 4 ? " +\(audit.missing.count - 4)" : "")
        }
        return "Sequence unbroken"
    }

    private var color: Color {
        if !audit.broken.isEmpty { return Theme.live }
        if !audit.missing.isEmpty { return Theme.attention }
        return Theme.intact
    }
}

struct GalleryStart: Identifiable { let id: UUID }

/// Folder filter as a row of chips under the type picker.
private struct FolderChips: View {
    let folders: [String]
    @Binding var selection: String?
    @Binding var starredOnly: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("Starred", symbol: "star.fill", selected: starredOnly) { starredOnly.toggle() }
                if !folders.isEmpty {
                    chip("All folders", selected: selection == nil) { selection = nil }
                }
                ForEach(folders, id: \.self) { folder in
                    chip(folder, symbol: "folder", selected: selection == folder) { selection = selection == folder ? nil : folder }
                }
            }
        }
        .scrollClipDisabled()
    }

    private func chip(_ title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
                Text(title).lineLimit(1)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(selected ? Theme.onPale : Theme.primary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(selected ? AnyShapeStyle(Theme.eye) : AnyShapeStyle(Theme.inset), in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? AnyShapeStyle(Color.clear) : AnyShapeStyle(Theme.rim), lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
