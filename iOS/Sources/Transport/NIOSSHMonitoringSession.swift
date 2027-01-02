import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import ServerMonitorCore

/// Shared lightweight NIO EventLoopGroup reused across all active SSH monitoring sessions on iOS.
final class NIOSSHSharedEventLoopGroup: @unchecked Sendable {
    static let shared = NIOSSHSharedEventLoopGroup()
    let group: MultiThreadedEventLoopGroup

    private init() {
        // A single NIO EventLoop handles dozens of low-bandwidth SSH streams with half the thread/stack footprint.
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }
}

/// Pure-Swift `swift-nio-ssh` implementation of `SSHMonitoringSession`.
/// Streams `RemoteCollectorScriptProvider` frames through `StreamFrameAccumulator` + `LinuxMetricsParser`,
/// with exponential reconnect backoff, TOFU host key verification, and iOS background pause/resume.
public final class NIOSSHMonitoringSession: SSHMonitoringSession, @unchecked Sendable {
    public let serverId: UUID
    public let events: AsyncStream<SSHSessionEvent>

    private let config: ServerConfig
    private let keychainStore: any KeychainStoring
    private let managedSSHKeyManager: any ManagedSSHKeyManaging
    private let hostKeyVerifier: IOSHostKeyVerifier
    private let includeVirtualNetworkProvider: @Sendable () -> Bool

    private let scriptProvider = RemoteCollectorScriptProvider()
    private let parser = LinuxMetricsParser()
    private let eventContinuation: AsyncStream<SSHSessionEvent>.Continuation

    private let stateLock = NSLock()
    private var interval: RefreshInterval
    private var includeProcesses: Bool
    private var isStopped = false
    private var isPaused = false
    private var runTask: Task<Void, Never>?
    private var activeParentChannel: Channel?
    private var activeExecChannel: Channel?
    private var shouldRestartStream = false

    public init(
        config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool,
        keychainStore: any KeychainStoring,
        managedSSHKeyManager: any ManagedSSHKeyManaging,
        hostKeyVerifier: IOSHostKeyVerifier,
        includeVirtualNetworkProvider: @escaping @Sendable () -> Bool
    ) {
        self.serverId = config.id
        self.config = config
        self.interval = initialInterval
        self.includeProcesses = includeProcesses
        self.keychainStore = keychainStore
        self.managedSSHKeyManager = managedSSHKeyManager
        self.hostKeyVerifier = hostKeyVerifier
        self.includeVirtualNetworkProvider = includeVirtualNetworkProvider

        var captured: AsyncStream<SSHSessionEvent>.Continuation!
        self.events = AsyncStream { continuation in
            captured = continuation
        }
        self.eventContinuation = captured
    }

    // MARK: - SSHMonitoringSession

    public func start() async {
        let existingTask: Task<Void, Never>? = stateLock.withLock {
            guard !isStopped else { return nil }
            if let existing = runTask { return existing }
            let task = Task<Void, Never> { [weak self] in
                guard let self else { return }
                await self.runLoop()
            }
            runTask = task
            return task
        }
        await existingTask?.value
    }

    public func stop() async {
        let (taskToCancel, parent, child) = stateLock.withLock { () -> (Task<Void, Never>?, Channel?, Channel?) in
            isStopped = true
            isPaused = false
            let t = runTask
            runTask = nil
            let p = activeParentChannel
            let c = activeExecChannel
            activeParentChannel = nil
            activeExecChannel = nil
            return (t, p, c)
        }
        taskToCancel?.cancel()
        try? await child?.close()
        try? await parent?.close()
        eventContinuation.yield(.stateChanged(.disconnected))
        eventContinuation.finish()
    }

    public func terminateImmediately() {
        let (taskToCancel, parent, child) = stateLock.withLock { () -> (Task<Void, Never>?, Channel?, Channel?) in
            isStopped = true
            isPaused = false
            let t = runTask
            runTask = nil
            let p = activeParentChannel
            let c = activeExecChannel
            activeParentChannel = nil
            activeExecChannel = nil
            return (t, p, c)
        }
        taskToCancel?.cancel()
        child?.close(promise: nil)
        parent?.close(promise: nil)
        eventContinuation.finish()
    }

    public func updateInterval(_ interval: RefreshInterval) async {
        let childToClose: Channel? = stateLock.withLock {
            guard self.interval != interval else { return nil }
            self.interval = interval
            self.shouldRestartStream = true
            return activeExecChannel
        }
        // Closing the exec channel triggers an immediate clean restart with the new interval.
        try? await childToClose?.close()
    }

    public func setProcessCollectionEnabled(_ enabled: Bool) async {
        let childToClose: Channel? = stateLock.withLock {
            guard self.includeProcesses != enabled else { return nil }
            self.includeProcesses = enabled
            self.shouldRestartStream = true
            return activeExecChannel
        }
        try? await childToClose?.close()
    }

    public func pause() async {
        let (parent, child) = stateLock.withLock { () -> (Channel?, Channel?) in
            guard !isStopped, !isPaused else { return (nil, nil) }
            isPaused = true
            let p = activeParentChannel
            let c = activeExecChannel
            activeParentChannel = nil
            activeExecChannel = nil
            return (p, c)
        }
        try? await child?.close()
        try? await parent?.close()
    }

    public func resume() async {
        let shouldStartNewLoop = stateLock.withLock { () -> Bool in
            guard !isStopped, isPaused else { return false }
            isPaused = false
            return runTask == nil
        }
        if shouldStartNewLoop {
            await start()
        }
    }

    // MARK: - Multiplexed Container Control, Inspect & Live Logs (Zero-Handshake Subchannels)

    public func executeContainerAction(
        _ action: ContainerAction,
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerEntry? {
        let script = try ContainerCommandBuilder.makeActionAndRefreshCommand(
            runtime: runtime,
            action: action,
            containerId: containerId
        )
        let result = try await runMultiplexedOneShot(script: script, timeoutSeconds: 30)
        guard result.exitCode == 0 else {
            throw ContainerControlError.commandFailed(result.stderr)
        }
        let outText = String(decoding: result.stdout, as: UTF8.self)
        return ContainerCommandBuilder.parseSinglePSRow(outText)
    }

    public func inspectContainer(
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerInspectInfo {
        let script = try ContainerCommandBuilder.makeInspectCommand(
            runtime: runtime,
            containerId: containerId
        )
        let result = try await runMultiplexedOneShot(script: script, timeoutSeconds: 15)
        guard result.exitCode == 0 else {
            throw ContainerControlError.commandFailed(result.stderr)
        }
        return try ContainerInspectInfo.parseInspectJSON(result.stdout, runtime: runtime ?? .docker)
    }

    public func streamContainerLogs(
        containerId: String,
        runtime: ContainerRuntimeKind?,
        tailLines: Int,
        timestamps: Bool
    ) async throws -> AsyncThrowingStream<Data, Error> {
        guard let parentChannel = stateLock.withLock({ activeParentChannel }), parentChannel.isActive else {
            throw ContainerControlError.serverDisconnected
        }
        let command = try ContainerCommandBuilder.makeLogsCommand(
            runtime: runtime,
            containerId: containerId,
            tailLines: tailLines,
            timestamps: timestamps
        )

        var rawCont: AsyncStream<SSHExecStreamChunk>.Continuation!
        let rawStream = AsyncStream<SSHExecStreamChunk> { c in
            rawCont = c
        }

        let childChannel: Channel
        do {
            childChannel = try await createDirectExecChildChannel(
                on: parentChannel,
                command: command,
                continuation: rawCont
            )
        } catch {
            throw ContainerControlError.commandFailed(error.localizedDescription)
        }

        return AsyncThrowingStream { continuation in
            let readerTask = Task {
                var stderrBuf = ""
                var exitCode: Int32 = 0
                for await chunk in rawStream {
                    if Task.isCancelled { break }
                    switch chunk {
                    case .stdout(let data):
                        if !data.isEmpty {
                            continuation.yield(data)
                        }
                    case .stderr(let text):
                        if stderrBuf.count < 4096 {
                            stderrBuf.append(text)
                        }
                    case .exitStatus(let code):
                        exitCode = code
                    case .error(let msg):
                        if stderrBuf.count < 4096 {
                            stderrBuf.append(" " + msg)
                        }
                    case .closed:
                        break
                    }
                }
                if exitCode != 0 {
                    let msg = stderrBuf.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !msg.isEmpty {
                        continuation.finish(throwing: ContainerControlError.commandFailed(msg))
                        return
                    }
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                readerTask.cancel()
                childChannel.eventLoop.execute {
                    guard childChannel.isActive else {
                        childChannel.close(promise: nil)
                        return
                    }
                    // Write `\n` + half-close outbound stdin (`SSH_MSG_CHANNEL_EOF`) so the remote
                    // fd-3 watchdog immediately kills `docker/podman logs --follow` even on quiet
                    // containers, then force-close the channel shortly after if still open.
                    var buf = childChannel.allocator.buffer(capacity: 1)
                    buf.writeInteger(UInt8(0x0A))
                    let signal = SSHChannelData(type: .channel, data: .byteBuffer(buf))
                    childChannel.writeAndFlush(signal).whenComplete { _ in
                        childChannel.close(mode: .output, promise: nil)
                        childChannel.eventLoop.scheduleTask(in: .milliseconds(250)) {
                            if childChannel.isActive {
                                childChannel.close(promise: nil)
                            }
                        }
                    }
                }
            }
        }
    }

    private func runMultiplexedOneShot(
        script: String,
        timeoutSeconds: Int
    ) async throws -> (stdout: Data, stderr: String, exitCode: Int32) {
        guard let parentChannel = stateLock.withLock({ activeParentChannel }), parentChannel.isActive else {
            throw ContainerControlError.serverDisconnected
        }

        var rawCont: AsyncStream<SSHExecStreamChunk>.Continuation!
        let rawStream = AsyncStream<SSHExecStreamChunk> { c in
            rawCont = c
        }

        let childChannel: Channel
        do {
            childChannel = try await createExecChildChannel(
                on: parentChannel,
                script: script,
                continuation: rawCont
            )
        } catch {
            throw ContainerControlError.commandFailed(error.localizedDescription)
        }

        final class TimeoutFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var timedOut = false
            func markTimedOut() { lock.withLock { timedOut = true } }
            var isTimedOut: Bool { lock.withLock { timedOut } }
        }
        let timeoutFlag = TimeoutFlag()

        return try await withTaskCancellationHandler {
            let timeoutTask = Task {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard !Task.isCancelled else { return }
                timeoutFlag.markTimedOut()
                childChannel.close(promise: nil)
            }
            defer {
                timeoutTask.cancel()
                childChannel.close(promise: nil)
            }

            var stdout = Data()
            var stderr = ""
            var exitCode: Int32 = 0

            for await chunk in rawStream {
                if Task.isCancelled { break }
                switch chunk {
                case .stdout(let data):
                    stdout.append(data)
                case .stderr(let text):
                    if stderr.count < 8192 { stderr.append(text) }
                case .exitStatus(let code):
                    exitCode = code
                case .error(let msg):
                    if stderr.count < 8192 { stderr.append(" " + msg) }
                case .closed:
                    break
                }
            }

            if Task.isCancelled {
                throw CancellationError()
            }
            if timeoutFlag.isTimedOut {
                throw ContainerControlError.commandFailed("远程容器命令执行超时")
            }
            return (stdout, stderr, exitCode)
        } onCancel: {
            childChannel.close(promise: nil)
        }
    }

    // MARK: - Core Streaming & Reconnect Loop

    private func runLoop() async {
        var backoff = ReconnectBackoff(initialSeconds: 2, maxSeconds: 30)

        while !Task.isCancelled {
            let (stopped, paused) = stateLock.withLock { (isStopped, isPaused) }
            if stopped { break }

            if paused {
                try? await Task.sleep(for: .milliseconds(350))
                continue
            }

            eventContinuation.yield(.stateChanged(.connecting))

            let outcome = await runSingleConnectionAttempt(backoffReset: {
                backoff.reset()
            })

            let (stoppedAfter, pausedAfter, restartRequested) = stateLock.withLock { () -> (Bool, Bool, Bool) in
                let restart = shouldRestartStream
                shouldRestartStream = false
                return (isStopped, isPaused, restart)
            }
            if stoppedAfter || Task.isCancelled { break }
            if pausedAfter { continue }
            if restartRequested {
                backoff.reset()
                continue
            }

            switch outcome {
            case .awaitingHostKey(let challenge):
                eventContinuation.yield(.stateChanged(.awaitingHostKey(challenge)))
                // Wait until user approves (MonitorStore.approveHostKey triggers reconnectServer) or rejects.
                return

            case .fatal(let message):
                eventContinuation.yield(.stateChanged(.failed(message)))
                return

            case .retryable(let message):
                let (attempt, waitSeconds) = backoff.nextDelay()
                for remaining in stride(from: waitSeconds, through: 1, by: -1) {
                    let (nowStopped, nowPaused) = stateLock.withLock { (isStopped, isPaused) }
                    if nowStopped || Task.isCancelled { return }
                    if nowPaused { break }
                    eventContinuation.yield(
                        .stateChanged(
                            .reconnecting(
                                attempt: attempt,
                                nextRetrySeconds: remaining,
                                lastError: message
                            )
                        )
                    )
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private enum AttemptOutcome {
        case awaitingHostKey(HostKeyChallenge)
        case fatal(String)
        case retryable(String)
    }

    private func runSingleConnectionAttempt(backoffReset: @escaping () -> Void) async -> AttemptOutcome {
        let credential: IOSClientUserAuthDelegate.Credential
        do {
            credential = try resolveCredential()
        } catch let err as NIOSSHTransportError {
            return .fatal(err.localizedDescription)
        } catch {
            return .fatal("准备 SSH 凭据失败：\(error.localizedDescription)")
        }

        let targetHost = config.effectiveSSHTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetHost.isEmpty else {
            return .fatal("服务器主机地址为空")
        }
        let targetPort = config.port > 0 ? config.port : 22
        let username = config.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "root" : config.username.trimmingCharacters(in: .whitespacesAndNewlines)

        let outcomeBox = SSHHandshakeOutcomeBox()
        let parentErrorBox = LockedStringBox()
        let connectStart = ContinuousClock.now

        let userAuthDelegate = IOSClientUserAuthDelegate(
            username: username,
            credential: credential,
            outcomeBox: outcomeBox
        )
        let serverAuthDelegate = IOSTOFUServerAuthDelegate(
            host: targetHost,
            port: targetPort,
            serverId: config.id,
            verifier: hostKeyVerifier,
            outcomeBox: outcomeBox
        )

        let bootstrap = ClientBootstrap(group: NIOSSHSharedEventLoopGroup.shared.group)
            .connectTimeout(.seconds(12))
            .channelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR), value: 1)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_RCVBUF), value: 32_768)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    var sshClientConfig = SSHClientConfiguration(
                        userAuthDelegate: userAuthDelegate,
                        serverAuthDelegate: serverAuthDelegate
                    )
                    // 64 KiB max packet size halves NIOSSH per-channel receive window ceiling (4 MiB vs 8 MiB)
                    // while remaining >10x larger than any periodic collector frame.
                    sshClientConfig.maximumPacketSize = 65_536
                    let sshHandler = NIOSSHHandler(
                        role: .client(sshClientConfig),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(sshHandler)
                    try channel.pipeline.syncOperations.addHandler(
                        SSHParentChannelErrorHandler { error in
                            parentErrorBox.append(error.localizedDescription)
                        }
                    )
                }
            }

        let parentChannel: Channel
        do {
            parentChannel = try await bootstrap.connect(host: targetHost, port: targetPort).get()
        } catch {
            if let captured = outcomeBox.takeError() {
                return mapTransportError(captured)
            }
            return classifyNetworkError(error)
        }

        stateLock.withLock {
            activeParentChannel = parentChannel
        }

        defer {
            let (p, c) = stateLock.withLock { () -> (Channel?, Channel?) in
                let p = activeParentChannel
                let c = activeExecChannel
                activeParentChannel = nil
                activeExecChannel = nil
                return (p, c)
            }
            c?.close(promise: nil)
            p?.close(promise: nil)
        }

        let (currentInterval, currentIncludeProcs) = stateLock.withLock { (interval, includeProcesses) }
        let script = scriptProvider.makeCollectorScript(
            intervalSeconds: currentInterval.rawValue,
            includeProcesses: currentIncludeProcs
        )

        var chunkContinuation: AsyncStream<SSHExecStreamChunk>.Continuation!
        let chunkStream = AsyncStream<SSHExecStreamChunk> { continuation in
            chunkContinuation = continuation
        }

        let execChannel: Channel
        do {
            execChannel = try await createExecChildChannel(
                on: parentChannel,
                script: script,
                continuation: chunkContinuation
            )
        } catch {
            if let captured = outcomeBox.takeError() {
                return mapTransportError(captured)
            }
            let combined = [error.localizedDescription, parentErrorBox.value].filter { !$0.isEmpty }.joined(separator: " ")
            return classifyDisconnect(stderr: combined, exitCode: 255)
        }

        stateLock.withLock {
            activeExecChannel = execChannel
        }

        let elapsed = connectStart.duration(to: .now)
        let handshakeLatencyMs = max(0.5, Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15)
        eventContinuation.yield(.latencyMeasured(handshakeLatencyMs))

        await parser.resetState()
        var accumulator = StreamFrameAccumulator(
            staticBeginMarker: scriptProvider.staticBeginMarker,
            staticEndMarker: scriptProvider.staticEndMarker,
            frameBeginMarker: scriptProvider.frameBeginMarker,
            frameEndMarker: scriptProvider.frameEndMarker
        )

        var stderrBuffer = ""
        var exitCode: Int32 = 0
        var receivedValidFrame = false

        for await chunk in chunkStream {
            if Task.isCancelled { break }
            switch chunk {
            case .stdout(let data):
                let frames = accumulator.append(data)
                for frame in frames {
                    switch frame {
                    case .staticBlock(let raw):
                        if let info = try? parser.parseStaticHeader(raw, sshTargetHost: targetHost) {
                            eventContinuation.yield(.staticInfo(info))
                        }
                    case .metricBlock(let raw):
                        let includeVirtual = includeVirtualNetworkProvider()
                        if let parsed = try? await parser.parseMetricFrame(
                            raw,
                            timestamp: Date(),
                            latencyMs: handshakeLatencyMs,
                            includeVirtualNetwork: includeVirtual
                        ) {
                            if !receivedValidFrame {
                                receivedValidFrame = true
                                backoffReset()
                                eventContinuation.yield(.stateChanged(.connected))
                            }
                            eventContinuation.yield(.metricFrame(parsed))
                        }
                    }
                }
            case .stderr(let text):
                if stderrBuffer.count < 4096 {
                    stderrBuffer.append(text)
                }
            case .exitStatus(let code):
                exitCode = code
            case .error(let msg):
                if stderrBuffer.count < 4096 {
                    stderrBuffer.append(" " + msg)
                }
            case .closed:
                break
            }
        }

        if let captured = outcomeBox.takeError() {
            return mapTransportError(captured)
        }

        let parentErr = parentErrorBox.value
        let combinedErr = [stderrBuffer, parentErr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        return classifyDisconnect(stderr: combinedErr, exitCode: exitCode)
    }

    private func createExecChildChannel(
        on parentChannel: Channel,
        script: String,
        continuation: AsyncStream<SSHExecStreamChunk>.Continuation
    ) async throws -> Channel {
        try await parentChannel.eventLoop.flatSubmit {
            do {
                let sshHandler = try parentChannel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                let promise = parentChannel.eventLoop.makePromise(of: Channel.self)
                sshHandler.createChannel(promise) { childChannel, channelType in
                    guard channelType == .session else {
                        return childChannel.eventLoop.makeFailedFuture(
                            NIOSSHTransportError.execRequestFailed("意外的 SSH 通道类型")
                        )
                    }
                    return childChannel.eventLoop.makeCompletedFuture {
                        let execHandler = NIOSSHExecChannelHandler(script: script, continuation: continuation)
                        try childChannel.pipeline.syncOperations.addHandler(execHandler)
                    }
                }
                return promise.futureResult
            } catch {
                return parentChannel.eventLoop.makeFailedFuture(error)
            }
        }.get()
    }

    private func createDirectExecChildChannel(
        on parentChannel: Channel,
        command: String,
        continuation: AsyncStream<SSHExecStreamChunk>.Continuation
    ) async throws -> Channel {
        try await parentChannel.eventLoop.flatSubmit {
            do {
                let sshHandler = try parentChannel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                let promise = parentChannel.eventLoop.makePromise(of: Channel.self)
                sshHandler.createChannel(promise) { childChannel, channelType in
                    guard channelType == .session else {
                        return childChannel.eventLoop.makeFailedFuture(
                            NIOSSHTransportError.execRequestFailed("意外的 SSH 通道类型")
                        )
                    }
                    return childChannel.eventLoop.makeCompletedFuture {
                        let execHandler = NIOSSHExecChannelHandler(directCommand: command, continuation: continuation)
                        try childChannel.pipeline.syncOperations.addHandler(execHandler)
                    }
                }
                return promise.futureResult
            } catch {
                return parentChannel.eventLoop.makeFailedFuture(error)
            }
        }.get()
    }

    private func resolveCredential() throws -> IOSClientUserAuthDelegate.Credential {
        switch config.authMethod {
        case .managedKey:
            guard let seed = try managedSSHKeyManager.loadRawPrivateKeySeed(), seed.count == 32 else {
                throw NIOSSHTransportError.missingManagedKey
            }
            let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            return .ed25519(NIOSSHPrivateKey(ed25519Key: signingKey))

        case .password:
            guard let password = try keychainStore.loadPassword(for: config.id), !password.isEmpty else {
                throw NIOSSHTransportError.missingPassword
            }
            return .password(password)

        case .keyFile:
            throw NIOSSHTransportError.unsupportedAuthMethod(config.authMethod.displayName)

        case .sshConfig:
            throw NIOSSHTransportError.unsupportedAuthMethod(config.authMethod.displayName)
        }
    }

    private func mapTransportError(_ error: NIOSSHTransportError) -> AttemptOutcome {
        switch error {
        case .hostKeyUntrusted(let challenge):
            return .awaitingHostKey(challenge)
        default:
            return error.isFatal ? .fatal(error.localizedDescription) : .retryable(error.localizedDescription)
        }
    }

    private func classifyNetworkError(_ error: Error) -> AttemptOutcome {
        let description = error.localizedDescription
        let lower = description.lowercased()
        if lower.contains("connection refused") || lower.contains("econnrefused") {
            return .retryable("连接被拒绝，请检查端口与 SSH 服务")
        }
        if lower.contains("timed out") || lower.contains("timeout") || lower.contains("connecttimeout") {
            return .retryable("SSH 连接超时")
        }
        if lower.contains("nodename") || lower.contains("not known") || lower.contains("hostname") || lower.contains("dns") {
            return .retryable("无法解析主机名")
        }
        if lower.contains("no route") || lower.contains("unreachable") {
            return .retryable("网络不可达")
        }
        return .retryable("无法建立连接：\(description)")
    }

    private func classifyDisconnect(stderr: String, exitCode: Int32) -> AttemptOutcome {
        let lower = stderr.lowercased()
        if lower.contains("userauthentication") || lower.contains("authentication") || lower.contains("permission denied") {
            return .fatal("SSH 认证失败，请检查用户名、专属公钥或密码")
        }
        switch SSHStderrClassifier.classify(stderr: stderr, exitCode: exitCode) {
        case .fatal(let msg):
            return .fatal(msg)
        case .retryable(let msg):
            return .retryable(msg)
        }
    }
}

/// Thread-safe string accumulator for parent-channel error diagnostics.
private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = ""

    func append(_ text: String) {
        lock.withLock {
            if storage.count < 2048 {
                if !storage.isEmpty { storage.append(" ") }
                storage.append(text)
            }
        }
    }

    var value: String {
        lock.withLock { storage }
    }
}

/// Concrete `SSHSessionFactory` wired into `MonitorServices` on iOS.
public final class NIOSSHSessionFactory: SSHSessionFactory, @unchecked Sendable {
    private let keychainStore: any KeychainStoring
    private let managedSSHKeyManager: any ManagedSSHKeyManaging
    private let hostKeyVerifier: IOSHostKeyVerifier
    private let includeVirtualNetworkProvider: @Sendable () -> Bool

    public init(
        keychainStore: any KeychainStoring,
        managedSSHKeyManager: any ManagedSSHKeyManaging,
        hostKeyVerifier: IOSHostKeyVerifier,
        includeVirtualNetworkProvider: @escaping @Sendable () -> Bool
    ) {
        self.keychainStore = keychainStore
        self.managedSSHKeyManager = managedSSHKeyManager
        self.hostKeyVerifier = hostKeyVerifier
        self.includeVirtualNetworkProvider = includeVirtualNetworkProvider
    }

    public func makeSession(
        for config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool
    ) -> any SSHMonitoringSession {
        NIOSSHMonitoringSession(
            config: config,
            initialInterval: initialInterval,
            includeProcesses: includeProcesses,
            keychainStore: keychainStore,
            managedSSHKeyManager: managedSSHKeyManager,
            hostKeyVerifier: hostKeyVerifier,
            includeVirtualNetworkProvider: includeVirtualNetworkProvider
        )
    }
}
