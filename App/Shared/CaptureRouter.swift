import AppIntents
import Foundation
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
    /// Set by the capture screen while it records. Intents don't switch modes meanwhile:
    /// switching reconfigures or stops the camera and would cut the recording.
    var isRecording = false

    @ObservationIgnored private var cameraIntentObserver: NSObjectProtocol?
    @ObservationIgnored private var dictaphoneObserver: NSObjectProtocol?

    init() {
        cameraIntentObserver = NotificationCenter.default.addObserver(
            forName: .jackdawCameraCaptureIntent, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                let router = CaptureRouter.shared
                if !router.isRecording, router.mode == .audio { router.mode = .photo }
            }
        }
        dictaphoneObserver = NotificationCenter.default.addObserver(
            forName: .jackdawStartDictaphone, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { CaptureRouter.shared.startDictaphone() }
        }
    }

    /// Dictaphone mode, recording at once; nothing if something is already recording.
    func startDictaphone() {
        guard !isRecording else { return }
        mode = .audio
        startRequested = true
    }
}

struct OpenCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture"
    static let description = IntentDescription("Opens Jackdaw in the chosen mode.")
    static let openAppWhenRun = true

    @Parameter(title: "Mode", default: .photo) var mode: CaptureMode

    @MainActor
    func perform() async throws -> some IntentResult {
        if !CaptureRouter.shared.isRecording { CaptureRouter.shared.mode = mode }
        return .result()
    }
}

struct StartDictaphoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Dictaphone"
    static let description = IntentDescription("Opens Jackdaw and starts recording audio at once.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        CaptureRouter.shared.startDictaphone()
        return .result()
    }
}

struct JackdawShortcuts: AppShortcutsProvider {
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
