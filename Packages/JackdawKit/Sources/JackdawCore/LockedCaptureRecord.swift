import Foundation

/// Sidecar the lock-screen capture extension writes next to each capture.
///
/// The extension can't sign (the signing key is usable only while the device is
/// unlocked), so it records what it knows at the moment of capture, including the
/// file's SHA-256. When the app next runs unlocked it checks that hash before signing,
/// so the custody log can say whether the file changed in between.
public struct LockedCaptureRecord: Codable, Sendable, Hashable {
    public var kind: EvidenceItem.Kind
    public var format: MediaFormat
    /// Name of the media file, in the same folder as this record.
    public var fileName: String
    public var capturedAt: Date
    public var sha256AtCapture: String
    public var duration: TimeInterval?
    public var deviceModel: String
    public var systemVersion: String
    public var appVersion: String
    public var captureSettings: [String: String]

    public init(kind: EvidenceItem.Kind, format: MediaFormat, fileName: String, capturedAt: Date, sha256AtCapture: String,
                duration: TimeInterval?, deviceModel: String, systemVersion: String, appVersion: String,
                captureSettings: [String: String]) {
        self.kind = kind
        self.format = format
        self.fileName = fileName
        self.capturedAt = capturedAt
        self.sha256AtCapture = sha256AtCapture
        self.duration = duration
        self.deviceModel = deviceModel
        self.systemVersion = systemVersion
        self.appVersion = appVersion
        self.captureSettings = captureSettings
    }

    public static let fileExtension = "jackdaw-capture.json"

    public func write(to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let base = (fileName as NSString).deletingPathExtension
        try encoder.encode(self).write(to: folder.appendingPathComponent("\(base).\(Self.fileExtension)"), options: .atomic)
    }

    /// Every record in `folder`, oldest first. Unreadable records are skipped.
    public static func all(in folder: URL) -> [(record: LockedCaptureRecord, recordURL: URL)] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasSuffix("." + fileExtension) }
            .compactMap { url in
                (try? Data(contentsOf: url)).flatMap { try? decoder.decode(LockedCaptureRecord.self, from: $0) }.map { ($0, url) }
            }
            .sorted { $0.record.capturedAt < $1.record.capturedAt }
    }
}
