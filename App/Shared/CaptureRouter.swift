import AppIntents
import Observation

enum CaptureMode: String, CaseIterable, Identifiable, AppEnum {
    case photo, video, audio
    var id: String { rawValue }

    var label: String {
        switch self {
        case .photo: "PHOTO"
        case .video: "VIDEO"
        case .audio: "AUDIO"
        }
    }

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Capture Mode"
    static let caseDisplayRepresentations: [CaptureMode: DisplayRepresentation] = [
        .photo: "Photo", .video: "Video", .audio: "Dictaphone"
    ]
}

/// Lets Siri, Shortcuts and the Action button open the app straight into a mode,
/// optionally starting a recording.
@MainActor @Observable
final class CaptureRouter {
    static let shared = CaptureRouter()
    var mode: CaptureMode = .photo
    /// Set by an intent that asks to start recording; the capture screen consumes it.
    var startRequested = false
    /// A file another app sent with "Open in…", waiting to be verified.
    var verifyURL: URL?
}

struct OpenCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Evidence"
    static let description = IntentDescription("Opens Moriarty in the chosen mode.")
    static let openAppWhenRun = true

    @Parameter(title: "Mode", default: .photo) var mode: CaptureMode

    @MainActor
    func perform() async throws -> some IntentResult {
        CaptureRouter.shared.mode = mode
        return .result()
    }
}

struct StartDictaphoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Dictaphone"
    static let description = IntentDescription("Opens Moriarty and starts recording audio at once.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        CaptureRouter.shared.mode = .audio
        CaptureRouter.shared.startRequested = true
        return .result()
    }
}

struct MoriartyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictaphoneIntent(),
            phrases: ["Start recording with \(.applicationName)", "\(.applicationName) dictaphone"],
            shortTitle: "Dictaphone",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: OpenCaptureIntent(),
            phrases: ["Capture with \(.applicationName)", "Open \(.applicationName) in \(\.$mode)"],
            shortTitle: "Capture",
            systemImageName: "camera.aperture"
        )
    }
}
