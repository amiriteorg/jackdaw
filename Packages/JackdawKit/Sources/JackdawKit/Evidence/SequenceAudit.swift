import Foundation

/// Checks a set of captures against their signing sequence.
public struct SequenceAudit: Sendable, Equatable {
    /// Lowest and highest sequence numbers present.
    public var range: ClosedRange<Int>?
    /// Numbers missing between the lowest and highest present (removed captures).
    public var missing: [Int]
    /// Numbers whose recorded previous hash doesn't match the capture before them,
    /// although that capture is present: the chain was altered.
    public var broken: [Int]
    /// Captures from before the sequence existed.
    public var unsequenced: Int

    public var isUnbroken: Bool { missing.isEmpty && broken.isEmpty }

    public init(items: [EvidenceItem]) {
        let linked = items.compactMap { item in item.sequence.map { (link: $0, sha: item.sha256) } }
            .sorted { $0.link.number < $1.link.number }
        unsequenced = items.count - linked.count
        guard let first = linked.first?.link.number, let last = linked.last?.link.number else {
            range = nil; missing = []; broken = []
            return
        }
        range = first...last
        let byNumber = Dictionary(linked.map { ($0.link.number, $0) }, uniquingKeysWith: { a, _ in a })
        missing = (first...last).filter { byNumber[$0] == nil }
        broken = linked.compactMap { entry in
            guard let previous = byNumber[entry.link.number - 1] else { return nil }
            return entry.link.previousSHA256 == previous.sha ? nil : entry.link.number
        }
    }
}
