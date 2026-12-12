import JackdawKit
import PDFKit
import SwiftUI

/// Makes a PDF proof report for a folder or a selection, previews it and shares it. Each
/// file is checked again as the report is made; nothing leaves the phone unless shared.
struct ProofReportView: View {
    let items: [EvidenceItem]
    let scope: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var checked = 0
    @State private var result: (report: ProofReport, pdf: Data)?
    @State private var shareURL: URL?
    @State private var shareError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let result {
                    SummaryStrip(summary: result.report.summary)
                    PDFPreview(data: result.pdf)
                        .accessibilityLabel("Report preview")
                } else {
                    Spacer()
                    VStack(spacing: 14) {
                        ProgressView(value: Double(checked), total: Double(max(items.count, 1)))
                            .tint(Theme.tint)
                            .accessibilityLabel("Checked \(checked) of \(items.count)")
                        Text("Checking \(checked) of \(items.count)…")
                            .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.primary)
                        Text("Each file is hashed again and its Content Credentials are checked on this iPhone. Nothing is sent anywhere.")
                            .font(.footnote).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                    }
                    .padding(24)
                    Spacer()
                }
            }
            .background(Theme.ground)
            .navigationTitle("Proof report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(result == nil ? "Cancel" : "Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { share() } label: { Image(systemName: "square.and.arrow.up") }
                        .disabled(result == nil)
                        .accessibilityLabel("Share report")
                }
            }
            .task {
                guard result == nil else { return }
                result = await model.makeProofReport(items, scope: scope) { checked = $0 }
            }
            .sheet(item: $shareURL, onDismiss: model.cleanUpTemporaryFiles) { url in ShareSheet(items: [url]) }
            .alert("Couldn't share the report", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(shareError ?? "") }
        }
    }

    /// Writes the PDF to a temporary folder for the share sheet; launch and the sheet's
    /// dismissal clear it, as with exports.
    private func share() {
        guard let result else { return }
        let stamp = result.report.generatedAt.formatted(
            .iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted).dateSeparator(.omitted))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        let url = folder.appendingPathComponent("Jackdaw-Proof-Report-\(stamp).pdf")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try result.pdf.write(to: url, options: [.atomic, .completeFileProtection])
            shareURL = url
        } catch {
            shareError = error.localizedDescription
        }
    }
}

/// The report's counts, as checked, above the preview.
private struct SummaryStrip: View {
    let summary: ProofReport.Summary

    var body: some View {
        HStack(spacing: 14) {
            count(summary.intact, "intact", Theme.intact)
            count(summary.altered, "altered", Theme.live)
            count(summary.unchecked, "can't check", Theme.attention)
            if summary.changedBeforeSigning > 0 { count(summary.changedBeforeSigning, "changed before signing", Theme.attention) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func count(_ n: Int, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(n > 0 ? color : Theme.tertiary).frame(width: 7, height: 7)
            Text("\(n) \(label)").font(Theme.mono(.caption, weight: .semibold)).foregroundStyle(n > 0 ? color : Theme.secondary)
        }
    }
}

/// PDFKit's own view: zoom, scroll and VoiceOver reading come with it.
private struct PDFPreview: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = UIColor(Theme.ground)
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}
