import C2PA
import Foundation
import Security

/// The certificate that actually signed a manifest, read from its COSE signature.
///
/// c2pa reports the signer's serial number, issuer and name, but any of those can be copied
/// into a certificate for another key. The key that made the signature is the leaf of the
/// COSE `x5chain` (header 33), which c2pa checks the signature against, so that is what
/// "signed by this phone" is decided on.
enum SignerCertificate {
    /// The leaf certificate (DER) of the active manifest's signature, or nil if it can't be read.
    static func leaf(of reader: Reader, manifestLabel: String) -> Data? {
        chain(of: reader, manifestLabel: manifestLabel).first
    }

    /// The certificate chain (DER, leaf first) a file's active manifest was signed with;
    /// empty when the file carries no readable signature.
    static func chain(ofFileAt url: URL, mimeType: String) -> [Data] {
        guard let context = try? C2PAContext(settings: C2PASettings(json: ProvenanceVerifier.offlineSettings),
                                             httpResolver: { _ in throw URLError(.notConnectedToInternet) }),
              let stream = try? Stream(readFrom: url),
              let reader = try? Reader(context: context, format: mimeType, stream: stream),
              let json = try? reader.json(),
              let label = (try? ProvenanceVerifier.report(fromReaderJSON: json))?.activeManifestLabel
        else { return [] }
        return chain(of: reader, manifestLabel: label)
    }

    static func chain(of reader: Reader, manifestLabel: String) -> [Data] {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sig-\(UUID().uuidString).cose")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let stream = try Stream(writeTo: file)
            try reader.resource(uri: "self#jumbf=/c2pa/\(manifestLabel)/c2pa.signature", to: stream)
        } catch {
            return []
        }
        // The reader hands back the whole manifest store (JUMBF); the signature is the CBOR
        // content of the active manifest's `c2pa.signature` box.
        guard let store = try? Data(contentsOf: file),
              let cose = JUMBF.content(in: [UInt8](store), path: ["c2pa", manifestLabel, "c2pa.signature"], type: "cbor")
        else { return [] }
        return chain(fromCOSESign1: Data(cose))
    }

    /// The first certificate of `x5chain` in a COSE_Sign1 structure, protected header first.
    static func leaf(fromCOSESign1 data: Data) -> Data? {
        chain(fromCOSESign1: data).first
    }

    /// The `x5chain` certificates (leaf first) of a COSE_Sign1 structure.
    static func chain(fromCOSESign1 data: Data) -> [Data] {
        var reader = CBOR(bytes: [UInt8](data))
        guard case .array(let parts)? = reader.next()?.untagged, parts.count == 4 else { return [] }
        var headers: [CBOR.Value] = []
        if case .bytes(let protected) = parts[0] {
            var inner = CBOR(bytes: protected)
            if let map = inner.next() { headers.append(map) }
        }
        headers.append(parts[1])
        for header in headers {
            guard case .map(let entries) = header else { continue }
            for (key, value) in entries where key == .int(33) {
                switch value {
                case .bytes(let der): return [Data(der)]
                case .array(let chain):
                    let certificates = chain.compactMap { item -> Data? in
                        if case .bytes(let der) = item { return Data(der) }
                        return nil
                    }
                    if !certificates.isEmpty { return certificates }
                default: continue
                }
            }
        }
        return []
    }

    /// DER certificates as PEM.
    static func pem(_ certificates: [Data]) -> String {
        certificates.map { der in
            let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            return "-----BEGIN CERTIFICATE-----\n\(body)\n-----END CERTIFICATE-----\n"
        }.joined()
    }

    /// The public key of a DER certificate, in its external (X9.63) form.
    static func publicKey(ofCertificate der: Data) -> Data? {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let key = SecCertificateCopyKey(certificate) else { return nil }
        return SecKeyCopyExternalRepresentation(key, nil) as Data?
    }
}

/// Just enough JUMBF (ISO 19566-5) to find a labelled box: superboxes (`jumb`) open with a
/// description box (`jumd`: 16-byte type, toggles, then a null-terminated label when toggle
/// bit 2 is set) followed by their children.
enum JUMBF {
    /// The payload of the first `type` box inside the superboxes labelled `path`, in order.
    static func content(in bytes: [UInt8], path: [String], type: String) -> ArraySlice<UInt8>? {
        content(in: bytes[...], path: path[...], type: Array(type.utf8), depth: 0)
    }

    private static func content(in bytes: ArraySlice<UInt8>, path: ArraySlice<String>, type: [UInt8], depth: Int) -> ArraySlice<UInt8>? {
        guard depth < 16 else { return nil }
        for (boxType, payload) in boxes(in: bytes) {
            if path.isEmpty {
                if boxType == type { return payload }
                continue
            }
            guard boxType == Array("jumb".utf8) else { continue }
            let children = boxes(in: payload)
            guard let description = children.first, description.type == Array("jumd".utf8),
                  label(of: description.payload) == path.first else { continue }
            if let found = content(in: payload, path: path.dropFirst(), type: type, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func label(of description: ArraySlice<UInt8>) -> String? {
        guard description.count > 17 else { return nil }
        let toggles = description[description.startIndex + 16]
        guard toggles & 0x02 != 0 else { return nil }
        let start = description.startIndex + 17
        let end = description[start...].firstIndex(of: 0) ?? description.endIndex
        return String(decoding: description[start..<end], as: UTF8.self)
    }

    /// The boxes laid end to end in `bytes`; stops at the first malformed one.
    private static func boxes(in bytes: ArraySlice<UInt8>) -> [(type: [UInt8], payload: ArraySlice<UInt8>)] {
        var result: [(type: [UInt8], payload: ArraySlice<UInt8>)] = []
        var i = bytes.startIndex
        while i + 8 <= bytes.endIndex {
            var length = bytes[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }
            let type = Array(bytes[i + 4..<i + 8])
            var header = 8
            if length == 1 {
                guard i + 16 <= bytes.endIndex else { break }
                length = bytes[i + 8..<i + 16].reduce(0) { $0 << 8 | Int($1) }
                header = 16
            } else if length == 0 {
                length = bytes.endIndex - i
            }
            guard length >= header, i + length <= bytes.endIndex else { break }
            result.append((type, bytes[(i + header)..<(i + length)]))
            i += length
        }
        return result
    }
}

/// Just enough CBOR (RFC 8949) to walk a COSE_Sign1 header: definite-length items only.
struct CBOR {
    indirect enum Value: Equatable {
        case int(Int64)
        case bytes([UInt8])
        case text(String)
        case array([Value])
        case map([(Value, Value)])
        case tagged(UInt64, Value)
        case simple(UInt8)

        var untagged: Value {
            if case .tagged(_, let inner) = self { return inner.untagged }
            return self
        }

        static func == (a: Value, b: Value) -> Bool {
            switch (a, b) {
            case (.int(let x), .int(let y)): x == y
            case (.bytes(let x), .bytes(let y)): x == y
            case (.text(let x), .text(let y)): x == y
            case (.array(let x), .array(let y)): x == y
            case (.map(let x), .map(let y)): x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            case (.tagged(let t, let x), .tagged(let u, let y)): t == u && x == y
            case (.simple(let x), .simple(let y)): x == y
            default: false
            }
        }
    }

    let bytes: [UInt8]
    var index = 0
    /// Nesting limit, so a hostile file can't exhaust the stack.
    var depth = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func next() -> Value? {
        guard index < bytes.count, depth < 32 else { return nil }
        let initial = bytes[index]
        index += 1
        let major = initial >> 5, info = initial & 0x1f
        guard let argument = argument(info) else { return nil }
        switch major {
        case 0: return argument <= UInt64(Int64.max) ? .int(Int64(argument)) : nil
        case 1: return argument <= UInt64(Int64.max) ? .int(-1 - Int64(argument)) : nil
        case 2, 3:
            guard argument <= UInt64(bytes.count - index) else { return nil }
            let slice = Array(bytes[index..<index + Int(argument)])
            index += Int(argument)
            return major == 2 ? .bytes(slice) : .text(String(decoding: slice, as: UTF8.self))
        case 4:
            guard argument <= UInt64(bytes.count - index) else { return nil }
            depth += 1; defer { depth -= 1 }
            var items: [Value] = []
            for _ in 0..<argument { guard let item = next() else { return nil }; items.append(item) }
            return .array(items)
        case 5:
            guard argument <= UInt64(bytes.count - index) else { return nil }
            depth += 1; defer { depth -= 1 }
            var entries: [(Value, Value)] = []
            for _ in 0..<argument {
                guard let key = next(), let value = next() else { return nil }
                entries.append((key, value))
            }
            return .map(entries)
        case 6:
            depth += 1; defer { depth -= 1 }
            guard let inner = next() else { return nil }
            return .tagged(argument, inner)
        default:
            return info < 24 ? .simple(info) : (info == 24 ? .simple(UInt8(truncatingIfNeeded: argument)) : nil)
        }
    }

    /// The argument that follows an initial byte; nil for indefinite lengths or truncation.
    private mutating func argument(_ info: UInt8) -> UInt64? {
        switch info {
        case 0..<24: return UInt64(info)
        case 24...27:
            let count = 1 << Int(info - 24)
            guard index + count <= bytes.count else { return nil }
            let value = bytes[index..<index + count].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            index += count
            return value
        default: return nil
        }
    }
}
