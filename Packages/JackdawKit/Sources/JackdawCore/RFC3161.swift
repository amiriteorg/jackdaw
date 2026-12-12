import Foundation
import Security

/// RFC 3161 timestamps added after signing, over the signed file's SHA-256.
///
/// The request is built here and the reply read here, rather than through c2pa, because the
/// signed file is never touched again: the token is kept beside it as a `.tsr` file that
/// `openssl ts -verify` can check on its own.
public enum RFC3161 {
    static let sha256OID = "2.16.840.1.101.3.4.2.1"
    static let signedDataOID = "1.2.840.113549.1.7.2"
    static let tstInfoOID = "1.2.840.113549.1.9.16.1.4"
    public static let requestContentType = "application/timestamp-query"
    public static let replyContentType = "application/timestamp-reply"

    /// A TimeStampReq: version 1, a SHA-256 message imprint, a random nonce and certReq
    /// true, so the reply carries the authority's certificate and can be checked offline.
    public struct Request: Sendable, Equatable {
        public let sha256: [UInt8]
        /// The nonce's big-endian magnitude.
        public let nonce: [UInt8]

        public init(sha256: [UInt8], nonce: [UInt8]) {
            precondition(sha256.count == 32, "a SHA-256 digest is 32 bytes")
            self.sha256 = sha256
            self.nonce = Array(nonce.drop { $0 == 0 })
        }

        /// A request with a fresh 64-bit nonce from the system's secure random source.
        public init(sha256Hex: String) throws {
            guard let digest = RFC3161.bytes(hex: sha256Hex), digest.count == 32 else { throw Failure.malformed("not a SHA-256 digest") }
            var nonce = [UInt8](repeating: 0, count: 8)
            guard SecRandomCopyBytes(kSecRandomDefault, nonce.count, &nonce) == errSecSuccess else {
                throw Failure.malformed("no random bytes for the nonce")
            }
            // Never a zero nonce, which some servers treat as none.
            if nonce.allSatisfy({ $0 == 0 }) { nonce[7] = 1 }
            self.init(sha256: digest, nonce: nonce)
        }

        public var der: Data {
            let imprint = DER.sequence([
                DER.sequence([DER.oid(RFC3161.sha256OID), DER.null]),
                DER.octetString(sha256)
            ])
            return Data(DER.sequence([DER.integer(1), imprint, DER.unsignedInteger(nonce), DER.boolean(true)]))
        }

        /// Reads a TimeStampReq (used by tests to read openssl's own queries).
        public static func parse(_ data: Data) throws -> Request {
            let fields = try DER.parse(data).expect(DER.Tag.sequence, "TimeStampReq").children()
            guard fields.count >= 2, fields[0].smallInteger == 1 else { throw Failure.malformed("TimeStampReq version") }
            let (algorithm, digest) = try RFC3161.imprint(fields[1])
            guard algorithm == RFC3161.sha256OID, digest.count == 32 else { throw Failure.malformed("not a SHA-256 imprint") }
            guard let nonce = fields.dropFirst(2).first(where: { $0.tag == DER.Tag.integer }) else { throw Failure.malformed("no nonce") }
            return Request(sha256: digest, nonce: nonce.unsignedMagnitude)
        }
    }

    /// What a granted reply says, once checked against the request it answers.
    public struct Token: Sendable, Equatable {
        /// When the authority says it saw the hash.
        public let genTime: Date
        /// The authority's name from the token, else from its certificate; nil if neither says.
        public let authorityName: String?
        public let policy: String?
        public let serialNumber: String
        /// The hash the token is for (hex).
        public let sha256Hex: String
        /// The whole TimeStampResp as received, to keep as the `.tsr` file.
        public let response: Data
    }

    public enum Failure: Error, Equatable, LocalizedError {
        /// The authority answered and refused (status rejection, waiting or revoked).
        case rejected(status: Int, text: String?)
        case imprintMismatch
        case nonceMismatch
        case malformed(String)

        /// Whether asking again can't help. A "waiting" status asks to be asked later (RFC
        /// 3161), and a malformed reply may be a proxy or captive portal in the way, not the
        /// server: both are tried again. A refusal or a reply about other data is final.
        public var isPermanent: Bool {
            switch self {
            case .rejected(let status, _): status != 3
            case .malformed: false
            case .imprintMismatch, .nonceMismatch: true
            }
        }

        public var errorDescription: String? {
            switch self {
            case .rejected(let status, let text):
                let name = ["granted", "granted with changes", "rejected", "waiting", "revocation warning", "revoked"]
                let label = status >= 0 && status < name.count ? name[status] : "status \(status)"
                return "The timestamp server answered \(label)" + (text.map { ": \($0)" } ?? ".")
            case .imprintMismatch: return "The timestamp is for a different hash."
            case .nonceMismatch: return "The timestamp doesn't answer this request (its nonce differs)."
            case .malformed(let what): return "The timestamp server's reply couldn't be read (\(what))."
            }
        }
    }

    /// Checks a TimeStampResp: status granted, the imprint is our hash and the nonce is
    /// ours (when `nonce` is given). The authority's own signature over the token is not
    /// checked here; `openssl ts -verify` does that with the authority's root certificate.
    /// `expectedSHA256` nil reads a token without tying it to a hash (to show what a `.tsr`
    /// file says); the caller then compares `sha256Hex` itself.
    public static func parse(response data: Data, expectedSHA256: [UInt8]?, nonce: [UInt8]?) throws -> Token {
        let fields: [DER.Node]
        do {
            fields = try DER.parse(data).expect(DER.Tag.sequence, "TimeStampResp").children()
        } catch let error as DER.Malformed {
            throw Failure.malformed(error.reason)
        }
        do {
            guard let statusInfo = fields.first else { throw Failure.malformed("no status") }
            let statusFields = try statusInfo.expect(DER.Tag.sequence, "PKIStatusInfo").children()
            guard let status = statusFields.first?.smallInteger else { throw Failure.malformed("no status") }
            guard status == 0 || status == 1 else {
                let text = statusFields.dropFirst().first { $0.tag == DER.Tag.sequence }
                    .flatMap { try? $0.children().compactMap(\.string).joined(separator: " ") }
                throw Failure.rejected(status: status, text: text?.isEmpty == false ? text : nil)
            }
            guard fields.count >= 2 else { throw Failure.malformed("granted without a token") }
            let token = try readToken(fields[1])
            if let expectedSHA256, token.digest != expectedSHA256 { throw Failure.imprintMismatch }
            if let nonce {
                guard let got = token.nonce, got == Array(nonce.drop { $0 == 0 }) else { throw Failure.nonceMismatch }
            }
            return Token(genTime: token.genTime, authorityName: token.name, policy: token.policy,
                         serialNumber: hex(token.serial), sha256Hex: hex(token.digest), response: data)
        } catch let error as DER.Malformed {
            throw Failure.malformed(error.reason)
        }
    }

    private struct TSTInfo {
        var digest: [UInt8]
        var genTime: Date
        var nonce: [UInt8]?
        var name: String?
        var policy: String?
        var serial: [UInt8]
    }

    /// ContentInfo → SignedData → encapContentInfo → TSTInfo.
    private static func readToken(_ contentInfo: DER.Node) throws -> TSTInfo {
        let info = try contentInfo.expect(DER.Tag.sequence, "ContentInfo").children()
        guard info.count == 2, info[0].oidString == signedDataOID else { throw Failure.malformed("not SignedData") }
        guard let signedData = try info[1].expect(DER.Tag.context(0), "[0] content").children().first else {
            throw Failure.malformed("empty content")
        }
        let parts = try signedData.expect(DER.Tag.sequence, "SignedData").children()
        guard parts.count >= 4 else { throw Failure.malformed("short SignedData") }
        let encap = try parts[2].expect(DER.Tag.sequence, "encapContentInfo").children()
        guard encap.count == 2, encap[0].oidString == tstInfoOID else { throw Failure.malformed("not a TSTInfo") }
        guard let octets = try encap[1].expect(DER.Tag.context(0), "[0] eContent").children().first else {
            throw Failure.malformed("no eContent")
        }
        let tst = try DER.parse(Data(try octets.expect(DER.Tag.octetString, "eContent").content))
            .expect(DER.Tag.sequence, "TSTInfo").children()
        guard tst.count >= 5, tst[0].smallInteger == 1 else { throw Failure.malformed("TSTInfo version") }
        let (algorithm, digest) = try imprint(tst[2])
        guard algorithm == sha256OID else { throw Failure.imprintMismatch }
        guard tst[3].tag == DER.Tag.integer else { throw Failure.malformed("serial number") }
        guard let genTime = DER.generalizedTime(tst[4]) else { throw Failure.malformed("genTime") }
        var nonce: [UInt8]?
        var name: String?
        for field in tst.dropFirst(5) {
            switch field.tag {
            case DER.Tag.integer: nonce = field.unsignedMagnitude
            case DER.Tag.context(0):
                // tsa [0] EXPLICIT GeneralName; a directoryName is [4] EXPLICIT Name.
                if let general = try field.children().first, general.tag == DER.Tag.context(4),
                   let directory = try general.children().first {
                    name = DER.displayName(of: directory)
                }
            default: continue
            }
        }
        if name == nil { name = certificateName(in: parts) }
        return TSTInfo(digest: digest, genTime: genTime, nonce: nonce, name: name, policy: tst[1].oidString,
                       serial: tst[3].unsignedMagnitude)
    }

    /// The subject of the first certificate the token carries (certReq asks for the signer's).
    private static func certificateName(in signedData: [DER.Node]) -> String? {
        guard let certificates = signedData.first(where: { $0.tag == DER.Tag.context(0) }),
              let first = try? certificates.children().first,
              let tbs = try? first.children().first?.children() else { return nil }
        // version [0] is optional; subject is the fifth field after it.
        let fields = tbs.first?.tag == DER.Tag.context(0) ? Array(tbs.dropFirst()) : tbs
        guard fields.count >= 5 else { return nil }
        return DER.displayName(of: fields[4])
    }

    private static func imprint(_ node: DER.Node) throws -> (String?, [UInt8]) {
        let parts = try node.expect(DER.Tag.sequence, "MessageImprint").children()
        guard parts.count == 2, let algorithm = try parts[0].expect(DER.Tag.sequence, "AlgorithmIdentifier").children().first else {
            throw Failure.malformed("MessageImprint")
        }
        return (algorithm.oidString, Array(try parts[1].expect(DER.Tag.octetString, "hashedMessage").content))
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func bytes(hex: String) -> [UInt8]? {
        let utf8 = Array(hex.utf8)
        guard utf8.count.isMultiple(of: 2) else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(utf8.count / 2)
        var i = 0
        while i < utf8.count {
            guard let high = nibble(utf8[i]), let low = nibble(utf8[i + 1]) else { return nil }
            out.append(high << 4 | low)
            i += 2
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: c - 0x30
        case 0x61...0x66: c - 0x61 + 10
        case 0x41...0x46: c - 0x41 + 10
        default: nil
        }
    }

    /// `parse` with the expected hash in hex.
    public static func parse(response data: Data, expectedSHA256Hex: String, nonce: [UInt8]?) throws -> Token {
        guard let digest = bytes(hex: expectedSHA256Hex), digest.count == 32 else { throw Failure.malformed("not a SHA-256 digest") }
        return try parse(response: data, expectedSHA256: digest, nonce: nonce)
    }
}
