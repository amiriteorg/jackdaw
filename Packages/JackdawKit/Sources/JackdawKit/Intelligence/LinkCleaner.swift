import Foundation

/// Cleans a link without opening it: unwraps the redirect wrappers that mail, chat and social
/// apps put around links, and drops the parameters that only track who shared or clicked it.
/// Works offline; it never contacts the link or the wrapper.
public enum LinkCleaner {
    public struct Result: Equatable, Sendable {
        /// The cleaned link.
        public var url: URL
        /// Wrapper hosts that were unwrapped, outermost first.
        public var unwrapped: [String]
        /// Names of the query parameters that were removed.
        public var removed: [String]

        public var changed: Bool { !unwrapped.isEmpty || !removed.isEmpty }
    }

    /// Parameters that identify a campaign, a click or a share, on any site.
    static let trackingNames: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid",
        "ttclid", "li_fat_id", "igshid", "igsh", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok",
        "vero_id", "vero_conv", "oly_anon_id", "oly_enc_id", "rb_clickid", "wickedid", "s_kwcid",
        "ef_id", "_ga", "_gl", "srsltid", "epik", "sc_cid", "ncid", "__s", "spm",
    ]
    /// Parameters that only track on the sites named, and may mean something elsewhere.
    static let trackingNamesBySite: [String: Set<String>] = [
        "youtube.com": ["si", "feature", "pp"],
        "youtu.be": ["si", "feature"],
        "spotify.com": ["si", "context"],
        "x.com": ["s", "t", "ref_src", "ref_url"],
        "twitter.com": ["s", "t", "ref_src", "ref_url"],
        "tiktok.com": ["_r", "_t", "is_from_webapp", "sender_device", "sender_web_id", "share_app_id", "share_link_id"],
        "amazon.com": ["ref", "ref_", "pf_rd_p", "pf_rd_r", "pd_rd_r", "pd_rd_w", "pd_rd_wg", "content-id", "linkCode", "tag"],
        "linkedin.com": ["trk", "trackingId", "lipi", "midToken", "midSig", "trkEmail", "eid"],
        "facebook.com": ["mibextid", "rdid", "share_url", "__tn__", "__cft__"],
    ]
    /// Redirect wrappers whose destination sits in a query parameter.
    static let wrappers: [(host: String, path: String?, parameters: [String])] = [
        ("google.com", "/url", ["q", "url"]),
        ("l.facebook.com", "/l.php", ["u"]),
        ("lm.facebook.com", "/l.php", ["u"]),
        ("l.instagram.com", nil, ["u"]),
        ("l.messenger.com", "/l.php", ["u"]),
        ("youtube.com", "/redirect", ["q"]),
        ("safelinks.protection.outlook.com", nil, ["url"]),
        ("slack-redir.net", "/link", ["url"]),
        ("steamcommunity.com", "/linkfilter/", ["url", "u"]),
        ("t.umblr.com", "/redirect", ["z"]),
        ("away.vk.com", "/away.php", ["to"]),
        ("out.reddit.com", nil, ["url"]),
        ("href.li", nil, []),
    ]

    /// Cleans `text` when it reads as an http(s) link; nil otherwise.
    public static func clean(_ text: String) -> Result? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil
        else { return nil }
        return clean(url)
    }

    public static func clean(_ url: URL) -> Result {
        var current = url
        var unwrapped: [String] = []
        // A wrapper can wrap another; a few levels is plenty and stops a loop.
        for _ in 0..<5 {
            guard let inner = unwrap(current) else { break }
            unwrapped.append(current.host?.lowercased() ?? "")
            current = inner
        }
        var removed: [String] = []
        guard var parts = URLComponents(url: current, resolvingAgainstBaseURL: false) else {
            return Result(url: current, unwrapped: unwrapped, removed: [])
        }
        let host = (parts.host ?? "").lowercased()
        let siteNames = trackingNamesBySite.first { matches(host, $0.key) }?.value ?? []
        if let items = parts.queryItems {
            let kept = items.filter { item in
                let lower = item.name.lowercased()
                let tracking = lower.hasPrefix("utm_") || trackingNames.contains(lower) || siteNames.contains(item.name)
                if tracking { removed.append(item.name) }
                return !tracking
            }
            parts.queryItems = kept.isEmpty ? nil : kept
        }
        // Text fragments (#:~:text=) say what the sharer highlighted; drop them too. The
        // directive can follow an element id (#section:~:text=), which stays.
        if let fragment = parts.fragment, let directive = fragment.range(of: ":~:") {
            let anchor = fragment[..<directive.lowerBound]
            parts.fragment = anchor.isEmpty ? nil : String(anchor)
            removed.append("#:~:text")
        }
        return Result(url: parts.url ?? current, unwrapped: unwrapped, removed: removed)
    }

    /// The destination of a known redirect wrapper, or nil when `url` isn't one.
    static func unwrap(_ url: URL) -> URL? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased()
        else { return nil }
        for wrapper in wrappers where matches(host, wrapper.host) {
            if let path = wrapper.path, parts.path != path { continue }
            if wrapper.parameters.isEmpty {
                // href.li/?https://example.com: the whole query is the destination.
                if let query = parts.percentEncodedQuery, let inner = destination(query.removingPercentEncoding ?? query) {
                    return inner
                }
                continue
            }
            for name in wrapper.parameters {
                if let value = parts.queryItems?.first(where: { $0.name == name })?.value,
                   let inner = destination(value) {
                    return inner
                }
            }
        }
        return nil
    }

    private static func destination(_ value: String) -> URL? {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil
        else { return nil }
        return url
    }

    /// Whether `host` is `domain` or a subdomain of it ("m.youtube.com" matches "youtube.com";
    /// "notyoutube.com" does not). Country forms of google.com match too ("google.co.uk").
    static func matches(_ host: String, _ domain: String) -> Bool {
        if host == domain || host.hasSuffix("." + domain) { return true }
        if domain == "google.com" {
            // google.<cc>, google.co.<cc> or google.com.<cc>, with any subdomain in front.
            let labels = host.split(separator: ".").map(String.init)
            guard let index = labels.lastIndex(of: "google") else { return false }
            let rest = Array(labels[(index + 1)...])
            switch rest.count {
            case 1: return rest[0] == "com" || rest[0].count == 2
            case 2: return (rest[0] == "co" || rest[0] == "com") && rest[1].count == 2
            default: return false
            }
        }
        return false
    }
}
