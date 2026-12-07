import AppIntents
import Foundation

/// The dictaphone control (Control Center, Lock Screen, Action button): opens Jackdaw and
/// starts recording audio at once. Compiled into the app and both extensions; it runs in
/// the app, where CaptureRouter hears the notification and starts the recording.
struct DictaphoneControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Dictaphone"
    static let description = IntentDescription("Opens Jackdaw and starts recording audio at once.")
    static let openAppWhenRun = true
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .jackdawStartDictaphone, object: nil)
        return .result()
    }
}

extension Notification.Name {
    static let jackdawStartDictaphone = Notification.Name("org.amirite.jackdaw.startDictaphone")
}
