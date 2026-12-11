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
        case notJPEG
        case tooLarge

        public var errorDescription: String? {
            switch self {
            case .notJPEG: "Error level analysis applies to JPEG photos only."
            case .tooLarge: "This photo is too large to analyse at full resolution on this device."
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
        /// The map for display, at most `displayDimension` px on its longer side. Each map
        /// pixel is the strongest response in the block of photo pixels it covers.
        public let pngData: Data
        public let width: Int
        public let height: Int
        /// Mean amplified pixel difference over every analysed pixel (0…255 scale).
        public let meanIntensity: Double
        /// Peak raw pixel channel difference before amplification (0…255).
        public let peakRawDifference: Int
        /// Size of the image the analysis ran on, before the map was reduced for display.
        public var analysedWidth: Int = 0
        public var analysedHeight: Int = 0
        /// EXIF orientation (1…8) to show the map upright; the analysis runs on stored pixels.
        public var orientation: UInt32 = 1

        public init(pngData: Data, width: Int, height: Int, meanIntensity: Double, peakRawDifference: Int) {
            self.pngData = pngData
            self.width = width
            self.height = height
            self.meanIntensity = meanIntensity
            self.peakRawDifference = peakRawDifference
        }
    }

    /// Photos up to this size are analysed pixel for pixel; about 200 MB of working memory.
    public static let maxAnalysisPixels = 24_000_000

    /// Error Level Analysis: re-compresses a JPEG at `quality` and maps how much each pixel
    /// changes. Areas saved a different number of times or at another quality respond
    /// differently. It only means something for JPEG, at the file's own resolution, where the
    /// 8×8 compression grid is intact, so it refuses other formats and never resizes first.
    public static func errorLevelAnalysis(
        fileAt url: URL,
        quality: Double = 0.90,
        scale: Double = 15.0,
        displayDimension: Int = 1024
    ) throws -> ForensicImageMap {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw AnalysisError.unreadableImage
        }
        guard (CGImageSourceGetType(source) as String?) == UTType.jpeg.identifier else { throw AnalysisError.notJPEG }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        let orientation = properties[kCGImagePropertyOrientation as String] as? UInt32 ?? 1
        // The size from the header, before anything is decoded: a huge image is refused
        // without being held in memory first.
        let storedWidth = properties[kCGImagePropertyPixelWidth as String] as? Int ?? 0
        let storedHeight = properties[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        guard storedWidth > 0, storedHeight > 0 else { throw AnalysisError.unreadableImage }
        guard storedWidth.multipliedReportingOverflow(by: storedHeight).partialValue <= maxAnalysisPixels,
              !storedWidth.multipliedReportingOverflow(by: storedHeight).overflow else { throw AnalysisError.tooLarge }
        guard let original = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            throw AnalysisError.unreadableImage
        }
        let w = original.width, h = original.height
        guard w > 0, h > 0 else { throw AnalysisError.unreadableImage }
        guard w * h <= maxAnalysisPixels else { throw AnalysisError.tooLarge }

        // Re-compress to JPEG in memory at `quality`.
        let jpegData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AnalysisError.encodingFailed
        }
        CGImageDestinationAddImage(dest, original, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let reSource = CGImageSourceCreateWithData(jpegData, nil),
              let recompressed = CGImageSourceCreateImageAtIndex(reSource, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              recompressed.width == w, recompressed.height == h else {
            throw AnalysisError.encodingFailed
        }

        var pool = MaxPool(width: w, height: h, maxDimension: displayDimension)
        var sumAmplified: Double = 0
        var peakRaw = 0
        let band = 256
        for top in stride(from: 0, to: h, by: band) {
            let rows = min(band, h - top)
            let a = try renderRows(original, from: top, count: rows)
            let b = try renderRows(recompressed, from: top, count: rows)
            for y in 0..<rows {
                for x in 0..<w {
                    let idx = (y * w + x) * 4
                    let dr = abs(Int(a[idx]) - Int(b[idx]))
                    let dg = abs(Int(a[idx + 1]) - Int(b[idx + 1]))
                    let db = abs(Int(a[idx + 2]) - Int(b[idx + 2]))
                    peakRaw = max(peakRaw, dr, dg, db)
                    let ar = min(255, Int((Double(dr) * scale).rounded()))
                    let ag = min(255, Int((Double(dg) * scale).rounded()))
                    let ab = min(255, Int((Double(db) * scale).rounded()))
                    sumAmplified += Double(ar + ag + ab) / 3.0
                    pool.add(x: x, y: top + y, UInt8(ar), UInt8(ag), UInt8(ab))
                }
            }
        }

        var map = ForensicImageMap(
            pngData: try encodePNG(rgba: pool.rgba, width: pool.width, height: pool.height),
            width: pool.width,
            height: pool.height,
            meanIntensity: sumAmplified / Double(w * h),
            peakRawDifference: peakRaw
        )
        map.analysedWidth = w
        map.analysedHeight = h
        map.orientation = orientation
        return map
    }

    // MARK: - 2D High-Frequency Noise Residual Map

    /// A Laplacian high-pass of luminance: what is left once smooth shading is removed, mostly
    /// sensor noise and fine texture. Regions with a markedly different noise floor (cloning,
    /// smoothing, synthetic infill) stand out for human review. Photos up to
    /// `maxAnalysisPixels` are analysed pixel for pixel; larger ones (48 MP, RAW) at 4096 px.
    public static func noiseResidualMap(
        fileAt url: URL,
        gain: Double = 6.0,
        displayDimension: Int = 1024
    ) throws -> ForensicImageMap {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else {
            throw AnalysisError.unreadableImage
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        let storedWidth = properties[kCGImagePropertyPixelWidth as String] as? Int ?? 0
        let storedHeight = properties[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        let image: CGImage?
        var orientation = properties[kCGImagePropertyOrientation as String] as? UInt32 ?? 1
        if storedWidth > 0, storedHeight > 0, storedWidth * storedHeight <= maxAnalysisPixels {
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        } else {
            // Too large to hold whole: a 4096 px rendering, already upright.
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
            orientation = 1
        }
        guard let image else { throw AnalysisError.unreadableImage }
        let w = image.width, h = image.height
        guard w > 2, h > 2 else { throw AnalysisError.unreadableImage }

        func luma(_ rgba: [UInt8]) -> [Float] {
            var out = [Float](repeating: 0, count: rgba.count / 4)
            for i in out.indices {
                out[i] = 0.299 * Float(rgba[i * 4]) + 0.587 * Float(rgba[i * 4 + 1]) + 0.114 * Float(rgba[i * 4 + 2])
            }
            return out
        }

        var pool = MaxPool(width: w, height: h, maxDimension: displayDimension)
        var sumMag: Double = 0
        var peakRaw = 0
        let band = 256
        for top in stride(from: 0, to: h, by: band) {
            let rows = min(band, h - top)
            // One extra row above and below, where the image has them, for the 3×3 kernel.
            let first = max(0, top - 1), last = min(h, top + rows + 1)
            let l = luma(try renderRows(image, from: first, count: last - first))
            for y in top..<(top + rows) {
                let row = y - first
                let up = (y == 0 ? row : row - 1), down = (y == h - 1 ? row : row + 1)
                for x in 0..<w {
                    let left = x == 0 ? x : x - 1, right = x == w - 1 ? x : x + 1
                    let centre = l[row * w + x]
                    let raw = abs(4 * centre - l[row * w + left] - l[row * w + right] - l[up * w + x] - l[down * w + x])
                    peakRaw = max(peakRaw, Int(raw))
                    let scaled = min(255.0, Double(raw) * gain)
                    sumMag += scaled
                    // Amber-to-white ramp over black for contrast.
                    let v = scaled.rounded()
                    pool.add(x: x, y: y, UInt8(v), UInt8((v * 0.78).rounded()), UInt8((v * 0.35).rounded()))
                }
            }
        }

        var map = ForensicImageMap(
            pngData: try encodePNG(rgba: pool.rgba, width: pool.width, height: pool.height),
            width: pool.width,
            height: pool.height,
            meanIntensity: sumMag / Double(w * h),
            peakRawDifference: peakRaw
        )
        map.analysedWidth = w
        map.analysedHeight = h
        map.orientation = orientation
        return map
    }

    /// Reduces a map for display by keeping the strongest value in each block, so a small
    /// bright patch in a large photo still shows.
    struct MaxPool {
        let factor: Int
        let width: Int
        let height: Int
        var rgba: [UInt8]

        init(width sourceWidth: Int, height sourceHeight: Int, maxDimension: Int) {
            factor = max(1, Int((Double(max(sourceWidth, sourceHeight)) / Double(max(maxDimension, 1))).rounded(.up)))
            width = (sourceWidth + factor - 1) / factor
            height = (sourceHeight + factor - 1) / factor
            rgba = [UInt8](repeating: 0, count: width * height * 4)
            for i in stride(from: 3, to: rgba.count, by: 4) { rgba[i] = 255 }
        }

        mutating func add(x: Int, y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
            let i = ((y / factor) * width + x / factor) * 4
            if r > rgba[i] { rgba[i] = r }
            if g > rgba[i + 1] { rgba[i + 1] = g }
            if b > rgba[i + 2] { rgba[i + 2] = b }
        }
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

    /// RGBA bytes of `count` rows of `image`, starting `top` rows from its top edge.
    private static func renderRows(_ image: CGImage, from top: Int, count: Int) throws -> [UInt8] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * count * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ok = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: count,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: bitmapInfo
            ) else { return false }
            ctx.interpolationQuality = .none
            // Core Graphics counts up from the bottom: place the image so row `top` is at the top.
            ctx.draw(image, in: CGRect(x: 0, y: count - height + top, width: width, height: height))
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
