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
    @State private var filter: Filter = .all
    @State private var query = ""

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
            (filter.kind == nil || item.kind == filter.kind) && matches(item)
        }
    }

    private func matches(_ item: EvidenceItem) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return [item.title, item.notes, item.transcript?.text ?? "", item.sha256]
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
            List(selection: $selection) {
                if model.pendingCount > 0 {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("\(model.pendingCount) waiting to be signed").font(.subheadline)
                        }
                        if let error = model.lastSigningError {
                            Text(error).font(.caption).foregroundStyle(.red)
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
            .background(Theme.ground)
            .searchable(text: $query, prompt: "Notes, transcripts, hashes")
            .safeAreaInset(edge: .top) {
                Picker("Type", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
                .background(Theme.ground)
            }
            .overlay {
                if model.items.isEmpty && model.pendingCount == 0 {
                    ContentUnavailableView {
                        Label("Nothing here yet", systemImage: "camera.aperture")
                    } description: {
                        Text("Photos, video and recordings appear here, signed when taken.")
                    }
                } else if visible.isEmpty && !model.items.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in EvidenceDetailView(id: id) }
            .environment(\.editMode, $editMode)
            // Outside edit mode a tap selects the row; turn that into navigation.
            .onChange(of: selection) { _, picked in
                guard !editMode.isEditing, let id = picked.first else { return }
                selection.removeAll()
                path.append(id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { VerifyMenu(target: $verifyURL) }
                ToolbarItem(placement: .topBarTrailing) { EditButton().disabled(model.items.isEmpty) }
                if editMode.isEditing {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button(role: .destructive) { confirmDelete = selection } label: { Image(systemName: "trash") }
                            .disabled(selection.isEmpty)
                            .accessibilityLabel("Delete selected")
                        Spacer()
                        Text(selection.isEmpty ? "Select items" : "\(selection.count) selected")
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            Task { await export(model.items.filter { selection.contains($0.id) }) }
                        } label: {
                            if exporting { ProgressView() } else { Text("Export") }
                        }
                        .disabled(selection.isEmpty || exporting)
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
            .sheet(item: $exportURL) { url in ShareSheet(items: [url]) }
            .sheet(item: $verifyURL) { url in VerifyFileView(url: url) }
            .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(exportError ?? "") }
            .refreshable { await model.processInbox(); await model.reload() }
        }
    }

    private var deletePrompt: String {
        let count = confirmDelete?.count ?? 0
        return "Delete \(count == 1 ? "this item" : "\(count) items")? The signed originals are removed from this device. Exported bundles are not affected."
    }

    private func export(_ items: [EvidenceItem]) async {
        guard !items.isEmpty else { return }
        exporting = true
        defer { exporting = false }
        do { exportURL = try await model.exportBundle(items) } catch { exportError = error.localizedDescription }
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

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Thumbnail(item: item)
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                if let duration = item.duration {
                    Text(CaptureScreen.clock(duration))
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 3).padding(.vertical, 1)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 2))
                        .padding(2)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Theme.dotText(Theme.clockTime(item.createdAt), size: 17)
                        .foregroundStyle(Theme.primary)
                    Text(formatLabel).font(.caption2.weight(.semibold).monospaced()).foregroundStyle(Theme.secondary)
                }
                Text(subtitle)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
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
        default: item.mimeType
        }
    }

    private var subtitle: String {
        let size = ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file)
        return "\(item.sha256.prefix(8).uppercased()) · \(size)"
    }
}

/// Status at a glance: signed, timestamped, transcribed, marked, exported.
struct StatusGlyphs: View {
    let item: EvidenceItem

    var body: some View {
        HStack(spacing: 5) {
            if let marks = item.markers, !marks.isEmpty {
                Label("\(marks.count)", systemImage: "flag.fill").labelStyle(.titleAndIcon)
                    .font(.caption2.monospacedDigit()).foregroundStyle(Theme.attention)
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
