import Foundation
import Testing
@testable import JackdawKit

@Suite("Lock-screen captures")
struct LockedCaptureTests {
    func record(_ name: String, sha: String, at: Double) -> LockedCaptureRecord {
        LockedCaptureRecord(kind: .audio, format: .wav, fileName: name, capturedAt: Date(timeIntervalSince1970: at),
                            sha256AtCapture: sha, duration: 1, deviceModel: "T", systemVersion: "1", appVersion: "0",
                            captureSettings: ["pipeline": "test"])
    }

    @Test("Captures move to the inbox with their capture hash checked; the session folder empties")
    func importAll() async throws {
        let dir = try Fixtures.tempDirectory()
        let session = dir.appendingPathComponent("session")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let inbox = try CaptureInbox(root: dir.appendingPathComponent("inbox"))

        let good = session.appendingPathComponent("a.wav")
        try Fixtures.wav(at: good)
        try record("a.wav", sha: try Hashing.sha256Hex(ofFileAt: good), at: 20).write(to: session)

        let altered = session.appendingPathComponent("b.wav")
        try Fixtures.wav(at: altered)
        try record("b.wav", sha: String(repeating: "0", count: 64), at: 10).write(to: session)

        try record("gone.wav", sha: "x", at: 5).write(to: session)  // record without media

        let imported = await LockedCaptureImporter.importAll(from: session, into: inbox)
        #expect(imported == [.init(fileName: "b.wav", unchangedSinceCapture: false),
                             .init(fileName: "a.wav", unchangedSinceCapture: true)])
        #expect(try FileManager.default.contentsOfDirectory(atPath: session.path).isEmpty)

        let pending = await inbox.pending()
        #expect(pending.count == 2)
        #expect(pending[0].context.captureSettings["sha256_at_capture_check"]?.hasPrefix("MISMATCH") == true)
        #expect(pending[1].context.captureSettings["sha256_at_capture_check"] == "matches")
        #expect(pending[1].context.captureSettings["origin"]?.hasPrefix("lock screen") == true)

        // And they sign like any other capture.
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let signed = await inbox.process(with: EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try .ephemeral(), timestampAuthority: nil)))
        #expect(signed.count == 2)
    }

    @Test("Media without a record (the extension ended before writing one) is imported too, once it has settled")
    func importOrphans() async throws {
        let dir = try Fixtures.tempDirectory()
        let session = dir.appendingPathComponent("session")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let inbox = try CaptureInbox(root: dir.appendingPathComponent("inbox"))

        let old = session.appendingPathComponent("video-1.mov")
        try Self.movieBytes.write(to: old)
        let written = Date().addingTimeInterval(-120)
        try FileManager.default.setAttributes([.modificationDate: written, .creationDate: written], ofItemAtPath: old.path)
        // Just written: may still be in use, so it waits for the next pass.
        try Self.movieBytes.write(to: session.appendingPathComponent("video-2.mov"))
        try Data().write(to: session.appendingPathComponent("empty.jpg"))
        try Data("x".utf8).write(to: session.appendingPathComponent("notes.txt"))

        let imported = await LockedCaptureImporter.importAll(from: session, into: inbox)
        #expect(imported == [.init(fileName: "video-1.mov", unchangedSinceCapture: false)])
        let pending = await inbox.pending()
        #expect(pending.count == 1)
        #expect(pending[0].kind == .video)
        #expect(pending[0].format == .quickTime)
        #expect(pending[0].context.captureSettings["sha256_at_capture_check"]?.hasPrefix("none") == true)
        #expect(abs(pending[0].context.capturedAt.timeIntervalSince(written)) < 2)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: session.path))
        #expect(left == ["video-2.mov", "empty.jpg", "notes.txt"])
    }

    /// The start of a QuickTime movie as the camera writes it (an `ftyp` box), then filler.
    static let movieBytes = Data([0, 0, 0, 20]) + Data("ftypqt  ".utf8) + Data([0, 0, 0, 0]) + Data("qt  ".utf8)
        + Data(repeating: 7, count: 4096)

    @Test("A file without a record is imported as what its bytes are, not what its name says")
    func orphanFormatFromContent() async throws {
        let dir = try Fixtures.tempDirectory()
        let session = dir.appendingPathComponent("session")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let inbox = try CaptureInbox(root: dir.appendingPathComponent("inbox"))
        let written = Date().addingTimeInterval(-120)

        // A JPEG saved under a RAW name, as the lock-screen camera did on the multi-lens camera.
        let misnamed = session.appendingPathComponent("photo-1.dng")
        try Fixtures.image(type: .jpeg, at: misnamed)
        // Bytes that are no capture format at all are left alone, whatever the name.
        let junk = session.appendingPathComponent("photo-2.jpg")
        try Data(repeating: 1, count: 512).write(to: junk)
        for file in [misnamed, junk] {
            try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: file.path)
        }

        let imported = await LockedCaptureImporter.importAll(from: session, into: inbox)
        #expect(imported.map(\.fileName) == ["photo-1.dng"])
        let pending = await inbox.pending()
        #expect(pending.count == 1)
        #expect(pending.first?.kind == .photo)
        #expect(pending.first?.format == .jpeg)
        #expect(FileManager.default.fileExists(atPath: junk.path))
    }

    @Test("Capture formats are told apart by their first bytes")
    func sniffing() throws {
        let dir = try Fixtures.tempDirectory()
        let wav = dir.appendingPathComponent("a.wav"), jpeg = dir.appendingPathComponent("b.bin"), tiff = dir.appendingPathComponent("c.bin")
        try Fixtures.wav(at: wav)
        try Fixtures.image(type: .jpeg, at: jpeg)
        try Fixtures.image(type: .tiff, at: tiff)
        #expect(MediaFormat.sniff(fileAt: wav)?.format == .wav)
        #expect(MediaFormat.sniff(fileAt: jpeg)?.format == .jpeg)
        #expect(MediaFormat.sniff(fileAt: tiff)?.format == .dng)
        #expect(MediaFormat.sniff(Self.movieBytes)?.format == .quickTime)
        #expect(MediaFormat.sniff(Data("{\"kind\":\"photo\"}".utf8)) == nil)
        #expect(MediaFormat.sniff(Data([0xFF])) == nil)
    }
}
