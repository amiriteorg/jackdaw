import Foundation
import Testing
@testable import JackdawKit

/// Regressions found reviewing release 1.2.
@Suite("Canonical JSON numbers")
struct CanonicalJSONNumberTests {
    /// RFC 8785 Appendix B: IEEE 754 bit patterns and their canonical text.
    static let vectors: [(UInt64, String)] = [
        (0x0000_0000_0000_0000, "0"),
        (0x8000_0000_0000_0000, "0"),
        (0x0000_0000_0000_0001, "5e-324"),
        (0x8000_0000_0000_0001, "-5e-324"),
        (0x7FEF_FFFF_FFFF_FFFF, "1.7976931348623157e+308"),
        (0xFFEF_FFFF_FFFF_FFFF, "-1.7976931348623157e+308"),
        (0x4340_0000_0000_0000, "9007199254740992"),
        (0xC340_0000_0000_0000, "-9007199254740992"),
        (0x4430_0000_0000_0000, "295147905179352830000"),
        (0x44B5_2D02_C7E1_4AF5, "9.999999999999997e+22"),
        (0x44B5_2D02_C7E1_4AF6, "1e+23"),
        (0x44B5_2D02_C7E1_4AF7, "1.0000000000000001e+23"),
        (0x444B_1AE4_D6E2_EF4E, "999999999999999700000"),
        (0x444B_1AE4_D6E2_EF4F, "999999999999999900000"),
        (0x444B_1AE4_D6E2_EF50, "1e+21"),
        (0x3EB0_C6F7_A0B5_ED8C, "9.999999999999997e-7"),
        (0x3EB0_C6F7_A0B5_ED8D, "0.000001"),
        (0x41B3_DE43_5555_5553, "333333333.3333332"),
        (0x41B3_DE43_5555_5554, "333333333.33333325"),
        (0x41B3_DE43_5555_5555, "333333333.3333333"),
        (0x41B3_DE43_5555_5556, "333333333.3333334"),
        (0x41B3_DE43_5555_5557, "333333333.33333343"),
        (0xBECB_F647_612F_3696, "-0.0000033333333333333333"),
        (0x4314_3FF3_C1CB_0959, "1424953923781206.2"),
    ]

    @Test("Numbers follow ECMAScript Number::toString (RFC 8785 Appendix B)")
    func appendixB() throws {
        for (bits, expected) in Self.vectors {
            let text = try CanonicalJSON.encodeString(Double(bitPattern: bits))
            #expect(text == expected, "0x\(String(bits, radix: 16))")
        }
        #expect(try CanonicalJSON.encodeString(1e-7) == "1e-7")
        #expect(try CanonicalJSON.encodeString(1e-5) == "0.00001")
        #expect(try CanonicalJSON.encodeString(1e16) == "10000000000000000")
        #expect(try CanonicalJSON.encodeString(0.1) == "0.1")
        #expect(try CanonicalJSON.encodeString(-12.5) == "-12.5")
        #expect(try CanonicalJSON.encodeString(9_007_199_254_740_993) == "9007199254740992", "integers are IEEE doubles")
    }

    @Test("0 and 1 read back from JSON stay numbers; true and false stay booleans")
    func zeroAndOne() throws {
        let parsed = try JSONSerialization.jsonObject(with: Data(#"{"a":0,"b":1,"c":true,"d":1.0,"e":false,"f":[0,1]}"#.utf8))
        #expect(try CanonicalJSON.encodeString(parsed) == #"{"a":0,"b":1,"c":true,"d":1,"e":false,"f":[0,1]}"#)
        let swift: [String: Any] = ["n": 0, "m": 1.0, "t": true]
        #expect(try CanonicalJSON.encodeString(swift) == #"{"m":1,"n":0,"t":true}"#)
    }
}
