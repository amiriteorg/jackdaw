import Foundation

/// A durable queue of captures waiting to be signed.
///
/// The shutter only has to move the recorded file in here, which is instant; signing
/// happens afterwards. Signing needs the device unlocked (the key is
/// `WhenUnlockedThisDeviceOnly`), so a dictaphone recording stopped from the lock screen
/// waits here, on disk, until the next unlock, and survives the app being killed.
public actor CaptureInbox {
    public struct Entry: Codable, Sendable, Identifiable, Hashable {
        public var id: UUID
        public var kind: EvidenceItem.Kind
        public var format: MediaFormat
        public var context: CaptureContext
        public var attempts: Int
        public var lastError: String?
    }

    public nonisolated let root: URL
    private var processing = false

    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: Self.protection)
    }

    private nonisolated func mediaURL(_ entry: Entry) -> URL {
        root.appendingPathComponent("\(entry.id.uuidString).\(entry.format.fileExtension)")
    }

    private nonisolated func entryURL(_ id: UUID) -> URL {
        root.appendingPathComponent("\(id.uuidString).json")
    }

    /// Moves `file` into the inbox. After this returns the capture is safe on disk.
    @discardableResult
    public func enqueue(file: URL, kind: EvidenceItem.Kind, format: MediaFormat, context: CaptureContext) throws -> Entry {
        let entry = Entry(id: UUID(), kind: kind, format: format, context: context, attempts: 0, lastError: nil)
        try FileManager.default.moveItem(at: file, to: mediaURL(entry))
        do {
            try write(entry)
        } catch {
            // Media with no entry is never listed or signed (a full disk can do this). Put it
            // back where it was, where launch recovery finds it.
            try? FileManager.default.moveItem(at: mediaURL(entry), to: file)
            throw error
        }
        return entry
    }

    public func pending() -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONCoding.decoder().decode(Entry.self, from: Data(contentsOf: $0)) }
            .sorted { $0.context.capturedAt < $1.context.capturedAt }
    }

    /// Signs everything waiting, oldest first. Entries that fail stay queued with the
    /// error recorded. Returns the items signed in this pass. `afterEach` runs after every
    /// item is signed, for progress.
    public func process(with ingestor: EvidenceIngestor,
                        afterEach: (@Sendable (EvidenceItem) async -> Void)? = nil) async -> [EvidenceItem] {
        guard !processing else { return [] }
        processing = true
        defer { processing = false }

        var signed: [EvidenceItem] = []
        var attempted = Set<UUID>()
        // Re-read the queue after each item: a capture added while this pass signs (the
        // actor is free while signing awaits) is taken in this pass, since a second call
        // returns at once. A failed entry is tried once per pass.
        while var entry = pending().first(where: { !attempted.contains($0.id) }) {
            attempted.insert(entry.id)
            let media = mediaURL(entry)
            guard FileManager.default.fileExists(atPath: media.path) else {
                try? FileManager.default.removeItem(at: entryURL(entry.id))
                continue
            }
            // Already signed under this entry's id: the app stopped before cleaning up.
            if (try? await ingestor.store.item(id: entry.id)) != nil {
                try? FileManager.default.removeItem(at: media)
                try? FileManager.default.removeItem(at: entryURL(entry.id))
                continue
            }
            do {
                let item = try await ingestor.ingest(unsignedFile: media, kind: entry.kind, format: entry.format,
                                                     context: entry.context, id: entry.id)
                try? FileManager.default.removeItem(at: entryURL(entry.id))
                signed.append(item)
                await afterEach?(item)
            } catch {
                entry.attempts += 1
                entry.lastError = error.localizedDescription
                try? write(entry)
            }
        }
        return signed
    }

    private func write(_ entry: Entry) throws {
        try JSONCoding.encoder().encode(entry).write(to: entryURL(entry.id), options: .atomic)
    }

    /// Readable after first unlock, so the queue can be listed and written while locked.
    static var protection: [FileAttributeKey: Any]? {
        #if os(iOS)
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        nil
        #endif
    }
}
