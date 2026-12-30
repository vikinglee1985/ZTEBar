import CryptoKit
import Foundation
import IOKit

/// Stores all device router passwords & Mihomo API secrets in an AES-256-GCM encrypted local vault
/// (`~/Library/Application Support/ZTEBar/credentials.enc`, POSIX 0600) bound to this Mac's hardware UUID.
/// Completely avoids macOS Keychain ACL prompts across ad-hoc rebuilds and multi-device switching.
public final class KeychainStore: @unchecked Sendable {
    public static let shared = KeychainStore()

    private struct VaultPayload: Codable {
        var routerPasswords: [String: String] = [:]
        var mihomoSecrets: [String: String] = [:]
    }

    private let storageURL: URL
    private let lock = NSLock()
    private var cachedVault: VaultPayload?

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.storageURL = appSupport
                .appendingPathComponent("ZTEBar", isDirectory: true)
                .appendingPathComponent("credentials.enc")
        }
    }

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

    // MARK: - AES-256-GCM Encrypted Persistence

    private func loadVaultLocked() -> VaultPayload {
        if let cached = cachedVault {
            return cached
        }

        if let encryptedData = try? Data(contentsOf: storageURL),
           !encryptedData.isEmpty,
           let decrypted = decrypt(encryptedData),
           let decoded = try? JSONDecoder().decode(VaultPayload.self, from: decrypted) {
            cachedVault = decoded
            return decoded
        }

        let empty = VaultPayload()
        cachedVault = empty
        return empty
    }

    @discardableResult
    private func persistVaultLocked(_ vault: VaultPayload) -> Bool {
        cachedVault = vault
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let plaintext = try JSONEncoder().encode(vault)
            guard let ciphertext = encrypt(plaintext) else {
                return false
            }
            try ciphertext.write(to: storageURL, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
            return true
        } catch {
            return false
        }
    }

    private func deriveHardwareKey() -> SymmetricKey {
        let machineID = Self.hardwarePlatformUUID() ?? "\(NSUserName())@\(ProcessInfo.processInfo.hostName)"
        let ikm = SymmetricKey(data: Data(machineID.utf8))
        let salt = Data("com.vikinglee.ZTEBar.local-vault.salt.v1".utf8)
        let info = Data("ZTEBar-AES256GCM-Credentials".utf8)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: info,
            outputByteCount: 32
        )
    }

    private func encrypt(_ plaintext: Data) -> Data? {
        let key = deriveHardwareKey()
        guard let sealed = try? AES.GCM.seal(plaintext, using: key) else {
            return nil
        }
        return sealed.combined
    }

    private func decrypt(_ combined: Data) -> Data? {
        let key = deriveHardwareKey()
        guard let box = try? AES.GCM.SealedBox(combined: combined) else {
            return nil
        }
        return try? AES.GCM.open(box, using: key)
    }

    private static func hardwarePlatformUUID() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "IOPlatformUUID" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? String else {
            return nil
        }
        let trimmed = prop.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
