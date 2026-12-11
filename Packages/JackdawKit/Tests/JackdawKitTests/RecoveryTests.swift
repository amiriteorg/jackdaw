import AVFoundation
import Foundation
import Testing
@testable import JackdawKit

@Suite("Recovering interrupted recordings")
struct RecoveryTests {
    /// Zeroes the size fields the way an interrupted writer leaves them.
    func breakHeader(_ url: URL) throws {
        var bytes = try Data(contentsOf: url)
        bytes.replaceSubrange(4..<8, with: [0, 0, 0, 0])
        let data = try #require(bytes.range(of: Data("data".utf8)))
        bytes.replaceSubrange(data.upperBound..<(data.upperBound + 4), with: [0, 0, 0, 0])
        try bytes.write(to: url)
    }

    @Test("A WAV with zeroed sizes is repaired without changing any sample")
    func repairsHeader() throws {
        let dir = try Fixtures.tempDirectory()
        let url = dir.appendingPathComponent("rec.wav")
        try Fixtures.wav(at: url)
        let original = try Data(contentsOf: url)
        try breakHeader(url)
        #expect(try Data(contentsOf: url) != original)

        let duration = try RecordingRecovery.repairWAV(at: url)
        #expect(abs(duration - 1.0) < 0.01)
        #expect(try Data(contentsOf: url) == original, "repair must restore the exact original bytes")
        #expect(try AVAudioFile(forReading: url).length == 48_000)
    }

    @Test("A repaired recording signs and verifies")
    func repairedSigns() throws {
        let dir = try Fixtures.tempDirectory()
        let url = dir.appendingPathComponent("rec.wav")
        try Fixtures.wav(at: url)
        try breakHeader(url)
        try RecordingRecovery.repairWAV(at: url)
        let signed = dir.appendingPathComponent("signed.wav")
        let manifest = try ManifestFactory.manifestJSON(kind: .audio, format: .wav, title: "t",
            context: CaptureContext(capturedAt: Date(), deviceModel: "T", systemVersion: "1", appVersion: "0"))
        _ = try ProvenanceSigner(identity: try .ephemeral(), timestampAuthority: nil)
            .sign(source: url, destination: signed, mimeType: "audio/wav", manifestJSON: manifest)
        #expect(try ProvenanceVerifier.verify(fileAt: signed, mimeType: "wav").isIntact)
    }

    @Test("A file that is not a WAV is refused")
    func refusesNonWAV() throws {
        let url = try Fixtures.tempDirectory().appendingPathComponent("x.wav")
        try Data("not audio at all".utf8).write(to: url)
        #expect(throws: RecordingRecovery.RecoveryError.notWAV) { try RecordingRecovery.repairWAV(at: url) }
    }

    @Test("A partial recording is signed with all its settings and how it ended")
    func partialSettings() {
        let ended = RecordingEndedEarly(reason: "iOS reset its audio services", settings: ["encoding": "linear PCM", "input": "mic"])
        #expect(RecordingEndedEarly.partialSettings(after: ended) == [
            "encoding": "linear PCM", "input": "mic", "ended": "recording stopped early: iOS reset its audio services"
        ])
        // An error that carries no settings still says how it ended.
        let other = CocoaError(.fileWriteOutOfSpace)
        #expect(RecordingEndedEarly.partialSettings(after: other) == ["ended": "recording stopped early: \(other.localizedDescription)"])
    }
}
