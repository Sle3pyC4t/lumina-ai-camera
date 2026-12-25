import Foundation
import Security

// MARK: - Secret Store Protocol & Keys

/// Well-known Keychain item identifiers used by Lumina AI Camera.
public enum LuminaSecretKey: Sendable {
    public static let deepSeekAPIKey = "com.lumina.camera.deepseek.apiKey"
}

/// Errors surfaced by `KeychainStore`.
public enum KeychainStoreError: Error, Equatable, LocalizedError, Sendable {
    case encodingFailed
    case decodingFailed
    case unexpectedStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "Failed to encode secret string as UTF-8 data."
        case .decodingFailed:
            return "Failed to decode Keychain data as UTF-8 string."
        case .unexpectedStatus(let status):
            return "Keychain operation failed with OSStatus \(status)."
        }
    }
}

/// Abstract secret storage interface allowing production Security Keychain and deterministic in-memory unit tests.
public protocol SecretStoreProtocol: Sendable {
    func save(_ value: String, forKey key: String) throws
    func read(forKey key: String) throws -> String?
    func delete(forKey key: String) throws
}

public extension SecretStoreProtocol {
    func saveDeepSeekAPIKey(_ apiKey: String) throws {
        try save(apiKey, forKey: LuminaSecretKey.deepSeekAPIKey)
    }

    func readDeepSeekAPIKey() throws -> String? {
        try read(forKey: LuminaSecretKey.deepSeekAPIKey)
    }

    func deleteDeepSeekAPIKey() throws {
        try delete(forKey: LuminaSecretKey.deepSeekAPIKey)
    }
}

// MARK: - Production Keychain Store (iOS & macOS)

/// Production Keychain wrapper backed by Apple's `Security` framework (`kSecClassGenericPassword`).
/// Compatible with both macOS 14+ and iOS 18+ without requiring UIKit or AppKit.
public final class KeychainStore: SecretStoreProtocol, Sendable {
    public let service: String
    public let accessGroup: String?

    public init(service: String = "com.lumina.camera", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func save(_ value: String, forKey key: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw KeychainStoreError.encodingFailed
        }

        let query = baseQuery(forKey: key)
        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainStoreError.unexpectedStatus(addStatus)
            }
            return
        }

        throw KeychainStoreError.unexpectedStatus(updateStatus)
    }

    public func read(forKey key: String) throws -> String? {
        var query = baseQuery(forKey: key)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainStoreError.unexpectedStatus(status)
        }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainStoreError.decodingFailed
        }
        return value
    }

    public func delete(forKey key: String) throws {
        let query = baseQuery(forKey: key)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainStoreError.unexpectedStatus(status)
        }
    }

    private func baseQuery(forKey key: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

// MARK: - In-Memory Fallback Store (Unit Tests & Previews)

/// Thread-safe in-memory `SecretStoreProtocol` implementation using `NSLock` (Swift 5.10 Sendable-clean).
public final class InMemorySecretStore: SecretStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String]

    public init(initialValues: [String: String] = [:]) {
        self.storage = initialValues
    }

    public func save(_ value: String, forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = value
    }

    public func read(forKey key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    public func delete(forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }

    public var allKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(storage.keys).sorted()
    }
}
