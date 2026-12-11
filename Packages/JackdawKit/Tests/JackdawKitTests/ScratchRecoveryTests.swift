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
}
