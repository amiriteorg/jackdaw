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
        try Data(repeating: 7, count: 4096).write(to: old)
        let written = Date().addingTimeInterval(-120)
        try FileManager.default.setAttributes([.modificationDate: written, .creationDate: written], ofItemAtPath: old.path)
        // Just written: may still be in use, so it waits for the next pass.
        try Data(repeating: 8, count: 4096).write(to: session.appendingPathComponent("video-2.mov"))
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
}
