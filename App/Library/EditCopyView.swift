import JackdawKit
import SwiftUI

/// Cut a recording down to the stretch that matters, or silence a stretch of audio, and save
/// the result as a new signed copy. The original is untouched; the copy carries none of its
/// metadata.
struct EditCopyView: View {
    let item: EvidenceItem
    var onSaved: (EvidenceItem) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var start: Double = 0
    @State private var end: Double = 0
    @State private var action: Action = .keep
    @State private var muted: [Range<TimeInterval>] = []
    @State private var peaks: [Float] = []
    @State private var saving = false
    @State private var error: String?

    enum Action: String, CaseIterable, Identifiable {
        case keep = "Keep this stretch", mute = "Mute stretches"
        var id: String { rawValue }
    }

    private var length: Double { max(item.duration ?? 0, 0.1) }
    private var isAudio: Bool { item.kind == .audio }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if isAudio {
                        Section {
                            Picker("Edit", selection: $action) {
                                ForEach(Action.allCases) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .listRowBackground(Color.clear)
                        }
                    }
                    Section {
                        StretchBar(peaks: peaks, length: length, start: start, end: end,
                                   muted: action == .mute ? muted : [], keepMode: action == .keep)
                            .frame(height: 56)
                            .accessibilityHidden(true)
                        timeSlider("Start", value: $start, range: 0...length) { end = max(end, min(length, $0 + 0.5)) }
                        timeSlider("End", value: $end, range: 0...length) { start = min(start, max(0, $0 - 0.5)) }
                    } footer: {
                        Text(action == .keep
                             ? "The copy holds \(CaptureScreen.clock(start))–\(CaptureScreen.clock(end)), \(CaptureScreen.spoken(end - start))."
                             : "Choose a stretch, add it, and repeat. Muted stretches become silence; the length stays the same.")
                    }
                    if action == .mute {
                        Section("Muted") {
                            Button("Mute \(CaptureScreen.clock(start))–\(CaptureScreen.clock(end))") {
                                muted.append(start..<end)
                            }
                            .disabled(end - start < 0.1)
                            ForEach(muted.indices, id: \.self) { index in
                                Text("\(CaptureScreen.clock(muted[index].lowerBound))–\(CaptureScreen.clock(muted[index].upperBound))")
                                    .font(Theme.mono(.body))
                            }
                            .onDelete { muted.remove(atOffsets: $0) }
                        }
                    }
                    Section {
                        Text("The copy is signed as a copy of this \(isAudio ? "recording" : "video"). It names the original only by fingerprint: no location, device or capture details.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let error {
                        Section { Text(error).foregroundStyle(Theme.live) }
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .navigationTitle(isAudio ? "Trim or mute" : "Trim")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await save() } } label: {
                        if saving { ProgressView() } else { Text("Save copy").bold() }
                    }
                    .disabled(saving || !canSave)
                }
            }
            .task {
                end = length
                if isAudio { peaks = await Waveform.peaks(of: model.mediaURL(for: item), bins: 200) }
            }
        }
    }

    private var canSave: Bool {
        switch action {
        case .keep: end - start >= 0.5 && (start > 0.05 || end < length - 0.05)
        case .mute: !muted.isEmpty
        }
    }

    private func timeSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                            adjust: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title).frame(width: 44, alignment: .leading)
            Slider(value: value, in: range) { _ in adjust(value.wrappedValue) }
                .onChange(of: value.wrappedValue) { _, new in adjust(new) }
                .accessibilityValue(CaptureScreen.spoken(value.wrappedValue))
            Text(CaptureScreen.clock(value.wrappedValue)).font(Theme.mono(.footnote)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            let copy = switch action {
            case .keep: try await model.makeEditedCopy(of: item, keep: start..<end, mute: [])
            case .mute: try await model.makeEditedCopy(of: item, keep: nil, mute: muted)
            }
            onSaved(copy)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The recording as a bar: the waveform (audio), the chosen stretch lit, muted stretches dark.
private struct StretchBar: View {
    let peaks: [Float]
    let length: Double
    let start: Double
    let end: Double
    let muted: [Range<TimeInterval>]
    let keepMode: Bool

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6).fill(Theme.raised)
                if !peaks.isEmpty {
                    HStack(alignment: .center, spacing: 1) {
                        ForEach(peaks.indices, id: \.self) { i in
                            Capsule().fill(Theme.secondary).frame(height: max(2, CGFloat(peaks[i]) * h))
                        }
                    }
                    .frame(width: w, height: h)
                }
                Rectangle().fill(Theme.attention.opacity(keepMode ? 0.25 : 0.15))
                    .frame(width: max(1, (end - start) / length * w))
                    .offset(x: start / length * w)
                ForEach(muted.indices, id: \.self) { i in
                    Rectangle().fill(.black.opacity(0.7))
                        .frame(width: max(1, (muted[i].upperBound - muted[i].lowerBound) / length * w))
                        .offset(x: muted[i].lowerBound / length * w)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}
