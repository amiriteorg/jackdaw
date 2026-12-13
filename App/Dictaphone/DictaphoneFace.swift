import JackdawKit
import SwiftUI

/// The dictaphone's face, in the room between the HUD and the capture screen's three tiers,
/// like the photo and video picture. Its running clock is the HUD's recording chip, in the
/// same place as video's, so the face is the input: the waveform, one row of quiet dots at rest
/// (lifting with the level while pre-roll listens) that fills from the right as it records,
/// with the markers on it. Under it one line names the input and opens the markers to name
/// them, and the live transcript, when on, is one line that opens.
struct DictaphoneFace: View {
    let recorder: AudioRecorder
    let markers: [TimeInterval]
    /// Stereo is chosen for the next recording (Settings, or the format tag's menu).
    let stereo: Bool
    /// The marker being named, and the name being typed.
    @State private var naming: Int?
    @State private var draft = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// What is open under the waveform: the markers, or the live transcript in full.
    @State private var showMarkers = false
    @State private var transcriptOpen = false

    var body: some View {
        GeometryReader { proxy in
            face
                // The waveform's place: the same whatever opens under it.
                .padding(.top, proxy.size.height * 0.24)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
    }

    private var face: some View {
        VStack(spacing: Theme.Space.l) {
            ZStack {
                if recorder.isRecording {
                    LiveWaveform(recorder: recorder, markers: markers)
                        .transition(.opacity)
                } else {
                    // The microphone is off unless pre-roll listens: then the dots lift with it.
                    RestingWaveform(capacity: recorder.history.capacity, level: recorder.isPreRolling ? recorder.level : 0)
                        .transition(.opacity)
                }
            }
            .frame(height: 120)
            .padding(.horizontal, Theme.Space.xl)
            VStack(spacing: 6) {
                details
                if recorder.isRecording, let live = recorder.liveTranscriber {
                    LiveTranscriptView(live: live, open: $transcriptOpen)
                        .padding(.horizontal, 24)
                }
            }
            if showMarkers, recorder.isRecording, !markers.isEmpty { markerList }
        }
        .motion(.media, value: recorder.isRecording)
        .motion(.panel, value: showMarkers)
        .motion(.panel, value: transcriptOpen)
        // One thing open at a time; nothing stays open into the next recording.
        .onChange(of: showMarkers) { _, open in if open { transcriptOpen = false } }
        .onChange(of: transcriptOpen) { _, open in if open { showMarkers = false } }
        .onChange(of: recorder.isRecording) { _, _ in
            showMarkers = false
            transcriptOpen = false
        }
        .alert(naming.map { "Name marker \($0 + 1)" } ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $draft)
            Button("Save") {
                if let naming { recorder.nameMarker(naming, draft) }
                naming = nil
            }
            Button("Cancel", role: .cancel) { naming = nil }
        } message: {
            Text("The time is signed into the recording; the name is a note kept with it, not signed.")
        }
    }

    // MARK: - The one line

    /// One quiet line: what the recorder is doing. While recording, with markers, it is also
    /// the button that shows them.
    @ViewBuilder private var details: some View {
        if recorder.isRecording, !markers.isEmpty, !recorder.isInterrupted {
            Button { showMarkers.toggle() } label: {
                HStack(spacing: 6) {
                    statusLine
                    Text("·").accessibilityHidden(true)
                    Text(markerCount).monospacedDigit()
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(showMarkers ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 24)
            .accessibilityLabel("\(statusText), \(markerCount)")
            .accessibilityValue(showMarkers ? "Shown" : "Hidden")
            .accessibilityHint(showMarkers ? "Hides the markers" : "Shows the markers, to name them")
            .accessibilityIdentifier("dictaphone.markers")
        } else {
            statusLine
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
                .frame(minHeight: 44)
        }
    }

    private var statusLine: some View {
        Text(statusText)
            .foregroundStyle(warning ? AnyShapeStyle(Theme.attention) : AnyShapeStyle(Theme.secondary))
            // Two lines at most at ordinary sizes; at the accessibility sizes it wraps rather than
            // being cut (there is room under the waveform).
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 5 : 2)
    }

    private var warning: Bool { recorder.isInterrupted || (recorder.isRecording && recorder.stereoUnavailable) }

    private var markerCount: String { markers.count == 1 ? "1 marker" : "\(markers.count) markers" }

    private var statusText: String {
        if recorder.isInterrupted { return "Paused by a call. Recording resumes when it ends." }
        if recorder.isRecording {
            let input = recorder.inputName.isEmpty ? "Recording" : recorder.inputName
            if recorder.stereoUnavailable { return "\(input) · stereo isn't available on this input, recording mono" }
            return recorder.channels == 2 ? "\(input) · stereo" : input
        }
        if recorder.isPreRolling { return "Pre-roll on · the last 10 s are kept in memory and start the recording" }
        return stereo ? "Keeps recording when the phone locks · stereo where the microphones allow" : "Keeps recording when the phone locks"
    }

    // MARK: - Markers

    /// The markers as rows, shown on request: tap one to name it. Afterwards they are named
    /// in the library, where the recording is.
    private var markerList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(markers.enumerated()), id: \.offset) { index, time in
                        markerRow(index, time).id(index)
                        if index < markers.count - 1 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                    }
                }
            }
            .frame(maxHeight: 176)
            .scrollBounceBehavior(.basedOnSize)
            .onAppear { proxy.scrollTo(markers.count - 1, anchor: .bottom) }
            .onChange(of: markers.count) { _, count in
                withMotion(.panel) { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
        }
        .padding(.horizontal, 24)
        .transition(.opacity)
    }

    private func markerRow(_ index: Int, _ time: TimeInterval) -> some View {
        let name = recorder.markerNames[index]
        return Button {
            draft = name ?? ""
            naming = index
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "flag.fill").font(.caption).foregroundStyle(Theme.attention)
                Text(CaptureScreen.clock(time)).font(Theme.mono(.footnote)).foregroundStyle(Theme.secondary)
                Text(name ?? "Add a name")
                    .font(.footnote)
                    .foregroundStyle(name == nil ? Theme.tertiary : Theme.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "pencil").font(.caption).foregroundStyle(Theme.tertiary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Marker \(index + 1) at \(CaptureScreen.spoken(time))" + (name.map { ", \($0)" } ?? ""))
        .accessibilityHint("Names this marker")
    }
}

/// The waveform at rest: one row of quiet dots where the bars will be, the same pitch and
/// width. While pre-roll listens the middle of the row lifts with the level; with the
/// microphone off nothing moves.
private struct RestingWaveform: View {
    let capacity: Int
    let level: Float

    var body: some View {
        Canvas { context, size in
            let count = max(capacity, 1)
            let bar = size.width / CGFloat(count)
            let mid = size.height / 2
            for i in 0..<count {
                let u = (CGFloat(i) + 0.5) / CGFloat(count)
                // Gathered in the middle, as a voice is.
                let envelope = exp(-pow((u - 0.5) / 0.18, 2))
                let h = max(LiveWaveform.rest, CGFloat(level) * size.height * 0.6 * envelope)
                context.fill(Path(roundedRect: CGRect(x: CGFloat(i) * bar, y: mid - h / 2, width: max(1, bar * 0.6), height: h),
                                  cornerRadius: 1),
                             with: .color(level > 0.02 ? Theme.secondary : LiveWaveform.restColour))
            }
        }
        .motion(.feedback, value: level)
        .accessibilityHidden(true)
    }
}

/// The last few seconds of the input as a scrolling waveform, newest at the right, with the
/// markers dropped in that time. Levels near clipping turn amber, then red, as the level bar
/// did. With Reduce Motion it steps once a second instead of scrolling.
struct LiveWaveform: View {
    let recorder: AudioRecorder
    let markers: [TimeInterval]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stepped: (history: LevelHistory, now: TimeInterval)?

    static func color(for level: Float) -> Color {
        level > 0.92 ? Theme.live : level > 0.75 ? Theme.attention : Theme.primary
    }
    /// A bar's height at silence, and the colour of the bars not yet recorded: a row of dots.
    static let rest: CGFloat = 2
    static let restColour = Theme.tertiary.opacity(0.45)

    var body: some View {
        let frame = reduceMotion ? (stepped ?? (recorder.history, recorder.currentTime)) : (recorder.history, recorder.currentTime)
        Canvas { context, size in
            let history = frame.0
            let bar = size.width / CGFloat(history.capacity)
            let mid = size.height / 2
            let offset = history.capacity - history.levels.count
            // Not recorded yet: the resting dots, so the row is whole from the start.
            for i in 0..<max(offset, 0) {
                context.fill(Path(roundedRect: CGRect(x: CGFloat(i) * bar, y: mid - Self.rest / 2, width: max(1, bar * 0.6), height: Self.rest),
                                  cornerRadius: 1),
                             with: .color(Self.restColour))
            }
            for (i, level) in history.levels.enumerated() {
                let h = max(Self.rest, CGFloat(level) * size.height)
                let x = CGFloat(offset + i) * bar
                context.fill(Path(roundedRect: CGRect(x: x, y: mid - h / 2, width: max(1, bar * 0.6), height: h), cornerRadius: 1),
                             with: .color(Self.color(for: level)))
            }
            for marker in markers {
                guard let position = history.position(of: marker, now: frame.1) else { continue }
                let x = CGFloat(position) * size.width
                context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(Theme.attention))
            }
        }
        .task(id: reduceMotion) {
            guard reduceMotion else { stepped = nil; return }
            while !Task.isCancelled {
                stepped = (recorder.history, recorder.currentTime)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Input level")
        .accessibilityValue(recorder.level > 0.92 ? "Near clipping" : recorder.level > 0.75 ? "High" : recorder.level > 0.05 ? "Normal" : "Quiet")
    }
}

/// What has been said so far, the newest words last; words still being recognised are dimmer.
/// One quiet line that opens to a few lines with a tap.
private struct LiveTranscriptView: View {
    let live: LiveTranscriber
    @Binding var open: Bool

    var body: some View {
        switch live.state {
        case .starting:
            EmptyView()
        case .unavailable(let reason):
            Label(reason, systemImage: "text.badge.xmark")
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
        case .listening:
            Button { open.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Group {
                        if live.text.isEmpty {
                            Text("Listening · transcribed on this iPhone").foregroundStyle(Theme.tertiary)
                        } else {
                            Text(attributed)
                        }
                    }
                    .font(.subheadline)
                    .lineLimit(open ? 6 : 1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: open ? .leading : .center)
                    if !live.text.isEmpty {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.tertiary)
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(live.text.isEmpty)
            .accessibilityLabel("Live transcript")
            .accessibilityValue(live.text.isEmpty ? "Listening" : String(live.text.suffix(240)))
            .accessibilityHint(live.text.isEmpty ? "" : open ? "Shows one line" : "Shows more")
        }
    }

    private var attributed: AttributedString {
        var settled = AttributedString(String(live.settledText.suffix(240)))
        // Quieter while it is one line; Frost once opened to be read.
        settled.foregroundColor = open ? Theme.primary : Theme.secondary
        var pending = AttributedString((live.settledText.isEmpty ? "" : " ") + live.pendingText)
        pending.foregroundColor = open ? Theme.secondary : Theme.tertiary
        return settled + pending
    }
}
