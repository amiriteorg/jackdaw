import JackdawKit
import SwiftUI

/// Turn and crop a photo, saved as a new signed copy. The signed original is never changed:
/// the copy is new pixels, named as a copy, that point back to the original by fingerprint.
struct RotateCropView: View {
    let item: EvidenceItem
    let saved: (EvidenceItem) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @State private var source: UIImage?
    @State private var preview: UIImage?
    @State private var turns = 0
    @State private var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var aspect: Aspect = .free
    @State private var saving = false
    @State private var error: String?

    enum Aspect: String, CaseIterable, Identifiable {
        case free = "Free", original = "Original", square = "Square", fourThree = "4:3", threeTwo = "3:2", sixteenNine = "16:9"
        var id: String { rawValue }

        func ratio(original: CGSize) -> Double? {
            switch self {
            case .free: nil
            case .original: original.height > 0 ? original.width / original.height : nil
            case .square: 1
            case .fourThree: original.width >= original.height ? 4.0 / 3 : 3.0 / 4
            case .threeTwo: original.width >= original.height ? 3.0 / 2 : 2.0 / 3
            case .sixteenNine: original.width >= original.height ? 16.0 / 9 : 9.0 / 16
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: Theme.Space.l) {
                GeometryReader { geo in
                    if let preview {
                        let fit = ViewerZoom.fitRect(aspect: preview.size.width / max(preview.size.height, 1),
                                                     in: CGRect(origin: .zero, size: geo.size))
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: preview).resizable().frame(width: fit.width, height: fit.height)
                                .accessibilityHidden(true)
                            CropFrame(crop: $crop, locked: aspect != .free, size: fit.size)
                        }
                        .offset(x: fit.minX, y: fit.minY)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(.horizontal, Theme.Space.l)
                controls
                Text("Saved as a new signed copy. The original stays as it was signed.")
                    .font(Theme.TypeScale.support).foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Theme.Space.l)
                if let error { Text(error).font(Theme.TypeScale.support).foregroundStyle(Theme.live) }
            }
            .padding(.vertical, Theme.Space.m)
            .background(Theme.ground)
            .navigationTitle("Rotate and crop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await save() } } label: {
                        if saving { ProgressView() } else { Text("Save copy").bold() }
                    }
                    .disabled(saving || source == nil || !CropGeometry.isEdit(turns: turns, crop: crop))
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            let url = model.mediaURL(for: item)
            let size = CGSize(width: 600, height: 600), scale = displayScale
            source = await MediaWorkGate.viewer.run { ScreenImage.decode(url, fitting: size, scale: scale) }
            await redraw()
        }
        .onChange(of: turns) { Task { await redraw() } }
    }

    private var controls: some View {
        HStack(spacing: Theme.Space.l) {
            Button { turn(-1) } label: { Image(systemName: "rotate.left").font(.system(size: 20)).frame(width: 44, height: 44) }
                .accessibilityLabel("Rotate left")
            Button { turn(1) } label: { Image(systemName: "rotate.right").font(.system(size: 20)).frame(width: 44, height: 44) }
                .accessibilityLabel("Rotate right")
            Menu {
                ForEach(Aspect.allCases) { choice in
                    Button { setAspect(choice) } label: {
                        if aspect == choice { Label(choice.rawValue, systemImage: "checkmark") } else { Text(choice.rawValue) }
                    }
                }
            } label: {
                Chip(aspect.rawValue, symbol: "aspectratio", trailing: "chevron.down", surface: .content, mono: false)
            }
            .accessibilityLabel("Crop shape")
            .accessibilityValue(aspect.rawValue)
            Button {
                turns = 0
                aspect = .free
                crop = CGRect(x: 0, y: 0, width: 1, height: 1)
            } label: { Text("Reset").frame(minWidth: 44, minHeight: 44) }
            .disabled(!CropGeometry.isEdit(turns: turns, crop: crop))
        }
        .foregroundStyle(Theme.primary)
    }

    private func turn(_ by: Int) {
        turns = CropGeometry.normalisedTurns(turns + by)
        // A crop drawn on the picture before it turned doesn't fit the new shape.
        crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        if aspect != .free { setAspect(aspect) }
    }

    private func setAspect(_ choice: Aspect) {
        aspect = choice
        guard let preview else { return }
        let original = preview.size
        withMotion(.control) { crop = CropGeometry.centred(aspect: choice.ratio(original: original), in: original) }
    }

    private func redraw() async {
        guard let cg = source?.cgImage else { return }
        let box = UncheckedBox(cg), turns = turns
        let turned = await Task.detached(priority: .userInitiated) { ImageEditRenderer.rotate(box.value, turns: turns).map(UncheckedBox.init) }.value
        preview = turned.map { UIImage(cgImage: $0.value) }
    }

    private func save() async {
        saving = true
        error = nil
        defer { saving = false }
        do {
            let copy = try await model.makeRotateCropCopy(of: item, turns: turns, crop: crop)
            saved(copy)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The crop rectangle over the picture: drag inside to move it, a corner to size it (keeping
/// its shape when a shape is chosen). Outside it is dimmed.
private struct CropFrame: View {
    @Binding var crop: CGRect
    let locked: Bool
    let size: CGSize
    @State private var start: CGRect?

    private static let minimum: CGFloat = 0.08

    var body: some View {
        let rect = CGRect(x: crop.minX * size.width, y: crop.minY * size.height,
                          width: crop.width * size.width, height: crop.height * size.height)
        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            Rectangle()
                .strokeBorder(Theme.eye, lineWidth: 1.5)
                .frame(width: rect.width, height: rect.height)
                .contentShape(Rectangle())
                .offset(x: rect.minX, y: rect.minY)
                .gesture(DragGesture().onChanged { value in move(by: value.translation) }.onEnded { _ in start = nil })
                .accessibilityElement()
                .accessibilityLabel("Crop area")
                .accessibilityValue("\(Int((crop.width * 100).rounded())) % wide, \(Int((crop.height * 100).rounded())) % tall")
                .accessibilityAdjustableAction { direction in resizeAroundCentre(direction == .increment ? 0.05 : -0.05) }
            ForEach(0..<4, id: \.self) { corner in
                handle(corner, rect: rect)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func handle(_ corner: Int, rect: CGRect) -> some View {
        let x = corner % 2 == 0 ? rect.minX : rect.maxX
        let y = corner < 2 ? rect.minY : rect.maxY
        return Circle()
            .fill(Theme.eye)
            .frame(width: 18, height: 18)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(x: x, y: y)
            .gesture(DragGesture(coordinateSpace: .local).onChanged { value in
                drag(corner, to: CGPoint(x: value.location.x / max(size.width, 1), y: value.location.y / max(size.height, 1)))
            })
            .accessibilityHidden(true)
    }

    private func move(by translation: CGSize) {
        if start == nil { start = crop }
        guard let start else { return }
        var moved = start.offsetBy(dx: translation.width / max(size.width, 1), dy: translation.height / max(size.height, 1))
        moved.origin.x = min(max(0, moved.minX), 1 - moved.width)
        moved.origin.y = min(max(0, moved.minY), 1 - moved.height)
        crop = moved
    }

    /// Moves `corner` (0 top left, 1 top right, 2 bottom left, 3 bottom right) to `point`, the
    /// opposite corner staying put.
    private func drag(_ corner: Int, to point: CGPoint) {
        let anchor = CGPoint(x: corner % 2 == 0 ? crop.maxX : crop.minX, y: corner < 2 ? crop.maxY : crop.minY)
        let p = CGPoint(x: min(max(0, point.x), 1), y: min(max(0, point.y), 1))
        var w = max(Self.minimum, abs(p.x - anchor.x)), h = max(Self.minimum, abs(p.y - anchor.y))
        if locked, crop.height > 0 {
            let ratio = crop.width / crop.height
            if w / h > ratio { w = h * ratio } else { h = w / ratio }
        }
        let x = corner % 2 == 0 ? anchor.x - w : anchor.x
        let y = corner < 2 ? anchor.y - h : anchor.y
        let next = CGRect(x: x, y: y, width: w, height: h)
        guard next.minX >= -0.0001, next.minY >= -0.0001, next.maxX <= 1.0001, next.maxY <= 1.0001 else { return }
        crop = next
    }

    private func resizeAroundCentre(_ delta: CGFloat) {
        let w = min(1, max(Self.minimum, crop.width + delta)), h = min(1, max(Self.minimum, crop.height + delta * crop.height / max(crop.width, 0.01)))
        var next = CGRect(x: crop.midX - w / 2, y: crop.midY - h / 2, width: w, height: h)
        next.origin.x = min(max(0, next.minX), 1 - w)
        next.origin.y = min(max(0, next.minY), 1 - h)
        crop = next
    }
}
