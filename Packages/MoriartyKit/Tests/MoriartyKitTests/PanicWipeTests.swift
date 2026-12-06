import Foundation
import Testing
@testable import MoriartyKit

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
}
