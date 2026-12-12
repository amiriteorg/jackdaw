import JackdawKit
import SwiftUI

/// A recording's generated summary: made on request, editable, and always labelled as
/// generated and unsigned, apart from anything that is part of the recording.
struct SummaryPanel: View {
    let item: EvidenceItem
    @Environment(AppModel.self) private var model
    @State private var working = false
    @State private var editing = false
    @State private var draftSummary = ""
    @State private var draftActions = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Eyebrow("Summary")
                Spacer()
                Eyebrow("generated · not signed")
            }
            if item.transcript == nil {
                Text("A summary is made from the transcript. Transcribe the recording first.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
            } else if editing {
                editor
            } else if let summary = item.summary {
                show(summary)
            } else {
                Text(Summariser.modelAvailable
                     ? "Apple Intelligence on this iPhone writes a short summary and action items from the transcript. Nothing leaves the phone."
                     : "Picks the transcript's key sentences, and sentences with dates, times or things to do, on this iPhone. Nothing leaves the phone.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
                Button { Task { await summarise() } } label: {
                    if working { ProgressView() } else { Label("Summarise", systemImage: "text.append") }
                }
                .buttonStyle(PillButtonStyle(prominent: false))
                .disabled(working)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.live) }
        }
    }

    private func show(_ summary: GeneratedSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !summary.summary.isEmpty {
                Text(summary.summary).font(.body).foregroundStyle(Theme.primary).textSelection(.enabled)
            }
            if !summary.actionItems.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Action items").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondary)
                    ForEach(Array(summary.actionItems.enumerated()), id: \.offset) { _, action in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "circle").font(.caption2).foregroundStyle(Theme.tertiary).accessibilityHidden(true)
                            Text(action).font(.subheadline).foregroundStyle(Theme.primary).textSelection(.enabled)
                        }
                    }
                }
            }
            if summary.summary.isEmpty, summary.actionItems.isEmpty {
                Text("Nothing could be picked from this transcript.").font(.footnote).foregroundStyle(Theme.secondary)
            }
            Text("\(summary.methodDescription)\(summary.edited ? ", then edited" : "") from the machine transcript. It can be wrong: check it against the recording. Not signed and not part of the recording.")
                .font(.caption).foregroundStyle(Theme.tertiary)
            HStack(spacing: 8) {
                Button("Edit") {
                    draftSummary = summary.summary
                    draftActions = summary.actionItems.joined(separator: "\n")
                    editing = true
                }
                .buttonStyle(PillButtonStyle(prominent: false))
                Menu {
                    Button { Task { await summarise() } } label: { Label("Summarise again", systemImage: "arrow.clockwise") }
                    Button(role: .destructive) { Task { await save(nil, detail: "Summary removed") } } label: {
                        Label("Remove summary", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                        .frame(width: 44, height: 44)
                        .background(Theme.inset, in: Circle())
                }
                .accessibilityLabel("More summary actions")
                .disabled(working)
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Summary").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondary)
            TextField("Summary", text: $draftSummary, axis: .vertical)
                .lineLimit(3...10)
                .foregroundStyle(Theme.primary)
                .accessibilityIdentifier("summary.text")
            Text("Action items, one per line").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondary)
            TextField("Action items", text: $draftActions, axis: .vertical)
                .lineLimit(2...10)
                .foregroundStyle(Theme.primary)
            HStack(spacing: 8) {
                Button("Cancel") { editing = false }.buttonStyle(PillButtonStyle(prominent: false))
                Button("Save summary") {
                    guard var summary = item.summary else { editing = false; return }
                    summary.summary = draftSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                    summary.actionItems = draftActions.split(separator: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    summary.edited = true
                    editing = false
                    Task { await save(summary, detail: "Summary edited") }
                }
                .buttonStyle(PillButtonStyle(prominent: false))
            }
        }
    }

    private func summarise() async {
        guard let transcript = item.transcript else { return }
        working = true
        error = nil
        defer { working = false }
        let summary = await Summariser.summarise(transcript)
        let how = summary.method == .onDeviceModel ? "Apple Intelligence" : "key sentences"
        await save(summary, detail: "Summary generated on device (\(how)); not signed")
    }

    private func save(_ summary: GeneratedSummary?, detail: String) async {
        do {
            try await model.update(item.id) {
                $0.summary = summary
                $0.appendCustody(CustodyEvent(.annotated, detail: detail))
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
