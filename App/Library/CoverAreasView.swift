import JackdawKit
import SwiftUI
import Vision

/// Cover, blur or pixelate faces, people, plates, screens or anything else in a photo, and
/// save the result as a new signed copy. The original is untouched; the copy carries none of
/// its metadata. The preview is drawn by the same renderer as the copy.
struct CoverAreasView: View {
    let item: EvidenceItem
    var onSaved: (EvidenceItem) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    /// `image` as the copy will look.
    @State private var preview: CGImage?
    @State private var style: CoverRenderer.Style = .black
    /// Normalized to the upright image, origin top-left.
    @State private var regions: [CGRect] = []
    @State private var history: [[CGRect]] = []
    @State private var draft: CGRect?
    @State private var detecting: Detect?
    @State private var saving = false
    @State private var note: String?
    @State private var error: String?

    enum Detect: String { case faces = "Faces", people = "People", text = "Text" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                canvas
                tools
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Cover areas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await save() } } label: {
                        if saving { ProgressView() } else { Text("Save copy").bold() }
                    }
                    .disabled(regions.isEmpty || saving)
                }
            }
            .alert("Couldn't save the copy", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(saving)
        .task {
            let url = model.mediaURL(for: item)
            image = await Task.detached { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2400
                ] as CFDictionary)
            }.value
        }
    }

    // MARK: Canvas

    private var canvas: some View {
        GeometryReader { geo in
            if let image {
                let fit = Self.aspectFit(CGSize(width: image.width, height: image.height), in: geo.size)
                ZStack(alignment: .topLeading) {
                    Image(decorative: preview ?? image, scale: 1).resizable().frame(width: fit.width, height: fit.height)
                    ForEach(Array(regions.enumerated()), id: \.offset) { index, r in
                        Rectangle().fill(Color.clear)
                            .overlay(Rectangle().stroke(Theme.attention, lineWidth: 1))
                            .contentShape(Rectangle())
                            .frame(width: r.width * fit.width, height: r.height * fit.height)
                            .offset(x: r.minX * fit.width, y: r.minY * fit.height)
                            .onTapGesture { edit { $0.remove(at: index) } }
                            .accessibilityLabel("Covered area \(index + 1)")
                            .accessibilityHint("Removes this area")
                            .accessibilityAddTraits(.isButton)
                    }
                    if let draft {
                        Rectangle().fill(Color.black.opacity(0.6))
                            .overlay(Rectangle().stroke(Theme.attention, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                            .frame(width: draft.width * fit.width, height: draft.height * fit.height)
                            .offset(x: draft.minX * fit.width, y: draft.minY * fit.height)
                    }
                }
                .frame(width: fit.width, height: fit.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 6)
                    .onChanged { draft = Self.normalized(from: $0.startLocation, to: $0.location, in: fit) }
                    .onEnded { _ in
                        if let d = draft, d.width > 0.01, d.height > 0.01 { edit { $0.append(d) } }
                        draft = nil
                    })
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.vertical, 8)
        .task(id: PreviewKey(regions: regions, style: style, ready: image != nil)) {
            guard let image else { return }
            let regions = regions, style = style
            let drawn = await Task.detached(priority: .userInitiated) {
                CoverRenderer.covering(image, regions: regions, style: style)
            }.value
            if !Task.isCancelled { preview = drawn }
        }
    }

    private struct PreviewKey: Equatable {
        let regions: [CGRect]
        let style: CoverRenderer.Style
        let ready: Bool
    }

    private var tools: some View {
        VStack(spacing: 12) {
            Picker("Style", selection: $style) {
                Text("Black").tag(CoverRenderer.Style.black)
                Text("Blur").tag(CoverRenderer.Style.blur)
                Text("Pixelate").tag(CoverRenderer.Style.pixelate)
            }
            .pickerStyle(.segmented)
            HStack(spacing: 8) {
                detectButton(.faces, symbol: "person.crop.square")
                detectButton(.people, symbol: "figure.stand")
                detectButton(.text, symbol: "text.viewfinder")
                Spacer()
                Button { if let last = history.popLast() { regions = last } } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                }
                .disabled(history.isEmpty)
                .accessibilityLabel("Undo")
                Button { edit { $0.removeAll() } } label: { Text("Clear").frame(minWidth: 44, minHeight: 44) }
                    .disabled(regions.isEmpty)
            }
            .font(.subheadline.weight(.medium))
            .tint(Theme.primary)
            Text(note ?? "Drag over an area to hide it. Tap one to remove it. Blur and pixelate keep only coarse colour, so the detail can't be brought back. The copy is new and signed, carries no location or camera details, and names the original only by its fingerprint.")
                .font(.caption).foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Theme.surface.ignoresSafeArea())
    }

    private func detectButton(_ kind: Detect, symbol: String) -> some View {
        Button { Task { await detect(kind) } } label: {
            HStack(spacing: 6) {
                if detecting == kind { ProgressView().controlSize(.mini) } else { Image(systemName: symbol) }
                Text(kind.rawValue)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .background(Theme.raised, in: Capsule())
            .overlay(Capsule().stroke(Theme.hairline))
        }
        .disabled(image == nil || detecting != nil)
    }

    // MARK: Actions

    private func edit(_ change: (inout [CGRect]) -> Void) {
        history.append(regions)
        change(&regions)
    }

    private func detect(_ kind: Detect) async {
        guard let image else { return }
        detecting = kind
        defer { detecting = nil }
        let found = await Self.detect(kind, in: image)
        let fresh = found.filter { box in !regions.contains { $0.intersection(box).area > box.area * 0.6 } }
        if !fresh.isEmpty { edit { $0.append(contentsOf: fresh) } }
        note = found.isEmpty
            ? "No \(kind.rawValue.lowercased()) found. Detection misses things: check the whole frame and drag over anything left."
            : "\(found.count) found. Detection misses things: check the whole frame before saving."
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            let copy = try await model.makeCoveredCopy(of: item, regions: regions, style: style)
            onSaved(copy)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Geometry and detection

    static func aspectFit(_ size: CGSize, in bounds: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    static func normalized(from a: CGPoint, to b: CGPoint, in size: CGSize) -> CGRect {
        let x0 = max(0, min(a.x, b.x)) / size.width, y0 = max(0, min(a.y, b.y)) / size.height
        let x1 = min(size.width, max(a.x, b.x)) / size.width, y1 = min(size.height, max(a.y, b.y)) / size.height
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    /// Vision boxes (origin bottom-left) flipped to top-left and padded, so a cover runs a
    /// little past the detected edge.
    static func detect(_ kind: Detect, in image: CGImage) async -> [CGRect] {
        await Task.detached(priority: .userInitiated) { () -> [CGRect] in
            let handler = VNImageRequestHandler(cgImage: image)
            let boxes: [CGRect]
            let pad: CGFloat
            switch kind {
            case .faces:
                let request = VNDetectFaceRectanglesRequest()
                try? handler.perform([request])
                boxes = (request.results ?? []).map(\.boundingBox)
                pad = 0.3
            case .people:
                let request = VNDetectHumanRectanglesRequest()
                request.upperBodyOnly = false
                try? handler.perform([request])
                boxes = (request.results ?? []).map(\.boundingBox)
                pad = 0.08
            case .text:
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .fast
                request.usesLanguageCorrection = false
                try? handler.perform([request])
                boxes = (request.results ?? []).map(\.boundingBox)
                pad = 0.12
            }
            return boxes.map { b in
                let flipped = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
                return flipped.insetBy(dx: -b.width * pad, dy: -b.height * pad)
                    .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            }
        }.value
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

/// File items under a folder, start a new one, or take them out.
struct FolderMenu<Label: View>: View {
    let ids: Set<UUID>
    @ViewBuilder var label: Label
    @Environment(AppModel.self) private var model
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        Menu {
            ForEach(model.folders, id: \.self) { folder in
                Button { Task { await model.file(ids, under: folder) } } label: {
                    if isAll(in: folder) { SwiftUI.Label(folder, systemImage: "checkmark") } else { Text(folder) }
                }
            }
            Button { name = ""; naming = true } label: { SwiftUI.Label("New folder…", systemImage: "folder.badge.plus") }
            if model.items.contains(where: { ids.contains($0.id) && $0.folder != nil }) {
                Button(role: .destructive) { Task { await model.file(ids, under: nil) } } label: {
                    SwiftUI.Label("Remove from folder", systemImage: "folder.badge.minus")
                }
            }
        } label: { label }
        .disabled(ids.isEmpty)
        .alert("New folder", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("File") {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                Task { await model.file(ids, under: String(trimmed.prefix(40))) }
            }
        } message: {
            Text("Folders are listed in exports but are not part of any signed file.")
        }
    }

    private func isAll(in folder: String) -> Bool {
        let chosen = model.items.filter { ids.contains($0.id) }
        return !chosen.isEmpty && chosen.allSatisfy { $0.folder == folder }
    }
}
