import Foundation

/// What the full-screen viewer shows of the library: by kind, folder, star, signature state
/// and a search. Everything is on the device; a signature state is only known once the item
/// has been checked in this session.
public struct GalleryFilter: Hashable, Sendable {
    /// What a check of the file found, as the filter groups it.
    public enum Signature: String, CaseIterable, Hashable, Sendable {
        /// The signature and the file's hash both check out.
        case intact
        /// Altered, changed before signing, or couldn't be checked: worth a look.
        case needsALook
    }

    /// Empty: every kind.
    public var kinds: Set<EvidenceItem.Kind>
    /// Nil: any folder.
    public var folder: String?
    public var starredOnly: Bool
    /// Nil: any state, checked or not.
    public var signature: Signature?
    public var query: String

    public init(kinds: Set<EvidenceItem.Kind> = [], folder: String? = nil, starredOnly: Bool = false,
                signature: Signature? = nil, query: String = "") {
        self.kinds = kinds
        self.folder = folder
        self.starredOnly = starredOnly
        self.signature = signature
        self.query = query
    }

    public var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// How many of the filters are narrowing what shows (the search counts as one).
    public var activeCount: Int {
        (kinds.isEmpty ? 0 : 1) + (folder == nil ? 0 : 1) + (starredOnly ? 1 : 0) + (signature == nil ? 0 : 1)
            + (trimmedQuery.isEmpty ? 0 : 1)
    }

    public var isActive: Bool { activeCount > 0 }

    /// Whether `item` shows. `state` is what a check found (nil: not checked yet); an item not
    /// yet checked doesn't show under a signature filter, since its state isn't known.
    public func matches(_ item: EvidenceItem, state: Signature?) -> Bool {
        if !kinds.isEmpty, !kinds.contains(item.kind) { return false }
        if let folder, item.folder != folder { return false }
        if starredOnly, !item.isStarred { return false }
        if let signature, state != signature { return false }
        return Self.textMatches(item, trimmedQuery)
    }

    /// The library's search: title, notes, transcript, text read from a photo, the hash and
    /// the folder name, ignoring case.
    public static func textMatches(_ item: EvidenceItem, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return [item.caseText, item.sha256, item.folder ?? ""].contains { $0.localizedCaseInsensitiveContains(q) }
    }

    /// The items that show, newest first, keeping `keep` (the item on screen) even when it no
    /// longer matches, so the page shown is always the one the bar acts on.
    public func apply(_ items: [EvidenceItem], states: [UUID: Signature], keep: Set<UUID> = []) -> [EvidenceItem] {
        items.filter { keep.contains($0.id) || matches($0, state: states[$0.id]) }
            .sorted { $0.createdAt > $1.createdAt }
    }
}

/// Moving through a video: frames, the filmstrip under the picture, speeds and markers.
public enum VideoScrub {
    /// The speeds offered, slowest first.
    public static let speeds: [Float] = [0.25, 0.5, 1, 1.5, 2]

    /// "0.25×", "1×", "2×".
    public static func speedLabel(_ rate: Float) -> String {
        rate == 1 ? "1×" : String(format: "%g×", locale: Locale(identifier: "en_US_POSIX"), Double(rate))
    }

    /// The frame showing at `time`, counted from 0. A frame shows from its start until the
    /// next one starts.
    public static func frameIndex(at time: Double, fps: Double) -> Int {
        guard fps > 0, time.isFinite, time > 0 else { return 0 }
        // A hair of slack, so a time that is a frame's exact start in decimal lands on it.
        return Int((time * fps + 1e-6).rounded(.down))
    }

    /// When frame `index` starts.
    public static func time(ofFrame index: Int, fps: Double) -> Double {
        guard fps > 0 else { return 0 }
        return Double(max(0, index)) / fps
    }

    /// The last frame of a video `duration` long.
    public static func lastFrame(duration: Double, fps: Double) -> Int {
        guard fps > 0, duration > 0 else { return 0 }
        return max(0, Int((duration * fps).rounded(.up)) - 1)
    }

    /// The frame `count` frames from the one at `time`, kept inside the video.
    public static func stepped(from time: Double, by count: Int, fps: Double, duration: Double) -> Int {
        let target = frameIndex(at: time, fps: fps) + count
        return min(max(0, target), lastFrame(duration: duration, fps: fps))
    }

    /// The time under a finger at `x` across a strip `width` wide.
    public static func time(atX x: Double, width: Double, duration: Double) -> Double {
        guard width > 0, duration > 0, x.isFinite else { return 0 }
        return min(max(0, x / width), 1) * duration
    }

    /// Where `time` sits across a strip `width` wide.
    public static func x(at time: Double, width: Double, duration: Double) -> Double {
        guard width > 0, duration > 0, time.isFinite else { return 0 }
        return min(max(0, time / duration), 1) * width
    }

    /// How many thumbnails fill a strip `width` wide with frames of `aspect` (width / height)
    /// at `height`: at least one, at most `limit`.
    public static func thumbnailCount(width: Double, height: Double, aspect: Double, limit: Int = 16) -> Int {
        guard width > 0, height > 0, aspect > 0 else { return 1 }
        return min(limit, max(1, Int((width / (height * aspect)).rounded(.up))))
    }

    /// The times to take `count` thumbnails at: the middle of each equal stretch.
    public static func thumbnailTimes(duration: Double, count: Int) -> [Double] {
        guard duration > 0, count > 0 else { return [] }
        let stretch = duration / Double(count)
        return (0..<count).map { (Double($0) + 0.5) * stretch }
    }

    /// The first marker after `time` (with a little slack, so pressing again moves on).
    public static func nextMarker(after time: Double, in markers: [Double]) -> Double? {
        markers.sorted().first { $0 > time + 0.05 }
    }

    /// The last marker before `time`, skipping one just passed (within a second), as a
    /// player's back button does.
    public static func previousMarker(before time: Double, in markers: [Double]) -> Double? {
        markers.sorted().last { $0 < time - 1 }
    }

    /// "01:02.15" (minutes, seconds and the frame), or "1:01:02.15" past an hour.
    public static func timecode(_ time: Double, fps: Double) -> String {
        let t = max(0, time.isFinite ? time : 0)
        let whole = Int(t)
        let frame = fps > 0 ? min(Int(fps.rounded()) - 1, frameIndex(at: t - Double(whole), fps: fps)) : 0
        let base = whole >= 3600
            ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%02d:%02d", whole / 60, whole % 60)
        return base + String(format: ".%02d", max(0, frame))
    }
}

/// Plain facts about how a capture was made, for the viewer's info panel: the capture
/// settings signed into the file and what the file's own metadata says, each labelled with
/// where it came from.
public enum CaptureFacts {
    public enum Source: String, Sendable {
        /// Signed into the file's Content Credentials at capture.
        case signed
        /// Read from the file's own metadata (EXIF, the container); not part of the signature.
        case file
        /// Kept by the app beside the file; not signed.
        case record
    }

    public struct Fact: Hashable, Sendable {
        public var label: String
        public var value: String
        public var source: Source

        public init(_ label: String, _ value: String, _ source: Source) {
            self.label = label
            self.value = value
            self.source = source
        }
    }

    /// What a photo's metadata says, read with ImageIO.
    public struct PhotoMetadata: Hashable, Sendable {
        public var pixelWidth: Int?
        public var pixelHeight: Int?
        public var fNumber: Double?
        public var focalLength35mm: Int?
        public var focalLength: Double?
        public var exposureTime: Double?
        public var iso: Int?
        /// EXIF WhiteBalance: 0 auto, 1 manual.
        public var whiteBalance: Int?
        public var lensModel: String?

        public init(pixelWidth: Int? = nil, pixelHeight: Int? = nil, fNumber: Double? = nil, focalLength35mm: Int? = nil,
                    focalLength: Double? = nil, exposureTime: Double? = nil, iso: Int? = nil, whiteBalance: Int? = nil,
                    lensModel: String? = nil) {
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.fNumber = fNumber
            self.focalLength35mm = focalLength35mm
            self.focalLength = focalLength
            self.exposureTime = exposureTime
            self.iso = iso
            self.whiteBalance = whiteBalance
            self.lensModel = lensModel
        }
    }

    /// "1/120 s", or "0.5 s" and longer in seconds.
    public static func shutter(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        if seconds >= 0.5 { return String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), seconds) }
        return "1/\(Int((1 / seconds).rounded())) s"
    }

    /// "4032 × 3024 · 12.2 MP".
    public static func resolution(width: Int, height: Int) -> String {
        let mp = Double(width * height) / 1_000_000
        return "\(width) × \(height) · " + String(format: "%.1f MP", locale: Locale(identifier: "en_US_POSIX"), mp)
    }

    /// The camera section: lens, focal length, exposure, ISO, white balance and resolution.
    /// Signed values win over the file's own; each fact says where it came from.
    public static func camera(signed: [String: String], photo: PhotoMetadata?) -> [Fact] {
        var facts: [Fact] = []
        if let camera = signed["camera"] {
            let lens = camera.replacingOccurrences(of: " (physical)", with: "")
                .replacingOccurrences(of: " (physical lens of the multi-lens camera)", with: "")
            facts.append(Fact("Lens", lens, .signed))
        } else if let lens = photo?.lensModel {
            facts.append(Fact("Lens", lens, .file))
        }
        if let photo, let mm = photo.focalLength35mm, mm > 0 {
            var value = "\(mm) mm"
            if let f = photo.fNumber, f > 0 { value += String(format: " · ƒ/%.1f", locale: Locale(identifier: "en_US_POSIX"), f) }
            facts.append(Fact("Focal length", value, .file))
        } else if let photo, let focal = photo.focalLength, focal > 0 {
            facts.append(Fact("Focal length", String(format: "%.1f mm", locale: Locale(identifier: "en_US_POSIX"), focal), .file))
        }
        if let s = signed["exposure_duration_s"].flatMap(Double.init).flatMap(shutter) {
            var value = s
            if let bias = signed["exposure_bias_ev"] { value += " · \(bias) EV" }
            facts.append(Fact("Exposure", value, .signed))
        } else if let s = photo?.exposureTime.flatMap(shutter) {
            facts.append(Fact("Exposure", s, .file))
        }
        if let iso = signed["iso"] {
            facts.append(Fact("ISO", iso, .signed))
        } else if let iso = photo?.iso {
            facts.append(Fact("ISO", "\(iso)", .file))
        }
        if let wb = signed["white_balance"] {
            facts.append(Fact("White balance", wb.prefix(1).uppercased() + wb.dropFirst(), .signed))
        } else if let wb = photo?.whiteBalance {
            facts.append(Fact("White balance", wb == 0 ? "Auto" : "Set by hand", .file))
        }
        if let resolution = signed["resolution"] {
            facts.append(Fact("Resolution", resolution, .signed))
        } else if let w = photo?.pixelWidth, let h = photo?.pixelHeight {
            facts.append(Fact("Resolution", resolution(width: w, height: h), .file))
        }
        if let rate = signed["frame_rate"] { facts.append(Fact("Frame rate", rate, .signed)) }
        return facts
    }

    /// Where the capture time came from, in plain words.
    public enum Clock: Equatable, Sendable {
        /// A timestamp authority countersigned the file when it was signed.
        case trustedAtSigning(authority: String?)
        /// A timestamp was added afterwards: the time before it rests on the phone's clock.
        case trustedLater
        /// Only the phone's own clock.
        case phone

        public var label: String {
            switch self {
            case .trustedAtSigning(let authority): "Trusted timestamp" + (authority.map { " (\($0))" } ?? "")
            case .trustedLater: "Phone clock; trusted timestamp added later"
            case .phone: "Phone clock"
            }
        }
    }

    /// "52.516275, 13.377704 · ±8 m".
    public static func coordinates(latitude: Double, longitude: Double, accuracy: Double) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        var text = String(format: "%.6f, %.6f", locale: posix, latitude, longitude)
        if accuracy.isFinite, accuracy >= 0 { text += String(format: " · ±%.0f m", locale: posix, accuracy) }
        return text
    }
}

/// Rotating and cropping a photo into a copy: the maths, kept apart from the drawing.
public enum CropGeometry {
    /// Quarter turns clockwise, 0…3.
    public static func normalisedTurns(_ turns: Int) -> Int { ((turns % 4) + 4) % 4 }

    /// The picture's size after `turns` quarter turns.
    public static func rotatedSize(_ size: CGSize, turns: Int) -> CGSize {
        normalisedTurns(turns) % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// A crop given in 0…1 of the turned picture, as whole pixels inside it; at least one
    /// pixel each way.
    public static func pixelRect(normalised crop: CGRect, in size: CGSize) -> CGRect {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let clamped = crop.standardized.intersection(unit)
        guard !clamped.isNull, size.width >= 1, size.height >= 1 else {
            return CGRect(origin: .zero, size: CGSize(width: max(1, size.width.rounded()), height: max(1, size.height.rounded())))
        }
        let x = (clamped.minX * size.width).rounded(), y = (clamped.minY * size.height).rounded()
        let maxX = (clamped.maxX * size.width).rounded(), maxY = (clamped.maxY * size.height).rounded()
        return CGRect(x: x, y: y, width: max(1, maxX - x), height: max(1, maxY - y))
    }

    /// The largest crop of `aspect` (width / height; nil keeps the whole picture) centred in a
    /// picture of `size`, in 0…1.
    public static func centred(aspect: Double?, in size: CGSize) -> CGRect {
        guard let aspect, aspect > 0, size.width > 0, size.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let picture = size.width / size.height
        if picture > aspect {
            let w = aspect / picture
            return CGRect(x: (1 - w) / 2, y: 0, width: w, height: 1)
        }
        let h = picture / aspect
        return CGRect(x: 0, y: (1 - h) / 2, width: 1, height: h)
    }

    /// Whether the edit changes anything.
    public static func isEdit(turns: Int, crop: CGRect) -> Bool {
        let c = crop.standardized
        let whole = abs(c.minX) < 0.0005 && abs(c.minY) < 0.0005 && abs(c.width - 1) < 0.0005 && abs(c.height - 1) < 0.0005
        return normalisedTurns(turns) != 0 || !whole
    }

    /// The copy's description: "Rotated 90° right; cropped to 3000 × 2000".
    public static func describe(turns: Int, cropPixels: CGSize?) -> String {
        var parts: [String] = []
        switch normalisedTurns(turns) {
        case 1: parts.append("Rotated 90° right")
        case 2: parts.append("Rotated 180°")
        case 3: parts.append("Rotated 90° left")
        default: break
        }
        if let crop = cropPixels { parts.append("cropped to \(Int(crop.width)) × \(Int(crop.height))") }
        guard !parts.isEmpty else { return "Unchanged" }
        let text = parts.joined(separator: "; ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// The viewer's swipe up for the info panel.
public enum ViewerInfoSwipe {
    /// A drag starts it when it is mostly upward.
    public static func starts(dx: Double, dy: Double) -> Bool {
        guard dx.isFinite, dy.isFinite else { return false }
        return dy < 0 && -dy > abs(dx)
    }

    /// Released far enough up, or flicked up.
    public static func opens(dy: Double, velocityY: Double) -> Bool {
        guard dy.isFinite, velocityY.isFinite else { return false }
        return dy < -60 || (velocityY < -500 && dy < -12)
    }
}
