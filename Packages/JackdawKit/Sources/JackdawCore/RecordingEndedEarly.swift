import Foundation

/// A recording that ended with an error, carrying the settings it was recorded with, so
/// what was written can still be signed with them.
public struct RecordingEndedEarly: LocalizedError, Sendable {
    public var reason: String
    public var settings: [String: String]

    public init(reason: String, settings: [String: String]) {
        self.reason = reason
        self.settings = settings
    }

    public var errorDescription: String? { reason }

    /// The settings to sign a partial recording with: those it was recorded with (when the
    /// error carries them) and how it ended.
    public static func partialSettings(after failure: Error) -> [String: String] {
        var settings = (failure as? RecordingEndedEarly)?.settings ?? [:]
        settings["ended"] = "recording stopped early: \(failure.localizedDescription)"
        return settings
    }
}
