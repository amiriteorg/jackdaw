import Foundation

/// RFC 8785 JSON Canonicalization Scheme (JCS) encoder.
///
/// Produces deterministic, whitespace-free UTF-8 JSON with object keys sorted by UTF-16
/// code units and finite numbers formatted without ambiguity, so a sidecar's SHA-256 can
/// be reproduced byte for byte on any platform.
public enum CanonicalJSON {
    public enum EncodingError: Error, LocalizedError, Equatable {
        case nonFiniteNumber
        case unsupportedType(String)

        public var errorDescription: String? {
            switch self {
            case .nonFiniteNumber: "Canonical JSON cannot encode NaN or infinite numbers."
            case .unsupportedType(let name): "Unsupported JSON value type: \(name)."
            }
        }
    }

    public static func encode(_ value: Any) throws -> Data {
        var out = ""
        try write(value, to: &out)
        return Data(out.utf8)
    }

    public static func encodeString(_ value: Any) throws -> String {
        var out = ""
        try write(value, to: &out)
        return out
    }

    /// `value` with every NaN or infinite number removed: object members holding one are left
    /// out and array elements dropped. JSON has no such numbers, and `JSONSerialization` raises
    /// an Objective-C exception on them rather than throwing.
    public static func droppingNonFiniteNumbers(_ value: Any) -> Any? {
        switch value {
        case let number as NSNumber where !(value is String):
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number }
            return number.doubleValue.isFinite ? number : nil
        case let array as [Any]:
            return array.compactMap { droppingNonFiniteNumbers($0) }
        case let dict as [String: Any]:
            return dict.compactMapValues { droppingNonFiniteNumbers($0) }
        default:
            return value
        }
    }

    public static func sha256Hex(of value: Any) throws -> String {
        Hashing.sha256Hex(of: try encode(value))
    }

    private static func write(_ value: Any, to out: inout String) throws {
        switch value {
        case is NSNull:
            out.append("null")
        // Numbers before booleans: a number parsed from JSON is an NSNumber, and `as Bool`
        // would take 0 and 1 for false and true. Only the CFBoolean singletons are booleans.
        case let number as NSNumber where !(value is String):
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                out.append(number.boolValue ? "true" : "false")
            } else {
                // JSON numbers are IEEE 754 doubles (RFC 8785 §3.2.2.3), integers included.
                try writeDouble(number.doubleValue, to: &out)
            }
        case let bool as Bool:
            out.append(bool ? "true" : "false")
        case let int as Int:
            try writeDouble(Double(int), to: &out)
        case let double as Double:
            try writeDouble(double, to: &out)
        case let string as String:
            writeString(string, to: &out)
        case let array as [Any]:
            out.append("[")
            for (index, element) in array.enumerated() {
                if index > 0 { out.append(",") }
                try write(element, to: &out)
            }
            out.append("]")
        case let dict as [String: Any]:
            out.append("{")
            let keys = dict.keys.sorted { lhs, rhs in
                lhs.utf16.lexicographicallyPrecedes(rhs.utf16)
            }
            for (index, key) in keys.enumerated() {
                if index > 0 { out.append(",") }
                writeString(key, to: &out)
                out.append(":")
                try write(dict[key]!, to: &out)
            }
            out.append("}")
        default:
            // Handle Swift Optionals wrapped inside Any.
            let mirror = Mirror(reflecting: value)
            if mirror.displayStyle == .optional {
                if let child = mirror.children.first {
                    try write(child.value, to: &out)
                } else {
                    out.append("null")
                }
            } else {
                throw EncodingError.unsupportedType(String(describing: type(of: value)))
            }
        }
    }

    /// ECMAScript Number::toString, which RFC 8785 §3.2.2.3 adopts: the shortest digits that
    /// read back as the same double, laid out plainly for exponents up to 21 and down to -6.
    static func writeDouble(_ value: Double, to out: inout String) throws {
        guard value.isFinite else { throw EncodingError.nonFiniteNumber }
        if value == 0 {
            out.append("0") // -0 too
            return
        }
        if value < 0 { out.append("-") }
        // Swift's description is the shortest round-trip form ("1e-07", "123.456", "1.0").
        let description = "\(value.magnitude)"
        let pieces = description.split(separator: "e", maxSplits: 1)
        let mantissa = pieces[0]
        let exponent = pieces.count > 1 ? Int(pieces[1])! : 0
        let halves = mantissa.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let whole = halves[0], fraction = halves.count > 1 ? halves[1] : ""
        var digits = Array(whole + fraction)
        // The value is 0.<digits> × 10^n.
        var n = whole.count + exponent
        while digits.count > 1, digits.first == "0" { digits.removeFirst(); n -= 1 }
        while digits.count > 1, digits.last == "0" { digits.removeLast() }
        let k = digits.count
        let text = String(digits)
        if k <= n, n <= 21 {
            out.append(text + String(repeating: "0", count: n - k))
        } else if 0 < n, n <= 21 {
            out.append(String(digits[..<n]) + "." + String(digits[n...]))
        } else if -6 < n, n <= 0 {
            out.append("0." + String(repeating: "0", count: -n) + text)
        } else {
            let e = n - 1
            let sign = e < 0 ? "-" : "+"
            let lead = k == 1 ? text : String(digits[0]) + "." + String(digits[1...])
            out.append(lead + "e" + sign + String(e.magnitude))
        }
    }

    private static func writeString(_ string: String, to out: inout String) {
        out.append("\"")
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x08: out.append("\\b")
            case 0x09: out.append("\\t")
            case 0x0A: out.append("\\n")
            case 0x0C: out.append("\\f")
            case 0x0D: out.append("\\r")
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x00...0x1F:
                out.append(String(format: "\\u%04x", scalar.value))
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
    }
}
