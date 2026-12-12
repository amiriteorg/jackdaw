import JackdawKit
import SwiftUI

/// The capture screen's tags for the field tools: the walkthrough step being captured (a
/// menu: next step, back to the walkthrough, stop) and a running noise log (opens the
/// meter). Both go through the library, so its PIN still guards them.
struct FieldToolsTags: View {
    let busy: Bool
    /// Opens the library (through the PIN, when one is set); Pocket tools then opens the
    /// pending tool.
    let openLibrary: () -> Void
    @Environment(AppModel.self) private var model
    private var tools: FieldTools { FieldTools.shared }
    private var meter: NoiseMeter { NoiseMeter.shared }

    var body: some View {
        if meter.isLogging, !meter.dark, let start = meter.logStartedAt {
            Button {
                tools.open([.soundLevel])
                openLibrary()
            } label: {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    HStack(spacing: 5) {
                        Circle().fill(Theme.live).frame(width: 6, height: 6)
                        Text("LOG \(CaptureScreen.clock(context.date.timeIntervalSince(start)))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            // A running clock is never cut short.
                            .fixedSize()
                    }
                    .foregroundStyle(Theme.primary)
                    .padding(.horizontal, 9)
                    .frame(height: HUDTag.height)
                    .glass(Capsule())
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel("Noise log running")
            .accessibilityHint("Opens the sound level meter")
        }
        if let target = tools.captureTarget {
            Menu {
                if let walkthrough = WalkthroughStore.shared.walkthrough(target.walkthrough) {
                    Section(walkthrough.name) {
                        if let next = walkthrough.nextOpenStep(after: target.step, captures: model.captureCounts(walkthrough)) {
                            Button { choose(next, in: walkthrough) } label: {
                                Label("Next: \(next.title)", systemImage: "arrow.right")
                            }
                        }
                        Menu("Choose step") {
                            ForEach(walkthrough.steps) { step in
                                Button { choose(step, in: walkthrough) } label: {
                                    if step.id == target.step { Label(step.title, systemImage: "checkmark") } else { Text(step.title) }
                                }
                            }
                        }
                    }
                }
                Button {
                    tools.captureTarget = nil
                    tools.open([.walkthroughs, .walkthrough(target.walkthrough)])
                    openLibrary()
                } label: { Label("Back to walkthrough", systemImage: "checklist") }
                Button(role: .destructive) { tools.captureTarget = nil } label: {
                    Label("Stop capturing for the walkthrough", systemImage: "xmark")
                }
            } label: {
                HUDTag(target.title, symbol: "checklist", tone: .accent, trailing: "chevron.down")
                    .frame(maxWidth: 150)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel("Capturing for walkthrough step \(target.title), filed in \(target.folder)")
        }
    }

    private func choose(_ step: Walkthrough.Step, in walkthrough: Walkthrough) {
        tools.captureTarget = CaptureTarget(walkthrough: walkthrough.id, step: step.id, folder: walkthrough.folder, title: step.captureTitle)
    }
}
