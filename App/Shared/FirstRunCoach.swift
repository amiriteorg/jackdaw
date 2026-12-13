import JackdawKit
import SwiftUI

/// The hands-on first run on the capture screen: a small card of dark glass under the HUD,
/// one plain line per step and a way out at every one. It follows the library and the signing
/// queue on its own, and opens the check as a sheet once the capture is sealed.
struct FirstRunCoach: View {
    /// The camera can take a photo; when it can't, the capture step suggests sound instead.
    let cameraAvailable: Bool
    /// A recording is running: no mode switching under it.
    let busy: Bool

    @Environment(AppModel.self) private var model
    @Environment(CaptureRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var guide = FirstRunGuide.shared

    var body: some View {
        ZStack(alignment: .top) {
            if let step = guide.step, [.ask, .take, .sealing, .sealed].contains(step) {
                card(step)
                    .padding(.horizontal, 16)
                    .padding(.top, 56)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? .linear(duration: 0.15) : .snappy(duration: 0.3), value: guide.step)
        .onChange(of: model.items.map(\.id)) { _, _ in guide.observe(library: model.items, pending: model.pendingCount) }
        .onChange(of: model.pendingCount) { _, pending in guide.observe(library: model.items, pending: pending) }
        .onChange(of: guide.step) { _, step in
            guard let step else { return }
            // The photo is the walkthrough's capture: go to the camera if another mode is up.
            if step == .take, !busy, router.mode != .photo, cameraAvailable { router.mode = .photo }
            let line = FirstRun.line(step, guide.experience, cameraAvailable: cameraAvailable)
            if !line.isEmpty, step != .check { AccessibilityNotification.Announcement(line).post() }
        }
        .sheet(isPresented: Binding(get: { guide.step == .check || guide.step == .altered },
                                    set: { if !$0 { guide.skip() } })) {
            if let capture = guide.capture {
                FirstRunCheckView(item: capture)
            }
        }
    }

    private func card(_ step: FirstRun.Step) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if step == .sealing {
                    ProgressView().controlSize(.small).tint(Theme.primary)
                } else if step == .sealed {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.intact).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(FirstRun.line(step, guide.experience, cameraAvailable: cameraAvailable))
                        .font(Theme.TypeScale.body)
                        .foregroundStyle(Theme.primary)
                    // How the controls work: taught here, once, not written over the viewfinder.
                    if let tip = FirstRun.tip(step, guide.experience, cameraAvailable: cameraAvailable) {
                        Text(tip)
                            .font(Theme.TypeScale.support)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            switch step {
            case .ask:
                HStack(spacing: 10) {
                    Button("New to this") { guide.choose(.new, library: model.items) }
                        .buttonStyle(PillButtonStyle(prominent: false))
                    Button("I know cameras") { guide.choose(.knowsCameras, library: model.items) }
                        .buttonStyle(PillButtonStyle(prominent: false))
                }
                skipButton("Not now")
            case .sealed:
                Button("Check it") { guide.openCheck() }
                    .buttonStyle(PillButtonStyle())
                skipButton("Skip")
            default:
                skipButton("Skip")
            }
        }
        .padding(16)
        .frame(maxWidth: 480)
        .glass(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous), tint: Theme.ground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Walkthrough")
    }

    private func skipButton(_ title: String) -> some View {
        Button(title) { guide.skip() }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityHint("Ends the walkthrough. It's in Settings to start again.")
    }
}

/// The check, on the walkthrough's own capture and then on a copy with one byte changed.
/// The copy is made in a folder of its own in tmp and removed when the sheet closes; the
/// capture in the library is only read.
struct FirstRunCheckView: View {
    let item: EvidenceItem

    @Environment(AppModel.self) private var model
    @State private var guide = FirstRunGuide.shared
    @State private var original: IntegrityVerdict?
    @State private var copy: (verdict: IntegrityVerdict, made: AlteredCopy.Made, sha256: String)?
    @State private var failure: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Card {
                        HStack {
                            Eyebrow(item.kind == .photo ? "Your photo" : "Your recording")
                            Spacer()
                            StateBadge(state: original.map(StateBadge.State.init) ?? .unknown, verifying: original == nil)
                        }
                        HashBars(hex: item.sha256, color: original == .intact ? Theme.intact : Theme.primary)
                        if let original {
                            Text(Self.said(original, expected: .intact, line: FirstRun.line(.check, guide.experience)))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                    }
                    if let copy {
                        Card {
                            HStack {
                                Eyebrow("Copy with one byte changed")
                                Spacer()
                                StateBadge(state: StateBadge.State(copy.verdict))
                            }
                            HashBars(hex: copy.sha256, color: Theme.live)
                            Text(Self.said(copy.verdict, expected: .altered, line: FirstRun.line(.altered, guide.experience)))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                            FactTable(rows: [("Byte", "\(copy.made.offset)"),
                                             ("Changed", String(format: "%02X → %02X", copy.made.before, copy.made.after))],
                                      monoValues: true)
                        }
                        Text("The \(item.kind == .photo ? "photo" : "recording") stays in your library, unchanged. Delete it there if you don't want it.")
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                    if let failure {
                        Text(failure).font(.footnote).foregroundStyle(Theme.attention)
                    }
                }
                .padding(16)
            }
            .safeAreaInset(edge: .bottom) {
                Group {
                    if copy == nil {
                        Button("Change one byte in a copy") { Task { await alter() } }
                            .buttonStyle(PillButtonStyle())
                            .disabled(original == nil || working)
                    } else {
                        Button("Done") { guide.skip() }
                            .buttonStyle(PillButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .background(Theme.ground)
            .navigationTitle("Check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { guide.skip() } } }
            .task { original = await Self.verdict(of: model.mediaURL(for: item), recorded: item.sha256, mimeType: item.mimeType) }
            .onDisappear { if let folder = copy?.made.folder { try? FileManager.default.removeItem(at: folder) } }
        }
        .preferredColorScheme(.dark)
    }

    private func alter() async {
        working = true
        defer { working = false }
        let source = model.mediaURL(for: item)
        let recorded = item.sha256, mime = item.mimeType
        do {
            let made = try await Task.detached(priority: .userInitiated) {
                try AlteredCopy.make(from: source, in: FileManager.default.temporaryDirectory)
            }.value
            let sha = (try? await Task.detached { try Hashing.sha256Hex(ofFileAt: made.url) }.value) ?? ""
            let verdict = await Self.verdict(of: made.url, recorded: recorded, mimeType: mime)
            copy = (verdict, made, sha)
            guide.altered()
        } catch {
            failure = "The copy couldn't be made (\(error.localizedDescription)). Nothing was changed."
        }
    }

    /// The step's line when the check came out as the walkthrough expects; otherwise what it
    /// did find, plainly, never the expected result.
    static func said(_ verdict: IntegrityVerdict, expected: IntegrityVerdict, line: String) -> String {
        if verdict == expected { return line }
        switch verdict {
        case .intact: return "The check found the file intact."
        case .altered: return "The check found the file altered."
        case .unchecked(let reason): return "It couldn't be checked: \(reason)"
        case .changedBeforeSigning: return "The signature holds, but the file changed before it was signed."
        }
    }

    /// The same check the item's details screen makes: the hash recorded at capture against
    /// the file's hash now, and its Content Credentials.
    nonisolated static func verdict(of url: URL, recorded: String, mimeType: String) async -> IntegrityVerdict {
        await Task.detached(priority: .userInitiated) {
            IntegrityVerdict.of(recorded: recorded, current: try? Hashing.sha256Hex(ofFileAt: url),
                                report: try? ProvenanceVerifier.verify(fileAt: url, mimeType: mimeType))
        }.value
    }
}
