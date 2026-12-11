import Foundation

/// What a library item's check comes to, from the hash recorded at capture, the file's hash
/// now, and its Content Credentials.
public enum IntegrityVerdict: Equatable, Sendable {
    case intact
    /// The file differs from what was recorded, or its Content Credentials fail.
    case altered
    /// The check couldn't be made; says nothing about whether the file changed.
    case unchecked(reason: String)
    /// The signature is intact, but the capture changed before it was signed: its own signed
    /// record says the hash at signing didn't match the one taken at capture.
    case changedBeforeSigning

    /// - Parameters:
    ///   - recorded: the SHA-256 recorded at capture.
    ///   - current: the file's SHA-256 now; nil when the file couldn't be read.
    ///   - report: the Content Credentials check; nil when it couldn't be made.
    public static func of(recorded: String, current: String?, report: VerificationReport?) -> IntegrityVerdict {
        guard let current else { return .unchecked(reason: "The file couldn't be read, so it wasn't checked.") }
        if current != recorded { return .altered }
        guard let report else {
            return .unchecked(reason: "The file matches the hash recorded at capture, but its Content Credentials couldn't be read.")
        }
        guard report.isIntact else { return .altered }
        if case .afterUnlock(hashMatched: false) = SigningCoverage(signedSettings: report.signedCaptureSettings) {
            return .changedBeforeSigning
        }
        return .intact
    }
}

/// When a capture was signed, from its own signed record: at the moment of capture, or
/// later, which leaves the time in between outside the signature.
public enum SigningCoverage: Equatable, Sendable {
    case atCapture
    /// Taken from the lock screen and signed after the next unlock; `hashMatched` says
    /// whether the hash taken at capture matched at signing (nil: there was none).
    case afterUnlock(hashMatched: Bool?)
    /// Recovered and signed after the app stopped during the recording.
    case recovered

    public init(signedSettings: [String: String]) {
        let origin = signedSettings["origin"] ?? ""
        if origin.hasPrefix("lock screen") {
            let check = signedSettings["sha256_at_capture_check"] ?? ""
            self = .afterUnlock(hashMatched: check == "matches" ? true : (check.hasPrefix("MISMATCH") ? false : nil))
        } else if origin.hasPrefix("recovered") {
            self = .recovered
        } else {
            self = .atCapture
        }
    }

    /// What the signature covers, when it isn't simply "since capture".
    public var note: String? {
        switch self {
        case .atCapture: nil
        case .afterUnlock(hashMatched: true):
            "Taken from the lock screen and signed after the next unlock. Its hash then matched the one taken at capture."
        case .afterUnlock(hashMatched: false):
            "Taken from the lock screen and signed after the next unlock, but its hash then didn't match the one taken at capture: it changed in between. The signature covers only the changed file."
        case .afterUnlock(hashMatched: nil):
            "Taken from the lock screen and signed after the next unlock. There was no hash from the moment of capture to compare, so the time before signing isn't covered."
        case .recovered:
            "Recovered and signed after the app stopped during the recording. The time before signing isn't covered."
        }
    }
}
