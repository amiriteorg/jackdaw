import Foundation
import Testing
@testable import JackdawCore
@testable import JackdawKit

@Suite("Signed notes")
struct SignedNotesTests {
    let dir: URL
    let store: EvidenceStore
    let identity: SigningIdentity

    init() throws {
        dir = try Fixtures.tempDirectory()
        store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        identity = try SigningIdentity.ephemeral()
    }

    func capture(notes: String = "") async throws -> EvidenceItem {
        let raw = dir.appendingPathComponent("capture-\(UUID().uuidString).jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        let item = try await EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))
            .ingest(unsignedFile: raw, kind: .photo, format: .jpeg,
                    context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0"))
        guard !notes.isEmpty else { return item }
        return try await store.update(id: item.id) {
            $0.notes = notes
            $0.appendCustody(CustodyEvent(.annotated, detail: "Notes edited"))
        }
    }

    @Test("Each edit appends a signed entry chained to the one before; old entries never change")
    func appendOnly() async throws {
        let item = try await capture()
        let media = try Data(contentsOf: store.mediaURL(for: item))
        let (first, entry1) = try await store.appendNote("Door was open", to: item.id, identity: identity)
        let (second, entry2) = try await store.appendNote("Door was open; window broken", to: item.id, identity: identity)
        #expect(entry1 != nil && entry2 != nil)
        #expect(second.entries.count == 2)
        #expect(second.entries[0] == first.entries[0], "an earlier entry was rewritten")
        #expect(second.entries[1].fields?.previousSHA256 == second.entries[0].sha256)
        #expect(second.entries[0].fields?.previousSHA256 == nil)
        #expect(second.entries.allSatisfy { $0.fields?.captureSHA256 == item.sha256 })
        let checks = SignedNotes.verify(second, captureSHA256: item.sha256)
        let key = DetachedSignature.keySHA256(of: identity)
        #expect(checks == [.signed(keySHA256: key, commonName: "Jackdaw Field Device"), .signed(keySHA256: key, commonName: "Jackdaw Field Device")])
        // The same text again adds nothing.
        let (same, none) = try await store.appendNote("Door was open; window broken", to: item.id, identity: identity)
        #expect(none == nil && same.entries.count == 2)
        // The record mirrors the latest text, for search, and logs each signing.
        let stored = try #require(try await store.item(id: item.id))
        #expect(stored.notes == "Door was open; window broken")
        #expect(stored.custody.filter { $0.action == .noteSigned }.count == 2)
        #expect(try Data(contentsOf: store.mediaURL(for: item)) == media, "the signed file must never change")
        // It reads back from notes.json.
        #expect(try await store.storedNoteHistory(id: item.id) == second)
    }

    @Test("The payload is RFC 8785 canonical JSON of the capture hash, note, time and previous entry")
    func payloadShape() async throws {
        let item = try await capture()
        let (history, _) = try await store.appendNote("Ünïcode \"quoted\"\nline", to: item.id, identity: identity)
        let payload = try #require(history.entries.first?.payload)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["format", "capture_sha256", "note", "created_at", "previous_entry_sha256"])
        #expect(object["previous_entry_sha256"] is NSNull)
        #expect(try CanonicalJSON.encodeString(object) == payload)
    }

    @Test("A changed, removed or misplaced entry is caught")
    func tampering() async throws {
        let item = try await capture()
        for text in ["one", "two", "three"] { try await store.appendNote(text, to: item.id, identity: identity) }
        let history = try #require(try await store.storedNoteHistory(id: item.id))

        var edited = history
        edited.entries[1].payload = edited.entries[1].payload.replacingOccurrences(of: "\"two\"", with: "\"2\"")
        #expect(SignedNotes.verify(edited)[1] == .badSignature)
        #expect(SignedNotes.verify(edited)[2] == .brokenChain)

        var removed = history
        removed.entries.remove(at: 1)
        #expect(SignedNotes.verify(removed)[1] == .brokenChain)

        #expect(SignedNotes.verify(history, captureSHA256: String(repeating: "0", count: 64)).allSatisfy { $0 == .otherCapture })

        var forged = history
        let other = try SigningIdentity.ephemeral()
        forged.entries[2].certificateChainPEM = other.certificateChainPEM
        #expect(SignedNotes.verify(forged)[2] == .badSignature)
    }

    @Test("An unsigned entry after a signed one is a forgery, not a note from before signing")
    func unsignedAfterSignedIsBroken() async throws {
        let item = try await capture()
        let (history, _) = try await store.appendNote("Signed note", to: item.id, identity: identity)
        guard case .signed = SignedNotes.verify(history)[0] else { Issue.record("the first entry isn't signed"); return }
        // Anyone can add an entry that names the last one and claims to predate signing.
        var forged = history
        let payload = try SignedNotes.payload(captureSHA256: item.sha256, note: "Forged note", createdAt: Date(),
                                              previousSHA256: history.entries[0].sha256, origin: SignedNotes.legacyReason)
        forged.entries.append(NoteEntry(payload: payload, unsignedReason: SignedNotes.legacyReason))
        #expect(SignedNotes.verify(forged)[1] == .badSignature)
        let report = try #require(SidecarVerifier.inspect(SignedNotes.encode(forged), fileName: "notes.json"))
        #expect(report.verdict == SidecarVerifier.Report.Verdict.broken)
        // A leading unsigned entry that doesn't say it came from before signing is no better.
        var unmarked = NoteHistory(captureSHA256: item.sha256)
        let bare = try SignedNotes.payload(captureSHA256: item.sha256, note: "No origin", createdAt: nil, previousSHA256: nil)
        unmarked.entries.append(NoteEntry(payload: bare, unsignedReason: SignedNotes.legacyReason))
        #expect(SignedNotes.verify(unmarked) == [.badSignature])
    }

    @Test("A note from before signing becomes a first entry marked as such, and the next one chains to it")
    func migration() async throws {
        let item = try await capture(notes: "Written in 1.5")
        let migrated = try await store.noteHistory(for: item)
        #expect(migrated.entries.count == 1)
        #expect(migrated.entries[0].signature == nil)
        #expect(migrated.entries[0].unsignedReason == "added before notes were signed")
        #expect(migrated.entries[0].fields?.note == "Written in 1.5")
        #expect(SignedNotes.verify(migrated) == [.unsigned(reason: "added before notes were signed")])
        #expect(try await store.storedNoteHistory(id: item.id) == nil, "reading must not write")

        let (history, _) = try await store.appendNote("Added in 1.6", to: item.id, identity: identity)
        #expect(history.entries.count == 2)
        #expect(history.entries[1].fields?.previousSHA256 == history.entries[0].sha256)
        guard case .signed = SignedNotes.verify(history)[1] else { Issue.record("the new entry isn't signed"); return }
        let report = try #require(SidecarVerifier.inspect(SignedNotes.encode(history), fileName: "notes.json"))
        #expect(report.kind == .notes)
        #expect(report.verdict == .partial)
        #expect(report.captureSHA256 == item.sha256)
    }

    @Test("Verify reads an exported notes.json and says when it was tampered with")
    func verifyFile() async throws {
        let item = try await capture()
        try await store.appendNote("one", to: item.id, identity: identity)
        let (history, _) = try await store.appendNote("two", to: item.id, identity: identity)
        let data = try SignedNotes.encode(history)
        #expect(SidecarVerifier.inspect(data, fileName: "notes.json")?.verdict == .intact)
        let tampered = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "one", with: "0ne").utf8)
        #expect(SidecarVerifier.inspect(tampered, fileName: "notes.json")?.verdict == .broken)
        #expect(SidecarVerifier.inspect(Data("{\"a\":1}".utf8), fileName: "x.json") == nil)
    }

    @Test("The note for a deleted item isn't written, and doesn't recreate its folder")
    func deleted() async throws {
        let item = try await capture()
        try await store.delete(id: item.id)
        await #expect(throws: EvidenceStoreError.self) { try await store.appendNote("late", to: item.id, identity: identity) }
        #expect(!FileManager.default.fileExists(atPath: store.directory(for: item.id).path))
    }
}

@Suite("Witness countersignatures")
struct WitnessTests {
    let dir: URL
    let store: EvidenceStore
    let requester: SigningIdentity
    let witness: SigningIdentity

    init() throws {
        dir = try Fixtures.tempDirectory()
        store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        requester = try SigningIdentity.ephemeral()
        witness = try SigningIdentity.ephemeral(subject: .init(commonName: "Ana Ruiz", organization: "Ruiz Media", country: "ES"))
    }

    func capture() async throws -> EvidenceItem {
        let raw = dir.appendingPathComponent("capture-\(UUID().uuidString).jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        return try await EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: requester, timestampAuthority: nil))
            .ingest(unsignedFile: raw, kind: .photo, format: .jpeg,
                    context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0"))
    }

    func request(for item: EvidenceItem) throws -> WitnessRequest {
        let key = try #require(DetachedSignature.signerKeySHA256(ofFileAt: store.mediaURL(for: item), mimeType: item.mimeType))
        #expect(key == DetachedSignature.keySHA256(of: requester), "the requester key is the capture's own signer")
        return WitnessRequest(sha256: item.sha256, capturedAt: item.createdAt, requesterKeySHA256: key)
    }

    @Test("The witness signs the hash, the requester's key and its own time; the requester checks and keeps it")
    func roundTrip() async throws {
        let item = try await capture()
        let request = try request(for: item)
        // Over the link: JSON both ways.
        let received = try Witness.decode(WitnessRequest.self, from: Witness.encode(request))
        #expect(received == request && received.isWellFormed)
        let now = Date()
        let countersignature = try Witness.countersign(received, identity: witness, now: now)
        let reply = try Witness.decode(WitnessReply.self, from: Witness.encode(WitnessReply(requestID: request.requestID, countersignature: countersignature)))
        let back = try #require(reply.countersignature)

        let object = try #require(try JSONSerialization.jsonObject(with: Data(back.statement.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["format", "sha256", "requester_key_sha256", "witness_time"], "no location unless opted in")
        #expect(try CanonicalJSON.encodeString(object) == back.statement)

        let check = try await store.addWitness(back, to: item.id, requesterKeySHA256: request.requesterKeySHA256, now: now)
        #expect(check.valid)
        #expect(check.witnessName == "Ana Ruiz")
        #expect(check.witnessKeySHA256 == DetachedSignature.keySHA256(of: witness))
        #expect(abs((check.statement?.witnessTime ?? .distantPast).timeIntervalSince(now)) < 0.01)
        #expect(await store.witnesses(id: item.id) == [back])
        let stored = try #require(try await store.item(id: item.id))
        #expect(stored.custody.last?.action == .witnessed)
        #expect(stored.custody.last?.detail.contains("Ana Ruiz") == true)
        #expect(SidecarVerifier.inspect(try Witness.encode(back), fileName: Witness.fileName(for: back))?.verdict == .intact)
    }

    @Test("The location is in the statement only when the witness adds it")
    func location() throws {
        let request = WitnessRequest(sha256: String(repeating: "a", count: 64), capturedAt: Date(), requesterKeySHA256: String(repeating: "b", count: 64))
        let place = CaptureLocation(latitude: 40.4168, longitude: -3.7038, horizontalAccuracy: 12, altitude: nil, timestamp: Date())
        let signed = try Witness.countersign(request, identity: witness, location: place)
        let check = Witness.verify(signed, sha256: request.sha256)
        #expect(check.valid)
        #expect(check.statement?.location?.latitude == 40.4168)
        #expect(check.statement?.location?.longitude == -3.7038)
    }

    @Test("A default certificate name shows as a Jackdaw user")
    func anonymous() throws {
        let anonymous = try SigningIdentity.ephemeral()
        let request = WitnessRequest(sha256: String(repeating: "a", count: 64), capturedAt: Date(), requesterKeySHA256: String(repeating: "b", count: 64))
        #expect(Witness.verify(try Witness.countersign(request, identity: anonymous)).witnessName == "a Jackdaw user")
        #expect(Witness.displayName(commonName: "  ") == "a Jackdaw user")
    }

    @Test("A changed statement, another file, another requester key or a forged certificate is refused")
    func refusals() async throws {
        let item = try await capture()
        let request = try request(for: item)
        let good = try Witness.countersign(request, identity: witness)

        var changed = good
        changed.statement = changed.statement.replacingOccurrences(of: request.sha256, with: String(repeating: "0", count: 64))
        #expect(!Witness.verify(changed).valid)

        #expect(!Witness.verify(good, sha256: String(repeating: "1", count: 64)).valid)
        #expect(!Witness.verify(good, sha256: request.sha256, requesterKeySHA256: String(repeating: "2", count: 64)).valid)

        var forged = good
        forged.certificateChainPEM = requester.certificateChainPEM
        #expect(!Witness.verify(forged).valid)

        await #expect(throws: WitnessError.self) {
            try await store.addWitness(changed, to: item.id, requesterKeySHA256: request.requesterKeySHA256)
        }
        #expect(await store.witnesses(id: item.id).isEmpty)
        #expect(SidecarVerifier.inspect(try Witness.encode(changed), fileName: "witness-x.json")?.verdict == .broken)
    }

    @Test("A malformed request is never signed")
    func malformedRequest() throws {
        let bad = WitnessRequest(sha256: "not a hash", capturedAt: Date(), requesterKeySHA256: String(repeating: "b", count: 64))
        #expect(!bad.isWellFormed)
        #expect(throws: (any Error).self) { try Witness.countersign(bad, identity: witness) }
        let upper = WitnessRequest(sha256: String(repeating: "A", count: 64), capturedAt: Date(), requesterKeySHA256: String(repeating: "b", count: 64))
        #expect(!upper.isWellFormed)
        #expect(throws: (any Error).self) { try Witness.decode(WitnessRequest.self, from: Data(count: Witness.maxMessageBytes + 1)) }
    }
}

@Suite("Exports carry notes, late timestamps and witnesses")
struct TrustExportTests {
    @Test("notes.json, timestamp.tsr and witness files are in the item's folder, in SHA256SUMS, and explained")
    func export() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let identity = try SigningIdentity.ephemeral()
        let raw = dir.appendingPathComponent("c.jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        let item = try await EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))
            .ingest(unsignedFile: raw, kind: .photo, format: .jpeg,
                    context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0"))
        try await store.appendNote("A signed note", to: item.id, identity: identity)
        try TSAFixtures.data("reply.tsr").write(to: store.directory(for: item.id).appendingPathComponent("timestamp.tsr"))
        let key = try #require(DetachedSignature.keySHA256(of: identity))
        let witness = try Witness.countersign(WitnessRequest(sha256: item.sha256, capturedAt: item.createdAt, requesterKeySHA256: key),
                                              identity: try SigningIdentity.ephemeral())
        _ = try await store.addWitness(witness, to: item.id, requesterKeySHA256: key)
        let current = try #require(try await store.item(id: item.id))

        let bundle = try await EvidenceBundleExporter(store: store, appVersion: "0.1.0").makeBundle(items: [current], in: dir.appendingPathComponent("out"))
        let folder = "photo-\(item.id.uuidString.prefix(8))"
        let names = try FileManager.default.contentsOfDirectory(atPath: bundle.appendingPathComponent(folder).path)
        #expect(names.contains("notes.json"))
        #expect(names.contains("timestamp.tsr"))
        #expect(names.contains(Witness.fileName(for: witness)))
        let sums = try String(contentsOf: bundle.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        for name in ["notes.json", "timestamp.tsr", Witness.fileName(for: witness)] { #expect(sums.contains("\(folder)/\(name)")) }
        let readme = try String(contentsOf: bundle.appendingPathComponent("README.txt"), encoding: .utf8)
        #expect(readme.contains("openssl ts -verify -in timestamp.tsr -data <signed file>"))
        #expect(readme.contains("notes.json"))
        let exportedNotes = try SignedNotes.decode(Data(contentsOf: bundle.appendingPathComponent("\(folder)/notes.json")))
        #expect(SidecarVerifier.notes(exportedNotes).verdict == .intact)
        #expect(try Data(contentsOf: bundle.appendingPathComponent("\(folder)/timestamp.tsr")) == TSAFixtures.data("reply.tsr"))
    }
}
