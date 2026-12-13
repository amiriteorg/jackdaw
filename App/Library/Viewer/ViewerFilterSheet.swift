import JackdawKit
import SwiftUI

/// Narrow what the viewer pages through: a search, kinds, a folder, starred, and the
/// signature state found by checking each file on this iPhone.
struct ViewerFilterSheet: View {
    @Binding var filter: GalleryFilter
    let folders: [String]
    /// Items showing now, and items still to be checked for a signature filter.
    let shown: Int
    let unchecked: Int
    @Environment(\.dismiss) private var dismiss

    private static let kinds: [(EvidenceItem.Kind, String, String)] = [
        (.photo, "Photos", "photo"), (.video, "Videos", "video"), (.audio, "Recordings", "waveform"), (.log, "Noise logs", "chart.xyaxis.line")
    ]

    var body: some View {
        NavigationStack {
            Form {
                Group {
                Section {
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.tertiary).accessibilityHidden(true)
                        TextField("Notes, transcripts, text, hashes", text: $filter.query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { dismiss() }
                            .accessibilityLabel("Search")
                            .accessibilityIdentifier("filter.search")
                    }
                }
                Section("Kind") {
                    ForEach(Self.kinds, id: \.0) { kind, label, symbol in
                        Toggle(isOn: Binding(get: { filter.kinds.contains(kind) }, set: { on in
                            if on { filter.kinds.insert(kind) } else { filter.kinds.remove(kind) }
                        })) { Label(label, systemImage: symbol) }
                    }
                }
                Section {
                    Picker("Folder", selection: $filter.folder) {
                        Text("Any").tag(String?.none)
                        ForEach(folders, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    Toggle(isOn: $filter.starredOnly) { Label("Starred only", systemImage: "star") }
                }
                Section {
                    Picker("Signature", selection: $filter.signature) {
                        Text("Any").tag(GalleryFilter.Signature?.none)
                        Text("Intact").tag(Optional(GalleryFilter.Signature.intact))
                        Text("Needs a look").tag(Optional(GalleryFilter.Signature.needsALook))
                    }
                } footer: {
                    if filter.signature != nil, unchecked > 0 {
                        Text("Checking \(unchecked) more on this iPhone. Items show once checked.")
                    } else {
                        Text("Needs a look: altered, changed before signing, or couldn't be checked.")
                    }
                }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .navigationTitle(shown == 1 ? "1 item" : "\(shown) items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") { filter = GalleryFilter() }.disabled(!filter.isActive)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
