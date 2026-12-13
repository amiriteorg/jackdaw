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
    /// Names of files and folders in tmp that a copy or export is still writing; clean-up
    /// leaves them alone.
    @ObservationIgnored private var temporaryInUse: Set<String> = []
    /// Names, numbers and links found across the library, and which captures share them.
    /// Built on the device from titles, notes, transcripts and text read from photos.
    private(set) var caseIndex: CaseIndex?
    /// The text each capture had when `caseIndex` was built.
    private var caseIndexSource: [UUID: String]?

    let store: EvidenceStore
    let inbox: CaptureInbox
    let identityStore: IdentityStore
    /// Timestamps added later, signed notes and witnesses (TrustCenter.swift).
    let trust: TrustCenter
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
        interruptedAtLaunch = [scratch, ScratchRecovery.tempFolder(in: scratch)].flatMap {
            (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? []
        }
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
        trust = TrustCenter(storeRoot: store.root)

        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // A launch while the phone was locked couldn't read the library: read it now.
            Task { @MainActor in await self?.reload(); await self?.processInbox() }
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
        trust.start(model: self)
        await processInbox()
        #if DEBUG
        await DebugSeed.runIfRequested(self)
        #endif
    }

    /// Anything still in the recording folder at launch was cut off when the app last
    /// stopped (crash, memory pressure, dead battery). Repair what can be repaired and queue
    /// it for signing, marked as recovered, rather than lose it.
    func recoverInterruptedCaptures() async {
        let files = interruptedAtLaunch
        interruptedAtLaunch = []
        let here = captureContext(at: Date(), location: nil, settings: [:])
        await ScratchRecovery.recoverInterrupted(files, into: inbox, device: (here.deviceModel, here.systemVersion, here.appVersion))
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
        // While the phone is locked the records can't be read and would all be skipped;
        // keep what is shown until protectedDataDidBecomeAvailable reloads.
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        items = (try? await store.all()) ?? []
        pendingCount = await inbox.pending().count
    }

    /// Hands a finished recording to the inbox and returns at once; signing follows.
    /// `queued` hears nil once the capture is safely queued, or the error if it couldn't be:
    /// then it stays in the recording folder with its context and is queued again on the
    /// next pass of the inbox.
    func submit(file: URL, kind: EvidenceItem.Kind, format: MediaFormat, context: CaptureContext,
                queued: (@MainActor (Error?) -> Void)? = nil) {
        Task {
            do {
                try await ScratchRecovery.submit(file: file, kind: kind, format: format, context: context, to: inbox)
            } catch {
                lastSigningError = "Could not queue the capture for signing: \(error.localizedDescription)"
                queued?(error)
                return
            }
            queued?(nil)
            pendingCount = await inbox.pending().count
            await processInbox()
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
        await ScratchRecovery.retryUnqueued(in: scratch, to: inbox)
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
        await trust.refresh()
    }

    func captureContext(
        at date: Date,
        location: CaptureLocation?,
        duration: TimeInterval? = nil,
        settings captureSettings: [String: String],
        markers: [TimeInterval] = [],
        environment: EnvironmentalContext? = nil
    ) -> CaptureContext {
        var context = CaptureContext(
            capturedAt: date,
            location: location,
            deviceModel: DeviceInfo.modelIdentifier,
            systemVersion: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            appVersion: appVersion,
            duration: duration,
            captureSettings: captureSettings,
            markers: markers.isEmpty ? nil : markers,
            environment: environment
        )
        let folder = settings.captureFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        context.folder = folder.isEmpty ? nil : folder
        // A walkthrough step being captured files into its folder, titled with the step.
        FieldTools.shared.apply(to: &context)
        return context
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

    /// Renders `item` with `regions` covered in `style` and signs the result as a new item.
    func makeCoveredCopy(of item: EvidenceItem, regions: [CGRect], style: CoverRenderer.Style = .black) async throws -> EvidenceItem {
        if identity == nil { await loadIdentity() }
        guard identity != nil else { throw SigningKeyUnavailable(reason: identityError) }
        let source = mediaURL(for: item)
        let rendered = Self.copyURL(extension: "jpg")
        let count = regions.count
        return try await signCopy(of: item, at: rendered, format: .jpeg, kind: "Covered",
                                  edit: "\(count) area\(count == 1 ? "" : "s") \(style.pastTense)", regions: count) {
            try CoverRenderer.render(source: source, regions: regions, style: style, to: rendered)
            return nil
        }
    }

    /// A copy to share: the same picture or sound, without location, device or capture
    /// details, signed as a copy that names the original only by fingerprint.
    func makeCleanCopy(of item: EvidenceItem) async throws -> EvidenceItem {
        let source = mediaURL(for: item)
        switch item.kind {
        case .photo:
            let rendered = Self.copyURL(extension: "jpg")
            return try await signCopy(of: item, at: rendered, format: .jpeg, kind: "Clean", edit: "Metadata removed",
                                      method: ManifestFactory.DerivedMethod.clean) {
                try CoverRenderer.render(source: source, regions: [], to: rendered)
                return nil
            }
        case .audio, .video:
            return try await makeEditedCopy(of: item, keep: nil, mute: [])
        case .log:
            // The log's device and calibration are part of the measurement, not extras to strip.
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "A noise log has no clean copy; share the signed original."])
        }
    }

    /// A recording cut to `keep` (nil: all of it) with `mute` stretches silenced (audio only),
    /// and no metadata from the original.
    func makeEditedCopy(of item: EvidenceItem, keep: Range<TimeInterval>?, mute: [Range<TimeInterval>]) async throws -> EvidenceItem {
        let source = mediaURL(for: item)
        var parts: [String] = []
        var details: [String: String] = [:]
        if let keep {
            parts.append("Trimmed to \(CaptureScreen.clock(keep.lowerBound))–\(CaptureScreen.clock(keep.upperBound))")
            details["kept_seconds"] = String(format: "%.2f-%.2f", keep.lowerBound, keep.upperBound)
        }
        if !mute.isEmpty {
            parts.append(mute.map { "muted \(CaptureScreen.clock($0.lowerBound))–\(CaptureScreen.clock($0.upperBound))" }.joined(separator: ", "))
            details["muted_seconds"] = mute.map { String(format: "%.2f-%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: ",")
        }
        let edit = parts.isEmpty ? "Metadata removed" : parts.joined(separator: "; ")
        let kind = parts.isEmpty ? "Clean" : "Edited"
        if item.kind == .video {
            let rendered = Self.copyURL(extension: "mov")
            return try await signCopy(of: item, at: rendered, format: .quickTime, kind: kind, edit: edit,
                                      method: ManifestFactory.DerivedMethod.video, details: details) {
                try await VideoEditor.copyMovie(from: source, to: rendered, keep: keep)
            }
        }
        let rendered = Self.copyURL(extension: "wav")
        return try await signCopy(of: item, at: rendered, format: .wav, kind: kind, edit: edit,
                                  method: ManifestFactory.DerivedMethod.audio, details: details) {
            try AudioEditor.copyWAV(from: source, to: rendered, keep: keep, mute: mute)
        }
    }

    /// The rendered file sits in tmp under the export prefix, so if anything fails, launch
    /// clean-up removes it; it never touches the recording folder, which recovery would sign.
    static func copyURL(extension ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("export-copy-\(UUID().uuidString).\(ext)")
    }

    /// Renders a copy off the main thread (`render` returns its length when it changes),
    /// signs it as derived from `item`, and notes it in the original's history. `copyKind` is
    /// the copy's own kind when it isn't the original's (a comparison still from a video).
    func signCopy(of item: EvidenceItem, at rendered: URL, format: MediaFormat, kind: String, edit: String,
                  regions: Int = 0, method: String = ManifestFactory.DerivedMethod.cover, details: [String: String] = [:],
                  copyKind: EvidenceItem.Kind? = nil,
                  render: @escaping @Sendable () async throws -> TimeInterval?) async throws -> EvidenceItem {
        let wipesBefore = wipes
        temporaryInUse.insert(rendered.lastPathComponent)
        defer { temporaryInUse.remove(rendered.lastPathComponent) }
        if identity == nil { await loadIdentity() }
        guard let identity else { throw SigningKeyUnavailable(reason: identityError) }
        let ingestor = EvidenceIngestor(
            store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: settings.timestampAuthority)
        )
        do {
            let duration = try await Task.detached(priority: .userInitiated) { try await render() }.value
            try throwIfWiped(since: wipesBefore)
            let copy = try await ingestor.ingestDerived(
                unsignedFile: rendered, format: format, source: item, edit: edit, regions: regions, appVersion: appVersion,
                duration: duration, method: method, details: details, kind: copyKind
            )
            try? await update(item.id) {
                $0.appendCustody(CustodyEvent(.derived, detail: "\(kind) copy made, SHA-256 \(copy.sha256.prefix(16).uppercased())"))
            }
            if wipes != wipesBefore {
                // The copy (signed with the destroyed key) and the history note were written
                // after the wipe: they go too.
                try? await store.delete(id: copy.id)
                try? await store.delete(id: item.id)
                await reload()
                throw CancellationError()
            }
            await reload()
            return copy
        } catch {
            try? FileManager.default.removeItem(at: rendered)
            throw error
        }
    }

    /// Rebuilds `caseIndex` when the library changed since it was last built.
    func refreshCaseIndex() async {
        let source = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.caseText) })
        guard caseIndexSource != source else { return }
        let texts = items.sorted { $0.createdAt < $1.createdAt }.map { (id: $0.id, text: $0.caseText) }
        let region = Locale.current.region?.identifier
        let index = await Task.detached(priority: .userInitiated) {
            CaseIndex.build(texts: texts, defaultRegion: region)
        }.value
        // The library may have changed while this ran; only keep a result that still fits.
        guard Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.caseText) }) == source else { return }
        caseIndex = index
        caseIndexSource = source
    }

    /// Builds and zips an evidence bundle; returns the zip's URL.
    /// Exports, files received for verification and verification reports are copies in the
    /// temporary folder. Delete them as soon as they have been handed on, and at launch, so
    /// no second copy of anything lingers on the device.
    func cleanUpTemporaryFiles() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let entries = (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        for entry in entries where ["export-", "received", "verification-"].contains(where: entry.lastPathComponent.hasPrefix)
            && !temporaryInUse.contains(entry.lastPathComponent) {
            try? fm.removeItem(at: entry)
        }
    }

    /// `proofReport` adds a PDF proof report of the same items, checked as the bundle is made.
    func exportBundle(_ items: [EvidenceItem], proofReport: Bool = false) async throws -> URL {
        let wipesBefore = wipes
        if identity == nil { await loadIdentity() }
        guard identity != nil else { throw SigningKeyUnavailable(reason: identityError) }
        let reportPDF = proofReport ? await makeProofReport(items, scope: ProofReportScope.export(items.count)).pdf : nil
        // The bundle's certificates come from the files' own signatures.
        let exporter = EvidenceBundleExporter(store: store, appVersion: appVersion)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        temporaryInUse.insert(work.lastPathComponent)
        defer { temporaryInUse.remove(work.lastPathComponent) }
        do {
            let folder = try await exporter.makeBundle(items: items, in: work, proofReport: reportPDF)
            try throwIfWiped(since: wipesBefore)
            let zip = try await Task.detached {
                try EvidenceBundleExporter.zip(folder, to: work.appendingPathComponent("\(folder.lastPathComponent).zip"))
            }.value
            try throwIfWiped(since: wipesBefore)
            await reload()
            return zip
        } catch {
            if wipes != wipesBefore {
                // A wipe ran meanwhile: what this wrote since (the bundle in tmp, the export
                // note in each item's history) goes too.
                try? FileManager.default.removeItem(at: work)
                for item in items { try? await store.delete(id: item.id) }
                await reload()
            }
            throw error
        }
    }

    /// Work under way when a wipe runs must not leave anything behind. Throws when one has
    /// run since `wipesBefore`; the caller removes what it wrote.
    private func throwIfWiped(since wipesBefore: Int) throws {
        if wipes != wipesBefore { throw CancellationError() }
    }

    /// Erases all evidence, queued captures, scratch and export files, and the signing
    /// key, and resets the certificate's name, organization and country and the timestamp
    /// server (they can identify the journalist). The PIN stays, so after a duress wipe the
    /// app looks exactly as before, only empty.
    @discardableResult
    func panicWipe() async -> PanicWipe.Report {
        wipes += 1
        await trust.wipe()
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        // Documents holds only what other apps hand over (Documents/Inbox); Caches, thumbnails
        // and system caches that may hold pictures of the library.
        let handedOver = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        // Stop a running noise log (and its clip) without saving, and forget the walkthroughs,
        // before their files go.
        FieldTools.shared.didWipe()
        let directories = [store.root, inbox.root, identityStore.directory, scratch, tmp, handedOver, caches,
                           WalkthroughStore.directory]
        let identityStore = identityStore
        let report = await Task.detached {
            PanicWipe.wipe(directories: directories) { try identityStore.destroyKey() }
        }.value
        settings.resetIdentifying()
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

/// The signing key (and so its certificate) isn't loaded: nothing can be signed, and an
/// export can't include the certificate.
struct SigningKeyUnavailable: LocalizedError {
    var reason: String?

    var errorDescription: String? {
        "Jackdaw's signing key isn't available, so this can't be signed or exported. Unlock the iPhone and try again."
            + (reason.map { " (\($0))" } ?? "")
    }
}
