import ImageIO
import JackdawKit
import SwiftUI

/// The viewer's one way of writing a time: the date as the region writes it, and a 24-hour
/// clock time. Used in the title and in every row of the info panel.
enum ViewerTime {
    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
    }

    static func time(_ date: Date) -> String { Theme.clockTime(date) }

    static func full(_ date: Date) -> String { "\(Self.date(date)), \(time(date))" }
}

/// What a check found and what was read from the file, kept for the viewer's session: the
/// state of every item checked (small) and the full reports of the last few (bounded).
@MainActor @Observable
final class ViewerChecks {
    private(set) var states: [UUID: StateBadge.State] = [:]
    @ObservationIgnored private var reports = BoundedCache<UUID, VerificationReport>(countLimit: 24, costLimit: 1 << 30)
    /// Bumped when a report is kept, for views that show one.
    private(set) var reportsRevision = 0

    func state(_ id: UUID) -> StateBadge.State? { states[id] }
    func report(_ id: UUID) -> VerificationReport? { _ = reportsRevision; return reports.peek(id) }

    func keep(_ id: UUID, verdict: IntegrityVerdict, report: VerificationReport?) {
        states[id] = StateBadge.State(verdict)
        if let report {
            reports.insert(report, for: id, cost: 1)
            reportsRevision += 1
        }
    }

    /// The states as the viewer's filter groups them.
    var signatures: [UUID: GalleryFilter.Signature] {
        states.compactMapValues { state in
            switch state {
            case .intact: .intact
            case .altered, .unchecked, .changedBeforeSigning: .needsALook
            case .unknown: nil
            }
        }
    }
}

/// A request from the info panel to the page showing: play from a marker.
@MainActor @Observable
final class ViewerCommands {
    struct Seek: Equatable {
        var item: UUID
        var time: TimeInterval
        var token: Int
    }
    private(set) var seek: Seek?
    private var count = 0

    func seek(_ item: UUID, to time: TimeInterval) {
        count += 1
        seek = Seek(item: item, time: time, token: count)
    }
}

/// Swipe up on an item (or Details) for its facts: whether the signature checks out, when it
/// was taken and by which clock, who signed it, how it was made, where, and the notes,
/// witnesses and markers kept with it. Full details and the inspector are one tap away.
struct ViewerInfoPanel: View {
    let id: UUID
    let checks: ViewerChecks
    let commands: ViewerCommands
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var facts = Facts()
    @State private var witnesses: [(WitnessCountersignature, Witness.Verification)] = []
    @State private var signedNotes = 0
    @State private var inspecting = false
    @State private var path: [UUID] = []

    /// What was read from the file, off the main thread.
    struct Facts: Sendable {
        var photo: CaptureFacts.PhotoMetadata?
        var file: [(String, String)] = []
        var loaded = false
    }

    private var item: EvidenceItem? { model.items.first { $0.id == id } }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let item { content(item) } else { ContentUnavailableView("Item not found", systemImage: "questionmark") }
            }
            .background(Theme.ground)
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(for: UUID.self) { id in EvidenceDetailView(id: id) }
        }
        .task(id: id) { await load() }
        .sheet(isPresented: $inspecting) {
            if let item {
                let report = checks.report(item.id)
                ForensicInspectorView(
                    url: model.mediaURL(for: item), kind: item.kind,
                    initialDate: item.derivedFrom == nil ? item.createdAt : nil,
                    initialLocation: item.derivedFrom == nil ? item.location : nil,
                    expectedAudioChunkHashes: report.flatMap { $0.isIntact && !$0.signedAudioChunkHashes.isEmpty ? $0.signedAudioChunkHashes : nil }
                )
            }
        }
    }

    private func content(_ item: EvidenceItem) -> some View {
        ScrollView {
            VStack(spacing: Theme.Space.m) {
                signature(item)
                camera(item)
                place(item)
                if !item.notes.isEmpty || signedNotes > 0 || !witnesses.isEmpty { notes(item) }
                if let marks = item.markers, !marks.isEmpty { markers(marks, item: item) }
                HStack(spacing: Theme.Space.s) {
                    Button { path.append(item.id) } label: { Label("Full details", systemImage: "doc.text") }
                        .buttonStyle(PillButtonStyle(prominent: false))
                        .accessibilityIdentifier("info.details")
                    if item.kind != .log {
                        Button { inspecting = true } label: { Label("Inspect", systemImage: "viewfinder") }
                            .buttonStyle(PillButtonStyle(prominent: false))
                            .accessibilityIdentifier("info.inspect")
                    }
                }
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.vertical, Theme.Space.m)
        }
        .accessibilityIdentifier("info.panel")
    }

    // MARK: Cards

    private func signature(_ item: EvidenceItem) -> some View {
        let state = checks.state(item.id)
        let report = checks.report(item.id)
        return Card {
            HStack(spacing: Theme.Space.s) {
                Chip(Self.stateLabel(state), tone: Self.tone(state), surface: .content, mono: false)
                if item.derivedFrom != nil { Chip("Copy", symbol: "doc.on.doc", surface: .content, mono: false) }
                Spacer(minLength: 0)
            }
            Text(Self.stateLine(state, copy: item.derivedFrom != nil))
                .font(Theme.TypeScale.support).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            FactTable(rows: [
                ("Taken", ViewerTime.full(item.createdAt)),
                ("Clock", Self.clock(item).label),
                ("Signed by", report.flatMap { $0.commonName ?? $0.issuer } ?? (state == nil ? "Checking…" : "This iPhone's own key")),
            ] + Self.copyRows(item))
        }
    }

    private func camera(_ item: EvidenceItem) -> some View {
        let signed = checks.report(item.id).map { $0.isIntact ? $0.signedCaptureSettings : [:] } ?? [:]
        let all = CaptureFacts.camera(signed: signed, photo: facts.photo)
        let fromSignature = all.filter { $0.source == .signed }
        var fromFile = all.filter { $0.source != .signed }.map { ($0.label, $0.value) }
        fromFile.append(("Format", ItemFormat.label(item)))
        fromFile.append(("Size", ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file)))
        if let duration = item.duration { fromFile.append(("Length", CaptureScreen.clock(duration))) }
        // The file card's rows not already said above (pixels, codecs, the noise log's form).
        let said = Set(fromFile.map(\.0) + ["Pixels", "Focal length", "Lens", "Aperture", "GPS in file"])
        fromFile += facts.file.filter { !said.contains($0.0) }
        return Card {
            if !fromSignature.isEmpty {
                HStack { Eyebrow("Capture"); Spacer(); Eyebrow("signed") }
                FactTable(rows: fromSignature.map { ($0.label, $0.value) }, monoValues: true)
            }
            HStack { Eyebrow("File"); Spacer(); Eyebrow("read from the file") }
            FactTable(rows: fromFile, monoValues: true)
            if !facts.loaded { ProgressView().frame(maxWidth: .infinity) }
        }
    }

    private func place(_ item: EvidenceItem) -> some View {
        Card {
            HStack { Eyebrow("Place"); Spacer(); if item.location != nil, item.derivedFrom == nil { Eyebrow("signed") } }
            if item.derivedFrom != nil {
                Text("Not carried over to this copy.").font(Theme.TypeScale.body).foregroundStyle(Theme.secondary)
            } else if let location = item.location {
                let text = CaptureFacts.coordinates(latitude: location.latitude, longitude: location.longitude,
                                                    accuracy: location.horizontalAccuracy)
                HStack {
                    Text(text).font(Theme.TypeScale.data).foregroundStyle(Theme.primary).textSelection(.enabled)
                    Spacer(minLength: Theme.Space.s)
                    Button {
                        Clipboard.copy(String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"),
                                              location.latitude, location.longitude))
                    } label: {
                        Image(systemName: "doc.on.doc").foregroundStyle(Theme.secondary).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Copy coordinates")
                }
                if let altitude = location.altitude {
                    Text(String(format: "Altitude %.0f m", altitude)).font(Theme.TypeScale.support).foregroundStyle(Theme.secondary)
                }
            } else {
                Text("Not recorded.").font(Theme.TypeScale.body).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func notes(_ item: EvidenceItem) -> some View {
        Card {
            HStack { Eyebrow("Notes"); Spacer(); if signedNotes > 0 { Eyebrow(signedNotes == 1 ? "1 signed entry" : "\(signedNotes) signed entries") } }
            if !item.notes.isEmpty {
                Text(item.notes).font(Theme.TypeScale.body).foregroundStyle(Theme.primary).textSelection(.enabled)
            }
            ForEach(Array(witnesses.enumerated()), id: \.offset) { _, pair in
                let check = pair.1
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Image(systemName: check.valid ? "person.fill.checkmark" : "person.fill.xmark")
                        .foregroundStyle(check.valid ? Theme.intact : Theme.live).accessibilityHidden(true)
                    Text(check.statement.map { "Witnessed by \(check.witnessName), \(ViewerTime.full($0.witnessTime))" }
                         ?? "A countersignature that can't be read")
                        .font(Theme.TypeScale.body).foregroundStyle(Theme.primary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func markers(_ marks: [TimeInterval], item: EvidenceItem) -> some View {
        Card {
            HStack { Eyebrow("Markers"); Spacer(); Eyebrow("times signed") }
            VStack(spacing: 0) {
                ForEach(Array(marks.enumerated()), id: \.offset) { index, time in
                    Button {
                        commands.seek(item.id, to: time)
                        dismiss()
                    } label: {
                        HStack(spacing: Theme.Space.s) {
                            Image(systemName: "flag.fill").foregroundStyle(Theme.attention).accessibilityHidden(true)
                            Text(item.markerName(index).map { "\(index + 1) · \($0)" } ?? "Marker \(index + 1)")
                                .foregroundStyle(Theme.primary)
                            Spacer()
                            Text(CaptureScreen.clock(time)).font(Theme.TypeScale.data).foregroundStyle(Theme.secondary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Marker \(index + 1), at \(CaptureScreen.spoken(time))")
                    .accessibilityHint("Plays from here")
                    if index < marks.count - 1 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                }
            }
        }
    }

    // MARK: Words

    static func stateLabel(_ state: StateBadge.State?) -> String {
        switch state {
        case .intact: "Signature intact"
        case .altered: "Altered"
        case .unchecked: "Can't check"
        case .changedBeforeSigning: "Changed before signing"
        case .unknown, nil: "Checking"
        }
    }

    static func tone(_ state: StateBadge.State?) -> Chip.Tone {
        switch state {
        case .intact: .intact
        case .altered: .live
        case .unchecked, .changedBeforeSigning: .attention
        case .unknown, nil: .quiet
        }
    }

    static func stateLine(_ state: StateBadge.State?, copy: Bool) -> String {
        switch state {
        case .intact: copy ? "Unchanged since this copy was made and signed." : "Unchanged since it was signed on this iPhone."
        case .altered: "The file no longer matches what was signed."
        case .unchecked: "The check couldn't be made. That says nothing about whether the file changed."
        case .changedBeforeSigning: "The signature checks out, but the capture changed before it was signed."
        case .unknown, nil: "Checking the signature and the file's fingerprint on this iPhone…"
        }
    }

    /// Where the capture time came from: the custody log records a timestamp added later.
    static func clock(_ item: EvidenceItem) -> CaptureFacts.Clock {
        if item.signature.timestamped {
            return .trustedAtSigning(authority: item.signature.timestampAuthority.flatMap { URL(string: $0)?.host() })
        }
        return item.custody.contains { $0.action == .timestampedLater } ? .trustedLater : .phone
    }

    static func copyRows(_ item: EvidenceItem) -> [(String, String)] {
        guard let derived = item.derivedFrom else { return [] }
        return [("Copy of", String(derived.sourceSHA256.prefix(16)).uppercased()), ("Edit", derived.edit)]
    }

    // MARK: Loading

    private func load() async {
        guard let item else { return }
        let url = model.mediaURL(for: item)
        let kind = item.kind
        let rows = await MediaFacts.of(url: url, kind: kind)
        let metadata = kind == .photo ? await Task.detached(priority: .userInitiated) { Self.photoMetadata(url) }.value : nil
        facts = Facts(photo: metadata, file: rows, loaded: true)
        witnesses = await model.trust.witnesses(for: item)
        signedNotes = await model.trust.noteHistory(for: item)?.0.entries.count ?? 0
        // A report not kept (the item was checked earlier in a long session): read it again.
        if checks.report(item.id) == nil {
            let mime = item.mimeType, sha = item.sha256
            if let result = await IntegrityChecker.shared.inspect(url: url, mimeType: mime, expectedSHA256: sha) {
                checks.keep(item.id, verdict: result.verdict, report: result.report)
            }
        }
    }

    nonisolated static func photoMetadata(_ url: URL) -> CaptureFacts.PhotoMetadata? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let size = ScreenImage.pixelSize(source)
        return CaptureFacts.PhotoMetadata(
            pixelWidth: size == .zero ? nil : Int(size.width), pixelHeight: size == .zero ? nil : Int(size.height),
            fNumber: exif[kCGImagePropertyExifFNumber] as? Double,
            focalLength35mm: exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Int,
            focalLength: exif[kCGImagePropertyExifFocalLength] as? Double,
            exposureTime: exif[kCGImagePropertyExifExposureTime] as? Double,
            iso: (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first,
            whiteBalance: exif[kCGImagePropertyExifWhiteBalance] as? Int,
            lensModel: exif[kCGImagePropertyExifLensModel] as? String
        )
    }
}
