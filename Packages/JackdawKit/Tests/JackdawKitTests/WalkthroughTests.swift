import Foundation
import Testing
@testable import JackdawCore

@Suite("Walkthroughs: templates, editing, progress, summary and comparison")
struct WalkthroughTests {
    static func titles(_ walkthrough: Walkthrough) -> [String] { walkthrough.steps.map(\.title) }

    @Test("Every template kind has a template with steps, and template lines parse into place and shots")
    func templates() {
        #expect(Set(WalkthroughTemplate.all.map(\.kind)) == Set(WalkthroughTemplate.Kind.allCases))
        for template in WalkthroughTemplate.all {
            #expect(!template.steps.isEmpty, "\(template.name)")
            #expect(!template.name.isEmpty)
        }
        let step = Walkthrough.Step(parsing: "Kitchen: oven, sink, floor")
        #expect(step.title == "Kitchen")
        #expect(step.shots == "oven, sink, floor")
        let bare = Walkthrough.Step(parsing: "Keys")
        #expect(bare.title == "Keys")
        #expect(bare.shots == "")
        // Only the first colon splits.
        #expect(Walkthrough.Step(parsing: "Dashboard: time 10:30").shots == "time 10:30")
        #expect(WalkthroughTemplate.named(.moveOut).comparesWith == .moveIn)
        #expect(WalkthroughTemplate.named(.rentalCar).comparesWith == nil)
    }

    @Test("A walkthrough from a template gets fresh step ids each time")
    func fromTemplate() {
        let template = WalkthroughTemplate.named(.moveIn)
        let a = Walkthrough(template: template, folder: "Flat 3")
        let b = Walkthrough(template: template, folder: "Flat 3")
        #expect(a.steps.count == template.steps.count)
        #expect(a.name == "Move-in")
        #expect(a.template == .moveIn)
        #expect(Set(a.steps.map(\.id)).isDisjoint(with: Set(b.steps.map(\.id))))
        #expect(Self.titles(a) == Self.titles(b))
    }

    @Test("Steps can be added, removed and reordered; blank steps are refused")
    func editing() {
        var walkthrough = Walkthrough(name: "Custom", folder: "F", steps: ["A", "B", "C", "D"].map { .init(title: $0) })
        #expect(walkthrough.addStep("  ") == nil)
        #expect(walkthrough.addStep(" E ", shots: " close up ")?.title == "E")
        #expect(walkthrough.steps.last?.shots == "close up")
        walkthrough.addStep("Start", at: 0)
        #expect(Self.titles(walkthrough) == ["Start", "A", "B", "C", "D", "E"])
        walkthrough.addStep("Far", at: 99)
        #expect(walkthrough.steps.last?.title == "Far")
        walkthrough.removeSteps(at: IndexSet([0, 6]))
        #expect(Self.titles(walkthrough) == ["A", "B", "C", "D", "E"])
        // Drag A to after C (destination is an index in the list before the move).
        walkthrough.moveSteps(fromOffsets: IndexSet([0]), toOffset: 3)
        #expect(Self.titles(walkthrough) == ["B", "C", "A", "D", "E"])
        // Drag E to the top.
        walkthrough.moveSteps(fromOffsets: IndexSet([4]), toOffset: 0)
        #expect(Self.titles(walkthrough) == ["E", "B", "C", "A", "D"])
        // Several at once keep their order.
        walkthrough.moveSteps(fromOffsets: IndexSet([0, 2]), toOffset: 5)
        #expect(Self.titles(walkthrough) == ["B", "A", "D", "E", "C"])
        walkthrough.removeSteps(at: IndexSet([42]))
        #expect(walkthrough.steps.count == 5)
    }

    @Test("Progress counts steps with at least one capture")
    func progress() {
        let walkthrough = Walkthrough(template: .named(.rentalCar), folder: "Car")
        let ids = walkthrough.steps.map(\.id)
        let none = walkthrough.progress(captures: [:])
        #expect(none.done == 0)
        #expect(none.total == ids.count)
        #expect(!none.isComplete)
        let some = walkthrough.progress(captures: [ids[0]: 3, ids[1]: 0, ids[2]: 1, UUID(): 5])
        #expect(some.done == 2)
        #expect(abs(some.fraction - 2 / Double(ids.count)) < 1e-9)
        let all = walkthrough.progress(captures: Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) }))
        #expect(all.isComplete)
        #expect(Walkthrough(name: "Empty", folder: "F", steps: []).progress(captures: [:]).fraction == 0)
    }

    @Test("The next open step skips done ones and wraps round")
    func nextOpenStep() {
        let walkthrough = Walkthrough(name: "W", folder: "F", steps: ["A", "B", "C", "D"].map { .init(title: $0) })
        let ids = walkthrough.steps.map(\.id)
        #expect(walkthrough.nextOpenStep(after: nil, captures: [:])?.title == "A")
        #expect(walkthrough.nextOpenStep(after: ids[0], captures: [ids[0]: 1, ids[1]: 1])?.title == "C")
        #expect(walkthrough.nextOpenStep(after: ids[3], captures: [ids[0]: 1, ids[3]: 1])?.title == "B")
        let allDone = Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) })
        #expect(walkthrough.nextOpenStep(after: ids[1], captures: allDone) == nil)
        // The step being captured isn't offered as its own next step.
        #expect(walkthrough.nextOpenStep(after: ids[2], captures: [ids[0]: 1, ids[1]: 1, ids[3]: 1]) == nil)
    }

    @Test("The summary gives steps covered, captures, the time span and what is missing")
    func summary() {
        let walkthrough = Walkthrough(name: "W", folder: "F", steps: ["Hall", "Kitchen", "Bath"].map { .init(title: $0) })
        let ids = walkthrough.steps.map(\.id)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let captures = [
            Walkthrough.Capture(step: ids[1], at: t0.addingTimeInterval(600)),
            Walkthrough.Capture(step: ids[0], at: t0),
            Walkthrough.Capture(step: ids[0], at: t0.addingTimeInterval(30)),
            // A capture for a step removed since doesn't count.
            Walkthrough.Capture(step: UUID(), at: t0.addingTimeInterval(9000))
        ]
        let summary = walkthrough.summary(of: captures)
        #expect(summary.stepsCovered == 2)
        #expect(summary.stepsTotal == 3)
        #expect(summary.captures == 3)
        #expect(summary.first == t0)
        #expect(summary.span == 600)
        #expect(summary.missing == ["Bath"])
        let empty = walkthrough.summary(of: [])
        #expect(empty.span == nil)
        #expect(empty.missing == ["Hall", "Kitchen", "Bath"])
    }

    @Test("A move-out step finds its move-in step by title, then by place")
    func matching() {
        let moveIn = Walkthrough(template: .named(.moveIn), folder: "In")
        var moveOut = Walkthrough(template: .named(.moveOut), folder: "Out")
        moveOut.addStep("bedroom 2!")
        moveOut.addStep("Bedroom 3 (loft)")
        moveOut.addStep("Garage")
        for step in moveOut.steps.prefix(WalkthroughTemplate.named(.moveIn).steps.count) {
            #expect(Walkthrough.matchingStep(for: step, in: moveIn)?.title == step.title)
        }
        let byCase = moveOut.steps.first { $0.title == "bedroom 2!" }!
        #expect(Walkthrough.matchingStep(for: byCase, in: moveIn)?.title == "Bedroom 2")
        let byPlace = moveOut.steps.first { $0.title == "Bedroom 3 (loft)" }!
        #expect(Walkthrough.matchingStep(for: byPlace, in: moveIn)?.title == "Bedroom 1")
        let none = moveOut.steps.first { $0.title == "Garage" }!
        #expect(Walkthrough.matchingStep(for: none, in: moveIn) == nil)
    }

    @Test("New folder names don't collide with existing ones")
    func folderNames() {
        #expect(Walkthrough.uniqueFolderName("Move-in", existing: []) == "Move-in")
        #expect(Walkthrough.uniqueFolderName("Move-in", existing: ["move-in", "Move-in 2"]) == "Move-in 3")
        #expect(Walkthrough.uniqueFolderName("  ", existing: []) == "Walkthrough")
    }

    @Test("Walkthroughs round-trip through JSON")
    func codable() throws {
        var walkthrough = Walkthrough(template: .named(.moveOut), folder: "Out", createdAt: Date(timeIntervalSince1970: 5))
        walkthrough.comparesTo = UUID()
        walkthrough.steps[0].notes = "Scuff by the door was there before"
        walkthrough.finishedAt = Date(timeIntervalSince1970: 99)
        let data = try JSONEncoder().encode([walkthrough])
        #expect(try JSONDecoder().decode([Walkthrough].self, from: data) == [walkthrough])
    }
}
