import AppIntents

/// Launches Jackdaw's camera. From the lock screen, the Action button or Control Center
/// this opens the locked capture extension without unlocking; unlocked, it opens the app.
/// Compiled into the app, the capture extension and the controls extension.
struct JackdawCaptureIntent: CameraCaptureIntent {
    typealias AppContext = JackdawCaptureContext

    static let title: LocalizedStringResource = "Capture with Jackdaw"
    static let description = IntentDescription("Opens the Jackdaw camera, from the lock screen too. Captures are signed at the next unlock.")

    @MainActor
    func perform() async throws -> some IntentResult {
        // In the app (unlocked), CaptureRouter hears this and leaves the dictaphone for the
        // camera this control promises. In the extensions nobody listens.
        NotificationCenter.default.post(name: .jackdawCameraCaptureIntent, object: nil)
        return .result()
    }
}

extension Notification.Name {
    static let jackdawCameraCaptureIntent = Notification.Name("org.amirite.jackdaw.cameraCaptureIntent")
}

struct JackdawCaptureContext: Codable, Sendable {}
