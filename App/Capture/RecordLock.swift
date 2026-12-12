import JackdawKit
import SwiftUI

/// Above the shutter while recording: a hint that a swipe up from the shutter locks the
/// recording, and once locked, the separate Stop control that alone ends it. The shutter, a
/// volume button or the Camera Control can't end a locked recording, so a touch in a
/// pocket or a stray thumb doesn't.
struct RecordLockBar: View {
    let locked: Bool
    /// How far the swipe from the shutter has come, 0…1.
    let progress: Double
    let orientation: DeviceOrientation
    let stop: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if locked {
                Button(action: stop) {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.live).frame(width: 12, height: 12)
                        Text("Stop").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(Theme.primary)
                    .upright(orientation)
                    .padding(.horizontal, 22)
                    .frame(minHeight: 44)
                    .glass(Capsule(), interactive: true)
                    .contentShape(Capsule())
                }
                .accessibilityLabel("Stop recording")
                .accessibilityHint("The recording is locked. This ends it.")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
            } else {
                // The shutter's own VoiceOver action locks; this is for the eye only.
                VStack(spacing: 1) {
                    Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold))
                    Image(systemName: progress >= 1 ? "lock.fill" : "lock.open.fill").font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(progress > 0 ? Theme.primary : Theme.secondary)
                .upright(orientation)
                .frame(width: 36, height: 36)
                .glass(Circle())
                // The hint rides up with the thumb; with Reduce Motion it brightens in place.
                .offset(y: reduceMotion ? 0 : -10 * progress)
                .accessibilityHidden(true)
            }
        }
        .frame(height: 44)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: locked)
    }
}

/// A thin red ring around the screen's edge while recording: red means recording. Not in
/// discreet mode, where nothing may show. Fades in, or with Reduce Motion simply appears.
struct RecordingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        ring
            .opacity(shown ? 1 : 0)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                if reduceMotion { shown = true } else { withAnimation(.easeOut(duration: 0.25)) { shown = true } }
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
