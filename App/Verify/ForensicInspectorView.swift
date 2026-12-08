import JackdawKit
import SwiftUI
import UIKit

/// Local forensic media inspector: deep EXIF/TIFF/IPTC/GPS metadata with anomaly checks,
/// Error Level Analysis (ELA), 2D high-frequency noise residual mapping, interactive
/// SunCalc shadow-azimuth protractor, video keyframe extraction, and WAV chunk checks.
struct ForensicInspectorView: View {
    let url: URL
    let kind: EvidenceItem.Kind
    var initialDate: Date?
    var initialLocation: CaptureLocation?
    var expectedAudioChunkHashes: [String]?

    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .metadata
    @State private var metadata: ForensicAnalyzer.ForensicMetadata?
    @State private var loadingMetadata = true

    // Visual forensics (photos)
    @State private var visualMode: VisualMode = .ela
    @State private var elaQuality: Double = 0.90
    @State private var elaMap: ForensicAnalyzer.ForensicImageMap?
    @State private var noiseMap: ForensicAnalyzer.ForensicImageMap?
    @State private var originalPreview: UIImage?
    @State private var computingVisual = false
    @State private var visualError: String?

    // Video keyframes
    @State private var keyframes: [ForensicAnalyzer.VideoKeyframe] = []
    @State private var loadingKeyframes = false
    @State private var shareKeyframeURL: URL?

    // Audio chunk integrity
    @State private var audioVerification: AcousticIntegrity.Verification?
    @State private var computedAudioChunks: [String] = []
    @State private var loadingAudio = false

    // Solar shadow verifier
    @State private var solarDate = Date()
    @State private var latitudeText = ""
    @State private var longitudeText = ""
    @State private var measuredShadowBearing: Double = 180.0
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
            .sheet(item: $shareKeyframeURL) { shareURL in
                ShareSheet(items: [shareURL])
            }
            .task {
                await loadMetadata()
                seedSolarDefaults()
            }
            .task(id: tab) {
                if tab == .analysis { await loadAnalysis() }
                if tab == .solar, kind == .photo, originalPreview == nil {
                    originalPreview = await loadPhotoPreview()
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
        }
    }

    @ViewBuilder private var photoAnalysis: some View {
        Card {
            HStack {
                Eyebrow("Pixel forensics")
                Spacer()
                if computingVisual { ProgressView().controlSize(.small) }
            }
            Picker("Map", selection: $visualMode) {
                ForEach(VisualMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if visualMode == .ela {
                HStack {
                    Text("Re-save quality")
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                    Spacer()
                    Picker("ELA quality", selection: $elaQuality) {
                        Text("75%").tag(0.75)
                        Text("90%").tag(0.90)
                        Text("95%").tag(0.95)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }
                .onChange(of: elaQuality) { _, _ in
                    Task { await computeELA() }
                }
            }

            if let image = displayedForensicImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel("\(visualMode.rawValue) forensic preview")
            } else if let visualError {
                Text(visualError).font(.footnote).foregroundStyle(Theme.live)
            } else {
                HStack {
                    ProgressView()
                    Text("Computing \(visualMode.rawValue) map…").font(.footnote).foregroundStyle(Theme.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            }

            if visualMode == .ela, let elaMap {
                FactTable(rows: [
                    ("Resolution", "\(elaMap.width) × \(elaMap.height)"),
                    ("Mean ELA intensity", String(format: "%.1f / 255", elaMap.meanIntensity)),
                    ("Peak raw delta", "\(elaMap.peakRawDifference)")
                ], monoValues: true)
            } else if visualMode == .noise, let noiseMap {
                FactTable(rows: [
                    ("Resolution", "\(noiseMap.width) × \(noiseMap.height)"),
                    ("Mean residual", String(format: "%.1f / 255", noiseMap.meanIntensity)),
                    ("Peak high-pass", "\(noiseMap.peakRawDifference)")
                ], monoValues: true)
            }

            Text("Forensic aid only: ELA and high-frequency noise maps expose local compression or smoothing differences, not a definitive proof of editing or AI generation. Re-compressed social media images often show uniform artifacts.")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var displayedForensicImage: UIImage? {
        switch visualMode {
        case .original: originalPreview
        case .ela: elaMap.flatMap { UIImage(data: $0.pngData) }
        case .noise: noiseMap.flatMap { UIImage(data: $0.pngData) }
        }
    }

    @ViewBuilder private var videoAnalysis: some View {
        Card {
            HStack {
                Eyebrow("Keyframes")
                Spacer()
                if loadingKeyframes { ProgressView().controlSize(.small) }
                else if !keyframes.isEmpty { Eyebrow("\(keyframes.count) frames") }
            }
            if keyframes.isEmpty && !loadingKeyframes {
                Text("Could not extract keyframes from this video.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            } else {
                ForEach(keyframes) { frame in
                    HStack(spacing: 12) {
                        if let ui = UIImage(data: frame.jpegData) {
                            Image(uiImage: ui)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 84, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Frame \(frame.id + 1) · \(CaptureScreen.clock(frame.timestampSeconds))")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.primary)
                            Text(frame.sha256.prefix(24).uppercased() + "…")
                                .font(Theme.mono(.caption2))
                                .foregroundStyle(Theme.secondary)
                            Text("\(frame.width) × \(frame.height)")
                                .font(.caption2)
                                .foregroundStyle(Theme.tertiary)
                        }
                        Spacer()
                        Button {
                            shareKeyframe(frame)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .frame(width: 36, height: 36)
                                .background(Theme.raised, in: Circle())
                        }
                        .accessibilityLabel("Share keyframe \(frame.id + 1)")
                    }
                    .padding(.vertical, 4)
                    if frame.id < keyframes.count - 1 {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                    }
                }
            }
            Text("Use individual keyframes and their SHA-256 digests to cross-check recycled clips or run reverse-image searches.")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
        }
    }

    @ViewBuilder private var audioAnalysis: some View {
        Card {
            HStack {
                Eyebrow("Acoustic integrity (5s PCM chunks)")
                Spacer()
                if loadingAudio { ProgressView().controlSize(.small) }
            }
            if let verification = audioVerification {
                switch verification {
                case .intact(let chunks):
                    Label("All \(chunks) PCM chunks match signed manifest hashes.", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.intact)
                case .tampered(let mismatched, let total):
                    Label("Mismatch in chunk(s) \(mismatched.map { "#\($0 + 1)" }.joined(separator: ", ")) of \(total).", systemImage: "xmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.live)
                case .chunkCountChanged(let expected, let actual):
                    Label("Chunk count changed: expected \(expected), found \(actual).", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.live)
                }
            } else if !computedAudioChunks.isEmpty {
                Text("Computed \(computedAudioChunks.count) raw PCM chunk hash\(computedAudioChunks.count == 1 ? "" : "es") (no signed chunk list in this file to compare against).")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            } else if !loadingAudio {
                Text("PCM chunk hashing applies to uncompressed WAV recordings.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            }

            if !computedAudioChunks.isEmpty {
                FactTable(
                    rows: computedAudioChunks.enumerated().map { index, hash in
                        let start = Int(Double(index) * AcousticIntegrity.defaultChunkSeconds)
                        let end = start + Int(AcousticIntegrity.defaultChunkSeconds)
                        return ("\(start)s–\(end)s", String(hash.prefix(20)).uppercased())
                    },
                    monoValues: true
                )
            }
        }
    }

    // MARK: - Solar Shadow Verifier Tab

    @ViewBuilder private var solarTab: some View {
        let lat = Double(latitudeText.replacingOccurrences(of: ",", with: "."))
        let lon = Double(longitudeText.replacingOccurrences(of: ",", with: "."))
        let sun = (lat != nil && lon != nil) ? SunCalc.position(at: solarDate, latitude: lat!, longitude: lon!) : nil
        let verdict = (lat != nil && lon != nil)
            ? SunCalc.verifyShadow(measuredBearing: measuredShadowBearing, at: solarDate, latitude: lat!, longitude: lon!)
            : nil

        Card {
            Eyebrow("Claimed time & place")
            DatePicker("Capture time (UTC/local)", selection: $solarDate)
                .font(.subheadline)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Latitude").font(.caption).foregroundStyle(Theme.secondary)
                    TextField("52.516275", text: $latitudeText)
                        .keyboardType(.numbersAndPunctuation)
                        .font(Theme.mono(.subheadline))
                        .padding(8)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Longitude").font(.caption).foregroundStyle(Theme.secondary)
                    TextField("13.377704", text: $longitudeText)
                        .keyboardType(.numbersAndPunctuation)
                        .font(Theme.mono(.subheadline))
                        .padding(8)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }

        if let sun, let verdict {
            Card {
                HStack {
                    Eyebrow("Solar geometry")
                    Spacer()
                    verdictPill(verdict)
                }
                FactTable(rows: [
                    ("Sun azimuth", String(format: "%.1f° (%@)", sun.azimuthDegrees, SunCalc.cardinalLabel(for: sun.azimuthDegrees))),
                    ("Sun altitude", String(format: "%.1f°", sun.altitudeDegrees)),
                    ("Expected shadow", String(format: "%.1f° (%@)", sun.shadowBearingDegrees, SunCalc.cardinalLabel(for: sun.shadowBearingDegrees))),
                    ("Shadow length", sun.shadowLengthRatio.map { String(format: "%.2f× object height", $0) } ?? "Sun below horizon"),
                    ("Measured shadow", String(format: "%.1f° (%@)", measuredShadowBearing, SunCalc.cardinalLabel(for: measuredShadowBearing)))
                ], monoValues: true)
                Text(verdict.summary)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(verdictColor(verdict))
            }

            Card {
                Eyebrow("Shadow protractor")
                ShadowProtractorCanvas(
                    image: originalPreview,
                    sunAzimuth: sun.azimuthDegrees,
                    expectedShadow: sun.shadowBearingDegrees,
                    measuredShadow: $measuredShadowBearing
                )
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Measured shadow bearing")
                            .font(.caption)
                            .foregroundStyle(Theme.secondary)
                        Spacer()
                        Text(String(format: "%.1f°", measuredShadowBearing))
                            .font(Theme.mono(.caption))
                            .foregroundStyle(Theme.attention)
                    }
                    Slider(value: $measuredShadowBearing, in: 0...359.5, step: 0.5)
                        .tint(Theme.attention)
                        .accessibilityLabel("Measured shadow bearing")
                }
                Text("Align the amber ray with the compass bearing of a visible ground shadow. Within ±1.5° is a strict match.")
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
            }
        } else {
            Card {
                Eyebrow("Solar geometry")
                Text("Enter decimal latitude and longitude above to compute expected solar altitude, azimuth, and shadow bearing.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    private func verdictColor(_ verdict: SunCalc.ShadowVerification) -> Color {
        switch verdict {
        case .match: Theme.intact
        case .close: Theme.attention
        case .mismatch, .sunBelowHorizon: Theme.live
        }
    }

    private func verdictPill(_ verdict: SunCalc.ShadowVerification) -> some View {
        let label: String = switch verdict {
        case .match: "MATCH"
        case .close: "CLOSE"
        case .mismatch: "MISMATCH"
        case .sunBelowHorizon: "NIGHT"
        }
        let color = verdictColor(verdict)
        return Text(label)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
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
        if let date = initialDate ?? metadata?.claimedDate {
            solarDate = date
        }
        if let loc = initialLocation {
            latitudeText = String(format: "%.6f", loc.latitude)
            longitudeText = String(format: "%.6f", loc.longitude)
            let sun = SunCalc.position(at: solarDate, latitude: loc.latitude, longitude: loc.longitude)
            measuredShadowBearing = (sun.shadowBearingDegrees * 2).rounded() / 2
        } else if let lat = metadata?.claimedLatitude, let lon = metadata?.claimedLongitude {
            latitudeText = String(format: "%.6f", lat)
            longitudeText = String(format: "%.6f", lon)
            let sun = SunCalc.position(at: solarDate, latitude: lat, longitude: lon)
            measuredShadowBearing = (sun.shadowBearingDegrees * 2).rounded() / 2
        }
    }

    private func loadAnalysis() async {
        switch kind {
        case .photo:
            if originalPreview == nil { originalPreview = await loadPhotoPreview() }
            if elaMap == nil { await computeELA() }
            if noiseMap == nil { await computeNoise() }
        case .video:
            guard keyframes.isEmpty, !loadingKeyframes else { return }
            loadingKeyframes = true
            keyframes = (try? await ForensicAnalyzer.extractKeyframes(from: url, maxCount: 8)) ?? []
            loadingKeyframes = false
        case .audio:
            guard computedAudioChunks.isEmpty, !loadingAudio else { return }
            loadingAudio = true
            let fileURL = url
            let expected = expectedAudioChunkHashes
            let result = await Task.detached(priority: .userInitiated) { () -> ([String], AcousticIntegrity.Verification?) in
                let hashes = (try? AcousticIntegrity.chunkHashes(ofWAVAt: fileURL)) ?? []
                let verification = expected.flatMap { hashes.isEmpty ? nil : (try? AcousticIntegrity.verify(wavAt: fileURL, expectedHashes: $0)) }
                return (hashes, verification)
            }.value
            computedAudioChunks = result.0
            audioVerification = result.1
            loadingAudio = false
        }
    }

    private func computeELA() async {
        computingVisual = true
        visualError = nil
        let fileURL = url
        let q = elaQuality
        do {
            elaMap = try await Task.detached(priority: .userInitiated) {
                try ForensicAnalyzer.errorLevelAnalysis(fileAt: fileURL, quality: q)
            }.value
        } catch {
            visualError = error.localizedDescription
        }
        computingVisual = false
    }

    private func computeNoise() async {
        let fileURL = url
        noiseMap = try? await Task.detached(priority: .userInitiated) {
            try ForensicAnalyzer.noiseResidualMap(fileAt: fileURL)
        }.value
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
        if (try? frame.jpegData.write(to: temp, options: .atomic)) != nil {
            shareKeyframeURL = temp
        }
    }
}

/// Interactive compass & shadow-ray overlay on top of a photo (or dark compass dial).
private struct ShadowProtractorCanvas: View {
    let image: UIImage?
    let sunAzimuth: Double
    let expectedShadow: Double
    @Binding var measuredShadow: Double

    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = min(geo.size.width, geo.size.height) * 0.42
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(0.45)
                } else {
                    Color.black
                }

                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let r = min(size.width, size.height) * 0.42

                    // Compass ring
                    let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                    ctx.stroke(circle, with: .color(.white.opacity(0.35)), lineWidth: 1)

                    // Helper to map compass bearing (0° = top/North, clockwise) to screen point
                    func point(bearing: Double, length: CGFloat) -> CGPoint {
                        let rad = (bearing - 90.0) * .pi / 180.0
                        return CGPoint(x: c.x + cos(rad) * length, y: c.y + sin(rad) * length)
                    }

                    // Sun vector (dashed white)
                    var sunPath = Path()
                    sunPath.move(to: c)
                    sunPath.addLine(to: point(bearing: sunAzimuth, length: r * 0.85))
                    ctx.stroke(sunPath, with: .color(.white.opacity(0.65)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))

                    // Expected shadow bearing (green)
                    var expectedPath = Path()
                    expectedPath.move(to: c)
                    expectedPath.addLine(to: point(bearing: expectedShadow, length: r))
                    ctx.stroke(expectedPath, with: .color(Theme.intact), lineWidth: 2)

                    // Measured shadow bearing (amber, interactive)
                    var measuredPath = Path()
                    measuredPath.move(to: c)
                    measuredPath.addLine(to: point(bearing: measuredShadow, length: r))
                    ctx.stroke(measuredPath, with: .color(Theme.attention), lineWidth: 3)

                    let tip = point(bearing: measuredShadow, length: r)
                    let knob = Path(ellipseIn: CGRect(x: tip.x - 6, y: tip.y - 6, width: 12, height: 12))
                    ctx.fill(knob, with: .color(Theme.attention))
                }
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let dx = value.location.x - center.x
                    let dy = value.location.y - center.y
                    var deg = atan2(dy, dx) * 180.0 / .pi + 90.0
                    if deg < 0 { deg += 360 }
                    measuredShadow = (deg * 2).rounded() / 2
                })

                // Cardinal markers
                Text("N").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(.white)
                    .position(x: center.x, y: center.y - radius - 10)
                Text("S").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Theme.secondary)
                    .position(x: center.x, y: center.y + radius + 10)
                Text("E").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Theme.secondary)
                    .position(x: center.x + radius + 10, y: center.y)
                Text("W").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Theme.secondary)
                    .position(x: center.x - radius - 10, y: center.y)
            }
        }
    }
}
