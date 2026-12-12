import Foundation

/// A demonstration of what Verify catches: a copy of a capture with one byte changed, written
/// to a temporary folder of its own. The capture itself is only read, never opened for
/// writing, so the signed original can't change.
public enum AlteredCopy {
    public struct Made: Sendable {
        /// The changed copy, inside `folder`.
        public let url: URL
        /// The folder made for it; remove it when done.
        public let folder: URL
        /// Where the byte was changed, and what it was and became.
        public let offset: Int
        public let before: UInt8
        public let after: UInt8
    }

    public enum Failure: Error, Equatable {
        case empty
    }

    /// Copies `source` into a new folder under `parent` and inverts one byte in the middle of
    /// the copy, where the picture or sound is (not the header or the manifest at either end).
    /// The byte is changed in place in the copy, so a long video isn't read into memory.
    public static func make(from source: URL, in parent: URL) throws -> Made {
        let size = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else { throw Failure.empty }
        let folder = parent.appendingPathComponent("verification-altered-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("altered-copy." + (source.pathExtension.isEmpty ? "bin" : source.pathExtension))
        do {
            try FileManager.default.copyItem(at: source, to: url)
            // The copy is ours to change, whatever permissions the original carried.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let offset = size / 2
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            guard let before = try handle.read(upToCount: 1)?.first else { throw Failure.empty }
            let after = ~before
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: Data([after]))
            try handle.synchronize()
            return Made(url: url, folder: folder, offset: offset, before: before, after: after)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}
