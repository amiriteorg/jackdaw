import Foundation

extension VerificationReport {
    /// Status codes that say the media no longer matches the hash the claim signed, and
    /// nothing else: the manifest itself, and so its segment list, is still as signed.
    static let contentHashMismatches: Set<String> = [
        "assertion.dataHash.mismatch", "assertion.bmffHash.mismatch", "assertion.boxesHash.mismatch"
    ]

    /// The video segment hashes to check the file against, or nil when they can't be relied on.
    ///
    /// Read from the manifest only when it checks out, or when the only failures are the
    /// media's own hash: then the list is still the one that was signed, and comparing with
    /// it shows which spans changed. Any other failure (a broken signature, a changed
    /// assertion) means the list itself can't be trusted.
    public var trustedVideoSegmentHashes: [String]? {
        guard !signedVideoSegmentHashes.isEmpty, state != .missing else { return nil }
        if isIntact { return signedVideoSegmentHashes }
        guard !failures.isEmpty, failures.allSatisfy({ Self.contentHashMismatches.contains($0.code) }) else { return nil }
        return signedVideoSegmentHashes
    }
}
