import JackdawKit
import SwiftUI

/// In the mode picker's place while recording: how to lock the recording (a swipe up from the
/// shutter), and once locked, that it is. Locked, the shutter is the one stop control; the
/// volume buttons and the Camera Control can't end it, so a press in a pocket doesn't. For
/// the eye only: the shutter's own VoiceOver label, value and action carry the same.
struct RecordLockHint: View {
    let locked: Bool
    /// How far the swipe from the shutter has come, 0…1.
    let progress: Double
    let orientation: DeviceOrientation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if locked {
                Chip("Locked", symbol: "lock.fill", mono: false).face
                    .upright(orientation)
                    .transition(.pop)
            } else {
                Chip("Swipe up to lock", symbol: progress >= 1 ? "lock.fill" : "chevron.up",
                     tone: progress > 0 ? .neutral : .quiet, mono: false).face
                    .upright(orientation)
                    // The hint rides up with the thumb; with Reduce Motion it brightens in place.
                    .offset(y: reduceMotion ? 0 : -8 * progress)
                    .transition(.opacity)
            }
        }
        .frame(height: 44)
        .motion(.control, value: locked)
        .accessibilityHidden(true)
    }
}

/// A thin red edge around the screen while recording, when chosen in Settings (off by
/// default: the red clock and the red stop square already say it). Never in discreet mode.
/// Fades in, or with Reduce Motion simply appears.
struct RecordingRing: View {
    @State private var shown = false

    var body: some View {
        ring
            .opacity(shown ? 1 : 0)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                withMotion(.exit) { shown = true }
            }
    }

    /// Follows the display's own corners where the system says what they are (iOS 26);
    /// before, a radius close to that of the iPhones with rounded screens.
    @ViewBuilder private var ring: some View {
        if #available(iOS 26, *) {
            // Padded rather than inset (it isn't insettable): its corners stay concentric.
            ConcentricRectangle().stroke(Theme.live, lineWidth: 3).padding(1.5)
        } else {
            RoundedRectangle(cornerRadius: 44, style: .continuous).inset(by: 1.5).stroke(Theme.live, lineWidth: 3)
        }
    }
}

/// Clears the lock when the recording ends, so the next one starts unlocked.
struct RecordLockReset: ViewModifier {
    let recording: Bool
    @Binding var locked: Bool
    @Binding var progress: Double

    func body(content: Content) -> some View {
        content.onChange(of: recording) { _, now in
            if !now { locked = false; progress = 0 }
        }
    }
}
