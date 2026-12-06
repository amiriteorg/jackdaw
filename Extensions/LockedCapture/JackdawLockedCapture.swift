import ExtensionKit
import LockedCameraCapture
import SwiftUI

/// The camera that runs over the lock screen. It can't reach the app's data or the
/// signing key, so it writes each capture and a sidecar record (with the file's SHA-256)
/// into the session folder; the app imports and signs them at the next unlock.
@main
struct JackdawLockedCapture: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            LockedCaptureView(session: session)
        }
    }
}
