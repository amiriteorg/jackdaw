import Foundation

/// One entry of a capture's note history: the canonical JSON that was signed, kept verbatim,
/// and the signature over it.
public struct NoteEntry: Codable, Hashable, Sendable {
    /// RFC 8785 canonical JSON of the entry's fields, exactly the bytes that were signed.
    public var payload: String
    /// ECDSA P-256 with SHA-256 over the payload's UTF-8, X9.62 DER, base64. nil when unsigned.
    public var signature: String?
    /// The signer's certificate chain (PEM, leaf first), to check the signature without the app.
    public var certificateChainPEM: String?
    /// Why the entry carries no signature.
    public var unsignedReason: String?

    /// SHA-256 of the payload: what the next entry names as its previous one, and what a
    /// timestamp for this entry is over.
    public var sha256: String { Hashing.sha256Hex(of: Data(payload.utf8)) }

    public struct Fields: Hashable, Sendable {
        public var captureSHA256: String
        public var note: String
        public var createdAt: Date?
        public var previousSHA256: String?
        /// Where an unsigned entry came from (`SignedNotes.legacyReason` for a note written
        /// before notes were signed).
        public var origin: String?
    }

    public var fields: Fields? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let capture = object["capture_sha256"] as? String, let note = object["note"] as? String else { return nil }
        return Fields(captureSHA256: capture, note: note,
                      createdAt: (object["created_at"] as? String).flatMap(DetachedSignature.date),
                      previousSHA256: object["previous_entry_sha256"] as? String,
                      origin: object["origin"] as? String)
    }
}

/// A capture's notes as an append-only signed history, kept as `notes.json` beside it.
/// Editing a note appends an entry; nothing already written is changed.
public struct NoteHistory: Codable, Hashable, Sendable {
    public static let currentFormat = "org.amirite.jackdaw.notes/1"
    public var format: String
    public var captureSHA256: String
    public var entries: [NoteEntry]

    public init(captureSHA256: String, entries: [NoteEntry] = []) {
        format = Self.currentFormat
        self.captureSHA256 = captureSHA256
        self.entries = entries
    }

    /// The current note: the text of the latest entry.
    public var latestText: String { entries.last?.fields?.note ?? "" }
}

public enum SignedNotes {
    public static let fileName = "notes.json"
    static let entryFormat = "org.amirite.jackdaw.note/1"
    public static let legacyReason = "added before notes were signed"

    /// The canonical payload of an entry. `format` keeps a note signature from being read as
    /// any other statement made with the same key (a witness countersignature, say).
    static func payload(captureSHA256: String, note: String, createdAt: Date?, previousSHA256: String?,
                        origin: String? = nil) throws -> String {
        var object: [String: Any] = [
            "format": entryFormat,
            "capture_sha256": captureSHA256,
            "note": note,
            "created_at": createdAt.map(DetachedSignature.time) ?? NSNull(),
            "previous_entry_sha256": previousSHA256 ?? NSNull()
        ]
        if let origin { object["origin"] = origin }
        return try CanonicalJSON.encodeString(object)
    }

    /// The history an item has: its `notes.json`, or for an item from before notes were
    /// signed, its plain note as a single entry marked as such.
    public static func history(for item: EvidenceItem, stored: NoteHistory?) -> NoteHistory {
        if let stored { return stored }
        var history = NoteHistory(captureSHA256: item.sha256)
        let text = item.notes
        guard !text.isEmpty else { return history }
        let edited = item.custody.last { $0.action == .annotated && $0.detail == "Notes edited" }?.at
        if let payload = try? payload(captureSHA256: item.sha256, note: text, createdAt: edited, previousSHA256: nil,
                                      origin: legacyReason) {
            history.entries.append(NoteEntry(payload: payload, unsignedReason: legacyReason))
        }
        return history
    }

    /// A new signed entry carrying `note`, chained to the last one.
    public static func entry(_ note: String, after history: NoteHistory, identity: SigningIdentity, now: Date = Date()) throws -> NoteEntry {
        let payload = try payload(captureSHA256: history.captureSHA256, note: note, createdAt: now,
                                  previousSHA256: history.entries.last?.sha256)
        let signature = try DetachedSignature.sign(payload, with: identity)
        return NoteEntry(payload: payload, signature: signature.base64EncodedString(),
                         certificateChainPEM: identity.certificateChainPEM, unsignedReason: nil)
    }

    /// What can be said of one entry.
    public enum Check: Equatable, Sendable {
        case signed(keySHA256: String?, commonName: String?)
        case unsigned(reason: String)
        /// The signature doesn't match the entry, or the certificate can't be read.
        case badSignature
        /// It doesn't name the entry before it: an entry was removed, changed or reordered.
        case brokenChain
        /// It is about another file.
        case otherCapture
        case unreadable
    }

    /// Checks every entry: its signature, that it names the previous entry, and that it is
    /// about `captureSHA256` (the history's own when nil). An unsigned entry is accepted only
    /// as a note from before notes were signed: before the first signed entry, and saying so
    /// in its payload. Anywhere else anyone could have appended it, so it doesn't check out.
    public static func verify(_ history: NoteHistory, captureSHA256: String? = nil) -> [Check] {
        let capture = captureSHA256 ?? history.captureSHA256
        var previous: String?
        var signedSeen = false
        return history.entries.map { entry in
            defer { previous = entry.sha256 }
            guard let fields = entry.fields,
                  (try? CanonicalJSON.encodeString(JSONSerialization.jsonObject(with: Data(entry.payload.utf8)))) == entry.payload
            else { return .unreadable }
            guard fields.captureSHA256 == capture else { return .otherCapture }
            guard fields.previousSHA256 == previous else { return .brokenChain }
            guard let signatureText = entry.signature else {
                // The reason shown comes from the payload, not the free-text field beside it.
                guard !signedSeen, fields.origin == legacyReason else { return .badSignature }
                return .unsigned(reason: legacyReason)
            }
            signedSeen = true
            guard let signature = Data(base64Encoded: signatureText), let chain = entry.certificateChainPEM else { return .badSignature }
            let check = DetachedSignature.verify(entry.payload, signature: signature, certificateChainPEM: chain)
            return check.valid ? .signed(keySHA256: check.keySHA256, commonName: check.commonName) : .badSignature
        }
    }

    public static func encode(_ history: NoteHistory) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(history)
    }

    public static func decode(_ data: Data) throws -> NoteHistory {
        let history = try JSONDecoder().decode(NoteHistory.self, from: data)
        guard history.format == NoteHistory.currentFormat else { throw CocoaError(.fileReadCorruptFile) }
        return history
    }
}

extension EvidenceStore {
    /// The stored history, or nil when the item has none yet.
    public func storedNoteHistory(id: UUID) throws -> NoteHistory? {
        let url = directory(for: id).appendingPathComponent(SignedNotes.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try SignedNotes.decode(Data(contentsOf: url))
    }

    public func noteHistory(for item: EvidenceItem) throws -> NoteHistory {
        SignedNotes.history(for: item, stored: try storedNoteHistory(id: item.id))
    }

    /// Appends a signed entry with `text` (an item from before notes were signed keeps its
    /// old note as the first, unsigned entry), mirrors the text into the item's record for
    /// search, and logs it. Returns the history, and the new entry (nil when the text is the
    /// current note already).
    @discardableResult
    public func appendNote(_ text: String, to id: UUID, identity: SigningIdentity, now: Date = Date()) throws -> (NoteHistory, NoteEntry?) {
        guard let item = try item(id: id) else { throw EvidenceStoreError.notFound(id) }
        var history = try noteHistory(for: item)
        guard text != history.latestText else { return (history, nil) }
        let entry = try SignedNotes.entry(text, after: history, identity: identity, now: now)
        history.entries.append(entry)
        // Written only into the item's existing folder: never recreated after a delete.
        try SignedNotes.encode(history).write(to: directory(for: id).appendingPathComponent(SignedNotes.fileName),
                                              options: EvidenceStore.writeOptions)
        let number = history.entries.count
        try update(id: id) {
            $0.notes = text
            $0.appendCustody(CustodyEvent(.noteSigned, at: now, detail: "Note entry \(number) signed; SHA-256 \(entry.sha256)"))
        }
        return (history, entry)
    }
}
