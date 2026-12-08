import Foundation

/// Which captures mention which entities, and so which captures are connected to each other.
public struct CaseIndex: Sendable {
    /// Every entity found, by `Entity.id`.
    public let entities: [String: Entity]
    /// Entity ids found in each capture, in the order found.
    public let entitiesByItem: [UUID: [String]]
    /// Captures that mention each entity id, oldest first when built with dates.
    public let itemsByEntity: [String: [UUID]]

    public init(entitiesByItem found: [UUID: [Entity]], order: [UUID] = []) {
        var entities: [String: Entity] = [:]
        var byItem: [UUID: [String]] = [:]
        var byEntity: [String: [UUID]] = [:]
        let ids = order.isEmpty ? found.keys.sorted { $0.uuidString < $1.uuidString } : order.filter { found[$0] != nil }
        for id in ids {
            for entity in found[id] ?? [] {
                if entities[entity.id] == nil { entities[entity.id] = entity }
                if byItem[id, default: []].contains(entity.id) { continue }
                byItem[id, default: []].append(entity.id)
                byEntity[entity.id, default: []].append(id)
            }
        }
        self.entities = entities
        self.entitiesByItem = byItem
        self.itemsByEntity = byEntity
    }

    /// Runs the extractor over each capture's text. `texts` keeps the caller's order.
    public static func build(texts: [(id: UUID, text: String)], defaultRegion: String? = nil) -> CaseIndex {
        var found: [UUID: [Entity]] = [:]
        for entry in texts where !entry.text.isEmpty {
            found[entry.id] = EntityExtractor.extract(from: entry.text, defaultRegion: defaultRegion)
        }
        return CaseIndex(entitiesByItem: found, order: texts.map(\.id))
    }

    /// Entities of one kind (or all), most-mentioned first, then alphabetically.
    public func ranked(_ kind: Entity.Kind? = nil) -> [Entity] {
        entities.values
            .filter { kind == nil || $0.kind == kind }
            .sorted {
                let left = itemsByEntity[$0.id]?.count ?? 0, right = itemsByEntity[$1.id]?.count ?? 0
                return left != right ? left > right : $0.display.localizedStandardCompare($1.display) == .orderedAscending
            }
    }

    /// Entities mentioned by two or more captures: the threads that tie a case together.
    public var shared: [Entity] {
        ranked().filter { (itemsByEntity[$0.id]?.count ?? 0) > 1 }
    }

    /// Other captures that share an entity with `id`, with what they share, most-shared first.
    public func connections(of id: UUID) -> [(item: UUID, through: [Entity])] {
        var through: [UUID: [Entity]] = [:]
        var order: [UUID] = []
        for entityID in entitiesByItem[id] ?? [] {
            guard let entity = entities[entityID] else { continue }
            for other in itemsByEntity[entityID] ?? [] where other != id {
                if through[other] == nil { order.append(other) }
                through[other, default: []].append(entity)
            }
        }
        return order
            .map { (item: $0, through: through[$0] ?? []) }
            .sorted { $0.through.count > $1.through.count }
    }
}

/// A force-directed layout for a small node-link graph: connected nodes pull together,
/// all nodes push apart. Deterministic, so the same case draws the same way each time.
public enum ForceLayout {
    public struct Point: Hashable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
    }

    /// Positions for `nodes` in the unit square (0...1 on both axes).
    public static func layout(nodes: [String], edges: [(String, String)], iterations: Int = 300) -> [String: Point] {
        let count = nodes.count
        guard count > 0 else { return [:] }
        if count == 1 { return [nodes[0]: Point(x: 0.5, y: 0.5)] }
        let index = Dictionary(nodes.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let links = edges.compactMap { edge -> (Int, Int)? in
            guard let a = index[edge.0], let b = index[edge.1], a != b else { return nil }
            return (a, b)
        }
        // Start on a circle (golden-angle spiral), so the result doesn't depend on randomness.
        var x = [Double](repeating: 0, count: count), y = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let radius = 0.45 * (Double(i) + 0.5).squareRoot() / Double(count).squareRoot()
            let angle = Double(i) * 2.399_963_229_728_653
            x[i] = 0.5 + radius * cos(angle)
            y[i] = 0.5 + radius * sin(angle)
        }
        let k = (1.0 / Double(count)).squareRoot()
        var temperature = 0.1
        let cooling = temperature / Double(max(iterations, 1))
        for _ in 0..<iterations {
            var dx = [Double](repeating: 0, count: count), dy = [Double](repeating: 0, count: count)
            for i in 0..<count {
                for j in (i + 1)..<count {
                    var ddx = x[i] - x[j], ddy = y[i] - y[j]
                    var distance = (ddx * ddx + ddy * ddy).squareRoot()
                    if distance < 1e-6 { ddx = 1e-3 * Double(i - j); ddy = 1e-3; distance = 1e-3 }
                    let force = k * k / distance
                    dx[i] += ddx / distance * force; dy[i] += ddy / distance * force
                    dx[j] -= ddx / distance * force; dy[j] -= ddy / distance * force
                }
            }
            for (a, b) in links {
                let ddx = x[a] - x[b], ddy = y[a] - y[b]
                let distance = max((ddx * ddx + ddy * ddy).squareRoot(), 1e-6)
                let force = distance * distance / k
                dx[a] -= ddx / distance * force; dy[a] -= ddy / distance * force
                dx[b] += ddx / distance * force; dy[b] += ddy / distance * force
            }
            for i in 0..<count {
                // A gentle pull to the centre keeps unconnected parts on screen.
                dx[i] += (0.5 - x[i]) * 0.05; dy[i] += (0.5 - y[i]) * 0.05
                let length = max((dx[i] * dx[i] + dy[i] * dy[i]).squareRoot(), 1e-9)
                let step = min(length, temperature)
                x[i] += dx[i] / length * step
                y[i] += dy[i] / length * step
            }
            temperature = max(temperature - cooling, 0.002)
        }
        // Fit into the unit square with a margin.
        let minX = x.min()!, maxX = x.max()!, minY = y.min()!, maxY = y.max()!
        let span = max(maxX - minX, maxY - minY, 1e-9)
        var result: [String: Point] = [:]
        for i in 0..<count {
            let px = 0.05 + 0.9 * ((x[i] - minX) / span + (1 - (maxX - minX) / span) / 2)
            let py = 0.05 + 0.9 * ((y[i] - minY) / span + (1 - (maxY - minY) / span) / 2)
            result[nodes[i]] = Point(x: px, y: py)
        }
        return result
    }
}
