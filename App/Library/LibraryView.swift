import MoriartyKit
import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<UUID>()
    @State private var editMode = EditMode.inactive
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var exportError: String?
    @State private var confirmDelete = false
    @State private var path: [UUID] = []
    @State private var verifyURL: URL?

    var body: some View {
        NavigationStack(path: $path) {
            List(selection: $selection) {
                if model.pendingCount > 0 {
                    Section {
                        Label("\(model.pendingCount) capture\(model.pendingCount == 1 ? "" : "s") waiting to be signed", systemImage: "clock.badge")
                            .foregroundStyle(.secondary)
                        if let error = model.lastSigningError {
                            Text(error).font(.caption).foregroundStyle(.red)
                        }
                    } footer: {
                        Text("Signing needs the device unlocked. Captures are kept safely until then.")
                    }
                }
                ForEach(model.items) { item in
                    NavigationLink(value: item.id) { EvidenceRow(item: item) }
                }
            }
            .overlay {
                if model.items.isEmpty && model.pendingCount == 0 {
                    ContentUnavailableView("No evidence yet", systemImage: "camera.aperture",
                                           description: Text("Photos, video and recordings appear here, signed."))
                }
            }
            .navigationTitle("Evidence")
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
                ToolbarItem(placement: .topBarTrailing) { EditButton().disabled(model.items.isEmpty) }
                ToolbarItem(placement: .topBarTrailing) { VerifyMenu(target: $verifyURL) }
                if editMode.isEditing {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                            .disabled(selection.isEmpty)
                        Spacer()
                        Button {
                            Task { await export(model.items.filter { selection.contains($0.id) }) }
                        } label: {
                            if exporting { ProgressView() } else { Text("Export \(selection.count)") }
                        }
                        .disabled(selection.isEmpty || exporting)
                    }
                }
            }
            .confirmationDialog("Delete \(selection.count) item\(selection.count == 1 ? "" : "s")? The signed originals are removed from this device.",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    Task { await model.delete(selection); selection.removeAll(); editMode = .inactive }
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

    private func export(_ items: [EvidenceItem]) async {
        exporting = true
        defer { exporting = false }
        do { exportURL = try await model.exportBundle(items) } catch { exportError = error.localizedDescription }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

struct EvidenceRow: View {
    let item: EvidenceItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.kind == .photo ? "photo" : item.kind == .video ? "video" : "waveform")
                .font(.system(size: 18))
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(item.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute().second())
                    if let duration = item.duration { Text(Duration.seconds(duration), format: .time(pattern: .minuteSecond)) }
                    Text(ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 4) {
                if item.mimeType == MediaFormat.dng.mimeType { Tag("RAW") }
                if item.signature.timestamped { Image(systemName: "clock.badge.checkmark").foregroundStyle(.green) }
                if item.transcript != nil { Image(systemName: "text.quote").foregroundStyle(.secondary) }
            }
            .font(.caption)
        }
    }
}

struct Tag: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 10, weight: .bold, design: .monospaced))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
