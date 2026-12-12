import Observation

/// Who has the microphone. The dictaphone, its pre-roll and the sound level meter each set
/// up the one shared audio session their own way (and the meter's measurement depends on
/// it staying as it set it), so only one of them may hold it at a time. The others refuse,
/// and say who has it.
@MainActor @Observable
final class MicrophoneBroker {
    static let shared = MicrophoneBroker()

    enum User: String {
        case dictaphone, preRoll, noiseMeter

        /// Who has it, for a refusal: "The dictaphone is using the microphone."
        var name: String {
            switch self {
            case .dictaphone: "The dictaphone"
            case .preRoll: "The dictaphone's pre-roll"
            case .noiseMeter: "The sound level meter"
            }
        }
    }

    private(set) var holder: User?

    /// Takes the microphone for `user`; false when someone else has it.
    @discardableResult
    func claim(_ user: User) -> Bool {
        guard holder == nil || holder == user else { return false }
        holder = user
        return true
    }

    /// Gives it back, if `user` has it.
    func release(_ user: User) {
        if holder == user { holder = nil }
    }

    /// Why `user` can't have it now, or nil when it can.
    func refusal(for user: User) -> String? {
        guard let holder, holder != user else { return nil }
        return "\(holder.name) is using the microphone. Stop it first."
    }
}
