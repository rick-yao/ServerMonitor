import Foundation

// MARK: - Container Control Actions & References

/// Lifecycle operations supported on Docker / Podman containers.
public enum ContainerAction: String, CaseIterable, Codable, Hashable, Sendable {
    case start
    case stop
    case restart

    public var cliVerb: String { rawValue }

    public var label: String {
        switch self {
        case .start: return "启动"
        case .stop: return "停止"
        case .restart: return "重启"
        }
    }

    public var inProgressLabel: String {
        switch self {
        case .start: return "启动中…"
        case .stop: return "停止中…"
        case .restart: return "重启中…"
        }
    }

    public var systemImage: String {
        switch self {
        case .start: return "play.fill"
        case .stop: return "stop.fill"
        case .restart: return "arrow.clockwise"
        }
    }

    /// Destructive / service-interrupting actions require explicit user confirmation.
    public var requiresConfirmation: Bool {
        switch self {
        case .start: return false
        case .stop, .restart: return true
        }
    }

    public var isDestructive: Bool {
        self == .stop
    }

    public func confirmationTitle(containerName: String) -> String {
        switch self {
        case .start: return "启动容器「\(containerName)」"
        case .stop: return "停止容器「\(containerName)」？"
        case .restart: return "重启容器「\(containerName)」？"
        }
    }

    public func confirmationMessage(containerName: String, serverName: String) -> String {
        switch self {
        case .start:
            return "将在 \(serverName) 上启动容器 \(containerName)。"
        case .stop:
            return "将向 \(serverName) 上的容器 \(containerName) 发送停止信号，相关服务会立即中断。"
        case .restart:
            return "将重启 \(serverName) 上的容器 \(containerName)，重启期间服务会短暂中断。"
        }
    }
}

/// Stable composite key uniquely identifying one container on one server.
public struct ContainerReference: Hashable, Codable, Sendable {
    public let serverId: UUID
    public let containerId: String

    public init(serverId: UUID, containerId: String) {
        self.serverId = serverId
        self.containerId = containerId
    }
}

/// Errors emitted by container control, inspection, and log streaming operations.
public enum ContainerControlError: Error, LocalizedError, Equatable, Sendable {
    case invalidContainerID(String)
    case serverNotFound
    case serverDisconnected
    case sessionUnavailable
    case unsupported
    case runtimeUnavailable
    case commandFailed(String)
    case inspectParseFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidContainerID(let id):
            return "无效的容器 ID：\(id)"
        case .serverNotFound:
            return "未找到目标服务器"
        case .serverDisconnected:
            return "服务器当前未连接，请先建立连接"
        case .sessionUnavailable:
            return "当前监控会话未就绪，请稍后重试"
        case .unsupported:
            return "当前会话暂不支持容器控制操作"
        case .runtimeUnavailable:
            return "未在目标主机检测到可用的 Docker / Podman 运行时"
        case .commandFailed(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "容器命令执行失败" : trimmed
        case .inspectParseFailed(let detail):
            return "解析容器详情失败：\(detail)"
        }
    }
}

// MARK: - Container Detailed Inspect Models

public struct ContainerNetworkEndpoint: Identifiable, Codable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var ipAddress: String
    public var gateway: String
    public var macAddress: String
    public var aliases: [String]

    public init(
        name: String,
        ipAddress: String = "",
        gateway: String = "",
        macAddress: String = "",
        aliases: [String] = []
    ) {
        self.name = name
        self.ipAddress = ipAddress
        self.gateway = gateway
        self.macAddress = macAddress
        self.aliases = aliases
    }
}

public struct ContainerPortBinding: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(hostIP):\(hostPort)->\(containerPort)" }
    public var containerPort: String
    public var hostIP: String
    public var hostPort: String

    public init(containerPort: String, hostIP: String = "", hostPort: String = "") {
        self.containerPort = containerPort
        self.hostIP = hostIP
        self.hostPort = hostPort
    }

    public var displayString: String {
        if hostPort.isEmpty {
            return containerPort
        }
        if hostIP.isEmpty || hostIP == "0.0.0.0" || hostIP == "::" {
            return "\(hostPort) → \(containerPort)"
        }
        return "\(hostIP):\(hostPort) → \(containerPort)"
    }
}

public struct ContainerMountInfo: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(type):\(source):\(destination)" }
    public var type: String
    public var source: String
    public var destination: String
    public var readOnly: Bool

    public init(type: String, source: String, destination: String, readOnly: Bool) {
        self.type = type
        self.source = source
        self.destination = destination
        self.readOnly = readOnly
    }
}

public struct ContainerEnvVar: Identifiable, Codable, Hashable, Sendable {
    public var id: String { key }
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }

    /// Heuristic detection for secret/credential env keys so UI masks them by default.
    public var isSensitive: Bool {
        let upper = key.uppercased()
        let markers = ["PASSWORD", "PASSWD", "SECRET", "TOKEN", "API_KEY", "APIKEY", "PRIVATE_KEY", "AUTH", "CREDENTIAL", "ACCESS_KEY", "DATABASE_URL", "DSN"]
        return markers.contains { upper.contains($0) }
    }
}

public struct ContainerLabelItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String { key }
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct ContainerHealthLog: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(start)-\(exitCode)" }
    public var start: String
    public var end: String
    public var exitCode: Int
    public var output: String

    public init(start: String, end: String, exitCode: Int, output: String) {
        self.start = start
        self.end = end
        self.exitCode = exitCode
        self.output = output
    }
}

/// On-demand full container metadata parsed from `docker inspect` / `podman inspect`.
public struct ContainerInspectInfo: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var image: String
    public var imageId: String
    public var runtime: ContainerRuntimeKind
    public var state: ContainerState
    public var statusText: String
    public var createdAt: String
    public var startedAt: String
    public var finishedAt: String
    public var pid: Int?
    public var exitCode: Int?
    public var oomKilled: Bool
    public var restartCount: Int
    public var restartPolicy: String
    public var platform: String
    public var driver: String
    public var workingDir: String
    public var entrypoint: [String]
    public var command: [String]
    public var networkMode: String
    public var networks: [ContainerNetworkEndpoint]
    public var ports: [ContainerPortBinding]
    public var mounts: [ContainerMountInfo]
    public var environment: [ContainerEnvVar]
    public var labels: [ContainerLabelItem]
    public var healthStatus: String?
    public var healthFailingStreak: Int?
    public var healthLogs: [ContainerHealthLog]

    public var shortId: String {
        String(id.prefix(12))
    }

    public var composeProject: String? {
        labels.first(where: { $0.key == "com.docker.compose.project" })?.value
    }

    public var composeService: String? {
        labels.first(where: { $0.key == "com.docker.compose.service" })?.value
    }

    public var fullCommandLine: String {
        let parts = entrypoint + command
        return parts.isEmpty ? "--" : parts.joined(separator: " ")
    }

    public init(
        id: String,
        name: String,
        image: String,
        imageId: String = "",
        runtime: ContainerRuntimeKind = .docker,
        state: ContainerState,
        statusText: String = "",
        createdAt: String = "",
        startedAt: String = "",
        finishedAt: String = "",
        pid: Int? = nil,
        exitCode: Int? = nil,
        oomKilled: Bool = false,
        restartCount: Int = 0,
        restartPolicy: String = "no",
        platform: String = "",
        driver: String = "",
        workingDir: String = "",
        entrypoint: [String] = [],
        command: [String] = [],
        networkMode: String = "",
        networks: [ContainerNetworkEndpoint] = [],
        ports: [ContainerPortBinding] = [],
        mounts: [ContainerMountInfo] = [],
        environment: [ContainerEnvVar] = [],
        labels: [ContainerLabelItem] = [],
        healthStatus: String? = nil,
        healthFailingStreak: Int? = nil,
        healthLogs: [ContainerHealthLog] = []
    ) {
        self.id = id
        self.name = name
        self.image = image
        self.imageId = imageId
        self.runtime = runtime
        self.state = state
        self.statusText = statusText
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.pid = pid
        self.exitCode = exitCode
        self.oomKilled = oomKilled
        self.restartCount = restartCount
        self.restartPolicy = restartPolicy
        self.platform = platform
        self.driver = driver
        self.workingDir = workingDir
        self.entrypoint = entrypoint
        self.command = command
        self.networkMode = networkMode
        self.networks = networks
        self.ports = ports
        self.mounts = mounts
        self.environment = environment
        self.labels = labels
        self.healthStatus = healthStatus
        self.healthFailingStreak = healthFailingStreak
        self.healthLogs = healthLogs
    }

    /// Parses raw JSON output from `docker inspect <id>` or `podman inspect <id>`.
    public static func parseInspectJSON(
        _ data: Data,
        runtime: ContainerRuntimeKind = .docker
    ) throws -> ContainerInspectInfo {
        guard !data.isEmpty else {
            throw ContainerControlError.inspectParseFailed("返回内容为空")
        }

        let jsonObj: Any
        do {
            jsonObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ContainerControlError.inspectParseFailed(error.localizedDescription)
        }

        let dict: [String: Any]
        if let arr = jsonObj as? [[String: Any]], let first = arr.first {
            dict = first
        } else if let single = jsonObj as? [String: Any] {
            dict = single
        } else {
            throw ContainerControlError.inspectParseFailed("未找到容器对象")
        }

        let fullId = (dict["Id"] as? String) ?? ""
        let rawName = (dict["Name"] as? String) ?? ""
        let name = rawName.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let imageId = (dict["Image"] as? String) ?? ""
        let config = dict["Config"] as? [String: Any] ?? [:]
        let hostConfig = dict["HostConfig"] as? [String: Any] ?? [:]
        let stateDict = dict["State"] as? [String: Any] ?? [:]
        let netSettings = dict["NetworkSettings"] as? [String: Any] ?? [:]

        let image = (config["Image"] as? String)
            ?? (dict["ImageName"] as? String)
            ?? imageId

        let stateStatusRaw = (stateDict["Status"] as? String) ?? ""
        let state = ContainerState(rawState: stateStatusRaw)
        let pid = (stateDict["Pid"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        let exitCode = stateDict["ExitCode"] as? Int
        let oomKilled = (stateDict["OOMKilled"] as? Bool) ?? false
        let startedAt = normalizeInspectTimestamp(stateDict["StartedAt"] as? String)
        let finishedAt = normalizeInspectTimestamp(stateDict["FinishedAt"] as? String)
        let createdAt = normalizeInspectTimestamp(dict["Created"] as? String)
        let restartCount = (dict["RestartCount"] as? Int) ?? 0

        let restartPolicyDict = hostConfig["RestartPolicy"] as? [String: Any] ?? [:]
        let rpName = (restartPolicyDict["Name"] as? String) ?? ""
        let rpMax = (restartPolicyDict["MaximumRetryCount"] as? Int) ?? 0
        let restartPolicy: String
        if rpName.isEmpty {
            restartPolicy = "no"
        } else if rpMax > 0 {
            restartPolicy = "\(rpName) (最多 \(rpMax) 次)"
        } else {
            restartPolicy = rpName
        }

        let platform = (dict["Platform"] as? String) ?? ""
        let driver = (dict["Driver"] as? String) ?? ""
        let workingDir = (config["WorkingDir"] as? String) ?? ""
        let entrypoint = (config["Entrypoint"] as? [String]) ?? []
        let command = (config["Cmd"] as? [String]) ?? []
        let networkMode = (hostConfig["NetworkMode"] as? String) ?? ""

        // Networks
        var networks: [ContainerNetworkEndpoint] = []
        if let nets = netSettings["Networks"] as? [String: [String: Any]] {
            for netName in nets.keys.sorted() {
                guard let info = nets[netName] else { continue }
                let ip = (info["IPAddress"] as? String) ?? ""
                let gw = (info["Gateway"] as? String) ?? ""
                let mac = (info["MacAddress"] as? String) ?? ""
                let aliases = (info["Aliases"] as? [String]) ?? []
                networks.append(ContainerNetworkEndpoint(
                    name: netName,
                    ipAddress: ip,
                    gateway: gw,
                    macAddress: mac,
                    aliases: aliases
                ))
            }
        }

        // Ports (deduplicated)
        var ports: [ContainerPortBinding] = []
        var seenPorts: Set<String> = []
        if let portMap = netSettings["Ports"] as? [String: Any] {
            for containerPort in portMap.keys.sorted() {
                if let bindings = portMap[containerPort] as? [[String: Any]], !bindings.isEmpty {
                    for b in bindings {
                        let hostIP = (b["HostIp"] as? String) ?? ""
                        let hostPort = (b["HostPort"] as? String) ?? ""
                        let item = ContainerPortBinding(
                            containerPort: containerPort,
                            hostIP: hostIP,
                            hostPort: hostPort
                        )
                        if seenPorts.insert(item.id).inserted {
                            ports.append(item)
                        }
                    }
                } else {
                    let item = ContainerPortBinding(containerPort: containerPort)
                    if seenPorts.insert(item.id).inserted {
                        ports.append(item)
                    }
                }
            }
        }

        // Mounts
        var mounts: [ContainerMountInfo] = []
        if let rawMounts = dict["Mounts"] as? [[String: Any]] {
            mounts.reserveCapacity(rawMounts.count)
            for m in rawMounts {
                let type = (m["Type"] as? String) ?? "bind"
                let src = (m["Source"] as? String) ?? (m["Name"] as? String) ?? ""
                let dst = (m["Destination"] as? String) ?? ""
                let rw = (m["RW"] as? Bool) ?? true
                if !dst.isEmpty || !src.isEmpty {
                    mounts.append(ContainerMountInfo(
                        type: type,
                        source: src,
                        destination: dst,
                        readOnly: !rw
                    ))
                }
            }
        }

        // Environment variables
        var envVars: [ContainerEnvVar] = []
        if let rawEnv = config["Env"] as? [String] {
            envVars.reserveCapacity(rawEnv.count)
            var seenKeys: Set<String> = []
            for pair in rawEnv {
                if let eq = pair.firstIndex(of: "=") {
                    let k = String(pair[..<eq])
                    let v = String(pair[pair.index(after: eq)...])
                    if !k.isEmpty, seenKeys.insert(k).inserted {
                        envVars.append(ContainerEnvVar(key: k, value: v))
                    }
                } else if !pair.isEmpty, seenKeys.insert(pair).inserted {
                    envVars.append(ContainerEnvVar(key: pair, value: ""))
                }
            }
            envVars.sort { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        }

        // Labels
        var labels: [ContainerLabelItem] = []
        if let rawLabels = config["Labels"] as? [String: String] {
            labels = rawLabels.keys.sorted().map { key in
                ContainerLabelItem(key: key, value: rawLabels[key] ?? "")
            }
        }

        // Healthcheck
        var healthStatus: String?
        var healthFailingStreak: Int?
        var healthLogs: [ContainerHealthLog] = []
        if let health = stateDict["Health"] as? [String: Any] {
            healthStatus = health["Status"] as? String
            healthFailingStreak = health["FailingStreak"] as? Int
            if let logs = health["Log"] as? [[String: Any]] {
                for entry in logs.suffix(5) {
                    healthLogs.append(ContainerHealthLog(
                        start: normalizeInspectTimestamp(entry["Start"] as? String),
                        end: normalizeInspectTimestamp(entry["End"] as? String),
                        exitCode: (entry["ExitCode"] as? Int) ?? 0,
                        output: ((entry["Output"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    ))
                }
            }
        }

        return ContainerInspectInfo(
            id: fullId,
            name: name.isEmpty ? String(fullId.prefix(12)) : name,
            image: image,
            imageId: imageId,
            runtime: runtime,
            state: state,
            statusText: stateStatusRaw,
            createdAt: createdAt,
            startedAt: startedAt,
            finishedAt: finishedAt,
            pid: pid,
            exitCode: exitCode,
            oomKilled: oomKilled,
            restartCount: restartCount,
            restartPolicy: restartPolicy,
            platform: platform,
            driver: driver,
            workingDir: workingDir,
            entrypoint: entrypoint,
            command: command,
            networkMode: networkMode,
            networks: networks,
            ports: ports,
            mounts: mounts,
            environment: envVars,
            labels: labels,
            healthStatus: healthStatus,
            healthFailingStreak: healthFailingStreak,
            healthLogs: healthLogs
        )
    }

    private static func normalizeInspectTimestamp(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("0001-01-01") {
            return ""
        }
        return trimmed
    }
}

// MARK: - Safe Shell Command Builder & Single-Row Parser

/// Safe, injection-proof command builder for remote Docker / Podman operations.
public enum ContainerCommandBuilder {
    /// Validates a container ID / name strictly against ASCII `[a-zA-Z0-9][a-zA-Z0-9_.-]*`.
    public static func validateContainerID(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else {
            throw ContainerControlError.invalidContainerID(raw)
        }
        var isFirst = true
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
            let isAllowedPunct = (v == 0x5F || v == 0x2E || v == 0x2D) // _ . -
            if isFirst {
                guard isAlphaNum else {
                    throw ContainerControlError.invalidContainerID(raw)
                }
                isFirst = false
            } else {
                guard isAlphaNum || isAllowedPunct else {
                    throw ContainerControlError.invalidContainerID(raw)
                }
            }
        }
        return trimmed
    }

    /// POSIX single-quote escaping (`'` -> `'\''`).
    public static func shellEscape(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runtimePrologue(preferred: ContainerRuntimeKind?) -> String {
        let pathPrefix = "export LC_ALL=C PATH=\"$PATH:/usr/sbin:/sbin:/usr/local/sbin:/opt/homebrew/bin:/usr/local/bin:/Applications/OrbStack.app/Contents/MacOS/xbin\""
        switch preferred {
        case .docker:
            return "\(pathPrefix); if command -v docker >/dev/null 2>&1; then RT=docker; elif command -v podman >/dev/null 2>&1; then RT=podman; else echo 'SM_NO_RUNTIME' >&2; exit 127; fi"
        case .podman:
            return "\(pathPrefix); if command -v podman >/dev/null 2>&1; then RT=podman; elif command -v docker >/dev/null 2>&1; then RT=docker; else echo 'SM_NO_RUNTIME' >&2; exit 127; fi"
        case nil:
            return "\(pathPrefix); if command -v docker >/dev/null 2>&1; then RT=docker; elif command -v podman >/dev/null 2>&1; then RT=podman; else echo 'SM_NO_RUNTIME' >&2; exit 127; fi"
        }
    }

    private static func runtimePrologueNoSingleQuotes(preferred: ContainerRuntimeKind?) -> String {
        let pathPrefix = "export LC_ALL=C PATH=\"$PATH:/usr/sbin:/sbin:/usr/local/sbin:/opt/homebrew/bin:/usr/local/bin:/Applications/OrbStack.app/Contents/MacOS/xbin\""
        switch preferred {
        case .docker:
            return "\(pathPrefix); if command -v docker >/dev/null 2>&1; then RT=docker; elif command -v podman >/dev/null 2>&1; then RT=podman; else echo SM_NO_RUNTIME >&2; exit 127; fi"
        case .podman:
            return "\(pathPrefix); if command -v podman >/dev/null 2>&1; then RT=podman; elif command -v docker >/dev/null 2>&1; then RT=docker; else echo SM_NO_RUNTIME >&2; exit 127; fi"
        case nil:
            return "\(pathPrefix); if command -v docker >/dev/null 2>&1; then RT=docker; elif command -v podman >/dev/null 2>&1; then RT=podman; else echo SM_NO_RUNTIME >&2; exit 127; fi"
        }
    }

    /// Builds a single-roundtrip command that runs `start`/`stop`/`restart` AND immediately prints
    /// the updated `ps` row for that container so the UI updates in <1s without waiting for the 6s collector tick.
    public static func makeActionAndRefreshCommand(
        runtime: ContainerRuntimeKind?,
        action: ContainerAction,
        containerId: String
    ) throws -> String {
        let safeID = try validateContainerID(containerId)
        let escapedID = shellEscape(safeID)
        let prologue = runtimePrologue(preferred: runtime)
        return """
        \(prologue)
        "$RT" \(action.cliVerb) \(escapedID) >/dev/null
        RC=$?
        if [ "$RC" -ne 0 ]; then exit "$RC"; fi
        TAB=$(printf '\\t')
        "$RT" ps -a --filter "id=\(safeID)" --format "{{.ID}}${TAB}{{.Names}}${TAB}{{.Image}}${TAB}{{.State}}${TAB}{{.Status}}${TAB}{{.Ports}}" 2>/dev/null || true
        """
    }

    public static func makeInspectCommand(
        runtime: ContainerRuntimeKind?,
        containerId: String
    ) throws -> String {
        let safeID = try validateContainerID(containerId)
        let escapedID = shellEscape(safeID)
        let prologue = runtimePrologue(preferred: runtime)
        return "\(prologue); exec \"$RT\" inspect \(escapedID)"
    }

    /// Builds a direct SSH exec command (`sh -c '...'`) for `logs --follow` with a POSIX
    /// `stdin EOF` watchdog on fd 3.
    ///
    /// Callers MUST execute this directly as the SSH remote command while keeping stdin OPEN
    /// for the duration of the stream. When the client sends `\n`, closes stdin, or drops the
    /// SSH connection, the background watchdog (`IFS= read -r _ <&3`, shell builtin with zero
    /// child processes) immediately terminates `docker/podman logs --follow` even on quiet
    /// containers that emit no output and would otherwise never receive `SIGPIPE`.
    public static func makeLogsCommand(
        runtime: ContainerRuntimeKind?,
        containerId: String,
        tailLines: Int = 200,
        timestamps: Bool = true
    ) throws -> String {
        let safeID = try validateContainerID(containerId)
        let clampedTail = max(10, min(tailLines, 5_000))
        let tsFlag = timestamps ? " --timestamps" : ""
        let prologue = runtimePrologueNoSingleQuotes(preferred: runtime)
        let inner = "\(prologue); exec 3<&0; \"$RT\" logs --follow --tail \(clampedTail)\(tsFlag) \(safeID) </dev/null 3<&- 2>&1 & P=$!; (IFS= read -r _ <&3 || true; kill -TERM \"$P\" 2>/dev/null; sleep 0.3 2>/dev/null || sleep 1; kill -KILL \"$P\" 2>/dev/null) >/dev/null 2>&1 & W=$!; exec 3<&-; trap \"kill -TERM $P $W 2>/dev/null; exit 0\" HUP INT TERM; wait \"$P\"; RC=$?; kill \"$W\" 2>/dev/null; exit \"$RC\""
        return "sh -c '\(inner)'"
    }

    /// Parses one tab-delimited `ps --format` line back into a `ContainerEntry`.
    public static func parseSinglePSRow(_ rawOutput: String) -> ContainerEntry? {
        for rawLine in rawOutput.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 5 else { continue }
            let id = String(cols[0].prefix(12))
            let name = cols[1].trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let image = cols[2]
            let state = ContainerState(rawState: cols[3])
            let statusText = cols[4]
            let ports = cols.count > 5 ? cols[5] : ""
            return ContainerEntry(
                id: id,
                name: name.isEmpty ? id : name,
                image: image,
                state: state,
                statusText: statusText,
                ports: ports
            )
        }
        return nil
    }
}
