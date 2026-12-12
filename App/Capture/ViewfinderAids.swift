import AVKit
import ImageIO
import JackdawKit
import Observation
import SwiftUI
import Synchronization
import Vision

/// The capture screen's framing and exposure aids: frame guides, false colour, the re-take
/// overlay and the lens-smudge check. All of them are drawn over the viewfinder only; what
/// reaches a capture's signed settings is `captureNotes`, facts about the capture and
/// nothing drawn.
@MainActor @Observable
final class ViewfinderAids {
    // MARK: Frame guides

    @ObservationIgnored private let defaults: UserDefaults
    private var guides: [CaptureMode: FrameGuide] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for mode in [CaptureMode.photo, .video] {
            guides[mode] = FrameGuide(rawValue: defaults.string(forKey: Self.guideKey(mode)) ?? "") ?? FrameGuide.none
        }
    }

    /// Each mode keeps its own guide: a story for video, a square for photos.
    func guide(for mode: CaptureMode) -> FrameGuide { guides[mode] ?? .none }

    func setGuide(_ guide: FrameGuide, for mode: CaptureMode) {
        guides[mode] = guide
        defaults.set(guide.rawValue, forKey: Self.guideKey(mode))
    }

    private static func guideKey(_ mode: CaptureMode) -> String { "frameGuide.\(mode.rawValue)" }

    // MARK: False colour

    /// Asked for from the manual controls; off by default and not kept between launches.
    var falseColour = false

    // MARK: Re-take a view

    struct Retake {
        let itemID: UUID
        /// The matched capture's SHA-256, signed into the new capture.
        let sha256: String
        let photo: CGImage
        /// Its outlines, white on clear, for the edges-only overlay.
        let edges: CGImage?
    }

    private(set) var retake: Retake?
    var retakeOpacity = 0.4
    var edgesOnly = false
    var showPicker = false
    private(set) var loadingRetake = false
    var retakeError: String?

    func startRetake(_ item: EvidenceItem, url: URL) async {
        guard item.kind == .photo, !loadingRetake else { return }
        loadingRetake = true
        defer { loadingRetake = false }
        let loaded = await Task.detached(priority: .userInitiated) { RetakeImage.load(url) }.value
        guard let loaded else {
            retakeError = "Jackdaw couldn't read that photo to show it over the viewfinder."
            return
        }
        retake = Retake(itemID: item.id, sha256: item.sha256, photo: loaded.photo, edges: loaded.edges)
        AccessibilityNotification.Announcement("Earlier photo shown over the viewfinder").post()
    }

    func stopRetake() {
        retake = nil
        edgesOnly = false
    }

    // MARK: Lens smudge

    /// The latest lens check this time the capture screen was in front; nil before one has
    /// run, and always on iOS 18 to 25, which have no check.
    private(set) var smudge: LensSmudge.Measurement?
    private(set) var smudgeHint = false
    /// A frame is wanted from the camera for the check under way.
    private(set) var wantsFrame = false
    @ObservationIgnored private var lastCheck: Date?
    @ObservationIgnored private var lastHint: Date?
    @ObservationIgnored private let detector = LensSmudgeDetector()

    static var lensCheckAvailable: Bool {
        if #available(iOS 26, *) { true } else { false }
    }

    /// Checks the lens now, then at most every `LensSmudge.interval`, until cancelled. Call
    /// while the photo viewfinder is in front (the only mode with an analysis feed).
    func runLensChecks(camera: CameraController) async {
        guard Self.lensCheckAvailable else { return }
        let detector = detector
        camera.setFrameTap { buffer in detector.consume(buffer) }
        while !Task.isCancelled {
            let now = Date()
            if wantsFrame, let lastCheck, now.timeIntervalSince(lastCheck) > 3 {
                // No frame came (the camera paused): give up on this one, try again later.
                detector.disarm()
                wantsFrame = false
            }
            if !wantsFrame, LensSmudge.checkDue(now: now, last: lastCheck) {
                lastCheck = now
                let lens = camera.lenses.first { $0.id == camera.currentLensID }?.name
                wantsFrame = true
                detector.arm { [weak self] score in
                    guard let self, self.wantsFrame else { return }
                    self.wantsFrame = false
                    if let score { self.record(LensSmudge.Measurement(score: score, measuredAt: Date(), lens: lens)) }
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        detector.disarm()
        wantsFrame = false
        camera.setFrameTap(nil)
    }

    private func record(_ measurement: LensSmudge.Measurement) {
        smudge = measurement
        guard LensSmudge.hintDue(measurement, lastHint: lastHint) else { return }
        lastHint = measurement.measuredAt
        smudgeHint = true
        AccessibilityNotification.Announcement(Self.smudgeText).post()
        Task {
            try? await Task.sleep(for: .seconds(4))
            smudgeHint = false
        }
    }

    static let smudgeText = "Lens may be smudged — wipe it"

    /// Away from the capture screen the lens may have been wiped (or not): check again
    /// on return, and sign nothing stale meanwhile.
    func forgetLensCheck() {
        smudge = nil
        smudgeHint = false
        lastCheck = nil
    }

    // MARK: Signed with the capture

    /// Facts for a photo or video's signed settings, taken at the shutter: the latest lens
    /// check and the capture this one was framed to match.
    func captureNotes(for mode: CaptureMode) -> [String: String] {
        guard mode != .audio else { return [:] }
        return ViewfinderNotes.captureSettings(smudge: smudge, retakeOf: retake?.sha256)
    }

    /// Where the frame shows in a viewfinder of `size`: whole, 3:4 for photos and 9:16 for
    /// video, upright, as the loupe and the analysis overlays place it.
    static func picture(mode: CaptureMode, in size: CGSize) -> CGRect {
        mode == .video
            ? FrameAnalysis.shown(frameWidth: 9, frameHeight: 16, in: size.width, size.height)
            : FrameAnalysis.shown(frameWidth: 3, frameHeight: 4, in: size.width, size.height)
    }
}

/// Asks the capture screen to show a photo over the viewfinder, from a photo's details
/// ("Re-take this view"). The capture screen closes the library and takes it from here.
@MainActor @Observable
final class RetakeRouter {
    static let shared = RetakeRouter()
    var requested: UUID?
}

/// Runs Vision's lens-smudge detection on one frame per request, off the camera's queues.
final class LensSmudgeDetector: Sendable {
    typealias Done = @MainActor @Sendable (Float?) -> Void
    private let pending = Mutex<Done?>(nil)

    func arm(_ done: @escaping Done) { pending.withLock { $0 = done } }
    func disarm() { pending.withLock { $0 = nil } }

    /// From the analysis queue: checks this frame if a check is waiting for one.
    func consume(_ buffer: CVPixelBuffer) {
        guard let done = pending.withLock({ waiting -> Done? in
            defer { waiting = nil }
            return waiting
        }) else { return }
        let frame = Frame(buffer: buffer)
        Task.detached(priority: .utility) {
            let score = await Self.score(frame)
            await done(score)
        }
    }

    /// The pixel buffer is only read, and only by Vision.
    private struct Frame: @unchecked Sendable { let buffer: CVPixelBuffer }

    private static func score(_ frame: Frame) async -> Float? {
        if #available(iOS 26, *) {
            return try? await DetectLensSmudgeRequest().perform(on: frame.buffer).confidence
        }
        return nil
    }
}

/// The earlier photo for the re-take overlay, read from the signed original (never
/// written), and its outlines.
enum RetakeImage {
    struct Loaded: @unchecked Sendable {
        let photo: CGImage
        let edges: CGImage?
    }

    nonisolated static func load(_ url: URL) -> Loaded? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { return nil }
        return Loaded(photo: photo, edges: edges(of: photo))
    }

    /// Outlines from a grey copy about 640 px on its long side: enough to line up walls,
    /// doors and furniture, and quick to find.
    nonisolated static func edges(of image: CGImage) -> CGImage? {
        let scale = min(1, 640 / Double(max(image.width, image.height)))
        let w = max(3, Int(Double(image.width) * scale)), h = max(3, Int(Double(image.height) * scale))
        var grey = [UInt8](repeating: 0, count: w * h)
        let drawn = grey.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        let mask = FrameAnalysis.edges(grey: grey, width: w, height: h, threshold: 120)
        guard !mask.isEmpty else { return nil }
        // White where there is an edge, clear elsewhere (premultiplied RGBA).
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<mask.count where mask[i] != 0 {
            pixels[i * 4] = 255; pixels[i * 4 + 1] = 255; pixels[i * 4 + 2] = 255; pixels[i * 4 + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The hardware shutter: the volume buttons, the Camera Control's press and, on iOS 26 where
/// Apple offers it, an AirPods stem click (AirPods Camera Control). All of them arrive as the
/// same capture event. On iOS 26 the system plays a capture sound in the AirPods for a stem
/// click; `silent` (discreet mode) turns that default sound off and plays none in its place.
struct CaptureEventShutter: ViewModifier {
    let enabled: Bool
    let silent: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            // With the default sound disabled, `event.shouldPlaySound` asks the app to play
            // it; in discreet mode it is deliberately left unplayed.
            content.onCameraCaptureEvent(isEnabled: enabled, defaultSoundDisabled: silent) { event in
                if event.phase == .ended { action() }
            }
        } else {
            content.onCameraCaptureEvent(isEnabled: enabled) { event in
                if event.phase == .ended { action() }
            }
        }
    }
}
