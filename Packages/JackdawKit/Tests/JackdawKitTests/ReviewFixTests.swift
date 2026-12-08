import Foundation
import ImageIO
import Testing
@testable import JackdawKit

/// Regressions found reviewing release 1.2.
@Suite("Canonical JSON numbers")
struct CanonicalJSONNumberTests {
    /// RFC 8785 Appendix B: IEEE 754 bit patterns and their canonical text.
    static let vectors: [(UInt64, String)] = [
        (0x0000_0000_0000_0000, "0"),
        (0x8000_0000_0000_0000, "0"),
        (0x0000_0000_0000_0001, "5e-324"),
        (0x8000_0000_0000_0001, "-5e-324"),
        (0x7FEF_FFFF_FFFF_FFFF, "1.7976931348623157e+308"),
        (0xFFEF_FFFF_FFFF_FFFF, "-1.7976931348623157e+308"),
        (0x4340_0000_0000_0000, "9007199254740992"),
        (0xC340_0000_0000_0000, "-9007199254740992"),
        (0x4430_0000_0000_0000, "295147905179352830000"),
        (0x44B5_2D02_C7E1_4AF5, "9.999999999999997e+22"),
        (0x44B5_2D02_C7E1_4AF6, "1e+23"),
        (0x44B5_2D02_C7E1_4AF7, "1.0000000000000001e+23"),
        (0x444B_1AE4_D6E2_EF4E, "999999999999999700000"),
        (0x444B_1AE4_D6E2_EF4F, "999999999999999900000"),
        (0x444B_1AE4_D6E2_EF50, "1e+21"),
        (0x3EB0_C6F7_A0B5_ED8C, "9.999999999999997e-7"),
        (0x3EB0_C6F7_A0B5_ED8D, "0.000001"),
        (0x41B3_DE43_5555_5553, "333333333.3333332"),
        (0x41B3_DE43_5555_5554, "333333333.33333325"),
        (0x41B3_DE43_5555_5555, "333333333.3333333"),
        (0x41B3_DE43_5555_5556, "333333333.3333334"),
        (0x41B3_DE43_5555_5557, "333333333.33333343"),
        (0xBECB_F647_612F_3696, "-0.0000033333333333333333"),
        (0x4314_3FF3_C1CB_0959, "1424953923781206.2"),
    ]

    @Test("Numbers follow ECMAScript Number::toString (RFC 8785 Appendix B)")
    func appendixB() throws {
        for (bits, expected) in Self.vectors {
            let text = try CanonicalJSON.encodeString(Double(bitPattern: bits))
            #expect(text == expected, "0x\(String(bits, radix: 16))")
        }
        #expect(try CanonicalJSON.encodeString(1e-7) == "1e-7")
        #expect(try CanonicalJSON.encodeString(1e-5) == "0.00001")
        #expect(try CanonicalJSON.encodeString(1e16) == "10000000000000000")
        #expect(try CanonicalJSON.encodeString(0.1) == "0.1")
        #expect(try CanonicalJSON.encodeString(-12.5) == "-12.5")
        #expect(try CanonicalJSON.encodeString(9_007_199_254_740_993) == "9007199254740992", "integers are IEEE doubles")
    }

    @Test("0 and 1 read back from JSON stay numbers; true and false stay booleans")
    func zeroAndOne() throws {
        let parsed = try JSONSerialization.jsonObject(with: Data(#"{"a":0,"b":1,"c":true,"d":1.0,"e":false,"f":[0,1]}"#.utf8))
        #expect(try CanonicalJSON.encodeString(parsed) == #"{"a":0,"b":1,"c":true,"d":1,"e":false,"f":[0,1]}"#)
        let swift: [String: Any] = ["n": 0, "m": 1.0, "t": true]
        #expect(try CanonicalJSON.encodeString(swift) == #"{"m":1,"n":0,"t":true}"#)
    }
}

@Suite("Photo dates and time zones")
struct PhotoDateTests {
    func jpeg(tiffDate: String, original: String, offsetOriginal: String?, offset: String?) throws -> URL {
        let url = try Fixtures.tempDirectory().appendingPathComponent("p.jpg")
        try Fixtures.image(type: .jpeg, at: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: original]
        if let offsetOriginal { exif[kCGImagePropertyExifOffsetTimeOriginal] = offsetOriginal }
        if let offset { exif[kCGImagePropertyExifOffsetTime] = offset }
        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFDateTime: tiffDate], // ImageIO drops a TIFF dictionary holding only a date
            kCGImagePropertyExifDictionary: exif,
        ]
        let out = url.deletingLastPathComponent().appendingPathComponent("dated.jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return out
    }

    @Test("An untouched photo taken outside UTC raises no edit warning")
    func outsideUTC() throws {
        let both = try jpeg(tiffDate: "2026:01:10 14:00:00", original: "2026:01:10 14:00:00", offsetOriginal: "+01:00", offset: "+01:00")
        let meta = try #require(ForensicAnalyzer.extractImageMetadata(from: both))
        #expect(meta.warnings.isEmpty, "\(meta.warnings)")
        #expect(meta.claimedDate == Date(timeIntervalSince1970: 1_768_050_000), "13:00 UTC")
        #expect(meta.claimedDateZoneKnown)

        let originalOnly = try jpeg(tiffDate: "2026:01:10 14:00:00", original: "2026:01:10 14:00:00", offsetOriginal: "+01:00", offset: nil)
        #expect(try #require(ForensicAnalyzer.extractImageMetadata(from: originalOnly)).warnings.isEmpty)
    }

    @Test("A re-save two hours later is still flagged")
    func resaved() throws {
        let url = try jpeg(tiffDate: "2026:01:10 16:00:00", original: "2026:01:10 14:00:00", offsetOriginal: "+01:00", offset: "+01:00")
        let meta = try #require(ForensicAnalyzer.extractImageMetadata(from: url))
        #expect(meta.warnings.count == 1)
        #expect(meta.warnings.first?.contains("7200") == true)
    }

    @Test("Without an offset the claimed time is marked as zone unknown")
    func noZone() throws {
        let url = try jpeg(tiffDate: "2026:01:10 14:00:00", original: "2026:01:10 14:00:00", offsetOriginal: nil, offset: nil)
        let meta = try #require(ForensicAnalyzer.extractImageMetadata(from: url))
        #expect(meta.warnings.isEmpty)
        #expect(meta.claimedDate != nil)
        #expect(!meta.claimedDateZoneKnown)
    }
}

@Suite("Sensor values that aren't numbers")
struct NonFiniteSensorTests {
    @Test("A NaN or infinite sensor reading is left out instead of crashing the signing")
    func nonFinite() throws {
        let environment = EnvironmentalContext(
            barometricPressureHPa: .nan, headingTrueDegrees: 12.5, pitchDegrees: .infinity, rollDegrees: 0
        )
        let location = CaptureLocation(latitude: 55.7, longitude: 12.6, horizontalAccuracy: 5, altitude: .nan, speed: .nan, timestamp: Date())
        let context = CaptureContext(capturedAt: Date(), location: location, deviceModel: "Test", systemVersion: "1",
                                     appVersion: "0.1.0", environment: environment)
        let json = try ManifestFactory.manifestJSON(kind: .photo, format: .jpeg, title: "t", context: context)
        #expect(json.contains("heading_true_north_degrees"))
        #expect(!json.contains("barometric_pressure_hpa"))
        #expect(!json.contains("pitch_degrees"))
        #expect(json.contains("sensor_sidecar_sha256"))
        let sidecar = try SensorSidecar.canonicalData(capturedAt: Date(), location: location, environment: environment)
        #expect(!String(decoding: sidecar, as: UTF8.self).contains("speed_mps"))
    }
}

@Suite("Crafted WAV files")
struct CraftedWAVTests {
    func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
    func u16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }

    func wav(format: Int = 1, rate: Int, blockAlign: Int, dataBytes: Int, extensibleSubformat: Int? = nil) throws -> URL {
        var fmt = u16(format) + u16(1) + u32(rate) + u32(rate * blockAlign) + u16(blockAlign) + u16(blockAlign * 8)
        if let extensibleSubformat {
            fmt += u16(22) + u16(blockAlign * 8) + u32(4) + u16(extensibleSubformat) + Data(count: 14)
        }
        var body = Data("WAVE".utf8)
        body += Data("fmt ".utf8) + u32(fmt.count) + fmt
        body += Data("data".utf8) + u32(dataBytes) + Data(repeating: 7, count: dataBytes)
        let url = try Fixtures.tempDirectory().appendingPathComponent("x.wav")
        try (Data("RIFF".utf8) + u32(body.count) + body).write(to: url)
        return url
    }

    @Test("A sample rate that would make millions of chunks is refused")
    func tinyRate() throws {
        let url = try wav(rate: 1, blockAlign: 1, dataBytes: 1_000_000)
        #expect(throws: (any Error).self) { try AcousticIntegrity.chunkHashes(ofWAVAt: url) }
    }

    @Test("An extensible WAV is read only when its subformat is PCM or float")
    func extensible() throws {
        let pcm = try wav(format: 0xFFFE, rate: 8000, blockAlign: 2, dataBytes: 16000 * 6, extensibleSubformat: 1)
        #expect(try AcousticIntegrity.chunkHashes(ofWAVAt: pcm).count == 2)
        let compressed = try wav(format: 0xFFFE, rate: 8000, blockAlign: 2, dataBytes: 16000, extensibleSubformat: 0x55)
        #expect(throws: (any Error).self) { try AcousticIntegrity.chunkHashes(ofWAVAt: compressed) }
    }

    @Test("A non-finite chunk length is refused, not a crash")
    func infiniteChunk() throws {
        let url = try wav(rate: 8000, blockAlign: 2, dataBytes: 16000)
        #expect(try AcousticIntegrity.chunkHashes(ofWAVAt: url, chunkSeconds: .infinity).isEmpty)
        #expect(try AcousticIntegrity.chunkHashes(ofWAVAt: url, chunkSeconds: .nan).isEmpty)
    }
}

@Suite("Small parsers")
struct SmallParserTests {
    @Test("ISO 6709 locations with a CRS suffix still read")
    func iso6709() throws {
        let plain = try #require(ForensicAnalyzer.parseISO6709("+52.5162+013.3777/"))
        #expect(plain.lat == 52.5162 && plain.lon == 13.3777)
        let crs = try #require(ForensicAnalyzer.parseISO6709("+52.5162+013.3777+034.200CRSWGS_84/"))
        #expect(crs.lat == 52.5162 && crs.lon == 13.3777)
        let crsNoAltitude = try #require(ForensicAnalyzer.parseISO6709("-33.8568+151.2153CRSWGS_84/"))
        #expect(crsNoAltitude.lat == -33.8568 && crsNoAltitude.lon == 151.2153)
    }

    @Test("Angles normalize into 0..<360")
    func degrees() {
        #expect(SunCalc.SolarPosition.normalizeDegrees(-1e-15) < 360)
        #expect(SunCalc.SolarPosition.normalizeDegrees(-90) == 270)
        #expect(SunCalc.SolarPosition.normalizeDegrees(720) == 0)
    }

    @Test("Huge whole numbers in metadata are shown, not a crash")
    func hugeNumbers() {
        #expect(ForensicAnalyzer.stringify(1e300) != nil)
        #expect(ForensicAnalyzer.stringify(42.0) == "42")
    }
}

@Suite("Shadow check limits")
struct ShadowLimitTests {
    @Test("With the sun nearly overhead the shadow direction can't be checked")
    func overhead() throws {
        // Singapore near solar noon at the March equinox: the sun is about 88° up.
        let noon = try #require(ISO8601DateFormatter().date(from: "2026-03-20T05:10:00Z"))
        #expect(SunCalc.position(at: noon, latitude: 1.35, longitude: 103.82).altitudeDegrees > 80)
        let verdict = SunCalc.verifyShadow(measuredBearing: 0, at: noon, latitude: 1.35, longitude: 103.82)
        guard case .indeterminate = verdict else { Issue.record("got \(verdict)"); return }
    }

    @Test("A few degrees off is consistent: a hand measurement can't do better")
    func handMeasured() throws {
        let afternoon = try #require(ISO8601DateFormatter().date(from: "2026-06-21T14:00:00Z"))
        let expected = SunCalc.position(at: afternoon, latitude: 51.48, longitude: 0).shadowBearingDegrees
        guard case .match = SunCalc.verifyShadow(measuredBearing: expected + 4, at: afternoon, latitude: 51.48, longitude: 0)
        else { Issue.record("4° off should be consistent"); return }
        guard case .close = SunCalc.verifyShadow(measuredBearing: expected + 12, at: afternoon, latitude: 51.48, longitude: 0)
        else { Issue.record("12° off should be close"); return }
    }

    @Test("The sun counts as up from the moment it shows, refraction included")
    func refraction() {
        #expect(SunCalc.SolarPosition(altitudeDegrees: -0.5, azimuthDegrees: 90).isDaylight)
        #expect(!SunCalc.SolarPosition(altitudeDegrees: -1, azimuthDegrees: 90).isDaylight)
    }
}

@Suite("Pixel maps at full resolution")
struct PixelMapTests {
    /// A gradient with RGB noise of ±`amplitude` (±127 for pure noise); `seed` fixed so
    /// runs are repeatable.
    func noise(width: Int, height: Int, seed: UInt64, amplitude: Int = 127) -> [UInt8] {
        var state = seed
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height { for x in 0..<width { for c in 0..<3 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let base = amplitude >= 127 ? 128 : (x * 255 / width + y * 128 / height + c * 40) % 256
            let n = Int(state >> 56) % (2 * amplitude + 1) - amplitude
            bytes[(y * width + x) * 4 + c] = UInt8(max(0, min(255, base + n)))
        } } }
        return bytes
    }

    func image(_ rgba: [UInt8], width: Int, height: Int) throws -> CGImage {
        var copy = rgba
        let context = try #require(CGContext(
            data: &copy, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    func jpeg(_ image: CGImage, quality: Double, to url: URL) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    func pixels(of map: ForensicAnalyzer.ForensicImageMap) throws -> [UInt8] {
        let source = try #require(CGImageSourceCreateWithData(map.pngData as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: map.width * map.height * 4)
        let context = try #require(CGContext(
            data: &bytes, width: map.width, height: map.height, bitsPerComponent: 8, bytesPerRow: map.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: map.width, height: map.height))
        return bytes
    }

    /// Measured on this fixture: 3.1× at full resolution; 1.3× when the photo was shrunk to
    /// 1024 px first, as release 1.2 did, which loses the 8×8 compression grid.
    @Test("ELA lights up a patch pasted into an already-compressed photo")
    func splice() throws {
        let dir = try Fixtures.tempDirectory()
        let size = 2048
        // The background has been through a low-quality JPEG save already.
        let first = dir.appendingPathComponent("first.jpg")
        try jpeg(image(noise(width: size, height: size, seed: 1, amplitude: 6), width: size, height: size), quality: 0.5, to: first)
        let source = try #require(CGImageSourceCreateWithURL(first as CFURL, nil))
        let background = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var rgba = [UInt8](repeating: 0, count: size * size * 4)
        let context = try #require(CGContext(
            data: &rgba, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(background, in: CGRect(x: 0, y: 0, width: size, height: size))
        // Paste never-compressed content into rows and columns 512..<1024 (8×8 aligned).
        let patch = noise(width: size, height: size, seed: 2, amplitude: 6)
        for y in 512..<1024 { for x in 512..<1024 { for c in 0..<3 { rgba[(y * size + x) * 4 + c] = patch[(y * size + x) * 4 + c] } } }
        let spliced = dir.appendingPathComponent("spliced.jpg")
        try jpeg(image(rgba, width: size, height: size), quality: 0.9, to: spliced)

        let map = try ForensicAnalyzer.errorLevelAnalysis(fileAt: spliced)
        #expect(map.analysedWidth == size && map.width == 1024)
        let out = try pixels(of: map)
        var inside = 0.0, outside = 0.0, insideCount = 0.0, outsideCount = 0.0
        for y in 0..<map.height { for x in 0..<map.width {
            let fy = Double(y) / Double(map.height), fx = Double(x) / Double(map.width)
            let v = Double(out[(y * map.width + x) * 4])
            if (0.27..<0.48).contains(fy) && (0.27..<0.48).contains(fx) { inside += v; insideCount += 1 }
            else if !(0.22..<0.53).contains(fy) || !(0.22..<0.53).contains(fx) { outside += v; outsideCount += 1 }
        } }
        #expect(inside / insideCount > 2 * (outside / outsideCount), "inside \(inside / insideCount), outside \(outside / outsideCount)")
    }

    @Test("Big photos are analysed at full size and the map is pooled for display")
    func pooled() throws {
        let dir = try Fixtures.tempDirectory()
        let url = dir.appendingPathComponent("big.jpg")
        try jpeg(image(noise(width: 3000, height: 2000, seed: 3), width: 3000, height: 2000), quality: 0.9, to: url)
        let ela = try ForensicAnalyzer.errorLevelAnalysis(fileAt: url)
        #expect(ela.analysedWidth == 3000 && ela.analysedHeight == 2000)
        #expect(ela.width == 1000 && ela.height == 667)
        let noise = try ForensicAnalyzer.noiseResidualMap(fileAt: url)
        #expect(noise.analysedWidth == 3000 && noise.width == 1000)
    }

    @Test("ELA refuses formats it means nothing for")
    func notJPEG() throws {
        let url = try Fixtures.tempDirectory().appendingPathComponent("a.png")
        try Fixtures.image(type: .png, at: url)
        #expect(throws: ForensicAnalyzer.AnalysisError.notJPEG) { try ForensicAnalyzer.errorLevelAnalysis(fileAt: url) }
        #expect(try ForensicAnalyzer.noiseResidualMap(fileAt: url).width == 64)
    }
}

@Suite("Attitude in the sidecar")
struct AttitudeSidecarTests {
    @Test("The quaternion and its reference frame are signed, so the attitude can be read without gimbal lock")
    func quaternion() throws {
        let environment = EnvironmentalContext(
            headingTrueDegrees: 90, pitchDegrees: 89.9, rollDegrees: 0, yawDegrees: 10,
            attitudeQuaternion: [0.7071067811865476, 0.7071067811865476, 0, 0], attitudeReferenceFrame: "xTrueNorthZVertical"
        )
        let json = String(decoding: try SensorSidecar.canonicalData(capturedAt: Date(timeIntervalSince1970: 0), location: nil, environment: environment), as: UTF8.self)
        #expect(json.contains(#""quaternion_wxyz":[0.707107,0.707107,0,0]"#))
        #expect(json.contains(#""reference_frame":"xTrueNorthZVertical""#))
        #expect(json.contains(#""heading_reference":"device_top_edge_portrait""#))
        #expect(!json.contains("monotonic"))
    }
}

@Suite("Signed sensor digest")
struct SensorDigestTests {
    @Test("The sensor assertion read back from the file re-hashes to its signed digest, zeros and ones included")
    func rehash() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let identity = try SigningIdentity.ephemeral()
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))
        let photo = dir.appendingPathComponent("shot.jpg")
        try Fixtures.image(type: .jpeg, at: photo)
        let when = Date(timeIntervalSince1970: 1_780_000_000)
        // A phone held still and level: speed 0, roll 0, pitch 1.
        let location = CaptureLocation(latitude: 48.858844, longitude: 2.294351, horizontalAccuracy: 1, altitude: 34, speed: 0, course: 0, timestamp: when)
        let environment = EnvironmentalContext(barometricPressureHPa: 1000, headingTrueDegrees: 0, pitchDegrees: 1, rollDegrees: 0,
                                               attitudeQuaternion: [1, 0, 0, 0], attitudeReferenceFrame: "xTrueNorthZVertical")
        let context = CaptureContext(capturedAt: when, location: location, deviceModel: "Test", systemVersion: "1", appVersion: "1.2", environment: environment)
        let item = try await ingestor.ingest(unsignedFile: photo, kind: .photo, format: .jpeg, context: context)
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: item), mimeType: item.mimeType)
        #expect(report.isIntact)
        #expect(report.signedSensorSidecarSHA256 != nil)
        #expect(report.sensorSidecarDigestMatches == true)
    }
}
