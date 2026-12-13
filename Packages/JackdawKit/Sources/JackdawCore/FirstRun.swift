import Foundation

/// The hands-on first run: take a capture, watch it seal, check it, then watch the check
/// catch a copy with one byte changed. One plain line per step, worded for someone new to
/// this or for someone who knows cameras. Every step can be skipped.
public enum FirstRun {
    public enum Experience: String, Sendable, CaseIterable {
        case new, knowsCameras
    }

    public enum Step: Equatable, Sendable {
        /// "New to this" or "I know cameras".
        case ask
        /// Waiting for the first capture.
        case take
        /// Taken, waiting for its signature.
        case sealing
        /// Signed: offer to check it.
        case sealed
        /// The check of the capture itself, then of the altered copy.
        case check
        case altered
        case done
    }

    public enum Event: Sendable {
        case chose(Experience)
        /// A capture is waiting in the signing queue.
        case queued
        /// The capture is signed and in the library.
        case signed
        case openCheck
        case alter
        case skip
    }

    /// The step after `event`; events that don't fit the step leave it where it is.
    public static func next(_ step: Step, on event: Event) -> Step {
        if case .skip = event { return .done }
        switch (step, event) {
        case (.ask, .chose): return .take
        case (.take, .queued): return .sealing
        // A capture can be signed before the queue was ever seen (a fast photo).
        case (.take, .signed), (.sealing, .signed): return .sealed
        case (.sealed, .openCheck): return .check
        case (.check, .alter): return .altered
        default: return step
        }
    }

    /// The step's one line. `cameraAvailable` false: the capture step offers sound instead.
    public static func line(_ step: Step, _ experience: Experience, cameraAvailable: Bool = true) -> String {
        let new = experience == .new
        switch step {
        case .ask:
            return "A quick hands-on run: take a photo, watch it seal, then check it."
        case .take:
            if !cameraAvailable {
                return "The camera isn't available. Switch to AUDIO and record a few seconds instead."
            }
            return new ? "Take a photo of anything with the round button."
                       : "Take a photo. It's signed on this iPhone the moment it's taken."
        case .sealing:
            return new ? "Sealing it, so anyone can later tell if a single byte changes."
                       : "Signing: the file's SHA-256 goes into Content Credentials, signed with a key in the Secure Enclave."
        case .sealed:
            return new ? "Sealed. Now check it, the way anyone you send it to could."
                       : "Signed. Verify it as a recipient would, offline."
        case .check:
            return new ? "INTACT: the file is exactly as it was when it was sealed."
                       : "The hash matches the one recorded at capture and the signature validates."
        case .altered:
            return new ? "ALTERED: a copy with one byte changed fails the check. Your photo is untouched."
                       : "One byte flipped in a temporary copy: the hash no longer matches. The original is untouched."
        case .done:
            return ""
        }
    }

    /// How the capture controls work, under the capture step's line: the tips the capture
    /// screen used to write over the viewfinder. Nil for the other steps, and when the camera
    /// isn't there to try them on.
    public static func tip(_ step: Step, _ experience: Experience, cameraAvailable: Bool = true) -> String? {
        guard step == .take, cameraAvailable else { return nil }
        return experience == .new
            ? "Touch and hold the round button to see what it will sign into the photo."
            : "Touch and hold the shutter to see what the next capture signs. MANUAL sets focus, shutter, ISO, white balance and EV, signed with each capture."
    }
}
