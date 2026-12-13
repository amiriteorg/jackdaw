import Foundation
import Observation

/// Free space on the device, and roughly how much more of the current mode fits in it.
/// The rates are deliberately conservative upper bounds for each recording format.
enum StorageEstimate {
    /// The last free-space answer; never asks the volume on the caller's thread.
    @MainActor static func freeBytes() -> Int64? { FreeSpace.shared.current() }

    /// Bytes per second while recording.
    static func bytesPerSecond(mode: CaptureMode, video: VideoFormat) -> Double {
        switch mode {
        case .video: video.bytesPerSecond
        case .audio: 48_000 * 3                        // 24-bit mono PCM
        case .photo: 0
        }
    }

    static func bytesPerPhoto(raw: Bool) -> Double { raw ? 75_000_000 : 6_000_000 }

    /// `label`, only while space is running low: fewer than 100 photos, ten minutes of video or
    /// an hour of audio. The capture screen shows storage only then.
    @MainActor static func lowLabel(mode: CaptureMode, raw: Bool, video: VideoFormat) -> String? {
        guard let free = freeBytes() else { return nil }
        let usable = Double(max(0, free - 500_000_000))
        let low = mode == .photo
            ? usable / bytesPerPhoto(raw: raw) < 100
            : usable / bytesPerSecond(mode: mode, video: video) < (mode == .video ? 600 : 3600)
        return low ? label(mode: mode, raw: raw, video: video) : nil
    }

    /// "≈ 2h 10m", "≈ 840 photos", or "low" when under a minute or ten photos.
    @MainActor static func label(mode: CaptureMode, raw: Bool, video: VideoFormat) -> String? {
        guard let free = freeBytes() else { return nil }
        let usable = Double(max(0, free - 500_000_000))  // keep 500 MB for the system and signing
        if mode == .photo {
            let count = Int(usable / bytesPerPhoto(raw: raw))
            return count < 10 ? "LOW" : count >= 10_000 ? "≈ 9999+" : "≈ \(count)"
        }
        let seconds = usable / bytesPerSecond(mode: mode, video: video)
        if seconds < 60 { return "LOW" }
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "≈ \(minutes / 60)h \(String(format: "%02d", minutes % 60))m" : "≈ \(minutes)m"
    }
}

/// Free space, asked off the main thread. The capture screen reads it on every redraw; the
/// volume query (`volumeAvailableCapacityForImportantUsage`) can make iOS work out how much
/// cache it could purge and take seconds, and on the main thread it froze the app (seen in a
/// trace: the HUD's storage tag asking it as the mode changed). Reads return the last answer
/// at once; a stale one (over 30 s) is asked again in the background and the tag updates when
/// it arrives.
@MainActor @Observable
final class FreeSpace {
    static let shared = FreeSpace()
    private(set) var bytes: Int64?
    @ObservationIgnored private var askedAt: Date?
    @ObservationIgnored private var asking = false

    func current() -> Int64? {
        if !asking, askedAt.map({ $0.timeIntervalSinceNow < -30 }) ?? true {
            asking = true
            Task.detached(priority: .utility) {
                let values = try? URL(fileURLWithPath: NSHomeDirectory())
                    .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                let answer = values?.volumeAvailableCapacityForImportantUsage
                await MainActor.run {
                    FreeSpace.shared.bytes = answer
                    FreeSpace.shared.askedAt = Date()
                    FreeSpace.shared.asking = false
                }
            }
        }
        return bytes
    }
}
