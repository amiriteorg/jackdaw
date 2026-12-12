import Foundation

/// Just enough ASN.1 DER (X.690) for RFC 3161 and certificate names: definite lengths only,
/// tags in one byte. Replies come from a server, so every read is bounds-checked and nesting
/// is limited.
public enum DER {
    public enum Tag {
        public static let boolean: UInt8 = 0x01
        public static let integer: UInt8 = 0x02
        public static let bitString: UInt8 = 0x03
        public static let octetString: UInt8 = 0x04
        public static let null: UInt8 = 0x05
        public static let oid: UInt8 = 0x06
        public static let utf8String: UInt8 = 0x0C
        public static let printableString: UInt8 = 0x13
        public static let teletexString: UInt8 = 0x14
        public static let ia5String: UInt8 = 0x16
        public static let utcTime: UInt8 = 0x17
        public static let generalizedTime: UInt8 = 0x18
        public static let bmpString: UInt8 = 0x1E
        public static let sequence: UInt8 = 0x30
        public static let set: UInt8 = 0x31
        /// `[n]` context-specific and constructed (EXPLICIT, or IMPLICIT of a constructed type).
        public static func context(_ n: UInt8) -> UInt8 { 0xA0 | n }
    }

    public struct Malformed: Error, Equatable, LocalizedError {
        public var reason: String
        public init(_ reason: String) { self.reason = reason }
        public var errorDescription: String? { "Malformed DER: \(reason)" }
    }

    /// One element: its tag, its content, and its whole encoding (header included).
    public struct Node: Sendable {
        public let tag: UInt8
        public let content: ArraySlice<UInt8>
        public let encoded: ArraySlice<UInt8>

        public var isConstructed: Bool { tag & 0x20 != 0 }

        /// The elements inside a constructed element.
        public func children() throws -> [Node] {
            var reader = Reader(content)
            var nodes: [Node] = []
            while !reader.isAtEnd { nodes.append(try reader.next()) }
            return nodes
        }

        public func expect(_ tag: UInt8, _ what: String) throws -> Node {
            guard self.tag == tag else { throw Malformed("expected \(what)") }
            return self
        }

        /// An INTEGER's value as an unsigned magnitude: leading zero bytes dropped.
        public var unsignedMagnitude: [UInt8] {
            Array(content.drop { $0 == 0 })
        }

        public var smallInteger: Int? {
            guard tag == Tag.integer, !content.isEmpty, content.count <= 4, content.first! & 0x80 == 0 else { return nil }
            return content.reduce(0) { $0 << 8 | Int($1) }
        }

        public var string: String? {
            switch tag {
            case Tag.utf8String, Tag.printableString, Tag.ia5String, Tag.teletexString:
                return String(decoding: content, as: UTF8.self)
            case Tag.bmpString:
                guard content.count.isMultiple(of: 2) else { return nil }
                var units: [UInt16] = []
                var i = content.startIndex
                while i < content.endIndex { units.append(UInt16(content[i]) << 8 | UInt16(content[i + 1])); i += 2 }
                return String(decoding: units, as: UTF16.self)
            default:
                return nil
            }
        }

        /// The dotted form of an OBJECT IDENTIFIER.
        public var oidString: String? {
            guard tag == Tag.oid, let first = content.first else { return nil }
            var parts = [Int(first) / 40, Int(first) % 40]
            var value = 0
            for byte in content.dropFirst() {
                guard value < (Int.max >> 7) else { return nil }
                value = value << 7 | Int(byte & 0x7F)
                if byte & 0x80 == 0 { parts.append(value); value = 0 }
            }
            return parts.map(String.init).joined(separator: ".")
        }
    }

    public struct Reader {
        private let bytes: ArraySlice<UInt8>
        private var index: Int

        public init(_ bytes: ArraySlice<UInt8>) {
            self.bytes = bytes
            index = bytes.startIndex
        }

        public init(_ data: Data) { self.init([UInt8](data)[...]) }

        public var isAtEnd: Bool { index >= bytes.endIndex }

        public mutating func next() throws -> Node {
            let start = index
            guard index + 2 <= bytes.endIndex else { throw Malformed("truncated header") }
            let tag = bytes[index]
            guard tag & 0x1F != 0x1F else { throw Malformed("multi-byte tag") }
            var length = Int(bytes[index + 1])
            index += 2
            if length & 0x80 != 0 {
                let count = length & 0x7F
                guard count >= 1, count <= 4, index + count <= bytes.endIndex else { throw Malformed("bad length") }
                length = bytes[index..<index + count].reduce(0) { $0 << 8 | Int($1) }
                index += count
            }
            guard length <= bytes.endIndex - index else { throw Malformed("length past the end") }
            let content = bytes[index..<index + length]
            index += length
            return Node(tag: tag, content: content, encoded: bytes[start..<index])
        }

        public mutating func peekTag() -> UInt8? {
            isAtEnd ? nil : bytes[index]
        }
    }

    /// Reads exactly one element filling `data`.
    public static func parse(_ data: Data) throws -> Node {
        var reader = Reader(data)
        let node = try reader.next()
        guard reader.isAtEnd else { throw Malformed("trailing bytes") }
        return node
    }

    // MARK: Encoding

    public static func encode(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    public static func sequence(_ elements: [[UInt8]]) -> [UInt8] {
        encode(Tag.sequence, elements.flatMap { $0 })
    }

    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var n = count
        while n > 0 { bytes.insert(UInt8(n & 0xFF), at: 0); n >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    /// A non-negative INTEGER from its big-endian magnitude, in minimal form.
    public static func unsignedInteger(_ magnitude: [UInt8]) -> [UInt8] {
        var bytes = Array(magnitude.drop { $0 == 0 })
        if bytes.isEmpty { bytes = [0] }
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return encode(Tag.integer, bytes)
    }

    public static func integer(_ value: Int) -> [UInt8] {
        precondition(value >= 0)
        var bytes: [UInt8] = []
        var n = value
        repeat { bytes.insert(UInt8(n & 0xFF), at: 0); n >>= 8 } while n > 0
        return unsignedInteger(bytes)
    }

    public static func boolean(_ value: Bool) -> [UInt8] { encode(Tag.boolean, [value ? 0xFF : 0x00]) }
    public static func octetString(_ bytes: [UInt8]) -> [UInt8] { encode(Tag.octetString, bytes) }
    public static let null: [UInt8] = [Tag.null, 0x00]

    /// An OBJECT IDENTIFIER from its dotted form.
    public static func oid(_ dotted: String) -> [UInt8] {
        let parts = dotted.split(separator: ".").compactMap { Int($0) }
        precondition(parts.count >= 2)
        var content: [UInt8] = [UInt8(parts[0] * 40 + parts[1])]
        for part in parts.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(part & 0x7F)]
            var n = part >> 7
            while n > 0 { chunk.insert(UInt8(n & 0x7F) | 0x80, at: 0); n >>= 7 }
            content += chunk
        }
        return encode(Tag.oid, content)
    }

    // MARK: Names and times

    /// A readable form of an X.501 Name: its common name, else its organization, else every
    /// attribute it carries.
    public static func displayName(of name: Node) -> String? {
        guard let attributes = try? name.children().flatMap({ try $0.children() }) else { return nil }
        var values: [(String, String)] = []
        for attribute in attributes {
            guard let parts = try? attribute.children(), parts.count == 2,
                  let type = parts[0].oidString, let value = parts[1].string else { continue }
            values.append((type, value))
        }
        if let cn = values.first(where: { $0.0 == "2.5.4.3" }) { return cn.1 }
        if let org = values.first(where: { $0.0 == "2.5.4.10" }) { return org.1 }
        return values.isEmpty ? nil : values.map(\.1).joined(separator: ", ")
    }

    /// A GeneralizedTime ("YYYYMMDDHHMMSS[.fff]Z"), always in UTC.
    public static func generalizedTime(_ node: Node) -> Date? {
        guard node.tag == Tag.generalizedTime else { return nil }
        let text = String(decoding: node.content, as: UTF8.self)
        guard text.hasSuffix("Z"), text.count >= 15 else { return nil }
        let digits = Array(text.utf8)
        func number(_ from: Int, _ count: Int) -> Int? {
            var value = 0
            for i in from..<from + count {
                guard digits[i] >= 0x30, digits[i] <= 0x39 else { return nil }
                value = value * 10 + Int(digits[i] - 0x30)
            }
            return value
        }
        guard let year = number(0, 4), let month = number(4, 2), let day = number(6, 2),
              let hour = number(8, 2), let minute = number(10, 2), let second = number(12, 2),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
        var fraction = 0.0
        if digits.count > 15 {
            guard digits[14] == UInt8(ascii: ".") else { return nil }
            let fractionText = String(decoding: digits[15..<(digits.count - 1)], as: UTF8.self)
            guard let value = Double("0." + fractionText) else { return nil }
            fraction = value
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: components) else { return nil }
        return date.addingTimeInterval(fraction)
    }
}
