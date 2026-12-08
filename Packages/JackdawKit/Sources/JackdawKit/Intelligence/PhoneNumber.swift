import Foundation

/// A phone number in international (E.164) form, read offline from how people write numbers.
///
/// It knows the ITU country calling codes and the North American area codes outside the US,
/// not each country's numbering plan, so a number it accepts is well-formed, not proven to exist.
public struct PhoneNumber: Hashable, Sendable {
    /// Country calling code without the plus, such as "44".
    public let callingCode: String
    /// The digits after the calling code.
    public let nationalNumber: String
    /// ISO 3166 region codes that use this number's calling code, the likeliest first. "001"
    /// marks an international service (satellite, toll-free, shared networks).
    public let regions: [String]

    /// "+442079460958".
    public var e164: String { "+" + callingCode + nationalNumber }

    /// Reads a number as written ("+44 20 7946 0958", "0044 20…", "(415) 555-0132").
    /// A number without an international prefix is read as a number in `defaultRegion`.
    public static func parse(_ text: String, defaultRegion: String? = nil) -> PhoneNumber? {
        // Drop an extension ("ext. 12", "x12", "#12").
        var body = text.lowercased()
        for marker in ["ext", "x", "#", ";"] {
            if let range = body.range(of: marker) { body = String(body[..<range.lowerBound]) }
        }
        let allowed = CharacterSet(charactersIn: "0123456789+ -.()/\u{00A0}")
        guard body.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let plus = body.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        var digits = body.filter(\.isASCII).filter(\.isNumber)
        guard digits.count >= 5, digits.count <= 17 else { return nil }

        let region = defaultRegion?.uppercased()
        var international = plus
        if !plus {
            if digits.hasPrefix("00") {
                digits.removeFirst(2); international = true
            } else if digits.hasPrefix("011"), let region, Self.nanp.contains(region) {
                digits.removeFirst(3); international = true
            }
        }

        if international {
            guard let code = callingCode(prefixOf: digits) else { return nil }
            var national = String(digits.dropFirst(code.count))
            // "+44 (0)20…": a trunk 0 written after the calling code.
            if code != "39", national.hasPrefix("0"), text.contains("(0)") { national.removeFirst() }
            return make(code: code, national: national)
        }

        guard let region, let code = codeByRegion[region] else { return nil }
        var national = digits
        if code == "1" {
            if national.count == 11, national.hasPrefix("1") { national.removeFirst() }
        } else if national.hasPrefix("0"), !keepsTrunkZero.contains(region) {
            national.removeFirst()
        }
        return make(code: code, national: national)
    }

    private static func make(code: String, national: String) -> PhoneNumber? {
        guard national.count >= 4, code.count + national.count <= 15,
              let first = national.first, first != "0" || code == "39"
        else { return nil }
        var regions = regionsByCode[code] ?? []
        if code == "1" {
            // North America: exactly ten digits, area code and exchange not starting 0 or 1.
            let chars = Array(national)
            guard chars.count == 10, chars[0] >= "2", chars[3] >= "2" else { return nil }
            let area = String(chars[0..<3])
            let region = nanpAreas[area] ?? "US"
            regions = [region] + regions.filter { $0 != region }
        }
        return PhoneNumber(callingCode: code, nationalNumber: national, regions: regions)
    }

    static func callingCode(prefixOf digits: String) -> String? {
        // Calling codes are a prefix code: no code is the start of another.
        for length in 1...3 where digits.count > length {
            let candidate = String(digits.prefix(length))
            if regionsByCode[candidate] != nil { return candidate }
        }
        return nil
    }

    // MARK: - Tables

    static let nanp: Set<String> = Set(regionsByCode["1"] ?? [])
    /// Italy and its neighbours keep the leading 0 of landlines in international form.
    static let keepsTrunkZero: Set<String> = ["IT", "SM", "VA"]

    static let regionsByCode: [String: [String]] = {
        var table: [String: [String]] = [:]
        for line in callingCodeTable.split(separator: "\n") {
            let fields = line.split(separator: " ").map(String.init)
            guard let code = fields.first, fields.count > 1 else { continue }
            table[code] = Array(fields.dropFirst())
        }
        return table
    }()

    static let codeByRegion: [String: String] = {
        var table: [String: String] = [:]
        for (code, regions) in regionsByCode {
            for region in regions where region != "001" && table[region] == nil { table[region] = code }
        }
        return table
    }()

    /// ITU-T E.164 assigned country codes: code, then the regions that use it.
    static let callingCodeTable = """
    1 US CA AG AI AS BB BM BS DM DO GD GU JM KN KY LC MP MS PR SX TC TT VC VG VI
    7 RU KZ
    20 EG
    27 ZA
    30 GR
    31 NL
    32 BE
    33 FR
    34 ES
    36 HU
    39 IT VA SM
    40 RO
    41 CH
    43 AT
    44 GB GG IM JE
    45 DK
    46 SE
    47 NO SJ
    48 PL
    49 DE
    51 PE
    52 MX
    53 CU
    54 AR
    55 BR
    56 CL
    57 CO
    58 VE
    60 MY
    61 AU CC CX
    62 ID
    63 PH
    64 NZ
    65 SG
    66 TH
    81 JP
    82 KR
    84 VN
    86 CN
    90 TR
    91 IN
    92 PK
    93 AF
    94 LK
    95 MM
    98 IR
    211 SS
    212 MA EH
    213 DZ
    216 TN
    218 LY
    220 GM
    221 SN
    222 MR
    223 ML
    224 GN
    225 CI
    226 BF
    227 NE
    228 TG
    229 BJ
    230 MU
    231 LR
    232 SL
    233 GH
    234 NG
    235 TD
    236 CF
    237 CM
    238 CV
    239 ST
    240 GQ
    241 GA
    242 CG
    243 CD
    244 AO
    245 GW
    246 IO
    247 AC
    248 SC
    249 SD
    250 RW
    251 ET
    252 SO
    253 DJ
    254 KE
    255 TZ
    256 UG
    257 BI
    258 MZ
    260 ZM
    261 MG
    262 RE YT
    263 ZW
    264 NA
    265 MW
    266 LS
    267 BW
    268 SZ
    269 KM
    290 SH TA
    291 ER
    297 AW
    298 FO
    299 GL
    350 GI
    351 PT
    352 LU
    353 IE
    354 IS
    355 AL
    356 MT
    357 CY
    358 FI AX
    359 BG
    370 LT
    371 LV
    372 EE
    373 MD
    374 AM
    375 BY
    376 AD
    377 MC
    378 SM
    380 UA
    381 RS
    382 ME
    383 XK
    385 HR
    386 SI
    387 BA
    389 MK
    420 CZ
    421 SK
    423 LI
    500 FK
    501 BZ
    502 GT
    503 SV
    504 HN
    505 NI
    506 CR
    507 PA
    508 PM
    509 HT
    590 GP BL MF
    591 BO
    592 GY
    593 EC
    594 GF
    595 PY
    596 MQ
    597 SR
    598 UY
    599 CW BQ
    670 TL
    672 NF
    673 BN
    674 NR
    675 PG
    676 TO
    677 SB
    678 VU
    679 FJ
    680 PW
    681 WF
    682 CK
    683 NU
    685 WS
    686 KI
    687 NC
    688 TV
    689 PF
    690 TK
    691 FM
    692 MH
    800 001
    808 001
    850 KP
    852 HK
    853 MO
    855 KH
    856 LA
    870 001
    878 001
    880 BD
    881 001
    882 001
    883 001
    886 TW
    888 001
    960 MV
    961 LB
    962 JO
    963 SY
    964 IQ
    965 KW
    966 SA
    967 YE
    968 OM
    970 PS
    971 AE
    972 IL
    973 BH
    974 QA
    975 BT
    976 MN
    977 NP
    979 001
    992 TJ
    993 TM
    994 AZ
    995 GE
    996 KG
    998 UZ
    """

    /// North American area codes outside the US; every other valid one is read as US.
    static let nanpAreas: [String: String] = {
        var table: [String: String] = [:]
        let canada = "204 226 236 249 250 257 263 289 306 343 354 365 367 368 382 403 416 418 428 431 437 438 450 468 474 506 514 519 548 579 581 584 587 604 613 639 647 672 683 705 709 742 753 778 780 782 807 819 825 867 873 879 902 905"
        for area in canada.split(separator: " ") { table[String(area)] = "CA" }
        let others = "242 BS 246 BB 264 AI 268 AG 284 VG 340 VI 345 KY 441 BM 473 GD 649 TC 658 JM 876 JM 664 MS 670 MP 671 GU 684 AS 721 SX 758 LC 767 DM 784 VC 787 PR 939 PR 809 DO 829 DO 849 DO 868 TT 869 KN"
        let fields = others.split(separator: " ").map(String.init)
        for index in stride(from: 0, to: fields.count - 1, by: 2) { table[fields[index]] = fields[index + 1] }
        return table
    }()
}
