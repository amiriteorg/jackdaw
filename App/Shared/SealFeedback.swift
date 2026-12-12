import AudioToolbox
import CoreHaptics
import Foundation
import JackdawKit
import Observation
import UIKit

/// The moment a capture is signed, told apart from the shutter press: a soft two-step haptic,
/// an optional short tone made for Jackdaw (`App/Resources/Sounds`, rendered by
/// `scripts/brand/render-seal-sounds.swift`), and the library thumbnail drawing its hash and
/// settling into the intact green.
///
/// What may play is decided by `SealCue` from `conditions`, which the capture screen keeps
/// current: nothing in discreet mode, and never a sound or buzz while a microphone is live.
/// Other features call `SealFeedback.play(kind:)` (a timestamp that lands later, for one).
@MainActor @Observable
final class SealFeedback {
    static let shared = SealFeedback()

    enum Kind {
        /// A capture was signed.
        case sealed
        /// A trusted timestamp arrived for a capture already signed.
        case timestamped
    }

    /// The state the rules read. The capture screen (always the root view) writes it.
    @ObservationIgnored var conditions = SealCue.Conditions()
    struct Seal: Equatable {
        let id: UUID
        let at: Date
    }

    /// The capture the thumbnail is marking, and when; nil once the moment has passed.
    private(set) var sealing: Seal?

    @ObservationIgnored private var engine: CHHapticEngine?
    @ObservationIgnored private var sounds: [Kind: SystemSoundID] = [:]
    @ObservationIgnored private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    static func play(kind: Kind, item: UUID? = nil) {
        shared.play(kind, item: item)
    }

    func play(_ kind: Kind, item: UUID? = nil) {
        let channels = SealCue.channels(for: conditions)
        if channels.visual, let item, kind == .sealed { sealing = Seal(id: item, at: Date()) }
        if channels.haptic { haptic(kind) }
        if channels.sound { sound(kind) }
    }

    /// The thumbnail has finished marking `id`.
    func settled(_ id: UUID) {
        if sealing?.id == id { sealing = nil }
    }

    // MARK: Haptic

    /// Sealed: a crisp tap, then a softer, duller one, like a stamp pressed and lifted. The
    /// shutter is one rigid impact; this never sounds like it. Timestamped: a single soft tap.
    private func haptic(_ kind: Kind) {
        guard supportsHaptics, let engine = startedEngine() else {
            fallbackHaptic(kind)
            return
        }
        let events: [CHHapticEvent]
        switch kind {
        case .sealed:
            events = [
                CHHapticEvent(eventType: .hapticTransient, parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.55),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.75)
                ], relativeTime: 0),
                CHHapticEvent(eventType: .hapticTransient, parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.35),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.2)
                ], relativeTime: 0.085)
            ]
        case .timestamped:
            events = [
                CHHapticEvent(eventType: .hapticTransient, parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.35),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
                ], relativeTime: 0)
            ]
        }
        do {
            let player = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            fallbackHaptic(kind)
        }
    }

    private func startedEngine() -> CHHapticEngine? {
        if engine == nil {
            guard let made = try? CHHapticEngine() else { return nil }
            // Haptics only: the engine then never touches audio, so a recording's audio
            // session is left exactly as it is.
            made.playsHapticsOnly = true
            made.isAutoShutdownEnabled = true
            made.resetHandler = { [weak self] in
                Task { @MainActor in self?.engine = nil }
            }
            made.stoppedHandler = { [weak self] _ in
                Task { @MainActor in self?.engine = nil }
            }
            engine = made
        }
        do {
            try engine?.start()
            return engine
        } catch {
            engine = nil
            return nil
        }
    }

    private func fallbackHaptic(_ kind: Kind) {
        let first = UIImpactFeedbackGenerator(style: kind == .sealed ? .light : .soft)
        first.impactOccurred(intensity: 0.7)
        guard kind == .sealed else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(85))
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.5)
        }
    }

    // MARK: Sound

    /// A system sound: played by the system's sound server, so the app's audio session is
    /// never activated or changed, and it follows the ring/silent switch like any other.
    private func sound(_ kind: Kind) {
        if sounds[kind] == nil {
            let name = kind == .sealed ? "seal" : "timestamp"
            guard let url = Bundle.main.url(forResource: name, withExtension: "caf") else { return }
            var id: SystemSoundID = 0
            guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError else { return }
            sounds[kind] = id
        }
        if let id = sounds[kind] { AudioServicesPlaySystemSound(id) }
    }
}
