import Foundation
import JackdawKit
import LockedCameraCapture
import Observation
import UIKit

/// App-wide state: the store, the signing identity and the queue between them.
@MainActor @Observable
final class AppModel {
    let settings = AppSettings()
    let appLock = AppLock()
    private(set) var items: [EvidenceItem] = []
    private(set) var pendingCount = 0
    private(set) var identity: SigningIdentity?
    private(set) var identityError: String?
    private(set) var lastSigningError: String?
    /// Counts wipes, so a signing pass that was running when one happened can tell.
    private var wipes = 0

    let store: EvidenceStore
    let inbox: CaptureInbox
    let identityStore: IdentityStore
    let scratch: URL
    /// Recordings left in `scratch` by the last run, listed before anything can start a new
    /// one. Recovery takes only these: a recording started from an intent while the app is
    /// still launching lives in the same folder and must be left alone.
    private var interruptedAtLaunch: [URL] = []

    init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jackdaw", isDirectory: true)
        // Recordings in progress live here, not in tmp: iOS may empty tmp while the app is
        // not running, and a recording cut short by a crash must survive until the next launch.
        scratch = support.appendingPathComponent("Recording", isDirectory: true)
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        interruptedAtLaunch = (try? fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? []
        // Captures stay on this device: no iCloud backup of originals or keys.
        var supportURL = support
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? supportURL.setResourceValues(values)

        do {
            store = try EvidenceStore(root: support.appendingPathComponent("Captures", isDirectory: true))
            inbox = try CaptureInbox(root: support.appendingPathComponent("Inbox", isDirectory: true))
        } catch {
            fatalError("Cannot create the capture store: \(error)")
        }
        identityStore = IdentityStore(directory: support.appendingPathComponent("Identity", isDirectory: true))

        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.processInbox() }
        }
    }

    /// UI tests start from a clean slate: no captures, no queue, no PIN, default settings.
    /// Runs before the model (and its settings and PIN lock) is created. Debug builds only.
    static func resetForUITestsIfRequested() {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-JackdawUITestReset") else { return }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jackdaw", isDirectory: true)
        try? FileManager.default.removeItem(at: support)
        if let bundle = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: bundle) }
        SecItemDelete([kSecClass as String: kSecClassGenericPassword] as CFDictionary)
        #endif
    }

    var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start() async {
        RecordingActivityController.endLeftovers()
        cleanUpTemporaryFiles()
        await loadIdentity()
        await recoverInterruptedCaptures()
        await reload()
        await processInbox()
        #if DEBUG
        await DebugSeed.runIfRequested(self)
        #endif
    }

    /// Anything still in the recording folder at launch was cut off when the app last
    /// stopped (crash, memory pressure, dead battery). Repair what can be repaired and queue
    /// it for signing, marked as recovered, rather than lose it.
    func recoverInterruptedCaptures() async {
        let fm = FileManager.default
        let files = interruptedAtLaunch
        interruptedAtLaunch = []
        for file in files {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 0 else { try? fm.removeItem(at: file); continue }
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            var settings = ["origin": "recovered after the app stopped during recording"]
            var duration: TimeInterval?
            let kind: EvidenceItem.Kind
            let format: MediaFormat
            switch file.pathExtension.lowercased() {
            case "wav":
                kind = .audio; format = .wav
                if let seconds = try? RecordingRecovery.repairWAV(at: file) {
                    duration = seconds
                    settings["recovery"] = "WAV header sizes rewritten to match the samples on disk; samples untouched"
                }
            case "mov":
                kind = .video; format = .quickTime
                settings["recovery"] = "file kept as written (fragmented movie)"
            case "dng": kind = .photo; format = .dng
            case "jpg": kind = .photo; format = .jpeg
            default: continue
            }
            let context = captureContext(at: created, location: nil, duration: duration, settings: settings)
            _ = try? await inbox.enqueue(file: file, kind: kind, format: format, context: context)
        }
    }

    func loadIdentity() async {
        let store = identityStore
        let subject = settings.subject
        do {
            identity = try await Task.detached { try store.loadOrCreate(subject: subject) }.value
            identityError = nil
        } catch {
            identityError = error.localizedDescription
        }
    }

    func reload() async {
        items = (try? await store.all()) ?? []
        pendingCount = await inbox.pending().count
    }

    /// Hands a finished recording to the inbox and returns at once; signing follows.
    func submit(file: URL, kind: EvidenceItem.Kind, format: MediaFormat, context: CaptureContext) {
        Task {
            do {
                try await inbox.enqueue(file: file, kind: kind, format: format, context: context)
                pendingCount = await inbox.pending().count
                await processInbox()
            } catch {
                lastSigningError = "Could not save the capture: \(error.localizedDescription)"
            }
        }
    }

    /// Moves captures made from the lock screen into the inbox, then clears each
    /// lock-screen session once it is empty.
    func importLockedCaptures() async {
        let manager = LockedCameraCaptureManager.shared
        for folder in manager.sessionContentURLs {
            let here = captureContext(at: Date(), location: nil, settings: [:])
            _ = await LockedCaptureImporter.importAll(from: folder, into: inbox,
                                                      device: (here.deviceModel, here.systemVersion, here.appVersion))
            let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            if left.isEmpty { try? await manager.invalidateSessionContent(at: folder) }
        }
    }

    func processInbox() async {
        await importLockedCaptures()
        if identity == nil { await loadIdentity() }
        guard let identity, UIApplication.shared.isProtectedDataAvailable else {
            pendingCount = await inbox.pending().count
            return
        }
        let ingestor = EvidenceIngestor(
            store: store,
            signer: ProvenanceSigner(identity: identity, timestampAuthority: settings.timestampAuthority)
        )
        let wipesBefore = wipes
        let signed = await inbox.process(with: ingestor)
        if wipes != wipesBefore {
            // A wipe landed while this pass was signing: whatever it wrote (an item signed
            // with the destroyed key, the sequence counter) goes too.
            let directories = [store.root, inbox.root]
            _ = await Task.detached { PanicWipe.wipe(directories: directories) {} }.value
            await reload()
            return
        }
        let pending = await inbox.pending()
        lastSigningError = pending.compactMap(\.lastError).last
        if !signed.isEmpty { await reload() } else { pendingCount = pending.count }
    }

    func captureContext(at date: Date, location: CaptureLocation?, duration: TimeInterval? = nil, settings captureSettings: [String: String], markers: [TimeInterval] = []) -> CaptureContext {
        CaptureContext(
            capturedAt: date,
            location: location,
            deviceModel: DeviceInfo.modelIdentifier,
            systemVersion: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            appVersion: appVersion,
            duration: duration,
            captureSettings: captureSettings,
            markers: markers.isEmpty ? nil : markers
        )
    }

    func newScratchURL(extension ext: String) -> URL {
        scratch.appendingPathComponent("\(UUID().uuidString).\(ext)")
    }

    // MARK: - Item operations

    func update(_ id: UUID, _ change: @escaping @Sendable (inout EvidenceItem) -> Void) async throws {
        let updated = try await store.update(id: id, change)
        if let index = items.firstIndex(where: { $0.id == id }) { items[index] = updated }
    }

    func delete(_ ids: Set<UUID>) async {
        for id in ids { try? await store.delete(id: id) }
        await reload()
    }

    func mediaURL(for item: EvidenceItem) -> URL { store.mediaURL(for: item) }

    /// Folder names in use, sorted.
    var folders: [String] { Set(items.compactMap(\.folder)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    /// Files items under a folder, or takes them out of one with nil.
    func file(_ ids: Set<UUID>, under folder: String?) async {
        for id in ids {
            try? await update(id) { item in
                guard item.folder != folder else { return }
                item.folder = folder
                item.appendCustody(CustodyEvent(.annotated, detail: folder.map { "Filed under \"\($0)\"" } ?? "Removed from folder"))
            }
        }
    }

    /// Stars or unstars items: the user's mark for key material, kept in the record and the
    /// export index, not in any signed file.
    func star(_ ids: Set<UUID>, _ on: Bool) async {
        for id in ids {
            try? await update(id) { item in
                guard item.isStarred != on else { return }
                item.starred = on
                item.appendCustody(CustodyEvent(.annotated, detail: on ? "Starred" : "Unstarred"))
            }
        }
    }

    /// Renders `item` with `regions` painted black and signs the result as a new item.
    /// The rendered file sits in tmp under the export prefix, so if anything fails, launch
    /// clean-up removes it; it never touches the recording folder, which recovery would sign.
    func makeCoveredCopy(of item: EvidenceItem, regions: [CGRect]) async throws -> EvidenceItem {
        if identity == nil { await loadIdentity() }
        guard let identity else { throw CocoaError(.featureUnsupported) }
        let source = mediaURL(for: item)
        let rendered = FileManager.default.temporaryDirectory.appendingPathComponent("export-cover-\(UUID().uuidString).jpg")
        try await Task.detached(priority: .userInitiated) {
            try CoverRenderer.render(source: source, regions: regions, to: rendered)
        }.value
        let ingestor = EvidenceIngestor(
            store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: settings.timestampAuthority)
        )
        let count = regions.count
        do {
            let copy = try await ingestor.ingestDerived(
                unsignedFile: rendered, format: .jpeg, source: item,
                edit: "\(count) area\(count == 1 ? "" : "s") covered", regions: count, appVersion: appVersion
            )
            try? await update(item.id) {
                $0.appendCustody(CustodyEvent(.derived, detail: "Covered copy made, SHA-256 \(copy.sha256.prefix(16).uppercased())"))
            }
            await reload()
            return copy
        } catch {
            try? FileManager.default.removeItem(at: rendered)
            throw error
        }
    }

    /// Builds and zips an evidence bundle; returns the zip's URL.
    /// Exports, files received for verification and verification reports are copies in the
    /// temporary folder. Delete them as soon as they have been handed on, and at launch, so
    /// no second copy of anything lingers on the device.
    func cleanUpTemporaryFiles() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let entries = (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        for entry in entries where ["export-", "received", "verification-"].contains(where: entry.lastPathComponent.hasPrefix) {
            try? fm.removeItem(at: entry)
        }
    }

    func exportBundle(_ items: [EvidenceItem]) async throws -> URL {
        guard let identity else { throw CocoaError(.featureUnsupported) }
        let exporter = EvidenceBundleExporter(store: store, signerChainPEM: identity.certificateChainPEM, appVersion: appVersion)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        let folder = try await exporter.makeBundle(items: items, in: work)
        let zip = try await Task.detached {
            try EvidenceBundleExporter.zip(folder, to: work.appendingPathComponent("\(folder.lastPathComponent).zip"))
        }.value
        await reload()
        return zip
    }

    /// Erases all evidence, queued captures, scratch and export files, and the signing
    /// key, and resets the certificate name (it can identify the journalist). The PIN
    /// stays, so after a duress wipe the app looks exactly as before, only empty.
    @discardableResult
    func panicWipe() async -> PanicWipe.Report {
        wipes += 1
        let tmp = FileManager.default.temporaryDirectory
        let directories = [store.root, inbox.root, identityStore.directory, scratch, tmp]
        let identityStore = identityStore
        let report = await Task.detached {
            PanicWipe.wipe(directories: directories) { try identityStore.destroyKey() }
        }.value
        let anon = SigningIdentity.SubjectInfo.anonymous
        settings.signerName = anon.commonName
        settings.signerOrganization = anon.organization
        settings.signerCountry = anon.country
        identity = nil
        ThumbnailCache.shared.clear()
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        await reload()
        await loadIdentity()
        return report
    }

    func reissueCertificate() async {
        await loadIdentity()
    }
}
