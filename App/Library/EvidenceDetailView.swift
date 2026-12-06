import AVKit
import MoriartyKit
import SwiftUI

struct EvidenceDetailView: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @State private var report: VerificationReport?
    @State private var currentHash: String?
    @State private var verifying = false
    @State private var transcribing = false
    @State private var transcribeError: String?
    @State private var notes = ""
    @State private var exportURL: URL?
    @State private var exportError: String?

    private var item: EvidenceItem? { model.items.first { $0.id == id } }

    var body: some View {
        if let item {
            List {
                Section { MediaPreview(item: item, url: model.mediaURL(for: item)) }
                    .listRowInsets(EdgeInsets())

                integrity(item)
                signature(item)
                capture(item)
                if item.kind == .audio { transcript(item) }

                Section {
                    TextField("Context, sources, what this shows…", text: $notes, axis: .vertical)
                        .lineLimit(3...10)
                    if notes != item.notes {
                        Button("Save notes") { saveNotes(item) }
                    }
                } header: {
                    Text("Notes")
                } footer: {
                    Text("Notes are kept with the item and exported with it. They are not part of the signed file.")
                }

                Section("Custody log") {
                    ForEach(Array(item.custody.enumerated()), id: \.offset) { _, event in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(event.action.rawValue).font(.caption.weight(.semibold).monospaced())
                                Spacer()
                                Text(event.at, format: .iso8601).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                            if !event.detail.isEmpty {
                                Text(event.detail).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                }

                if let report, !report.rawJSON.isEmpty {
                    Section {
                        DisclosureGroup("Content Credentials (raw)") {
                            Text(report.rawJSON).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            do { exportURL = try await model.exportBundle([item]) } catch { exportError = error.localizedDescription }
                        }
                    } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Export evidence bundle")
                }
            }
            .sheet(item: $exportURL) { url in ShareSheet(items: [url]) }
            .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(exportError ?? "") }
            .task { notes = item.notes; await verify(item) }
        } else {
            ContentUnavailableView("Item not found", systemImage: "questionmark")
        }
    }

    // MARK: Sections

    private func integrity(_ item: EvidenceItem) -> some View {
        Section("Integrity") {
            if verifying {
                HStack { ProgressView(); Text("Verifying…").foregroundStyle(.secondary) }
            } else if let report {
                let hashOK = currentHash == item.sha256
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(report.isIntact && hashOK ? "Intact since capture" : "Altered or damaged").font(.headline)
                        Text(summary(report, hashOK: hashOK)).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: report.isIntact && hashOK ? "checkmark.seal.fill" : "xmark.seal.fill")
                        .foregroundStyle(report.isIntact && hashOK ? .green : .red)
                }
                ForEach(report.failures, id: \.code) { status in
                    Text("\(status.code)\(status.explanation.map { ": \($0)" } ?? "")").font(.caption2.monospaced()).foregroundStyle(.red)
                }
            }
            LabeledContent("SHA-256") {
                Text(item.sha256).font(.caption2.monospaced()).textSelection(.enabled).multilineTextAlignment(.trailing)
            }
            Button("Verify again") { Task { await verify(item) } }.disabled(verifying)
        }
    }

    private func summary(_ report: VerificationReport, hashOK: Bool) -> String {
        if !hashOK { return "The file's SHA-256 no longer matches the one recorded at capture." }
        switch report.state {
        case .trusted: return "Content Credentials valid; signer is on a trust list."
        case .valid: return "Content Credentials valid. Signed with this device's self-issued certificate."
        case .invalid: return "The C2PA signature or content hashes do not match."
        case .missing: return "No Content Credentials found in the file."
        }
    }

    private func signature(_ item: EvidenceItem) -> some View {
        Section("Signature") {
            LabeledContent("Signed", value: item.signature.signedAt.formatted(.iso8601))
            LabeledContent("Trusted timestamp") {
                Text(item.signature.timestamped ? (item.signature.timestampAuthority ?? "yes") : "none")
                    .foregroundStyle(item.signature.timestamped ? .primary : .secondary)
            }
            if let signer = report?.commonName ?? report?.issuer { LabeledContent("Signer", value: signer) }
            LabeledContent("Key fingerprint") {
                Text(item.signature.signerFingerprint.prefix(16) + "…").font(.caption.monospaced())
            }
            if let label = item.signature.manifestLabel {
                LabeledContent("Manifest") { Text(label).font(.caption2.monospaced()).lineLimit(1).truncationMode(.middle) }
            }
        }
    }

    private func capture(_ item: EvidenceItem) -> some View {
        Section("Capture") {
            LabeledContent("Captured", value: item.createdAt.formatted(.iso8601))
            LabeledContent("Format", value: item.mimeType)
            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file))
            if let location = item.location {
                LabeledContent("Location") {
                    Text(String(format: "%.6f, %.6f ±%.0f m", location.latitude, location.longitude, location.horizontalAccuracy))
                        .font(.caption.monospaced()).textSelection(.enabled)
                }
            } else {
                LabeledContent("Location", value: "not recorded")
            }
        }
    }

    private func transcript(_ item: EvidenceItem) -> some View {
        Section {
            if let transcript = item.transcript {
                Text(transcript.text).textSelection(.enabled)
            } else if transcribing {
                HStack { ProgressView(); Text("Transcribing on device…").foregroundStyle(.secondary) }
            } else {
                Button("Transcribe on device") { Task { await transcribe(item) } }
            }
            if let transcribeError { Text(transcribeError).font(.caption).foregroundStyle(.red) }
        } header: {
            Text("Transcript")
        } footer: {
            Text("Speech recognition runs on this iPhone only. The transcript is a machine aid and is not part of the signed recording.")
        }
    }

    // MARK: Actions

    private func verify(_ item: EvidenceItem) async {
        verifying = true
        defer { verifying = false }
        let url = model.mediaURL(for: item)
        let mime = item.mimeType
        let result = await Task.detached {
            (try? ProvenanceVerifier.verify(fileAt: url, mimeType: mime), try? Hashing.sha256Hex(ofFileAt: url))
        }.value
        report = result.0 ?? .unreadable("Could not read the file")
        currentHash = result.1
        let state = report?.state.rawValue ?? "?"
        let hashOK = result.1 == item.sha256
        try? await model.update(item.id) {
            $0.appendCustody(CustodyEvent(.verified, detail: "C2PA \(state); hash \(hashOK ? "matches" : "MISMATCH")"))
        }
    }

    private func transcribe(_ item: EvidenceItem) async {
        transcribing = true
        transcribeError = nil
        defer { transcribing = false }
        do {
            let transcript = try await Transcriber.transcribe(fileAt: model.mediaURL(for: item), sourceSHA256: item.sha256)
            try await model.update(item.id) {
                $0.transcript = transcript
                $0.appendCustody(CustodyEvent(.transcribed, detail: "On-device, \(transcript.localeIdentifier)"))
            }
        } catch {
            transcribeError = error.localizedDescription
        }
    }

    private func saveNotes(_ item: EvidenceItem) {
        let text = notes
        Task {
            try? await model.update(item.id) {
                $0.notes = text
                $0.appendCustody(CustodyEvent(.annotated, detail: "Notes edited"))
            }
        }
    }
}

private struct MediaPreview: View {
    let item: EvidenceItem
    let url: URL

    var body: some View {
        switch item.kind {
        case .photo:
            if let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity)
            } else {
                Color.black.frame(height: 200).overlay { Text("Preview unavailable").foregroundStyle(.secondary) }
            }
        case .video, .audio:
            VideoPlayer(player: AVPlayer(url: url))
                .frame(height: item.kind == .video ? 260 : 90)
        }
    }
}
