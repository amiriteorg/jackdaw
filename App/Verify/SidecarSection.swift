import JackdawKit
import SwiftUI

/// Verify's result for one of the files an export carries beside a capture: the signed
/// notes, a witness's countersignature, or a timestamp token added later.
struct SidecarSection: View {
    let report: SidecarVerifier.Report

    var body: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(report.title).font(.headline)
                    Text(report.detail).font(.caption).foregroundStyle(Theme.secondary)
                }
            } icon: {
                Image(systemName: symbol).foregroundStyle(color).font(.title2)
            }
            .accessibilityElement(children: .combine)
            if let sha = report.captureSHA256 {
                LabeledContent("For the file with SHA-256") {
                    Text(sha).font(.caption2.monospaced()).textSelection(.enabled).multilineTextAlignment(.trailing)
                }
            }
            ForEach(Array(report.rows.enumerated()), id: \.offset) { _, row in
                LabeledContent(row.0) {
                    Text(row.1).font(Theme.mono(.caption)).multilineTextAlignment(.trailing).textSelection(.enabled)
                }
            }
        } footer: {
            Text("Compare the SHA-256 above with the media file's line in the export's SHA256SUMS: this file says nothing about any other.")
        }
    }

    private var symbol: String {
        switch report.verdict {
        case .intact: "checkmark.seal.fill"
        case .partial: "checkmark.seal"
        case .broken: "xmark.seal.fill"
        }
    }

    private var color: Color {
        switch report.verdict {
        case .intact: Theme.intact
        case .partial: report.kind == .timestamp ? Theme.secondary : Theme.attention
        case .broken: Theme.live
        }
    }
}
