import Testing
@testable import JackdawKit

@Suite("Integrity verdict")
struct IntegrityVerdictTests {
    let hash = String(repeating: "ab", count: 32)
    func report(_ state: VerificationReport.State) -> VerificationReport {
        VerificationReport(state: state, failures: [], informational: [], rawJSON: "")
    }

    @Test("A file that can't be read is not called altered")
    func unreadable() {
        #expect(IntegrityVerdict.of(recorded: hash, current: nil, report: nil) == .unchecked(reason: "The file couldn't be read, so it wasn't checked."))
        #expect(IntegrityVerdict.of(recorded: hash, current: nil, report: report(.valid)) == .unchecked(reason: "The file couldn't be read, so it wasn't checked."))
    }

    @Test("Matching hash but credentials that couldn't be read: unchecked, not altered")
    func readerFailed() {
        guard case .unchecked = IntegrityVerdict.of(recorded: hash, current: hash, report: nil) else {
            Issue.record("expected unchecked"); return
        }
    }

    @Test("A different hash, or failing or missing credentials, is altered")
    func altered() {
        #expect(IntegrityVerdict.of(recorded: hash, current: String(repeating: "cd", count: 32), report: report(.valid)) == .altered)
        #expect(IntegrityVerdict.of(recorded: hash, current: hash, report: report(.invalid)) == .altered)
        #expect(IntegrityVerdict.of(recorded: hash, current: hash, report: report(.missing)) == .altered)
    }

    @Test("Same hash and good credentials is intact")
    func intact() {
        #expect(IntegrityVerdict.of(recorded: hash, current: hash, report: report(.valid)) == .intact)
        #expect(IntegrityVerdict.of(recorded: hash, current: hash, report: report(.trusted)) == .intact)
    }

    func report(signedSettings: [String: String]) -> VerificationReport {
        var r = report(.valid)
        r.signedCaptureSettings = signedSettings
        return r
    }

    @Test("A lock-screen capture whose hash didn't match at signing is not intact")
    func changedBeforeSigning() {
        let r = report(signedSettings: ["origin": "lock screen (signed after the next unlock)",
                                        "sha256_at_capture_check": "MISMATCH: changed before signing"])
        #expect(IntegrityVerdict.of(recorded: hash, current: hash, report: r) == .changedBeforeSigning)
    }

    @Test("When a capture was signed later, the coverage says so")
    func coverage() {
        #expect(SigningCoverage(signedSettings: [:]) == .atCapture)
        #expect(SigningCoverage(signedSettings: ["origin": "lock screen (signed after the next unlock)",
                                                 "sha256_at_capture_check": "matches"]) == .afterUnlock(hashMatched: true))
        #expect(SigningCoverage(signedSettings: ["origin": "lock screen (signed after the next unlock)",
                                                 "sha256_at_capture_check": "none: the capture ended before its record was written"]) == .afterUnlock(hashMatched: nil))
        #expect(SigningCoverage(signedSettings: ["origin": "recovered after the app stopped during recording"]) == .recovered)
        #expect(SigningCoverage.atCapture.note == nil)
        #expect(SigningCoverage.recovered.note != nil)
        // A matching lock-screen capture, or a recovered one, is still intact; only the note differs.
        #expect(IntegrityVerdict.of(recorded: hash, current: hash, report: report(signedSettings: ["origin": "recovered after the app stopped during recording"])) == .intact)
    }
}
