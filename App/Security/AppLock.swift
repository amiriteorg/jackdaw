import Foundation
import JackdawKit
import Observation
import Security

/// The optional PIN in front of the library and settings. Capture is never locked:
/// anyone holding the phone can record, only the PIN holder can look back.
@MainActor @Observable
final class AppLock {
    private(set) var lock = PINLock()
    private(set) var isUnlocked = false
    /// Wrong PINs since the last right one. Kept in the keychain with the PIN hashes.
    private(set) var failedAttempts = 0
    /// When the last wrong PIN was entered; with `failedAttempts` it sets how long to wait.
    private(set) var lastFailure: Date?
    static let maxFailedAttempts = 10

    /// The keychain couldn't be read (as before the first unlock after a restart), so whether
    /// there is a PIN is unknown. Unknown is treated as set: the library stays locked, and
    /// nothing is written over the stored PIN until it can be read.
    private(set) var unreadable = false

    private static let service = "org.amirite.jackdaw.pin"

    init() {
        reload()
    }

    /// Reads the PIN from the keychain again. Only "not found" means there is no PIN.
    private func reload() {
        switch Self.load() {
        case .found(let stored):
            lock = PINLock(unlock: stored.unlock, duress: stored.duress)
            failedAttempts = stored.failedAttempts ?? 0
            lastFailure = stored.lastFailure
            unreadable = false
        case .missing:
            unreadable = false
        case .unreadable:
            unreadable = true
        }
    }

    var isEnabled: Bool { lock.isEnabled || unreadable }
    var hasDuress: Bool { lock.duress != nil }
    /// True when opening the library or settings needs the PIN first.
    var needsPIN: Bool { isEnabled && !isUnlocked }

    func relock() { isUnlocked = false }

    /// When the next PIN may be tried, or nil if now. Grows after repeated wrong PINs, so a
    /// short PIN can't be guessed by trying them all.
    var retryAt: Date? {
        #if DEBUG
        // UI tests that need more than five wrong PINs in a row (the clear-after-ten test).
        if ProcessInfo.processInfo.arguments.contains("-JackdawNoPINWait") { return nil }
        #endif
        let wait = PINLock.wait(failures: failedAttempts, lastFailure: lastFailure)
        return wait > 0 ? Date().addingTimeInterval(wait) : nil
    }

    /// Checks a PIN off the main thread (PBKDF2 is deliberately slow). While a wait is
    /// running nothing is checked and nothing is counted.
    func check(_ pin: String) async -> PINLock.Outcome {
        if unreadable { reload() }
        // Still unreadable: no PIN can be checked, and none is counted as wrong.
        guard !unreadable else { return .wrong }
        guard retryAt == nil else { return .wrong }
        let lock = lock
        let outcome = await Task.detached { lock.check(pin) }.value
        if outcome == .wrong {
            failedAttempts += 1
            lastFailure = Date()
        } else {
            isUnlocked = true
            failedAttempts = 0
            lastFailure = nil
        }
        save()
        return outcome
    }

    func setPIN(_ pin: String) async {
        let hash = await Task.detached { PINLock.hash(pin) }.value
        lock.unlock = hash
        isUnlocked = true
        save()
    }

    func setDuressPIN(_ pin: String?) async {
        if let pin {
            lock.duress = await Task.detached { PINLock.hash(pin) }.value
        } else {
            lock.duress = nil
        }
        save()
    }

    /// After a duress wipe: the second PIN becomes the only PIN. It was given away, so the
    /// app must keep opening to it, and Settings mustn't show that there was a second one.
    func promoteDuressPIN() {
        guard let duress = lock.duress else { return }
        lock = PINLock(unlock: duress, duress: nil)
        save()
    }

    func removePIN() {
        lock = PINLock()
        failedAttempts = 0
        lastFailure = nil
        save()
    }

    func resetFailedAttempts() {
        failedAttempts = 0
        lastFailure = nil
        save()
    }

    // MARK: Keychain

    /// Updates the keychain item in place. Deleting and re-adding would leave a moment with
    /// no PIN stored at all: the app quitting then would open the library to anyone.
    private func save() {
        // Never over a PIN that couldn't be read: that would remove or replace it.
        guard !unreadable else { return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service]
        guard lock.isEnabled else {
            SecItemDelete(base as CFDictionary)
            return
        }
        guard let data = try? JSONEncoder().encode(Stored(lock: lock, failedAttempts: failedAttempts, lastFailure: lastFailure)) else { return }
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private enum Read { case found(Stored), missing, unreadable }

    private static func load() -> Read {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true
        ]
        var item: CFTypeRef?
        #if DEBUG
        // UI tests: a keychain that can't be read, as before the first unlock after a restart.
        if ProcessInfo.processInfo.arguments.contains("-JackdawKeychainUnreadable") { return .unreadable }
        #endif
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        // Any other failure, or a record that doesn't decode, is a PIN that can't be read.
        guard status == errSecSuccess, let data = item as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return .unreadable }
        return .found(stored)
    }

    private struct Stored: Codable {
        var unlock: PINLock.Hash?
        var duress: PINLock.Hash?
        var failedAttempts: Int?
        var lastFailure: Date?
        init(lock: PINLock, failedAttempts: Int, lastFailure: Date?) {
            unlock = lock.unlock; duress = lock.duress
            self.failedAttempts = failedAttempts; self.lastFailure = lastFailure
        }
    }
}
