import Foundation

/// How video is recorded. The choice trades storage for how much of the signal survives.
enum VideoFormat: String, CaseIterable, Identifiable, Sendable {
    /// 8-bit HEVC: compact, processed.
    case hevc
    /// 10-bit 4:2:2 ProRes 422 HQ: mastering quality, no inter-frame compression.
    case proRes
    /// ProRes RAW: the sensor's Bayer data, demosaiced only when played or graded.
    case proResRaw

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hevc: "HEVC (compact)"
        case .proRes: "ProRes 422 HQ"
        case .proResRaw: "ProRes RAW (sensor data)"
        }
    }

    /// Conservative upper bound of bytes written per second at 4K30.
    var bytesPerSecond: Double {
        switch self {
        case .hevc: 7_000_000          // ≈ 50 Mb/s
        case .proRes: 92_000_000       // ≈ 737 Mb/s
        case .proResRaw: 200_000_000   // ≈ 1.6 Gb/s
        }
    }
}
