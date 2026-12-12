import JackdawKit
import SwiftUI

/// The library on a time axis, oldest first: day headers, captures at their times, long
/// stretches without captures folded into a gap line. Pinch (or the zoom buttons) goes from
/// the whole case down to minutes. Each capture says what its time rests on.
struct CaptureTimelineView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var filter = TimelineFilter()
    /// Points per second; nil until the first layout fits the whole case on screen.
    @State private var scale: Double?
    @GestureState private var pinch: CGFloat = 1
    @State private var viewport: CGFloat = 600

    /// Grows with Dynamic Type, so a row never clips its text.
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 60
    static let axisX: CGFloat = 58

    private var items: [EvidenceItem] { model.items.filter(filter.includes) }

    private var points: [CaptureTimeline.Point] {
        items.map { CaptureTimeline.Point(id: $0.id, date: $0.createdAt, duration: $0.duration) }
    }

    private var effectiveScale: Double {
        let base = scale ?? CaptureTimeline.fittingScale(points, height: Double(viewport))
        return min(CaptureTimeline.closestScale, max(CaptureTimeline.farthestScale, base * Double(pinch)))
    }

    var body: some View {
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let rows = CaptureTimeline.layout(points, scale: effectiveScale, rowHeight: Double(rowHeight))
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        switch row {
                        case .day(let start, let count): DayRow(start: start, count: count)
                        case .gap(let gap): GapRow(gap: gap)
                        case .span(let span): SpanView(span: span, items: byID, rowHeight: rowHeight)
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = max(200, $0 - 120) }
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { value in setScale(effectiveScaleBeforePinch * Double(value.magnification)) }
            )
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("Nothing on the timeline", systemImage: "calendar.day.timeline.leading",
                                           description: Text(model.items.isEmpty ? "Captures appear here at the time they were taken." : "No captures match this filter."))
                }
            }
            .safeAreaInset(edge: .bottom) { zoomBar }
            .background(Theme.ground)
            .navigationTitle("Timeline")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in EvidenceDetailView(id: id) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { filterMenu }
            }
            .onChange(of: filter) { _, _ in scale = nil }
        }
    }

    private var effectiveScaleBeforePinch: Double {
        scale ?? CaptureTimeline.fittingScale(points, height: Double(viewport))
    }

    private func setScale(_ value: Double) {
        scale = min(CaptureTimeline.closestScale, max(CaptureTimeline.farthestScale, value))
    }

    private var filterMenu: some View {
        Menu {
            Picker("Type", selection: $filter.kind) {
                Text("All types").tag(EvidenceItem.Kind?.none)
                Text("Photos").tag(EvidenceItem.Kind?.some(.photo))
                Text("Video").tag(EvidenceItem.Kind?.some(.video))
                Text("Recordings").tag(EvidenceItem.Kind?.some(.audio))
            }
            if !model.folders.isEmpty {
                Picker("Folder", selection: $filter.folder) {
                    Text("All folders").tag(String?.none)
                    ForEach(model.folders, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
            Toggle("Include copies", isOn: $filter.includeCopies)
        } label: {
            Image(systemName: filter == TimelineFilter() ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("Filter")
        .accessibilityValue(filterSummary)
    }

    private var filterSummary: String {
        var parts = [filter.folder ?? "All folders"]
        if let kind = filter.kind { parts.append(kind == .audio ? "recordings" : "\(kind.rawValue)s") }
        if filter.includeCopies { parts.append("with copies") }
        return parts.joined(separator: ", ")
    }

    /// Zoom out, the tick step in words, zoom in, and fit.
    private var zoomBar: some View {
        HStack(spacing: 10) {
            CircleButton(symbol: "minus.magnifyingglass", label: "Zoom out") { setScale(effectiveScale / 3) }
                .disabled(effectiveScale <= CaptureTimeline.farthestScale * 1.0001)
            VStack(spacing: 2) {
                Text(stepLabel).font(Theme.mono(.caption)).foregroundStyle(Theme.primary)
                Text(filterSummary).font(.caption2).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            Button("Fit") { scale = nil }
                .font(.footnote.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Fit the whole timeline")
            CircleButton(symbol: "plus.magnifyingglass", label: "Zoom in") { setScale(effectiveScale * 3) }
                .disabled(effectiveScale >= CaptureTimeline.closestScale * 0.9999)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var stepLabel: String {
        guard let step = CaptureTimeline.tickStep(scale: effectiveScale, spacing: 44) else { return "Ticks: days only" }
        return "Ticks every " + CaptureTimeline.duration(step)
    }
}

private struct DayRow: View {
    let start: Date
    let count: Int

    var body: some View {
        HStack {
            Text(start, format: .dateTime.weekday(.wide).day().month(.wide).year())
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.primary)
            Spacer()
            Text(count == 1 ? "1 capture" : "\(count) captures").font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A folded stretch without captures: a broken axis and its length.
private struct GapRow: View {
    let gap: CaptureTimeline.Gap

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 3) {
                ForEach(0..<4, id: \.self) { _ in Capsule().fill(Theme.tertiary).frame(width: 2, height: 4) }
            }
            .frame(width: 20)
            .padding(.leading, CaptureTimelineView.axisX - 10)
            Text("\(CaptureTimeline.duration(gap.length)) without captures")
                .font(.caption).foregroundStyle(Theme.tertiary)
        }
        .frame(height: 40)
        .accessibilityElement(children: .combine)
    }
}

/// A stretch of the axis at scale: ticks on the left, captures as dots on the axis, each
/// with its row to the right (pushed down when captures crowd, with a line back to its dot).
private struct SpanView: View {
    let span: CaptureTimeline.Span
    let items: [UUID: EvidenceItem]
    let rowHeight: CGFloat

    var body: some View {
        let axis = CaptureTimelineView.axisX
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Theme.hairline).frame(width: 1, height: span.height + 12).offset(x: axis, y: 0)
            ForEach(span.ticks, id: \.date) { tick in
                HStack(spacing: 4) {
                    Text(Theme.clockTime(tick.date).prefix(5))
                        .font(Theme.mono(.caption2)).foregroundStyle(Theme.tertiary)
                        .frame(width: axis - 14, alignment: .trailing)
                    Rectangle().fill(Theme.tertiary).frame(width: 6, height: 1)
                }
                .offset(y: tick.y + 6 - 7)
                .accessibilityHidden(true)
            }
            ForEach(span.marks, id: \.point.id) { mark in
                if let item = items[mark.point.id] {
                    if mark.extent > 1 {
                        Capsule().fill(Theme.tint.opacity(0.45)).frame(width: 4, height: mark.extent)
                            .offset(x: axis - 1.5, y: mark.y + 6)
                            .accessibilityHidden(true)
                    }
                    Circle().fill(Theme.eye).frame(width: 9, height: 9)
                        .offset(x: axis - 4, y: mark.y + 6 - 4)
                        .accessibilityHidden(true)
                    if mark.labelY > mark.y + 1 {
                        Path { p in
                            p.move(to: CGPoint(x: axis + 4, y: mark.y + 6))
                            p.addLine(to: CGPoint(x: axis + 16, y: mark.labelY + 6 + 22))
                        }
                        .stroke(Theme.hairline, lineWidth: 1)
                        .accessibilityHidden(true)
                    }
                    NavigationLink(value: item.id) { TimelineRow(item: item, height: rowHeight - 6) }
                        .buttonStyle(.plain)
                        .padding(.leading, axis + 16)
                        .padding(.trailing, 16)
                        .offset(y: mark.labelY + 6)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: span.height + 12, maxHeight: span.height + 12, alignment: .topLeading)
    }
}

/// A capture on the timeline: thumbnail, time, kind, and what its time rests on.
private struct TimelineRow: View {
    let item: EvidenceItem
    let height: CGFloat

    var body: some View {
        let clock = ClockSource(item)
        HStack(spacing: 10) {
            Thumbnail(item: item)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Theme.clockText(Theme.clockTime(item.createdAt), size: 15).foregroundStyle(Theme.primary)
                    Text(ItemFormat.label(item)).font(Theme.mono(.caption2, weight: .semibold)).foregroundStyle(Theme.secondary)
                    if item.derivedFrom != nil {
                        Text("COPY").font(Theme.mono(.caption2, weight: .semibold)).foregroundStyle(Theme.attention)
                    }
                    if let duration = item.duration {
                        Text(CaptureScreen.clock(duration)).font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary)
                    }
                }
                Label {
                    Text(clock.label).lineLimit(1)
                } icon: {
                    Image(systemName: clock.isTrusted ? "clock.badge.checkmark" : clock == .copyMade ? "doc.on.doc" : "clock")
                        .foregroundStyle(clock.isTrusted ? Theme.intact : Theme.tertiary)
                }
                .font(.caption2)
                .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.tertiary)
        }
        .padding(.horizontal, 8)
        .frame(height: height)
        .pane(RoundedRectangle(cornerRadius: 12, style: .continuous), fill: Theme.inset, texture: false)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.kind.rawValue), \(Theme.clockTime(item.createdAt))" + (item.derivedFrom != nil ? ", copy" : "") + ", \(clock.label)")
        .accessibilityAddTraits(.isButton)
    }
}
