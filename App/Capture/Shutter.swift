import JackdawKit
import SwiftUI

/// The shutter, and what the next capture signs ("RAW · 24 mm · location on · timestamp"),
/// like a camera's top display: VoiceOver hears it as the shutter's value, and touching and
/// holding the shutter shows it above the shutter for a moment, without taking anything.
/// Nothing is written over the viewfinder otherwise.
///
/// Reads the camera and location itself, so a pinch redraws the shutter alone, not the whole
/// capture screen.
struct Shutter: View {
    let camera: CameraController
    let location: LocationProvider
    let mode: CaptureMode
    /// A recording or a timer is running: the shutter stops it, and holding it shows nothing.
    let recording: Bool
    var locked = false
    /// Locks the recording under way, for VoiceOver (the eye swipes up from the shutter); nil
    /// when there is nothing to lock.
    var lock: (() -> Void)?
    let action: () -> Void

    @Environment(AppModel.self) private var model
    @State private var pressedAt: Date?
    @State private var holding: Task<Void, Never>?
    @State private var shown: String?

    /// How long a touch is a hold, not a tap.
    static let hold: Duration = .milliseconds(450)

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
        let line = CaptureReadout.line(spec)
        // The line is the shutter's sibling, not an overlay on it: as an overlay it became part
        // of the button's accessibility element and stretched its frame up over the line.
        ZStack(alignment: .bottom) {
            ShutterButton(mode: mode, recording: recording, locked: locked, spoken: recording ? nil : CaptureReadout.spoken(line),
                          pressed: pressed, action: tapped)
                // On the button itself: on the whole view, the action folded the line into the
                // button's element.
                .accessibilityActions {
                    if let lock { Button("Lock recording", action: lock) }
                }
            // Above the shutter, clear of it, over the mode picker for the moment it shows: laid
            // out over a space the shutter's height, so where it is drawn is where it is.
            VStack(spacing: Theme.Space.s) {
                if let shown {
                    Text(shown)
                        .font(Theme.TypeScale.support.monospacedDigit().weight(.medium))
                        .foregroundStyle(Theme.primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 14)
                        .padding(.vertical, Theme.Space.s)
                        .glass(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous), tint: Theme.ground)
                        .frame(width: 320)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(CaptureReadout.spoken(shown))
                        .transition(.pop)
                }
                Color.clear.frame(width: 80, height: 80).accessibilityHidden(true)
            }
            .allowsHitTesting(false)
        }
        // The shutter's own size in the row; the line rises out of it.
        .frame(width: 80, height: 80, alignment: .bottom)
            .onChange(of: line) { _, new in if shown != nil { shown = new } }
            .onChange(of: recording) { _, now in if now { hide() } }
    }

    private func pressed(_ down: Bool) {
        holding?.cancel()
        guard down else {
            // Released: the line stays a moment to be read, then goes.
            guard shown != nil else { return }
            holding = Task {
                try? await Task.sleep(for: .milliseconds(1600))
                if !Task.isCancelled { hide() }
            }
            return
        }
        pressedAt = Date()
        guard !recording else { return }
        holding = Task {
            try? await Task.sleep(for: Self.hold)
            guard !Task.isCancelled, !recording else { return }
            withMotion(.feedback) { shown = CaptureReadout.line(spec) }
            Theme.Haptic.selection.play()
        }
    }

    /// A tap takes the shot; the end of a hold doesn't. VoiceOver's activation has no press,
    /// so it always takes the shot.
    private func tapped() {
        defer { pressedAt = nil }
        if !recording, let pressedAt, Date().timeIntervalSince(pressedAt) >= 0.45 { return }
        hide()
        action()
    }

    private func hide() {
        holding?.cancel()
        guard shown != nil else { return }
        withMotion(.exit) { shown = nil }
    }
}

/// The icon's pale ringed eye: a glass ring, the pale eye, a dark iris ring and the pupil.
/// Video and audio have a red pupil; recording, it becomes the stop square.
struct ShutterButton: View {
    let mode: CaptureMode
    let recording: Bool
    /// The recording is locked: the shutter is its one stop control (the volume buttons and
    /// the Camera Control can't end it).
    var locked = false
    /// What the next capture signs, for VoiceOver; nil while recording.
    var spoken: String?
    var pressed: (Bool) -> Void = { _ in }
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(Theme.eye, lineWidth: 4).frame(width: 80, height: 80)
                    .glass(Circle())
                Circle().fill(Theme.eye).frame(width: 64, height: 64)
                    .overlay(Circle().strokeBorder(Theme.onPale.opacity(0.22), lineWidth: 1.5).padding(13))
                if recording {
                    RoundedRectangle(cornerRadius: Theme.Radius.stop, style: .continuous).fill(Theme.live).frame(width: 28, height: 28)
                } else if mode == .photo {
                    Circle().fill(Theme.onPale).frame(width: 14, height: 14)
                } else {
                    Circle().fill(Theme.live).frame(width: 30, height: 30)
                }
            }
            .motion(.control, value: recording)
            .contentShape(Circle())
        }
        .buttonStyle(ShutterPress(pressed: pressed))
        .accessibilityLabel(recording ? (locked ? "Stop recording" : "Stop") : mode == .photo ? "Take photo" : "Record")
        .accessibilityValue(locked ? "Locked" : spoken ?? "")
        .accessibilityHint(recording ? "" : "Touch and hold to see what it signs")
    }

    private struct ShutterPress: ButtonStyle {
        let pressed: (Bool) -> Void
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .motion(.feedback, value: configuration.isPressed)
                .onChange(of: configuration.isPressed) { _, down in pressed(down) }
        }
    }
}
