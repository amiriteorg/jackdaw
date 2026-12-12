import Speech
import SwiftUI

/// Settings › Dictaphone: the live transcript and stereo, both off until turned on.
struct DictaphoneSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var speechDenied = false

    var body: some View {
        @Bindable var settings = model.settings
        Section {
            Toggle("Live transcript", isOn: $settings.liveTranscript)
                .onChange(of: settings.liveTranscript) { _, on in if on { askForSpeech() } }
            Toggle("Stereo", isOn: $settings.stereoAudio)
        } header: {
            Text("Dictaphone")
        } footer: {
            Text(footer)
        }
        .task { speechDenied = [.denied, .restricted].contains(SFSpeechRecognizer.authorizationStatus()) }
    }

    private var footer: String {
        var parts: [String] = []
        if !LiveTranscriber.onDeviceAvailable() {
            parts.append("On-device transcription isn't available for \(LiveTranscriber.name(of: .current)) on this iPhone, so there is no live transcript; Jackdaw never sends audio to a server.")
        } else if speechDenied, model.settings.liveTranscript {
            parts.append("Speech recognition is off for Jackdaw. Turn it on in Settings › Jackdaw for the live transcript.")
        } else {
            parts.append("Live transcript: what is said appears while recording, recognised on this iPhone only, and is kept with the recording. It never changes the recorded file.")
        }
        parts.append("Stereo: two channels from the built-in microphones where this iPhone has them, with the layout signed into the file; otherwise the recording is mono and says so. Mono suits most voice recordings.")
        return parts.joined(separator: " ")
    }

    private func askForSpeech() {
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else {
            speechDenied = [.denied, .restricted].contains(SFSpeechRecognizer.authorizationStatus())
            return
        }
        // @Sendable: TCC calls back on its own queue; a closure inheriting this view's
        // main-actor isolation traps there.
        SFSpeechRecognizer.requestAuthorization { @Sendable status in
            Task { @MainActor in speechDenied = status == .denied || status == .restricted }
        }
    }
}
