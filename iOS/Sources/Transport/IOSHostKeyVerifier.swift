import CryptoKit
import Foundation
import ServerMonitorCore

/// A persisted trusted SSH host key entry stored in the app's private `known_hosts.json`.
public struct TrustedHostKeyRecord: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { "\(host):\(port)" }
    public let host: String
    public let port: Int
    public let keyType: String
    public let fingerprintSHA256: String
    public let publicKeyLine: String
    public let trustedAt: Date

    public init(
        host: String,
        port: Int,
        keyType: String,
        fingerprintSHA256: String,
        publicKeyLine: String,
        trustedAt: Date = Date()
    ) {
        self.host = host
        self.port = port
        self.keyType = keyType
        self.fingerprintSHA256 = fingerprintSHA256
        self.publicKeyLine = publicKeyLine
        self.trustedAt = trustedAt
    }

    public var displayEndpoint: String {
        port == 22 ? host : "\(host):\(port)"
    }
}

/// iOS TOFU (`Trust On First Use`) host-key verifier backed by an atomic JSON store in Application Support.
public final class IOSHostKeyVerifier: HostKeyVerifying, @unchecked Sendable {
    private let storageURL: URL
    private let lock = NSLock()
    private var recordsByEndpoint: [String: TrustedHostKeyRecord] = [:]

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.storageURL = appSupport
                .appendingPathComponent("ServerMonitor", isDirectory: true)
                .appendingPathComponent("known_hosts.json")
        }
        self.recordsByEndpoint = Self.loadFromDisk(url: self.storageURL)
    }

    // MARK: - HostKeyVerifying

    /// Checks whether any trusted host key exists for `host:port`.
    /// During an active `swift-nio-ssh` handshake, use `evaluatePresentedKey(...)` with the actual server key.
    public func verifyHost(host: String, port: Int, serverId: UUID) async throws -> HostKeyVerificationResult {
        let key = endpointKey(host: host, port: port)
        return lock.withLock {
            recordsByEndpoint[key] != nil ? .trusted : .failed("尚未完成主机指纹握手校验")
        }
    }

    /// Persists a user-approved host key challenge into `known_hosts.json`.
    public func trustHostKey(_ challenge: HostKeyChallenge) async throws {
        let key = endpointKey(host: challenge.host, port: challenge.port)
        let record = TrustedHostKeyRecord(
            host: challenge.host,
            port: challenge.port,
            keyType: challenge.keyType,
            fingerprintSHA256: challenge.fingerprintSHA256,
            publicKeyLine: challenge.publicKeyLine,
            trustedAt: Date()
        )
        try lock.withLock {
            recordsByEndpoint[key] = record
            try saveToDiskLocked()
        }
    }

    // MARK: - Handshake & Management APIs

    /// Verifies the server's presented OpenSSH public key line (`"<keyType> <base64>"`) against local `known_hosts`.
    public func evaluatePresentedKey(
        host: String,
        port: Int,
        serverId: UUID,
        keyType: String,
        publicKeyLine: String,
        fingerprintSHA256: String
    ) -> HostKeyVerificationResult {
        let key = endpointKey(host: host, port: port)
        let challenge = HostKeyChallenge(
            serverId: serverId,
            host: host,
            port: port,
            keyType: keyType,
            fingerprintSHA256: fingerprintSHA256,
            publicKeyLine: publicKeyLine
        )

        return lock.withLock {
            guard let existing = recordsByEndpoint[key] else {
                return .untrusted(challenge)
            }
            if existing.fingerprintSHA256 == fingerprintSHA256 && existing.keyType == keyType {
                return .trusted
            }
            return .mismatch(expectedFingerprint: existing.fingerprintSHA256, actual: challenge)
        }
    }

    /// Evaluates the server's presented key and automatically trusts & persists unknown hosts on first connection.
    public func evaluateOrAutoTrustPresentedKey(
        host: String,
        port: Int,
        serverId: UUID,
        keyType: String,
        publicKeyLine: String,
        fingerprintSHA256: String
    ) -> HostKeyVerificationResult {
        let key = endpointKey(host: host, port: port)
        let challenge = HostKeyChallenge(
            serverId: serverId,
            host: host,
            port: port,
            keyType: keyType,
            fingerprintSHA256: fingerprintSHA256,
            publicKeyLine: publicKeyLine
        )

        return lock.withLock {
            if let existing = recordsByEndpoint[key] {
                if existing.fingerprintSHA256 == fingerprintSHA256 && existing.keyType == keyType {
                    return .trusted
                }
                return .mismatch(expectedFingerprint: existing.fingerprintSHA256, actual: challenge)
            }

            let record = TrustedHostKeyRecord(
                host: host,
                port: port,
                keyType: keyType,
                fingerprintSHA256: fingerprintSHA256,
                publicKeyLine: publicKeyLine,
                trustedAt: Date()
            )
            recordsByEndpoint[key] = record
            do {
                try saveToDiskLocked()
                return .trusted
            } catch {
                recordsByEndpoint.removeValue(forKey: key)
                return .failed("自动保存主机指纹失败：\(error.localizedDescription)")
            }
        }
    }

    /// Returns all currently trusted host records sorted by endpoint.
    public func listTrustedHosts() -> [TrustedHostKeyRecord] {
        lock.withLock {
            recordsByEndpoint.values.sorted { lhs, rhs in
                if lhs.host != rhs.host {
                    return lhs.host.localizedStandardCompare(rhs.host) == .orderedAscending
                }
                return lhs.port < rhs.port
            }
        }
    }

    /// Removes a trusted host record so the user can re-verify (e.g., after an OS reinstall).
    public func revokeHost(host: String, port: Int) throws {
        let key = endpointKey(host: host, port: port)
        try lock.withLock {
            recordsByEndpoint.removeValue(forKey: key)
            try saveToDiskLocked()
        }
    }

    /// Computes standard OpenSSH SHA-256 fingerprint (`SHA256:...`) from raw OpenSSH key blob bytes.
    public static func sha256Fingerprint(fromOpenSSHPublicKeyBlob blob: Data) -> String {
        let digest = Data(SHA256.hash(data: blob))
        let unpadded = digest.base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:\(unpadded)"
    }

    /// Parses an OpenSSH authorized-key line (`"<type> <base64> [comment]"`) into `(keyType, fingerprintSHA256)`.
    public static func parseOpenSSHPublicKeyString(_ openSSHString: String) -> (keyType: String, fingerprint: String) {
        let parts = openSSHString.split(separator: " ", omittingEmptySubsequences: true)
        let keyType = parts.first.map(String.init) ?? "unknown"
        if parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) {
            return (keyType, sha256Fingerprint(fromOpenSSHPublicKeyBlob: blob))
        }
        let fallbackDigest = Data(SHA256.hash(data: Data(openSSHString.utf8)))
        let unpadded = fallbackDigest.base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return (keyType, "SHA256:\(unpadded)")
    }

    // MARK: - Disk Persistence

    private func endpointKey(host: String, port: Int) -> String {
        "\(host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()):\(port)"
    }

    private static func loadFromDisk(url: URL) -> [String: TrustedHostKeyRecord] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let records = try? decoder.decode([TrustedHostKeyRecord].self, from: data) else {
            return [:]
        }
        var map: [String: TrustedHostKeyRecord] = [:]
        for record in records {
            let key = "\(record.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()):\(record.port)"
            map[key] = record
        }
        return map
    }

    private func saveToDiskLocked() throws {
        let directory = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let records = Array(recordsByEndpoint.values).sorted { $0.id < $1.id }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        try data.write(to: storageURL, options: [.atomic])
    }
}
