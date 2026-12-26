import Foundation
import Security

/// Errors raised when interacting with secret storage for SSH passwords.
public enum KeychainServiceError: LocalizedError, Equatable, Sendable {
    case encodingFailed
    case decodingFailed
    case unexpectedStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "密码编码失败"
        case .decodingFailed:
            return "安全区中的密码数据无效"
        case .unexpectedStatus(let status):
            #if os(macOS)
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "钥匙串操作失败（\(status)：\(message)）"
            }
            #endif
            return "钥匙串操作失败（错误码 \(status)）"
        }
    }
}

/// Stores and retrieves per-server SSH passwords securely.
///
/// - **macOS**: Uses `AppEncryptedVault` (AES-256-GCM, `0700`/`0600` app-private vault) so ad-hoc signed
///   open-source builds NEVER trigger repeated macOS Login Keychain password popups after updates or rebuilds.
/// - **iOS**: Uses the native sandboxed Data Protection Keychain (`Security.framework`), which is
///   hardware-encrypted by Secure Enclave and never prompts the user.
public struct KeychainService: KeychainStoring, Sendable {
    public static let defaultServiceName = "com.servermonitor.ssh-password"
    private static let vaultFilename = "ssh_passwords.enc"

    public let serviceName: String
    private let vault: AppEncryptedVault

    public init(
        serviceName: String = KeychainService.defaultServiceName,
        vaultDirectoryURL: URL? = nil
    ) {
        self.serviceName = serviceName
        self.vault = AppEncryptedVault(directoryURL: vaultDirectoryURL)
    }

    public func savePassword(_ password: String, for serverId: UUID) throws {
        #if os(macOS)
        var map = try loadVaultMap()
        map[serverId.uuidString] = password
        try saveVaultMap(map)
        #else
        guard let secretData = password.data(using: .utf8) else {
            throw KeychainServiceError.encodingFailed
        }

        let account = serverId.uuidString
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: secretData
        ]

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let matchQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: account
            ]
            let updateAttributes: [String: Any] = [
                kSecValueData as String: secretData,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
            ]
            let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw KeychainServiceError.unexpectedStatus(updateStatus)
            }
            return
        }

        throw KeychainServiceError.unexpectedStatus(addStatus)
        #endif
    }

    public func loadPassword(for serverId: UUID) throws -> String? {
        #if os(macOS)
        let map = try loadVaultMap()
        return map[serverId.uuidString]
        #else
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: serverId.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess else {
            throw KeychainServiceError.unexpectedStatus(status)
        }

        guard let data = result as? Data,
              let password = String(data: data, encoding: .utf8) else {
            throw KeychainServiceError.decodingFailed
        }

        return password
        #endif
    }

    public func deletePassword(for serverId: UUID) throws {
        #if os(macOS)
        var map = try loadVaultMap()
        if map.removeValue(forKey: serverId.uuidString) != nil {
            if map.isEmpty {
                try vault.removeEntry(named: Self.vaultFilename)
            } else {
                try saveVaultMap(map)
            }
        }
        #else
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: serverId.uuidString
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainServiceError.unexpectedStatus(status)
        }
        #endif
    }

    #if os(macOS)
    private func loadVaultMap() throws -> [String: String] {
        guard let data = try vault.readDecrypted(named: Self.vaultFilename) else {
            return [:]
        }
        guard let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            throw KeychainServiceError.decodingFailed
        }
        return decoded
    }

    private func saveVaultMap(_ map: [String: String]) throws {
        let data = try JSONEncoder().encode(map)
        try vault.writeEncrypted(data, named: Self.vaultFilename)
    }
    #endif
}
