import Foundation
import Testing
@testable import JackdawKit

@Suite("Panic wipe and PIN")
struct PanicWipeTests {
    @Test("Wipe empties every directory, keeps the directories, and destroys the key")
    func wipe() throws {
        let root = try Fixtures.tempDirectory()
        let evidence = root.appendingPathComponent("Evidence"), inbox = root.appendingPathComponent("Inbox")
        for dir in [evidence, inbox] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("item"), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: dir.appendingPathComponent("item/file.bin"))
            try Data("y".utf8).write(to: dir.appendingPathComponent("loose.bin"))
        }
        var keyCalls = 0
        let report = PanicWipe.wipe(directories: [evidence, inbox, root.appendingPathComponent("missing")]) { keyCalls += 1 }
        #expect(report == PanicWipe.Report(removedItems: 4, keyDestroyed: true, failures: []))
        #expect(keyCalls == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: evidence.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).isEmpty)
    }

    @Test("A key that can't be destroyed is reported, and files are still wiped")
    func wipeKeyFailure() throws {
        let dir = try Fixtures.tempDirectory()
        try Data("x".utf8).write(to: dir.appendingPathComponent("a"))
        struct Boom: Error {}
        let report = PanicWipe.wipe(directories: [dir]) { throw Boom() }
        #expect(report.removedItems == 1)
        #expect(!report.keyDestroyed)
        #expect(report.failures.count == 1)
    }

    @Test("PIN check distinguishes unlock, duress and wrong; hashes are salted")
    func pin() {
        let lock = PINLock(unlock: PINLock.hash("4821", rounds: 1_000), duress: PINLock.hash("0000", rounds: 1_000))
        #expect(lock.check("4821") == .unlocked)
        #expect(lock.check("0000") == .duress)
        #expect(lock.check("1234") == .wrong)
        #expect(lock.check("") == .wrong)
        #expect(PINLock.hash("4821", rounds: 1_000).salt != PINLock.hash("4821", rounds: 1_000).salt)
        #expect(!PINLock().isEnabled)
    }

    @Test("PINs in other digit scripts read as ASCII; other characters are refused")
    func pinDigitsNormalised() {
        #expect(PINLock.normalized("4821") == "4821")
        #expect(PINLock.normalized("\u{0664}\u{0668}\u{0662}\u{0661}") == "4821")  // Arabic-Indic
        #expect(PINLock.normalized("\u{FF14}\u{FF18}\u{FF12}\u{FF11}") == "4821")  // full-width
        #expect(PINLock.normalized("\u{0AEA}\u{0AEE}\u{0AE8}\u{0AE7}") == "4821")  // Gujarati
        #expect(PINLock.normalized("48\u{00BD}1") == nil)  // vulgar fraction: a number, not a digit
        #expect(PINLock.normalized("48\u{00B2}1") == nil)  // superscript two
        #expect(PINLock.normalized("48\u{2167}1") == nil)  // Roman numeral
        #expect(PINLock.normalized("48a1") == nil)
        #expect(PINLock.normalized("") == "")

        // A PIN set in one script opens with the same digits typed in another.
        let lock = PINLock(unlock: PINLock.hash("\u{FF14}\u{FF18}\u{FF12}\u{FF11}", rounds: 1_000), duress: PINLock.hash("0000", rounds: 1_000))
        #expect(lock.check("4821") == .unlocked)
        #expect(lock.check("\u{0664}\u{0668}\u{0662}\u{0661}") == .unlocked)
        #expect(lock.check("\u{0660}\u{0660}\u{0660}\u{0660}") == .duress)
        #expect(lock.check("48\u{00BD}1") == .wrong)

        // A PIN hashed as typed by an earlier version still opens when typed the same way.
        let legacy = PINLock(unlock: PINLock.Hash(salt: Data(repeating: 7, count: 16),
                                                  digest: PINLock.derive("\u{0664}\u{0668}\u{0662}\u{0661}", salt: Data(repeating: 7, count: 16), rounds: 1_000),
                                                  rounds: 1_000))
        #expect(legacy.check("\u{0664}\u{0668}\u{0662}\u{0661}") == .unlocked)
        #expect(legacy.check("1111") == .wrong)
    }

    @Test("A check derives two hashes whether or not a second PIN is set")
    func pinCheckCostHidesSecondPIN() {
        let unlock = PINLock.hash("4821", rounds: 1_000)
        for lock in [PINLock(unlock: unlock), PINLock(unlock: unlock, duress: PINLock.hash("0000", rounds: 1_000))] {
            for pin in ["4821", "0000", "1234"] {
                var rounds: [Int] = []
                _ = lock.check(pin) { pin, hash in rounds.append(hash.rounds); return PINLock.matches(pin, hash) }
                // Two derivations of the same cost: the time taken can't tell the locks apart.
                #expect(rounds == [1_000, 1_000], "\(lock.duress == nil ? "without" : "with") a second PIN, \(pin)")
            }
        }
        // The stand-in never opens anything.
        #expect(PINLock(unlock: unlock).check("0000") == .wrong)
    }

    @Test("Wrong PINs: free tries, then a wait that grows; a clock set back doesn't shorten it")
    func throttle() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        for failures in 0..<5 {
            #expect(PINLock.wait(failures: failures, lastFailure: now, now: now) == 0)
        }
        #expect(PINLock.wait(failures: 5, lastFailure: now, now: now) == 60)
        #expect(PINLock.wait(failures: 5, lastFailure: now, now: now.addingTimeInterval(45)) == 15)
        #expect(PINLock.wait(failures: 5, lastFailure: now, now: now.addingTimeInterval(61)) == 0)
        #expect(PINLock.wait(failures: 6, lastFailure: now, now: now) == 300)
        #expect(PINLock.wait(failures: 7, lastFailure: now, now: now) == 900)
        #expect(PINLock.wait(failures: 8, lastFailure: now, now: now) == 3600)
        #expect(PINLock.wait(failures: 40, lastFailure: now, now: now) == 3600)
        // Clock moved back an hour: the full wait applies again, not a negative one.
        #expect(PINLock.wait(failures: 5, lastFailure: now, now: now.addingTimeInterval(-3600)) == 60)
        #expect(PINLock.wait(failures: 5, lastFailure: nil, now: now) == 0)
    }
}
