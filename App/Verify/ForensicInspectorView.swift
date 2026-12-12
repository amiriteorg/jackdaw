import ImageIO
import JackdawKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Local forensic media inspector: deep EXIF/TIFF/IPTC/GPS metadata with anomaly checks,
/// Error Level Analysis (ELA), 2D high-frequency noise residual mapping, a solar shadow
/// check, evenly spaced video frames with 2-second segment checks, and WAV chunk checks.
struct ForensicInspectorView: View {
    let url: URL
    let kind: EvidenceItem.Kind
    var initialDate: Date?
    var initialLocation: CaptureLocation?
    /// Chunk hashes read from a manifest whose signature checks out; nil when there are none.
    var expectedAudioChunkHashes: [String]?

    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .metadata
    @State private var metadata: ForensicAnalyzer.ForensicMetadata?
    @State private var loadingMetadata = true

    // Visual forensics (photos)
    @State private var visualMode: VisualMode = .ela
    @State private var elaQuality: Double = 0.90
    @State private var isJPEG: Bool?
    @State private var elaMap: ForensicAnalyzer.ForensicImageMap?
    /// The re-save quality `elaMap` was made at.
    @State private var elaMapQuality: Double?
    @State private var elaImage: UIImage?
    @State private var elaError: String?
    @State private var computingELA = false
    @State private var noiseMap: ForensicAnalyzer.ForensicImageMap?
    @State private var noiseImage: UIImage?
    @State private var noiseError: String?
    @State private var originalPreview: UIImage?
    @State private var previewFailed = false

    // Video frames
    @State private var keyframes: [ForensicAnalyzer.VideoKeyframe] = []
    @State private var keyframeImages: [Int: UIImage] = [:]
    @State private var loadingKeyframes = false
    @State private var shareKeyframeURL: URL?

    // Audio chunk integrity
    @State private var audioVerification: AcousticIntegrity.Verification?
    @State private var computedAudioChunks: [String] = []
    @State private var loadingAudio = false

    // Solar shadow check
    @State private var solarDate = Date()
    @State private var solarZone = TimeZone.current
    @State private var zoneUnknown = false
    @State private var latitudeText = ""
    @State private var longitudeText = ""
    /// nil until the user sets it: no verdict before a measurement.
    @State private var measuredShadowBearing: Double?
    @State private var solarSeeded = false

    enum Tab: String, CaseIterable, Identifiable {
        case metadata = "Metadata"
        case analysis = "Analysis"
        case solar = "Solar"
        var id: String { rawValue }
    }

    enum VisualMode: String, CaseIterable, Identifiable {
        case original = "Original"
        case ela = "ELA"
        case noise = "Noise"
        var id: String { rawValue }
    }

    /// What the ELA task depends on; a change cancels the run in flight.
    private struct ELARequest: Equatable {
        var tab: Tab
        var quality: Double
        var isJPEG: Bool?
    }

    private var availableTabs: [Tab] {
        kind == .audio ? [.metadata, .analysis] : Tab.allCases
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Inspector section", selection: $tab) {
                    ForEach(availableTabs) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.ground)

                ScrollView {
                    VStack(spacing: 14) {
                        switch tab {
                        case .metadata: metadataTab
                        case .analysis: analysisTab
                        case .solar: solarTab
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(Theme.ground)
            .navigationTitle("Forensic inspector")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $shareKeyframeURL, onDismiss: removeSharedKeyframe) { shareURL in
                ShareSheet(items: [shareURL])
            }
            .task {
                await loadMetadata()
                seedSolarDefaults()
            }
            // Structured tasks: SwiftUI cancels them when the tab changes or the sheet closes,
            // and a cancelled run never writes its result.
            .task(id: tab) {
                if tab == .analysis { await loadAnalysis() }
            }
            .task(id: ELARequest(tab: tab, quality: elaQuality, isJPEG: isJPEG)) {
                if tab == .analysis, kind == .photo, isJPEG == true, elaMapQuality != elaQuality {
                    await computeELA(quality: elaQuality)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Metadata Tab

    @ViewBuilder private var metadataTab: some View {
        if loadingMetadata {
            Card {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Inspecting file metadata…").font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
        } else if let metadata {
            if !metadata.warnings.isEmpty {
                Card {
                    HStack {
                        Eyebrow("Anomalies")
                        Spacer()
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attention)
                            .accessibilityHidden(true)
                    }
                    ForEach(metadata.warnings, id: \.self) { warning in
                        Text(warning)
                            .font(.footnote)
                            .foregroundStyle(Theme.attention)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if metadata.sections.isEmpty {
                Card {
                    Eyebrow("Metadata")
                    Text("No EXIF, TIFF, IPTC or container metadata tags were found in this file. That is expected for stripped copies or raw PCM audio.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                }
            } else {
                ForEach(metadata.sections, id: \.title) { section in
                    Card {
                        Eyebrow(section.title)
                        FactTable(rows: section.rows.map { ($0.key, $0.value) }, monoValues: true)
                    }
                }
            }
        }
    }

    // MARK: - Analysis Tab

    @ViewBuilder private var analysisTab: some View {
        switch kind {
        case .photo:
            photoAnalysis
        case .video:
            videoAnalysis
        case .audio:
            audioAnalysis
        case .log:
            // A noise log is a document the app drew: there is no picture or sound to analyse.
            EmptyView()
        }
    }

    private var visualModes: [VisualMode] {
        isJPEG == false ? [.original, .noise] : VisualMode.allCases
    }

    @ViewBuilder private var photoAnalysis: some View {
        Card {
            HStack {
                Eyebrow("Pixel forensics")
                Spacer()
                if computingELA && visualMode == .ela { ProgressView().controlSize(.small) }
            }
            Picker("Map", selection: $visualMode) {
                ForEach(visualModes) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if visualMode == .ela {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Re-save quality")
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                    Picker("Re-save quality", selection: $elaQuality) {
                        Text("75%").tag(0.75)
                        Text("90%").tag(0.90)
                        Text("95%").tag(0.95)
                    }
                    .pickerStyle(.segmented)
                }
            }

            visualContent

            if visualMode == .ela, let elaMap {
                FactTable(rows: [
                    ("Analysed at", "\(elaMap.analysedWidth) × \(elaMap.analysedHeight)"),
                    ("Mean ELA intensity", String(format: "%.1f / 255", elaMap.meanIntensity)),
                    ("Peak raw delta", "\(elaMap.peakRawDifference)")
                ], monoValues: true)
            } else if visualMode == .noise, let noiseMap {
                FactTable(rows: [
                    ("Analysed at", "\(noiseMap.analysedWidth) × \(noiseMap.analysedHeight)"),
                    ("Mean residual", String(format: "%.1f / 255", noiseMap.meanIntensity)),
                    ("Peak high-pass", "\(noiseMap.peakRawDifference)")
                ], monoValues: true)
            }

            Text("Forensic aid only: ELA and high-frequency noise maps expose local compression or smoothing differences, not proof of editing or AI generation. Re-compressed social media images often show uniform artifacts. Each map pixel shows the strongest response in the area it covers.")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var visualContent: some View {
        let (image, error): (UIImage?, String?) = switch visualMode {
        case .original: (originalPreview, previewFailed ? "This file couldn't be read as an image." : nil)
        case .ela: (elaImage, elaError)
        case .noise: (noiseImage, noiseError)
        }
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("\(visualMode.rawValue) map of the photo")
        } else if let error {
            Text(error).font(.footnote).foregroundStyle(Theme.live)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack {
                ProgressView()
                Text("Computing \(visualMode.rawValue) map…").font(.footnote).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 160)
        }
    }

    @ViewBuilder private var videoAnalysis: some View {
        Card {
            HStack {
                Eyebrow("Frames")
                Spacer()
                if loadingKeyframes { ProgressView().controlSize(.small) }
                else if !keyframes.isEmpty { Eyebrow("\(keyframes.count) frames") }
            }
            if keyframes.isEmpty && !loadingKeyframes {
                Text("Could not extract frames from this video.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            } else {
                ForEach(keyframes) { frame in
                    HStack(spacing: 12) {
                        if let ui = keyframeImages[frame.id] {
                            Image(uiImage: ui)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 84, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Frame \(frame.id + 1) · \(CaptureScreen.clock(frame.timestampSeconds))")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.primary)
                            Text(frame.sha256.prefix(24).uppercased() + "…")
                                .font(Theme.mono(.caption2))
                                .foregroundStyle(Theme.secondary)
                                .accessibilityLabel("SHA-256 begins \(frame.sha256.prefix(8).uppercased())")
                            Text("\(frame.width) × \(frame.height)")
                                .font(.caption2)
                                .foregroundStyle(Theme.tertiary)
                        }
                        Spacer()
                        Button {
                            shareKeyframe(frame)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .frame(width: 44, height: 44)
                                .background(Theme.raised, in: Circle())
                        }
                        .accessibilityLabel("Share frame \(frame.id + 1)")
                    }
                    .padding(.vertical, 4)
                    if frame.id < keyframes.count - 1 {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                    }
                }
            }
            Text("Evenly spaced frames, for reverse-image searches and for citing a moment. Each SHA-256 identifies this exported JPEG only; another export of the same moment gives a different hash.")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        VideoSegmentsCard(url: url)
    }

    /// Spans listed before the rest are summed up; a long recording has hundreds.
    private static let listedSpans = 60

    @ViewBuilder private var audioAnalysis: some View {
        Card {
            HStack {
                Eyebrow("Acoustic integrity (5 s PCM spans)")
                Spacer()
                if loadingAudio { ProgressView().controlSize(.small) }
            }
            if let verification = audioVerification {
                switch verification {
                case .intact(let chunks):
                    Label("All \(chunks) spans match the hashes signed in this file's Content Credentials.", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.intact)
                case .tampered(let mismatched, let total):
                    Label("Changed span\(mismatched.count == 1 ? "" : "s"): \(mismatched.map { "#\($0 + 1)" }.joined(separator: ", ")) of \(total).", systemImage: "xmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.live)
                case .chunkCountChanged(let expected, let actual):
                    Label("Length changed: \(expected) spans signed, \(actual) found.", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.live)
                }
            } else if !computedAudioChunks.isEmpty {
                Text("Computed \(computedAudioChunks.count) raw PCM span hash\(computedAudioChunks.count == 1 ? "" : "es"). There are no verified signed hashes to compare them with.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            } else if !loadingAudio {
                Text("PCM span hashing applies to uncompressed WAV recordings.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            }

            if !computedAudioChunks.isEmpty {
                FactTable(
                    rows: computedAudioChunks.prefix(Self.listedSpans).enumerated().map { index, hash in
                        let start = Double(index) * AcousticIntegrity.defaultChunkSeconds
                        let label = index == computedAudioChunks.count - 1
                            ? "From \(CaptureScreen.clock(start))"
                            : "\(CaptureScreen.clock(start))–\(CaptureScreen.clock(start + AcousticIntegrity.defaultChunkSeconds))"
                        return (label, String(hash.prefix(20)).uppercased())
                    },
                    monoValues: true
                )
                if computedAudioChunks.count > Self.listedSpans {
                    Text("And \(computedAudioChunks.count - Self.listedSpans) more spans.")
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    // MARK: - Solar Shadow Tab

    private func coordinate(_ text: String, limit: Double) -> Double? {
        guard let value = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              value.isFinite, abs(value) <= limit else { return nil }
        return value
    }

    @ViewBuilder private var solarTab: some View {
        let lat = coordinate(latitudeText, limit: 90)
        let lon = coordinate(longitudeText, limit: 180)
        let place = lat.flatMap { lat in lon.map { (lat, $0) } }
        let sun = place.map { SunCalc.position(at: solarDate, latitude: $0.0, longitude: $0.1) }

        Card {
            Eyebrow("Claimed time & place")
            DatePicker("Capture time (\(solarZone.abbreviation(for: solarDate) ?? solarZone.identifier))", selection: $solarDate)
                .font(.subheadline)
                .environment(\.timeZone, solarZone)
            if zoneUnknown {
                Text("The file gives a time without a time zone. It is shown as written; set it to the local time where the photo was taken.")
                    .font(.caption)
                    .foregroundStyle(Theme.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                coordinateField("Latitude", placeholder: "52.516275", text: $latitudeText, valid: lat != nil)
                coordinateField("Longitude", placeholder: "13.377704", text: $longitudeText, valid: lon != nil)
            }
        }

        if let sun, let place {
            let verdict = measuredShadowBearing.map {
                SunCalc.verifyShadow(measuredBearing: $0, at: solarDate, latitude: place.0, longitude: place.1)
            }
            Card {
                HStack {
                    Eyebrow("Solar geometry")
                    Spacer()
                    if let verdict { verdictPill(verdict) }
                }
                FactTable(rows: [
                    ("Sun azimuth", String(format: "%.1f° (%@)", sun.azimuthDegrees, SunCalc.cardinalLabel(for: sun.azimuthDegrees))),
                    ("Sun altitude", String(format: "%.1f°", sun.altitudeDegrees)),
                    ("Expected shadow", String(format: "%.1f° (%@)", sun.shadowBearingDegrees, SunCalc.cardinalLabel(for: sun.shadowBearingDegrees))),
                    ("Shadow length", sun.shadowLengthRatio.map { String(format: "%.2f× object height", $0) } ?? "Sun below horizon"),
                    ("Measured shadow", measuredShadowBearing.map { String(format: "%.0f° (%@)", $0, SunCalc.cardinalLabel(for: $0)) } ?? "Not set")
                ], monoValues: true)
                Text(verdict?.summary ?? "Set the shadow's bearing below to compare it with the sun.")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(verdict.map(verdictColor) ?? Theme.secondary)
            }

            Card {
                Eyebrow("Shadow bearing")
                ShadowCompass(
                    sunAzimuth: sun.azimuthDegrees,
                    expectedShadow: sun.shadowBearingDegrees,
                    measuredShadow: $measuredShadowBearing
                )
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Measured shadow bearing")
                            .font(.caption)
                            .foregroundStyle(Theme.secondary)
                        Spacer()
                        Text(measuredShadowBearing.map { String(format: "%.0f°", $0) } ?? "—")
                            .font(Theme.mono(.caption))
                            .foregroundStyle(Theme.attention)
                    }
                    Slider(value: Binding(
                        get: { measuredShadowBearing ?? sun.shadowBearingDegrees },
                        set: { measuredShadowBearing = ($0).rounded() }
                    ), in: 0...359, step: 1)
                    .tint(Theme.attention)
                    .accessibilityLabel("Measured shadow bearing")
                    .accessibilityValue(measuredShadowBearing.map {
                        "\(Int($0)) degrees, \(SunCalc.cardinalLabel(for: $0))"
                    } ?? "Not set")
                }
                Text("North is up on this dial; it is a compass, not the photo. Find the compass bearing a vertical object's shadow points along (at the scene, or from a map of it) and set it here. Within ±5° is consistent: a hand measurement can't be more exact.")
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Card {
                Eyebrow("Solar geometry")
                Text("Enter decimal latitude (−90 to 90) and longitude (−180 to 180) above to compute the sun's position and the expected shadow bearing.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    private func coordinateField(_ title: String, placeholder: String, text: Binding<String>, valid: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Theme.secondary)
            TextField(placeholder, text: text)
                .keyboardType(.numbersAndPunctuation)
                .font(Theme.mono(.subheadline))
                .padding(8)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    if !valid && !text.wrappedValue.isEmpty {
                        RoundedRectangle(cornerRadius: 8).stroke(Theme.live, lineWidth: 1)
                    }
                }
                .accessibilityLabel(title)
                .accessibilityHint(!valid && !text.wrappedValue.isEmpty ? "Out of range" : "")
        }
    }

    private func verdictColor(_ verdict: SunCalc.ShadowVerification) -> Color {
        switch verdict {
        case .match: Theme.intact
        case .close, .indeterminate: Theme.attention
        case .mismatch, .sunBelowHorizon: Theme.live
        }
    }

    private func verdictPill(_ verdict: SunCalc.ShadowVerification) -> some View {
        let label: String = switch verdict {
        case .match: "CONSISTENT"
        case .close: "ROUGHLY"
        case .mismatch: "INCONSISTENT"
        case .sunBelowHorizon: "NIGHT"
        case .indeterminate: "OVERHEAD"
        }
        let color = verdictColor(verdict)
        return Text(label)
            .font(.caption2.weight(.bold).monospaced())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.16), in: Capsule())
    }

    // MARK: - Loading

    private func loadMetadata() async {
        loadingMetadata = true
        metadata = await ForensicAnalyzer.extractMetadata(from: url)
        loadingMetadata = false
    }

    private func seedSolarDefaults() {
        guard !solarSeeded else { return }
        solarSeeded = true
        if let date = initialDate {
            solarDate = date
        } else if let claimed = metadata?.claimedDate {
            solarDate = claimed
            if metadata?.claimedDateZoneKnown == false {
                // The time was read as if UTC; show it in UTC so it reads as written.
                solarZone = TimeZone(identifier: "UTC") ?? .current
                zoneUnknown = true
            }
        }
        // Never overwrite coordinates the user typed while the metadata loaded.
        guard latitudeText.isEmpty, longitudeText.isEmpty else { return }
        if let loc = initialLocation {
            latitudeText = String(format: "%.6f", loc.latitude)
            longitudeText = String(format: "%.6f", loc.longitude)
        } else if let lat = metadata?.claimedLatitude, let lon = metadata?.claimedLongitude {
            latitudeText = String(format: "%.6f", lat)
            longitudeText = String(format: "%.6f", lon)
        }
    }

    private func loadAnalysis() async {
        switch kind {
        case .photo:
            let fileURL = url
            if isJPEG == nil {
                let jpeg = await Task.detached(priority: .userInitiated) { () -> Bool in
                    guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else { return false }
                    return (CGImageSourceGetType(source) as String?) == UTType.jpeg.identifier
                }.value
                guard !Task.isCancelled else { return }
                isJPEG = jpeg
                if !jpeg, visualMode == .ela { visualMode = .noise }
            }
            if originalPreview == nil, !previewFailed {
                let preview = await loadPhotoPreview()
                guard !Task.isCancelled else { return }
                originalPreview = preview
                previewFailed = preview == nil
            }
            if noiseMap == nil, noiseError == nil {
                do {
                    let map = try await Task.detached(priority: .userInitiated) {
                        try ForensicAnalyzer.noiseResidualMap(fileAt: fileURL)
                    }.value
                    guard !Task.isCancelled else { return }
                    noiseMap = map
                    noiseImage = Self.upright(map)
                } catch {
                    guard !Task.isCancelled else { return }
                    noiseError = error.localizedDescription
                }
            }
        case .video:
            guard keyframes.isEmpty, !loadingKeyframes else { return }
            loadingKeyframes = true
            defer { loadingKeyframes = false }
            let frames = (try? await ForensicAnalyzer.extractKeyframes(from: url, maxCount: 8)) ?? []
            guard !Task.isCancelled else { return }
            keyframes = frames
            keyframeImages = Dictionary(uniqueKeysWithValues: frames.compactMap { frame in
                UIImage(data: frame.jpegData).map { (frame.id, $0) }
            })
        case .audio:
            guard computedAudioChunks.isEmpty, !loadingAudio else { return }
            loadingAudio = true
            defer { loadingAudio = false }
            let fileURL = url
            let hashes = await Task.detached(priority: .userInitiated) {
                (try? AcousticIntegrity.chunkHashes(ofWAVAt: fileURL)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            computedAudioChunks = hashes
            if let expected = expectedAudioChunkHashes, !hashes.isEmpty {
                audioVerification = AcousticIntegrity.compare(hashes, to: expected)
            }
        case .log:
            break
        }
    }

    private func computeELA(quality: Double) async {
        computingELA = true
        defer { computingELA = false }
        elaError = nil
        let fileURL = url
        do {
            let map = try await Task.detached(priority: .userInitiated) {
                try ForensicAnalyzer.errorLevelAnalysis(fileAt: fileURL, quality: quality)
            }.value
            // A newer quality or a closed sheet cancelled this run: its result is stale.
            guard !Task.isCancelled else { return }
            elaMap = map
            elaMapQuality = quality
            elaImage = Self.upright(map)
        } catch {
            guard !Task.isCancelled else { return }
            elaError = error.localizedDescription
        }
    }

    /// The map turned the way the photo is shown; the analysis runs on the stored pixels.
    private static func upright(_ map: ForensicAnalyzer.ForensicImageMap) -> UIImage? {
        guard let image = UIImage(data: map.pngData)?.cgImage else { return nil }
        let orientation: UIImage.Orientation = switch map.orientation {
        case 2: .upMirrored
        case 3: .down
        case 4: .downMirrored
        case 5: .leftMirrored
        case 6: .right
        case 7: .rightMirrored
        case 8: .left
        default: .up
        }
        return UIImage(cgImage: image, scale: 1, orientation: orientation)
    }

    private func loadPhotoPreview() async -> UIImage? {
        let fileURL = url
        return await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 1024
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }

    private func shareKeyframe(_ frame: ForensicAnalyzer.VideoKeyframe) {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-keyframe-\(frame.id + 1)-\(frame.sha256.prefix(8)).jpg")
        if (try? frame.jpegData.write(to: temp, options: [.atomic, .completeFileProtection])) != nil {
            shareKeyframeURL = temp
        }
    }

    /// The frame was a copy for the share sheet only; don't leave it in temporary storage.
    private func removeSharedKeyframe() {
        let temp = FileManager.default.temporaryDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix("export-keyframe-") {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

/// A north-up compass: the sun's direction, the expected shadow, and the measured shadow,
/// which can be dragged.
private struct ShadowCompass: View {
    let sunAzimuth: Double
    let expectedShadow: Double
    @Binding var measuredShadow: Double?

    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = min(geo.size.width, geo.size.height) * 0.42
            ZStack {
                Color.black

                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let r = min(size.width, size.height) * 0.42

                    let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                    ctx.stroke(circle, with: .color(.white.opacity(0.35)), lineWidth: 1)

                    // Compass bearing (0° = up/North, clockwise) to a point on screen.
                    func point(bearing: Double, length: CGFloat) -> CGPoint {
                        let rad = (bearing - 90.0) * .pi / 180.0
                        return CGPoint(x: c.x + cos(rad) * length, y: c.y + sin(rad) * length)
                    }

                    var sunPath = Path()
                    sunPath.move(to: c)
                    sunPath.addLine(to: point(bearing: sunAzimuth, length: r * 0.85))
                    ctx.stroke(sunPath, with: .color(.white.opacity(0.65)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))

                    var expectedPath = Path()
                    expectedPath.move(to: c)
                    expectedPath.addLine(to: point(bearing: expectedShadow, length: r))
                    ctx.stroke(expectedPath, with: .color(Theme.intact), lineWidth: 2)

                    if let measuredShadow {
                        var measuredPath = Path()
                        measuredPath.move(to: c)
                        measuredPath.addLine(to: point(bearing: measuredShadow, length: r))
                        ctx.stroke(measuredPath, with: .color(Theme.attention), lineWidth: 3)
                        let tip = point(bearing: measuredShadow, length: r)
                        ctx.fill(Path(ellipseIn: CGRect(x: tip.x - 6, y: tip.y - 6, width: 12, height: 12)), with: .color(Theme.attention))
                    }
                }
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let dx = value.location.x - center.x
                    let dy = value.location.y - center.y
                    var deg = atan2(dy, dx) * 180.0 / .pi + 90.0
                    if deg < 0 { deg += 360 }
                    measuredShadow = deg.rounded().truncatingRemainder(dividingBy: 360)
                })

                Text("N").font(.caption2.weight(.bold).monospaced()).foregroundStyle(.white)
                    .position(x: center.x, y: center.y - radius - 10)
                Text("S").font(.caption2.weight(.bold).monospaced()).foregroundStyle(Theme.secondary)
                    .position(x: center.x, y: center.y + radius + 10)
                Text("E").font(.caption2.weight(.bold).monospaced()).foregroundStyle(Theme.secondary)
                    .position(x: center.x + radius + 10, y: center.y)
                Text("W").font(.caption2.weight(.bold).monospaced()).foregroundStyle(Theme.secondary)
                    .position(x: center.x - radius - 10, y: center.y)
            }
        }
    }
}
