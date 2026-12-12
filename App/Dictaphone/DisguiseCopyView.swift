import JackdawKit
import SwiftUI

extension AppModel {
    /// A copy of a recording with the voice's pitch moved by `semitones`, at its own speed and
    /// length, signed as a copy that names the original by fingerprint only. The original is
    /// read, never changed.
    func makeDisguisedCopy(of item: EvidenceItem, semitones: Int) async throws -> EvidenceItem {
        let source = mediaURL(for: item)
        let rendered = Self.copyURL(extension: "wav")
        let steps = abs(semitones)
        let edit = "Voice pitch shifted \(semitones > 0 ? "up" : "down") \(steps) semitone\(steps == 1 ? "" : "s")"
        return try await signCopy(of: item, at: rendered, format: .wav, kind: "Disguised", edit: edit,
                                  method: ManifestFactory.DerivedMethod.pitch,
                                  details: ["pitch_shift_semitones": String(semitones)]) {
            try VoiceDisguise.render(from: source, to: rendered, semitones: Double(semitones))
        }
    }
}

/// Makes a signed copy of a recording with the voice shifted up or down, to share a voice
/// less recognisably. Says plainly that a pitch shift may not be enough.
struct DisguiseCopyView: View {
    let item: EvidenceItem
    var onSaved: (EvidenceItem) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var semitones: Double = -4
    @State private var preview: RecordingPlayer?
    @State private var saving = false
    @State private var error: String?

    private var steps: Int { Int(semitones.rounded()) }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        HStack {
                            Text("Pitch")
                            Spacer()
                            Text(label).font(Theme.mono(.subheadline)).foregroundStyle(Theme.secondary)
                        }
                        .accessibilityHidden(true)
                        Slider(value: $semitones, in: VoiceDisguise.range, step: 1)
                            .accessibilityLabel("Pitch shift")
                            .accessibilityValue(label)
                        Button {
                            guard let preview else { return }
                            preview.pitchSemitones = Double(steps)
                            preview.toggle()
                        } label: {
                            Label(preview?.isPlaying == true ? "Stop listening" : "Listen", systemImage: preview?.isPlaying == true ? "stop.fill" : "play.fill")
                        }
                        .disabled(steps == 0)
                    } footer: {
                        Text("The copy keeps the recording's speed and length; only the pitch moves.")
                    }
                    Section {
                        Label {
                            Text("A pitch shift is not guaranteed to make a voice unrecognisable. Words, accent, rhythm and background sounds stay, and a shift can be partly undone.")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attention)
                        }
                        .font(.footnote)
                        .foregroundStyle(Theme.primary)
                    }
                    Section {
                        Text("The copy is signed as a copy of this recording. It names the original only by fingerprint: no location, device or capture details, and no markers or transcript. The original is not changed.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let error {
                        Section { Text(error).foregroundStyle(Theme.live) }
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .navigationTitle("Disguised voice copy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await save() } } label: {
                        if saving { ProgressView() } else { Text("Save copy").bold() }
                    }
                    .disabled(saving || steps == 0)
                }
            }
            .onChange(of: steps) { _, new in preview?.pitchSemitones = Double(new) }
            .task { if preview == nil { preview = RecordingPlayer(url: model.mediaURL(for: item)) } }
            .onDisappear { preview?.stop() }
        }
    }

    private var label: String {
        switch steps {
        case 0: "no shift"
        case let s where s > 0: "+\(s) semitone\(s == 1 ? "" : "s") (higher)"
        default: "\(steps) semitone\(steps == -1 ? "" : "s") (lower)"
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        preview?.stop()
        do {
            let copy = try await model.makeDisguisedCopy(of: item, semitones: steps)
            onSaved(copy)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
