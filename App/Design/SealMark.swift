import JackdawKit
import SwiftUI

/// Laid over the library thumbnail when its capture has just been signed: the capture's hash
/// bars draw across it from left to right, then give way to the intact green, which holds a
/// moment and fades back to the plain rim. Under Reduce Motion the bars appear without the
/// sweep. Shows nothing unless `SealFeedback` is marking this very item, so discreet mode
/// (where it marks nothing) stays dark.
struct SealMark: View {
    let item: EvidenceItem?
    var cornerRadius: CGFloat = 6

    @State private var feedback = SealFeedback.shared
    @State private var phase = Phase.idle
    /// How far across the bars have drawn, 0 to 1.
    @State private var sweep: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Phase { case idle, drawing, settled }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        ZStack {
            if phase != .idle, let item {
                shape.fill(Theme.ground.opacity(phase == .drawing ? 0.62 : 0))
                HashBars(hex: item.sha256, height: 14, color: Theme.primary)
                    .padding(.horizontal, 7)
                    .mask(alignment: .leading) {
                        GeometryReader { proxy in
                            Rectangle().frame(width: proxy.size.width * sweep)
                        }
                    }
                    .opacity(phase == .drawing ? 1 : 0)
                shape.strokeBorder(Theme.intact, lineWidth: 2)
                    .opacity(phase == .settled ? 1 : 0)
                Circle().fill(Theme.intact)
                    .frame(width: 8, height: 8)
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .opacity(phase == .settled ? 1 : 0)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: feedback.sealing) { await run() }
    }

    private func run() async {
        guard let seal = feedback.sealing, seal.id == item?.id else {
            phase = .idle
            sweep = 0
            return
        }
        // VoiceOver hears the state in words; the picture is for the eye.
        AccessibilityNotification.Announcement("Signed").post()
        sweep = reduceMotion ? 1 : 0
        phase = .drawing
        if !reduceMotion { withAnimation(.easeOut(duration: 0.45)) { sweep = 1 } }
        try? await Task.sleep(for: .milliseconds(reduceMotion ? 500 : 650))
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? .linear(duration: 0.2) : .snappy(duration: 0.35)) { phase = .settled }
        try? await Task.sleep(for: .seconds(2.2))
        guard !Task.isCancelled else { return }
        withAnimation(.easeIn(duration: 0.5)) { phase = .idle }
        feedback.settled(seal.id)
    }
}
