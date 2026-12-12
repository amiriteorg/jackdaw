import CoreGraphics
import JackdawKit
import UIKit

/// How a report names what it covers, on its cover and in its header.
enum ProofReportScope {
    static func selection(_ count: Int) -> String { count == 1 ? "1 selected item" : "\(count) selected items" }
    static func export(_ count: Int) -> String { count == 1 ? "1 exported item" : "\(count) exported items" }

    /// The library as filtered: a folder (or all of it), narrowed by type, stars or a search.
    static func library(folder: String?, kind: EvidenceItem.Kind?, starredOnly: Bool, query: String) -> String {
        var parts = [folder.map { "Folder “\($0)”" } ?? "Whole library"]
        if let kind { parts.append(kind == .audio ? "recordings only" : "\(kind.rawValue)s only") }
        if starredOnly { parts.append("starred only") }
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { parts.append("matching “\(q)”") }
        return parts.joined(separator: ", ")
    }
}

extension AppModel {
    /// Checks every item's file afresh (its hash and its Content Credentials) and draws the
    /// proof report from those checks, all on the device: nothing is sent, nothing is written
    /// to the library. `progress` hears how many items have been checked.
    func makeProofReport(_ items: [EvidenceItem], scope: String,
                         progress: (@MainActor (Int) -> Void)? = nil) async -> (report: ProofReport, pdf: Data) {
        var checks: [UUID: ItemCheck] = [:]
        var thumbnails: [UUID: CGImage] = [:]
        for (index, item) in items.enumerated() {
            let url = mediaURL(for: item)
            let (check, still) = await Task.detached(priority: .userInitiated) {
                (ItemCheck.run(item, fileAt: url), await MediaStill.of(item, at: url, maxPixel: 320).map(SendableImage.init))
            }.value
            checks[item.id] = check
            if let still { thumbnails[item.id] = still.image }
            progress?(index + 1)
        }
        let report = ProofReport.assemble(items: items, checks: checks, scope: scope, generatedAt: Date(), appVersion: appVersion)
        let page = Self.reportPageSize
        let images = thumbnails.mapValues(SendableImage.init)
        let pdf = await Task.detached(priority: .userInitiated) {
            ProofReportPDF.render(report, thumbnails: images.mapValues(\.image), pageSize: page)
        }.value
        return (report, pdf)
    }

    /// Letter where it is the paper in use, A4 elsewhere.
    static var reportPageSize: CGSize {
        ["US", "CA", "MX", "PH", "CL", "CO", "VE", "GT", "CR", "PA", "DO", "PR", "SV"].contains(Locale.current.region?.identifier ?? "")
            ? ProofReportPDF.letter : ProofReportPDF.a4
    }
}

/// A decoded picture handed between tasks. CGImage is immutable once made.
struct SendableImage: @unchecked Sendable {
    let image: CGImage
}
