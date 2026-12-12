import Foundation
import Security

public enum CredentialKind: String, Sendable {
    case sshPassword = "ssh-password"
    case sshKeyPassphrase = "ssh-key-passphrase"
    case aiApiKey = "ai-api-key"
}

public protocol CredentialStore: Sendable {
    func saveSecret(_ secret: String, for sessionId: UUID, kind: CredentialKind) throws
    func loadSecret(for sessionId: UUID, kind: CredentialKind) -> String?
    func deleteSecret(for sessionId: UUID, kind: CredentialKind)
    func hasSecret(for sessionId: UUID, kind: CredentialKind) -> Bool
}

public enum KeychainError: LocalizedError, Sendable {
    case unexpectedStatus(OSStatus)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain 错误 (\(status)): \(message)"
            }
            return "Keychain 错误 (\(status))"
        case .encodingFailed:
            return "凭据编码失败"
        }
    }
}

public final class KeychainService: CredentialStore, Sendable {
    public static let shared = KeychainService()
    private let service: String

    public init(service: String = "com.mobamac.credentials") {
        self.service = service
    }

    private func accountName(for sessionId: UUID, kind: CredentialKind) -> String {
        "\(kind.rawValue):\(sessionId.uuidString)"
    }

    public func saveSecret(_ secret: String, for sessionId: UUID, kind: CredentialKind) throws {
        guard let data = secret.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }
        let account = accountName(for: sessionId, kind: kind)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            addQuery[kSecAttrLabel as String] = "MobaMac (\(kind.rawValue))"
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus != errSecSuccess {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            return
        }

        throw KeychainError.unexpectedStatus(updateStatus)
    }

    public func loadSecret(for sessionId: UUID, kind: CredentialKind) -> String? {
        let account = accountName(for: sessionId, kind: kind)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let secret = String(data: data, encoding: .utf8) else {
            return nil
        }
        return secret
    }

    public func deleteSecret(for sessionId: UUID, kind: CredentialKind) {
        let account = accountName(for: sessionId, kind: kind)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    public func hasSecret(for sessionId: UUID, kind: CredentialKind) -> Bool {
        let account = accountName(for: sessionId, kind: kind)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: false,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess
    }
}

/// Thread-safe in-memory store useful for unit tests
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    private func key(_ sessionId: UUID, _ kind: CredentialKind) -> String {
        "\(kind.rawValue):\(sessionId.uuidString)"
    }

    public func saveSecret(_ secret: String, for sessionId: UUID, kind: CredentialKind) throws {
        lock.withLock {
            storage[key(sessionId, kind)] = secret
        }
    }

    public func loadSecret(for sessionId: UUID, kind: CredentialKind) -> String? {
        lock.withLock { storage[key(sessionId, kind)] }
    }

    public func deleteSecret(for sessionId: UUID, kind: CredentialKind) {
        lock.withLock { _ = storage.removeValue(forKey: key(sessionId, kind)) }
    }

    public func hasSecret(for sessionId: UUID, kind: CredentialKind) -> Bool {
        lock.withLock { storage[key(sessionId, kind)] != nil }
    }
}
