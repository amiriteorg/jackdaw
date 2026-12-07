import AppIntents
import SwiftUI
import WidgetKit

@main
struct JackdawControls: WidgetBundle {
    var body: some Widget {
        JackdawCaptureControl()
        RecordingLiveActivity()
    }
}

/// Control Center, lock-screen and Action button control that opens the Jackdaw camera.
struct JackdawCaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "org.amirite.jackdaw.capture") {
            ControlWidgetButton(action: JackdawCaptureIntent()) {
                Label("Jackdaw", systemImage: "camera.aperture")
            }
        }
        .displayName("Jackdaw Capture")
        .description("Opens the Jackdaw camera from the lock screen.")
    }
}
