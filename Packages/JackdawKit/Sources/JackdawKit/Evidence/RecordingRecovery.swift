import Foundation

/// Rescues recordings left behind when the app was killed mid-recording (a crash, the
/// system reclaiming memory, the battery dying).
///
/// A WAV writer fills in the RIFF and data chunk sizes only when it closes the file, so an
/// interrupted recording has every sample on disk but a header that claims none. Repairing
/// those two size fields makes the file readable again without touching a single sample.
public enum RecordingRecovery {
    public enum RecoveryError: Error, Equatable {
        case notWAV
        case noDataChunk
    }

    /// Rewrites the RIFF and `data` chunk sizes to match the bytes actually on disk.
    /// Returns the recovered duration in seconds.
    @discardableResult
    public static func repairWAV(at url: URL) throws -> TimeInterval {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard let header = try handle.read(upToCount: 12), header.count == 12,
              header.prefix(4) == Data("RIFF".utf8), header[8..<12] == Data("WAVE".utf8) else {
            throw RecoveryError.notWAV
        }

        // Walk the chunks to find `fmt ` (for the byte rate) and `data`.
        var offset: UInt64 = 12
        var byteRate: UInt32 = 0
        var dataStart: UInt64?
        while offset + 8 <= fileSize {
            try handle.seek(toOffset: offset)
            guard let chunk = try handle.read(upToCount: 8), chunk.count == 8 else { break }
            let id = String(decoding: chunk.prefix(4), as: UTF8.self)
            let size = UInt64(chunk.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian })
            if id == "fmt " {
                if let fmt = try handle.read(upToCount: 16), fmt.count >= 12 {
                    byteRate = fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian }
                }
            } else if id == "data" {
                dataStart = offset + 8
                break
            }
            offset += 8 + size + (size % 2)
            if size == 0 && id != "fmt " { break }
        }
        guard let dataStart else { throw RecoveryError.noDataChunk }

        let dataSize = UInt32(clamping: fileSize - dataStart)
        let riffSize = UInt32(clamping: fileSize - 8)
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: withUnsafeBytes(of: riffSize.littleEndian) { Data($0) })
        try handle.seek(toOffset: dataStart - 4)
        try handle.write(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Data($0) })
        return byteRate > 0 ? Double(dataSize) / Double(byteRate) : 0
    }
}
