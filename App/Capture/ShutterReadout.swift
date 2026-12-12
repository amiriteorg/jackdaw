import JackdawKit
import SwiftUI

/// One line of text above the shutter, like the top display of a camera: what the next capture
/// will sign ("RAW · 24 mm · location on · timestamp") when the capture screen opens or a
/// setting changes, or briefly what a control just touched does. It fades after two seconds,
/// stays on its one line (it shrinks a little before it would wrap) and never takes a touch.
/// VoiceOver hears it once each time it says something new.
struct ShutterReadout: View {
    let camera: CameraController
    let location: LocationProvider
    let mode: CaptureMode
    /// The control just touched ("manual", or a manual control's id), nil when none.
    var control: String?

    @Environment(AppModel.self) private var model
    @State private var text: String?
    @State private var showingLine = false
    @State private var generation = 0
    @State private var lastAnnounced: String?

    /// Read here rather than by the capture screen, so a pinch redraws this line alone.
    private var spec: CaptureReadout.Spec {
        let settings = model.settings
        let format: String = switch mode {
        case .photo: settings.photoFormat == .raw && camera.rawSupported ? "RAW" : "JPEG"
        case .video: (camera.videoCodecLabel.isEmpty ? "VIDEO" : camera.videoCodecLabel.uppercased()) + " · \(settings.videoFrameRate) fps"
        case .audio: "WAV 24/48"
        }
        let place: CaptureReadout.Location = !settings.recordLocation ? .off
            : !location.allowed ? .notAllowed : location.current == nil ? .searching : .on
        let main = camera.lenses.first { $0.factor == 1 }?.millimetres ?? 0
        return CaptureReadout.Spec(
            format: format,
            millimetres: mode == .audio ? 0 : main * camera.zoom,
            location: place,
            sensors: settings.recordSensors,
            timestamp: settings.timestampAuthority != nil,
            manual: mode == .audio || camera.manual.isEmpty ? nil : ManualPanel.summary(camera)
        )
    }

    var body: some View {
        Text(text ?? " ")
            .font(Theme.mono(.caption2))
            .foregroundStyle(Theme.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            // Large type would push it out of its line and over the controls above; at the
            // largest sizes VoiceOver's announcement carries it.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .opacity(text == nil ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(text == nil)
            .accessibilityLabel(text.map(CaptureReadout.spoken) ?? "")
            .onAppear { show(spec: spec) }
            .onChange(of: spec) { old, new in
                if CaptureReadout.shouldShow(from: old, to: new) {
                    show(spec: new)
                } else if showingLine {
                    // Only the focal length or a dial moved while the line is up: keep it true.
                    text = CaptureReadout.line(new)
                }
            }
            .onChange(of: control) { _, new in
                if let new, let hint = CaptureReadout.hint(forControl: new) { show(text: hint, isLine: false) }
            }
    }

    /// How long the line stays after its announcement: two seconds in all. UI tests can hold
    /// it longer (`-JackdawReadoutHold`, debug builds), since they can't look mid-animation.
    private static let holdMilliseconds: Int = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-JackdawReadoutHold") { return 10_000 }
        #endif
        return 1400
    }()

    private func show(spec: CaptureReadout.Spec) {
        show(text: CaptureReadout.line(spec), isLine: true)
    }

    private func show(text new: String, isLine: Bool) {
        generation += 1
        let mine = generation
        withAnimation(.easeOut(duration: 0.15)) { text = new }
        showingLine = isLine
        Task {
            // A burst of changes (a menu flicked through, a quick run of taps) is announced
            // once, as it ends, and only if it says something new.
            try? await Task.sleep(for: .milliseconds(600))
            if mine == generation, let current = text, current != lastAnnounced {
                lastAnnounced = current
                AccessibilityNotification.Announcement(CaptureReadout.spoken(current)).post()
            }
            try? await Task.sleep(for: .milliseconds(Self.holdMilliseconds))
            guard mine == generation else { return }
            withAnimation(.easeIn(duration: 0.35)) { text = nil }
            showingLine = false
        }
    }
}
