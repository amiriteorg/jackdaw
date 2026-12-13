import JackdawKit
import SwiftUI

/// Connections across the library: the names, numbers and links that more than one capture
/// mentions, as a list and as a graph. Everything is worked out on the device.
struct CaseView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .shared

    enum Mode: String, CaseIterable, Identifiable {
        case shared = "Shared"
        case graph = "Graph"
        case all = "Everything"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if let index = model.caseIndex {
                    switch mode {
                    case .shared: SharedList(index: index, entities: index.shared, emptyText: "No name, number or link appears in more than one capture yet. Notes, transcripts and text read from photos are all searched.")
                    case .graph: CaseGraph(index: index)
                    case .all: SharedList(index: index, entities: index.ranked(), emptyText: "Nothing found yet. Add notes, transcribe recordings or read the text in photos.")
                    }
                } else {
                    Spacer()
                    ProgressView("Reading the library…")
                    Spacer()
                }
            }
            .background(Theme.ground)
            .navigationTitle("Connections")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in EvidenceDetailView(id: id) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: model.items) { await model.refreshCaseIndex() }
        }
    }
}

/// Entities grouped by kind; each opens to the captures that mention it.
private struct SharedList: View {
    let index: CaseIndex
    let entities: [Entity]
    let emptyText: String

    var body: some View {
        if entities.isEmpty {
            ContentUnavailableView {
                Label("No connections", systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text(emptyText)
            }
        } else {
            List {
                ForEach(Entity.Kind.listed, id: \.self) { kind in
                    let group = entities.filter { $0.kind == kind }
                    if !group.isEmpty {
                        Section(kind.title) {
                            ForEach(group) { entity in
                                DisclosureGroup {
                                    ForEach(index.itemsByEntity[entity.id] ?? [], id: \.self) { id in
                                        NavigationLink(value: id) {
                                            ConnectionRow(id: id, through: [])
                                        }
                                    }
                                } label: {
                                    EntityRow(entity: entity, others: nil)
                                        .badge(index.itemsByEntity[entity.id]?.count ?? 0)
                                }
                                .listRowBackground(Theme.raised)
                            }
                        }
                    }
                }
                Section {
                } footer: {
                    Text("Found on the device by Apple's language and data detectors in titles, notes, transcripts and text read from photos. A machine aid: it can miss or misread things. Nothing is looked up online.")
                }
            }
            .scrollContentBackground(.hidden)
        }
    }
}

/// Captures and the entities they share, as a node-link graph. Tap a node to see what it is.
private struct CaseGraph: View {
    let index: CaseIndex
    @Environment(AppModel.self) private var model
    @State private var layout: [String: ForceLayout.Point] = [:]
    @State private var selected: String?

    private struct Graph {
        var nodes: [String] = []
        var edges: [(String, String)] = []
    }

    /// Captures that share something, and the shared entities, linked by "mentions".
    private var graph: Graph {
        var graph = Graph()
        var captures = Set<UUID>()
        for entity in index.shared {
            graph.nodes.append("e:" + entity.id)
            for id in index.itemsByEntity[entity.id] ?? [] {
                captures.insert(id)
                graph.edges.append(("e:" + entity.id, "i:" + id.uuidString))
            }
        }
        graph.nodes += captures.sorted { $0.uuidString < $1.uuidString }.map { "i:" + $0.uuidString }
        return graph
    }

    var body: some View {
        let graph = graph
        if graph.nodes.isEmpty {
            ContentUnavailableView {
                Label("Nothing to draw", systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text("The graph shows captures linked by the names, numbers and links they share. None share anything yet.")
            }
        } else {
            VStack(spacing: 12) {
                GeometryReader { geo in
                    let size = geo.size
                    let positions = layout  // the nested function below isn't on the main actor
                    Canvas { context, _ in
                        func point(_ node: String) -> CGPoint? {
                            positions[node].map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                        }
                        for (a, b) in graph.edges {
                            guard let p = point(a), let q = point(b) else { continue }
                            var path = Path()
                            path.move(to: p)
                            path.addLine(to: q)
                            let lit = selected == a || selected == b
                            context.stroke(path, with: .color(lit ? Theme.attention : Theme.hairline), lineWidth: lit ? 2 : 1)
                        }
                        for node in graph.nodes {
                            guard let p = point(node) else { continue }
                            let isEntity = node.hasPrefix("e:")
                            let radius: CGFloat = isEntity ? 7 : 11
                            let rect = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
                            let shape = isEntity ? Path(roundedRect: rect, cornerRadius: 3) : Path(ellipseIn: rect)
                            context.fill(shape, with: .color(node == selected ? Theme.attention : (isEntity ? Theme.intact : Theme.primary)))
                            if isEntity, let entity = index.entities[String(node.dropFirst(2))] {
                                let label = Text(String(entity.kind == .phone ? entity.value : entity.display).prefix(18))
                                    .font(.caption2)
                                    .foregroundStyle(Theme.secondary)
                                context.draw(label, at: CGPoint(x: p.x, y: p.y + 16))
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        selected = graph.nodes.min { lhs, rhs in
                            distance(lhs, location, size) < distance(rhs, location, size)
                        }.flatMap { distance($0, location, size) < 30 ? $0 : nil }
                    }
                }
                .pane(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Graph of \(graph.nodes.filter { $0.hasPrefix("i:") }.count) captures linked by \(index.shared.count) shared names, numbers or links. The Shared list holds the same links.")

                selection
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            .task(id: graph.nodes) {
                let nodes = graph.nodes, edges = graph.edges
                layout = await Task.detached(priority: .userInitiated) {
                    ForceLayout.layout(nodes: nodes, edges: edges)
                }.value
            }
        }
    }

    @ViewBuilder private var selection: some View {
        if let selected, selected.hasPrefix("e:"), let entity = index.entities[String(selected.dropFirst(2))] {
            Card {
                EntityRow(entity: entity, others: nil)
                ForEach(index.itemsByEntity[entity.id] ?? [], id: \.self) { id in
                    NavigationLink(value: id) { ConnectionRow(id: id, through: []) }.buttonStyle(.plain)
                }
            }
        } else if let selected, selected.hasPrefix("i:"), let id = UUID(uuidString: String(selected.dropFirst(2))) {
            Card {
                NavigationLink(value: id) {
                    ConnectionRow(id: id, through: (index.entitiesByItem[id] ?? []).compactMap { index.entities[$0] }
                        .filter { (index.itemsByEntity[$0.id]?.count ?? 0) > 1 })
                }
                .buttonStyle(.plain)
            }
        } else {
            Text("Circles are captures; squares are names, numbers and links that more than one capture mentions. Tap one.")
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func distance(_ node: String, _ location: CGPoint, _ size: CGSize) -> CGFloat {
        guard let p = layout[node] else { return .infinity }
        return hypot(p.x * size.width - location.x, p.y * size.height - location.y)
    }
}
