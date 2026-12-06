import AppIntents
import SwiftUI
import WidgetKit

@main
struct JackdawControls: WidgetBundle {
    var body: some Widget {
        JackdawCaptureControl()
    }
}

/// Control Center, lock-screen and Action button control that opens the Jackdaw camera.
struct JackdawCaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.amiriteorg.jackdaw.capture") {
            ControlWidgetButton(action: JackdawCaptureIntent()) {
                Label("Jackdaw", systemImage: "camera.aperture")
            }
        }
        .displayName("Jackdaw Capture")
        .description("Capture evidence, signed at the next unlock.")
    }
}
