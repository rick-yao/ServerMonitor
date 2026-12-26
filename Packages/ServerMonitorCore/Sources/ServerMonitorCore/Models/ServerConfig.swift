import Foundation

/// Authentication strategy for connecting to a remote Linux host via SSH.
public enum SSHAuthMethod: Codable, Hashable, Sendable {
    /// Rely on `~/.ssh/config`, default keys, and `ssh-agent` (macOS).
    case sshConfig
    /// Use an explicit private key identity file path (`ssh -i` on macOS or imported key).
    case keyFile(path: String)
    /// Password stored in Keychain keyed by `ServerConfig.id` (never plaintext on disk).
    case password
    /// Device-dedicated Ed25519 keypair generated & managed inside the app (stored in Keychain).
    case managedKey

    public var displayName: String {
        switch self {
        case .sshConfig:
            return "SSH Config / Agent"
        case .keyFile:
            return "私钥文件"
        case .password:
            return "密码（钥匙串）"
        case .managedKey:
            return "本机专属密钥"
        }
    }

    public var shortLabel: String {
        switch self {
        case .sshConfig:
            return "SSH Config"
        case .keyFile:
            return "私钥"
        case .password:
            return "密码"
        case .managedKey:
            return "专属密钥"
        }
    }
}

/// Persistent configuration for a monitored remote Linux server (or built-in local Mac).
public struct ServerConfig: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var group: String
    public var host: String
    public var port: Int
    public var username: String
    public var authMethod: SSHAuthMethod
    public var proxyJump: String?
    public var sshConfigAlias: String?
    public var notes: String
    public var isEnabled: Bool
    public var sortOrder: Int

    public init(
        id: UUID = UUID(),
        name: String,
        group: String = "默认分组",
        host: String,
        port: Int = 22,
        username: String = "root",
        authMethod: SSHAuthMethod = .sshConfig,
        proxyJump: String? = nil,
        sshConfigAlias: String? = nil,
        notes: String = "",
        isEnabled: Bool = true,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.proxyJump = proxyJump
        self.sshConfigAlias = sshConfigAlias
        self.notes = notes
        self.isEnabled = isEnabled
        self.sortOrder = sortOrder
    }

    /// Trimmed group name with a Simplified Chinese fallback for empty groups.
    public var displayGroup: String {
        let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "默认分组" : trimmed
    }

    /// The SSH target passed to SSH transport (prefers `sshConfigAlias` when present).
    public var effectiveSSHTarget: String {
        if let alias = sshConfigAlias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
            return alias
        }
        return host
    }

    /// Compact human-readable endpoint string for sidebar/cards.
    public var displayAddress: String {
        if isLocalHost {
            return "本机 · 本地直采"
        }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = trimmedHost.isEmpty ? effectiveSSHTarget : trimmedHost
        let userPrefix = username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\(username)@"
        if port == 22 {
            return "\(userPrefix)\(target)"
        }
        return "\(userPrefix)\(target):\(port)"
    }

    // MARK: - Built-in Local Mac Host Identity

    /// Deterministic UUID for the built-in local macOS monitoring entry (never persisted to `servers.json`).
    public static let localHostID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    public static let localHostGroup = "本机"

    /// Returns `true` if this entry represents the local Mac monitored natively without SSH.
    public var isLocalHost: Bool {
        id == Self.localHostID
    }

    /// Constructs the immutable configuration for monitoring the local Mac directly via macOS APIs.
    public static func makeLocalHostConfig(customName: String? = nil) -> ServerConfig {
        let resolvedName: String = {
            if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return customName
            }
            #if os(macOS)
            if let localized = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !localized.isEmpty {
                return localized
            }
            #endif
            return "本机 Mac"
        }()

        #if os(macOS)
        let localUser = NSUserName()
        #else
        let localUser = "mobile"
        #endif

        return ServerConfig(
            id: Self.localHostID,
            name: resolvedName,
            group: Self.localHostGroup,
            host: "localhost",
            port: 0,
            username: localUser,
            authMethod: .sshConfig,
            proxyJump: nil,
            sshConfigAlias: nil,
            notes: "本地系统接口直采（无需 SSH）",
            isEnabled: true,
            sortOrder: Int.min
        )
    }
}

/// Parsed `Host` block from `~/.ssh/config` for one-click server import.
public struct SSHConfigHostEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: String { alias }
    public let alias: String
    public let hostName: String?
    public let user: String?
    public let port: Int?
    public let identityFile: String?
    public let proxyJump: String?

    public init(
        alias: String,
        hostName: String? = nil,
        user: String? = nil,
        port: Int? = nil,
        identityFile: String? = nil,
        proxyJump: String? = nil
    ) {
        self.alias = alias
        self.hostName = hostName
        self.user = user
        self.port = port
        self.identityFile = identityFile
        self.proxyJump = proxyJump
    }

    /// Converts an `~/.ssh/config` host entry into a ready-to-save `ServerConfig`.
    public func toServerConfig(group: String = "SSH 导入", sortOrder: Int = 0) -> ServerConfig {
        let resolvedHost = (hostName?.isEmpty == false) ? hostName! : alias
        #if os(macOS)
        let fallbackUser = NSUserName()
        #else
        let fallbackUser = "root"
        #endif
        let resolvedUser = (user?.isEmpty == false) ? user! : fallbackUser
        let resolvedPort = port ?? 22
        let auth: SSHAuthMethod = if let keyPath = identityFile, !keyPath.isEmpty {
            .keyFile(path: keyPath)
        } else {
            .sshConfig
        }
        return ServerConfig(
            name: alias,
            group: group,
            host: resolvedHost,
            port: resolvedPort,
            username: resolvedUser,
            authMethod: auth,
            proxyJump: proxyJump,
            sshConfigAlias: alias,
            notes: "导入自 ~/.ssh/config",
            isEnabled: true,
            sortOrder: sortOrder
        )
    }
}
