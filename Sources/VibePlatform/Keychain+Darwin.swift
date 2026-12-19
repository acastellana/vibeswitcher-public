#if canImport(Darwin)
import Foundation
import Security

// The Mac's Keychain: the session host's `VaultStorage.keychainKey` and `removeKeychainKey` bodies
// (Sources/VibeHost/VaultStorage.swift), moved here unchanged but for the key's type: bytes here, made by the caller
// (`make`), which holds CryptoKit's `SymmetricKey`. `read` is main's of 2026-11-27 (its status and whether the key was
// made on this read, `VaultStorage.KeyRead`), moved here the same way.
extension Platform.Keychain {
    enum System {
        static let notAKey: Int32 = errSecDecode

        private static func query(service: String, account: String) -> [String: Any] {
            [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
             kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
             kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
        }

        static func read(service: String, account: String, label: String, size: Int, make: () -> Data) -> Read? {
            let item = query(service: service, account: account)
            var found: CFTypeRef?
            var lookup = item
            lookup[kSecReturnData as String] = true
            lookup[kSecMatchLimit as String] = kSecMatchLimitOne
            let status = SecItemCopyMatching(lookup as CFDictionary, &found)
            if status == errSecSuccess {
                guard let data = found as? Data, data.count == size else { return .unreadable(notAKey) }
                return .found(data, made: false)
            }
            guard status == errSecItemNotFound else { return .unreadable(status) }
            let data = make()
            var add = item
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = label
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let added = SecItemAdd(add as CFDictionary, nil)
            return added == errSecSuccess ? .found(data, made: true) : .unreadable(added)
        }

        static func nodeRecord(make: () -> Data) -> (bytes: Data, created: Bool)? {
            let item = query(service: "dev.vibeswitcher.node-record", account: "vault")
            var lookup = item
            lookup[kSecReturnData as String] = true
            lookup[kSecMatchLimit as String] = kSecMatchLimitOne
            var value: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &value)
            let state: Platform.RecordItemLookup
            if status == errSecSuccess, let bytes = value as? Data { state = .found(bytes) }
            else if status == errSecItemNotFound { state = .absent }
            else { state = .denied }
            return state.resolve(make: make) { bytes in
                var add = item
                add[kSecValueData as String] = bytes
                add[kSecAttrLabel as String] = "VibeSwitcher Mac node record"
                add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
            }
        }

        static func remove(service: String, account: String) {
            SecItemDelete(query(service: service, account: account) as CFDictionary)
        }
    }
}
#endif
