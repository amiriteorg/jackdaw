import AVKit
import ImageIO
import JackdawKit
import SwiftUI

struct EvidenceDetailView: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @State private var report: VerificationReport?
    @State private var currentHash: String?
    @State private var verdict: IntegrityVerdict?
    @State private var verifying = false
    @State private var transcribing = false
    @State private var transcribeError: String?
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var exportError: String?
    /// A clean copy that couldn't be made: its own alert, since nothing was exported.
    @State private var cleanCopyError: String?
    @State private var playback: PlayerModel?
    @State private var peaks: [Float] = []
    @State private var facts: [(String, String)] = []
    @State private var zoomPhoto = false
    @State private var shareOriginal: URL?
    @State private var covering = false
    @State private var savedCopy: UUID?
    @State private var editing = false
    @State private var makingClean = false
    @State private var showInspector = false
    @State private var readingText = false
    @State private var readTextError: String?
    @State private var confirmMaps = false
    /// The recording player and the disguised-voice copy (App/Dictaphone).
    @State private var showPlayer = false
    /// Where the player starts: a marker or transcript line tapped here.
    @State private var playerStart: TimeInterval?
    @State private var disguising = false
    /// "Compare with…" (LibraryTools.swift).
    @State private var tool: LibraryTool?
    @Environment(\.openURL) private var openURL

    private var item: EvidenceItem? { model.items.first { $0.id == id } }

    var body: some View {
        if let item {
            ScrollView {
                VStack(spacing: 14) {
                    if let savedCopy { copyBanner(savedCopy) }
                    media(item)
                    receipt(item)
                    LaterTimestampCard(item: item)
                    if let env = item.environment, !env.isEmpty, item.derivedFrom == nil {
                        sensorsCard(item, env: env)
                    }
                    if let report, !report.signedCaptureSettings.isEmpty { captureCard(report) }
                    if !facts.isEmpty { fileCard() }
                    if let marks = item.markers, !marks.isEmpty { markers(marks, item: item) }
                    if item.kind == .audio { transcript(item) }
                    if item.kind == .audio, item.transcript != nil { Card { SummaryPanel(item: item) } }
                    if item.kind == .photo { photoText(item) }
                    SignedNotesCard(item: item)
                    if item.derivedFrom == nil { WitnessCard(item: item) }
                    MentionsCard(item: item, index: model.caseIndex)
                    custody(item)
                    if let report, !report.rawJSON.isEmpty { raw(report) }
                    Button {
                        Task { await export(item) }
                    } label: {
                        if exporting { ProgressView().tint(.black) } else { Label("Export signed copy", systemImage: "square.and.arrow.up") }
                    }
                    .buttonStyle(PillButtonStyle())
                    .disabled(exporting)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.ground)
            .navigationTitle(item.createdAt.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $exportURL, onDismiss: model.cleanUpTemporaryFiles) { url in ShareSheet(items: [url]) }
            .sheet(item: $shareOriginal) { url in ShareSheet(items: [url]) }
            .fullScreenCover(isPresented: $zoomPhoto) { ZoomablePhoto(url: model.mediaURL(for: item)) }
            .fullScreenCover(isPresented: $covering) { CoverAreasView(item: item) { savedCopy = $0.id } }
            .sheet(isPresented: $editing) { EditCopyView(item: item) { savedCopy = $0.id } }
            .sheet(isPresented: $disguising) { DisguiseCopyView(item: item) { savedCopy = $0.id } }
            .fullScreenCover(isPresented: $showPlayer) { RecordingPlayerView(id: item.id, start: playerStart) }
            .libraryTools($tool) { savedCopy = $0.id }
            .sheet(isPresented: $showInspector) {
                ForensicInspectorView(
                    url: model.mediaURL(for: item),
                    kind: item.kind,
                    // A copy's own date is when it was made, not when the scene was captured.
                    initialDate: item.derivedFrom == nil ? item.createdAt : nil,
                    initialLocation: item.derivedFrom == nil ? item.location : nil,
                    // Only hashes read from a manifest whose signature checks out: the local
                    // record is not signed, and a broken manifest vouches for nothing.
                    expectedAudioChunkHashes: report.flatMap { $0.isIntact && !$0.signedAudioChunkHashes.isEmpty ? $0.signedAudioChunkHashes : nil }
                )
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if item.kind != .log {
                            Button { Task { await shareClean(item) } } label: {
                                Label("Share clean copy", systemImage: "eye.slash")
                            }
                            .disabled(makingClean)
                        }
                        Section {
                            Button { shareOriginal = model.mediaURL(for: item) } label: {
                                Label("Share original file", systemImage: "doc")
                            }
                            Button { Task { await export(item) } } label: {
                                Label("Export signed copy (zip)", systemImage: "archivebox")
                            }
                        } header: {
                            Text("Send these as files (AirDrop, Files, Mail). Messaging and social apps often re-encode media and drop its credentials.")
                        }
                        if item.kind == .photo {
                            Divider()
                            Button { covering = true } label: {
                                Label("Cover areas…", systemImage: "rectangle.dashed.badge.record")
                            }
                            // Back to the camera with this photo over the viewfinder (ViewfinderAids.swift).
                            if item.derivedFrom == nil {
                                Button { RetakeRouter.shared.requested = item.id } label: {
                                    Label("Re-take this view", systemImage: "square.on.square")
                                }
                            }
                        } else if item.mimeType == MediaFormat.wav.mimeType || item.mimeType == MediaFormat.quickTime.mimeType {
                            Divider()
                            Button { editing = true } label: {
                                Label(item.kind == .audio ? "Trim or mute…" : "Trim…", systemImage: "scissors")
                            }
                            if item.kind == .audio {
                                Button { disguising = true } label: {
                                    Label("Disguised voice copy…", systemImage: "person.wave.2")
                                }
                            }
                        }
                        if CompareView.comparable(item) {
                            Button { tool = .compare(item.id, nil) } label: {
                                Label("Compare with…", systemImage: "rectangle.split.2x1")
                            }
                        }
                    } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Share")
                }
            }
            .onDisappear { playback?.stop() }
            .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(exportError ?? "") }
            .alert("Couldn't make a clean copy", isPresented: Binding(get: { cleanCopyError != nil }, set: { if !$0 { cleanCopyError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(cleanCopyError ?? "") }
            .task {
                let url = model.mediaURL(for: item)
                // A recording plays in its one player (RecordingPlayerView); here, only its waveform.
                if item.kind == .video, playback == nil { playback = PlayerModel(url: url) }
                if item.kind == .audio, peaks.isEmpty { peaks = await Waveform.peaks(of: url) }
                facts = await MediaFacts.of(url: url, kind: item.kind)
                await verify(item, log: false)
            }
            // Names, numbers and links across the library, rebuilt when any capture's text changes.
            .task(id: model.items) { await model.refreshCaseIndex() }
        } else {
            ContentUnavailableView("Item not found", systemImage: "questionmark")
        }
    }

    // MARK: Cards

    /// The capture's receipt: state, fingerprint, facts.
    private func receipt(_ item: EvidenceItem) -> some View {
        Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Theme.clockText(Theme.clockTime(item.createdAt), size: 40)
                        .foregroundStyle(Theme.primary)
                    Text(item.createdAt, format: .dateTime.weekday(.wide).day().month(.wide).year())
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                // Ahead of the spacer, or the date wraps to share the row with it equally.
                .layoutPriority(1)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    StateBadge(state: integrityState, verifying: verifying)
                    Text("\(item.kind.rawValue.capitalized) · \(formatLabel(item))" + (item.derivedFrom != nil ? " · copy" : ""))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .pane(Capsule(), fill: Theme.inset, texture: false)
                }
            }
            Text(integritySummary(item)).font(.footnote).foregroundStyle(Theme.secondary)
            if let report, !report.failures.isEmpty {
                ForEach(report.failures, id: \.code) { status in
                    Text("\(status.code)\(status.explanation.map { ": \($0)" } ?? "")")
                        .font(Theme.mono(.caption2)).foregroundStyle(Theme.live)
                }
            }
            HashBars(hex: item.sha256, height: 22)
            // Two fixed halves: left to wrap, the text system hyphenates the hash mid-string.
            Text(item.sha256.uppercased().prefix(32) + "\n" + item.sha256.uppercased().dropFirst(32))
                .font(Theme.mono(.caption2))
                .foregroundStyle(Theme.secondary)
                .textSelection(.enabled)
            FactTable(rows: facts(item), monoValues: true)
            HStack(spacing: 8) {
                Button { Task { await verify(item, log: true) } } label: { Text(verifying ? "Checking…" : "Verify again") }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .disabled(verifying)
                if item.kind != .log {
                    Button { showInspector = true } label: { Label("Inspect", systemImage: "viewfinder") }
                        .buttonStyle(PillButtonStyle(prominent: false))
                }
                if item.derivedFrom == nil, let location = item.location {
                    let coordinates = String(format: "%.6f, %.6f", location.latitude, location.longitude)
                    Menu {
                        Button { Clipboard.copy(coordinates) } label: { Label("Copy coordinates", systemImage: "doc.on.doc") }
                        Button { confirmMaps = true } label: { Label("Open in Maps…", systemImage: "map") }
                    } label: {
                        Label("Place", systemImage: "mappin.and.ellipse")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Theme.raised, in: Capsule())
                            .overlay(Capsule().stroke(Theme.hairline))
                    }
                    .confirmationDialog("Open this place in Maps?", isPresented: $confirmMaps, titleVisibility: .visible) {
                        Button("Open in Maps") {
                            if let url = URL(string: "maps://?ll=\(location.latitude),\(location.longitude)&q=Capture") { openURL(url) }
                        }
                    } message: {
                        Text("Maps loads the area from Apple's servers, so Apple sees these coordinates. Nothing else about the item is sent.")
                    }
                }
            }
        }
    }

    private func facts(_ item: EvidenceItem) -> [(String, String)] {
        var rows: [(String, String)] = [
            ("Signed", item.signature.signedAt.formatted(.iso8601)),
            ("Timestamp", model.trust.timestampFact(for: item)),
            ("Signer", report?.commonName ?? report?.issuer ?? "—"),
            ("Key", String(item.signature.signerFingerprint.prefix(16)).uppercased()),
            ("Size", ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file)),
        ]
        if let derived = item.derivedFrom {
            rows.append(("Copy of", derived.sourceSHA256.prefix(16).uppercased()))
            rows.append(("Edit", derived.edit))
        } else {
            rows.append(("Sequence", item.sequence.map { link in
                "#\(link.number) · " + (link.previousSHA256.map { "after " + $0.prefix(8).uppercased() } ?? "first")
            } ?? "before sequencing"))
        }
        if let duration = item.duration { rows.append(("Length", CaptureScreen.clock(duration))) }
        if let chunks = item.audioChunkHashes, !chunks.isEmpty {
            rows.append(("PCM chunks", "\(chunks.count) × 5s hashed"))
        }
        if item.derivedFrom != nil {
            rows.append(("Location", "not carried over"))
        } else if let location = item.location {
            rows.append(("Location", String(format: "%.5f, %.5f ±%.0fm", location.latitude, location.longitude, location.horizontalAccuracy)))
        } else {
            rows.append(("Location", "not recorded"))
        }
        return rows
    }

    /// Environmental telemetry & solar geometry signed into the C2PA sensor assertion.
    private func sensorsCard(_ item: EvidenceItem, env: EnvironmentalContext) -> some View {
        var rows: [(String, String)] = []
        if let hpa = env.barometricPressureHPa {
            rows.append(("Pressure", String(format: "%.2f hPa", hpa)))
        }
        if let relAlt = env.relativeAltitudeMeters {
            rows.append(("Rel. altitude", String(format: "%+.1f m", relAlt)))
        }
        if let heading = env.headingTrueDegrees ?? env.headingMagneticDegrees {
            let ref = env.headingTrueDegrees != nil ? "true" : "mag"
            rows.append(("Heading", String(format: "%.1f° %@ (%@)", heading, SunCalc.cardinalLabel(for: heading), ref)))
        }
        if let pitch = env.pitchDegrees, let roll = env.rollDegrees {
            rows.append(("Pitch / Roll", String(format: "%+.1f° / %+.1f°", pitch, roll)))
        }
        if let az = env.solarAzimuthDegrees, let alt = env.solarAltitudeDegrees {
            rows.append(("Sun vector", String(format: "Az %.1f° · Alt %.1f°", az, alt)))
            let shadow = SunCalc.SolarPosition.normalizeDegrees(az + 180.0)
            rows.append(("Shadow bearing", String(format: "%.1f° (%@)", shadow, SunCalc.cardinalLabel(for: shadow))))
        }
        if let uptime = env.monotonicUptimeSeconds {
            rows.append(("Monotonic clock", String(format: "%.1f s", uptime)))
        }
        if let digest = report?.signedSensorSidecarSHA256 {
            rows.append(("RFC 8785 hash", String(digest.prefix(16)).uppercased()))
            if let matches = report?.sensorSidecarDigestMatches {
                rows.append(("Sensor data", matches ? "matches its signed hash" : "does not match its signed hash"))
            }
        }
        return Card {
            HStack {
                Eyebrow("Sensors & solar")
                Spacer()
                Eyebrow(report?.hasSensorAssertion == true && report?.isIntact == true ? "signed" : "recorded")
            }
            FactTable(rows: rows, monoValues: true)
        }
    }

    /// How the capture was made, as signed into its manifest.
    private func captureCard(_ report: VerificationReport) -> some View {
        Card {
            HStack {
                Eyebrow("Capture")
                Spacer()
                Eyebrow(report.isIntact ? "signed" : "not verified")
            }
            FactTable(rows: Self.captureRows(report.signedCaptureSettings, device: report.signedDeviceModel), monoValues: true)
        }
    }

    static func captureRows(_ settings: [String: String], device: String?) -> [(String, String)] {
        let order: [(String, String)] = [
            ("camera", "Camera"), ("digital_zoom", "Digital zoom"), ("orientation", "Held"), ("pipeline", "Pipeline"), ("codec", "Codec"), ("sampling", "Sampling"),
            ("resolution", "Resolution"), ("color", "Colour"), ("exposure_duration_s", "Shutter"), ("iso", "ISO"),
            ("exposure_bias_ev", "Exposure"), ("focus_exposure", "Focus"), ("stabilization", "Stabilization"),
            ("distortion_correction", "Distortion"), ("flash", "Flash"), ("encoding", "Encoding"),
            ("sample_rate_hz", "Sample rate"), ("bit_depth", "Bit depth"), ("channels", "Channels"), ("channel_layout", "Channel layout"),
            ("audio_session_mode", "Processing"),
            ("input", "Input"), ("audio", "Audio"), ("format_fallback", "Note"), ("origin", "Origin"),
            ("pre_roll", "Pre-roll"), ("interruptions", "Interruptions"), ("ended", "Ended"), ("recovery", "Recovery"),
            ("start_timecode", "Start timecode"), ("timecode_clock", "Timecode clock"),
            ("self_timer", "Self-timer"), ("series_index", "Series photo"), ("series_planned", "Series planned"),
            ("series_interval_s", "Series interval (s)"), ("series_id", "Series"),
            ("sha256_at_capture_check", "Capture hash"),
            ("retake_of_sha256", "Re-take of"), ("lens_smudge_score", "Lens smudge"), ("lens_smudge_measured_at", "Smudge checked")
        ]
        var rows: [(String, String)] = []
        for (key, label) in order {
            guard var value = settings[key] else { continue }
            switch key {
            case "camera": value = value.replacingOccurrences(of: " (physical)", with: "")
            case "exposure_duration_s":
                if let seconds = Double(value), seconds > 0 {
                    value = seconds >= 0.5 ? String(format: "%.1f s", seconds) : "1/\(Int((1 / seconds).rounded())) s"
                }
            case "sample_rate_hz": value = (Double(value).map { String(format: "%.1f kHz", $0 / 1000) }) ?? value
            case "bit_depth": value += "-bit"
            default: break
            }
            rows.append((label, value))
        }
        if let device { rows.append(("Device", device)) }
        return rows
    }

    // MARK: Media

    @ViewBuilder private func media(_ item: EvidenceItem) -> some View {
        let url = model.mediaURL(for: item)
        switch item.kind {
        case .photo:
            VStack(spacing: 0) {
                PhotoPreview(url: url)
                    .onTapGesture { zoomPhoto = true }
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(Theme.primary).padding(9)
                            .glass(Circle()).padding(10)
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Opens the photo full screen")
                Histogram(url: url).padding(12).background(Theme.surface)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        case .video:
            VStack(spacing: 0) {
                if let playback {
                    VideoSurface(player: playback.player).frame(height: 230)
                    VStack(spacing: 6) {
                        Timeline(model: playback, peaks: [], markers: item.markers ?? [])
                        Transport(model: playback, video: true)
                    }
                    .padding(14)
                    .background(Theme.surface)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        case .audio:
            // One player per recording: the waveform here opens it.
            Card {
                WaveformPreview(peaks: peaks, markers: item.markers ?? [], duration: item.duration ?? 0)
                    .frame(height: 64)
                    .contentShape(Rectangle())
                    .onTapGesture { openPlayer(at: nil) }
                    .accessibilityHidden(true)
                Button { openPlayer(at: nil) } label: { Label("Open player", systemImage: "waveform") }
                    .buttonStyle(PillButtonStyle(prominent: false))
            }
        case .log:
            NoiseLogPreview(url: url)
        }
    }

    /// What the file itself says about its encoding, read with ImageIO / AVFoundation.
    private func fileCard() -> some View {
        Card {
            HStack {
                Eyebrow("File")
                Spacer()
                Eyebrow("from the media")
            }
            FactTable(rows: facts, monoValues: true)
        }
    }

    private func markers(_ marks: [TimeInterval], item: EvidenceItem) -> some View {
        Card {
            Eyebrow("Markers")
            VStack(spacing: 0) {
                ForEach(Array(marks.enumerated()), id: \.offset) { index, offset in
                    Button {
                        if item.kind == .audio { openPlayer(at: offset); return }
                        playback?.seek(to: offset)
                        if playback?.isPlaying == false { playback?.toggle() }
                    } label: {
                        HStack {
                            Image(systemName: "flag.fill").foregroundStyle(Theme.attention)
                            Text(item.markerName(index).map { "Marker \(index + 1) · \($0)" } ?? "Marker \(index + 1)").foregroundStyle(Theme.primary)
                            Spacer()
                            Text(CaptureScreen.clock(offset)).font(Theme.mono(.subheadline)).foregroundStyle(Theme.secondary)
                            Image(systemName: "play.fill").font(.caption).foregroundStyle(Theme.tertiary)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    if index < marks.count - 1 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                }
            }
        }
    }

    private func photoText(_ item: EvidenceItem) -> some View {
        Card {
            HStack {
                Eyebrow("Text in photo")
                Spacer()
                if item.recognizedText != nil { Eyebrow("on device") }
            }
            if let recognized = item.recognizedText {
                if recognized.text.isEmpty {
                    Text("No text found in this photo.").font(.footnote).foregroundStyle(Theme.secondary)
                } else {
                    Text(recognized.text).font(.body).foregroundStyle(Theme.primary).textSelection(.enabled)
                }
            } else {
                Text("Text recognition runs on this iPhone only; the photo never leaves it. The text is a machine aid and is not part of the signed photo.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
                Button { Task { await readText(item) } } label: {
                    if readingText { ProgressView() } else { Text("Read text on device") }
                }
                .buttonStyle(PillButtonStyle(prominent: false))
                .disabled(readingText)
            }
            if let readTextError { Text(readTextError).font(.caption).foregroundStyle(Theme.live) }
        }
    }

    private func transcript(_ item: EvidenceItem) -> some View {
        Card {
            HStack {
                Eyebrow("Transcript")
                Spacer()
                if item.transcript != nil { Eyebrow("on device") }
            }
            if let transcript = item.transcript {
                if transcript.segments.isEmpty {
                    Text(transcript.text).font(.body).foregroundStyle(Theme.primary).textSelection(.enabled)
                } else {
                    TranscriptLines(transcript: transcript, playback: playback) { openPlayer(at: $0) }
                }
            } else {
                Text("Speech recognition runs on this iPhone only; audio never leaves it. The transcript is a machine aid and is not part of the signed recording.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
                Button { Task { await transcribe(item) } } label: {
                    if transcribing { ProgressView() } else { Text("Transcribe on device") }
                }
                .buttonStyle(PillButtonStyle(prominent: false))
                .disabled(transcribing)
            }
            if let transcribeError { Text(transcribeError).font(.caption).foregroundStyle(Theme.live) }
        }
    }

    private func openPlayer(at time: TimeInterval?) {
        playerStart = time
        showPlayer = true
    }

    /// Makes a clean copy (no location, device or capture details) and opens the share sheet
    /// on it. The copy stays in the library, signed, like any other copy.
    private func shareClean(_ item: EvidenceItem) async {
        makingClean = true
        defer { makingClean = false }
        do {
            let copy = try await model.makeCleanCopy(of: item)
            savedCopy = copy.id
            shareOriginal = model.mediaURL(for: copy)
        } catch {
            cleanCopyError = error.localizedDescription
        }
    }

    private func copyBanner(_ id: UUID) -> some View {
        NavigationLink(value: id) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.intact)
                Text("Copy saved and signed").foregroundStyle(Theme.primary)
                Spacer()
                Text("Open").foregroundStyle(Theme.secondary)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.tertiary)
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline))
        }
    }

    /// A 64-digit hash in a history line, as upper-case groups of eight: it wraps between
    /// groups, never inside one with an inserted hyphen that reads as part of the hash.
    static func groupingHashes(_ text: String) -> String {
        text.replacing(/\b[0-9a-fA-F]{64}\b/) { match in
            let hex = match.output.uppercased()
            return stride(from: 0, to: 64, by: 8).map { i in
                String(hex[hex.index(hex.startIndex, offsetBy: i)..<hex.index(hex.startIndex, offsetBy: i + 8)])
            }.joined(separator: " ")
        }
    }

    private func custody(_ item: EvidenceItem) -> some View {
        Card {
            Eyebrow("History")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(item.custody.enumerated()), id: \.offset) { index, event in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(spacing: 0) {
                            Circle().fill(color(for: event.action)).frame(width: 7, height: 7).padding(.top, 5)
                            if index < item.custody.count - 1 { Rectangle().fill(Theme.hairline).frame(width: 1).frame(maxHeight: .infinity) }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(event.action.rawValue).font(Theme.mono(.caption, weight: .semibold)).foregroundStyle(Theme.primary)
                                Spacer()
                                Text(event.at, format: .dateTime.hour().minute().second()).font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary)
                            }
                            if !event.detail.isEmpty {
                                Text(Self.groupingHashes(event.detail)).font(.caption2).foregroundStyle(Theme.secondary).textSelection(.enabled)
                            }
                        }
                        .padding(.bottom, 12)
                    }
                }
            }
        }
    }

    private func raw(_ report: VerificationReport) -> some View {
        Card {
            DisclosureGroup {
                Text(report.rawJSON).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.secondary).textSelection(.enabled)
            } label: {
                Eyebrow("Content Credentials (raw)")
            }
            .tint(Theme.secondary)
        }
    }

    // MARK: State

    private var integrityState: StateBadge.State {
        verdict.map(StateBadge.State.init) ?? .unknown
    }

    private func integritySummary(_ item: EvidenceItem) -> String {
        guard let report, let verdict else { return "Checking the signature and the file's hash…" }
        if case .unchecked(let reason) = verdict { return reason }
        if currentHash != item.sha256 { return "The file's SHA-256 no longer matches the one recorded at capture." }
        let coverage = SigningCoverage(signedSettings: report.signedCaptureSettings).note
        if item.derivedFrom != nil, report.state == .valid || report.state == .trusted {
            return "Unchanged since this copy was made and signed. It names the original only by fingerprint and carries none of its details."
        }
        switch report.state {
        case .trusted: return "Content Credentials valid; the signer is on a trust list."
        case .valid:
            let signer = "Signed with this device's own certificate, which validators show as not on a trust list."
            return (coverage ?? "Unchanged since capture.") + " " + signer
        case .invalid: return "The C2PA signature or content hashes do not match the file."
        case .missing: return "No Content Credentials found in the file."
        }
    }

    private func formatLabel(_ item: EvidenceItem) -> String {
        switch item.mimeType {
        case MediaFormat.dng.mimeType: "DNG RAW"
        case MediaFormat.jpeg.mimeType: "JPEG"
        case MediaFormat.quickTime.mimeType: "MOV"
        case MediaFormat.wav.mimeType: "WAV 24/48"
        case MediaFormat.svg.mimeType: "SVG"
        default: item.mimeType
        }
    }

    private func color(for action: CustodyEvent.Action) -> Color {
        switch action {
        case .captured, .signed: Theme.primary
        case .timestampUnavailable: Theme.attention
        case .verified: Theme.intact
        default: Theme.tertiary
        }
    }

    // MARK: Actions

    /// Checks the file. Opening the item checks silently; an explicit check is logged.
    private func verify(_ item: EvidenceItem, log: Bool) async {
        verifying = true
        defer { verifying = false }
        let url = model.mediaURL(for: item)
        let mime = item.mimeType
        let result = await Task.detached {
            (try? ProvenanceVerifier.verify(fileAt: url, mimeType: mime), try? Hashing.sha256Hex(ofFileAt: url))
        }.value
        report = result.0 ?? .unreadable("Could not read the file")
        currentHash = result.1
        verdict = IntegrityVerdict.of(recorded: item.sha256, current: result.1, report: result.0)
        guard log else { return }
        let state = result.0?.state.rawValue ?? "unreadable"
        let hash = result.1 == nil ? "unreadable" : result.1 == item.sha256 ? "matches" : "MISMATCH"
        try? await model.update(item.id) {
            $0.appendCustody(CustodyEvent(.verified, detail: "C2PA \(state); hash \(hash)"))
        }
    }

    private func transcribe(_ item: EvidenceItem) async {
        transcribing = true
        transcribeError = nil
        defer { transcribing = false }
        do {
            let transcript = try await Transcriber.transcribe(fileAt: model.mediaURL(for: item), sourceSHA256: item.sha256)
            try await model.update(item.id) {
                $0.transcript = transcript
                $0.appendCustody(CustodyEvent(.transcribed, detail: "On-device, \(transcript.localeIdentifier)"))
            }
        } catch {
            transcribeError = error.localizedDescription
        }
    }

    private func readText(_ item: EvidenceItem) async {
        readingText = true
        readTextError = nil
        defer { readingText = false }
        let url = model.mediaURL(for: item)
        let sha = item.sha256
        do {
            let text = try await Task.detached(priority: .userInitiated) { try TextRecognizer.recognize(imageAt: url) }.value
            try await model.update(item.id) {
                $0.recognizedText = RecognizedText(text: text, createdAt: Date(), sourceSHA256: sha)
                $0.appendCustody(CustodyEvent(.textRecognized, detail: text.isEmpty ? "On-device, no text found" : "On-device"))
            }
        } catch {
            readTextError = error.localizedDescription
        }
    }

    private func export(_ item: EvidenceItem) async {
        exporting = true
        defer { exporting = false }
        do { exportURL = try await model.exportBundle([item]) } catch { exportError = error.localizedDescription }
    }
}

/// Intact / altered / checking, as a coloured dot and word.
struct StateBadge: View {
    enum State {
        case intact, altered, unchecked, changedBeforeSigning, unknown

        init(_ verdict: IntegrityVerdict) {
            switch verdict {
            case .intact: self = .intact
            case .altered: self = .altered
            case .unchecked: self = .unchecked
            case .changedBeforeSigning: self = .changedBeforeSigning
            }
        }
    }
    let state: State
    var verifying = false

    var body: some View {
        HStack(spacing: 6) {
            if verifying {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(color).frame(width: 8, height: 8)
            }
            Text(label).font(Theme.mono(.caption, weight: .semibold)).foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(color.opacity(0.12), in: Capsule())
    }

    private var label: String {
        switch state {
        case .intact: "INTACT"
        case .altered: "ALTERED"
        case .unchecked: "CAN'T CHECK"
        case .changedBeforeSigning: "CHANGED BEFORE SIGNING"
        case .unknown: "CHECKING"
        }
    }

    private var color: Color {
        switch state {
        case .intact: Theme.intact
        case .altered: Theme.live
        case .unchecked, .changedBeforeSigning: Theme.attention
        case .unknown: Theme.secondary
        }
    }
}

/// A screen-sized rendering of a photo, made off the main thread without decoding the
/// full RAW and without writing any cache.
private struct PhotoPreview: View {
    let url: URL
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity).background(Color.black)
            } else if failed {
                Theme.surface.frame(height: 220).overlay { Text("Preview unavailable").foregroundStyle(Theme.secondary) }
            } else {
                Theme.surface.frame(height: 260).overlay { ProgressView() }
            }
        }
        .task(id: url) {
            let url = url
            let cg = await Task.detached { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2400
                ] as CFDictionary)
            }.value
            if let cg { image = UIImage(cgImage: cg) } else { failed = true }
        }
    }
}

/// A transcript as timed lines: tap one to play from there; the line being played is lit.
private struct TranscriptLines: View {
    let transcript: Transcript
    let playback: PlayerModel?
    /// Opens the recording's player at a line.
    let open: (TimeInterval) -> Void

    struct Line: Identifiable {
        let id: Int
        let start: TimeInterval
        let end: TimeInterval
        let text: String
    }

    private var lines: [Line] {
        var result: [Line] = []
        var words: [Transcript.Segment] = []
        func flush() {
            guard let first = words.first, let last = words.last else { return }
            result.append(Line(id: result.count, start: first.start, end: last.start + last.duration,
                               text: words.map(\.text).joined(separator: " ")))
            words.removeAll()
        }
        for segment in transcript.segments {
            words.append(segment)
            let ends = segment.text.last.map { ".?!".contains($0) } ?? false
            if ends || words.count >= 14 { flush() }
        }
        flush()
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines) { line in
                let current = (playback?.time ?? -1) >= line.start && (playback?.time ?? -1) < line.end
                Button {
                    guard let playback else { open(line.start); return }
                    playback.seek(to: line.start)
                    if !playback.isPlaying { playback.toggle() }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(CaptureScreen.clock(line.start)).font(Theme.mono(.caption)).foregroundStyle(Theme.tertiary)
                        Text(line.text).font(.body).foregroundStyle(current ? Theme.primary : Theme.secondary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .background(current ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A recording's waveform as a still picture, with its markers: a preview of what the player
/// plays, not a second player.
private struct WaveformPreview: View {
    let peaks: [Float]
    let markers: [TimeInterval]
    let duration: TimeInterval

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            guard !peaks.isEmpty else {
                context.fill(Path(CGRect(x: 0, y: mid - 1, width: size.width, height: 2)), with: .color(Theme.tertiary))
                return
            }
            let bar = size.width / CGFloat(peaks.count)
            for (i, peak) in peaks.enumerated() {
                let h = max(1.5, CGFloat(peak) * size.height)
                context.fill(Path(CGRect(x: CGFloat(i) * bar, y: mid - h / 2, width: max(1, bar * 0.7), height: h)),
                             with: .color(Theme.secondary))
            }
            guard duration > 0 else { return }
            for marker in markers {
                let x = size.width * CGFloat(marker / duration)
                context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(Theme.attention))
            }
        }
    }
}
