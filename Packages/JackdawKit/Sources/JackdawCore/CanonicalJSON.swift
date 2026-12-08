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

    public static func sha256Hex(of value: Any) throws -> String {
        Hashing.sha256Hex(of: try encode(value))
    }

    private static func write(_ value: Any, to out: inout String) throws {
        switch value {
        case is NSNull:
            out.append("null")
        case let bool as Bool:
            out.append(bool ? "true" : "false")
        case let int as Int:
            out.append(String(int))
        case let int as Int64:
            out.append(String(int))
        case let int as UInt64:
            out.append(String(int))
        case let double as Double:
            try writeDouble(double, to: &out)
        case let float as Float:
            try writeDouble(Double(float), to: &out)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                out.append(number.boolValue ? "true" : "false")
            } else {
                let d = number.doubleValue
                if d.isFinite, floor(d) == d, abs(d) < 9_007_199_254_740_992 {
                    out.append(String(Int64(d)))
                } else {
                    try writeDouble(d, to: &out)
                }
            }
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

    private static func writeDouble(_ value: Double, to out: inout String) throws {
        guard value.isFinite else { throw EncodingError.nonFiniteNumber }
        if value == 0 {
            out.append("0")
            return
        }
        // RFC 8785 follows ECMAScript Number::toString: exact integers in [-1e15, 1e15]
        // have no decimal point.
        if value.truncatingRemainder(dividingBy: 1) == 0, abs(value) < 1e15 {
            out.append(String(Int64(value)))
            return
        }
        let raw = String(value)
        if raw.hasSuffix(".0") {
            out.append(String(raw.dropLast(2)))
        } else {
            out.append(raw.lowercased())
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
