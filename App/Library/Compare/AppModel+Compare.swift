import CoreGraphics
import JackdawKit

extension AppModel {
    /// Saves a comparison picture as a signed copy, like any other derived copy: it is filed as
    /// a copy of `a`, names `b` by SHA-256 in its signed record, carries no metadata of either,
    /// and both originals note it in their history. Neither original is touched.
    func makeComparisonCopy(of a: EvidenceItem, with b: EvidenceItem, picture: CGImage,
                            mode: ComparisonRenderer.Mode) async throws -> EvidenceItem {
        let rendered = Self.copyURL(extension: "jpg")
        let still = SendableImage(image: picture)
        let copy = try await signCopy(
            of: a, at: rendered, format: .jpeg, kind: "Comparison",
            edit: "Comparison with \(b.sha256.prefix(8).uppercased()), \(mode.description)",
            method: ManifestFactory.DerivedMethod.comparison,
            details: ["compared_with_sha256": b.sha256, "comparison_mode": mode.detail],
            copyKind: .photo
        ) {
            try ComparisonRenderer.writeJPEG(still.image, to: rendered)
            return nil
        }
        try? await update(b.id) {
            $0.appendCustody(CustodyEvent(.derived, detail: "Comparison copy made, SHA-256 \(copy.sha256.prefix(16).uppercased())"))
        }
        return copy
    }
}
