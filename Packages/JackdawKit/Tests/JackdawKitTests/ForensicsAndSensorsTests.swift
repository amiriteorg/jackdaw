import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import JackdawCore
import JackdawKit
import Testing
import UniformTypeIdentifiers

@Suite("Sensors, solar geometry and forensic inspector")
struct ForensicsAndSensorsTests {

    @Test("RFC 8785 canonical JSON sorts keys by UTF-16 and normalizes numbers and escapes")
    func canonicalJSON() throws {
        let obj: [String: Any] = [
            "b": 1.0,
            "a": -0.0,
            "c": "line\n\"quote\"\\slash/",
            "nested": ["z": true, "m": [3, 2, 1]]
        ]
        let out = try CanonicalJSON.encodeString(obj)
        #expect(out == #"{"a":0,"b":1,"c":"line\n\"quote\"\\slash/","nested":{"m":[3,2,1],"z":true}}"#)
        // Re-encoding with different insertion order produces the exact same SHA-256.
        let obj2: [String: Any] = [
            "nested": ["m": [3, 2, 1], "z": true],
            "c": "line\n\"quote\"\\slash/",
            "a": 0,
            "b": 1
        ]
        #expect(try CanonicalJSON.sha256Hex(of: obj) == CanonicalJSON.sha256Hex(of: obj2))
        #expect(throws: CanonicalJSON.EncodingError.nonFiniteNumber) {
            _ = try CanonicalJSON.encode(["x": Double.nan])
        }
    }

    @Test("SunCalc matches known solar noon and equinox geometry in both hemispheres")
    func sunCalcAccuracy() throws {
        let iso = ISO8601DateFormatter()
        // Vernal equinox ~noon UTC at Greenwich (lat 51.48° N, lon 0°):
        // Sun is near due south (180°) with altitude ≈ 90° - 51.48° ≈ 38.5°.
        let equinox = try #require(iso.date(from: "2026-03-20T12:07:00Z"))
        let greenwich = SunCalc.position(at: equinox, latitude: 51.48, longitude: 0.0)
        #expect(abs(greenwich.azimuthDegrees - 180.0) < 2.0)
        #expect(abs(greenwich.altitudeDegrees - 38.5) < 1.5)
        // Ground shadow points due north (~0° / 360°).
        #expect(abs(SunCalc.angularDifference(greenwich.shadowBearingDegrees, 0.0)) < 2.0)
        #expect(greenwich.shadowLengthRatio != nil)

        // Same date, Sydney solar noon (~02:02 UTC at 151.21° E, -33.87° S):
        // Sun is near due north (0°) with altitude ≈ 90° - 33.87° ≈ 56.1°.
        let sydneyNoon = try #require(iso.date(from: "2026-03-20T02:02:00Z"))
        let sydney = SunCalc.position(at: sydneyNoon, latitude: -33.87, longitude: 151.21)
        #expect(abs(SunCalc.angularDifference(sydney.azimuthDegrees, 0.0)) < 2.5)
        #expect(abs(sydney.altitudeDegrees - 56.1) < 1.5)

        // Shadow verification states
        let match = SunCalc.verifyShadow(
            measuredBearing: greenwich.shadowBearingDegrees + 0.8,
            at: equinox, latitude: 51.48, longitude: 0.0
        )
        if case .match(let delta, _) = match {
            #expect(abs(delta) <= 1.5)
        } else {
            Issue.record("Expected .match, got \(match)")
        }

        let mismatch = SunCalc.verifyShadow(
            measuredBearing: greenwich.shadowBearingDegrees + 45.0,
            at: equinox, latitude: 51.48, longitude: 0.0
        )
        if case .mismatch = mismatch {} else {
            Issue.record("Expected .mismatch, got \(mismatch)")
        }

        // Midnight UTC in Greenwich: sun below horizon
        let midnight = try #require(iso.date(from: "2026-03-20T00:00:00Z"))
        let night = SunCalc.verifyShadow(measuredBearing: 180, at: midnight, latitude: 51.48, longitude: 0.0)
        if case .sunBelowHorizon(let alt) = night {
            #expect(alt < 0)
        } else {
            Issue.record("Expected .sunBelowHorizon, got \(night)")
        }
    }

    @Test("Sensor sidecar is signed into C2PA and exported byte-identically to its signed digest")
    func sensorSidecarSigningAndExport() async throws {
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let identity = try SigningIdentity.ephemeral(subject: .anonymous)
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))

        let photo = dir.appendingPathComponent("shot.jpg")
        try Fixtures.image(type: .jpeg, at: photo)

        let when = Date(timeIntervalSince1970: 1_780_000_000)
        let loc = CaptureLocation(latitude: 48.858844, longitude: 2.294351, horizontalAccuracy: 2.1, altitude: 34.2, verticalAccuracy: 3.4, speed: 0.0, course: 134.5, timestamp: when)
        let sun = SunCalc.position(at: when, latitude: loc.latitude, longitude: loc.longitude)
        let env = EnvironmentalContext(
            monotonicUptimeSeconds: 12_345.678,
            barometricPressureHPa: 1013.42,
            relativeAltitudeMeters: 4.5,
            headingTrueDegrees: 134.52,
            headingMagneticDegrees: 132.10,
            pitchDegrees: -4.21,
            rollDegrees: 0.35,
            yawDegrees: 134.52,
            solarAltitudeDegrees: sun.altitudeDegrees,
            solarAzimuthDegrees: sun.azimuthDegrees
        )
        let ctx = CaptureContext(
            capturedAt: when,
            location: loc,
            deviceModel: "iPhone17,1",
            systemVersion: "iOS 18.0",
            appVersion: "1.2",
            captureSettings: ["camera": "Back Wide"],
            environment: env
        )

        let item = try await ingestor.ingest(unsignedFile: photo, kind: .photo, format: .jpeg, context: ctx)
        let mediaURL = store.mediaURL(for: item)
        let report = try ProvenanceVerifier.verify(fileAt: mediaURL, mimeType: item.mimeType)
        #expect(report.isIntact)
        #expect(report.hasSensorAssertion)

        let expectedSidecarSHA = try SensorSidecar.sha256Hex(capturedAt: when, location: loc, environment: env)
        #expect(report.signedSensorSidecarSHA256 == expectedSidecarSHA)

        // Export bundle and check that sensor-sidecar.json hashes identically to the signed C2PA digest!
        let exporter = EvidenceBundleExporter(store: store, signerChainPEM: identity.certificateChainPEM, appVersion: "1.2")
        let bundle = try await exporter.makeBundle(items: [item], in: dir.appendingPathComponent("export"))
        let itemFolder = bundle.appendingPathComponent("photo-\(item.id.uuidString.prefix(8))")
        let sidecarURL = itemFolder.appendingPathComponent("sensor-sidecar.json")
        #expect(FileManager.default.fileExists(atPath: sidecarURL.path))
        #expect(try Hashing.sha256Hex(ofFileAt: sidecarURL) == expectedSidecarSHA)
    }

    @Test("Acoustic 5-second PCM chunk hashes sign into WAV manifests and pinpoint tampering")
    func acousticChunkIntegrity() async throws {
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build a 12-second WAV (3 chunks: 5s, 5s, 2s) in a closed scope so AVAudioFile flushes its header.
        let wavURL = dir.appendingPathComponent("long.wav")
        try {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 8_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
            let file = try AVAudioFile(forWriting: wavURL, settings: settings)
            let frames = AVAudioFrameCount(8_000 * 12)
            let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
            buf.frameLength = frames
            let ptr = buf.floatChannelData![0]
            for i in 0..<Int(frames) { ptr[i] = Float(sin(2 * Double.pi * 440 * Double(i) / 8_000)) * 0.4 }
            try file.write(from: buf)
        }()
        let preHashes = try AcousticIntegrity.chunkHashes(ofWAVAt: wavURL)
        #expect(preHashes.count == 3)

        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let identity = try SigningIdentity.ephemeral(subject: .anonymous)
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))
        let ctx = CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "macOS", appVersion: "1.2", duration: 12)

        let item = try await ingestor.ingest(unsignedFile: wavURL, kind: .audio, format: .wav, context: ctx)
        let storedURL = store.mediaURL(for: item)
        #expect(item.audioChunkHashes?.count == 3)

        let report = try ProvenanceVerifier.verify(fileAt: storedURL, mimeType: item.mimeType)
        #expect(report.signedAudioChunkHashes == item.audioChunkHashes)
        #expect(try AcousticIntegrity.verify(wavAt: storedURL, expectedHashes: report.signedAudioChunkHashes) == .intact(chunks: 3))

        // Flip a byte inside chunk 1 (around second 7: 7s * 8000 samples * 2 bytes = 112,000 bytes into data).
        let tamperedURL = dir.appendingPathComponent("tampered.wav")
        var bytes = try Data(contentsOf: storedURL)
        let dataMarker = Data("data".utf8)
        let dataRange = try #require(bytes.range(of: dataMarker))
        let flipOffset = dataRange.upperBound + 4 + (7 * 8_000 * 2)
        bytes[flipOffset] ^= 0xFF
        try bytes.write(to: tamperedURL)

        let verification = try AcousticIntegrity.verify(wavAt: tamperedURL, expectedHashes: report.signedAudioChunkHashes)
        #expect(verification == .tampered(mismatchedChunks: [1], totalChunks: 3))
    }

    @Test("ForensicAnalyzer extracts EXIF metadata, flags anomalies, and builds ELA + noise maps + video keyframes")
    func forensicAnalyzerEndToEnd() async throws {
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create a JPEG with EXIF DateTimeOriginal != TIFF ModifyDate, editing Software, and GPS coordinates.
        let jpgURL = dir.appendingPathComponent("suspect.jpg")
        let width = 128, height = 96
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let stripe = ((x / 8) + (y / 8)) % 2 == 0
                pixels[i] = stripe ? 210 : 40
                pixels[i + 1] = UInt8((x * 2) % 255)
                pixels[i + 2] = UInt8((y * 2) % 255)
                pixels[i + 3] = 255
            }
        }
        let ctx = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let cgImage = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(jpgURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone 17 Pro",
                kCGImagePropertyTIFFSoftware: "Adobe Photoshop 2026",
                kCGImagePropertyTIFFDateTime: "2026:05:18 16:00:00"
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:05:18 14:23:19",
                kCGImagePropertyExifOffsetTimeOriginal: "+00:00"
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 48.858844,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 2.294351,
                kCGImagePropertyGPSLongitudeRef: "E"
            ]
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let meta = await ForensicAnalyzer.extractMetadata(from: jpgURL)
        #expect(meta.software == "Adobe Photoshop 2026")
        #expect(meta.claimedDate != nil)
        #expect(abs((meta.claimedLatitude ?? 0) - 48.858844) < 0.001)
        #expect(abs((meta.claimedLongitude ?? 0) - 2.294351) < 0.001)
        #expect(meta.warnings.count == 2) // date mismatch + Photoshop tag

        let ela = try ForensicAnalyzer.errorLevelAnalysis(fileAt: jpgURL)
        #expect(ela.width == width)
        #expect(ela.height == height)
        #expect(!ela.pngData.isEmpty)

        let noise = try ForensicAnalyzer.noiseResidualMap(fileAt: jpgURL)
        #expect(noise.width == width)
        #expect(noise.height == height)
        #expect(!noise.pngData.isEmpty)
        #expect(noise.meanIntensity > 0)

        let movURL = dir.appendingPathComponent("clip.mov")
        try await Fixtures.mov(at: movURL)
        let keyframes = try await ForensicAnalyzer.extractKeyframes(from: movURL, maxCount: 4)
        #expect(!keyframes.isEmpty)
        #expect(keyframes.allSatisfy { $0.sha256.count == 64 && !$0.jpegData.isEmpty })
    }
}
