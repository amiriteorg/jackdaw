import Foundation

/// What a library item's check comes to, from the hash recorded at capture, the file's hash
/// now, and its Content Credentials.
public enum IntegrityVerdict: Equatable, Sendable {
    case intact
    /// The file differs from what was recorded, or its Content Credentials fail.
    case altered
    /// The check couldn't be made; says nothing about whether the file changed.
    case unchecked(reason: String)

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
        return report.isIntact ? .intact : .altered
    }
}
