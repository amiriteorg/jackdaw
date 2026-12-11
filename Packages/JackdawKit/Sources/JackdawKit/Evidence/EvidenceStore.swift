import Foundation

/// On-disk store: one directory per item holding the signed media and `item.json`.
///
///     <root>/<uuid>/item.json
///     <root>/<uuid>/<signed media>
///
/// Files use `completeUnlessOpen` protection on iOS: unreadable while the device is
/// locked, but a capture that finishes on the lock screen can still be written.
public actor EvidenceStore {
    public nonisolated let root: URL

    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: Self.protection)
    }

    public nonisolated func directory(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public nonisolated func mediaURL(for item: EvidenceItem) -> URL {
        directory(for: item.id).appendingPathComponent(item.fileName)
    }

    public func all() throws -> [EvidenceItem] {
        let fm = FileManager.default
        let dirs = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.hasDirectoryPath }
        return dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("item.json")) else { return nil }
            return try? JSONCoding.decoder().decode(EvidenceItem.self, from: data)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    public func item(id: UUID) throws -> EvidenceItem? {
        let url = directory(for: id).appendingPathComponent("item.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONCoding.decoder().decode(EvidenceItem.self, from: Data(contentsOf: url))
    }

    public func save(_ item: EvidenceItem) throws {
        let dir = directory(for: item.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: Self.protection)
        let data = try JSONCoding.encoder().encode(item)
        try data.write(to: dir.appendingPathComponent("item.json"), options: Self.writeOptions)
    }

    /// Applies `change` to the stored item and saves it. Returns the updated item.
    @discardableResult
    public func update(id: UUID, _ change: @Sendable (inout EvidenceItem) -> Void) throws -> EvidenceItem {
        guard var item = try item(id: id) else { throw EvidenceStoreError.notFound(id) }
        change(&item)
        try save(item)
        return item
    }

    // MARK: Signing sequence

    private struct ChainState: Codable { var lastNumber: Int; var lastSHA256: String? }
    private nonisolated var chainURL: URL { root.appendingPathComponent("sequence.json") }

    /// The link for the next capture to be signed. Call `advanceSequence` once it is stored.
    ///
    /// A record that exists but can't be read (locked by data protection, or damaged) throws,
    /// so the capture waits in the inbox rather than restarting the count at 1. A missing
    /// record is rebuilt from the highest-numbered signed capture.
    public func nextSequenceLink() throws -> SequenceLink {
        let state: ChainState
        if FileManager.default.fileExists(atPath: chainURL.path) {
            state = try JSONDecoder().decode(ChainState.self, from: Data(contentsOf: chainURL))
        } else if let last = try all().filter({ $0.sequence != nil }).max(by: { $0.sequence!.number < $1.sequence!.number }) {
            state = ChainState(lastNumber: last.sequence!.number, lastSHA256: last.sha256)
        } else {
            state = ChainState(lastNumber: 0, lastSHA256: nil)
        }
        return SequenceLink(number: state.lastNumber + 1, previousSHA256: state.lastSHA256)
    }

    public func advanceSequence(to number: Int, sha256: String) throws {
        let data = try JSONEncoder().encode(ChainState(lastNumber: number, lastSHA256: sha256))
        try data.write(to: chainURL, options: Self.writeOptions)
    }

    public func delete(id: UUID) throws {
        try FileManager.default.removeItem(at: directory(for: id))
    }

    static var protection: [FileAttributeKey: Any]? {
        #if os(iOS)
        [.protectionKey: FileProtectionType.completeUnlessOpen]
        #else
        nil
        #endif
    }

    static var writeOptions: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtectionUnlessOpen]
        #else
        [.atomic]
        #endif
    }
}

public enum EvidenceStoreError: Error, LocalizedError, Equatable {
    case notFound(UUID)
    case hashMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id): "No item \(id.uuidString)."
        case .hashMismatch(let expected, let actual):
            "The file no longer matches its recorded hash (expected \(expected.prefix(12))…, found \(actual.prefix(12))…)."
        }
    }
}
