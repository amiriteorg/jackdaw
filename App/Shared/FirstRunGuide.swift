import Foundation
import JackdawKit
import Observation

/// The hands-on first run, as it goes: which step it is on (`FirstRun`), the reader's
/// experience, and the capture it is following. In memory only: closing the app ends it, and
/// Settings starts it again. The capture it makes stays in the library like any other.
@MainActor @Observable
final class FirstRunGuide {
    static let shared = FirstRunGuide()

    /// nil when no walkthrough is running.
    private(set) var step: FirstRun.Step?
    private(set) var experience = FirstRun.Experience.new
    /// The library's items when the capture step began: the walkthrough's capture is the first
    /// signed item not among them.
    private var before: Set<UUID> = []
    /// The capture being followed, once signed.
    private(set) var capture: EvidenceItem?

    static let experienceKey = "firstRunExperience"

    var isRunning: Bool { step != nil && step != .done }

    /// Starts at the question; the intro's Start and Settings both call this.
    func begin() {
        capture = nil
        before = []
        step = .ask
        if let stored = UserDefaults.standard.string(forKey: Self.experienceKey),
           let known = FirstRun.Experience(rawValue: stored) {
            experience = known
        }
    }

    func choose(_ experience: FirstRun.Experience, library: [EvidenceItem]) {
        self.experience = experience
        UserDefaults.standard.set(experience.rawValue, forKey: Self.experienceKey)
        before = Set(library.map(\.id))
        advance(.chose(experience))
    }

    /// Follows the library and the signing queue to move from taking to sealed.
    func observe(library: [EvidenceItem], pending: Int) {
        guard let step, step == .take || step == .sealing else { return }
        if let made = library.first(where: { !before.contains($0.id) && $0.derivedFrom == nil }) {
            capture = made
            advance(.signed)
        } else if pending > 0 {
            advance(.queued)
        }
    }

    func openCheck() { advance(.openCheck) }
    func altered() { advance(.alter) }

    func skip() {
        advance(.skip)
        step = nil
    }

    private func advance(_ event: FirstRun.Event) {
        guard let step else { return }
        self.step = FirstRun.next(step, on: event)
    }
}
