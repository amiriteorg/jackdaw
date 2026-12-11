import Foundation

extension MediaFormat {
    /// The capture format a file's first bytes show, whatever its name says, or nil when they
    /// match none the app records. A name can be wrong (a JPEG saved as `.dng`); the bytes
    /// are what gets signed.
    public static func sniff(fileAt url: URL) -> (kind: EvidenceItem.Kind, format: MediaFormat)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 12) else { return nil }
        return sniff(head)
    }

    /// As `sniff(fileAt:)`, from the first 12 bytes or more.
    public static func sniff(_ head: Data) -> (kind: EvidenceItem.Kind, format: MediaFormat)? {
        let bytes = [UInt8](head.prefix(12))
        guard bytes.count >= 4 else { return nil }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return (.photo, .jpeg) }
        // DNG is a TIFF file: little- or big-endian TIFF header.
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return (.photo, .dng) }
        guard bytes.count >= 12 else { return nil }
        if bytes.starts(with: Array("RIFF".utf8)), Array(bytes[8..<12]) == Array("WAVE".utf8) { return (.audio, .wav) }
        // A QuickTime movie opens with one of these atoms after its 4-byte size.
        let atom = String(decoding: bytes[4..<8], as: UTF8.self)
        if ["ftyp", "moov", "mdat", "wide", "free", "skip"].contains(atom) { return (.video, .quickTime) }
        return nil
    }
}
