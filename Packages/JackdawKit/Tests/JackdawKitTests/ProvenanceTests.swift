import C2PA
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import JackdawKit

@Suite("Provenance signing and verification")
struct ProvenanceTests {
    let identity: SigningIdentity
    let dir: URL

    init() throws {
        identity = try SigningIdentity.ephemeral()
        dir = try Fixtures.tempDirectory()
    }

    func context(location: CaptureLocation? = nil) -> CaptureContext {
        CaptureContext(
            capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
            location: location,
            deviceModel: "TestDevice",
            systemVersion: "1.0",
            appVersion: "0.1.0",
            captureSettings: ["pipeline": "test"]
        )
    }

    func signAndVerify(_ format: MediaFormat, kind: EvidenceItem.Kind, source: URL) throws -> VerificationReport {
        let signed = dir.appendingPathComponent("signed.\(format.fileExtension)")
        let manifest = try ManifestFactory.manifestJSON(kind: kind, format: format, title: "t", context: context())
        let outcome = try ProvenanceSigner(identity: identity, timestampAuthority: nil)
            .sign(source: source, destination: signed, mimeType: format.mimeType, manifestJSON: manifest)
        #expect(outcome.timestamped == false)
        return try ProvenanceVerifier.verify(fileAt: signed, mimeType: format.mimeType)
    }

    @Test("c2pa-rs supports every format the app records")
    func supportedFormats() {
        let supported = Set(Builder.supportedMimeTypes)
        for format in [MediaFormat.dng, .jpeg, .quickTime, .wav, .m4a] {
            #expect(supported.contains(format.mimeType), "\(format.mimeType) not in \(supported.sorted())")
        }
    }

    @Test("JPEG photo signs and verifies intact, carrying the capture assertion")
    func jpeg() throws {
        let source = dir.appendingPathComponent("in.jpg")
        try Fixtures.image(type: .jpeg, at: source)
        let report = try signAndVerify(.jpeg, kind: .photo, source: source)
        #expect(report.isIntact, "failures: \(report.failures)")
        #expect(report.rawJSON.contains(ManifestFactory.captureAssertionLabel))
        #expect(report.rawJSON.contains("c2pa.created"))
        #expect(report.commonName == "Jackdaw Field Device" || report.issuer != nil)
    }

    @Test("TIFF-structured raw photo signs as DNG")
    func dng() throws {
        let source = dir.appendingPathComponent("in.dng")
        try Fixtures.image(type: .tiff, at: source)
        let report = try signAndVerify(.dng, kind: .photo, source: source)
        #expect(report.isIntact, "failures: \(report.failures)")
    }

    @Test("Uncompressed WAV recording signs and verifies")
    func wav() throws {
        let source = dir.appendingPathComponent("in.wav")
        try Fixtures.wav(at: source)
        let report = try signAndVerify(.wav, kind: .audio, source: source)
        #expect(report.isIntact, "failures: \(report.failures)")
    }

    @Test("QuickTime video signs and verifies")
    func mov() async throws {
        let source = dir.appendingPathComponent("in.mov")
        try await Fixtures.mov(at: source)
        let report = try signAndVerify(.quickTime, kind: .video, source: source)
        #expect(report.isIntact, "failures: \(report.failures)")
    }

    @Test("Changing one byte of the media after signing is detected")
    func tamperDetected() throws {
        let source = dir.appendingPathComponent("in.wav")
        try Fixtures.wav(at: source)
        let signed = dir.appendingPathComponent("signed.wav")
        let manifest = try ManifestFactory.manifestJSON(kind: .audio, format: .wav, title: "t", context: context())
        _ = try ProvenanceSigner(identity: identity, timestampAuthority: nil)
            .sign(source: source, destination: signed, mimeType: MediaFormat.wav.mimeType, manifestJSON: manifest)

        var bytes = try Data(contentsOf: signed)
        // Flip one audio sample inside the PCM `data` chunk (C2PA appends its own chunk
        // to the end of the file, so the last bytes are manifest, not audio).
        let dataChunk = try #require(bytes.range(of: Data("data".utf8)))
        let index = dataChunk.upperBound + 4 + 1_000
        bytes[index] ^= 0xFF
        try bytes.write(to: signed)

        let report = try ProvenanceVerifier.verify(fileAt: signed, mimeType: MediaFormat.wav.mimeType)
        #expect(report.state == .invalid, "report: \(report.failures) \(report.rawJSON.prefix(400))")
        #expect(!report.failures.isEmpty)
    }

    @Test("A file without Content Credentials reports missing")
    func missing() throws {
        let source = dir.appendingPathComponent("plain.jpg")
        try Fixtures.image(type: .jpeg, at: source)
        let report = try ProvenanceVerifier.verify(fileAt: source, mimeType: "image/jpeg")
        #expect(report.state == .missing)
    }

    @Test("Unreachable timestamp authority falls back to an untimestamped signature")
    func timestampFallback() throws {
        let source = dir.appendingPathComponent("in.jpg")
        try Fixtures.image(type: .jpeg, at: source)
        let signed = dir.appendingPathComponent("signed.jpg")
        let manifest = try ManifestFactory.manifestJSON(kind: .photo, format: .jpeg, title: "t", context: context())
        let outcome = try ProvenanceSigner(identity: identity, timestampAuthority: URL(string: "http://127.0.0.1:9/tsa"))
            .sign(source: source, destination: signed, mimeType: "image/jpeg", manifestJSON: manifest)
        #expect(outcome.timestamped == false)
        #expect(outcome.timestampError != nil)
        #expect(try ProvenanceVerifier.verify(fileAt: signed, mimeType: "image/jpeg").isIntact)
    }

    @Test("Manifest JSON escapes user text and omits location unless given")
    func manifestEscaping() throws {
        let json = try ManifestFactory.manifestJSON(
            kind: .photo, format: .jpeg, title: #"evil", "title": "x"#, context: context()
        )
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        #expect(object["title"] as? String == #"evil", "title": "x"#)
        #expect(!json.contains("latitude"))

        let located = try ManifestFactory.manifestJSON(
            kind: .photo, format: .jpeg, title: "t",
            context: context(location: CaptureLocation(latitude: 1, longitude: 2, horizontalAccuracy: 5, altitude: nil, timestamp: Date()))
        )
        #expect(located.contains("latitude"))
    }

    @Test("Certificate chain is bound to the identity's key")
    func chainMatchesKey() throws {
        #expect(IdentityStore.chain(identity.certificateChainPEM, matches: identity.privateKey))
        let other = try SigningIdentity.ephemeral()
        #expect(!IdentityStore.chain(identity.certificateChainPEM, matches: other.privateKey))
        #expect(identity.fingerprint.count == 64)
    }
}

@Suite("Markers")
struct MarkerTests {
    @Test("Markers dropped while recording are signed into the manifest and kept on the item")
    func markersSignedAndStored() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let raw = dir.appendingPathComponent("a.wav")
        try Fixtures.wav(at: raw)
        let item = try await EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try .ephemeral(), timestampAuthority: nil))
            .ingest(unsignedFile: raw, kind: .audio, format: .wav,
                    context: CaptureContext(capturedAt: Date(), deviceModel: "T", systemVersion: "1", appVersion: "0",
                                            duration: 1, markers: [0.25, 0.7504]))
        #expect(item.markers == [0.25, 0.7504])
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: item), mimeType: "wav")
        #expect(report.rawJSON.contains("markers_seconds"))
        #expect(report.isIntact)
    }

    @Test("A queued capture written before markers existed still decodes")
    func legacyContextDecodes() throws {
        let json = #"{"capturedAt":"2026-12-06T21:00:00Z","deviceModel":"T","systemVersion":"1","appVersion":"0","captureSettings":{}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let context = try decoder.decode(CaptureContext.self, from: Data(json.utf8))
        #expect(context.markers == nil)
    }
}
