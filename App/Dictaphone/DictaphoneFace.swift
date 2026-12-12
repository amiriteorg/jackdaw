import JackdawKit
import SwiftUI

/// The dictaphone's face: the glass orb, the big clock, a scrolling waveform with the markers
/// on it while recording, the live transcript when it is on, and the markers as a list that
/// can be named with a tap.
struct DictaphoneFace: View {
    let recorder: AudioRecorder
    let markers: [TimeInterval]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The marker being named, and the name being typed.
    @State private var naming: Int?
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 8)
            // The waves run the width of the screen; the glass sits in the middle. Smaller
            // while recording, to leave room for the waveform and what is said.
            VoiceOrb(level: recorder.level, active: recorder.isRecording)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 90, maxHeight: recorder.isRecording ? 150 : 260)
                .layoutPriority(-1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: recorder.isRecording)
            clock
            if recorder.isRecording {
                LiveWaveform(recorder: recorder, markers: markers)
                    .frame(height: 64)
                    .padding(.horizontal, 20)
            } else {
                levelBar
            }
            status
            if let live = recorder.liveTranscriber { LiveTranscriptView(live: live).padding(.horizontal, 24) }
            if !markers.isEmpty { markerList }
            Spacer(minLength: 8)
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

    @ViewBuilder private var clock: some View {
        if let start = recorder.startedAt {
            TimelineView(.periodic(from: start, by: 1)) { context in
                Theme.clockText(CaptureScreen.clock(context.date.timeIntervalSince(start)), size: 56)
                    .foregroundStyle(Theme.primary)
                    .accessibilityLabel("Recorded")
                    .accessibilityValue(CaptureScreen.spoken(context.date.timeIntervalSince(start)))
            }
        } else {
            Theme.clockText("00:00", size: 56)
                .foregroundStyle(Theme.tertiary)
        }
    }

    private var levelBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.08))
                Rectangle().fill(LiveWaveform.color(for: recorder.level))
                    .frame(width: proxy.size.width * CGFloat(recorder.level))
                    .animation(.linear(duration: 0.05), value: recorder.level)
            }
        }
        .frame(height: 3)
        .padding(.horizontal, 70)
        .accessibilityHidden(true)
    }

    private var status: some View {
        Text(statusText)
            .font(.footnote)
            .foregroundStyle(recorder.isInterrupted || recorder.stereoUnavailable ? AnyShapeStyle(Theme.attention) : AnyShapeStyle(.secondary))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 40)
    }

    private var statusText: String {
        if recorder.isInterrupted { return "Paused by a call. Recording resumes when it ends." }
        if recorder.isRecording {
            let input = recorder.inputName.isEmpty ? "Recording" : recorder.inputName
            if recorder.stereoUnavailable { return "\(input) · stereo isn't available on this input, recording mono" }
            return recorder.channels == 2 ? "\(input) · stereo" : input
        }
        if recorder.isPreRolling { return "Pre-roll on · the last 10 s are kept in memory and start the recording" }
        return DictaphoneOptions.stereo
            ? "WAV · 24-bit · stereo where the microphones allow · no processing · runs when locked"
            : "WAV · 24-bit · no processing · runs when locked"
    }

    /// The markers as rows: tap one to name it while recording. Afterwards they are named in
    /// the library, where the recording is.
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
            .frame(maxHeight: 134)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: markers.count) { _, count in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
        }
        .padding(.horizontal, 24)
    }

    /// A button while recording; afterwards plain text, since naming then happens in the
    /// library (and a dead button would only be in VoiceOver's way).
    @ViewBuilder
    private func markerRow(_ index: Int, _ time: TimeInterval) -> some View {
        let name = recorder.isRecording ? recorder.markerNames[index] : recorder.lastNotes.markerNames[index]
        let label = "Marker \(index + 1) at \(CaptureScreen.spoken(time))" + (name.map { ", \($0)" } ?? "")
        if recorder.isRecording {
            Button {
                draft = name ?? ""
                naming = index
            } label: {
                markerRowContent(index, time, name: name)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint("Names this marker")
        } else {
            markerRowContent(index, time, name: name)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        }
    }

    private func markerRowContent(_ index: Int, _ time: TimeInterval, name: String?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "flag.fill").font(.caption).foregroundStyle(Theme.attention)
            Text("M\(index + 1)").font(Theme.mono(.footnote, weight: .semibold)).foregroundStyle(Theme.primary)
            Text(CaptureScreen.clock(time)).font(Theme.mono(.footnote)).foregroundStyle(Theme.secondary)
            Text(name ?? (recorder.isRecording ? "Add a name" : ""))
                .font(.footnote)
                .foregroundStyle(name == nil ? Theme.tertiary : Theme.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if recorder.isRecording { Image(systemName: "pencil").font(.caption).foregroundStyle(Theme.tertiary) }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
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

    var body: some View {
        let frame = reduceMotion ? (stepped ?? (recorder.history, recorder.currentTime)) : (recorder.history, recorder.currentTime)
        Canvas { context, size in
            let history = frame.0
            let bar = size.width / CGFloat(history.capacity)
            let mid = size.height / 2
            context.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)), with: .color(Theme.hairline))
            let offset = history.capacity - history.levels.count
            for (i, level) in history.levels.enumerated() {
                let h = max(1.5, CGFloat(level) * size.height)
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
private struct LiveTranscriptView: View {
    let live: LiveTranscriber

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
            Group {
                if live.text.isEmpty {
                    Text("Listening · transcribed on this iPhone").foregroundStyle(Theme.tertiary)
                } else {
                    Text(attributed)
                }
            }
            .font(.subheadline)
            .lineLimit(3)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Live transcript")
            .accessibilityValue(live.text.isEmpty ? "Listening" : String(live.text.suffix(240)))
        }
    }

    private var attributed: AttributedString {
        var settled = AttributedString(String(live.settledText.suffix(240)))
        settled.foregroundColor = Theme.primary
        var pending = AttributedString((live.settledText.isEmpty ? "" : " ") + live.pendingText)
        pending.foregroundColor = Theme.secondary
        return settled + pending
    }
}
