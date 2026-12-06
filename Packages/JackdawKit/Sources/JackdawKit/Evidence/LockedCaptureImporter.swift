import Foundation

/// Moves captures made from the lock screen into the signing inbox.
public enum LockedCaptureImporter {
    public struct Imported: Sendable, Equatable {
        public var fileName: String
        /// False when the file's SHA-256 no longer matches the one taken at capture.
        public var unchangedSinceCapture: Bool
    }

    /// Imports every capture in `folder` (a lock-screen session's content folder).
    /// A file whose hash changed since capture is still imported, so nothing is lost,
    /// but its manifest and custody log say so. Records whose file is missing are dropped.
    public static func importAll(from folder: URL, into inbox: CaptureInbox) async -> [Imported] {
        var imported: [Imported] = []
        for (record, recordURL) in LockedCaptureRecord.all(in: folder) {
            let media = folder.appendingPathComponent(record.fileName)
            guard FileManager.default.fileExists(atPath: media.path) else {
                try? FileManager.default.removeItem(at: recordURL)
                continue
            }
            let current = (try? Hashing.sha256Hex(ofFileAt: media)) ?? ""
            let unchanged = current == record.sha256AtCapture
            var settings = record.captureSettings
            settings["origin"] = "lock screen (signed after the next unlock)"
            settings["sha256_at_capture"] = record.sha256AtCapture
            settings["sha256_at_capture_check"] = unchanged ? "matches" : "MISMATCH: changed before signing"
            let context = CaptureContext(
                capturedAt: record.capturedAt,
                location: nil,
                deviceModel: record.deviceModel,
                systemVersion: record.systemVersion,
                appVersion: record.appVersion,
                duration: record.duration,
                captureSettings: settings
            )
            do {
                try await inbox.enqueue(file: media, kind: record.kind, format: record.format, context: context)
                try? FileManager.default.removeItem(at: recordURL)
                imported.append(Imported(fileName: record.fileName, unchangedSinceCapture: unchanged))
            } catch {
                continue  // left in place; the next pass tries again
            }
        }
        return imported
    }
}
