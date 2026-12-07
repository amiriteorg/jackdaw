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
    static let maxFailedAttempts = 10

    private static let service = "org.amirite.jackdaw.pin"

    init() {
        if let stored = Self.load() {
            lock = PINLock(unlock: stored.unlock, duress: stored.duress)
            failedAttempts = stored.failedAttempts ?? 0
        }
    }

    var isEnabled: Bool { lock.isEnabled }
    var hasDuress: Bool { lock.duress != nil }
    /// True when opening the library or settings needs the PIN first.
    var needsPIN: Bool { lock.isEnabled && !isUnlocked }

    func relock() { isUnlocked = false }

    /// Checks a PIN off the main thread (PBKDF2 is deliberately slow).
    func check(_ pin: String) async -> PINLock.Outcome {
        let lock = lock
        let outcome = await Task.detached { lock.check(pin) }.value
        if outcome == .wrong {
            failedAttempts += 1
        } else {
            isUnlocked = true
            failedAttempts = 0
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

    func removePIN() {
        lock = PINLock()
        failedAttempts = 0
        save()
    }

    func resetFailedAttempts() {
        failedAttempts = 0
        save()
    }

    // MARK: Keychain

    private func save() {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service]
        SecItemDelete(base as CFDictionary)
        guard lock.isEnabled, let data = try? JSONEncoder().encode(Stored(lock: lock, failedAttempts: failedAttempts)) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func load() -> Stored? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        return stored
    }

    private struct Stored: Codable {
        var unlock: PINLock.Hash?
        var duress: PINLock.Hash?
        var failedAttempts: Int?
        init(lock: PINLock, failedAttempts: Int) { unlock = lock.unlock; duress = lock.duress; self.failedAttempts = failedAttempts }
    }
}
