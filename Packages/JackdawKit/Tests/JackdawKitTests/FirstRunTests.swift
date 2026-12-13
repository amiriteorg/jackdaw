import Foundation
import Testing
import UniformTypeIdentifiers
@testable import JackdawKit

@Suite("Hands-on first run")
struct FirstRunTests {
    @Test("Goes capture, seal, check, altered copy; a fast signature skips the queue step")
    func steps() {
        var step = FirstRun.Step.ask
        for (event, expected) in [(FirstRun.Event.queued, FirstRun.Step.ask), (.chose(.new), .take), (.openCheck, .take),
                                  (.queued, .sealing), (.signed, .sealed), (.openCheck, .check), (.alter, .altered)] {
            step = FirstRun.next(step, on: event)
            #expect(step == expected, "\(event)")
        }
        #expect(FirstRun.next(.take, on: .signed) == .sealed)
    }

    @Test("Every step can be skipped")
    func skip() {
        for step in [FirstRun.Step.ask, .take, .sealing, .sealed, .check, .altered] {
            #expect(FirstRun.next(step, on: .skip) == .done)
        }
    }

    @Test("One plain line per step, for both kinds of reader, and a way round a missing camera")
    func lines() {
        for experience in FirstRun.Experience.allCases {
            for step in [FirstRun.Step.ask, .take, .sealing, .sealed, .check, .altered] {
                let line = FirstRun.line(step, experience)
                #expect(!line.isEmpty)
                #expect(!line.contains("\n"))
                #expect(line.filter { $0 == "." }.count <= 2, "\(line)")
            }
        }
        #expect(FirstRun.line(.take, .new, cameraAvailable: false).contains("AUDIO"))
        #expect(FirstRun.line(.take, .new) != FirstRun.line(.take, .knowsCameras))
    }

    @Test("The capture step teaches the shutter hold, and the manual controls to someone who knows cameras")
    func tips() {
        for experience in FirstRun.Experience.allCases {
            let tip = FirstRun.tip(.take, experience) ?? ""
            #expect(tip.contains("Touch and hold"), "\(experience)")
            #expect(tip.filter { $0 == "." }.count <= 2, "\(tip)")
            for step in [FirstRun.Step.ask, .sealing, .sealed, .check, .altered, .done] {
                #expect(FirstRun.tip(step, experience) == nil)
            }
        }
        #expect(FirstRun.tip(.take, .knowsCameras)?.contains("MANUAL") == true)
        #expect(FirstRun.tip(.take, .new, cameraAvailable: false) == nil)
    }
}

@Suite("Altered copy for the first run")
struct AlteredCopyTests {
    @Test("One byte changes, in a new folder; the signed original is untouched and Verify calls the copy ALTERED")
    func alteredCopy() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
        let raw = dir.appendingPathComponent("capture.jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        let item = try await ingestor.ingest(
            unsignedFile: raw, kind: .photo, format: .jpeg,
            context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0")
        )
        let original = store.mediaURL(for: item)
        let originalBytes = try Data(contentsOf: original)
        let originalReport = try ProvenanceVerifier.verify(fileAt: original, mimeType: item.mimeType)
        #expect(IntegrityVerdict.of(recorded: item.sha256, current: try Hashing.sha256Hex(ofFileAt: original), report: originalReport) == .intact)

        let scratch = dir.appendingPathComponent("tmp", isDirectory: true)
        let made = try AlteredCopy.make(from: original, in: scratch)
        #expect(made.folder.deletingLastPathComponent().standardizedFileURL == scratch.standardizedFileURL)
        #expect(made.folder.lastPathComponent.hasPrefix("verification-"), "launch clean-up removes a leftover")
        #expect(!made.url.path.hasPrefix(store.root.path))

        let altered = try Data(contentsOf: made.url)
        #expect(altered.count == originalBytes.count)
        let differences = zip(altered, originalBytes).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        #expect(differences == [made.offset])
        #expect(made.after == ~made.before)

        // The original: same bytes, same hash, still intact.
        #expect(try Data(contentsOf: original) == originalBytes)
        #expect(try Hashing.sha256Hex(ofFileAt: original) == item.sha256)

        let report = try? ProvenanceVerifier.verify(fileAt: made.url, mimeType: item.mimeType)
        let verdict = IntegrityVerdict.of(recorded: item.sha256, current: try Hashing.sha256Hex(ofFileAt: made.url), report: report)
        #expect(verdict == .altered)
        if let report { #expect(!report.isIntact, "the signature itself no longer validates") }

        try FileManager.default.removeItem(at: made.folder)
        #expect(throws: AlteredCopy.Failure.empty) {
            let empty = dir.appendingPathComponent("empty.jpg")
            FileManager.default.createFile(atPath: empty.path, contents: Data())
            _ = try AlteredCopy.make(from: empty, in: scratch)
        }
    }
}
