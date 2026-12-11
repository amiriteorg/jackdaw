import Foundation

/// The recording folder: recordings in progress live there until they are queued for
/// signing, so a recording cut short by a crash survives until the next launch.
public enum ScratchRecovery {
    public static let tempFolderName = "Temp"

    /// Where the recorder keeps the files it makes on the way to a recording (the pre-roll,
    /// the joined result), apart from the recordings themselves.
    public static func tempFolder(in scratch: URL) -> URL {
        scratch.appendingPathComponent(tempFolderName, isDirectory: true)
    }

    /// True for a file the app started as a recording: `<UUID>.<ext>`.
    public static func isRecording(_ url: URL) -> Bool {
        !url.pathExtension.isEmpty && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
    }

    /// Queues for signing, marked as recovered, the recordings in `files` (the recording
    /// folder as the last run left it). Repairs what can be repaired. `device` fills in what
    /// the capture would have said about the phone. Returns the files queued.
    @discardableResult
    public static func recoverInterrupted(_ files: [URL], into inbox: CaptureInbox,
                                          device: (model: String, system: String, app: String)) async -> [URL] {
        let fm = FileManager.default
        var queued: [URL] = []
        for file in files {
            guard isRecording(file) else {
                // A pre-roll or join from a run that died is part of a recording, not one of
                // its own (1.4 left them beside the recording; now they are in the temp folder).
                if ["preroll", "joined"].contains(file.deletingPathExtension().pathExtension) { try? fm.removeItem(at: file) }
                continue
            }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 0 else { try? fm.removeItem(at: file); continue }
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            var settings = ["origin": "recovered after the app stopped during recording"]
            var duration: TimeInterval?
            let kind: EvidenceItem.Kind
            let format: MediaFormat
            switch file.pathExtension.lowercased() {
            case "wav":
                kind = .audio; format = .wav
                if let seconds = try? RecordingRecovery.repairWAV(at: file) {
                    duration = seconds
                    settings["recovery"] = "WAV header sizes rewritten to match the samples on disk; samples untouched"
                }
            case "mov":
                kind = .video; format = .quickTime
                settings["recovery"] = "file kept as written (fragmented movie)"
            case "dng": kind = .photo; format = .dng
            case "jpg": kind = .photo; format = .jpeg
            default: continue
            }
            let context = CaptureContext(capturedAt: created, location: nil, deviceModel: device.model,
                                         systemVersion: device.system, appVersion: device.app,
                                         duration: duration, captureSettings: settings)
            if (try? await inbox.enqueue(file: file, kind: kind, format: format, context: context)) != nil {
                queued.append(file)
            }
        }
        return queued
    }
}
