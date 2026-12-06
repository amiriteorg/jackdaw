import AppIntents

/// Launches Jackdaw's camera. From the lock screen, the Action button or Control Center
/// this opens the locked capture extension without unlocking; unlocked, it opens the app.
/// Compiled into the app, the capture extension and the controls extension.
struct JackdawCaptureIntent: CameraCaptureIntent {
    typealias AppContext = JackdawCaptureContext

    static let title: LocalizedStringResource = "Capture with Jackdaw"
    static let description = IntentDescription("Opens the Jackdaw camera, from the lock screen too. Captures are signed at the next unlock.")

    @MainActor
    func perform() async throws -> some IntentResult { .result() }
}

struct JackdawCaptureContext: Codable, Sendable {}
