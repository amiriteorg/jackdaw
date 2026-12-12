import JackdawKit
import Observation

/// Where the field tools (sound level meter, walkthroughs) open inside Pocket tools.
enum FieldToolsDestination: Hashable {
    case soundLevel
    case walkthroughs
    case walkthrough(UUID)
}

/// A walkthrough step the camera is capturing for: its captures go into the walkthrough's
/// folder, titled with the step.
struct CaptureTarget: Equatable {
    var walkthrough: UUID
    var step: UUID
    var folder: String
    var title: String
}

/// State the field tools share with the capture screen and the library, kept apart from
/// them so their files only need small hooks.
@MainActor @Observable
final class FieldTools {
    static let shared = FieldTools()

    /// The walkthrough step new captures are for, while one is chosen.
    var captureTarget: CaptureTarget?
    /// A path to open in Pocket tools the next time the library shows (from the camera's
    /// walkthrough or noise log tag, or the library's tools menu).
    private(set) var pending: [FieldToolsDestination] = []

    func open(_ path: [FieldToolsDestination]) { pending = path }

    func takePending() -> [FieldToolsDestination] {
        defer { pending = [] }
        return pending
    }

    /// Files a capture under the chosen walkthrough step, if there is one. Called by
    /// `AppModel.captureContext`; the folder replaces the camera's folder for as long as the
    /// step is chosen.
    func apply(to context: inout CaptureContext) {
        guard let target = captureTarget else { return }
        context.folder = target.folder
        context.libraryTitle = target.title
        context.walkthroughStep = target.step
    }

    /// After a wipe: nothing of the walkthroughs or a running log may survive.
    func didWipe() {
        captureTarget = nil
        pending = []
        WalkthroughStore.shared.forget()
        NoiseMeter.shared.discard()
    }
}
