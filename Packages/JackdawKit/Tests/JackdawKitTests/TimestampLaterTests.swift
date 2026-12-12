import Foundation
import Testing
@testable import JackdawCore
@testable import JackdawKit

/// The RFC 3161 fixtures in Tests/Fixtures/rfc3161, made by its make-fixtures.sh with a
/// throwaway test authority, and OpenSSL for tests that answer our own requests.
enum TSAFixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/rfc3161", isDirectory: true)

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    /// OpenSSL 3 or later (LibreSSL's `ts` takes other options); nil when there is none.
    static let openssl: String? = {
        for path in ["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/usr/bin/openssl"]
        where FileManager.default.isExecutableFile(atPath: path) {
            guard let version = try? run(path, ["version"]).output, version.hasPrefix("OpenSSL "),
                  let major = Int(version.dropFirst(8).prefix { $0.isNumber }), major >= 3 else { continue }
            return path
        }
        return nil
    }()

    @discardableResult
    static func run(_ tool: String, _ arguments: [String], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    /// Answers a DER TimeStampReq as the test authority, with `openssl ts -reply`.
    static func reply(to request: Data) throws -> Data {
        let openssl = try #require(openssl)
        let work = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let query = work.appendingPathComponent("query.tsq"), reply = work.appendingPathComponent("reply.tsr")
        let serial = work.appendingPathComponent("serial")
        try request.write(to: query)
        try Data("01\n".utf8).write(to: serial)
        let result = try run(openssl, ["ts", "-reply", "-config", "tsa.cnf", "-queryfile", query.path, "-out", reply.path],
                             environment: ["TSA_SERIAL": serial.path])
        guard result.status == 0 else { throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: result.output]) }
        return try Data(contentsOf: reply)
    }
}

@Suite("RFC 3161 requests and replies")
struct RFC3161Tests {
    let dataSHA256 = "b217b2e3bdda6669b97b9d4dc8c1700cca8f5059a44d39bd08009ab5d546e183"

    @Test("The fixture data hashes to the digest the fixtures were made for")
    func fixtureDigest() throws {
        #expect(Hashing.sha256Hex(of: try TSAFixtures.data("data.bin")) == dataSHA256)
    }

    @Test("Our encoder writes openssl's own query byte for byte: SHA-256 imprint, the nonce, certReq true")
    func encoderMatchesOpenSSL() throws {
        let openssls = try TSAFixtures.data("query.tsq")
        let theirs = try RFC3161.Request.parse(openssls)
        #expect(RFC3161.hex(theirs.sha256) == dataSHA256)
        let ours = RFC3161.Request(sha256: theirs.sha256, nonce: theirs.nonce)
        #expect(ours.der == openssls)
    }

    @Test("A fresh request has a random 64-bit nonce and reads back")
    func freshNonce() throws {
        let a = try RFC3161.Request(sha256Hex: dataSHA256)
        let b = try RFC3161.Request(sha256Hex: dataSHA256)
        #expect(a.nonce != b.nonce)
        #expect(a.nonce.count <= 8 && !a.nonce.isEmpty)
        #expect(try RFC3161.Request.parse(a.der) == a)
        #expect(throws: RFC3161.Failure.self) { try RFC3161.Request(sha256Hex: "abc") }
    }

    @Test("A granted reply gives genTime and the authority's name when the hash and nonce are ours")
    func grantedReply() throws {
        let query = try RFC3161.Request.parse(try TSAFixtures.data("query.tsq"))
        let reply = try TSAFixtures.data("reply.tsr")
        let token = try RFC3161.parse(response: reply, expectedSHA256: query.sha256, nonce: query.nonce)
        #expect(token.authorityName == "Jackdaw Test TSA (TEST ONLY)")
        #expect(token.policy == "1.3.6.1.4.1.99999.1")
        #expect(token.sha256Hex == dataSHA256)
        #expect(token.response == reply)
        // `openssl ts -reply -in reply.tsr -text` prints "Time stamp: Dec 12 15:57:49 2026 GMT".
        let expected = try Date("2026-12-12T15:57:49Z", strategy: .iso8601)
        #expect(abs(token.genTime.timeIntervalSince(expected)) < 1)
    }

    @Test("A reply for another hash, or to another request, is refused")
    func mismatches() throws {
        let query = try RFC3161.Request.parse(try TSAFixtures.data("query.tsq"))
        let reply = try TSAFixtures.data("reply.tsr")
        var otherHash = query.sha256
        otherHash[0] ^= 1
        #expect(throws: RFC3161.Failure.imprintMismatch) {
            try RFC3161.parse(response: reply, expectedSHA256: otherHash, nonce: query.nonce)
        }
        #expect(throws: RFC3161.Failure.nonceMismatch) {
            try RFC3161.parse(response: reply, expectedSHA256: query.sha256, nonce: [1, 2, 3])
        }
    }

    @Test("A rejection is reported with the server's words, and garbage is malformed, not a crash")
    func rejectedAndMalformed() throws {
        let query = try RFC3161.Request.parse(try TSAFixtures.data("query.tsq"))
        do {
            _ = try RFC3161.parse(response: try TSAFixtures.data("reply-rejected.tsr"), expectedSHA256: query.sha256, nonce: query.nonce)
            Issue.record("a rejection was accepted")
        } catch let RFC3161.Failure.rejected(status, text) {
            #expect(status == 2)
            #expect(text?.contains("not supported") == true)
        }
        let reply = try TSAFixtures.data("reply.tsr")
        for cut in [0, 1, 2, 10, reply.count / 2, reply.count - 1] {
            #expect(throws: RFC3161.Failure.self) {
                try RFC3161.parse(response: reply.prefix(cut), expectedSHA256: query.sha256, nonce: query.nonce)
            }
        }
        #expect(throws: RFC3161.Failure.self) {
            try RFC3161.parse(response: Data("<html>sign in</html>".utf8), expectedSHA256: query.sha256, nonce: nil)
        }
    }

    @Test("openssl reads a request from our encoder, and its reply to it passes our checks",
          .enabled(if: TSAFixtures.openssl != nil, "needs OpenSSL 3 or later"))
    func roundTripThroughOpenSSL() throws {
        let openssl = try #require(TSAFixtures.openssl)
        let request = try RFC3161.Request(sha256Hex: dataSHA256)
        let work = try Fixtures.tempDirectory()
        let file = work.appendingPathComponent("ours.tsq")
        try request.der.write(to: file)
        let text = try TSAFixtures.run(openssl, ["ts", "-query", "-in", file.path, "-text"])
        #expect(text.status == 0)
        #expect(text.output.contains("Hash Algorithm: sha256"))
        #expect(text.output.contains("Certificate required: yes"))
        #expect(text.output.uppercased().contains("NONCE: 0X" + RFC3161.hex(request.nonce).uppercased()))
        let reply = try TSAFixtures.reply(to: request.der)
        let token = try RFC3161.parse(response: reply, expectedSHA256: request.sha256, nonce: request.nonce)
        #expect(abs(token.genTime.timeIntervalSinceNow) < 120)
        // And openssl itself accepts that reply for the data and our request.
        let replyFile = work.appendingPathComponent("reply.tsr")
        try reply.write(to: replyFile)
        let verify = try TSAFixtures.run(openssl, ["ts", "-verify", "-in", replyFile.path, "-queryfile", file.path,
                                                   "-CAfile", "test-tsa-ca-ONLY-FOR-TESTS.pem", "-untrusted", "test-tsa-ONLY-FOR-TESTS.pem"])
        #expect(verify.output.contains("Verification: OK"), "\(verify.output)")
    }
}

@Suite("Timestamps added later")
struct TimestampQueueTests {
    let dir: URL
    let store: EvidenceStore
    let identity: SigningIdentity
    let queue: TimestampQueue
    let authority = URL(string: "https://tsa.invalid/")!

    init() throws {
        dir = try Fixtures.tempDirectory()
        store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        identity = try SigningIdentity.ephemeral()
        queue = TimestampQueue(storeRoot: store.root)
    }

    /// A capture signed while the authority was unreachable, as on a phone offline.
    func offlineCapture() async throws -> EvidenceItem {
        let raw = dir.appendingPathComponent("capture-\(UUID().uuidString).jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: URL(string: "http://127.0.0.1:9/tsa")))
        let item = try await ingestor.ingest(unsignedFile: raw, kind: .photo, format: .jpeg,
                                             context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0"))
        #expect(item.custody.contains { $0.action == .timestampUnavailable })
        return item
    }

    @Test("A capture signed offline is queued once; one timestamped at signing is not")
    func enqueueOwed() async throws {
        let offline = try await offlineCapture()
        let raw = dir.appendingPathComponent("online.jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        let online = try await EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))
            .ingest(unsignedFile: raw, kind: .photo, format: .jpeg,
                    context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0"))
        #expect(try await queue.enqueueOwed([offline, online], store: store) == 1)
        #expect(try await queue.enqueueOwed([offline, online], store: store) == 0)
        let jobs = await queue.all()
        #expect(jobs.map(\.itemID) == [offline.id])
        #expect(jobs.first?.sha256 == offline.sha256)
        // The queue persists: a new queue on the same folder reads it back (times to the second).
        let reread = await TimestampQueue(storeRoot: store.root).all()
        #expect(reread.map(\.id) == jobs.map(\.id))
        #expect(reread.map(\.sha256) == jobs.map(\.sha256))
        #expect(reread.map(\.subject) == [.capture])
    }

    @Test("No connection keeps it waiting with the reason; the server refusing marks it failed")
    func waitingAndFailed() async throws {
        let item = try await offlineCapture()
        try await queue.enqueue(itemID: item.id, subject: .capture, sha256: item.sha256)
        _ = await queue.run(store: store, authority: authority, transport: { _, _ in throw URLError(.notConnectedToInternet) })
        var job = try #require(await queue.all().first)
        #expect(job.failure == nil)
        #expect(job.lastError != nil)
        #expect(job.attempts == 1)
        var stored = try #require(try await store.item(id: item.id))
        #expect(LaterTimestamp.state(of: stored, job: job, token: nil, timestampingOn: true) == .waiting(lastError: job.lastError))
        #expect(LaterTimestamp.state(of: stored, job: job, token: nil, timestampingOn: false) == .timestampingOff)

        // Within the backoff nothing is sent; once the network is back it is.
        let rejected = try TSAFixtures.data("reply-rejected.tsr")
        let summary = await queue.run(store: store, authority: authority, transport: { _, _ in Issue.record("sent during backoff"); return rejected })
        #expect(summary.waiting == 1)
        _ = await queue.run(store: store, authority: authority, transport: { _, _ in rejected }, ignoreBackoff: true)
        job = try #require(await queue.all().first)
        #expect(job.failure?.contains("rejected") == true)
        stored = try #require(try await store.item(id: item.id))
        guard case .failed = LaterTimestamp.state(of: stored, job: job, token: nil, timestampingOn: true) else {
            Issue.record("a refused timestamp isn't shown as failed"); return
        }
        // A failed job isn't tried again.
        _ = await queue.run(store: store, authority: authority, transport: { _, _ in Issue.record("retried a failure"); return rejected }, ignoreBackoff: true)
    }

    @Test("A server that says 'waiting', or a garbled reply, keeps the job waiting rather than giving it up")
    func transientRepliesRetry() async throws {
        let item = try await offlineCapture()
        try await queue.enqueue(itemID: item.id, subject: .capture, sha256: item.sha256)
        // TimeStampResp { PKIStatusInfo { status 3 (waiting) } }: RFC 3161 says to ask again later.
        let waiting = Data([0x30, 0x05, 0x30, 0x03, 0x02, 0x01, 0x03])
        _ = await queue.run(store: store, authority: authority, transport: { _, _ in waiting }, ignoreBackoff: true)
        var job = try #require(await queue.all().first)
        #expect(job.failure == nil, "a 'waiting' reply gave the timestamp up for good")
        #expect(job.lastError?.contains("waiting") == true)
        // A reply mangled on the way (a proxy, a captive portal) is no answer from the server.
        _ = await queue.run(store: store, authority: authority, transport: { _, _ in Data([0x00, 0x01, 0x02]) }, ignoreBackoff: true)
        job = try #require(await queue.all().first)
        #expect(job.failure == nil, "a garbled reply gave the timestamp up for good")
        #expect(job.attempts == 2)
    }

    @Test("A granted timestamp is kept as timestamp.tsr beside the untouched file, logged, and leaves the queue",
          .enabled(if: TSAFixtures.openssl != nil, "needs OpenSSL 3 or later"))
    func granted() async throws {
        let item = try await offlineCapture()
        let media = store.mediaURL(for: item)
        let before = try Data(contentsOf: media)
        try await queue.enqueue(itemID: item.id, subject: .capture, sha256: item.sha256)
        let summary = await queue.run(store: store, authority: authority, transport: { url, body in
            #expect(url == URL(string: "https://tsa.invalid/"))
            return try TSAFixtures.reply(to: body)
        })
        #expect(summary.added == 1)
        #expect(await queue.all().isEmpty)
        #expect(try Data(contentsOf: media) == before, "the signed file must never change")
        let token = try #require(LaterTimestamp.token(for: item, in: store))
        #expect(token.authorityName == "Jackdaw Test TSA (TEST ONLY)")
        let stored = try #require(try await store.item(id: item.id))
        let event = try #require(stored.custody.last)
        #expect(event.action == .timestampedLater)
        #expect(event.detail.contains(token.genTime.formatted(.iso8601)))
        #expect(LaterTimestamp.state(of: stored, job: nil, token: token, timestampingOn: true)
                == .added(genTime: token.genTime, authority: token.authorityName))
        // Already done: it isn't queued again.
        #expect(try await queue.enqueueOwed([stored], store: store) == 0)

        // openssl verifies the stored token against the signed file, as the export's README says.
        let openssl = try #require(TSAFixtures.openssl)
        let tsr = store.directory(for: item.id).appendingPathComponent("timestamp.tsr")
        let verify = try TSAFixtures.run(openssl, ["ts", "-verify", "-in", tsr.path, "-data", media.path,
                                                   "-CAfile", "test-tsa-ca-ONLY-FOR-TESTS.pem", "-untrusted", "test-tsa-ONLY-FOR-TESTS.pem"])
        #expect(verify.output.contains("Verification: OK"), "\(verify.output)")
    }

    @Test("A wipe clears the queue and the tokens, and a reply arriving after it writes nothing back")
    func wipe() async throws {
        let item = try await offlineCapture()
        try await queue.enqueue(itemID: item.id, subject: .capture, sha256: item.sha256)
        let token = store.directory(for: item.id).appendingPathComponent("timestamp.tsr")
        let queue = queue, store = store
        let rejected = try TSAFixtures.data("reply-rejected.tsr")
        // The wipe lands while the request is out.
        _ = await queue.run(store: store, authority: authority, transport: { _, _ in
            await queue.clear()
            _ = PanicWipe.wipe(directories: [store.root]) {}
            return rejected
        })
        #expect(await queue.all().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: queue.file.path))
        #expect(!FileManager.default.fileExists(atPath: token.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.root.path).isEmpty)
    }

    @Test("A wipe removes a stored token and the queue file")
    func wipeRemovesTokens() async throws {
        let item = try await offlineCapture()
        try await queue.enqueue(itemID: item.id, subject: .capture, sha256: item.sha256)
        let token = store.directory(for: item.id).appendingPathComponent("timestamp.tsr")
        try TSAFixtures.data("reply.tsr").write(to: token)
        #expect(FileManager.default.fileExists(atPath: queue.file.path))
        await queue.clear()
        _ = PanicWipe.wipe(directories: [store.root]) {}
        #expect(!FileManager.default.fileExists(atPath: token.path))
        #expect(!FileManager.default.fileExists(atPath: queue.file.path))
        #expect(await queue.all().isEmpty)
    }

    @Test("A deleted item's job is dropped without sending anything")
    func deletedItem() async throws {
        let item = try await offlineCapture()
        try await queue.enqueue(itemID: item.id, subject: .capture, sha256: item.sha256)
        try await store.delete(id: item.id)
        _ = await queue.run(store: store, authority: authority, transport: { _, _ in Issue.record("sent for a deleted item"); throw URLError(.cancelled) })
        #expect(await queue.all().isEmpty)
    }

    @Test("State: at signing, never asked, or owed with timestamping off")
    func states() async throws {
        let item = try await offlineCapture()
        #expect(LaterTimestamp.state(of: item, job: nil, token: nil, timestampingOn: true) == .waiting(lastError: nil))
        #expect(LaterTimestamp.state(of: item, job: nil, token: nil, timestampingOn: false) == .timestampingOff)
        var stamped = item
        stamped.signature.timestamped = true
        #expect(LaterTimestamp.state(of: stamped, job: nil, token: nil, timestampingOn: true) == .atSigning)
        let raw = dir.appendingPathComponent("off.jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        let unasked = try await EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))
            .ingest(unsignedFile: raw, kind: .photo, format: .jpeg,
                    context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0"))
        #expect(LaterTimestamp.state(of: unasked, job: nil, token: nil, timestampingOn: true) == nil)
    }

    @Test("Backoff doubles from 30 seconds and stops at an hour")
    func backoff() {
        #expect(TimestampQueue.backoff(attempts: 0) == 0)
        #expect(TimestampQueue.backoff(attempts: 1) == 30)
        #expect(TimestampQueue.backoff(attempts: 2) == 60)
        #expect(TimestampQueue.backoff(attempts: 20) == 3600)
    }
}
