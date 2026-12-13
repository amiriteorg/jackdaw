import JackdawKit
import SwiftUI

/// The library's tools for looking across captures: the timeline, a proof report for a folder
/// or a selection, and comparing two captures. Presented from the library and from an item.
enum LibraryTool: Identifiable {
    case timeline
    case report(items: [EvidenceItem], scope: String)
    /// A first item, and the second when already chosen.
    case compare(UUID, UUID?)

    var id: String {
        switch self {
        case .timeline: "timeline"
        case .report(let items, let scope): "report-\(scope)-\(items.map(\.id.uuidString).joined())"
        case .compare(let a, let b): "compare-\(a)-\(b?.uuidString ?? "")"
        }
    }

    /// Two selected captures in time order, so A is the earlier (the move-in, the "before").
    static func compare(_ items: [EvidenceItem]) -> LibraryTool? {
        let pair = items.filter(CompareView.comparable).sorted { $0.createdAt < $1.createdAt }
        guard pair.count == 2, items.count == 2 else { return nil }
        return .compare(pair[0].id, pair[1].id)
    }
}

extension View {
    /// Presents whichever library tool is set: the comparison full screen, the others as sheets.
    /// `onSavedCopy` hears a comparison saved as a copy.
    func libraryTools(_ tool: Binding<LibraryTool?>, onSavedCopy: @escaping (EvidenceItem) -> Void = { _ in }) -> some View {
        let sheet = Binding<LibraryTool?>(
            get: { if case .compare = tool.wrappedValue { nil } else { tool.wrappedValue } },
            set: { tool.wrappedValue = $0 }
        )
        let cover = Binding<LibraryTool?>(
            get: { if case .compare = tool.wrappedValue { tool.wrappedValue } else { nil } },
            set: { tool.wrappedValue = $0 }
        )
        return self
            .sheet(item: sheet) { tool in
                switch tool {
                case .timeline: CaptureTimelineView()
                case .report(let items, let scope): ProofReportView(items: items, scope: scope)
                case .compare: EmptyView()
                }
            }
            .fullScreenCover(item: cover) { tool in
                if case .compare(let a, let b) = tool {
                    CompareView(first: a, second: b, onSaved: onSavedCopy)
                }
            }
    }
}

/// The selection's Export button: a menu with the bundle's one option, a proof report of the
/// same items checked as it is made, as a checkbox that keeps the menu open.
struct ExportMenu: View {
    let count: Int
    @Binding var includeReport: Bool
    let exporting: Bool
    let export: () -> Void

    var body: some View {
        Menu {
            Toggle(isOn: $includeReport) { Label("Include proof report (PDF)", systemImage: "doc.text") }
                .menuActionDismissBehavior(.disabled)
            Button { export() } label: {
                Label(count == 1 ? "Export 1 item" : "Export \(count) items", systemImage: "square.and.arrow.up")
            }
        } label: {
            // An icon, as the other actions in the bar: a word was cut off at the edge.
            if exporting { ProgressView() } else { Image(systemName: "square.and.arrow.up") }
        }
        .disabled(count == 0 || exporting)
        .accessibilityLabel("Export")
        .accessibilityValue(includeReport ? "with proof report" : "")
    }
}

/// The selection's extra actions: compare two captures, or a proof report of the selection.
struct SelectionToolsMenu: View {
    let selected: [EvidenceItem]
    @Binding var tool: LibraryTool?

    var body: some View {
        Menu {
            Button { tool = LibraryTool.compare(selected) } label: {
                Label(LibraryTool.compare(selected) == nil ? "Compare (select two photos or videos)" : "Compare",
                      systemImage: "rectangle.split.2x1")
            }
            .disabled(LibraryTool.compare(selected) == nil)
            Button { tool = .report(items: selected, scope: ProofReportScope.selection(selected.count)) } label: {
                Label("Proof report (PDF)", systemImage: "doc.text.magnifyingglass")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .disabled(selected.isEmpty)
        .accessibilityLabel("More actions")
    }
}
