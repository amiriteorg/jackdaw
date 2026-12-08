import Accelerate
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Local, offline forensic analysis for images and video: deep EXIF/TIFF/IPTC/GPS metadata
/// extraction, Error Level Analysis (ELA), 2D high-frequency noise residual mapping, and
/// video keyframe extraction with per-frame SHA-256 digests.
public enum ForensicAnalyzer {
    public enum AnalysisError: Error, LocalizedError, Equatable {
        case unreadableImage
        case encodingFailed
        case unreadableVideo

        public var errorDescription: String? {
            switch self {
            case .unreadableImage: "Could not decode the image for forensic inspection."
            case .encodingFailed: "Could not encode the forensic analysis preview."
            case .unreadableVideo: "Could not read video tracks for keyframe extraction."
            }
        }
    }

    // MARK: - Deep Metadata

    public struct MetadataSection: Hashable, Sendable {
        public let title: String
        public let rows: [MetadataRow]

        public init(title: String, rows: [MetadataRow]) {
            self.title = title
            self.rows = rows
        }
    }

    public struct MetadataRow: Hashable, Sendable {
        public let key: String
        public let value: String

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    public struct ForensicMetadata: Hashable, Sendable {
        public let sections: [MetadataSection]
        public let claimedDate: Date?
        /// False when the file gives a wall-clock time with no UTC offset: `claimedDate` then
        /// reads that time as UTC, and the real moment is unknown by up to a day.
        public var claimedDateZoneKnown: Bool = true
        public let claimedLatitude: Double?
        public let claimedLongitude: Double?
        public let software: String?
        /// Non-empty when EXIF/TIFF dates disagree, software tags indicate editing, or
        /// other metadata anomalies are found.
        public let warnings: [String]

        public var isEmpty: Bool { sections.isEmpty && warnings.isEmpty }
    }

    /// Extracts structured EXIF, TIFF, IPTC, GPS, and camera/lens metadata from an image or video.
    public static func extractMetadata(from url: URL) async -> ForensicMetadata {
        if let imageMeta = extractImageMetadata(from: url) {
            return imageMeta
        }
        return await extractVideoMetadata(from: url)
    }

    public static func extractImageMetadata(from url: URL) -> ForensicMetadata? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return nil
        }

        var sections: [MetadataSection] = []
        var warnings: [String] = []
        var claimedDate: Date?
        var claimedLat: Double?
        var claimedLon: Double?
        var software: String?

        // Top-level image geometry & color
        var general: [MetadataRow] = []
        if let w = props[kCGImagePropertyPixelWidth as String], let h = props[kCGImagePropertyPixelHeight as String] {
            general.append(MetadataRow(key: "Dimensions", value: "\(w) × \(h) px"))
        }
        if let color = props[kCGImagePropertyColorModel as String] as? String {
            general.append(MetadataRow(key: "Color model", value: color))
        }
        if let profile = props[kCGImagePropertyProfileName as String] as? String {
            general.append(MetadataRow(key: "Color profile", value: profile))
        }
        if let depth = props[kCGImagePropertyDepth as String] {
            general.append(MetadataRow(key: "Bit depth", value: "\(depth)-bit"))
        }
        if let orientation = props[kCGImagePropertyOrientation as String] {
            general.append(MetadataRow(key: "Orientation", value: "\(orientation)"))
        }
        if !general.isEmpty { sections.append(MetadataSection(title: "Image", rows: general)) }

        // TIFF. Its modify date takes its UTC offset from the EXIF OffsetTime tag.
        let exifDictionary = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        var tiffDate: (wallClock: Date, instant: Date?)?
        if let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            var rows: [MetadataRow] = []
            for (k, label) in [
                (kCGImagePropertyTIFFMake as String, "Make"),
                (kCGImagePropertyTIFFModel as String, "Model"),
                (kCGImagePropertyTIFFSoftware as String, "Software"),
                (kCGImagePropertyTIFFDateTime as String, "Modify date"),
                (kCGImagePropertyTIFFArtist as String, "Artist"),
                (kCGImagePropertyTIFFCopyright as String, "Copyright")
            ] {
                if let val = stringify(tiff[k]) {
                    rows.append(MetadataRow(key: label, value: val))
                    if k == (kCGImagePropertyTIFFSoftware as String) { software = val }
                    if k == (kCGImagePropertyTIFFDateTime as String) {
                        tiffDate = parseEXIFDates(val, offset: exifDictionary?[kCGImagePropertyExifOffsetTime as String] as? String)
                    }
                }
            }
            if !rows.isEmpty { sections.append(MetadataSection(title: "TIFF", rows: rows)) }
        }

        // EXIF
        var exifOriginalDate: (wallClock: Date, instant: Date?)?
        if let exif = exifDictionary {
            var rows: [MetadataRow] = []
            for (k, label) in [
                (kCGImagePropertyExifDateTimeOriginal as String, "Date original"),
                (kCGImagePropertyExifDateTimeDigitized as String, "Date digitized"),
                (kCGImagePropertyExifOffsetTimeOriginal as String, "UTC offset"),
                (kCGImagePropertyExifLensMake as String, "Lens make"),
                (kCGImagePropertyExifLensModel as String, "Lens model"),
                (kCGImagePropertyExifLensSerialNumber as String, "Lens serial"),
                (kCGImagePropertyExifBodySerialNumber as String, "Body serial"),
                (kCGImagePropertyExifFocalLength as String, "Focal length"),
                (kCGImagePropertyExifFocalLenIn35mmFilm as String, "35mm equiv"),
                (kCGImagePropertyExifFNumber as String, "Aperture (f/)"),
                (kCGImagePropertyExifExposureTime as String, "Exposure time"),
                (kCGImagePropertyExifISOSpeedRatings as String, "ISO"),
                (kCGImagePropertyExifWhiteBalance as String, "White balance"),
                (kCGImagePropertyExifFlash as String, "Flash"),
                (kCGImagePropertyExifUserComment as String, "User comment")
            ] {
                if let val = stringify(exif[k]) {
                    rows.append(MetadataRow(key: label, value: val))
                    if k == (kCGImagePropertyExifDateTimeOriginal as String) {
                        let offset = exif[kCGImagePropertyExifOffsetTimeOriginal as String] as? String
                        exifOriginalDate = parseEXIFDates(val, offset: offset)
                    }
                }
            }
            if !rows.isEmpty { sections.append(MetadataSection(title: "EXIF", rows: rows)) }
        }

        let claimed = exifOriginalDate ?? tiffDate
        claimedDate = claimed.map { $0.instant ?? $0.wallClock }
        let claimedDateZoneKnown = claimed?.instant != nil

        // Timestamp consistency & editing software warnings. Compare instants when both dates
        // carry an offset, otherwise the wall-clock times as written.
        if let orig = exifOriginalDate, let mod = tiffDate {
            let gap = if let a = orig.instant, let b = mod.instant { abs(b.timeIntervalSince(a)) }
                      else { abs(mod.wallClock.timeIntervalSince(orig.wallClock)) }
            if gap > 60 {
            let delta = Int(gap)
            warnings.append("TIFF ModifyDate differs from EXIF DateTimeOriginal by \(delta)s (file may have been re-saved or edited).")
            }
        }
        if let sw = software {
            let lowered = sw.lowercased()
            let editors = ["photoshop", "lightroom", "gimp", "affinity", "pixelmator", "snapseed", "canva", "stable diffusion", "midjourney"]
            if editors.contains(where: lowered.contains) {
                warnings.append("Software tag names an editing or generation tool (\(sw)).")
            }
        }

        // GPS
        if let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any] {
            var rows: [MetadataRow] = []
            if let lat = gps[kCGImagePropertyGPSLatitude as String] as? Double,
               let lon = gps[kCGImagePropertyGPSLongitude as String] as? Double {
                let latRef = (gps[kCGImagePropertyGPSLatitudeRef as String] as? String)?.uppercased() ?? "N"
                let lonRef = (gps[kCGImagePropertyGPSLongitudeRef as String] as? String)?.uppercased() ?? "E"
                let signedLat = latRef == "S" ? -abs(lat) : abs(lat)
                let signedLon = lonRef == "W" ? -abs(lon) : abs(lon)
                claimedLat = signedLat
                claimedLon = signedLon
                rows.append(MetadataRow(key: "Coordinates", value: String(format: "%.6f, %.6f", signedLat, signedLon)))
            }
            if let alt = gps[kCGImagePropertyGPSAltitude as String] as? Double {
                let ref = (gps[kCGImagePropertyGPSAltitudeRef as String] as? Int) == 1 ? -1.0 : 1.0
                rows.append(MetadataRow(key: "Altitude", value: String(format: "%.1f m", alt * ref)))
            }
            if let bearing = gps[kCGImagePropertyGPSImgDirection as String] as? Double {
                let ref = (gps[kCGImagePropertyGPSImgDirectionRef as String] as? String) ?? ""
                rows.append(MetadataRow(key: "Camera heading", value: String(format: "%.1f° %@", bearing, ref).trimmingCharacters(in: .whitespaces)))
            }
            if let stamp = gps[kCGImagePropertyGPSTimeStamp as String] as? String,
               let datestamp = gps[kCGImagePropertyGPSDateStamp as String] as? String {
                rows.append(MetadataRow(key: "GPS UTC", value: "\(datestamp) \(stamp)"))
            }
            if !rows.isEmpty { sections.append(MetadataSection(title: "GPS", rows: rows)) }
        }

        // IPTC
        if let iptc = props[kCGImagePropertyIPTCDictionary as String] as? [String: Any] {
            var rows: [MetadataRow] = []
            for (k, label) in [
                (kCGImagePropertyIPTCCaptionAbstract as String, "Caption"),
                (kCGImagePropertyIPTCByline as String, "Creator"),
                (kCGImagePropertyIPTCCredit as String, "Credit"),
                (kCGImagePropertyIPTCSource as String, "Source"),
                (kCGImagePropertyIPTCDigitalCreationDate as String, "Digital creation"),
                (kCGImagePropertyIPTCKeywords as String, "Keywords")
            ] {
                if let val = stringify(iptc[k]) { rows.append(MetadataRow(key: label, value: val)) }
            }
            if !rows.isEmpty { sections.append(MetadataSection(title: "IPTC", rows: rows)) }
        }

        // MakerNotes / Apple summary
        if let maker = props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any], !maker.isEmpty {
            let rows = maker.keys.sorted().prefix(12).compactMap { key -> MetadataRow? in
                guard let val = stringify(maker[key]) else { return nil }
                return MetadataRow(key: "Apple.\(key)", value: val)
            }
            if !rows.isEmpty { sections.append(MetadataSection(title: "MakerNotes (Apple)", rows: rows)) }
        }

        var metadata = ForensicMetadata(
            sections: sections,
            claimedDate: claimedDate,
            claimedLatitude: claimedLat,
            claimedLongitude: claimedLon,
            software: software,
            warnings: warnings
        )
        metadata.claimedDateZoneKnown = claimedDateZoneKnown
        return metadata
    }

    private static func extractVideoMetadata(from url: URL) async -> ForensicMetadata {
        let asset = AVURLAsset(url: url)
        var rows: [MetadataRow] = []
        var claimedDate: Date?
        var claimedLat: Double?
        var claimedLon: Double?
        var software: String?

        if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds.isFinite {
            rows.append(MetadataRow(key: "Duration", value: String(format: "%.2f s", duration.seconds)))
        }
        if let created = try? await asset.load(.creationDate), let date = try? await created.load(.dateValue) {
            claimedDate = date
            rows.append(MetadataRow(key: "Creation date", value: date.formatted(.iso8601)))
        }
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey?.rawValue, let val = try? await item.load(.stringValue), !val.isEmpty else { continue }
                rows.append(MetadataRow(key: key, value: val))
                if key == AVMetadataKey.commonKeySoftware.rawValue { software = val }
                if key == AVMetadataKey.commonKeyLocation.rawValue, let parsed = parseISO6709(val) {
                    claimedLat = parsed.lat
                    claimedLon = parsed.lon
                }
            }
        }
        let sections = rows.isEmpty ? [] : [MetadataSection(title: "Container metadata", rows: rows)]
        return ForensicMetadata(
            sections: sections,
            claimedDate: claimedDate,
            claimedLatitude: claimedLat,
            claimedLongitude: claimedLon,
            software: software,
            warnings: []
        )
    }

    // MARK: - Error Level Analysis (ELA)

    public struct ForensicImageMap: Sendable {
        public let pngData: Data
        public let width: Int
        public let height: Int
        /// Mean amplified pixel difference (0…255 scale).
        public let meanIntensity: Double
        /// Peak raw pixel channel difference before amplification (0…255).
        public let peakRawDifference: Int

        public init(pngData: Data, width: Int, height: Int, meanIntensity: Double, peakRawDifference: Int) {
            self.pngData = pngData
            self.width = width
            self.height = height
            self.meanIntensity = meanIntensity
            self.peakRawDifference = peakRawDifference
        }
    }

    /// Computes an Error Level Analysis (ELA) difference map by re-compressing the decoded
    /// image to JPEG at `quality`, decoding the result, and amplifying per-pixel RGB deltas.
    public static func errorLevelAnalysis(
        fileAt url: URL,
        quality: Double = 0.90,
        scale: Double = 15.0,
        maxDimension: Int = 1024
    ) throws -> ForensicImageMap {
        guard let original = decodeImage(at: url, maxDimension: maxDimension) else {
            throw AnalysisError.unreadableImage
        }
        let w = original.width
        let h = original.height
        guard w > 0, h > 0 else { throw AnalysisError.unreadableImage }

        // Re-compress to JPEG in memory at `quality`.
        let jpegData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AnalysisError.encodingFailed
        }
        CGImageDestinationAddImage(dest, original, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let reSource = CGImageSourceCreateWithData(jpegData, nil),
              let recompressed = CGImageSourceCreateImageAtIndex(reSource, 0, nil) else {
            throw AnalysisError.encodingFailed
        }

        let bytesA = try renderRGBA(original, width: w, height: h)
        let bytesB = try renderRGBA(recompressed, width: w, height: h)
        var out = [UInt8](repeating: 255, count: w * h * 4)

        var sumAmplified: Double = 0
        var peakRaw = 0
        let count = w * h
        for i in 0..<count {
            let idx = i * 4
            let dr = abs(Int(bytesA[idx]) - Int(bytesB[idx]))
            let dg = abs(Int(bytesA[idx + 1]) - Int(bytesB[idx + 1]))
            let db = abs(Int(bytesA[idx + 2]) - Int(bytesB[idx + 2]))
            let m = max(dr, max(dg, db))
            if m > peakRaw { peakRaw = m }

            let ar = min(255, Int((Double(dr) * scale).rounded()))
            let ag = min(255, Int((Double(dg) * scale).rounded()))
            let ab = min(255, Int((Double(db) * scale).rounded()))
            out[idx] = UInt8(ar)
            out[idx + 1] = UInt8(ag)
            out[idx + 2] = UInt8(ab)
            out[idx + 3] = 255
            sumAmplified += Double(ar + ag + ab) / 3.0
        }

        let png = try encodePNG(rgba: out, width: w, height: h)
        return ForensicImageMap(
            pngData: png,
            width: w,
            height: h,
            meanIntensity: sumAmplified / Double(max(1, count)),
            peakRawDifference: peakRaw
        )
    }

    // MARK: - 2D High-Frequency Noise Residual Map

    /// Computes a 2D high-pass Laplacian noise residual map on luminance using Accelerate/vImage.
    /// Regions with markedly different noise floors (cloning, smoothing, or synthetic infill)
    /// stand out visually for human review.
    public static func noiseResidualMap(
        fileAt url: URL,
        gain: Double = 6.0,
        maxDimension: Int = 1024
    ) throws -> ForensicImageMap {
        guard let image = decodeImage(at: url, maxDimension: maxDimension) else {
            throw AnalysisError.unreadableImage
        }
        let w = image.width
        let h = image.height
        guard w > 2, h > 2 else { throw AnalysisError.unreadableImage }

        let rgba = try renderRGBA(image, width: w, height: h)
        var luma = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let idx = i * 4
            luma[i] = 0.299 * Float(rgba[idx]) + 0.587 * Float(rgba[idx + 1]) + 0.114 * Float(rgba[idx + 2])
        }

        var residual = [Float](repeating: 0, count: w * h)
        var kernel: [Float] = [
            0, -1, 0,
            -1, 4, -1,
            0, -1, 0
        ]

        luma.withUnsafeMutableBufferPointer { srcPtr in
            residual.withUnsafeMutableBufferPointer { dstPtr in
                var srcBuf = vImage_Buffer(
                    data: srcPtr.baseAddress!,
                    height: vImagePixelCount(h),
                    width: vImagePixelCount(w),
                    rowBytes: w * MemoryLayout<Float>.stride
                )
                var dstBuf = vImage_Buffer(
                    data: dstPtr.baseAddress!,
                    height: vImagePixelCount(h),
                    width: vImagePixelCount(w),
                    rowBytes: w * MemoryLayout<Float>.stride
                )
                vImageConvolve_PlanarF(
                    &srcBuf,
                    &dstBuf,
                    nil,
                    0, 0,
                    &kernel,
                    3, 3,
                    0,
                    vImage_Flags(kvImageEdgeExtend)
                )
            }
        }

        var out = [UInt8](repeating: 255, count: w * h * 4)
        var sumMag: Double = 0
        var peakRaw = 0
        for i in 0..<(w * h) {
            let raw = abs(residual[i])
            if Int(raw) > peakRaw { peakRaw = Int(raw) }
            let scaled = min(255.0, Double(raw) * gain)
            sumMag += scaled
            // Clinical amber-to-white tactical ramp over pure black for contrast.
            let v = UInt8(scaled.rounded())
            let idx = i * 4
            out[idx] = v
            out[idx + 1] = UInt8((Double(v) * 0.78).rounded())
            out[idx + 2] = UInt8((Double(v) * 0.35).rounded())
            out[idx + 3] = 255
        }

        let png = try encodePNG(rgba: out, width: w, height: h)
        return ForensicImageMap(
            pngData: png,
            width: w,
            height: h,
            meanIntensity: sumMag / Double(w * h),
            peakRawDifference: peakRaw
        )
    }

    // MARK: - Video Keyframe Extraction

    public struct VideoKeyframe: Identifiable, Hashable, Sendable {
        public let id: Int
        public let timestampSeconds: Double
        public let width: Int
        public let height: Int
        public let jpegData: Data
        public let sha256: String

        public init(id: Int, timestampSeconds: Double, width: Int, height: Int, jpegData: Data, sha256: String) {
            self.id = id
            self.timestampSeconds = timestampSeconds
            self.width = width
            self.height = height
            self.jpegData = jpegData
            self.sha256 = sha256
        }
    }

    /// Extracts up to `maxCount` evenly-spaced frames across a video, returning JPEG bytes and
    /// each frame's exact SHA-256 digest for triage or reverse-image pivoting.
    public static func extractKeyframes(
        from url: URL,
        maxCount: Int = 8,
        maxDimension: Int = 720
    ) async throws -> [VideoKeyframe] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let totalSeconds = duration.seconds
        guard totalSeconds.isFinite, totalSeconds > 0 else {
            throw AnalysisError.unreadableVideo
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        let count = max(1, min(maxCount, Int(ceil(totalSeconds))))
        var frames: [VideoKeyframe] = []
        for i in 0..<count {
            let t: Double = count == 1 ? 0 : (Double(i) / Double(count - 1)) * max(0, totalSeconds - 0.05)
            let cmTime = CMTime(seconds: t, preferredTimescale: 600)
            guard let (cgImage, actualTime) = try? await generator.image(at: cmTime) else { continue }
            let jpeg = try encodeJPEG(cgImage, quality: 0.85)
            frames.append(VideoKeyframe(
                id: i,
                timestampSeconds: actualTime.seconds.isFinite ? actualTime.seconds : t,
                width: cgImage.width,
                height: cgImage.height,
                jpegData: jpeg,
                sha256: Hashing.sha256Hex(of: jpeg)
            ))
        }
        guard !frames.isEmpty else { throw AnalysisError.unreadableVideo }
        return frames
    }

    // MARK: - Helpers

    private static func decodeImage(at url: URL, maxDimension: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ] as CFDictionary)
    }

    private static func renderRGBA(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ok = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: bitmapInfo
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { throw AnalysisError.unreadableImage }
        return bytes
    }

    private static func encodePNG(rgba: [UInt8], width: Int, height: Int) throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: space,
                  bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            throw AnalysisError.encodingFailed
        }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil) else {
            throw AnalysisError.encodingFailed
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { throw AnalysisError.encodingFailed }
        return mutable as Data
    }

    private static func encodeJPEG(_ image: CGImage, quality: Double) throws -> Data {
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AnalysisError.encodingFailed
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw AnalysisError.encodingFailed }
        return mutable as Data
    }

    static func stringify(_ value: Any?) -> String? {
        guard let value else { return nil }
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let arr = value as? [Any] {
            let joined = arr.compactMap { stringify($0) }.joined(separator: ", ")
            return joined.isEmpty ? nil : joined
        }
        if let d = value as? Double {
            if d.truncatingRemainder(dividingBy: 1) == 0, abs(d) < 1e15 { return String(Int(d)) }
            return String(format: "%.4g", d)
        }
        return "\(value)"
    }

    /// An EXIF date as written (read as UTC) and, when its offset is known, the real instant.
    static func parseEXIFDates(_ string: String, offset: String?) -> (wallClock: Date, instant: Date?)? {
        guard let wallClock = parseEXIFDate(string) else { return nil }
        guard let offset, !offset.isEmpty else { return (wallClock, nil) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ssXXXXX"
        let written = string.trimmingCharacters(in: .whitespacesAndNewlines) + offset.trimmingCharacters(in: .whitespaces)
        return (wallClock, formatter.date(from: written))
    }

    static func parseEXIFDate(_ string: String, offset: String? = nil) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let offset, !offset.isEmpty {
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ssXXXXX"
            if let d = formatter.date(from: trimmed + offset) { return d }
        }
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: trimmed)
    }

    static func parseISO6709(_ value: String) -> (lat: Double, lon: Double)? {
        // Format: "+52.5162+013.3777/" or "+52.5162+013.3777+034.2/"
        // A coordinate reference system may follow the numbers ("…CRSWGS_84/").
        let numeric = value.prefix { !$0.isLetter }
        let cleaned = numeric.trimmingCharacters(in: CharacterSet(charactersIn: "/ \t\n"))
        var numbers: [Double] = []
        var current = ""
        for ch in cleaned {
            if (ch == "+" || ch == "-"), !current.isEmpty {
                if let d = Double(current) { numbers.append(d) }
                current = String(ch)
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty, let d = Double(current) { numbers.append(d) }
        guard numbers.count >= 2 else { return nil }
        return (numbers[0], numbers[1])
    }
}
