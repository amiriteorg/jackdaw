import Foundation

/// What may mark the moment a capture is signed (or a timestamp lands): a short sound, a
/// haptic, and the library thumbnail settling into its intact state.
///
/// The rules live here, apart from the players, so they can be checked: discreet mode allows
/// nothing at all, and a live microphone (a recording, or the dictaphone's pre-roll) never
/// hears a sound or a buzz from the phone itself.
public enum SealCue {
    /// The person's choice in Settings.
    public enum Mode: String, CaseIterable, Identifiable, Sendable {
        case soundAndHaptic, hapticOnly, off
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .soundAndHaptic: "Sound and haptic"
            case .hapticOnly: "Haptic only"
            case .off: "Off"
            }
        }
    }

    /// The state of the app when a seal lands.
    public struct Conditions: Equatable, Sendable {
        public var mode: Mode
        /// Discreet mode: the screen is dark and nothing may give the phone away.
        public var discreet: Bool
        /// A recording is running or starting, or the pre-roll is listening.
        public var microphoneLive: Bool
        /// The app is in front; in the background a seal passes without a word.
        public var active: Bool

        public init(mode: Mode = .soundAndHaptic, discreet: Bool = false, microphoneLive: Bool = false, active: Bool = true) {
            self.mode = mode
            self.discreet = discreet
            self.microphoneLive = microphoneLive
            self.active = active
        }
    }

    public struct Channels: Equatable, Sendable {
        public var sound: Bool
        public var haptic: Bool
        /// The thumbnail draws the hash and turns green. Shown whatever the mode: it is the
        /// state of the capture, not a notification.
        public var visual: Bool

        public init(sound: Bool, haptic: Bool, visual: Bool) {
            self.sound = sound
            self.haptic = haptic
            self.visual = visual
        }

        public static let none = Channels(sound: false, haptic: false, visual: false)
    }

    public static func channels(for conditions: Conditions) -> Channels {
        guard !conditions.discreet, conditions.active else { return .none }
        // The microphone would carry the sound, and the motor's buzz, into the recording.
        let quiet = conditions.microphoneLive
        return Channels(sound: !quiet && conditions.mode == .soundAndHaptic,
                        haptic: !quiet && conditions.mode != .off,
                        visual: true)
    }

    /// Of the items in the library now, those to mark as just sealed: new since the last look,
    /// signed in the last `window` seconds (not a library loaded at launch), and captures
    /// rather than copies made from them.
    public static func justSealed(_ items: [EvidenceItem], previous: Set<UUID>, now: Date = Date(),
                                  window: TimeInterval = 20) -> [EvidenceItem] {
        items.filter { item in
            !previous.contains(item.id) && item.derivedFrom == nil
                && abs(now.timeIntervalSince(item.signature.signedAt)) <= window
        }
    }
}
