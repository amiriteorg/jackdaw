import Foundation

/// Turns a freshly recorded, unsigned file into a signed evidence item.
///
/// The unsigned capture is removed once the signed copy is safely in the store, so the
/// only copy that survives is the one carrying Content Credentials.
public struct EvidenceIngestor: Sendable {
    public let store: EvidenceStore
    public let signer: ProvenanceSigner

    public init(store: EvidenceStore, signer: ProvenanceSigner) {
        self.store = store
        self.signer = signer
    }

    /// `id` is the queue entry's id when signing from the inbox, so a capture signed just
    /// before the app stopped is recognised and not signed again.
    public func ingest(unsignedFile: URL, kind: EvidenceItem.Kind, format: MediaFormat, context: CaptureContext,
                       id: UUID = UUID()) async throws -> EvidenceItem {
        let stamp = context.capturedAt.formatted(
            Date.VerbatimFormatStyle(
                format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
            )
        )
        let fileName = "\(kind.rawValue)-\(stamp)Z.\(format.fileExtension)"
        let title = "\(kind.rawValue.capitalized) \(stamp)"
        let libraryTitle = context.libraryTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = store.directory(for: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: EvidenceStore.protection)
        let destination = dir.appendingPathComponent(fileName)

        do {
            var signingContext = context
            if kind == .audio, format.mimeType == MediaFormat.wav.mimeType, signingContext.audioChunkHashes == nil {
                if let hashes = try? AcousticIntegrity.chunkHashes(ofWAVAt: unsignedFile), !hashes.isEmpty {
                    signingContext.audioChunkHashes = hashes
                }
            }
            // Per-segment sample hashes for video, partial recordings included: each intact
            // fragment of a recording that stopped early still checks.
            if kind == .video, signingContext.videoSegmentHashes == nil,
               let hashes = try? MovieSegments.segmentHashes(ofMovieAt: unsignedFile), !hashes.isEmpty {
                signingContext.videoSegmentHashes = hashes
            }
            let link = try await store.nextSequenceLink()
            let manifest = try ManifestFactory.manifestJSON(kind: kind, format: format, title: title, context: signingContext, sequence: link)
            let outcome = try signer.sign(
                source: unsignedFile, destination: destination, mimeType: format.mimeType, manifestJSON: manifest
            )
            let signedAt = Date()
            let sha = try Hashing.sha256Hex(ofFileAt: destination)
            let size = (try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            let report = try? ProvenanceVerifier.verify(fileAt: destination, mimeType: format.mimeType)

            var custody = [
                CustodyEvent(.captured, at: signingContext.capturedAt, detail: ["\(signingContext.deviceModel), \(signingContext.systemVersion)", signingContext.captureSettings["origin"]]
                    .compactMap { $0 }.joined(separator: "; ")),
                CustodyEvent(.signed, at: signedAt, detail: "C2PA manifest embedded; SHA-256 \(sha)")
            ]
            if let tsaError = outcome.timestampError {
                custody.append(CustodyEvent(.timestampUnavailable, at: signedAt, detail: tsaError))
            }
            // Dictaphone notes made while recording: library-only, never in the manifest.
            var transcript = signingContext.transcript
            transcript?.sourceSHA256 = sha
            if let transcript {
                custody.append(CustodyEvent(.transcribed, at: signedAt, detail: "On-device, live while recording, \(transcript.localeIdentifier)"))
            }
            var item = EvidenceItem(
                id: id,
                kind: kind,
                createdAt: signingContext.capturedAt,
                fileName: fileName,
                mimeType: format.mimeType,
                sha256: sha,
                byteCount: size,
                duration: signingContext.duration,
                markers: signingContext.markers,
                sequence: link,
                location: signingContext.location,
                environment: signingContext.environment,
                audioChunkHashes: signingContext.audioChunkHashes,
                signature: SignatureRecord(
                    signedAt: signedAt,
                    timestamped: outcome.timestamped,
                    timestampAuthority: outcome.timestamped ? signer.timestampAuthority?.absoluteString : nil,
                    signerFingerprint: signer.identity.fingerprint,
                    manifestLabel: report?.activeManifestLabel
                ),
                title: libraryTitle.flatMap { $0.isEmpty ? nil : $0 } ?? title,
                folder: signingContext.folder.flatMap { $0.isEmpty ? nil : $0 },
                custody: custody
            )
            item.transcript = transcript
            item.markerNames = signingContext.markerNames.flatMap { $0.allSatisfy(\.isEmpty) ? nil : $0 }
            item.walkthroughStep = signingContext.walkthroughStep
            try await store.save(item)
            try await store.advanceSequence(to: link.number, sha256: sha)
            try? FileManager.default.removeItem(at: unsignedFile)
            // Return the record as stored, so callers see exactly what is on disk.
            // Saved and signed: a failed re-read must not take the catch below, which
            // deletes the folder holding the only signed copy.
            return (try? await store.item(id: id)) ?? item
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    /// Signs a copy made from `source` (already rendered to `unsignedFile`, with nothing of the
    /// source's metadata in it) and stores it as a new item. A copy takes no sequence number and
    /// no location; its manifest names the source by hash only.
    /// `duration` is the copy's own length (nil: the source's), for trimmed copies.
    /// `kind` is the copy's own kind when it differs from the source's (a still drawn from a
    /// video); such a copy takes no length from its source.
    public func ingestDerived(unsignedFile: URL, format: MediaFormat, source: EvidenceItem, edit: String,
                              regions: Int, appVersion: String, duration: TimeInterval? = nil,
                              method: String = ManifestFactory.DerivedMethod.cover, details: [String: String] = [:],
                              kind: EvidenceItem.Kind? = nil, now: Date = Date()) async throws -> EvidenceItem {
        let copyKind = kind ?? source.kind
        let id = UUID()
        let stamp = now.formatted(
            Date.VerbatimFormatStyle(
                format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
            )
        )
        let fileName = "copy-\(stamp)Z.\(format.fileExtension)"
        let title = "Copy \(stamp)"
        let derived = DerivedSource(sourceID: source.id, sourceSHA256: source.sha256, edit: edit)
        let dir = store.directory(for: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: EvidenceStore.protection)
        let destination = dir.appendingPathComponent(fileName)
        do {
            let manifest = try ManifestFactory.derivedManifestJSON(
                format: format, title: title, appVersion: appVersion, createdAt: now, source: derived, regions: regions,
                method: method, details: details
            )
            let outcome = try signer.sign(source: unsignedFile, destination: destination, mimeType: format.mimeType, manifestJSON: manifest)
            let signedAt = Date()
            let sha = try Hashing.sha256Hex(ofFileAt: destination)
            let size = (try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            let report = try? ProvenanceVerifier.verify(fileAt: destination, mimeType: format.mimeType)
            var custody = [
                CustodyEvent(.derived, at: now, detail: "\(edit), from \(source.sha256.prefix(16).uppercased())"),
                CustodyEvent(.signed, at: signedAt, detail: "C2PA manifest embedded; SHA-256 \(sha)")
            ]
            if let tsaError = outcome.timestampError {
                custody.append(CustodyEvent(.timestampUnavailable, at: signedAt, detail: tsaError))
            }
            let item = EvidenceItem(
                id: id, kind: copyKind, createdAt: now, fileName: fileName, mimeType: format.mimeType,
                sha256: sha, byteCount: size, duration: copyKind == source.kind ? duration ?? source.duration : duration,
                signature: SignatureRecord(
                    signedAt: signedAt, timestamped: outcome.timestamped,
                    timestampAuthority: outcome.timestamped ? signer.timestampAuthority?.absoluteString : nil,
                    signerFingerprint: signer.identity.fingerprint, manifestLabel: report?.activeManifestLabel
                ),
                title: title, derivedFrom: derived, folder: source.folder, custody: custody
            )
            try await store.save(item)
            try? FileManager.default.removeItem(at: unsignedFile)
            // Saved and signed: a failed re-read must not take the catch below, which
            // deletes the folder holding the only signed copy.
            return (try? await store.item(id: id)) ?? item
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }
}
