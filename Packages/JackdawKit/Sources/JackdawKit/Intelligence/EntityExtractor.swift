import CryptoKit
import Foundation
import NaturalLanguage

/// Something named in a capture's text: a person, a place, an address to reach someone at.
public struct Entity: Hashable, Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case person, organization, place, email, phone, link, domain, ipAddress, wallet

        public var title: String {
            switch self {
            case .person: "People"
            case .organization: "Organizations"
            case .place: "Places"
            case .email: "Email addresses"
            case .phone: "Phone numbers"
            case .link: "Links"
            case .domain: "Domains"
            case .ipAddress: "IP addresses"
            case .wallet: "Crypto wallets"
            }
        }
    }

    public var kind: Kind
    /// The normalized form used to match mentions across captures (lowercased email, E.164
    /// phone, cleaned link).
    public var value: String
    /// How it was first written.
    public var display: String

    public var id: String { kind.rawValue + ":" + value }

    public init(kind: Kind, value: String, display: String) {
        self.kind = kind
        self.value = value
        self.display = display
    }
}

/// Finds entities in text, on the device: Apple's data detectors for links and phone numbers,
/// patterns for addresses, IPs and wallets (wallets only when their checksum is right), and
/// Apple's NaturalLanguage tagger for names of people, organizations and places.
public enum EntityExtractor {
    public static func extract(from text: String, defaultRegion: String? = nil, names: Bool = true) -> [Entity] {
        guard !text.isEmpty else { return [] }
        var found: [Entity] = []
        var seen = Set<String>()
        func add(_ entity: Entity) {
            guard !entity.value.isEmpty, seen.insert(entity.id).inserted else { return }
            found.append(entity)
        }

        let whole = NSRange(text.startIndex..., in: text)
        let types: NSTextCheckingResult.CheckingType = [.link, .phoneNumber]
        if let detector = try? NSDataDetector(types: types.rawValue) {
            for match in detector.matches(in: text, range: whole) {
                guard let range = Range(match.range, in: text) else { continue }
                let written = String(text[range])
                switch match.resultType {
                case .link:
                    guard let url = match.url else { continue }
                    if url.scheme?.lowercased() == "mailto" {
                        let address = String(url.absoluteString.dropFirst("mailto:".count))
                            .removingPercentEncoding ?? ""
                        add(Entity(kind: .email, value: address.lowercased(), display: written))
                    } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                              let host = url.host?.lowercased() {
                        let cleaned = LinkCleaner.clean(url).url
                        // A bare "example.com" names a domain, not a page.
                        if written.contains("/") || written.lowercased().hasPrefix("http") {
                            add(Entity(kind: .link, value: cleaned.absoluteString, display: written))
                        }
                        if isIPAddress(host) == nil {
                            add(Entity(kind: .domain, value: domain(of: cleaned.host?.lowercased() ?? host), display: host))
                        }
                    }
                case .phoneNumber:
                    guard let number = match.phoneNumber,
                          let phone = PhoneNumber.parse(number, defaultRegion: defaultRegion)
                    else { continue }
                    add(Entity(kind: .phone, value: phone.e164, display: written))
                default:
                    continue
                }
            }
        }

        for written in matches(of: ipv4Pattern, in: text) {
            add(Entity(kind: .ipAddress, value: written, display: written))
        }
        for candidate in matches(of: ipv6Pattern, in: text) {
            if let normal = isIPAddress(candidate), normal.contains(":") {
                add(Entity(kind: .ipAddress, value: normal, display: candidate))
            }
        }
        for candidate in matches(of: ethereumPattern, in: text) {
            add(Entity(kind: .wallet, value: candidate.lowercased(), display: candidate))
        }
        for candidate in matches(of: bitcoinPattern, in: text) where isBase58Check(candidate) {
            add(Entity(kind: .wallet, value: candidate, display: candidate))
        }
        for candidate in matches(of: bech32Pattern, in: text) where isBech32(candidate.lowercased()) {
            add(Entity(kind: .wallet, value: candidate.lowercased(), display: candidate))
        }

        if names {
            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = text
            let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options) { tag, range in
                let kind: Entity.Kind? = switch tag {
                case .personalName: .person
                case .organizationName: .organization
                case .placeName: .place
                default: nil
                }
                if let kind {
                    let written = String(text[range])
                    let value = written.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    add(Entity(kind: kind, value: value, display: written))
                }
                return true
            }
        }
        return found
    }

    // MARK: - Patterns

    static let ipv4Pattern = #"(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?![\d.])"#
    static let ipv6Pattern = #"(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(?![0-9A-Fa-f:])"#
    static let ethereumPattern = #"(?<![0-9A-Za-z])0x[0-9a-fA-F]{40}(?![0-9A-Za-z])"#
    static let bitcoinPattern = #"(?<![0-9A-Za-z])[13][1-9A-HJ-NP-Za-km-z]{25,34}(?![0-9A-Za-z])"#
    static let bech32Pattern = #"(?<![0-9A-Za-z])(?:bc1|BC1)[02-9ac-hj-np-zAC-HJ-NP-Z]{11,71}(?![0-9A-Za-z])"#

    static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    /// The address in canonical form when `text` is an IPv4 or IPv6 address; nil otherwise.
    static func isIPAddress(_ text: String) -> String? {
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, text, &v4) == 1 { return text }
        if inet_pton(AF_INET6, text, &v6) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return nil
    }

    /// "www.example.com" → "example.com"; other subdomains are kept, since they can belong to
    /// different people ("alice.github.io").
    static func domain(of host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: - Wallet checksums

    private static let base58Alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")

    /// Bitcoin legacy and script addresses: Base58 with a double-SHA-256 checksum.
    static func isBase58Check(_ text: String) -> Bool {
        var bytes: [UInt8] = []
        for character in text {
            guard var carry = base58Alphabet.firstIndex(of: character) else { return false }
            for index in bytes.indices.reversed() {
                carry += Int(bytes[index]) * 58
                bytes[index] = UInt8(carry & 0xFF)
                carry >>= 8
            }
            while carry > 0 { bytes.insert(UInt8(carry & 0xFF), at: 0); carry >>= 8 }
        }
        let zeros = text.prefix { $0 == "1" }.count
        bytes = [UInt8](repeating: 0, count: zeros) + bytes
        guard bytes.count == 25 else { return false }
        let payload = bytes[0..<21], checksum = bytes[21...]
        let digest = SHA256.hash(data: Data(SHA256.hash(data: Data(payload))))
        return Array(digest.prefix(4)) == Array(checksum)
    }

    private static let bech32Charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")

    /// Bitcoin SegWit addresses: Bech32 (v0) or Bech32m (v1+) checksum.
    static func isBech32(_ text: String) -> Bool {
        guard let separator = text.lastIndex(of: "1") else { return false }
        let hrp = text[..<separator], data = text[text.index(after: separator)...]
        guard hrp == "bc", data.count >= 6 else { return false }
        var values: [UInt32] = []
        for character in data {
            guard let value = bech32Charset.firstIndex(of: character) else { return false }
            values.append(UInt32(value))
        }
        var expanded = hrp.unicodeScalars.map { UInt32($0.value) >> 5 }
        expanded.append(0)
        expanded += hrp.unicodeScalars.map { UInt32($0.value) & 31 }
        let check = polymod(expanded + values)
        let version = values.first ?? 0
        return check == (version == 0 ? 1 : 0x2BC8_30A3)
    }

    private static func polymod(_ values: [UInt32]) -> UInt32 {
        let generator: [UInt32] = [0x3B6A_57B2, 0x2650_8E6D, 0x1EA1_19FA, 0x3D42_33DD, 0x2A14_62B3]
        var checksum: UInt32 = 1
        for value in values {
            let top = checksum >> 25
            checksum = (checksum & 0x1FF_FFFF) << 5 ^ value
            for index in 0..<5 where (top >> index) & 1 == 1 { checksum ^= generator[index] }
        }
        return checksum
    }
}
