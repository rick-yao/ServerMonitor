import CryptoKit
import Foundation
import NIOCore
import NIOSSH
import ServerMonitorCore

/// Structured errors emitted during SSH connection, host key verification, or authentication.
enum NIOSSHTransportError: LocalizedError, Sendable {
    case hostKeyUntrusted(HostKeyChallenge)
    case hostKeyMismatch(expectedFingerprint: String, actual: HostKeyChallenge)
    case missingManagedKey
    case missingPassword
    case unsupportedAuthMethod(String)
    case authenticationFailed(String)
    case execRequestFailed(String)

    var errorDescription: String? {
        switch self {
        case .hostKeyUntrusted(let challenge):
            return "首次连接未知主机 \(challenge.host):\(challenge.port)"
        case .hostKeyMismatch(let expected, let actual):
            return "主机密钥已变更（\(actual.host):\(actual.port)）。预期指纹 \(expected)，实际收到 \(actual.fingerprintSHA256)。为防止中间人攻击，已拒绝连接；如服务器已重装系统，请前往「设置 → 已信任主机」移除旧记录后重连。"
        case .missingManagedKey:
            return "尚未生成本机专属 Ed25519 密钥，请先在「SSH 密钥」标签页生成并安装公钥到服务器。"
        case .missingPassword:
            return "未在钥匙串中找到该服务器的 SSH 密码，请编辑服务器重新填写密码。"
        case .unsupportedAuthMethod(let label):
            return "iOS 端暂不支持「\(label)」认证方式，请编辑服务器改为「本机专属密钥」或「密码」。"
        case .authenticationFailed(let detail):
            return detail
        case .execRequestFailed(let detail):
            return detail
        }
    }

    var isFatal: Bool {
        switch self {
        case .hostKeyUntrusted, .hostKeyMismatch, .missingManagedKey, .missingPassword, .unsupportedAuthMethod, .authenticationFailed:
            return true
        case .execRequestFailed:
            return false
        }
    }
}

/// Thread-safe box to capture custom transport errors (e.g., TOFU untrusted/mismatch or auth rejection)
/// that may otherwise be wrapped or masked by `NIOSSHError`.
final class SSHHandshakeOutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var capturedError: NIOSSHTransportError?

    func record(_ error: NIOSSHTransportError) {
        lock.withLock {
            if capturedError == nil {
                capturedError = error
            }
        }
    }

    func takeError() -> NIOSSHTransportError? {
        lock.withLock { capturedError }
    }
}

/// Client authentication delegate supporting Device-Dedicated Ed25519 Key and Keychain Password.
final class IOSClientUserAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    enum Credential: Sendable {
        case ed25519(NIOSSHPrivateKey)
        case password(String)
    }

    private let username: String
    private let credential: Credential
    private let outcomeBox: SSHHandshakeOutcomeBox
    private var hasAttempted = false

    init(username: String, credential: Credential, outcomeBox: SSHHandshakeOutcomeBox) {
        self.username = username
        self.credential = credential
        self.outcomeBox = outcomeBox
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard !hasAttempted else {
            let reason: String
            switch credential {
            case .ed25519:
                reason = "SSH 专属密钥认证失败，请确认已将本机公钥写入服务器的 ~/.ssh/authorized_keys"
            case .password:
                reason = "SSH 密码认证失败，请检查用户名与密码是否正确"
            }
            outcomeBox.record(.authenticationFailed(reason))
            nextChallengePromise.succeed(nil)
            return
        }
        hasAttempted = true

        switch credential {
        case .ed25519(let privateKey):
            guard availableMethods.contains(.publicKey) else {
                outcomeBox.record(.authenticationFailed("服务器未开启公钥（publickey）认证方式"))
                nextChallengePromise.succeed(nil)
                return
            }
            nextChallengePromise.succeed(
                NIOSSHUserAuthenticationOffer(
                    username: username,
                    serviceName: "",
                    offer: .privateKey(.init(privateKey: privateKey))
                )
            )

        case .password(let password):
            guard availableMethods.contains(.password) else {
                outcomeBox.record(.authenticationFailed("服务器未开启密码（password）认证，建议改用本机专属密钥"))
                nextChallengePromise.succeed(nil)
                return
            }
            nextChallengePromise.succeed(
                NIOSSHUserAuthenticationOffer(
                    username: username,
                    serviceName: "",
                    offer: .password(.init(password: password))
                )
            )
        }
    }
}

/// Server host key delegate implementing TOFU (`Trust On First Use`) against `IOSHostKeyVerifier`.
final class IOSTOFUServerAuthDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let serverId: UUID
    private let verifier: IOSHostKeyVerifier
    private let outcomeBox: SSHHandshakeOutcomeBox

    init(
        host: String,
        port: Int,
        serverId: UUID,
        verifier: IOSHostKeyVerifier,
        outcomeBox: SSHHandshakeOutcomeBox
    ) {
        self.host = host
        self.port = port
        self.serverId = serverId
        self.verifier = verifier
        self.outcomeBox = outcomeBox
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let openSSHLine = String(openSSHPublicKey: hostKey)
        let parsed = IOSHostKeyVerifier.parseOpenSSHPublicKeyString(openSSHLine)

        let result = verifier.evaluateOrAutoTrustPresentedKey(
            host: host,
            port: port,
            serverId: serverId,
            keyType: parsed.keyType,
            publicKeyLine: openSSHLine,
            fingerprintSHA256: parsed.fingerprint
        )

        switch result {
        case .trusted:
            validationCompletePromise.succeed(())
        case .untrusted(let challenge):
            let err = NIOSSHTransportError.hostKeyUntrusted(challenge)
            outcomeBox.record(err)
            validationCompletePromise.fail(err)
        case .mismatch(let expectedFingerprint, let actual):
            let err = NIOSSHTransportError.hostKeyMismatch(expectedFingerprint: expectedFingerprint, actual: actual)
            outcomeBox.record(err)
            validationCompletePromise.fail(err)
        case .failed(let message):
            let err = NIOSSHTransportError.authenticationFailed(message)
            outcomeBox.record(err)
            validationCompletePromise.fail(err)
        }
    }
}
