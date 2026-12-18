import Foundation
import Security

/// Stores all device router passwords & Mihomo API secrets inside a single unified Keychain vault item
/// backed by an in-memory cache so polling and switching between U30 Air / F50 Pro never repeatedly prompt macOS Keychain.
public final class KeychainStore: @unchecked Sendable {
    public static let shared = KeychainStore()

    private let vaultService = "com.vikinglee.ZTEBar.credentials-vault"
    private let vaultAccount = "default"
    private let legacyRouterService = "com.vikinglee.ZTEBar.router-admin"
    private let legacyMihomoService = "com.vikinglee.ZTEBar.mihomo-secret"

    private struct VaultPayload: Codable {
        var routerPasswords: [String: String] = [:]
        var mihomoSecrets: [String: String] = [:]
    }

    private let lock = NSLock()
    private var cachedVault: VaultPayload?

    private init() {}

    // MARK: - Router Admin Password

    public func password(for account: String) -> String? {
        lock.withLock {
            let vault = loadVaultLocked()
            return vault.routerPasswords[account]
        }
    }

    @discardableResult
    public func savePassword(_ password: String, for account: String) -> Bool {
        lock.withLock {
            var vault = loadVaultLocked()
            vault.routerPasswords[account] = password
            return persistVaultLocked(vault)
        }
    }

    @discardableResult
    public func deletePassword(for account: String) -> Bool {
        lock.withLock {
            var vault = loadVaultLocked()
            vault.routerPasswords.removeValue(forKey: account)
            return persistVaultLocked(vault)
        }
    }

    public func allSavedAccounts() -> [String] {
        lock.withLock {
            let vault = loadVaultLocked()
            return vault.routerPasswords.keys.sorted()
        }
    }

    // MARK: - Mihomo API Secret

    public func mihomoSecret(for account: String) -> String? {
        lock.withLock {
            let vault = loadVaultLocked()
            return vault.mihomoSecrets[account]
        }
    }

    @discardableResult
    public func saveMihomoSecret(_ secret: String, for account: String) -> Bool {
        lock.withLock {
            var vault = loadVaultLocked()
            vault.mihomoSecrets[account] = secret
            return persistVaultLocked(vault)
        }
    }

    @discardableResult
    public func deleteMihomoSecret(for account: String) -> Bool {
        lock.withLock {
            var vault = loadVaultLocked()
            vault.mihomoSecrets.removeValue(forKey: account)
            return persistVaultLocked(vault)
        }
    }

    public func allSavedMihomoAccounts() -> [String] {
        lock.withLock {
            let vault = loadVaultLocked()
            return vault.mihomoSecrets.keys.sorted()
        }
    }

    // MARK: - Unified Vault Persistence & One-Time Legacy Migration

    private func loadVaultLocked() -> VaultPayload {
        if let cached = cachedVault {
            return cached
        }

        if let rawData = readRawItem(service: vaultService, account: vaultAccount),
           let decoded = try? JSONDecoder().decode(VaultPayload.self, from: rawData) {
            cachedVault = decoded
            return decoded
        }

        // First launch on unified vault: migrate any legacy per-device items once and clean them up
        var migrated = VaultPayload()
        var foundLegacy = false

        for account in listAccounts(service: legacyRouterService) {
            if let data = readRawItem(service: legacyRouterService, account: account),
               let pw = String(data: data, encoding: .utf8), !pw.isEmpty {
                migrated.routerPasswords[account] = pw
                foundLegacy = true
            }
        }
        for account in listAccounts(service: legacyMihomoService) {
            if let data = readRawItem(service: legacyMihomoService, account: account),
               let secret = String(data: data, encoding: .utf8), !secret.isEmpty {
                migrated.mihomoSecrets[account] = secret
                foundLegacy = true
            }
        }

        if foundLegacy {
            if persistVaultLocked(migrated) {
                for account in migrated.routerPasswords.keys {
                    deleteRawItem(service: legacyRouterService, account: account)
                }
                for account in migrated.mihomoSecrets.keys {
                    deleteRawItem(service: legacyMihomoService, account: account)
                }
            }
        } else {
            cachedVault = migrated
        }
        return migrated
    }

    @discardableResult
    private func persistVaultLocked(_ vault: VaultPayload) -> Bool {
        cachedVault = vault
        guard let data = try? JSONEncoder().encode(vault) else {
            return false
        }
        return writeRawItem(data, service: vaultService, account: vaultAccount)
    }

    // MARK: - Low-Level Security.framework Helpers

    private func readRawItem(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return data
    }

    @discardableResult
    private func writeRawItem(_ data: Data, service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    private func deleteRawItem(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func listAccounts(service: String) -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            return []
        }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }
}
