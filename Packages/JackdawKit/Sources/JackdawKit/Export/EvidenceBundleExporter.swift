import Foundation

/// Builds a self-describing export that anyone can check without
/// this app:
///
///     Jackdaw-Export-<timestamp>/
///       README.txt              how to verify
///       SHA256SUMS              `shasum -a 256 -c SHA256SUMS`
///       signer-chain.pem        the certificate chains that signed the media, read
///                               from each file's own signature
///       bundle.json             exporter, time, item index
///       proof.csv               one row per file, for a spreadsheet
///       <item>/<signed media>   the original signed file, byte for byte
///       <item>/item.json        metadata and custody log
///       <item>/content-credentials.json   the C2PA manifest store as read back
///       <item>/transcript.txt   (audio, when transcribed)
///       <item>/recognized-text.txt (photo, when its text was read)
public struct EvidenceBundleExporter: Sendable {
    public let store: EvidenceStore
    public let appVersion: String

    /// The bundle's certificates come from the files themselves, not from the phone's current
    /// identity: a certificate reissued later (with another name, say) was never used on
    /// earlier captures and doesn't belong in their export.
    public init(store: EvidenceStore, appVersion: String) {
        self.store = store
        self.appVersion = appVersion
    }

    /// The item's record as exported. A copy's record leaves out the original's folder and
    /// record id, keeping only its fingerprint.
    func itemJSON(_ item: EvidenceItem) throws -> Data {
        let data = try JSONCoding.encoder().encode(item)
        guard item.derivedFrom != nil,
              var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        object.removeValue(forKey: "folder")
        if var derived = object["derivedFrom"] as? [String: Any] {
            derived.removeValue(forKey: "sourceID")
            object["derivedFrom"] = derived
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Writes the bundle folder inside `workDirectory` and returns its URL. Each item's
    /// file is re-hashed first; a file that no longer matches its record stops the export.
    /// `proofReport`, when given, is written as `proof-report.pdf` and listed in SHA256SUMS.
    public func makeBundle(items: [EvidenceItem], in workDirectory: URL, now: Date = Date(),
                           proofReport: Data? = nil) async throws -> URL {
        let fm = FileManager.default
        let stamp = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted).dateSeparator(.omitted))
        let bundle = workDirectory.appendingPathComponent("Jackdaw-Export-\(stamp)", isDirectory: true)
        if fm.fileExists(atPath: bundle.path) { try fm.removeItem(at: bundle) }
        try fm.createDirectory(at: bundle, withIntermediateDirectories: true)

        var sums: [(String, String)] = []
        var index: [[String: String]] = []
        var chains: [[Data]] = []
        var rows: [[String]] = [Self.csvHeader]

        for item in items {
            let source = store.mediaURL(for: item)
            let actual = try Hashing.sha256Hex(ofFileAt: source)
            guard actual == item.sha256 else {
                throw EvidenceStoreError.hashMismatch(expected: item.sha256, actual: actual)
            }
            let folderName = "\(item.kind.rawValue)-\(item.id.uuidString.prefix(8))"
            let folder = bundle.appendingPathComponent(folderName, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)

            try fm.copyItem(at: source, to: folder.appendingPathComponent(item.fileName))
            let chain = SignerCertificate.chain(ofFileAt: source, mimeType: item.mimeType)
            if !chain.isEmpty, !chains.contains(chain) { chains.append(chain) }
            rows.append(Self.csvRow(item, folder: folderName, keyFingerprint: chain.first.flatMap { Self.keyFingerprint(ofCertificate: $0) } ?? ""))
            sums.append((item.sha256, "\(folderName)/\(item.fileName)"))

            var exported = item
            exported.appendCustody(CustodyEvent(.exported, at: now, detail: "Export \(bundle.lastPathComponent)"))
            try write(try itemJSON(exported), to: folder, name: "item.json", sums: &sums, prefix: folderName)

            if let report = try? ProvenanceVerifier.verify(fileAt: source, mimeType: item.mimeType), !report.rawJSON.isEmpty {
                try write(Data(report.rawJSON.utf8), to: folder, name: "content-credentials.json", sums: &sums, prefix: folderName)
            }
            if item.environment != nil || item.location != nil, item.derivedFrom == nil {
                if let sidecar = try? SensorSidecar.canonicalData(
                    capturedAt: item.createdAt,
                    location: item.location,
                    environment: item.environment
                ) {
                    try write(sidecar, to: folder, name: "sensor-sidecar.json", sums: &sums, prefix: folderName)
                }
            }
            if let transcript = item.transcript {
                let text = """
                Machine transcript (\(transcript.onDevice ? "on-device" : "server") speech recognition, \(transcript.localeIdentifier)).
                Not part of the signed recording. Made from the audio with SHA-256 \(transcript.sourceSHA256).

                \(transcript.text)

                """
                try write(Data(text.utf8), to: folder, name: "transcript.txt", sums: &sums, prefix: folderName)
            }
            if let recognized = item.recognizedText {
                let text = """
                Text read from the photo by on-device text recognition.
                Not part of the signed photo. Read from the file with SHA-256 \(recognized.sourceSHA256).

                \(recognized.text)

                """
                try write(Data(text.utf8), to: folder, name: "recognized-text.txt", sums: &sums, prefix: folderName)
            }
            for file in await trustFiles(for: item) {
                try write(file.data, to: folder, name: file.name, sums: &sums, prefix: folderName)
            }
            var entry = ["id": item.id.uuidString, "kind": item.kind.rawValue, "folder": folderName, "sha256": item.sha256]
            if let link = item.sequence {
                entry["sequence"] = String(link.number)
                entry["previous_sha256"] = link.previousSHA256 ?? "none"
            }
            if let derived = item.derivedFrom {
                entry["derived_from_sha256"] = derived.sourceSHA256
                entry["edit"] = derived.edit
            }
            // A copy is made to be passed on: it names its original by fingerprint only, so
            // the original's folder and record id stay behind.
            if let filed = item.folder, item.derivedFrom == nil { entry["filed_under"] = filed }
            if item.isStarred { entry["starred"] = "yes" }
            index.append(entry)
            _ = try? await store.update(id: item.id) {
                $0.appendCustody(CustodyEvent(.exported, at: now, detail: "Export \(bundle.lastPathComponent)"))
            }
        }

        if !chains.isEmpty {
            try write(Data(chains.map(SignerCertificate.pem).joined(separator: "\n").utf8), to: bundle, name: "signer-chain.pem", sums: &sums, prefix: nil)
        }
        let meta: [String: Any] = [
            "exporter": "Jackdaw \(appVersion)",
            "exported_at": now.formatted(.iso8601),
            "items": index
        ]
        try write(JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]),
                  to: bundle, name: "bundle.json", sums: &sums, prefix: nil)
        let csv = rows.map { $0.map(Self.csvField).joined(separator: ",") }.joined(separator: "\n") + "\n"
        try write(Data(csv.utf8), to: bundle, name: "proof.csv", sums: &sums, prefix: nil)
        if let proofReport { try write(proofReport, to: bundle, name: "proof-report.pdf", sums: &sums, prefix: nil) }
        var keys: [String] = []
        for chain in chains { if let key = chain.first.flatMap({ Self.keyFingerprint(ofCertificate: $0) }), !keys.contains(key) { keys.append(key) } }
        try write(Data(Self.readme(keyFingerprints: keys).utf8), to: bundle, name: "README.txt", sums: &sums, prefix: nil)

        let lines = sums.sorted { $0.1 < $1.1 }.map { "\($0.0)  \($0.1)" }.joined(separator: "\n") + "\n"
        try Data(lines.utf8).write(to: bundle.appendingPathComponent("SHA256SUMS"))
        return bundle
    }

    /// Zips a bundle folder. Uses the system's own archiver (NSFileCoordinator), so no
    /// third-party zip code handles evidence.
    public static func zip(_ folder: URL, to destination: URL) throws -> URL {
        var coordinationError: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordinationError) { zipped in
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: zipped, to: destination)
            } catch {
                thrown = error
            }
        }
        if let error = coordinationError ?? thrown { throw error }
        return destination
    }

    private func write(_ data: Data, to folder: URL, name: String, sums: inout [(String, String)], prefix: String?) throws {
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        sums.append((Hashing.sha256Hex(of: data), prefix.map { "\($0)/\(name)" } ?? name))
    }

    static func readme(keyFingerprints: [String]) -> String {
        let keys = keyFingerprints.isEmpty
            ? "       (no signature could be read from the files)"
            : keyFingerprints.map { "       \($0)" }.joined(separator: "\n")
        return """
        JACKDAW SIGNED EXPORT

        Each folder holds one capture: the signed original file, exactly as it left the
        device, with its Content Credentials (C2PA manifest) embedded in it. proof.csv
        lists every file in a table that opens in any spreadsheet.

        1. Check that nothing in this bundle was damaged since export:

               shasum -a 256 -c SHA256SUMS                    (macOS, Linux)
               certutil -hashfile <file> SHA256               (Windows, one file at a time)

           Compare each result with the line for that file in SHA256SUMS. SHA256SUMS is
           not signed, so it catches damage, not a deliberate change: step 2 does that.

        2. Check each media file's Content Credentials. Either upload it to
           https://contentcredentials.org/verify or run the open-source c2patool:

               c2patool <file>

           "Valid" means the file is exactly as it was signed. Any edit to the pixels or
           audio after signing makes the check fail. A file with no credentials at all
           proves nothing either way: most apps and platforms strip them.

        3. Who signed: a self-signed certificate held in the capturing phone's Secure
           Enclave. Validators report it as "untrusted" because it is not on the C2PA
           trust list. That says nobody vouches for the signer's identity, not that the
           file was altered. Files signed by the same phone share its key. The keys
           that signed the files in this bundle (SHA-256 of the public key):

        \(keys)

           To check: openssl x509 -in signer-chain.pem -pubkey -noout \\
                       | openssl pkey -pubin -outform DER | shasum -a 256
        \(trustReadme)

        item.json holds the capture metadata and its history. transcript.txt, where present,
        is a machine transcript and is not part of the signed recording. recognized-text.txt,
        where present, is text machine-read from a photo and is not part of the signed photo.
        In item.json, "summary" is generated on the phone from the transcript and "markerNames"
        are the person's notes; neither is signed (the marker times are).
        """
    }

    static let csvHeader = ["folder", "file", "kind", "captured_utc", "sha256", "sequence", "previous_sha256",
                            "copy_of_sha256", "edit", "signed_utc", "timestamped", "latitude", "longitude", "signing_key_sha256"]

    static func csvRow(_ item: EvidenceItem, folder: String, keyFingerprint: String) -> [String] {
        [folder, item.fileName, item.kind.rawValue, item.createdAt.formatted(.iso8601), item.sha256,
         item.sequence.map { String($0.number) } ?? "", item.sequence?.previousSHA256 ?? "",
         item.derivedFrom?.sourceSHA256 ?? "", item.derivedFrom?.edit ?? "",
         item.signature.signedAt.formatted(.iso8601), item.signature.timestamped ? "yes" : "no",
         item.location.map { String($0.latitude) } ?? "", item.location.map { String($0.longitude) } ?? "",
         keyFingerprint]
    }

    /// A CSV field, quoted when it needs to be, and never read as a formula by a spreadsheet.
    static func csvField(_ value: String) -> String {
        var text = value
        if let first = text.first, "=+-@".contains(first) { text = "'" + text }
        guard text.contains(where: { ",\"\n\r".contains($0) }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// SHA-256 of a certificate's SubjectPublicKeyInfo (P-256), as openssl computes it.
    static func keyFingerprint(ofCertificate der: Data) -> String? {
        guard let point = SignerCertificate.publicKey(ofCertificate: der), point.count == 65 else { return nil }
        let prefix: [UInt8] = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08,
                               0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00]
        return Hashing.sha256Hex(of: Data(prefix) + point)
    }
}
