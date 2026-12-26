import CryptoKit
import Foundation
import Security

// MARK: - Public Metadata Model

/// Public metadata for the device's dedicated app-managed Ed25519 SSH keypair.
public struct ManagedSSHKeyInfo: Codable, Equatable, Sendable {
    public let algorithm: String
    public let comment: String
    public let publicKeyAuthorizedLine: String
    public let fingerprintSHA256: String
    public let createdAt: Date

    public init(
        algorithm: String = "Ed25519",
        comment: String,
        publicKeyAuthorizedLine: String,
        fingerprintSHA256: String,
        createdAt: Date = Date()
    ) {
        self.algorithm = algorithm
        self.comment = comment
        self.publicKeyAuthorizedLine = publicKeyAuthorizedLine
        self.fingerprintSHA256 = fingerprintSHA256
        self.createdAt = createdAt
    }

    /// One-line POSIX shell command users can paste onto a Linux server to authorize this device key.
    public var installCommand: String {
        let escaped = publicKeyAuthorizedLine.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '\(escaped)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
    }
}

// MARK: - Pure CryptoKit OpenSSH Ed25519 Wire Encoder

/// RFC / OpenSSH `openssh-key-v1` wire-format encoder for Curve25519 (Ed25519) keys.
/// Runs 100% in-process using Apple `CryptoKit` with zero external `ssh-keygen` dependency,
/// enabling identical key generation on both macOS and iOS.
public enum OpenSSHEd25519Encoder {
    private static let keyType = "ssh-ed25519"
    private static let authMagic = Data("openssh-key-v1\0".utf8)

    /// Encodes the binary OpenSSH public key blob: `string("ssh-ed25519") || string(pubkey32)`.
    public static func encodePublicKeyBlob(publicKeyRaw: Data) -> Data {
        var blob = Data()
        blob.reserveCapacity(4 + keyType.utf8.count + 4 + publicKeyRaw.count)
        appendSSHString(keyType, to: &blob)
        appendSSHBytes(publicKeyRaw, to: &blob)
        return blob
    }

    /// Encodes an OpenSSH `authorized_keys` line: `ssh-ed25519 <base64> <comment>`.
    public static func encodeAuthorizedKeyLine(publicKeyRaw: Data, comment: String) -> String {
        let blob = encodePublicKeyBlob(publicKeyRaw: publicKeyRaw)
        let sanitized = comment
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        if sanitized.isEmpty {
            return "\(keyType) \(blob.base64EncodedString())"
        }
        return "\(keyType) \(blob.base64EncodedString()) \(sanitized)"
    }

    /// Computes OpenSSH standard unpadded Base64 SHA-256 fingerprint (`SHA256:...`).
    public static func fingerprintSHA256(publicKeyRaw: Data) -> String {
        let blob = encodePublicKeyBlob(publicKeyRaw: publicKeyRaw)
        let digest = Data(SHA256.hash(data: blob))
        let unpadded = digest.base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:\(unpadded)"
    }

    /// Encodes an unencrypted OpenSSH private key PEM (`-----BEGIN OPENSSH PRIVATE KEY-----`).
    /// Compatible with `/usr/bin/ssh`, `ssh-keygen`, `swift-nio-ssh`, and `Citadel`.
    public static func encodeOpenSSHPrivateKeyPEM(
        privateSeed32: Data,
        publicKeyRaw: Data,
        comment: String,
        checkInt: UInt32? = nil
    ) -> String {
        let pubBlob = encodePublicKeyBlob(publicKeyRaw: publicKeyRaw)
        let check = checkInt ?? UInt32.random(in: 1...UInt32.max)

        var privateSection = Data()
        privateSection.reserveCapacity(160)
        appendUInt32BE(check, to: &privateSection)
        appendUInt32BE(check, to: &privateSection)
        appendSSHString(keyType, to: &privateSection)
        appendSSHBytes(publicKeyRaw, to: &privateSection)

        // OpenSSH stores Ed25519 private key as 64 bytes: seed32 || pub32
        var combinedSecret = Data()
        combinedSecret.reserveCapacity(64)
        combinedSecret.append(privateSeed32)
        combinedSecret.append(publicKeyRaw)
        appendSSHBytes(combinedSecret, to: &privateSection)

        let cleanComment = comment
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        appendSSHString(cleanComment, to: &privateSection)

        // Deterministic padding 1, 2, 3, ... to 8-byte cipher("none") block boundary
        let blockSize = 8
        let remainder = privateSection.count % blockSize
        if remainder != 0 {
            let padCount = blockSize - remainder
            for padByte in 1...padCount {
                privateSection.append(UInt8(padByte))
            }
        }

        var payload = Data()
        payload.reserveCapacity(256)
        payload.append(authMagic)
        appendSSHString("none", to: &payload)  // ciphername
        appendSSHString("none", to: &payload)  // kdfname
        appendSSHBytes(Data(), to: &payload)   // kdfoptions
        appendUInt32BE(1, to: &payload)        // number of keys
        appendSSHBytes(pubBlob, to: &payload)
        appendSSHBytes(privateSection, to: &payload)

        let base64 = payload.base64EncodedString()
        var lines: [String] = ["-----BEGIN OPENSSH PRIVATE KEY-----"]
        var idx = base64.startIndex
        while idx < base64.endIndex {
            let next = base64.index(idx, offsetBy: 70, limitedBy: base64.endIndex) ?? base64.endIndex
            lines.append(String(base64[idx..<next]))
            idx = next
        }
        lines.append("-----END OPENSSH PRIVATE KEY-----")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendSSHBytes(_ bytes: Data, to data: inout Data) {
        appendUInt32BE(UInt32(bytes.count), to: &data)
        data.append(bytes)
    }

    private static func appendSSHString(_ string: String, to data: inout Data) {
        appendSSHBytes(Data(string.utf8), to: &data)
    }
}

// MARK: - Protocol & Errors

public enum ManagedSSHKeyError: LocalizedError, Equatable, Sendable {
    case keyNotGenerated
    case corruptedKeyMaterial
    case keychainFailure(OSStatus)
    case fileWriteFailure(String)

    public var errorDescription: String? {
        switch self {
        case .keyNotGenerated:
            return "尚未生成本机专属 SSH 密钥，请先在设置中生成"
        case .corruptedKeyMaterial:
            return "钥匙串中的专属密钥数据无效，请尝试重新生成"
        case .keychainFailure(let status):
            return "钥匙串读写专属密钥失败（错误码 \(status)）"
        case .fileWriteFailure(let detail):
            return "准备专属私钥文件失败：\(detail)"
        }
    }
}

/// Manages the single device-dedicated Ed25519 SSH keypair stored in Keychain.
public protocol ManagedSSHKeyManaging: Sendable {
    func loadKeyInfo() throws -> ManagedSSHKeyInfo?
    func ensureKeyExists(comment: String?) throws -> ManagedSSHKeyInfo
    func regenerateKey(comment: String?) throws -> ManagedSSHKeyInfo
    func deleteKey() throws
    func loadRawPrivateKeySeed() throws -> Data?
    func loadOpenSSHPrivateKeyPEM() throws -> String?
    #if os(macOS)
    /// Materializes the OpenSSH private key PEM with `0600` permissions for `/usr/bin/ssh -i`.
    func materializePrivateKeyFile() throws -> String
    #endif
}

// MARK: - Production Keychain-Backed Implementation (macOS & iOS)

public final class ManagedSSHKeyService: ManagedSSHKeyManaging, @unchecked Sendable {
    public static let defaultServiceName = "com.servermonitor.managed-ssh-key"
    public static let defaultAccountName = "device-ed25519-v1"

    private struct StoredPayload: Codable {
        let seedBase64: String
        let comment: String
        let createdAt: Date
    }

    private let serviceName: String
    private let accountName: String
    private let keyDirectoryURL: URL?
    private let vault: AppEncryptedVault
    private let lock = NSLock()
    private static let vaultFilename = "managed_ed25519.enc"

    public init(
        serviceName: String = ManagedSSHKeyService.defaultServiceName,
        accountName: String = ManagedSSHKeyService.defaultAccountName,
        keyDirectoryURL: URL? = nil,
        vaultDirectoryURL: URL? = nil
    ) {
        self.serviceName = serviceName
        self.accountName = accountName
        self.keyDirectoryURL = keyDirectoryURL
        self.vault = AppEncryptedVault(directoryURL: vaultDirectoryURL)
    }

    public static func defaultDeviceComment() -> String {
        #if os(macOS)
        let raw = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #else
        let raw = ProcessInfo.processInfo.hostName
        #endif
        let cleaned = raw
            .replacingOccurrences(of: ".local", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        if cleaned.isEmpty {
            #if os(macOS)
            return "servermonitor@Mac"
            #else
            return "servermonitor@iPhone"
            #endif
        }
        return "servermonitor@\(cleaned)"
    }

    public func loadKeyInfo() throws -> ManagedSSHKeyInfo? {
        try lock.withLock {
            guard let payload = try loadStoredPayload() else { return nil }
            let (_, info) = try decodeKeyMaterial(from: payload)
            return info
        }
    }

    public func ensureKeyExists(comment: String? = nil) throws -> ManagedSSHKeyInfo {
        try lock.withLock {
            if let existing = try loadStoredPayload() {
                let (_, info) = try decodeKeyMaterial(from: existing)
                return info
            }
            return try createAndStoreKey(comment: comment)
        }
    }

    public func regenerateKey(comment: String? = nil) throws -> ManagedSSHKeyInfo {
        try lock.withLock {
            let info = try createAndStoreKey(comment: comment)
            #if os(macOS)
            // Keep materialized PEM file immediately synchronized if it already exists on disk
            let fileURL = resolvedPrivateKeyFileURL()
            if FileManager.default.fileExists(atPath: fileURL.path) {
                _ = try? writeMaterializedKeyFileLocked()
            }
            #endif
            return info
        }
    }

    public func deleteKey() throws {
        try lock.withLock {
            #if os(macOS)
            try vault.removeEntry(named: Self.vaultFilename)
            let fileURL = resolvedPrivateKeyFileURL()
            try? FileManager.default.removeItem(at: fileURL)
            #else
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: accountName
            ]
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw ManagedSSHKeyError.keychainFailure(status)
            }
            #endif
        }
    }

    public func loadRawPrivateKeySeed() throws -> Data? {
        try lock.withLock {
            guard let payload = try loadStoredPayload() else { return nil }
            let (privateKey, _) = try decodeKeyMaterial(from: payload)
            return privateKey.rawRepresentation
        }
    }

    public func loadOpenSSHPrivateKeyPEM() throws -> String? {
        try lock.withLock {
            guard let payload = try loadStoredPayload() else { return nil }
            let (privateKey, info) = try decodeKeyMaterial(from: payload)
            return OpenSSHEd25519Encoder.encodeOpenSSHPrivateKeyPEM(
                privateSeed32: privateKey.rawRepresentation,
                publicKeyRaw: privateKey.publicKey.rawRepresentation,
                comment: info.comment
            )
        }
    }

    #if os(macOS)
    public func materializePrivateKeyFile() throws -> String {
        try lock.withLock {
            try writeMaterializedKeyFileLocked()
        }
    }

    private func resolvedPrivateKeyFileURL() -> URL {
        let baseDir: URL = if let custom = keyDirectoryURL {
            custom
        } else {
            (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true))
                .appendingPathComponent("ServerMonitor/keys", isDirectory: true)
        }
        return baseDir.appendingPathComponent("device_id_ed25519", isDirectory: false)
    }

    @discardableResult
    private func writeMaterializedKeyFileLocked() throws -> String {
        guard let payload = try loadStoredPayload() else {
            throw ManagedSSHKeyError.keyNotGenerated
        }
        let (privateKey, info) = try decodeKeyMaterial(from: payload)
        let pem = OpenSSHEd25519Encoder.encodeOpenSSHPrivateKeyPEM(
            privateSeed32: privateKey.rawRepresentation,
            publicKeyRaw: privateKey.publicKey.rawRepresentation,
            comment: info.comment
        )
        let fileURL = resolvedPrivateKeyFileURL()
        let dirURL = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let data = Data(pem.utf8)
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return fileURL.path
        } catch {
            throw ManagedSSHKeyError.fileWriteFailure(error.localizedDescription)
        }
    }
    #endif

    // MARK: - Private Helpers

    private func createAndStoreKey(comment: String?) throws -> ManagedSSHKeyInfo {
        let privateKey = Curve25519.Signing.PrivateKey()
        let resolvedComment = (comment?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? comment!.trimmingCharacters(in: .whitespacesAndNewlines)
            : Self.defaultDeviceComment()
        let now = Date()

        let payload = StoredPayload(
            seedBase64: privateKey.rawRepresentation.base64EncodedString(),
            comment: resolvedComment,
            createdAt: now
        )
        let encoded = try JSONEncoder().encode(payload)
        try saveKeychainData(encoded)

        let pubRaw = privateKey.publicKey.rawRepresentation
        return ManagedSSHKeyInfo(
            algorithm: "Ed25519",
            comment: resolvedComment,
            publicKeyAuthorizedLine: OpenSSHEd25519Encoder.encodeAuthorizedKeyLine(publicKeyRaw: pubRaw, comment: resolvedComment),
            fingerprintSHA256: OpenSSHEd25519Encoder.fingerprintSHA256(publicKeyRaw: pubRaw),
            createdAt: now
        )
    }

    private func decodeKeyMaterial(from payload: StoredPayload) throws -> (Curve25519.Signing.PrivateKey, ManagedSSHKeyInfo) {
        guard let seed = Data(base64Encoded: payload.seedBase64), seed.count == 32 else {
            throw ManagedSSHKeyError.corruptedKeyMaterial
        }
        let privateKey: Curve25519.Signing.PrivateKey
        do {
            privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        } catch {
            throw ManagedSSHKeyError.corruptedKeyMaterial
        }
        let pubRaw = privateKey.publicKey.rawRepresentation
        let info = ManagedSSHKeyInfo(
            algorithm: "Ed25519",
            comment: payload.comment,
            publicKeyAuthorizedLine: OpenSSHEd25519Encoder.encodeAuthorizedKeyLine(publicKeyRaw: pubRaw, comment: payload.comment),
            fingerprintSHA256: OpenSSHEd25519Encoder.fingerprintSHA256(publicKeyRaw: pubRaw),
            createdAt: payload.createdAt
        )
        return (privateKey, info)
    }

    private func saveKeychainData(_ data: Data) throws {
        #if os(macOS)
        try vault.writeEncrypted(data, named: Self.vaultFilename)
        #else
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data
        ]
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess { return }
        if addStatus == errSecDuplicateItem {
            let matchQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: accountName
            ]
            let updateAttrs: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
            ]
            let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttrs as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw ManagedSSHKeyError.keychainFailure(updateStatus)
            }
            return
        }
        throw ManagedSSHKeyError.keychainFailure(addStatus)
        #endif
    }

    private func loadStoredPayload() throws -> StoredPayload? {
        #if os(macOS)
        guard let data = try vault.readDecrypted(named: Self.vaultFilename) else {
            return nil
        }
        guard let payload = try? JSONDecoder().decode(StoredPayload.self, from: data) else {
            throw ManagedSSHKeyError.corruptedKeyMaterial
        }
        return payload
        #else
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw ManagedSSHKeyError.keychainFailure(status)
        }
        guard let data = result as? Data,
              let payload = try? JSONDecoder().decode(StoredPayload.self, from: data) else {
            throw ManagedSSHKeyError.corruptedKeyMaterial
        }
        return payload
        #endif
    }
}

// MARK: - In-Memory Stub for Unit Tests & Previews

public final class StubManagedSSHKeyManager: ManagedSSHKeyManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var privateKey: Curve25519.Signing.PrivateKey?
    private var comment: String = "servermonitor@Test"
    private var createdAt: Date = Date()
    private let materializedPath: String

    public init(prepopulated: Bool = false, materializedPath: String = "/tmp/stub_managed_id_ed25519") {
        self.materializedPath = materializedPath
        if prepopulated {
            self.privateKey = Curve25519.Signing.PrivateKey()
        }
    }

    public func loadKeyInfo() throws -> ManagedSSHKeyInfo? {
        lock.withLock {
            guard let key = privateKey else { return nil }
            let pub = key.publicKey.rawRepresentation
            return ManagedSSHKeyInfo(
                algorithm: "Ed25519",
                comment: comment,
                publicKeyAuthorizedLine: OpenSSHEd25519Encoder.encodeAuthorizedKeyLine(publicKeyRaw: pub, comment: comment),
                fingerprintSHA256: OpenSSHEd25519Encoder.fingerprintSHA256(publicKeyRaw: pub),
                createdAt: createdAt
            )
        }
    }

    public func ensureKeyExists(comment: String? = nil) throws -> ManagedSSHKeyInfo {
        try lock.withLock {
            if privateKey == nil {
                privateKey = Curve25519.Signing.PrivateKey()
                if let comment, !comment.isEmpty { self.comment = comment }
                createdAt = Date()
            }
            guard let key = privateKey else { throw ManagedSSHKeyError.keyNotGenerated }
            let pub = key.publicKey.rawRepresentation
            return ManagedSSHKeyInfo(
                algorithm: "Ed25519",
                comment: self.comment,
                publicKeyAuthorizedLine: OpenSSHEd25519Encoder.encodeAuthorizedKeyLine(publicKeyRaw: pub, comment: self.comment),
                fingerprintSHA256: OpenSSHEd25519Encoder.fingerprintSHA256(publicKeyRaw: pub),
                createdAt: createdAt
            )
        }
    }

    public func regenerateKey(comment: String? = nil) throws -> ManagedSSHKeyInfo {
        lock.withLock {
            privateKey = Curve25519.Signing.PrivateKey()
            if let comment, !comment.isEmpty { self.comment = comment }
            createdAt = Date()
            let pub = privateKey!.publicKey.rawRepresentation
            return ManagedSSHKeyInfo(
                algorithm: "Ed25519",
                comment: self.comment,
                publicKeyAuthorizedLine: OpenSSHEd25519Encoder.encodeAuthorizedKeyLine(publicKeyRaw: pub, comment: self.comment),
                fingerprintSHA256: OpenSSHEd25519Encoder.fingerprintSHA256(publicKeyRaw: pub),
                createdAt: createdAt
            )
        }
    }

    public func deleteKey() throws {
        lock.withLock {
            privateKey = nil
        }
    }

    public func loadRawPrivateKeySeed() throws -> Data? {
        lock.withLock { privateKey?.rawRepresentation }
    }

    public func loadOpenSSHPrivateKeyPEM() throws -> String? {
        lock.withLock {
            guard let key = privateKey else { return nil }
            return OpenSSHEd25519Encoder.encodeOpenSSHPrivateKeyPEM(
                privateSeed32: key.rawRepresentation,
                publicKeyRaw: key.publicKey.rawRepresentation,
                comment: comment
            )
        }
    }

    #if os(macOS)
    public func materializePrivateKeyFile() throws -> String {
        try lock.withLock {
            guard privateKey != nil else { throw ManagedSSHKeyError.keyNotGenerated }
            return materializedPath
        }
    }
    #endif
}
