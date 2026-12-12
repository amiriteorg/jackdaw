import Foundation

/// Something signed without a timestamp (the authority was unreachable), waiting to have one
/// added over its hash. The signed file itself is never touched: the token goes beside it.
public struct TimestampJob: Codable, Sendable, Hashable, Identifiable {
    public enum Subject: Codable, Sendable, Hashable {
        /// The signed capture file.
        case capture
        /// One entry of the signed note history, by the SHA-256 of its signed payload.
        case note(entrySHA256: String)
    }

    public var id: UUID
    public var itemID: UUID
    public var subject: Subject
    /// The SHA-256 (hex) the timestamp is asked for.
    public var sha256: String
    public var queuedAt: Date
    public var attempts: Int
    public var lastAttempt: Date?
    /// Why the last try didn't get through (no connection, a server error); it is tried again.
    public var lastError: String?
    /// Set when the authority refused, or answered with a token that doesn't fit this hash:
    /// trying again won't help, so it isn't.
    public var failure: String?

    /// The token's file name in the item's folder.
    public var tokenFileName: String { LaterTimestamp.tokenFileName(for: subject) }
}

/// Sends a DER TimeStampReq to the authority and returns the DER reply.
public typealias TimestampTransport = @Sendable (_ authority: URL, _ request: Data) async throws -> Data

public enum TimestampTransportError: Error, LocalizedError, Equatable {
    case http(Int)
    /// The server answered with something other than a timestamp, as a captive portal does.
    case notATimestampReply(String?)
    case tooLarge

    public var errorDescription: String? {
        switch self {
        case .http(let code): "The timestamp server answered HTTP \(code)."
        case .notATimestampReply(let type): "The server didn't answer with a timestamp" + (type.map { " (it sent \($0))" } ?? "") + "."
        case .tooLarge: "The timestamp server's reply was too large."
        }
    }
}

public enum LaterTimestamp {
    public static let captureTokenFileName = "timestamp.tsr"

    public static func tokenFileName(for subject: TimestampJob.Subject) -> String {
        switch subject {
        case .capture: captureTokenFileName
        case .note(let hash): "note-\(hash.prefix(16)).tsr"
        }
    }

    /// The token added later for an item's signed file, read back and checked against its
    /// hash; nil when there is none or it doesn't fit.
    public static func token(for item: EvidenceItem, in store: EvidenceStore) -> RFC3161.Token? {
        let url = store.directory(for: item.id).appendingPathComponent(captureTokenFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? RFC3161.parse(response: data, expectedSHA256Hex: item.sha256, nonce: nil)
    }

    /// Whether `item` was signed while the authority couldn't be reached, so it needs a token
    /// added later (whether it has one is the token file's to say).
    public static func isOwed(_ item: EvidenceItem) -> Bool {
        !item.signature.timestamped && item.custody.contains { $0.action == .timestampUnavailable }
    }

    /// How a capture's timestamp stands, said plainly. nil when no timestamp was ever asked
    /// for (timestamping was off when it was signed).
    public enum State: Equatable, Sendable {
        /// Timestamped at signing, inside its Content Credentials.
        case atSigning
        case waiting(lastError: String?)
        /// Owed one, but timestamping is now off in Settings, so nothing is sent.
        case timestampingOff
        case added(genTime: Date, authority: String?)
        case failed(String)
    }

    public static func state(of item: EvidenceItem, job: TimestampJob?, token: RFC3161.Token?, timestampingOn: Bool) -> State? {
        if item.signature.timestamped { return .atSigning }
        if let token { return .added(genTime: token.genTime, authority: token.authorityName) }
        if let job {
            if let failure = job.failure { return .failed(failure) }
            return timestampingOn ? .waiting(lastError: job.lastError) : .timestampingOff
        }
        guard isOwed(item) else { return nil }
        return timestampingOn ? .waiting(lastError: nil) : .timestampingOff
    }

    /// Posts the request over HTTPS only, with no cookies, cache or redirects (a redirect
    /// could move the request to plain HTTP or another host), and reads at most 256 KB back.
    public static let urlSessionTransport: TimestampTransport = { authority, body in
        guard authority.scheme?.lowercased() == "https" else { throw URLError(.unsupportedURL) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: authority)
        request.httpMethod = "POST"
        request.setValue(RFC3161.requestContentType, forHTTPHeaderField: "Content-Type")
        request.setValue(RFC3161.replyContentType, forHTTPHeaderField: "Accept")
        request.httpBody = body
        // Streamed, so a reply over the limit is dropped as it arrives rather than held in
        // memory whole first.
        let limit = 256 * 1024
        let (bytes, response) = try await session.bytes(for: request, delegate: RefuseRedirects())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else { throw TimestampTransportError.http(http.statusCode) }
        let type = http.value(forHTTPHeaderField: "Content-Type")
        guard type?.lowercased().contains("timestamp-reply") == true else { throw TimestampTransportError.notATimestampReply(type) }
        guard http.expectedContentLength <= Int64(limit) else { throw TimestampTransportError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= limit else { throw TimestampTransportError.tooLarge }
        }
        return data
    }

    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }
}

/// The persistent queue of timestamps still to add, in the evidence store's folder (so a
/// wipe of the store takes it too).
public actor TimestampQueue {
    public nonisolated let file: URL
    private var jobs: [TimestampJob] = []
    private var loaded = false
    /// Bumped by `clear`, so a pass that was waiting on the network when a wipe ran writes
    /// nothing back.
    private var generation = 0

    public init(storeRoot: URL) {
        file = storeRoot.appendingPathComponent("timestamp-queue.json")
    }

    /// Reads the queue. A file that exists but can't be read (locked by data protection) is
    /// left alone, and nothing is written over it until it can be.
    private func load() -> Bool {
        if loaded { return true }
        if FileManager.default.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file),
                  let stored = try? JSONCoding.decoder().decode([TimestampJob].self, from: data) else { return false }
            jobs = stored
        } else {
            jobs = []
        }
        loaded = true
        return true
    }

    private func save() throws {
        let data = try JSONCoding.encoder().encode(jobs)
        try data.write(to: file, options: EvidenceStore.writeOptions)
    }

    public func all() -> [TimestampJob] {
        _ = load()
        return jobs
    }

    /// Queues a timestamp for `sha256`; false when it was already queued or the queue can't
    /// be read now.
    @discardableResult
    public func enqueue(itemID: UUID, subject: TimestampJob.Subject, sha256: String, now: Date = Date()) throws -> Bool {
        guard load() else { throw CocoaError(.fileReadNoPermission) }
        guard !jobs.contains(where: { $0.itemID == itemID && $0.subject == subject }) else { return false }
        jobs.append(TimestampJob(id: UUID(), itemID: itemID, subject: subject, sha256: sha256, queuedAt: now, attempts: 0))
        try save()
        return true
    }

    /// Queues every capture in `items` that is owed a timestamp and has neither a job nor a
    /// token. Returns how many were added.
    @discardableResult
    public func enqueueOwed(_ items: [EvidenceItem], store: EvidenceStore, now: Date = Date()) throws -> Int {
        guard load() else { throw CocoaError(.fileReadNoPermission) }
        var added = 0
        for item in items where LaterTimestamp.isOwed(item) {
            guard !jobs.contains(where: { $0.itemID == item.id && $0.subject == .capture }) else { continue }
            let token = store.directory(for: item.id).appendingPathComponent(LaterTimestamp.captureTokenFileName)
            guard !FileManager.default.fileExists(atPath: token.path) else { continue }
            jobs.append(TimestampJob(id: UUID(), itemID: item.id, subject: .capture, sha256: item.sha256, queuedAt: now, attempts: 0))
            added += 1
        }
        if added > 0 { try save() }
        return added
    }

    /// Empties the queue in memory; the file goes with the wipe of the store's folder.
    public func clear() {
        generation += 1
        jobs = []
        loaded = false
    }

    /// Forgets the jobs of deleted items.
    public func remove(itemIDs: Set<UUID>) throws {
        guard load() else { return }
        let before = jobs.count
        jobs.removeAll { itemIDs.contains($0.itemID) }
        if jobs.count != before { try save() }
    }

    /// Seconds to wait after a failed try before the next: 30 s doubling to an hour.
    static func backoff(attempts: Int) -> TimeInterval {
        guard attempts > 0 else { return 0 }
        return min(30 * pow(2, Double(min(attempts - 1, 10))), 3600)
    }

    public struct RunSummary: Sendable, Equatable {
        public var added = 0
        public var waiting = 0
        public var failed = 0
    }

    /// Tries each job that is due. `ignoreBackoff` when the network has just come back.
    public func run(store: EvidenceStore, authority: URL, transport: TimestampTransport,
                    ignoreBackoff: Bool = false, now: @Sendable () -> Date = { Date() }) async -> RunSummary {
        var summary = RunSummary()
        guard load() else { return summary }
        let startGeneration = generation
        for job in jobs where job.failure == nil {
            guard generation == startGeneration else { return summary }
            if !ignoreBackoff, let last = job.lastAttempt, now().timeIntervalSince(last) < Self.backoff(attempts: job.attempts) {
                summary.waiting += 1
                continue
            }
            let folder = store.directory(for: job.itemID)
            guard let item = try? await store.item(id: job.itemID) else {
                // Deleted (or wiped) since it was queued.
                if !FileManager.default.fileExists(atPath: folder.path) { finish(job, generation: startGeneration) }
                continue
            }
            let tokenURL = folder.appendingPathComponent(job.tokenFileName)
            if FileManager.default.fileExists(atPath: tokenURL.path) {
                finish(job, generation: startGeneration)
                continue
            }
            let outcome: Result<RFC3161.Token, Error>
            do {
                let request = try RFC3161.Request(sha256Hex: job.sha256)
                let reply = try await transport(authority, request.der)
                outcome = .success(try RFC3161.parse(response: reply, expectedSHA256: request.sha256, nonce: request.nonce))
            } catch {
                outcome = .failure(error)
            }
            guard generation == startGeneration else { return summary }
            switch outcome {
            case .success(let token):
                // The folder must already exist: a token is never the thing that recreates
                // an item that was deleted or wiped meanwhile.
                guard FileManager.default.fileExists(atPath: folder.path),
                      (try? token.response.write(to: tokenURL, options: EvidenceStore.writeOptions)) != nil else {
                    record(job, error: "The timestamp couldn't be saved.", permanent: false, now: now(), generation: startGeneration)
                    summary.waiting += 1
                    continue
                }
                let when = token.genTime.formatted(.iso8601)
                let by = token.authorityName.map { " by \($0)" } ?? ""
                let what: String
                switch job.subject {
                case .capture: what = "Timestamp added\(by): \(when); the signed file is unchanged; token \(job.tokenFileName)"
                case .note(let hash): what = "Note entry \(hash.prefix(16).uppercased()) timestamped\(by): \(when); token \(job.tokenFileName)"
                }
                let at = now()
                _ = try? await store.update(id: item.id) { $0.appendCustody(CustodyEvent(.timestampedLater, at: at, detail: what)) }
                finish(job, generation: startGeneration)
                summary.added += 1
            case .failure(let error as RFC3161.Failure) where error.isPermanent:
                record(job, error: error.localizedDescription, permanent: true, now: now(), generation: startGeneration)
                summary.failed += 1
            case .failure(let error):
                record(job, error: error.localizedDescription, permanent: false, now: now(), generation: startGeneration)
                summary.waiting += 1
            }
        }
        return summary
    }

    private func finish(_ job: TimestampJob, generation expected: Int) {
        guard generation == expected else { return }
        jobs.removeAll { $0.id == job.id }
        try? save()
    }

    private func record(_ job: TimestampJob, error: String, permanent: Bool, now: Date, generation expected: Int) {
        guard generation == expected, let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        jobs[index].attempts += 1
        jobs[index].lastAttempt = now
        if permanent { jobs[index].failure = error } else { jobs[index].lastError = error }
        try? save()
    }
}
