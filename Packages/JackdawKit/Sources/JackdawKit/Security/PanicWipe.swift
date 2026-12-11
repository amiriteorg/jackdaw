import CommonCrypto
import Foundation
import Security

/// Erases everything the app holds: signed evidence, the capture inbox, scratch files
/// and the signing key.
///
/// On iOS each file is encrypted with its own key under data protection, and deleting
/// the file discards that key, so the bytes left on flash can't be decrypted. Destroying
/// the signing key means a seized device can't sign anything as this journalist again.
/// Files already exported or sent elsewhere are, of course, out of reach.
public enum PanicWipe {
    public struct Report: Sendable, Equatable {
        public var removedItems: Int
        public var keyDestroyed: Bool
        /// Paths that could not be removed, with the reason. Empty on a clean wipe.
        public var failures: [String]
    }

    /// Removes the contents of each directory (the directories themselves stay, so the
    /// app keeps working), then calls `destroyKey`. Carries on past individual failures
    /// and reports them: a partial wipe beats stopping at the first error.
    public static func wipe(directories: [URL], destroyKey: () throws -> Void) -> Report {
        let fm = FileManager.default
        var removed = 0
        var failures: [String] = []
        for directory in directories {
            guard let children = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { continue }
            for child in children {
                do {
                    try fm.removeItem(at: child)
                    removed += 1
                } catch {
                    failures.append("\(child.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        var keyDestroyed = false
        do {
            try destroyKey()
            keyDestroyed = true
        } catch {
            failures.append("signing key: \(error.localizedDescription)")
        }
        return Report(removedItems: removed, keyDestroyed: keyDestroyed, failures: failures)
    }
}

/// An optional app PIN, with an optional duress PIN that wipes everything instead.
///
/// The PINs are stored only as PBKDF2-SHA256 hashes with a random salt. Capture never
/// needs the PIN; it guards viewing, exporting and settings.
public struct PINLock: Sendable {
    public enum Outcome: Sendable, Equatable { case unlocked, duress, wrong }

    public struct Hash: Codable, Sendable, Equatable {
        public var salt: Data
        public var digest: Data
        public var rounds: Int
    }

    public var unlock: Hash?
    public var duress: Hash?

    public init(unlock: Hash? = nil, duress: Hash? = nil) {
        self.unlock = unlock
        self.duress = duress
    }

    public var isEnabled: Bool { unlock != nil }

    /// Both hashes are always derived, so the time a check takes doesn't tell someone
    /// watching whether the duress PIN, the real one or a wrong one was entered. Without a
    /// second PIN a stand-in is derived in its place, so the time doesn't tell whether one
    /// is set either.
    public func check(_ pin: String) -> Outcome {
        check(pin, matching: Self.matches)
    }

    /// `check` with the comparison passed in, so tests can see what is derived.
    func check(_ pin: String, matching matches: (String, Hash) -> Bool) -> Outcome {
        guard let ascii = Self.normalized(pin) else { return .wrong }
        // Earlier versions hashed a PIN as typed: one typed in another script is tried that
        // way too. Every form is tried against both hashes, whatever matches.
        let forms = ascii == pin ? [ascii] : [ascii, pin]
        let duressHash = duress ?? Self.standIn(rounds: unlock?.rounds ?? Self.defaultRounds)
        let duressMatched = forms.map { matches($0, duressHash) }.contains(true)
        let isDuress = duress != nil && duressMatched
        let isUnlock = unlock.map { hash in forms.map { matches($0, hash) }.contains(true) } ?? false
        if isDuress { return .duress }
        if isUnlock { return .unlocked }
        return .wrong
    }

    /// Seconds left before another PIN may be tried. Four wrong PINs are free; then the
    /// wait grows like the iPhone's own passcode: 1 minute, 5, 15, then an hour each.
    /// A clock set earlier than the last failure restarts the full wait rather than ending it.
    public static func wait(failures: Int, lastFailure: Date?, now: Date = Date()) -> TimeInterval {
        guard let lastFailure, failures >= 5 else { return 0 }
        let delay: TimeInterval = switch failures {
        case 5: 60
        case 6: 300
        case 7: 900
        default: 3600
        }
        let elapsed = now.timeIntervalSince(lastFailure)
        guard elapsed >= 0 else { return delay }
        return max(0, delay - elapsed)
    }

    public static let defaultRounds = 210_000

    /// A hash no PIN matches, with a random salt and digest, to derive against when there is
    /// no second PIN.
    static func standIn(rounds: Int) -> Hash {
        Hash(salt: randomBytes(16), digest: randomBytes(32), rounds: rounds)
    }

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = Data(count: count)
        bytes.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        return bytes
    }

    /// The PIN in ASCII digits, or nil when it holds anything but decimal digits. Digits of
    /// any script (Arabic-Indic, full-width, Devanagari…) read as 0–9, so a PIN set on one
    /// keyboard opens from another. Other numerals (½, ², Ⅻ) are refused.
    public static func normalized(_ pin: String) -> String? {
        var ascii = ""
        for scalar in pin.unicodeScalars {
            guard scalar.properties.generalCategory == .decimalNumber,
                  let value = scalar.properties.numericValue, value >= 0, value <= 9 else { return nil }
            ascii.append(String(Int(value)))
        }
        return ascii
    }

    /// Hashes the PIN in ASCII digits (see `normalized`).
    public static func hash(_ pin: String, rounds: Int = defaultRounds) -> Hash {
        var salt = Data(count: 16)
        salt.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        return Hash(salt: salt, digest: derive(normalized(pin) ?? pin, salt: salt, rounds: rounds), rounds: rounds)
    }

    static func matches(_ pin: String, _ hash: Hash) -> Bool {
        let candidate = derive(pin, salt: hash.salt, rounds: hash.rounds)
        // Constant-time comparison.
        guard candidate.count == hash.digest.count else { return false }
        return zip(candidate, hash.digest).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func derive(_ pin: String, salt: Data, rounds: Int) -> Data {
        var out = Data(count: 32)
        let password = Array(pin.utf8)
        out.withUnsafeMutableBytes { outBytes in
            salt.withUnsafeBytes { saltBytes in
                _ = CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    password.map { CChar(bitPattern: $0) }, password.count,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                    outBytes.bindMemory(to: UInt8.self).baseAddress, 32
                )
            }
        }
        return out
    }
}
