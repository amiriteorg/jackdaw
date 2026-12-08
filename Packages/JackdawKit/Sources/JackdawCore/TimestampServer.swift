import Foundation

/// The RFC 3161 timestamp server: which address is used, and which are refused.
///
/// Only HTTPS. Over plain HTTP anyone on the network sees each request, with its time and
/// the hash that later sits in the published file, and so could tie the file to the phone.
public enum TimestampServer {
    public static let defaultURL = "https://timestamp.sectigo.com"
    public static let defaultName = "Sectigo"
    /// Earlier defaults, moved to the current one.
    static let retiredDefaults: Set<String> = ["http://timestamp.digicert.com"]

    /// The server for an address, or nil when it can't be used: not HTTPS, or no host.
    public static func url(_ address: String) -> URL? {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    /// The address to use for one stored by an earlier version (nil when never set).
    public static func migrated(_ stored: String?) -> String {
        guard let stored, !retiredDefaults.contains(stored) else { return defaultURL }
        return stored
    }
}
