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
    ///
    /// Media with no record (the extension was ended, or the recording failed, before it
    /// wrote one) is imported too, once untouched for `settle` seconds, marked as having no
    /// capture-time hash. `device` fills in what a record would have said about the phone.
    public static func importAll(from folder: URL, into inbox: CaptureInbox,
                                 device: (model: String, system: String, app: String) = ("unknown", "unknown", "unknown"),
                                 settle: TimeInterval = 30, now: Date = Date()) async -> [Imported] {
        var imported: [Imported] = []
        let records = LockedCaptureRecord.all(in: folder)
        let named = Set(records.map(\.0.fileName))
        for (record, recordURL) in records {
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
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .creationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        for media in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where !named.contains(media.lastPathComponent) {
            guard let (kind, format) = Self.kind(of: media),
                  let values = try? media.resourceValues(forKeys: Set(keys)),
                  (values.fileSize ?? 0) > 0,
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) >= settle else { continue }
            let context = CaptureContext(
                capturedAt: values.creationDate ?? modified,
                location: nil,
                deviceModel: device.model,
                systemVersion: device.system,
                appVersion: device.app,
                captureSettings: [
                    "origin": "lock screen (signed after the next unlock)",
                    "sha256_at_capture_check": "none: the capture ended before its record was written",
                ]
            )
            if (try? await inbox.enqueue(file: media, kind: kind, format: format, context: context)) != nil {
                imported.append(Imported(fileName: media.lastPathComponent, unchangedSinceCapture: false))
            }
        }
        return imported
    }

    private static func kind(of url: URL) -> (EvidenceItem.Kind, MediaFormat)? {
        switch url.pathExtension.lowercased() {
        case "mov": (.video, .quickTime)
        case "jpg": (.photo, .jpeg)
        case "dng": (.photo, .dng)
        case "wav": (.audio, .wav)
        default: nil
        }
    }
}
