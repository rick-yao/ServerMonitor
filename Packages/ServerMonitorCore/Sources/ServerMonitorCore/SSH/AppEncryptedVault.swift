import CryptoKit
import Foundation

/// App-private AES-256-GCM encrypted vault stored in `~/Library/Application Support/ServerMonitor/vault/`
/// with strict `0700` directory and `0600` file permissions.
///
/// Used on macOS so ad-hoc signed / open-source builds never trigger repeated macOS Login Keychain
/// password prompts every time the binary hash changes across updates or local rebuilds, while
/// ensuring zero plaintext secrets ever touch disk.
public final class AppEncryptedVault: @unchecked Sendable {
    public enum VaultError: LocalizedError, Equatable, Sendable {
        case directoryCreationFailed(String)
        case readFailed(String)
        case writeFailed(String)
        case decryptionFailed

        public var errorDescription: String? {
            switch self {
            case .directoryCreationFailed(let detail):
                return "创建应用安全区目录失败：\(detail)"
            case .readFailed(let detail):
                return "读取应用安全区失败：\(detail)"
            case .writeFailed(let detail):
                return "写入应用安全区失败：\(detail)"
            case .decryptionFailed:
                return "应用安全区数据解密失败"
            }
        }
    }

    public let directoryURL: URL
    private let lock = NSLock()

    public static var defaultDirectoryURL: URL {
        let base: URL
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            base = appSupport
        } else {
            #if os(macOS)
            base = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            #else
            base = FileManager.default.temporaryDirectory
            #endif
        }
        return base.appendingPathComponent("ServerMonitor/vault", isDirectory: true)
    }

    public init(directoryURL: URL? = nil) {
        self.directoryURL = directoryURL ?? Self.defaultDirectoryURL
    }

    /// Encrypts `plaintext` with AES-256-GCM and writes it atomically with `0600` permissions.
    public func writeEncrypted(_ plaintext: Data, named filename: String) throws {
        try lock.withLock {
            try ensureVaultDirectoryLocked()
            let key = try loadOrCreateMasterKeyLocked()
            let sealed = try AES.GCM.seal(plaintext, using: key)
            guard let combined = sealed.combined else {
                throw VaultError.writeFailed("AES-GCM 封装失败")
            }
            let fileURL = directoryURL.appendingPathComponent(filename, isDirectory: false)
            do {
                try combined.write(to: fileURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            } catch {
                throw VaultError.writeFailed(error.localizedDescription)
            }
        }
    }

    /// Reads and decrypts `filename` from the vault, returning `nil` if the file does not exist.
    public func readDecrypted(named filename: String) throws -> Data? {
        try lock.withLock {
            let fileURL = directoryURL.appendingPathComponent(filename, isDirectory: false)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return nil
            }
            let key = try loadOrCreateMasterKeyLocked()
            let combined: Data
            do {
                combined = try Data(contentsOf: fileURL)
            } catch {
                throw VaultError.readFailed(error.localizedDescription)
            }
            guard !combined.isEmpty else { return nil }
            do {
                let box = try AES.GCM.SealedBox(combined: combined)
                return try AES.GCM.open(box, using: key)
            } catch {
                throw VaultError.decryptionFailed
            }
        }
    }

    /// Deletes an encrypted entry from the vault if present.
    public func removeEntry(named filename: String) throws {
        try lock.withLock {
            let fileURL = directoryURL.appendingPathComponent(filename, isDirectory: false)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch {
                throw VaultError.writeFailed(error.localizedDescription)
            }
        }
    }

    // MARK: - Master Key & Directory Permissions

    private func ensureVaultDirectoryLocked() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            do {
                try fm.createDirectory(
                    at: directoryURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw VaultError.directoryCreationFailed(error.localizedDescription)
            }
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        }
    }

    private func loadOrCreateMasterKeyLocked() throws -> SymmetricKey {
        let keyURL = directoryURL.appendingPathComponent(".vault_master.key", isDirectory: false)
        let fm = FileManager.default
        if fm.fileExists(atPath: keyURL.path) {
            do {
                let raw = try Data(contentsOf: keyURL)
                if raw.count == 32 {
                    return SymmetricKey(data: raw)
                }
            } catch {
                throw VaultError.readFailed(error.localizedDescription)
            }
        }

        let newKey = SymmetricKey(size: .bits256)
        let rawBytes = newKey.withUnsafeBytes { Data($0) }
        do {
            try rawBytes.write(to: keyURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        } catch {
            throw VaultError.writeFailed(error.localizedDescription)
        }
        return newKey
    }
}
