import BackgroundTasks
import Foundation
import JackdawKit
import Network
import Observation
import UIKit

/// What is added to captures after signing, without touching the signed files: timestamps
/// added later, the signed note history and witnesses' countersignatures.
@MainActor @Observable
final class TrustCenter {
    static let refreshTaskID = "org.amirite.jackdaw.timestamp"

    let queue: TimestampQueue
    private(set) var jobs: [TimestampJob] = []
    /// From NWPathMonitor, which only watches the phone's own interfaces and sends nothing.
    private(set) var networkAvailable = false
    private(set) var running = false
    /// Bumped whenever notes, witnesses or tokens change, so open views read them again.
    private(set) var revision = 0
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(storeRoot: URL) {
        queue = TimestampQueue(storeRoot: storeRoot)
    }

    func start(model: AppModel) {
        self.model = model
        #if DEBUG
        // UI tests: an authority that can't be reached, so captures are signed offline.
        if ProcessInfo.processInfo.arguments.contains("-JackdawUnreachableTimestamp") {
            model.settings.useTimestamp = true
            model.settings.timestampURL = "https://127.0.0.1:9/"
        }
        #endif
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "org.amirite.jackdaw.path"))
        self.monitor = monitor
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.runIfPossible(ignoreBackoff: false) }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleBackgroundRefresh() }
        })
    }

    private func networkChanged(_ satisfied: Bool) {
        let cameBack = satisfied && !networkAvailable
        networkAvailable = satisfied
        // Only while the app is in use: nothing goes out from a phone left in a pocket.
        if cameBack, UIApplication.shared.applicationState == .active {
            Task { await runIfPossible(ignoreBackoff: true) }
        }
    }

    /// The authority to use, under the same rules as signing: nil when timestamping is off
    /// in Settings or the address isn't HTTPS.
    private var authority: URL? { model?.settings.timestampAuthority }

    var timestampingOn: Bool { authority != nil }

    /// Queues what is owed a timestamp (never while timestamping is off), then tries the queue.
    func refresh() async {
        guard let model, UIApplication.shared.isProtectedDataAvailable else { return }
        if timestampingOn { _ = try? await queue.enqueueOwed(model.items, store: model.store) }
        jobs = await queue.all()
        await runIfPossible(ignoreBackoff: false)
    }

    /// Tries the queue when there is a network, timestamping is on and the library can be
    /// read.
    func runIfPossible(ignoreBackoff: Bool, inBackground: Bool = false) async {
        guard let model, let authority, !running, networkAvailable || inBackground,
              UIApplication.shared.isProtectedDataAvailable,
              inBackground || UIApplication.shared.applicationState == .active else { return }
        jobs = await queue.all()
        guard jobs.contains(where: { $0.failure == nil }) else { return }
        running = true
        let summary = await queue.run(store: model.store, authority: authority, transport: LaterTimestamp.urlSessionTransport,
                                      ignoreBackoff: ignoreBackoff)
        running = false
        jobs = await queue.all()
        if summary.added > 0 {
            revision += 1
            await model.reload()
            // A soft tap when a timestamp lands while the app is in use; SealFeedback
            // keeps it silent in discreet mode, with a live microphone, or when turned off.
            if !inBackground { SealFeedback.play(kind: .timestamped) }
        }
    }

    /// The system's background refresh: tries the queue if the library can be read.
    func backgroundRefresh() async {
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        let satisfied = monitor?.currentPath.status == .satisfied
        if satisfied { await runIfPossible(ignoreBackoff: true, inBackground: true) }
        scheduleBackgroundRefresh()
    }

    /// Asks iOS for a background run while something waits. Not available in the Simulator,
    /// and iOS decides when (or whether) it runs, so the queue is also tried on every return
    /// to the app.
    func scheduleBackgroundRefresh() {
        guard timestampingOn, jobs.contains(where: { $0.failure == nil }) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Empties the queue before a wipe removes its file and the tokens, so a request still
    /// out writes nothing back.
    func wipe() async {
        await queue.clear()
        jobs = []
        revision += 1
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
    }

    // MARK: Timestamp state

    func laterTimestamp(for item: EvidenceItem) -> LaterTimestamp.State? {
        guard let model else { return nil }
        _ = revision
        let job = jobs.first { $0.itemID == item.id && $0.subject == .capture }
        let token = item.signature.timestamped ? nil : LaterTimestamp.token(for: item, in: model.store)
        return LaterTimestamp.state(of: item, job: job, token: token, timestampingOn: timestampingOn)
    }

    /// The timestamp row of an item's facts.
    func timestampFact(for item: EvidenceItem) -> String {
        switch laterTimestamp(for: item) {
        case .atSigning: item.signature.timestampAuthority.flatMap { URL(string: $0)?.host() } ?? "yes"
        case .added: "added later"
        case .waiting: "waiting"
        case .timestampingOff, .failed: "not added"
        case nil: "none"
        }
    }

    /// A note entry's timestamp: when it was added, or that it is waiting.
    func noteTimestamp(item: EvidenceItem, entry: NoteEntry) -> String? {
        guard let model else { return nil }
        let subject = TimestampJob.Subject.note(entrySHA256: entry.sha256)
        let url = model.store.directory(for: item.id).appendingPathComponent(LaterTimestamp.tokenFileName(for: subject))
        if let data = try? Data(contentsOf: url),
           let token = try? RFC3161.parse(response: data, expectedSHA256Hex: entry.sha256, nonce: nil) {
            return "timestamped \(token.genTime.formatted(date: .abbreviated, time: .shortened))"
        }
        guard let job = jobs.first(where: { $0.itemID == item.id && $0.subject == subject }) else { return nil }
        return job.failure == nil ? "timestamp waiting for a connection" : "timestamp couldn't be added"
    }

    // MARK: Notes

    func noteHistory(for item: EvidenceItem) async -> (NoteHistory, [SignedNotes.Check])? {
        guard let model, let history = try? await model.store.noteHistory(for: item) else { return nil }
        let checks = await Task.detached { SignedNotes.verify(history, captureSHA256: item.sha256) }.value
        return (history, checks)
    }

    /// Signs `text` as a new entry of the item's note history and, when timestamping is on,
    /// queues a timestamp over the entry.
    func appendNote(_ text: String, to item: EvidenceItem) async throws {
        guard let model else { return }
        if model.identity == nil { await model.loadIdentity() }
        guard let identity = model.identity else { throw SigningKeyUnavailable(reason: model.identityError) }
        let (_, entry) = try await model.store.appendNote(text, to: item.id, identity: identity)
        if let entry, timestampingOn {
            _ = try? await queue.enqueue(itemID: item.id, subject: .note(entrySHA256: entry.sha256), sha256: entry.sha256)
        }
        revision += 1
        await model.reload()
        await runIfPossible(ignoreBackoff: true)
    }

    // MARK: Witnesses

    func witnesses(for item: EvidenceItem) async -> [(WitnessCountersignature, Witness.Verification)] {
        guard let model else { return [] }
        let stored = await model.store.witnesses(id: item.id)
        let sha = item.sha256
        return await Task.detached { stored.map { ($0, Witness.verify($0, sha256: sha)) } }.value
    }

    /// What this phone sends when it asks for a witness, with the key read from the
    /// capture's own signature.
    func witnessRequest(for item: EvidenceItem) async -> WitnessRequest? {
        guard let model else { return nil }
        let url = model.mediaURL(for: item), mime = item.mimeType
        guard let key = await Task.detached(operation: { DetachedSignature.signerKeySHA256(ofFileAt: url, mimeType: mime) }).value else {
            return nil
        }
        return WitnessRequest(sha256: item.sha256, capturedAt: item.createdAt, requesterKeySHA256: key)
    }

    func addWitness(_ countersignature: WitnessCountersignature, to item: EvidenceItem, request: WitnessRequest) async throws -> Witness.Verification {
        guard let model else { throw CancellationError() }
        let check = try await model.store.addWitness(countersignature, to: item.id, requesterKeySHA256: request.requesterKeySHA256)
        revision += 1
        await model.reload()
        return check
    }
}
