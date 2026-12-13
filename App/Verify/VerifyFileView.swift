import JackdawKit
import SwiftUI
import UniformTypeIdentifiers

/// Checks the Content Credentials of any file: one a source sent, one found online, or
/// one of our own. Nothing about the file is stored; only the report can be exported.
struct VerifyFileView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var result: Result?
    @State private var reportURL: URL?
    @State private var showInspector = false
    @State private var viewing = false

    struct Result {
        var format: String?
        var sha256: String?
        var byteCount: Int64
        var report: VerificationReport?
        var error: String?
        /// Set for a file an export carries beside a capture (notes.json, witness-….json, .tsr).
        var sidecar: SidecarVerifier.Report? = nil
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if let result, let sidecar = result.sidecar {
                        SidecarSection(report: sidecar)
                    } else if let result {
                        verdict(result)
                        if let report = result.report, report.state != .missing {
                            details(report)
                        }
                        // Shown only for files the app can show; nothing is copied into the library.
                        if FileViewer.kind(of: url) != nil {
                            Section {
                                Button { viewing = true } label: { Label("View file", systemImage: "eye") }
                            }
                        }
                        Section("Forensics") {
                            Button {
                                showInspector = true
                            } label: {
                                Label("Open Forensic Inspector", systemImage: "viewfinder")
                            }
                        }
                        Section("File") {
                            LabeledContent("Name", value: url.lastPathComponent)
                            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: result.byteCount, countStyle: .file))
                            if let sha = result.sha256 {
                                LabeledContent("SHA-256") {
                                    Text(sha).font(.caption2.monospaced()).textSelection(.enabled).multilineTextAlignment(.trailing)
                                }
                            }
                        }
                        if let raw = result.report?.rawJSON, !raw.isEmpty {
                            Section {
                                DisclosureGroup("Content Credentials (raw)") {
                                    Text(raw).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                                }
                            }
                        }
                    } else {
                        HStack { ProgressView(); Text("Reading Content Credentials…").foregroundStyle(.secondary) }
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .navigationTitle("Verify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { reportURL = try? writeReport() } label: { Image(systemName: "square.and.arrow.up") }
                        .disabled(result == nil)
                        .accessibilityLabel("Export verification report")
                }
            }
            .sheet(item: $reportURL) { ShareSheet(items: [$0]) }
            .sheet(isPresented: $showInspector) {
                ForensicInspectorView(
                    url: url,
                    kind: inferredKind,
                    expectedAudioChunkHashes: result?.report.flatMap { $0.isIntact && !$0.signedAudioChunkHashes.isEmpty ? $0.signedAudioChunkHashes : nil }
                )
            }
            .fullScreenCover(isPresented: $viewing) { FileViewer(url: url) }
            .task { result = await Self.check(url) }
        }
    }

    private var inferredKind: EvidenceItem.Kind {
        if let type = UTType(filenameExtension: url.pathExtension) {
            if type.conforms(to: .audio) { return .audio }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        }
        return .photo
    }

    // MARK: Sections

    @ViewBuilder private func verdict(_ result: Result) -> some View {
        let (title, detail, symbol, color) = summary(result)
        Section {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: symbol).foregroundStyle(color).font(.title2)
            }
            if result.report?.declaresGenerativeAI == true {
                Label("Its own credentials declare AI-generated content.", systemImage: "sparkles")
                    .foregroundStyle(Theme.attention)
            }
            ForEach(result.report?.failures ?? [], id: \.code) { status in
                Text("\(status.code)\(status.explanation.map { ": \($0)" } ?? "")")
                    .font(.caption2.monospaced()).foregroundStyle(Theme.live)
            }
        } footer: {
            Text("Content Credentials show who signed a file and what they declared about it, and whether it changed since. They do not show that the scene is real or that the signer told the truth.")
        }
    }

    private func summary(_ result: Result) -> (String, String, String, Color) {
        if let sidecar = result.sidecar { return (sidecar.title, sidecar.detail, "doc.text", Theme.secondary) }
        if let error = result.error { return ("Could not read the file", error, "exclamationmark.triangle.fill", Theme.attention) }
        guard result.format != nil, let report = result.report else {
            return ("Format not supported", "This kind of file can't carry Content Credentials that this app can read.", "questionmark.circle.fill", .secondary)
        }
        switch report.state {
        case .missing:
            return ("No Content Credentials", "The file carries no C2PA manifest. That proves nothing either way: most platforms strip them.", "minus.circle.fill", .secondary)
        case .invalid:
            return ("Credentials don't match", "The file was changed after signing, or its manifest is damaged.", "xmark.seal.fill", Theme.live)
        case .trusted:
            return ("Intact, trusted signer", "Unchanged since signing, by a signer on a trust list.", "checkmark.seal.fill", Theme.intact)
        case .valid:
            let coverage = SigningCoverage(signedSettings: report.signedCaptureSettings)
            if report.isOwnCapture(of: model.identity), coverage == .afterUnlock(hashMatched: false) {
                return ("Changed before signing", coverage.note ?? "", "exclamationmark.triangle.fill", Theme.attention)
            }
            return report.isOwnCapture(of: model.identity)
                ? ("Intact: a capture from this phone", coverage.note ?? "Unchanged since this phone signed it at capture.", "checkmark.seal.fill", Theme.intact)
                : ("Intact, signer not on a trust list", "Unchanged since signing. Who the signer is has not been established.", "checkmark.seal", Theme.intact)
        }
    }

    private func details(_ report: VerificationReport) -> some View {
        Section("Credentials") {
            if let signer = report.commonName ?? report.issuer { LabeledContent("Signer", value: signer) }
            if let issuer = report.issuer, issuer != report.commonName { LabeledContent("Issued by", value: issuer) }
            if let time = report.signedAt { LabeledContent("Signed", value: time) }
            if let generator = report.claimGenerator, !generator.isEmpty { LabeledContent("Made with", value: generator) }
            if let title = report.title { LabeledContent("Title", value: title) }
            LabeledContent("History", value: report.manifestCount > 1 ? "\(report.manifestCount) manifests (edited)" : "single manifest")
            if report.ingredientCount > 0 { LabeledContent("Ingredients", value: "\(report.ingredientCount)") }
            ForEach(Array(report.actions.enumerated()), id: \.offset) { _, action in
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.action).font(.caption.monospaced().weight(.semibold))
                    if let type = action.digitalSourceType {
                        Text(type.components(separatedBy: "/").last ?? type).font(.caption2).foregroundStyle(.secondary)
                    }
                    if let agent = action.softwareAgent { Text(agent).font(.caption2).foregroundStyle(.secondary) }
                }
            }
        }
    }

    // MARK: Work

    static func check(_ url: URL) async -> Result {
        await Task.detached {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            let sha = try? Hashing.sha256Hex(ofFileAt: url)
            if size <= 4 * 1024 * 1024, let data = try? Data(contentsOf: url),
               let sidecar = SidecarVerifier.inspect(data, fileName: url.lastPathComponent) {
                return Result(format: nil, sha256: sha, byteCount: size, report: nil, error: nil, sidecar: sidecar)
            }
            guard let format = ProvenanceVerifier.format(forFileAt: url) else {
                return Result(format: nil, sha256: sha, byteCount: size, report: nil, error: nil)
            }
            do {
                let report = try ProvenanceVerifier.verify(fileAt: url, mimeType: format)
                return Result(format: format, sha256: sha, byteCount: size, report: report, error: nil)
            } catch {
                return Result(format: format, sha256: sha, byteCount: size, report: nil, error: error.localizedDescription)
            }
        }.value
    }

    private func writeReport() throws -> URL {
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        let report = result.report
        var object: [String: Any] = [
            "tool": "Jackdaw verify",
            "checked_at": Date().formatted(.iso8601),
            "file": ["name": url.lastPathComponent, "sha256": result.sha256 ?? "", "bytes": result.byteCount],
            "verdict": summary(result).0,
            "state": report?.state.rawValue ?? "unreadable",
            "declares_generative_ai": report?.declaresGenerativeAI ?? false,
            "failures": (report?.failures ?? []).map { ["code": $0.code, "explanation": $0.explanation ?? ""] }
        ]
        if let raw = report?.rawJSON, !raw.isEmpty,
           let manifest = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) {
            object["content_credentials"] = manifest
        }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("verification-\(url.deletingPathExtension().lastPathComponent).json")
        try data.write(to: out, options: .atomic)
        return out
    }
}
