import Foundation

extension EvidenceBundleExporter {
    /// What an item's folder in an export carries beyond the media and its record: the signed
    /// note history (`notes.json`), timestamp tokens added later (`*.tsr`) and witnesses'
    /// countersignatures (`witness-*.json`), byte for byte as kept beside the capture.
    func trustFiles(for item: EvidenceItem) async -> [(name: String, data: Data)] {
        var files: [(name: String, data: Data)] = []
        if let history = try? await store.noteHistory(for: item), !history.entries.isEmpty,
           let data = try? SignedNotes.encode(history) {
            files.append((SignedNotes.fileName, data))
        }
        let folder = store.directory(for: item.id)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        for name in names where name.hasSuffix(".tsr") || (name.hasPrefix("witness-") && name.hasSuffix(".json")) {
            if let data = try? Data(contentsOf: folder.appendingPathComponent(name)) { files.append((name, data)) }
        }
        return files
    }

    static let trustReadme = """

    4. timestamp.tsr, where present: an RFC 3161 timestamp added after signing, when the
       capture was signed offline. It is over the signed file's SHA-256 and doesn't change
       the file. To check it, with the timestamp authority's root certificate (for Sectigo,
       from sectigo.com):

               openssl ts -verify -in timestamp.tsr -data <signed file> -CAfile <authority root>.pem

       note-*.tsr files are the same for one entry of notes.json (use -digest with the
       entry's SHA-256, the SHA-256 of its "payload" text, in place of -data).

    5. notes.json, where present: notes written after capture, as an append-only history.
       Each entry's "payload" is RFC 8785 canonical JSON naming the capture's SHA-256 and the
       entry before it, signed (ECDSA P-256, SHA-256) by the key in its certificate chain.
       Entries marked "added before notes were signed" carry no signature. Jackdaw's Verify
       checks the whole file.

    6. witness-*.json, where present: another phone's countersignature over this capture's
       SHA-256, the signing key and the witness's own time (and place, if its person chose to
       add it), made over a direct local link. The name is what the witness wrote in its own
       certificate; nobody vouches for it. Jackdaw's Verify checks it.
    """
}
