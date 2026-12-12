import CoreGraphics
import CoreImage
import Foundation
import PDFKit
import Testing
@testable import JackdawKit

@Suite("Proof report")
struct ProofReportTests {
    struct Library {
        let dir: URL
        let store: EvidenceStore
        let ingestor: EvidenceIngestor
    }

    static func library() throws -> Library {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        return Library(dir: dir, store: store, ingestor: ingestor)
    }

    static let capturedAt = Date(timeIntervalSince1970: 1_773_300_000)  // 12 Mar 2026

    static func photo(_ lib: Library, at date: Date = capturedAt, location: CaptureLocation? = nil) async throws -> EvidenceItem {
        let raw = lib.dir.appendingPathComponent("\(UUID().uuidString).jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        return try await lib.ingestor.ingest(
            unsignedFile: raw, kind: .photo, format: .jpeg,
            context: CaptureContext(capturedAt: date, location: location, deviceModel: "Test", systemVersion: "1", appVersion: "0.1",
                                    captureSettings: ["camera": "Back Wide (physical)"])
        )
    }

    @Test("A fresh check of an untouched capture: intact, with the signed time, place, lens and key")
    func checkIntact() async throws {
        let lib = try Self.library()
        let place = CaptureLocation(latitude: 52.516275, longitude: 13.377704, horizontalAccuracy: 8, altitude: nil, timestamp: Self.capturedAt)
        let item = try await Self.photo(lib, location: place)
        let url = lib.store.mediaURL(for: item)
        let check = ItemCheck.run(item, fileAt: url)
        #expect(check.verdict == .intact)
        #expect(check.currentSHA256 == item.sha256)
        #expect(check.signed.capturedAt == Self.capturedAt)
        #expect(check.signed.camera == "Back Wide")
        #expect(check.signed.latitude == 52.516275)
        #expect(check.signed.longitude == 13.377704)
        #expect(check.signed.horizontalAccuracy == 8)
        // Signed without a timestamp server: c2pa reports no signature time, so a time it
        // does report comes from a timestamp token.
        #expect(check.signed.timestamp == nil)
        let leaf = try #require(SignerCertificate.chain(ofFileAt: url, mimeType: item.mimeType).first)
        #expect(check.keyFingerprint == EvidenceBundleExporter.keyFingerprint(ofCertificate: leaf))
        #expect(check.keyFingerprint?.count == 64)
    }

    @Test("A changed file checks as altered and vouches for nothing; a missing one can't be checked")
    func checkAlteredAndMissing() async throws {
        let lib = try Self.library()
        let item = try await Self.photo(lib)
        let url = lib.store.mediaURL(for: item)
        var bytes = try Data(contentsOf: url)
        bytes[bytes.count - 10] ^= 0xFF
        try bytes.write(to: url)
        let altered = ItemCheck.run(item, fileAt: url)
        #expect(altered.verdict == .altered)
        #expect(altered.keyFingerprint == nil)
        #expect(altered.signed == ItemCheck.SignedFacts())

        try FileManager.default.removeItem(at: url)
        let missing = ItemCheck.run(item, fileAt: url)
        guard case .unchecked = missing.verdict else { Issue.record("expected unchecked, got \(missing.verdict)"); return }
        #expect(missing.keyFingerprint == nil)
    }

    @Test("The report counts states as checked, states signed facts as signed, and never upgrades the record")
    func assemble() async throws {
        let lib = try Self.library()
        let place = CaptureLocation(latitude: 50.45, longitude: 30.52, horizontalAccuracy: 5, altitude: nil, timestamp: Self.capturedAt)
        let good = try await Self.photo(lib, at: Self.capturedAt, location: place)
        var bad = try await Self.photo(lib, at: Self.capturedAt.addingTimeInterval(3600), location: place)
        // The record claims a timestamp the file doesn't have.
        bad = try await lib.store.update(id: bad.id) { $0.signature.timestamped = true; $0.notes = "seen" }
        let badURL = lib.store.mediaURL(for: bad)
        var bytes = try Data(contentsOf: badURL)
        bytes[bytes.count - 10] ^= 0xFF
        try bytes.write(to: badURL)
        let rendered = lib.dir.appendingPathComponent("copy.jpg")
        try Fixtures.image(type: .jpeg, at: rendered)
        let copy = try await lib.ingestor.ingestDerived(unsignedFile: rendered, format: .jpeg, source: good, edit: "1 area covered",
                                                        regions: 1, appVersion: "0.1", now: Self.capturedAt.addingTimeInterval(7200))
        let unchecked = try await Self.photo(lib, at: Self.capturedAt.addingTimeInterval(60))

        let items = [copy, bad, good, unchecked]
        var checks: [UUID: ItemCheck] = [:]
        for item in [copy, bad, good] { checks[item.id] = ItemCheck.run(item, fileAt: lib.store.mediaURL(for: item)) }
        let report = ProofReport.assemble(items: items, checks: checks, scope: "Folder “Flat 3”", generatedAt: Date(), appVersion: "1.6")

        #expect(report.entries.map(\.id) == [good.id, unchecked.id, bad.id, copy.id])
        let s = report.summary
        #expect(s.count == 4 && s.photos == 3 && s.copies == 1)
        #expect(s.intact == 2 && s.altered == 1 && s.unchecked == 1 && s.changedBeforeSigning == 0)
        #expect(s.first == Self.capturedAt)
        #expect(s.last == Self.capturedAt.addingTimeInterval(7200))
        #expect(s.keyFingerprints.count == 1)

        let first = report.entries[0]
        #expect(first.verdict == .intact)
        #expect(first.timeIsSigned)
        #expect(first.location == .signed(latitude: 50.45, longitude: 30.52, accuracy: 5))
        #expect(first.camera == "Back Wide")
        #expect(first.timestamp == ProofReport.TimestampStatus.none)

        // Not checked is never counted as intact.
        guard case .unchecked = report.entries[1].verdict else { Issue.record("an unchecked item was counted"); return }
        #expect(!report.entries[1].timeIsSigned)

        let altered = report.entries[2]
        #expect(altered.verdict == .altered)
        #expect(!altered.timeIsSigned)
        #expect(altered.location == .recordedOnly(latitude: 50.45, longitude: 30.52, accuracy: 5))
        #expect(altered.camera == nil)
        #expect(altered.timestamp == .recordedNotConfirmed)
        #expect(altered.hasNotes)

        let copied = report.entries[3]
        #expect(copied.isCopy)
        #expect(copied.copyOf == good.sha256)
        #expect(copied.location == .notCarriedOver)
        #expect(copied.sequence == nil)
    }

    @Test("The PDF has a cover and the entries, with text a reader can search and copy")
    func pdf() async throws {
        let lib = try Self.library()
        var items: [EvidenceItem] = []
        for i in 0..<5 { items.append(try await Self.photo(lib, at: Self.capturedAt.addingTimeInterval(Double(i) * 600))) }
        var checks: [UUID: ItemCheck] = [:]
        for item in items { checks[item.id] = ItemCheck.run(item, fileAt: lib.store.mediaURL(for: item)) }
        let report = ProofReport.assemble(items: items, checks: checks, scope: "5 selected items", generatedAt: Self.capturedAt, appVersion: "1.6")
        let thumbnails = Dictionary(uniqueKeysWithValues: items.compactMap { item in
            MediaStill.photo(at: lib.store.mediaURL(for: item), maxPixel: 200).map { (item.id, $0) }
        })
        #expect(thumbnails.count == 5)

        let data = ProofReportPDF.render(report, thumbnails: thumbnails, timeZone: TimeZone(identifier: "UTC")!)
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount == ProofReportPDF.pageCount(entries: 5))
        #expect(document.pageCount >= 2)
        let text = try #require(document.string)
        for phrase in ["Proof report", "5 selected items", "5 intact", "0 altered", "0 can't be checked",
                       "contentcredentials.org/verify", "c2patool", "made no request"] {
            #expect(text.contains(phrase), "missing: \(phrase)")
        }
        let key = try #require(report.summary.keyFingerprints.first)
        #expect(text.contains(String(key.uppercased().prefix(8))))
        for item in items {
            #expect(text.contains(String(item.sha256.uppercased().prefix(8))), "hash of \(item.title) missing")
        }
        #expect(text.contains("12 Mar 2026"))
        #expect(text.contains("(signed)"))
        #expect(document.page(at: document.pageCount - 1)?.string?.contains("page \(document.pageCount) of \(document.pageCount)") == true)
    }

    @Test("Letter pages hold the same report")
    func letter() {
        let report = ProofReport.assemble(items: [], checks: [:], scope: "Nothing", generatedAt: Date(), appVersion: "1.6")
        let data = ProofReportPDF.render(report, pageSize: ProofReportPDF.letter)
        let document = PDFDocument(data: data)
        #expect(document?.pageCount == 1)
        #expect(document?.page(at: 0)?.bounds(for: .mediaBox).size == ProofReportPDF.letter)
        #expect(document?.string?.contains("None: no signature could be verified") == true)
    }

    @Test("The QR code reads back as the SHA-256")
    func qrCode() throws {
        let hash = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
        let image = try #require(ProofReportPDF.qrCode(hash))
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let features = detector.features(in: CIImage(cgImage: image)).compactMap { $0 as? CIQRCodeFeature }
        #expect(features.first?.messageString == hash)
    }

    @Test("An export can carry the report, listed in SHA256SUMS")
    func exportCarriesReport() async throws {
        let lib = try Self.library()
        let item = try await Self.photo(lib)
        let pdf = Data("%PDF-1.4 test".utf8)
        let bundle = try await EvidenceBundleExporter(store: lib.store, appVersion: "0.1")
            .makeBundle(items: [item], in: lib.dir.appendingPathComponent("out"), proofReport: pdf)
        #expect(try Data(contentsOf: bundle.appendingPathComponent("proof-report.pdf")) == pdf)
        let sums = try String(contentsOf: bundle.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        #expect(sums.contains("\(Hashing.sha256Hex(of: pdf))  proof-report.pdf"))

        let plain = try await EvidenceBundleExporter(store: lib.store, appVersion: "0.1")
            .makeBundle(items: [item], in: lib.dir.appendingPathComponent("plain"))
        #expect(!FileManager.default.fileExists(atPath: plain.appendingPathComponent("proof-report.pdf").path))
    }
}
