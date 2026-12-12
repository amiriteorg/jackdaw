import SwiftUI

/// What the capture screen does for the field tools, in one modifier so its long body only
/// gains a line: choosing a walkthrough step closes the library onto the camera (out of the
/// dictaphone, which has no camera), and the sound level meter taking or giving back the
/// microphone rebuilds the camera pipeline without or with it.
struct FieldToolsCameraHooks: ViewModifier {
    @Binding var showLibrary: Bool
    let reconfigure: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: FieldTools.shared.captureTarget?.step) { _, step in
                guard step != nil else { return }
                let router = CaptureRouter.shared
                if !router.isRecording, router.mode == .audio { router.mode = .photo }
                showLibrary = false
            }
            // Only video's pipeline has the microphone; the others needn't be rebuilt.
            .onChange(of: MicrophoneBroker.shared.holder == .noiseMeter) { _, _ in
                if CaptureRouter.shared.mode == .video { reconfigure() }
            }
    }
}
