import ActivityKit
import AppIntents
import Foundation

/// The recording shown in the Dynamic Island and on the Lock Screen while it runs.
/// Compiled into the app and the controls extension (which draws it).
struct RecordingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var startedAt: Date
        var markers: Int
    }
    /// "Audio" or "Video".
    var mode: String
}

extension Notification.Name {
    static let jackdawStopRecording = Notification.Name("org.amirite.jackdaw.stop-recording")
    static let jackdawMarkRecording = Notification.Name("org.amirite.jackdaw.mark-recording")
}

/// Stop from the Dynamic Island or Lock Screen. Runs in the app's process.
struct StopRecordingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Recording"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { NotificationCenter.default.post(name: .jackdawStopRecording, object: nil) }
        return .result()
    }
}

/// Drop a marker from the Dynamic Island. Runs in the app's process.
struct MarkRecordingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { NotificationCenter.default.post(name: .jackdawMarkRecording, object: nil) }
        return .result()
    }
}
