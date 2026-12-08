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
}
