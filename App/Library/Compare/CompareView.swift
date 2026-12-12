import JackdawKit
import SwiftUI

/// Two captures compared (a move-in and a move-out photo, say): side by side, as a wipe, as
/// an onion skin or as their difference, zoomed and panned together. Each side shows its
/// state as checked now, its capture time and its lens. The comparison can be saved as a new
/// picture, signed as a copy; the originals are never touched.
struct CompareView: View {
    var onSaved: (EvidenceItem) -> Void = { _ in }
    @State private var firstID: UUID
    @State private var secondID: UUID?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mode: Mode = .sideBySide
    @State private var wipe = 0.5
    @State private var opacity = 0.5
    @State private var stills: [UUID: SendableImage] = [:]
    /// The frame shown for a video side, in seconds.
    @State private var frameTime: [UUID: Double] = [:]
    @State private var checks: [UUID: ItemCheck] = [:]
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var pan: CGSize = .zero
    @GestureState private var dragging: CGSize = .zero
    @State private var picking = false
    @State private var saving = false
    @State private var saved: EvidenceItem?
    @State private var error: String?

    init(first: UUID, second: UUID? = nil, onSaved: @escaping (EvidenceItem) -> Void = { _ in }) {
        _firstID = State(initialValue: first)
        _secondID = State(initialValue: second)
        self.onSaved = onSaved
    }

    enum Mode: String, CaseIterable, Identifiable {
        case sideBySide = "Side by side", wipe = "Wipe", onion = "Onion skin", difference = "Difference"
        var id: String { rawValue }
        var short: String { self == .sideBySide ? "Side" : self == .onion ? "Onion" : rawValue }
    }

    /// Photos and video can be compared; a recording has no picture.
    nonisolated static func comparable(_ item: EvidenceItem) -> Bool { item.kind == .photo || item.kind == .video }

    private var first: EvidenceItem? { model.items.first { $0.id == firstID } }
    private var second: EvidenceItem? { secondID.flatMap { id in model.items.first { $0.id == id } } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 8) {
                    SideCard(letter: "A", item: first, check: first.flatMap { checks[$0.id] }, action: nil)
                    Button {
                        guard let secondID else { return }
                        (firstID, self.secondID) = (secondID, firstID)
                    } label: {
                        Image(systemName: "arrow.left.arrow.right").font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.secondary).frame(width: 44, height: 44)
                    }
                    .disabled(secondID == nil)
                    .accessibilityLabel("Swap A and B")
                    SideCard(letter: "B", item: second, check: second.flatMap { checks[$0.id] }) { picking = true }
                }
                canvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                controls
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .background(Theme.ground)
            .navigationTitle("Compare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .sheet(isPresented: $picking) {
                ComparePicker(excluding: firstID) { secondID = $0; picking = false }
            }
            .task(id: stillKey(first)) { await loadStill(first) }
            .task(id: stillKey(second)) { await loadStill(second) }
            .task(id: firstID) { await check(first) }
            .task(id: secondID) { await check(second) }
            .onAppear { if secondID == nil { picking = true } }
            .alert("Couldn't save the comparison", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    // MARK: Canvas

    private var scale: CGFloat { min(8, max(1, zoom * pinch)) }
    private var offset: CGSize { scale > 1 ? CGSize(width: pan.width + dragging.width, height: pan.height + dragging.height) : .zero }

    /// One zoom and one pan for both pictures, so the same spot stays under the finger in each.
    private var zoomPan: some Gesture {
        SimultaneousGesture(
            MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { value in
                    zoom = min(8, max(1, zoom * value.magnification))
                    if zoom == 1 { pan = .zero }
                },
            DragGesture(minimumDistance: 6)
                .updating($dragging) { value, state, _ in state = value.translation }
                .onEnded { value in
                    guard zoom > 1 else { pan = .zero; return }
                    pan.width += value.translation.width
                    pan.height += value.translation.height
                }
        )
    }

    @ViewBuilder private var canvas: some View {
        let a = first.flatMap { stills[$0.id] }?.image, b = second.flatMap { stills[$0.id] }?.image
        ZStack {
            Theme.surface
            if let a, let b {
                GeometryReader { proxy in
                    switch mode {
                    case .sideBySide:
                        HStack(spacing: 2) {
                            pane(a, tag: "A")
                            pane(b, tag: "B")
                        }
                    case .wipe, .onion, .difference:
                        shared(a, b, in: proxy.size)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                            .overlay(alignment: .topLeading) { Tag(text: "A").padding(8) }
                            .overlay(alignment: .topTrailing) { Tag(text: "B").padding(8) }
                    }
                }
                .contentShape(Rectangle())
                .gesture(zoomPan)
                .onTapGesture(count: 2) {
                    let change = { zoom = zoom > 1 ? 1 : 2.5; pan = .zero }
                    if reduceMotion { change() } else { withAnimation(.easeOut(duration: 0.2), change) }
                }
                .accessibilityElement()
                .accessibilityLabel("Comparison, \(mode.rawValue.lowercased())")
                .accessibilityValue(scale > 1 ? "Zoomed \(String(format: "%.1f", scale)) times" : "Not zoomed")
                .accessibilityAdjustableAction { direction in
                    zoom = min(8, max(1, direction == .increment ? zoom * 1.5 : zoom / 1.5))
                    if zoom == 1 { pan = .zero }
                }
            } else if secondID == nil {
                Text("Choose a second photo or video to compare.")
                    .font(.subheadline).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(24)
            } else {
                ProgressView()
            }
        }
    }

    /// One side of a side-by-side view, zoomed and panned with the other.
    private func pane(_ image: CGImage, tag: String) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .background(Color.black)
            .overlay(alignment: .topLeading) { Tag(text: tag).padding(8) }
    }

    /// A and B in one frame the shape of A, B fitted inside it: what the saved copy draws.
    private func shared(_ a: CGImage, _ b: CGImage, in size: CGSize) -> some View {
        let frame = ComparisonRenderer.fit(CGSize(width: a.width, height: a.height), in: CGRect(origin: .zero, size: size))
        let w = frame.width, h = frame.height
        let imageA = Image(decorative: a, scale: 1).resizable().frame(width: w, height: h)
        let imageB = Image(decorative: b, scale: 1).resizable().scaledToFit().frame(width: w, height: h)
        return ZStack {
            imageA
            switch mode {
            case .wipe:
                ZStack { Color.black; imageB }
                    .frame(width: w, height: h)
                    .mask(alignment: .trailing) { Rectangle().frame(width: w * (1 - wipe)) }
                Rectangle().fill(Color.white).frame(width: 2, height: h).offset(x: w * wipe - w / 2)
            case .onion:
                imageB.opacity(opacity)
            case .difference:
                imageB.blendMode(.difference)
            case .sideBySide:
                EmptyView()
            }
        }
        .compositingGroup()
        .frame(width: w, height: h)
        .scaleEffect(scale)
        .offset(offset)
        .frame(width: size.width, height: size.height)
        .background(Color.black)
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 10) {
            Picker("Comparison", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.short).tag($0).accessibilityLabel($0.rawValue) }
            }
            .pickerStyle(.segmented)
            switch mode {
            case .wipe:
                labelledSlider("Wipe", value: $wipe, spoken: "A shows on the left \(Int(wipe * 100)) percent")
            case .onion:
                labelledSlider("B over A", value: $opacity, spoken: "B at \(Int(opacity * 100)) percent")
            case .difference:
                Text("Black where A and B match; light where they differ.").font(.caption).foregroundStyle(Theme.secondary)
            case .sideBySide:
                EmptyView()
            }
            ForEach([first, second].compactMap { $0 }.filter { $0.kind == .video }) { item in
                frameSlider(item, letter: item.id == firstID ? "A" : "B")
            }
            if let saved {
                Label("Saved and signed as a copy, \(saved.sha256.prefix(8).uppercased())", systemImage: "checkmark.circle.fill")
                    .font(.footnote).foregroundStyle(Theme.intact)
            }
            Button { Task { await save() } } label: {
                if saving { ProgressView().tint(Theme.onPale) } else { Text("Save as a copy") }
            }
            .buttonStyle(PillButtonStyle())
            .disabled(saving || first == nil || second == nil)
            Text("The copy is a new picture with both items' times, states and fingerprints under it; no place or device. The originals are untouched.")
                .font(.caption).foregroundStyle(Theme.tertiary).multilineTextAlignment(.center)
        }
    }

    private func labelledSlider(_ title: String, value: Binding<Double>, spoken: String) -> some View {
        HStack {
            Text(title).font(.footnote).foregroundStyle(Theme.secondary)
            Slider(value: value, in: 0...1)
                .accessibilityLabel(title)
                .accessibilityValue(spoken)
            Text("\(Int(value.wrappedValue * 100)) %").font(Theme.mono(.footnote)).foregroundStyle(Theme.secondary)
                .frame(minWidth: 44, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private func frameSlider(_ item: EvidenceItem, letter: String) -> some View {
        let length = max(item.duration ?? 0, 0.1)
        let time = Binding(get: { frameTime[item.id] ?? 0 }, set: { frameTime[item.id] = $0 })
        return HStack {
            Text("Frame \(letter)").font(.footnote).foregroundStyle(Theme.secondary)
            Slider(value: time, in: 0...length)
                .accessibilityLabel("Frame of \(letter)")
                .accessibilityValue(CaptureScreen.spoken(time.wrappedValue))
            Text(CaptureScreen.clock(time.wrappedValue)).font(Theme.mono(.footnote)).foregroundStyle(Theme.secondary)
                .frame(minWidth: 44, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    // MARK: Work

    private func stillKey(_ item: EvidenceItem?) -> String {
        guard let item else { return "none" }
        return "\(item.id)-\(frameTime[item.id] ?? 0)"
    }

    /// The picture for one side, decoded at screen size. A video waits briefly while its frame
    /// slider moves, so only the frame it settles on is decoded.
    private func loadStill(_ item: EvidenceItem?) async {
        guard let item, Self.comparable(item) else { return }
        if item.kind == .video, stills[item.id] != nil {
            try? await Task.sleep(for: .milliseconds(120))
            if Task.isCancelled { return }
        }
        let url = model.mediaURL(for: item)
        let time = frameTime[item.id] ?? 0
        let image = await Task.detached(priority: .userInitiated) {
            await MediaStill.of(item, at: url, seconds: time, maxPixel: 1800).map(SendableImage.init)
        }.value
        if !Task.isCancelled, let image { stills[item.id] = image }
    }

    private func check(_ item: EvidenceItem?) async {
        guard let item, checks[item.id] == nil else { return }
        let url = model.mediaURL(for: item)
        checks[item.id] = await Task.detached(priority: .userInitiated) { ItemCheck.run(item, fileAt: url) }.value
    }

    private func save() async {
        guard let a = first, let b = second else { return }
        saving = true
        defer { saving = false }
        let mode: ComparisonRenderer.Mode = switch self.mode {
        case .sideBySide: .sideBySide
        case .wipe: .wipe(position: wipe)
        case .onion: .onion(opacity: opacity)
        case .difference: .difference
        }
        let (urlA, urlB) = (model.mediaURL(for: a), model.mediaURL(for: b))
        let (timeA, timeB) = (frameTime[a.id] ?? 0, frameTime[b.id] ?? 0)
        let lines = Self.caption(a: a, b: b, checkA: checks[a.id], checkB: checks[b.id], timeA: timeA, timeB: timeB, mode: mode)
        let picture = await Task.detached(priority: .userInitiated) { () -> SendableImage? in
            guard let stillA = await MediaStill.of(a, at: urlA, seconds: timeA, maxPixel: ComparisonRenderer.maxPixel),
                  let stillB = await MediaStill.of(b, at: urlB, seconds: timeB, maxPixel: ComparisonRenderer.maxPixel),
                  let composed = ComparisonRenderer.compose(stillA, stillB, mode: mode),
                  let captioned = ComparisonRenderer.captioned(composed, lines: lines) else { return nil }
            return SendableImage(image: captioned)
        }.value
        guard let picture else { error = ComparisonRenderer.RenderError.cannotDraw.localizedDescription; return }
        do {
            let copy = try await model.makeComparisonCopy(of: a, with: b, picture: picture.image, mode: mode)
            saved = copy
            onSaved(copy)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The caption under the saved picture: what it is, and each side's facts as checked now.
    static func caption(a: EvidenceItem, b: EvidenceItem, checkA: ItemCheck?, checkB: ItemCheck?,
                        timeA: Double, timeB: Double, mode: ComparisonRenderer.Mode) -> [String] {
        func side(_ letter: String, _ item: EvidenceItem, _ check: ItemCheck?, _ time: Double) -> [String] {
            var facts = [letter, item.kind == .video ? "frame at \(CaptureScreen.clock(time)) of a video" : item.kind.rawValue]
            let when = item.createdAt.formatted(Date.ISO8601FormatStyle(timeZone: .current))
            facts.append(item.derivedFrom == nil ? "captured \(when) (phone clock)" : "copy made \(when)")
            facts.append((check?.verdict.label ?? "NOT CHECKED") + " when compared")
            if let camera = check?.signed.camera { facts.append("lens \(camera)") }
            return [facts.joined(separator: " · "), "    SHA-256 \(item.sha256)"]
        }
        return ["Comparison made with Jackdaw: a new picture, not a capture. \(mode.description.prefix(1).uppercased() + mode.description.dropFirst())."]
            + side("A", a, checkA, timeA) + side("B", b, checkB, timeB)
            + ["Signed as a copy that names A and B by SHA-256 only. Check the originals, not this picture."]
    }
}

/// One side's facts: its state as checked now, its capture time and its lens.
private struct SideCard: View {
    let letter: String
    let item: EvidenceItem?
    let check: ItemCheck?
    let action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { content }
                .buttonStyle(.plain)
                .accessibilityHint("Chooses another item for \(letter)")
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(letter).font(Theme.mono(.footnote, weight: .bold)).foregroundStyle(Theme.primary)
                if item != nil {
                    StateBadge(state: check.map { StateBadge.State($0.verdict) } ?? .unknown, verifying: check == nil)
                        .scaleEffect(0.9, anchor: .leading)
                } else {
                    Text("Choose…").font(.footnote.weight(.semibold)).foregroundStyle(Theme.tint)
                }
                Spacer(minLength: 0)
            }
            if let item {
                Theme.clockText(Theme.clockTime(item.createdAt), size: 17).foregroundStyle(Theme.primary)
                Text(item.createdAt, format: .dateTime.day().month(.abbreviated).year())
                    .font(.caption).foregroundStyle(Theme.secondary)
                Text(lens).font(.caption).foregroundStyle(Theme.secondary).lineLimit(2)
                Text(ClockSource(item).label).font(.caption2).foregroundStyle(Theme.tertiary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
        .padding(10)
        .pane(RoundedRectangle(cornerRadius: 12, style: .continuous), fill: Theme.inset, texture: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibility)
    }

    private var lens: String {
        guard let item else { return "" }
        if item.derivedFrom != nil { return "Copy: no lens carried over" }
        guard let check else { return "Lens: checking…" }
        if let camera = check.signed.camera { return camera }
        return check.signatureHolds ? "No lens recorded" : "Lens can't be confirmed"
    }

    private var accessibility: String {
        guard let item else { return "\(letter): none chosen" }
        let state = check.map { $0.verdict.label.lowercased() } ?? "checking"
        return "\(letter): \(item.kind.rawValue), \(item.createdAt.formatted(date: .abbreviated, time: .standard)), \(state), \(lens)"
    }
}

/// The library's photos and videos, newest first, to choose the other side from.
struct ComparePicker: View {
    let excluding: UUID
    let choose: (UUID) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var candidates: [EvidenceItem] {
        model.items.filter { CompareView.comparable($0) && $0.id != excluding }.sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        NavigationStack {
            List(candidates) { item in
                Button { choose(item.id) } label: { EvidenceRow(item: item) }
                    .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .overlay {
                if candidates.isEmpty {
                    ContentUnavailableView("Nothing to compare with", systemImage: "rectangle.split.2x1",
                                           description: Text("Take another photo or video first."))
                }
            }
            .navigationTitle("Compare with")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
