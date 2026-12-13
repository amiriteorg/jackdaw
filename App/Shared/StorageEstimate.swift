import Foundation

/// Free space on the device, and roughly how much more of the current mode fits in it.
/// The rates are deliberately conservative upper bounds for each recording format.
enum StorageEstimate {
    /// The capture screen asks on every redraw; the volume is asked at most every 10 s.
    @MainActor private static var cached: (at: Date, bytes: Int64?)?

    @MainActor static func freeBytes() -> Int64? {
        if let cached, cached.at.timeIntervalSinceNow > -10 { return cached.bytes }
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let bytes = values?.volumeAvailableCapacityForImportantUsage
        cached = (Date(), bytes)
        return bytes
    }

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
