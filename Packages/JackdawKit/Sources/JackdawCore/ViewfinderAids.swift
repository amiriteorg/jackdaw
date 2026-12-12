import CoreGraphics
import Foundation

/// Outlines for a crop the photographer has in mind (a story, a portrait post, a square, a
/// cinema frame), drawn over the viewfinder only. The capture itself is never cropped.
public enum FrameGuide: String, CaseIterable, Identifiable, Sendable {
    case none, story, portrait, square, scope

    public var id: String { rawValue }

    /// Width over height of the outline, as the finished picture would be held.
    public var aspect: Double? {
        switch self {
        case .none: nil
        case .story: 9.0 / 16
        case .portrait: 4.0 / 5
        case .square: 1
        case .scope: 2.39
        }
    }

    public var label: String {
        switch self {
        case .none: "None"
        case .story: "9:16"
        case .portrait: "4:5"
        case .square: "1:1"
        case .scope: "2.39:1"
        }
    }

    /// The largest outline of this guide's shape centred in `picture` (the frame as it shows
    /// on the portrait screen). Held on its side, the picture's own width runs up the screen,
    /// so the outline turns with it: a 9:16 guide lies across a landscape photo's long side.
    public func rect(in picture: CGRect, landscape: Bool) -> CGRect? {
        guard let aspect, picture.width > 0, picture.height > 0 else { return nil }
        let onScreen = landscape ? 1 / aspect : aspect
        var size = CGSize(width: picture.width, height: picture.width / onScreen)
        if size.height > picture.height { size = CGSize(width: picture.height * onScreen, height: picture.height) }
        return CGRect(x: picture.midX - size.width / 2, y: picture.midY - size.height / 2, width: size.width, height: size.height)
    }
}

/// False colour: brightness bands an exposure is read by, each with its own colour, so a
/// clipped sky or a face at mid grey shows at a glance. Full-range 8-bit luma (0…255), as the
/// histogram and zebras read it.
public enum LumaBand: UInt8, CaseIterable, Sendable {
    /// No band: the picture shows through.
    case other = 0
    /// At black: shadow detail lost (the histogram's clipped shadows, 0…5).
    case clippedShadows
    /// Just above black: barely any detail left.
    case nearShadows
    /// Around 18 % grey, where a meter puts an average scene.
    case midGrey
    /// Just below white: highlights about to clip (where zebras start).
    case nearHighlights
    /// At white: highlight detail lost (the histogram's clipped highlights, 250…255).
    case clippedHighlights

    /// The luma values in the band; nil for `other`.
    public var range: ClosedRange<UInt8>? {
        switch self {
        case .other: nil
        case .clippedShadows: 0...5
        case .nearShadows: 6...18
        // 18 % reflectance encodes to about 118 on the sRGB curve.
        case .midGrey: 108...128
        case .nearHighlights: 236...249
        case .clippedHighlights: 250...255
        }
    }

    public var name: String {
        switch self {
        case .other: "Other"
        case .clippedShadows: "Clipped shadows"
        case .nearShadows: "Near black"
        case .midGrey: "Mid grey"
        case .nearHighlights: "Near white"
        case .clippedHighlights: "Clipped highlights"
        }
    }

    public static func of(_ luma: UInt8) -> LumaBand {
        allCases.first { $0.range?.contains(luma) == true } ?? .other
    }
}

extension FrameAnalysis {
    /// False colour: a `columns` × `rows` grid of the frame holding each cell's `LumaBand`
    /// (its raw value), from the mean of a 3 × 3 lattice of samples in the cell.
    public static func falseColour(luma: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int,
                                   columns: Int, rows: Int) -> [UInt8] {
        guard width > 0, height > 0, columns > 0, rows > 0, rowBytes >= width,
              luma.count >= rowBytes * (height - 1) + width else { return [] }
        var grid = [UInt8](repeating: 0, count: columns * rows)
        let cellW = max(1, width / columns), cellH = max(1, height / rows)
        let samples = 3
        for r in 0..<rows {
            for c in 0..<columns {
                var sum = 0
                for sy in 0..<samples {
                    let y = min(height - 1, r * cellH + (sy * 2 + 1) * cellH / (samples * 2))
                    for sx in 0..<samples {
                        let x = min(width - 1, c * cellW + (sx * 2 + 1) * cellW / (samples * 2))
                        sum += Int(luma[y * rowBytes + x])
                    }
                }
                grid[r * columns + c] = LumaBand.of(UInt8(sum / (samples * samples))).rawValue
            }
        }
        return grid
    }

    /// Edges of a grey image (one byte a pixel, `width` × `height`, tightly packed): 255 where
    /// the Sobel gradient is above `threshold`, 0 elsewhere and along the border. For the
    /// edges-only re-take overlay, which shows outlines without hiding the scene.
    public static func edges(grey: [UInt8], width: Int, height: Int, threshold: Int = 96) -> [UInt8] {
        guard width > 2, height > 2, grey.count >= width * height else { return [] }
        var out = [UInt8](repeating: 0, count: width * height)
        let limit = threshold * threshold
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                func p(_ dx: Int, _ dy: Int) -> Int { Int(grey[(y + dy) * width + x + dx]) }
                let gx = p(1, -1) + 2 * p(1, 0) + p(1, 1) - p(-1, -1) - 2 * p(-1, 0) - p(-1, 1)
                let gy = p(-1, 1) + 2 * p(0, 1) + p(1, 1) - p(-1, -1) - 2 * p(0, -1) - p(1, -1)
                if gx * gx + gy * gy > limit { out[y * width + x] = 255 }
            }
        }
        return out
    }

    /// Where an upright picture of `imageWidth` × `imageHeight` lies over the viewfinder's
    /// `picture` when turned `quarterTurns` × 90° to stay upright as the phone is held: the
    /// frame to draw it in before turning it, centred on the picture. A quarter turn swaps
    /// which side has to fit.
    public static func overlayFrame(imageWidth: Double, imageHeight: Double, quarterTurns: Int, in picture: CGRect) -> CGRect {
        guard imageWidth > 0, imageHeight > 0, picture.width > 0, picture.height > 0 else { return .zero }
        let sideways = quarterTurns % 2 != 0
        let (w, h) = sideways ? (imageHeight, imageWidth) : (imageWidth, imageHeight)
        let scale = min(picture.width / w, picture.height / h)
        let size = CGSize(width: imageWidth * scale, height: imageHeight * scale)
        return CGRect(x: picture.midX - size.width / 2, y: picture.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Quarter turns (clockwise on screen) that keep an upright picture upright on the
    /// portrait screen for a back-camera capture angle: 90 is portrait, 0 and 180 on the side.
    public static func quarterTurns(captureAngle: Double) -> Int {
        let turns = Int(((90 - captureAngle) / 90).rounded())
        return ((turns % 4) + 4) % 4
    }
}

/// Vision's lens-smudge check (iOS 26 and later): when to run it, when to say so, and what
/// is signed with a capture.
public enum LensSmudge {
    /// A score above this says the lens may be smudged. Vision's score runs 0…1, higher for
    /// more smudge; the threshold is a starting point, not calibrated against many lenses.
    public static let threshold: Float = 0.8
    /// The fewest seconds between two checks.
    public static let interval: TimeInterval = 10
    /// The fewest seconds between two hints while the lens stays smudged.
    public static let hintInterval: TimeInterval = 60

    public struct Measurement: Equatable, Sendable {
        public var score: Float
        public var measuredAt: Date
        /// The lens the frame came from ("Wide"), when known.
        public var lens: String?

        public init(score: Float, measuredAt: Date, lens: String? = nil) {
            self.score = score
            self.measuredAt = measuredAt
            self.lens = lens
        }

        public var isSmudged: Bool { score.isFinite && score > LensSmudge.threshold }
    }

    /// A check is due: never run yet, or the interval has passed.
    public static func checkDue(now: Date, last: Date?) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval
    }

    /// Say so now: the lens reads smudged, and no hint was shown within `hintInterval`.
    public static func hintDue(_ measurement: Measurement, lastHint: Date?) -> Bool {
        guard measurement.isSmudged else { return false }
        guard let lastHint else { return true }
        return measurement.measuredAt.timeIntervalSince(lastHint) >= hintInterval
    }
}

/// What the viewfinder aids add to a capture's signed settings. Only facts about the
/// capture: the latest lens check, and the earlier capture it was framed to match. Guides,
/// false colour and the re-take overlay are on the screen only and never in the file.
public enum ViewfinderNotes {
    public static let smudgeScoreKey = "lens_smudge_score"
    public static let smudgeMeasuredKey = "lens_smudge_measured_at"
    public static let smudgeLensKey = "lens_smudge_lens"
    public static let retakeKey = "retake_of_sha256"

    public static func captureSettings(smudge: LensSmudge.Measurement?, retakeOf sha256: String?) -> [String: String] {
        var out: [String: String] = [:]
        if let smudge, smudge.score.isFinite {
            out[smudgeScoreKey] = String(format: "%.2f", min(max(smudge.score, 0), 1))
            out[smudgeMeasuredKey] = smudge.measuredAt.formatted(.iso8601)
            if let lens = smudge.lens, !lens.isEmpty { out[smudgeLensKey] = lens }
        }
        // Only a well-formed hash: the key names a file, so nothing else may stand in for one.
        if let sha256, sha256.count == 64, sha256.allSatisfy(\.isHexDigit) {
            out[retakeKey] = sha256.lowercased()
        }
        return out
    }
}
