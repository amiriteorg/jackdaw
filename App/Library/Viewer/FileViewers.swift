import Charts
import JackdawKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// PDFKit's own view: zoom, scroll and VoiceOver reading come with it. Proof reports and
/// PDFs opened in Verify. The document is parsed off the main thread.
struct PDFKitView: View {
    enum Source: Sendable {
        case data(Data)
        case url(URL)
    }
    let source: Source
    @State private var document: UncheckedBox<PDFDocument>?
    @State private var failed = false

    var body: some View {
        Group {
            if let document {
                PDFRepresentable(document: document.value)
            } else if failed {
                ContentUnavailableView("This PDF can't be opened", systemImage: "doc.questionmark")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            let source = source
            let parsed = await Task.detached(priority: .userInitiated) { () -> UncheckedBox<PDFDocument>? in
                let document: PDFDocument? = switch source {
                case .data(let data): PDFDocument(data: data)
                case .url(let url): PDFDocument(url: url)
                }
                return document.map(UncheckedBox.init)
            }.value
            document = parsed
            failed = parsed == nil
        }
    }
}

private struct PDFRepresentable: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = UIColor(Theme.ground)
        view.accessibilityIdentifier = "pdf.view"
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

/// Carries a value that isn't Sendable (a PDFDocument made on another thread and only read
/// after) across to the main actor.
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// A noise log as a native chart, read from the readings inside the signed file (its JSON
/// block, or its CSV block): Leq and Lmax over time, the clip threshold, clips and marks.
/// Touch and drag to read any second.
struct NoiseLogChartView: View {
    let url: URL
    @State private var data: NoiseLogChartData?
    @State private var failed = false
    @State private var selected: Double?

    var body: some View {
        Card {
            HStack {
                Eyebrow("Noise log")
                Spacer()
                if let data { Eyebrow("read from the signed file (\(data.source.rawValue))") }
            }
            if let data {
                readout(data)
                chart(data).frame(height: 220)
                if let log = data.log {
                    FactTable(rows: NoiseLogPreview.rows(log), monoValues: true)
                }
                Text(NoiseLog.approximateNote).font(Theme.TypeScale.support).foregroundStyle(Theme.secondary)
            } else if failed {
                Text("The readings couldn't be read from this file.").font(Theme.TypeScale.support).foregroundStyle(Theme.attention)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 220)
            }
        }
        .task(id: url) {
            let url = url
            data = await Task.detached(priority: .userInitiated) {
                (try? Data(contentsOf: url)).flatMap(NoiseLogChartData.read(svg:))
            }.value
            failed = data == nil
        }
    }

    private func readout(_ data: NoiseLogChartData) -> some View {
        let reading = selected.flatMap { data.reading(nearest: $0) }
        let start = data.log?.startedAt
        return HStack(spacing: Theme.Space.m) {
            if let reading {
                Text(start.map { ViewerTime.time($0.addingTimeInterval(Double(reading.second))) } ?? "\(reading.second) s")
                    .foregroundStyle(Theme.secondary)
                Text(String(format: "Leq %.1f", reading.leq)).foregroundStyle(Theme.primary)
                Text(String(format: "Lmax %.1f dBA", reading.lmax)).foregroundStyle(Theme.secondary)
            } else {
                Text("Touch the chart to read a second").font(Theme.TypeScale.support).foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 0)
        }
        .font(Theme.TypeScale.data)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("log.readout")
    }

    private func chart(_ data: NoiseLogChartData) -> some View {
        let points = data.points(count: 240)
        let range = data.levelRange()
        let log = data.log
        return Chart {
            if let log {
                ForEach(Array(log.clips.enumerated()), id: \.offset) { _, clip in
                    RectangleMark(xStart: .value("Clip start", clip.start), xEnd: .value("Clip end", clip.start + clip.seconds))
                        .foregroundStyle(Theme.live.opacity(0.18))
                }
                if let threshold = log.threshold {
                    RuleMark(y: .value("Clip threshold", threshold))
                        .foregroundStyle(Theme.attention)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                }
                ForEach(Array(log.markers.enumerated()), id: \.offset) { _, mark in
                    RuleMark(x: .value("Mark", mark))
                        .foregroundStyle(Theme.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }
            }
            ForEach(points, id: \.second) { point in
                LineMark(x: .value("Second", Double(point.second)), y: .value("dBA", point.lmax), series: .value("Level", "Lmax"))
                    .foregroundStyle(Theme.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                LineMark(x: .value("Second", Double(point.second)), y: .value("dBA", point.leq), series: .value("Level", "Leq"))
                    .foregroundStyle(Theme.primary)
                    .lineStyle(StrokeStyle(lineWidth: 1.6))
            }
            if let selected, let reading = data.reading(nearest: selected) {
                RuleMark(x: .value("Selected", Double(reading.second)))
                    .foregroundStyle(Theme.eye)
                PointMark(x: .value("Second", Double(reading.second)), y: .value("dBA", reading.leq))
                    .foregroundStyle(Theme.eye)
            }
        }
        .chartYScale(domain: range)
        // Touch and drag anywhere on the plot to read a second. A drag that starts at once
        // keeps the viewer's pager from taking it.
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        guard let plot = proxy.plotFrame else { return }
                        let x = value.location.x - geo[plot].origin.x
                        if let second: Double = proxy.value(atX: x) { selected = second }
                    })
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Theme.hairline)
                AxisValueLabel {
                    if let second = value.as(Double.self) { Text(CaptureScreen.clock(second)) }
                }
                .foregroundStyle(Theme.secondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Theme.hairline)
                AxisValueLabel().foregroundStyle(Theme.secondary)
            }
        }
        .accessibilityLabel("Sound level over time")
        .accessibilityIdentifier("log.chart")
    }
}

/// A file opened in Verify, shown when the app can show it: photos, video, sound, PDFs and
/// noise logs. Nothing is copied into the library.
struct FileViewer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    enum Kind { case photo, video, audio, pdf, noiseLog }

    /// What the file is, by its extension; nil when it can't be shown.
    static func kind(of url: URL) -> Kind? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .svg) { return .noiseLog }
        if type.conforms(to: .image) { return .photo }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return nil
    }

    var body: some View {
        NavigationStack {
            Group {
                switch Self.kind(of: url) {
                case .photo: ZoomableImage(url: url).ignoresSafeArea(edges: .bottom)
                case .video: URLVideoView(url: url)
                case .audio: URLAudioView(url: url)
                case .pdf: PDFKitView(source: .url(url)).ignoresSafeArea(edges: .bottom)
                case .noiseLog: ScrollView { NoiseLogChartView(url: url).padding(Theme.Space.l) }
                case nil: ContentUnavailableView("Can't show this file", systemImage: "doc.questionmark")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.ground)
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

/// A video file outside the library: the viewer's player, without saving frames.
private struct URLVideoView: View {
    let url: URL
    @State private var model: PlayerModel?

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            if let model {
                VideoSurface(player: model.player)
                ViewerVideoControls(model: model, url: url)
            }
        }
        .padding(.bottom, Theme.Space.m)
        .task { if model == nil { model = PlayerModel(url: url) } }
        .onDisappear { model?.stop() }
    }
}

/// A sound file outside the library: its waveform to scrub, and play.
private struct URLAudioView: View {
    let url: URL
    @State private var model: PlayerModel?
    @State private var peaks: [Float] = []

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            Spacer()
            if let model {
                Timeline(model: model, peaks: peaks, markers: [])
                Transport(model: model, video: false)
            }
            Spacer()
        }
        .padding(.horizontal, Theme.Space.l)
        .task {
            if model == nil { model = PlayerModel(url: url) }
            if peaks.isEmpty { peaks = await Waveform.peaks(of: url) }
        }
        .onDisappear { model?.stop() }
    }
}
