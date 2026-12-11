import Foundation
import Testing
@testable import JackdawKit

@Suite("Recording folder recovery")
struct ScratchRecoveryTests {
    let device = (model: "T", system: "1", app: "0")

    func listing(_ scratch: URL) -> [URL] {
        let fm = FileManager.default
        let temp = ScratchRecovery.tempFolder(in: scratch)
        return ((try? fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? [])
            + ((try? fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)) ?? [])
    }

    @Test("A pre-roll or join left beside a recording is not signed as a recording of its own")
    func skipsIntermediates() async throws {
        let dir = try Fixtures.tempDirectory()
        let scratch = dir.appendingPathComponent("Recording")
        let temp = ScratchRecovery.tempFolder(in: scratch)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let inbox = try CaptureInbox(root: dir.appendingPathComponent("inbox"))

        let id = UUID().uuidString
        try Fixtures.wav(at: scratch.appendingPathComponent("\(id).wav"))
        // As 1.4 left them, beside the recording…
        try Fixtures.wav(at: scratch.appendingPathComponent("\(id).preroll.wav"))
        try Fixtures.wav(at: scratch.appendingPathComponent("\(id).joined.wav"))
        // …and where the recorder keeps them now.
        let other = UUID().uuidString
        try Fixtures.wav(at: temp.appendingPathComponent("\(other).preroll.wav"))
        try Fixtures.wav(at: temp.appendingPathComponent("\(other).joined.wav"))

        let queued = await ScratchRecovery.recoverInterrupted(listing(scratch), into: inbox, device: device)
        #expect(queued.map(\.lastPathComponent) == ["\(id).wav"])
        let pending = await inbox.pending()
        #expect(pending.count == 1)
        #expect(pending.first?.context.captureSettings["origin"]?.hasPrefix("recovered") == true)
        // The intermediates of a run that died are gone; the folder is empty.
        #expect(listing(scratch).filter { $0.lastPathComponent != ScratchRecovery.tempFolderName }.isEmpty)
    }

    @Test("Only files named as the app names recordings are taken")
    func recordingNames() {
        let id = UUID().uuidString
        #expect(ScratchRecovery.isRecording(URL(fileURLWithPath: "/r/\(id).wav")))
        #expect(ScratchRecovery.isRecording(URL(fileURLWithPath: "/r/\(id).mov")))
        #expect(!ScratchRecovery.isRecording(URL(fileURLWithPath: "/r/\(id).preroll.wav")))
        #expect(!ScratchRecovery.isRecording(URL(fileURLWithPath: "/r/\(id).joined.wav")))
        #expect(!ScratchRecovery.isRecording(URL(fileURLWithPath: "/r/notes.wav")))
        #expect(!ScratchRecovery.isRecording(URL(fileURLWithPath: "/r/Temp", isDirectory: true)))
    }

    @Test("A capture that could not be queued keeps its context, and is queued with it on the next pass")
    func unqueuedKeepsContext() async throws {
        let dir = try Fixtures.tempDirectory()
        let scratch = dir.appendingPathComponent("Recording")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let inbox = try CaptureInbox(root: dir.appendingPathComponent("inbox"))
        let file = scratch.appendingPathComponent("\(UUID().uuidString).wav")
        try Fixtures.wav(at: file)
        let context = CaptureContext(capturedAt: Date(timeIntervalSince1970: 1_000), deviceModel: "T", systemVersion: "1",
                                     appVersion: "0", duration: 1, captureSettings: ["encoding": "linear PCM", "input": "test"],
                                     markers: [0.5])

        // The inbox can't take it (its folder is gone, as a full disk would refuse the move).
        try FileManager.default.removeItem(at: inbox.root)
        await #expect(throws: (any Error).self) {
            try await ScratchRecovery.submit(file: file, kind: .audio, format: .wav, context: context, to: inbox)
        }
        #expect(FileManager.default.fileExists(atPath: file.path), "the capture must stay on disk")
        try FileManager.default.createDirectory(at: inbox.root, withIntermediateDirectories: true)

        // Launch recovery leaves it to the retry, which queues it as it was made.
        let recovered = await ScratchRecovery.recoverInterrupted(listing(scratch), into: inbox, device: device)
        #expect(recovered.isEmpty, "a finished capture is not an interrupted one")
        let retried = await ScratchRecovery.retryUnqueued(in: scratch, to: inbox)
        #expect(retried.map(\.lastPathComponent) == [file.lastPathComponent])
        let pending = await inbox.pending()
        #expect(pending.count == 1)
        #expect(pending.first?.context == context)
        #expect(!FileManager.default.fileExists(atPath: ScratchRecovery.sidecarURL(for: file).path))
        #expect(await ScratchRecovery.retryUnqueued(in: scratch, to: inbox).isEmpty)
    }
}
