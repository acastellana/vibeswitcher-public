#if canImport(Darwin)
import Foundation
import Security

// The app's key and the secrets you give it, in the login Keychain: what only the Mac has of `AppProof`
// (LeadVaultAppProof.swift), as it was there.
extension AppProof {
    /// The app's key in the login Keychain, made the first time (see `AppKeyStore`). Calls never ask for UI
    /// (`kSecUseAuthenticationUIFail`) and never sync (`kSecAttrSynchronizable: false`); the login Keychain's default
    /// access trusts this signed application alone. Nil when unreadable or absent without permission: the app then
    /// isn't the app to the host. Only the app makes one (AppDelegate), and besides it only the live test, run when
    /// asked for (KeychainLiveTests).
    public struct KeychainStore: AppKeyStore {
        public let service: String
        public let account: String

        public init(service: String = keychainService, account: String = "app") {
            self.service = service
            self.account = account
        }

        public func key() -> SymmetricKey? {
            let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                       kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
                                       kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
            var found: CFTypeRef?
            var query = item
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            let status = SecItemCopyMatching(query as CFDictionary, &found)
            if status == errSecSuccess, let data = found as? Data, data.count == keySize { return SymmetricKey(data: data) }
            // Only when there's none: one you refused stays yours (a new key would never match the host's).
            guard status == errSecItemNotFound else { return nil }
            let data = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            var add = item
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "VibeSwitcher app key"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess ? SymmetricKey(data: data) : nil
        }
    }

    /// A secret you typed in Settings (the ElevenLabs API key, the OpenAI one), in the login Keychain beside the app's
    /// key, with the same non-interactive, this-device-only attributes. Read only when it's used (the Brief me button,
    /// Test voice, Settings showing whether one is saved); never written anywhere else. Only the app makes one
    /// (AppDelegate); tests use `MemorySecret`.
    public struct KeychainSecret: SecretStore {
        public let service: String
        public let account: String
        /// What Keychain Access names the item.
        public let label: String

        public init(service: String = keychainService, account: String, label: String = "VibeSwitcher ElevenLabs API key") {
            self.service = service
            self.account = account
            self.label = label
        }

        private var item: [String: Any] {
            [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
             kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
             kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
        }

        public func read() -> String? {
            var query = item
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var found: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data,
                  let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
            return text
        }

        @discardableResult
        public func write(_ value: String?) -> Bool {
            let status = SecItemDelete(item as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { return false }
            guard let value, !value.isEmpty else { return true }
            var add = item
            add[kSecValueData as String] = Data(value.utf8)
            add[kSecAttrLabel as String] = label
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
    }
}
#endif
