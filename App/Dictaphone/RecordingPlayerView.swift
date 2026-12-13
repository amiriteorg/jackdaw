import JackdawKit
import SwiftUI

/// The player for a recording. The waveform to scrub and a big play are the whole top; speed
/// and ±15 s sit beside play, the transcript (following playback, with search) and the
/// markers (to jump to and name) one tap apart below. Voice boost, the generated summary and
/// a disguised-voice copy wait in the More menu. Nothing here writes to the recording.
struct RecordingPlayerView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case transcript = "Transcript", markers = "Markers"
        var id: String { rawValue }
    }

    enum Sheet: String, Identifiable {
        case summary, disguise
        var id: String { rawValue }
    }

    let id: UUID
    /// Where to start: a marker or a transcript line tapped on the details screen.
    var start: TimeInterval?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RecordingPlayerPanel(id: id, start: start)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.ground)
                .navigationTitle("Player")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}

/// The player itself, as the full-screen player shows it and as the viewer shows it inline:
/// one player for a recording, wherever it is played.
struct RecordingPlayerPanel: View {
    let id: UUID
    var start: TimeInterval?
    /// False while another page of the viewer is showing: playback pauses.
    var active = true
    /// Jumps asked for from the viewer's info panel.
    var commands: ViewerCommands?
    /// In the viewer, between pages: the tabs are chips, since a segmented control takes the
    /// sideways swipe that moves to the next item.
    var inline = false
    @Environment(AppModel.self) private var model
    @State private var player: RecordingPlayer?
    @State private var peaks: [Float] = []
    @State private var tab: RecordingPlayerView.Tab = .transcript
    @State private var sheet: RecordingPlayerView.Sheet?
    @State private var copySaved = false

    private var item: EvidenceItem? { model.items.first { $0.id == id } }

    var body: some View {
        Group {
            if let item, let player {
                content(item, player)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: active) {
            guard active else { player?.pause(); return }
            guard let item, player == nil else { return }
            let url = model.mediaURL(for: item)
            let made = RecordingPlayer(url: url)
            player = made
            if let start { made.seek(to: start) }
            if (item.markers ?? []).isEmpty == false, item.transcript == nil { tab = .markers }
            peaks = await Waveform.peaks(of: url, bins: 300)
        }
        .onChange(of: commands?.seek) { _, request in
            guard let request, request.item == id, let player else { return }
            player.seek(to: request.time)
            if !player.isPlaying { player.play() }
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .summary:
                SummarySheet(id: id)
            case .disguise:
                if let item { DisguiseCopyView(item: item) { _ in copySaved = true } }
            }
        }
        .onDisappear { player?.stop() }
    }

    private func content(_ item: EvidenceItem, _ player: RecordingPlayer) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                ScrubWaveform(player: player, peaks: peaks, markers: item.markers ?? [])
                    .frame(height: 120)
                HStack {
                    Text(Self.timecode(player.time)).font(Theme.mono(.subheadline)).foregroundStyle(Theme.primary)
                    Spacer()
                    Text(Self.timecode(player.duration)).font(Theme.mono(.subheadline)).foregroundStyle(Theme.tertiary)
                }
                // Position, then length: the waveform above also says the position.
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("player.times")
            }
            PlayerTransport(player: player, item: item, open: { sheet = $0 })
            notes(player)
            if inline {
                HStack(spacing: Theme.Space.s) {
                    ForEach(RecordingPlayerView.Tab.allCases) { choice in
                        Button { withMotion(.control) { tab = choice } } label: {
                            Chip(choice.rawValue, tone: tab == choice ? .selected : .quiet, surface: .content, mono: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(tab == choice ? [.isSelected] : [])
                    }
                    Spacer(minLength: 0)
                }
            } else {
                Picker("Show", selection: $tab) {
                    ForEach(RecordingPlayerView.Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.top, 4)
            }
            switch tab {
            case .transcript: TranscriptPane(item: item, player: player)
            case .markers: MarkersPane(item: item, player: player)
            }
        }
        .padding(.horizontal, 16)
    }

    /// Only what is true now: voice boost while it is on (a tap turns it off), a playback
    /// failure, a copy just saved.
    @ViewBuilder private func notes(_ player: RecordingPlayer) -> some View {
        if player.voiceBoost || player.failure != nil || copySaved {
            VStack(spacing: 6) {
                if player.voiceBoost {
                    Button { player.voiceBoost = false } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform.badge.plus").foregroundStyle(Theme.eye)
                            Text("Voice boost").foregroundStyle(Theme.primary)
                            Image(systemName: "xmark").font(.caption2.weight(.semibold)).foregroundStyle(Theme.tertiary)
                        }
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 32)
                        .overlay(Capsule().strokeBorder(Theme.eye.opacity(0.6), lineWidth: 1))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Voice boost")
                    .accessibilityValue("On")
                    .accessibilityHint("Turns voice boost off")
                    .accessibilityIdentifier("player.boost")
                    Text("Voice boost is for listening only. The recording is unchanged.")
                        .font(.caption).foregroundStyle(Theme.tertiary)
                }
                if let failure = player.failure { Text(failure).font(.caption).foregroundStyle(Theme.live) }
                if copySaved {
                    Text("Disguised copy saved and signed, beside the original in the library.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            .multilineTextAlignment(.center)
        }
    }

    /// "MM:SS.t", or "H:MM:SS.t" past an hour.
    static func timecode(_ seconds: Double) -> String {
        let s = max(0, seconds)
        let whole = Int(s)
        let tenth = Int((s - Double(whole)) * 10)
        return whole >= 3600
            ? String(format: "%d:%02d:%02d.%d", whole / 3600, whole / 60 % 60, whole % 60, tenth)
            : String(format: "%02d:%02d.%d", whole / 60, whole % 60, tenth)
    }
}

/// The whole recording as a waveform: drag or tap anywhere to go there, tap a flag to jump to
/// its marker. Played part Frost, the rest Dim Steel, the playhead Eye Pale.
private struct ScrubWaveform: View {
    let player: RecordingPlayer
    let peaks: [Float]
    let markers: [TimeInterval]

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let progress = player.duration > 0 ? player.time / player.duration : 0
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    let mid = size.height / 2 + 6
                    guard !peaks.isEmpty else {
                        context.fill(Path(CGRect(x: 0, y: mid - 1, width: size.width, height: 2)), with: .color(Theme.tertiary))
                        return
                    }
                    let bar = size.width / CGFloat(peaks.count)
                    for (i, peak) in peaks.enumerated() {
                        let h = max(1.5, CGFloat(peak) * (size.height - 16))
                        let x = CGFloat(i) * bar
                        context.fill(Path(CGRect(x: x, y: mid - h / 2, width: max(1, bar * 0.7), height: h)),
                                     with: .color(x / size.width <= progress ? Theme.primary : Theme.tertiary))
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    guard player.duration > 0 else { return }
                    player.seek(to: Double(max(0, min(1, value.location.x / width))) * player.duration)
                })
                // Eye Pale: red means live or recording.
                Rectangle().fill(Theme.eye).frame(width: 2).offset(x: width * progress - 1).allowsHitTesting(false)
                if player.duration > 0 {
                    ForEach(Array(markers.enumerated()), id: \.offset) { index, marker in
                        Button { player.seek(to: marker) } label: {
                            VStack(spacing: 0) {
                                Image(systemName: "flag.fill").font(.system(size: 10)).foregroundStyle(Theme.attention)
                                Rectangle().fill(Theme.attention).frame(width: 2)
                            }
                            .frame(width: 44, height: proxy.size.height, alignment: .top)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: width * marker / player.duration - 22)
                        .accessibilityLabel("Go to marker \(index + 1)")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Waveform")
        .accessibilityValue(RecordingPlayerPanel.timecode(player.time))
        .accessibilityAdjustableAction { direction in player.skip(direction == .increment ? 15 : -15) }
    }
}

/// Speed, back 15, a big play, forward 15, and More: voice boost, the summary and a
/// disguised-voice copy.
private struct PlayerTransport: View {
    let player: RecordingPlayer
    let item: EvidenceItem
    let open: (RecordingPlayerView.Sheet) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                ForEach(RecordingPlayer.rates, id: \.self) { rate in
                    Button { player.rate = rate } label: {
                        if player.rate == rate { Label(Self.label(rate), systemImage: "checkmark") } else { Text(Self.label(rate)) }
                    }
                }
            } label: {
                Text(Self.label(player.rate))
                    .font(Theme.mono(.subheadline, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                    .frame(width: 52, height: 44)
            }
            .accessibilityLabel("Playback speed")
            .accessibilityIdentifier("player.speed")
            .accessibilityValue(Self.label(player.rate))
            Spacer()
            button("gobackward.15", "Back 15 seconds") { player.skip(-15) }
                .accessibilityIdentifier("player.back")
            Spacer()
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Theme.onPale)
                    .frame(width: 72, height: 72)
                    .background(Theme.palePill, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("player.play")
            Spacer()
            button("goforward.15", "Forward 15 seconds") { player.skip(15) }
                .accessibilityIdentifier("player.forward")
            Spacer()
            Menu {
                Toggle(isOn: Binding(get: { player.voiceBoost }, set: { player.voiceBoost = $0 })) {
                    Label("Voice boost", systemImage: "waveform.badge.plus")
                }
                Button { open(.summary) } label: { Label("Summary", systemImage: "text.append") }
                if item.kind == .audio {
                    Button { open(.disguise) } label: { Label("Disguised voice copy…", systemImage: "person.wave.2") }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                    .frame(width: 52, height: 44)
            }
            .accessibilityLabel("More")
            .accessibilityHint("Voice boost, summary and a disguised voice copy")
            .accessibilityIdentifier("player.more")
        }
    }

    static func label(_ rate: Float) -> String { rate == 1 ? "1×" : String(format: "%g×", rate) }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 22, weight: .medium)).foregroundStyle(Theme.primary).frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }
}

/// The generated summary, on request from the player's More menu.
private struct SummarySheet: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if let item = model.items.first(where: { $0.id == id }) {
                    Card { SummaryPanel(item: item) }.padding(16)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.ground)
            .navigationTitle("Summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The transcript following playback: the line being played is lit and kept in view, the
/// word being played is bold; tap a line to play from it; search narrows to matching lines.
private struct TranscriptPane: View {
    let item: EvidenceItem
    let player: RecordingPlayer
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var transcribing = false
    @State private var error: String?

    var body: some View {
        if let transcript = item.transcript, !transcript.segments.isEmpty {
            let lines = TranscriptReader.lines(of: transcript)
            let matches = TranscriptReader.search(query, in: lines)
            let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
            let current = TranscriptReader.lineIndex(at: player.time, in: lines)
            VStack(spacing: 8) {
                searchField(count: searching ? matches.count : nil)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(searching ? matches.map { lines[$0] } : lines) { line in
                                row(line, current: line.id == current).id(line.id)
                            }
                            Text("Machine transcript made on this iPhone. It can be wrong, and it is not part of the signed recording.")
                                .font(.caption).foregroundStyle(Theme.tertiary).padding(.top, 10)
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: current) { _, line in
                        guard let line, !searching, player.isPlaying else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(line, anchor: .center) }
                    }
                }
            }
        } else if let transcript = item.transcript {
            ScrollView { Text(transcript.text).font(.body).foregroundStyle(Theme.primary).textSelection(.enabled) }
                .scrollBounceBehavior(.basedOnSize)
        } else {
            Card {
                Text("Speech recognition runs on this iPhone only; audio never leaves it. The transcript is a machine aid and is not part of the signed recording.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
                Button { Task { await transcribe() } } label: {
                    if transcribing { ProgressView() } else { Text("Transcribe on device") }
                }
                .buttonStyle(PillButtonStyle(prominent: false))
                .disabled(transcribing)
                if let error { Text(error).font(.caption).foregroundStyle(Theme.live) }
            }
            Spacer()
        }
    }

    private func searchField(count: Int?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.tertiary).accessibilityHidden(true)
            TextField("Search transcript", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.primary)
            if let count {
                Text(count == 1 ? "1 line" : "\(count) lines").font(Theme.mono(.caption)).foregroundStyle(Theme.secondary)
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tertiary).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 12)
        .frame(minHeight: 44)
        .pane(Capsule(), fill: Theme.inset, texture: false)
    }

    private func row(_ line: TranscriptLine, current: Bool) -> some View {
        Button {
            player.seek(to: line.start)
            if !player.isPlaying { player.play() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(CaptureScreen.clock(line.start)).font(Theme.mono(.caption)).foregroundStyle(Theme.tertiary)
                Text(attributed(line, current: current)).font(.body).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(current ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(CaptureScreen.spoken(line.start)): \(line.text)")
        .accessibilityHint("Plays from here")
        .accessibilityIdentifier("player.line")
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    /// The line's words: lit when it is the line being played, the word being played bold,
    /// search matches in Frost and bold.
    private func attributed(_ line: TranscriptLine, current: Bool) -> AttributedString {
        let word = current ? TranscriptReader.wordIndex(at: player.time, in: line) : nil
        var text = AttributedString()
        for (index, segment) in line.words.enumerated() {
            var part = AttributedString((index == 0 ? "" : " ") + segment.text)
            part.foregroundColor = current ? Theme.primary : Theme.secondary
            if index == word { part.font = .body.bold() }
            text += part
        }
        let needle = query.trimmingCharacters(in: .whitespaces)
        if !needle.isEmpty {
            var searchFrom = text.startIndex
            while let range = text[searchFrom...].range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) {
                text[range].foregroundColor = Theme.primary
                text[range].font = .body.bold()
                text[range].underlineStyle = .single
                searchFrom = range.upperBound
            }
        }
        return text
    }

    private func transcribe() async {
        transcribing = true
        error = nil
        defer { transcribing = false }
        do {
            let transcript = try await Transcriber.transcribe(fileAt: model.mediaURL(for: item), sourceSHA256: item.sha256)
            try await model.update(item.id) {
                $0.transcript = transcript
                $0.appendCustody(CustodyEvent(.transcribed, detail: "On-device, \(transcript.localeIdentifier)"))
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The markers as a list: tap to play from one, name or rename it with the pencil.
private struct MarkersPane: View {
    let item: EvidenceItem
    let player: RecordingPlayer
    @Environment(AppModel.self) private var model
    @State private var naming: Int?
    @State private var draft = ""

    var body: some View {
        let marks = item.markers ?? []
        ScrollView {
            Card {
                if marks.isEmpty {
                    Text("No markers in this recording. While recording, Mark drops one with a tap.")
                        .font(.footnote).foregroundStyle(Theme.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(marks.enumerated()), id: \.offset) { index, time in
                            row(index, time)
                            if index < marks.count - 1 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                        }
                    }
                    Text("Marker times are signed into the recording. Names are notes kept with it, not signed.")
                        .font(.caption).foregroundStyle(Theme.tertiary)
                }
            }
        }
        // Scrolls (and takes a drag) only when the list is longer than its room, so a sideways
        // swipe over a short list still moves the viewer to the next item.
        .scrollBounceBehavior(.basedOnSize)
        .alert(naming.map { "Name marker \($0 + 1)" } ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $draft)
            Button("Save") {
                if let naming { rename(naming, draft) }
                naming = nil
            }
            Button("Cancel", role: .cancel) { naming = nil }
        }
    }

    private func row(_ index: Int, _ time: TimeInterval) -> some View {
        let name = item.markerName(index)
        return HStack(spacing: 4) {
            Button {
                player.seek(to: time)
                if !player.isPlaying { player.play() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "flag.fill").foregroundStyle(Theme.attention)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name ?? "Marker \(index + 1)").foregroundStyle(Theme.primary)
                        if name != nil { Text("Marker \(index + 1)").font(.caption).foregroundStyle(Theme.tertiary) }
                    }
                    Spacer()
                    Text(CaptureScreen.clock(time)).font(Theme.mono(.subheadline)).foregroundStyle(Theme.secondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Marker \(index + 1)" + (name.map { ", \($0)" } ?? "") + ", at \(CaptureScreen.spoken(time))")
            .accessibilityHint("Plays from here")
            .accessibilityIdentifier("player.marker")
            Button {
                draft = name ?? ""
                naming = index
            } label: {
                Image(systemName: "pencil").foregroundStyle(Theme.secondary).frame(width: 44, height: 44)
            }
            .accessibilityLabel(name == nil ? "Name marker \(index + 1)" : "Rename marker \(index + 1)")
        }
        .padding(.vertical, 2)
    }

    private func rename(_ index: Int, _ name: String) {
        let id = item.id
        Task {
            try? await model.update(id) {
                $0.setMarkerName(name, at: index)
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.appendCustody(CustodyEvent(.annotated, detail: trimmed.isEmpty ? "Marker \(index + 1) name removed" : "Marker \(index + 1) named"))
            }
        }
    }
}
