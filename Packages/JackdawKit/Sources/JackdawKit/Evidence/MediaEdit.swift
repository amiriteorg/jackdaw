import AVFoundation
import Foundation

/// Copies of recordings for sharing: a stretch kept, stretches muted, and nothing carried
/// over but the sound itself.
public enum AudioEditor {
    public enum EditError: Error, Equatable, LocalizedError {
        case notPCM, emptyRange
        public var errorDescription: String? {
            switch self {
            case .notPCM: "Only WAV recordings can be edited."
            case .emptyRange: "Choose a stretch inside the recording."
            }
        }
    }

    /// Writes a fresh WAV from `source` holding only its `fmt ` and `data` chunks: no LIST or
    /// other metadata chunks and no Content Credentials. `keep` picks the stretch to copy (nil:
    /// all of it); `mute` stretches, in the source's timeline, become silence. Samples are
    /// streamed, so an hour-long recording isn't loaded at once. Returns the copy's length.
    @discardableResult
    public static func copyWAV(from source: URL, to destination: URL, keep: Range<TimeInterval>? = nil,
                               mute: [Range<TimeInterval>] = []) throws -> TimeInterval {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let fileSize = try input.seekToEnd()
        try input.seek(toOffset: 0)
        guard let header = try input.read(upToCount: 12), header.count == 12,
              header.prefix(4) == Data("RIFF".utf8), header[8..<12] == Data("WAVE".utf8) else { throw EditError.notPCM }

        var fmt: Data?
        var data: (start: UInt64, size: UInt64)?
        var offset: UInt64 = 12
        while offset + 8 <= fileSize, data == nil {
            try input.seek(toOffset: offset)
            guard let chunk = try input.read(upToCount: 8), chunk.count == 8 else { break }
            let id = String(decoding: chunk.prefix(4), as: UTF8.self)
            let size = UInt64(chunk.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian })
            if id == "fmt " { fmt = try input.read(upToCount: Int(size)) }
            if id == "data" { data = (offset + 8, min(size, fileSize - offset - 8)) }
            offset += 8 + size + (size % 2)
        }
        guard let fmt, fmt.count >= 16, let data else { throw EditError.notPCM }
        let format = fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt16.self).littleEndian }
        let sampleRate = Double(fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian })
        let blockAlign = UInt64(fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt16.self).littleEndian })
        let bits = fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 14, as: UInt16.self).littleEndian }
        // 1: integer PCM, 3: float, 0xFFFE: extensible (PCM or float inside).
        guard [1, 3, 0xFFFE].contains(format), blockAlign > 0, sampleRate > 0 else { throw EditError.notPCM }

        let totalFrames = data.size / blockAlign
        func frame(_ t: TimeInterval) -> UInt64 { UInt64(max(0, min(Double(totalFrames), (t * sampleRate).rounded()))) }
        let first = keep.map { frame($0.lowerBound) } ?? 0
        let last = keep.map { frame($0.upperBound) } ?? totalFrames
        guard last > first else { throw EditError.emptyRange }
        let muted = mute.map { frame($0.lowerBound)..<frame($0.upperBound) }.filter { !$0.isEmpty }
        let silence: UInt8 = bits == 8 ? 0x80 : 0  // 8-bit PCM is unsigned, centred on 128

        let byteCount = (last - first) * blockAlign
        func u32(_ v: UInt64) -> Data { withUnsafeBytes(of: UInt32(clamping: v).littleEndian) { Data($0) } }
        var out = Data("RIFF".utf8) + u32(4 + 8 + UInt64(fmt.count) + (UInt64(fmt.count) % 2) + 8 + byteCount)
        out += Data("WAVE".utf8) + Data("fmt ".utf8) + u32(UInt64(fmt.count)) + fmt
        if fmt.count % 2 == 1 { out.append(0) }
        out += Data("data".utf8) + u32(byteCount)

        FileManager.default.createFile(atPath: destination.path, contents: out)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.seekToEnd()
        try input.seek(toOffset: data.start + first * blockAlign)
        let framesPerRead: UInt64 = 1 << 16
        var at = first
        while at < last {
            let count = min(framesPerRead, last - at)
            guard var block = try input.read(upToCount: Int(count * blockAlign)), !block.isEmpty else { break }
            for range in muted where range.lowerBound < at + count && range.upperBound > at {
                let from = Int((max(range.lowerBound, at) - at) * blockAlign)
                let to = Int((min(range.upperBound, at + count) - at) * blockAlign)
                block.replaceSubrange(from..<min(to, block.count), with: repeatElement(silence, count: max(0, min(to, block.count) - from)))
            }
            try output.write(contentsOf: block)
            at += count
        }
        return Double(last - first) / sampleRate
    }
}

/// Copies of video for sharing: a stretch kept, with no metadata from the source.
public enum VideoEditor {
    /// Writes `range` of `source` (nil: all of it) as a new QuickTime movie without
    /// re-encoding, dropping the source's metadata (location, device, Content Credentials).
    /// Returns the copy's length.
    public static func copyMovie(from source: URL, to destination: URL, keep range: Range<TimeInterval>? = nil) async throws -> TimeInterval {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        let start = max(0, range?.lowerBound ?? 0), end = min(duration, range?.upperBound ?? duration)
        guard end > start else { throw AudioEditor.EditError.emptyRange }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.featureUnsupported)
        }
        export.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       end: CMTime(seconds: end, preferredTimescale: 600))
        export.metadata = []
        export.metadataItemFilter = .forSharing()
        try? FileManager.default.removeItem(at: destination)
        try await export.export(to: destination, as: .mov)
        return try await AVURLAsset(url: destination).load(.duration).seconds
    }
}
