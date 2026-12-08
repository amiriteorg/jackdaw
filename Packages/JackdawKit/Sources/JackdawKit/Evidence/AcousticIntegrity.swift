import CryptoKit
import Foundation

/// Computes and verifies 5-second raw PCM SHA-256 chunk digests for WAV recordings.
///
/// Chunk digests let an investigator verify which exact 5-second spans of an audio file
/// match the original capture even if a container header or metadata chunk was re-wrapped,
/// and pinpoint the exact span if samples were tampered with.
public enum AcousticIntegrity {
    public static let defaultChunkSeconds: Double = 5.0
    /// More spans than any real recording has (about 11 days at 5 s); a file that claims more
    /// is crafted, and hashing it would only use up memory.
    static let maxChunks: UInt64 = 200_000

    public enum Verification: Equatable, Sendable {
        case intact(chunks: Int)
        case tampered(mismatchedChunks: [Int], totalChunks: Int)
        case chunkCountChanged(expected: Int, actual: Int)

        public var isIntact: Bool {
            if case .intact = self { return true }
            return false
        }
    }

    /// Streams raw PCM bytes from `url`'s `data` chunk and returns one lowercase hex SHA-256
    /// per `chunkSeconds` span (with any trailing partial span as the final hash).
    public static func chunkHashes(ofWAVAt url: URL, chunkSeconds: Double = defaultChunkSeconds) throws -> [String] {
        guard chunkSeconds > 0, chunkSeconds.isFinite else { return [] }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }

        let fileSize = try input.seekToEnd()
        try input.seek(toOffset: 0)
        guard let header = try input.read(upToCount: 12), header.count == 12,
              header.prefix(4) == Data("RIFF".utf8), header[8..<12] == Data("WAVE".utf8) else {
            throw AudioEditor.EditError.notPCM
        }

        var fmt: Data?
        var dataChunk: (start: UInt64, size: UInt64)?
        var offset: UInt64 = 12
        while offset + 8 <= fileSize, (fmt == nil || dataChunk == nil) {
            try input.seek(toOffset: offset)
            guard let chunkHeader = try input.read(upToCount: 8), chunkHeader.count == 8 else { break }
            let id = String(decoding: chunkHeader.prefix(4), as: UTF8.self)
            let size = UInt64(chunkHeader.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian })
            // The longest fmt chunk (WAVE_FORMAT_EXTENSIBLE) is 40 bytes; read no more.
            if id == "fmt " { fmt = try input.read(upToCount: Int(min(size, 64))) }
            if id == "data" { dataChunk = (offset + 8, min(size, fileSize - offset - 8)) }
            offset += 8 + size + (size % 2)
        }

        guard let fmt, fmt.count >= 16, let dataChunk else {
            throw AudioEditor.EditError.notPCM
        }
        let format = fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt16.self).littleEndian }
        let sampleRate = UInt64(fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian })
        let blockAlign = UInt64(fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt16.self).littleEndian })
        guard [1, 3, 0xFFFE].contains(format), sampleRate >= 1000, blockAlign > 0 else {
            throw AudioEditor.EditError.notPCM
        }
        if format == 0xFFFE {
            // Extensible: the subformat GUID starts with the real format tag.
            guard fmt.count >= 26,
                  [1, 3].contains(fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt16.self).littleEndian })
            else { throw AudioEditor.EditError.notPCM }
        }

        let framesPerChunk = max(UInt64(1), UInt64((Double(sampleRate) * chunkSeconds).rounded()))
        let bytesPerChunk = framesPerChunk * blockAlign
        let alignedDataSize = (dataChunk.size / blockAlign) * blockAlign
        guard alignedDataSize > 0 else { return [] }
        guard alignedDataSize / bytesPerChunk <= maxChunks else { throw AudioEditor.EditError.notPCM }

        try input.seek(toOffset: dataChunk.start)
        var hashes: [String] = []
        var remainingTotal = alignedDataSize
        let readSlice: UInt64 = 1 << 18 // 256 KiB

        while remainingTotal > 0 {
            var remainingInChunk = min(bytesPerChunk, remainingTotal)
            var hasher = SHA256()
            while remainingInChunk > 0 {
                let toRead = Int(min(readSlice, remainingInChunk))
                guard let block = try input.read(upToCount: toRead), !block.isEmpty else {
                    remainingTotal = 0
                    break
                }
                hasher.update(data: block)
                remainingInChunk -= UInt64(block.count)
                remainingTotal -= UInt64(block.count)
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            hashes.append(digest)
        }
        return hashes
    }

    public static func verify(wavAt url: URL, expectedHashes: [String], chunkSeconds: Double = defaultChunkSeconds) throws -> Verification {
        compare(try chunkHashes(ofWAVAt: url, chunkSeconds: chunkSeconds), to: expectedHashes)
    }

    /// Compares hashes already taken with the expected ones.
    public static func compare(_ actual: [String], to expectedHashes: [String]) -> Verification {
        guard actual.count == expectedHashes.count else {
            return .chunkCountChanged(expected: expectedHashes.count, actual: actual.count)
        }
        var mismatches: [Int] = []
        for index in actual.indices where actual[index] != expectedHashes[index] {
            mismatches.append(index)
        }
        return mismatches.isEmpty
            ? .intact(chunks: actual.count)
            : .tampered(mismatchedChunks: mismatches, totalChunks: actual.count)
    }
}
