import Foundation
import Security

/// Errors raised when interacting with macOS Keychain for SSH password storage.
enum KeychainServiceError: LocalizedError, Equatable, Sendable {
    case encodingFailed
    case decodingFailed
    case unexpectedStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "密码编码失败"
        case .decodingFailed:
            return "钥匙串中的密码数据无效"
        case .unexpectedStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "钥匙串操作失败（\(status)：\(message)）"
            }
            return "钥匙串操作失败（错误码 \(status)）"
        }
    }
}

/// Stores and retrieves per-server SSH passwords in macOS Keychain (`Security.framework`).
/// Never writes passwords to disk or logs.
struct KeychainService: KeychainStoring, Sendable {
    static let defaultServiceName = "com.servermonitor.ssh-password"

    let serviceName: String

    init(serviceName: String = KeychainService.defaultServiceName) {
        self.serviceName = serviceName
    }

    func savePassword(_ password: String, for serverId: UUID) throws {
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
    }

    func loadPassword(for serverId: UUID) throws -> String? {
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
    }

    func deletePassword(for serverId: UUID) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: serverId.uuidString
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainServiceError.unexpectedStatus(status)
        }
    }
}
