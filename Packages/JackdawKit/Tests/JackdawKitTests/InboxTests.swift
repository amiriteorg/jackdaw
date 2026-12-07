import Foundation
import Testing
@testable import JackdawKit

@Suite("Signing queue")
struct InboxTests {
    @Test("A capture queued while a pass is signing is signed in that pass")
    func queuedDuringAPass() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let inbox = try CaptureInbox(root: dir.appendingPathComponent("inbox"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        @Sendable func enqueue(_ name: String) async throws {
            let raw = dir.appendingPathComponent("\(name).wav")
            try Fixtures.wav(at: raw)
            try await inbox.enqueue(file: raw, kind: .audio, format: .wav,
                                    context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0", duration: 1))
        }
        try await enqueue("first")
        let addedSecond = ManagedFlag()
        // The second capture arrives while the first is being signed (a photo taken while
        // a long video signs). A second call to process() returns at once, so this pass
        // must pick it up or it waits for the next unlock.
        let signed = await inbox.process(with: ingestor) { _ in
            guard addedSecond.setOnce() else { return }
            try? await enqueue("second")
            #expect(await inbox.process(with: ingestor).isEmpty, "a concurrent pass should defer to the running one")
        }
        #expect(signed.count == 2)
        #expect(await inbox.pending().isEmpty)
        #expect(try await store.all().count == 2)
    }
}

/// Set once, from any task.
final class ManagedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false
    /// True the first time only.
    func setOnce() -> Bool { lock.withLock { defer { set = true }; return !set } }
}
