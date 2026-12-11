import SwiftUI

/// A destructive action that runs only after a continuous press. The fill shows progress;
/// letting go early cancels. Harder to trigger by accident than a dialog, and fast to do
/// on purpose without reading anything. VoiceOver, Voice Control and Switch Control
/// activate it in one step, so there it asks first.
struct HoldToConfirm: View {
    let title: String
    var duration: Double = 2
    /// The destructive button in the confirmation that assistive activation shows.
    var confirmLabel = "Erase"
    let action: () -> Void

    @State private var progress: CGFloat = 0
    @State private var holding = false
    @State private var done = false
    @State private var confirming = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.live.opacity(0.85)).frame(width: proxy.size.width * progress)
                Text(holding ? "Keep holding…" : title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(progress > 0.5 ? .white : Theme.live)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 44)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: duration, maximumDistance: 40) {
            guard !done else { return }
            done = true
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            action()
            withAnimation(.easeOut(duration: 0.3)) { progress = 0 }
            done = false
        } onPressingChanged: { pressing in
            holding = pressing
            if pressing {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.linear(duration: duration)) { progress = 1 }
            } else if !done {
                withAnimation(.easeOut(duration: 0.2)) { progress = 0 }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityHint("Destructive. Asks to confirm, then erases.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { confirming = true }
        .confirmationDialog("\(confirmLabel)?", isPresented: $confirming, titleVisibility: .visible) {
            Button(confirmLabel, role: .destructive) {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                action()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
    }
}
