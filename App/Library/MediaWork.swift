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

    func check(url: URL, mimeType: String, expectedSHA256: String) -> IntegrityVerdict? {
        guard !Task.isCancelled else { return nil }
        let hash = try? Hashing.sha256Hex(ofFileAt: url)
        // A file that already differs needs no credentials check to be called altered.
        guard let hash, hash == expectedSHA256 else { return .of(recorded: expectedSHA256, current: hash, report: nil) }
        guard !Task.isCancelled else { return nil }
        return .of(recorded: expectedSHA256, current: hash, report: try? ProvenanceVerifier.verify(fileAt: url, mimeType: mimeType))
    }

    /// The same check, keeping the Content Credentials report for the viewer's info panel.
    func inspect(url: URL, mimeType: String, expectedSHA256: String) -> (verdict: IntegrityVerdict, report: VerificationReport?)? {
        guard !Task.isCancelled else { return nil }
        let hash = try? Hashing.sha256Hex(ofFileAt: url)
        guard let hash, hash == expectedSHA256 else { return (.of(recorded: expectedSHA256, current: hash, report: nil), nil) }
        guard !Task.isCancelled else { return nil }
        let report = try? ProvenanceVerifier.verify(fileAt: url, mimeType: mimeType)
        return (.of(recorded: expectedSHA256, current: hash, report: report), report)
    }
}
