import CryptoKit
import Darwin
import Foundation
import IOKit
import Security

/// Local AES-256-GCM encrypted credential vault stored under `Application Support/MobaMac/credentials.vault`
/// with strict `0600` POSIX permissions and hardware-bound HKDF key derivation.
///
/// Why not legacy macOS Login Keychain for ad-hoc signed builds?
/// Every ad-hoc rebuild produces a new CDHash, which causes macOS Login Keychain ACLs to repeatedly
/// pop up system password dialogs on every app update (stacking on top of Touch ID / LAContext prompts).
/// Storing secrets in an AES-256-GCM vault gated by `LocalAuthVault` guarantees:
/// - Zero legacy Keychain ACL popups across updates
/// - At most ONE native Touch ID / Mac login password prompt per configured unlock window
/// - Strict `0600` owner-only storage bound to this Mac's `IOPlatformUUID` + user UID
public final class EncryptedVaultCredentialStore: CredentialStore, @unchecked Sendable {
    public static let shared = EncryptedVaultCredentialStore()

    private struct VaultEnvelope: Codable {
        let version: Int
        let saltBase64: String
        let sealedBoxBase64: String
    }

    private let vaultURL: URL
    private let machineBinding: String
    private let lock = NSLock()
    private var cachedSecrets: [String: String]?
    private var cachedSalt: Data?

    public init(vaultURL: URL? = nil, machineBindingOverride: String? = nil) {
        if let vaultURL {
            self.vaultURL = vaultURL
        } else {
            let paths = AppPaths()
            self.vaultURL = paths.baseDirectory.appendingPathComponent("credentials.vault")
        }
        self.machineBinding = machineBindingOverride ?? Self.defaultMachineBinding()
    }

    private func storageKey(for sessionId: UUID, kind: CredentialKind) -> String {
        "\(kind.rawValue):\(sessionId.uuidString)"
    }

    public func saveSecret(_ secret: String, for sessionId: UUID, kind: CredentialKind) throws {
        try lock.withLock {
            var map = loadSecretsLocked()
            map[storageKey(for: sessionId, kind: kind)] = secret
            try persistSecretsLocked(map)
            cachedSecrets = map
        }
    }

    public func loadSecret(for sessionId: UUID, kind: CredentialKind) -> String? {
        lock.withLock {
            let map = loadSecretsLocked()
            return map[storageKey(for: sessionId, kind: kind)]
        }
    }

    public func deleteSecret(for sessionId: UUID, kind: CredentialKind) {
        lock.withLock {
            var map = loadSecretsLocked()
            let key = storageKey(for: sessionId, kind: kind)
            guard map.removeValue(forKey: key) != nil else { return }
            if map.isEmpty {
                try? FileManager.default.removeItem(at: vaultURL)
                cachedSecrets = [:]
            } else {
                try? persistSecretsLocked(map)
                cachedSecrets = map
            }
        }
    }

    public func hasSecret(for sessionId: UUID, kind: CredentialKind) -> Bool {
        lock.withLock {
            let map = loadSecretsLocked()
            if let val = map[storageKey(for: sessionId, kind: kind)], !val.isEmpty {
                return true
            }
            return false
        }
    }

    // MARK: - Internal Encryption / Disk I/O (must hold `lock`)

    private func loadSecretsLocked() -> [String: String] {
        if let cachedSecrets {
            return cachedSecrets
        }
        guard FileManager.default.fileExists(atPath: vaultURL.path),
              let raw = try? Data(contentsOf: vaultURL),
              let envelope = try? JSONDecoder().decode(VaultEnvelope.self, from: raw),
              envelope.version == 1,
              let salt = Data(base64Encoded: envelope.saltBase64),
              let sealedData = Data(base64Encoded: envelope.sealedBoxBase64) else {
            cachedSecrets = [:]
            return [:]
        }

        do {
            let key = deriveSymmetricKey(salt: salt)
            let sealedBox = try AES.GCM.SealedBox(combined: sealedData)
            let plaintext = try AES.GCM.open(sealedBox, using: key)
            let decoded = try JSONDecoder().decode([String: String].self, from: plaintext)
            cachedSalt = salt
            cachedSecrets = decoded
            return decoded
        } catch {
            cachedSecrets = [:]
            return [:]
        }
    }

    private func persistSecretsLocked(_ map: [String: String]) throws {
        let fm = FileManager.default
        let dir = vaultURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            chmod(dir.path, 0o700)
        }

        let salt: Data
        if let existingSalt = cachedSalt, existingSalt.count == 32 {
            salt = existingSalt
        } else {
            salt = Self.randomBytes(count: 32)
            cachedSalt = salt
        }

        let key = deriveSymmetricKey(salt: salt)
        let plaintext = try JSONEncoder().encode(map)
        let sealedBox = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealedBox.combined else {
            throw KeychainError.encodingFailed
        }

        let envelope = VaultEnvelope(
            version: 1,
            saltBase64: salt.base64EncodedString(),
            sealedBoxBase64: combined.base64EncodedString()
        )
        let data = try JSONEncoder().encode(envelope)
        try data.write(to: vaultURL, options: [.atomic])
        chmod(vaultURL.path, 0o600)
    }

    private func deriveSymmetricKey(salt: Data) -> SymmetricKey {
        let ikm = SymmetricKey(data: Data(machineBinding.utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: Data("com.mobamac.encrypted-vault.v1".utf8),
            outputByteCount: 32
        )
    }

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        return Data((0..<count).map { _ in UInt8.random(in: 0...255) })
    }

    private static func defaultMachineBinding() -> String {
        let hwUUID = hardwarePlatformUUID()
        let uid = getuid()
        let user = NSUserName()
        return "\(hwUUID)|uid:\(uid)|user:\(user)|com.mobamac.credentials"
    }

    private static func hardwarePlatformUUID() -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return "fallback-platform-uuid" }
        defer { IOObjectRelease(service) }
        if let prop = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
           !prop.isEmpty {
            return prop
        }
        return "fallback-platform-uuid"
    }
}
