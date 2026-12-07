import Foundation
import JackdawKit

/// Runs heavy media work (decoding a RAW photo, a video frame) a few jobs at a time.
///
/// Every visible grid cell and filmstrip thumbnail asks for its picture at once. Decoding a
/// 48 MP DNG takes hundreds of megabytes; dozens in parallel put the phone under enough memory
/// pressure that iOS can interrupt the camera, and nothing finishes quickly. Jobs here wait
/// for a slot, and a job whose caller has gone (the cell scrolled away, the page was swiped
/// past) is dropped before it starts.
actor MediaWorkGate {
    static let thumbnails = MediaWorkGate(slots: 2)
    static let viewer = MediaWorkGate(slots: 1)

    private let slots: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(slots: Int) { self.slots = slots }

    /// Runs `work` off this actor once a slot is free; nil if the calling task was
    /// cancelled before its turn.
    func run<T: Sendable>(_ work: @escaping @Sendable () async -> T?) async -> T? {
        if running >= slots {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            running += 1
        }
        defer {
            if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
        }
        guard !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) { await work() }.value
    }
}

/// Re-hashes a stored file and checks its Content Credentials, one file at a time. A check
/// whose caller has moved on (the viewer was swiped to another item) is skipped: hashing and
/// parsing a 100 MB DNG for a page nobody is looking at only delays the one that is.
actor IntegrityChecker {
    static let shared = IntegrityChecker()

    enum Result: Sendable { case intact, altered }

    func check(url: URL, mimeType: String, expectedSHA256: String) -> Result? {
        guard !Task.isCancelled else { return nil }
        guard let hash = try? Hashing.sha256Hex(ofFileAt: url), hash == expectedSHA256 else { return .altered }
        guard !Task.isCancelled else { return nil }
        guard let report = try? ProvenanceVerifier.verify(fileAt: url, mimeType: mimeType),
              report.state == .valid || report.state == .trusted else { return .altered }
        return .intact
    }
}
