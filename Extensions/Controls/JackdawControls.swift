import AppIntents
import SwiftUI
import WidgetKit

@main
struct JackdawControls: WidgetBundle {
    var body: some Widget {
        JackdawCaptureControl()
        JackdawDictaphoneControl()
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

/// One press to a running dictaphone. Opening the app needs the phone unlocked; once
/// started, the recording carries on with the phone locked again.
struct JackdawDictaphoneControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "org.amirite.jackdaw.dictaphone") {
            ControlWidgetButton(action: DictaphoneControlIntent()) {
                Label("Dictaphone", systemImage: "waveform")
            }
        }
        .displayName("Jackdaw Dictaphone")
        .description("Starts recording audio in Jackdaw.")
    }
}
