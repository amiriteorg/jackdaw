import Foundation

/// A guided checklist of places or shots to capture (move-in, a rental car, a claim), filed
/// into one library folder. Each step is captured with the camera; a step is done when it
/// has a capture. Kept in the library only: nothing here is signed.
public struct Walkthrough: Codable, Hashable, Identifiable, Sendable {
    public struct Step: Codable, Hashable, Identifiable, Sendable {
        public var id: UUID
        /// The place or subject: "Kitchen". Used as the capture's title in the library.
        public var title: String
        /// What to capture there: "oven, sink, floor".
        public var shots: String
        public var notes: String

        public init(id: UUID = UUID(), title: String, shots: String = "", notes: String = "") {
            self.id = id
            self.title = title
            self.shots = shots
            self.notes = notes
        }

        /// A step from template text: "Kitchen: oven, sink, floor" (the part after the colon
        /// is the shots).
        public init(parsing line: String) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            self.init(title: parts.first ?? line, shots: parts.count > 1 ? parts[1] : "")
        }

        /// The title as captures are named after it.
        public var captureTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public var id: UUID
    public var name: String
    /// The template it started from; nil for a custom walkthrough.
    public var template: WalkthroughTemplate.Kind?
    /// The library folder its captures are filed under.
    public var folder: String
    public var steps: [Step]
    public var createdAt: Date
    public var finishedAt: Date?
    /// An earlier walkthrough to compare against: a move-out names its move-in.
    public var comparesTo: UUID?

    public init(id: UUID = UUID(), name: String, template: WalkthroughTemplate.Kind? = nil, folder: String,
                steps: [Step], createdAt: Date = Date(), finishedAt: Date? = nil, comparesTo: UUID? = nil) {
        self.id = id
        self.name = name
        self.template = template
        self.folder = folder
        self.steps = steps
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.comparesTo = comparesTo
    }

    /// A new walkthrough from `template`, with fresh step ids.
    public init(template: WalkthroughTemplate, name: String? = nil, folder: String, createdAt: Date = Date()) {
        self.init(name: name ?? template.name, template: template.kind, folder: folder,
                  steps: template.steps.map(Step.init(parsing:)), createdAt: createdAt)
    }

    // MARK: Editing

    /// Adds a step at the end, or at `index`. Blank titles are refused (returns nil).
    @discardableResult
    public mutating func addStep(_ title: String, shots: String = "", at index: Int? = nil) -> Step? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let step = Step(title: trimmed, shots: shots.trimmingCharacters(in: .whitespacesAndNewlines))
        steps.insert(step, at: min(max(0, index ?? steps.count), steps.count))
        return step
    }

    public mutating func removeSteps(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where steps.indices.contains(index) { steps.remove(at: index) }
    }

    /// Moves the steps at `offsets` to before `destination` (an index in the list as it was),
    /// as a list's drag to reorder reports it.
    public mutating func moveSteps(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let moving = offsets.sorted().filter { steps.indices.contains($0) }.map { steps[$0] }
        let before = offsets.filter { $0 < destination }.count
        removeSteps(at: offsets)
        let target = min(max(0, destination - before), steps.count)
        steps.insert(contentsOf: moving, at: target)
    }

    // MARK: Progress

    /// How far along it is, given the capture count of each step (by step id).
    public func progress(captures: [UUID: Int]) -> Progress {
        let done = steps.filter { (captures[$0.id] ?? 0) > 0 }.count
        return Progress(done: done, total: steps.count)
    }

    public struct Progress: Hashable, Sendable {
        public var done: Int
        public var total: Int
        public var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
        public var isComplete: Bool { total > 0 && done == total }
    }

    /// The step after `step` that has no capture yet, wrapping round; nil when all are done.
    public func nextOpenStep(after step: UUID?, captures: [UUID: Int]) -> Step? {
        guard !steps.isEmpty else { return nil }
        let start = step.flatMap { id in steps.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        for offset in 0..<steps.count {
            let candidate = steps[(start + offset) % steps.count]
            if (captures[candidate.id] ?? 0) == 0, candidate.id != step { return candidate }
        }
        return nil
    }

    // MARK: Summary

    /// One capture made for a step.
    public struct Capture: Hashable, Sendable {
        public var step: UUID
        public var at: Date
        public init(step: UUID, at: Date) {
            self.step = step
            self.at = at
        }
    }

    public struct Summary: Hashable, Sendable {
        public var stepsCovered: Int
        public var stepsTotal: Int
        public var captures: Int
        public var first: Date?
        public var last: Date?
        /// Steps still without a capture, in order.
        public var missing: [String]
        public var span: TimeInterval? { first.flatMap { start in last.map { $0.timeIntervalSince(start) } } }
    }

    /// Steps covered, captures and the time from the first capture to the last. Captures of
    /// steps that were since removed don't count.
    public func summary(of captures: [Capture]) -> Summary {
        let ids = Set(steps.map(\.id))
        let mine = captures.filter { ids.contains($0.step) }
        let covered = Set(mine.map(\.step))
        return Summary(stepsCovered: covered.count, stepsTotal: steps.count, captures: mine.count,
                       first: mine.map(\.at).min(), last: mine.map(\.at).max(),
                       missing: steps.filter { !covered.contains($0.id) }.map(\.title))
    }

    // MARK: Comparing with an earlier walkthrough

    /// The step in `earlier` that `step` should be compared with: the same title (ignoring
    /// case, spaces and punctuation), else the same place before any number or detail
    /// ("Bedroom 2" with "Bedroom 2", then "Bedroom"), else nil.
    public static func matchingStep(for step: Step, in earlier: Walkthrough) -> Step? {
        let key = normalized(step.title)
        if let exact = earlier.steps.first(where: { normalized($0.title) == key }) { return exact }
        let place = placeKey(step.title)
        guard !place.isEmpty else { return nil }
        return earlier.steps.first { placeKey($0.title) == place }
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// The leading words before a digit or bracket: "Bedroom 2 (front)" → "bedroom".
    static func placeKey(_ text: String) -> String {
        let head = text.prefix { !$0.isNumber && $0 != "(" && $0 != "-" && $0 != "," }
        return normalized(String(head))
    }

    /// A folder name not already in `existing`: `base`, else "base 2", "base 3"…
    public static func uniqueFolderName(_ base: String, existing: [String]) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "Walkthrough" : trimmed
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        var n = 2
        while taken.contains("\(name) \(n)".lowercased()) { n += 1 }
        return "\(name) \(n)"
    }
}

/// A ready-made list of steps. Templates are data: a name and one line per step,
/// "Place: what to capture".
public struct WalkthroughTemplate: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case moveIn, moveOut, rentalCar, insuranceClaim, marketplaceSale
    }

    public var kind: Kind
    public var name: String
    public var summary: String
    public var steps: [String]
    public var id: Kind { kind }

    /// The template a walkthrough of this kind is compared against, if any.
    public var comparesWith: Kind? { kind == .moveOut ? .moveIn : nil }

    public static func named(_ kind: Kind) -> WalkthroughTemplate { all.first { $0.kind == kind }! }

    private static let home = [
        "Front door: door, lock, frame, floor",
        "Hallway: walls, floor, ceiling, light",
        "Living room: walls, floor, windows, ceiling, sockets",
        "Kitchen: oven, hob, sink, worktops, cupboards, fridge, floor",
        "Bathroom: bath or shower, toilet, sink, tiles, extractor fan",
        "Bedroom 1: walls, floor, windows, wardrobe",
        "Bedroom 2: walls, floor, windows, wardrobe",
        "Meters: gas, electricity and water readings",
        "Smoke and CO alarms: each alarm",
        "Keys: every key handed over",
        "Outside: garden, balcony, bins"
    ]

    public static let all: [WalkthroughTemplate] = [
        WalkthroughTemplate(kind: .moveIn, name: "Move-in",
                            summary: "Every room as you find it, before you unpack.", steps: home),
        WalkthroughTemplate(kind: .moveOut, name: "Move-out",
                            summary: "The same rooms as you leave them, to compare with the move-in.", steps: home),
        WalkthroughTemplate(kind: .rentalCar, name: "Rental car",
                            summary: "All sides and the inside, at pick-up and return.", steps: [
                                "Front: bumper, bonnet, lights, number plate",
                                "Driver side: doors, wheels, mirror",
                                "Rear: bumper, boot, lights",
                                "Passenger side: doors, wheels, mirror",
                                "Roof and windscreen: chips and cracks",
                                "Wheels and tyres: each wheel",
                                "Interior: seats, dashboard, boot space",
                                "Dashboard: mileage and fuel level, warning lights",
                                "Paperwork: rental agreement, damage sheet"
                            ]),
        WalkthroughTemplate(kind: .insuranceClaim, name: "Insurance claim",
                            summary: "The damage, its cause and its extent.", steps: [
                                "Overview: the whole scene from a distance",
                                "Damage: each damaged area, close up",
                                "Cause: what caused it, if visible",
                                "Scale: damage next to something of known size",
                                "Serial numbers: labels of damaged items",
                                "Receipts: proof of purchase or value",
                                "Surroundings: street sign, building, weather"
                            ]),
        WalkthroughTemplate(kind: .marketplaceSale, name: "Marketplace sale",
                            summary: "The item's condition at handover.", steps: [
                                "Front: the whole item",
                                "Back and sides: the whole item",
                                "Close-ups: wear, marks and defects",
                                "Serial number: label or engraving",
                                "Working: the item switched on or in use",
                                "Accessories: everything included",
                                "Packaging: box and contents as handed over"
                            ])
    ]
}
