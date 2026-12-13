import CoreImage
import JackdawKit
import SwiftUI
import Vision
@preconcurrency import VisionKit

/// A request from the viewer's menu to the photo showing.
struct PhotoCommand: Equatable {
    enum Action: Equatable {
        /// Zoom so one pixel of the photo is one pixel of the screen.
        case actualSize
        /// Copy the photo's subject, cut from its background, to the clipboard.
        case copySubject
    }
    var item: UUID
    var action: Action
    var token: Int
}

/// Live Text for the viewer: text and codes found in a photo on this iPhone (VisionKit), kept
/// for the last few photos. Look Up and anything else that would reach a server is left out.
@MainActor
final class LiveText {
    static let shared = LiveText()
    private let analyzer = ImageAnalyzer()
    private var cache = BoundedCache<UUID, ImageAnalysis>(countLimit: 4, costLimit: 1 << 30)

    static var isSupported: Bool { ImageAnalyzer.isSupported }

    /// Text and machine-readable codes only: no Visual Look Up.
    static let configuration = ImageAnalyzer.Configuration([.text, .machineReadableCode])

    /// The analysis for the photo `id`, made now unless it is kept. VisionKit does the work
    /// off the main thread.
    func analysis(for id: UUID, image: UIImage) async -> ImageAnalysis? {
        guard Self.isSupported else { return nil }
        if let cached = cache.value(for: id) { return cached }
        guard let result = try? await analyzer.analyze(image, configuration: Self.configuration) else { return nil }
        cache.insert(result, for: id, cost: 1)
        return result
    }
}

/// Lifts a photo's subject from its background with Vision, on this iPhone, for copying.
enum SubjectLift {
    /// The subject (all foreground instances) cut out, cropped to it; nil when none is found.
    nonisolated static func subject(of image: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil, let observation = request.results?.first,
              !observation.allInstances.isEmpty,
              let buffer = try? observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler,
                                                                croppedToInstancesExtent: true) else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        return CIContext().createCGImage(ci, from: ci.extent)
    }
}

/// The RAW state of a photo zoomed in: its embedded preview, developing, or developed.
struct RawStateChip: View {
    enum State { case preview, developing, developed }
    let state: State

    var body: some View {
        Group {
            switch state {
            case .preview: Chip("RAW · embedded preview", tone: .quiet, mono: false)
            case .developing:
                HStack(spacing: Theme.Space.xs) {
                    ProgressView().controlSize(.mini)
                    Chip("Developing RAW…", tone: .quiet, mono: false)
                }
            case .developed: Chip("RAW · developed on this iPhone", mono: false)
            }
        }
        .accessibilityIdentifier("photo.raw")
    }
}

/// The photo's levels over the picture, on dark glass, while the histogram is on.
struct HistogramOverlay: View {
    let url: URL

    var body: some View {
        Histogram(url: url)
            .frame(width: 160)
            .padding(Theme.Space.s)
            .glass(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous), tint: Theme.ground)
            .accessibilityElement()
            .accessibilityLabel("Histogram")
            .accessibilityIdentifier("photo.histogram")
    }
}
