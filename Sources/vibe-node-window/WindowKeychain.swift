import Foundation
import Security

/// The only file of this app that calls SecItem: one generic-password item per secret, the app's own (this-device-only, not
/// synchronised), every call no-UI (`kSecUseAuthenticationUIFail`): a query that would ask the owner fails instead, so the app
/// never raises a Keychain dialog itself. No access-list call: the item's default access is the creating app's code
/// requirement, so any other program asking for it gets the Keychain's own password dialog, which a session cannot answer.
/// Never run by a test (a test's keeper is `MemoryKeeper`); the owner's first pairing is the live check.
protocol SecretKeeper: AnyObject, Sendable {
    func read(_ account: String) -> Data?
    @discardableResult func write(_ account: String, _ data: Data) -> Bool
    func delete(_ account: String)
}

final class KeychainKeeper: SecretKeeper, @unchecked Sendable {
    static let service = "dev.vibeswitcher.node-window"

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false, kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
    }

    func read(_ account: String) -> Data? {
        var ask = query(account)
        ask[kSecReturnData as String] = true
        ask[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess else { return nil }
        return found as? Data
    }

    @discardableResult func write(_ account: String, _ data: Data) -> Bool {
        // Clear any stale item first (using our existing delete wrapper to keep exactly 3 SecItem calls per WindowLintTests).
        delete(account)
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrLabel as String] = "Vibe Node window key (\(account))"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

/// A keeper in memory: the shots', and any check's.
final class MemoryKeeper: SecretKeeper, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    func read(_ account: String) -> Data? { lock.withLock { items[account] } }
    @discardableResult func write(_ account: String, _ data: Data) -> Bool { lock.withLock { items[account] = data }; return true }
    func delete(_ account: String) { lock.withLock { items[account] = nil } }
}
