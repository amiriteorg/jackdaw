import Foundation

/// Checks the files an export carries beside a capture: the signed note history, a witness's
/// countersignature, or a timestamp token added later. Offline, like the rest of Verify.
public enum SidecarVerifier {
    public struct Report: Sendable, Equatable {
        public enum Kind: String, Sendable { case notes, witness, timestamp }
        public enum Verdict: Sendable, Equatable { case intact, broken, partial }
        public var kind: Kind
        public var verdict: Verdict
        public var title: String
        public var detail: String
        /// The capture it is about: compare with the media file's SHA-256 (SHA256SUMS).
        public var captureSHA256: String?
        public var rows: [(String, String)]

        public static func == (a: Report, b: Report) -> Bool {
            a.kind == b.kind && a.verdict == b.verdict && a.title == b.title && a.detail == b.detail
                && a.captureSHA256 == b.captureSHA256 && a.rows.map { [$0.0, $0.1] } == b.rows.map { [$0.0, $0.1] }
        }
    }

    /// A report when `data` is one of Jackdaw's side files, nil when it is anything else.
    public static func inspect(_ data: Data, fileName: String) -> Report? {
        guard data.count <= 4 * 1024 * 1024 else { return nil }
        if fileName.lowercased().hasSuffix(".tsr") { return timestamp(data) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let format = object["format"] as? String else { return nil }
        if format == NoteHistory.currentFormat, let history = try? SignedNotes.decode(data) { return notes(history) }
        if format == WitnessCountersignature.currentFormat,
           let countersignature = try? Witness.decode(WitnessCountersignature.self, from: data) { return witness(countersignature) }
        return nil
    }

    static func notes(_ history: NoteHistory) -> Report {
        let checks = SignedNotes.verify(history)
        var rows: [(String, String)] = []
        var broken = 0, unsigned = 0
        for (index, (entry, check)) in zip(history.entries, checks).enumerated() {
            let when = entry.fields?.createdAt?.formatted(.iso8601) ?? "time not recorded"
            let state: String
            switch check {
            case .signed(let key, _): state = "signed, key \(key?.prefix(16).uppercased() ?? "unknown")"
            case .unsigned(let reason): state = "not signed: \(reason)"; unsigned += 1
            case .badSignature: state = "SIGNATURE DOESN'T MATCH"; broken += 1
            case .brokenChain: state = "DOESN'T FOLLOW THE ENTRY BEFORE IT"; broken += 1
            case .otherCapture: state = "ABOUT ANOTHER FILE"; broken += 1
            case .unreadable: state = "CAN'T BE READ"; broken += 1
            }
            rows.append(("Entry \(index + 1)", "\(when) · \(state)"))
        }
        let verdict: Report.Verdict = broken > 0 ? .broken : (unsigned > 0 ? .partial : .intact)
        let title: String
        let detail: String
        switch verdict {
        case .intact:
            title = "Signed notes intact"
            detail = "Every entry is signed and names the one before it, so none of them was changed or reordered and none was taken out from between them. Entries removed from the end can't be detected."
        case .partial:
            title = "Signed notes intact, some entries unsigned"
            detail = "The signed entries check out. The unsigned entries come first and say they were written before notes were signed; they are not covered. Entries removed from the end can't be detected."
        case .broken:
            title = "Notes don't check out"
            detail = "At least one entry was changed, removed or reordered after it was signed, or its signature doesn't match."
        }
        return Report(kind: .notes, verdict: verdict, title: title, detail: detail, captureSHA256: history.captureSHA256, rows: rows)
    }

    static func witness(_ countersignature: WitnessCountersignature) -> Report {
        let check = Witness.verify(countersignature)
        var rows: [(String, String)] = [("Witness", check.witnessName)]
        if let statement = check.statement {
            rows.append(("Witness time", statement.witnessTime.formatted(.iso8601)))
            rows.append(("Requester key", statement.requesterKeySHA256.prefix(16).uppercased()))
            if let place = statement.location {
                rows.append(("Witness place", String(format: "%.5f, %.5f", place.latitude, place.longitude)))
            }
        }
        if let key = check.witnessKeySHA256 { rows.append(("Witness key", key.prefix(16).uppercased())) }
        return Report(kind: .witness, verdict: check.valid ? .intact : .broken,
                      title: check.valid ? "Countersignature intact" : "Countersignature doesn't check out",
                      detail: check.valid
                        ? "Signed by the witness's key over this file's hash. The name is what the witness wrote in its own certificate; nobody vouches for it."
                        : (check.problem ?? "It can't be checked."),
                      captureSHA256: check.statement?.sha256, rows: rows)
    }

    static func timestamp(_ data: Data) -> Report? {
        guard let token = try? RFC3161.parse(response: data, expectedSHA256: nil, nonce: nil) else { return nil }
        var rows: [(String, String)] = [("Time", token.genTime.formatted(.iso8601))]
        if let name = token.authorityName { rows.append(("Authority", name)) }
        rows.append(("Serial", token.serialNumber.uppercased()))
        return Report(kind: .timestamp, verdict: .partial, title: "Timestamp token",
                      detail: "An RFC 3161 timestamp for the hash below. This app reads it but doesn't check the authority's signature; `openssl ts -verify` with the authority's root certificate does.",
                      captureSHA256: token.sha256Hex, rows: rows)
    }
}
