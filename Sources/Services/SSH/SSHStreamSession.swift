import Darwin
import Foundation

// MARK: - SSH Command Builder (macOS /usr/bin/ssh)

/// Pure helpers for constructing `/usr/bin/ssh` CLI arguments.
enum SSHCommandBuilder {
    static func expandTilde(_ path: String, homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        if path == "~" {
            return homeDirectoryPath
        }
        if path.hasPrefix("~/") {
            let suffix = String(path.dropFirst(2))
            return URL(fileURLWithPath: homeDirectoryPath, isDirectory: true)
                .appendingPathComponent(suffix)
                .path
        }
        return path
    }

    static func buildArguments(
        for config: ServerConfig,
        managedKeyPath: String? = nil,
        homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> [String] {
        var args: [String] = [
            "-T",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=10",
            "-o", "ServerAliveCountMax=3",
            "-o", "LogLevel=ERROR"
        ]

        let trimmedAlias = config.sshConfigAlias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProxyJump = config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let target: String
        switch config.authMethod {
        case .sshConfig:
            args.append(contentsOf: ["-o", "BatchMode=yes"])
            if !trimmedAlias.isEmpty {
                target = trimmedAlias
            } else {
                target = trimmedUser.isEmpty ? trimmedHost : "\(trimmedUser)@\(trimmedHost)"
            }

        case .keyFile(let rawPath):
            let expanded = expandTilde(
                rawPath.trimmingCharacters(in: .whitespacesAndNewlines),
                homeDirectoryPath: homeDirectoryPath
            )
            if !expanded.isEmpty {
                args.append(contentsOf: ["-i", expanded])
            }
            args.append(contentsOf: ["-o", "BatchMode=yes"])
            let destinationHost = trimmedHost.isEmpty ? trimmedAlias : trimmedHost
            target = trimmedUser.isEmpty ? destinationHost : "\(trimmedUser)@\(destinationHost)"

        case .managedKey:
            if let managedKeyPath, !managedKeyPath.isEmpty {
                args.append(contentsOf: ["-i", managedKeyPath, "-o", "IdentitiesOnly=yes"])
            }
            args.append(contentsOf: ["-o", "BatchMode=yes"])
            let destinationHost = trimmedHost.isEmpty ? trimmedAlias : trimmedHost
            target = trimmedUser.isEmpty ? destinationHost : "\(trimmedUser)@\(destinationHost)"

        case .password:
            args.append(contentsOf: [
                "-o", "BatchMode=no",
                "-o", "NumberOfPasswordPrompts=1",
                "-o", "PreferredAuthentications=password,keyboard-interactive",
                "-o", "PubkeyAuthentication=no"
            ])
            let destinationHost = trimmedHost.isEmpty ? trimmedAlias : trimmedHost
            target = trimmedUser.isEmpty ? destinationHost : "\(trimmedUser)@\(destinationHost)"
        }

        if !trimmedProxyJump.isEmpty {
            args.append(contentsOf: ["-J", trimmedProxyJump])
        }

        if config.port > 0 && config.port != 22 {
            args.append(contentsOf: ["-p", String(config.port)])
        }

        args.append(target)
        args.append("sh -s")
        return args
    }

    static func shouldAllowPreflightKeyscanFallthrough(for config: ServerConfig) -> Bool {
        let hasProxyJump = !(config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasProxyJump {
            return true
        }
        guard case .sshConfig = config.authMethod else {
            return false
        }
        let trimmedAlias = config.sshConfigAlias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedAlias.isEmpty else {
            return false
        }
        let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedHost.isEmpty || trimmedHost == trimmedAlias
    }
}

// MARK: - Thread-Safe Child Process Lifecycle Guard

/// Holds the active `/usr/bin/ssh` child `Process` and optional `AskPassHelper` so both
/// async teardown (`stop()` / `pause()` / reload), synchronous app-quit (`terminateImmediately()`),
/// and `deinit` guarantee zero orphan processes or leftover temp files.
/// Thread-safe non-blocking pipe reader backed by `Darwin.read(2)` and `O_NONBLOCK`.
///
/// Unlike `FileHandle.availableData` / `readDataToEndOfFile()` (which throw uncatchable Obj-C
/// `NSFileHandleOperationException` if closed concurrently) and `FileHandle.read(upToCount:)`
/// (which blocks trying to fill the requested byte count on a pipe), this reader returns
/// immediately with whatever bytes are currently available in the kernel pipe buffer and
/// serializes `read` against `close` so a closed descriptor is never accessed.
final class NonBlockingPipeReader: @unchecked Sendable {
    enum ReadOutcome: Sendable {
        case data(Data)
        case wouldBlock
        case eofOrClosed
    }

    private let lock = NSLock()
    private let handle: FileHandle
    private var isClosed = false

    init(handle: FileHandle) {
        self.handle = handle
        let fd = handle.fileDescriptor
        if fd >= 0 {
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0, (flags & O_NONBLOCK) == 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
        }
    }

    /// Performs a single non-blocking `read(2)` syscall for currently buffered bytes.
    func readAvailable(maxBytes: Int = 16_384) -> ReadOutcome {
        lock.withLock {
            guard !isClosed else { return .eofOrClosed }
            let fd = handle.fileDescriptor
            guard fd >= 0 else { return .eofOrClosed }

            var buffer = [UInt8](repeating: 0, count: maxBytes)
            let n = Darwin.read(fd, &buffer, maxBytes)
            if n > 0 {
                return .data(Data(buffer.prefix(n)))
            }
            if n == 0 {
                return .eofOrClosed
            }
            if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                return .wouldBlock
            }
            return .eofOrClosed
        }
    }

    /// Drains all currently readable buffered bytes without blocking or throwing `NSException`.
    func drainRemaining() -> Data {
        lock.withLock {
            guard !isClosed else { return Data() }
            let fd = handle.fileDescriptor
            guard fd >= 0 else { return Data() }

            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n > 0 {
                    result.append(contentsOf: buffer.prefix(n))
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            return result
        }
    }

    /// Detaches any readability handler and closes the underlying `FileHandle` exactly once.
    func close() {
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            handle.readabilityHandler = nil
            try? handle.close()
        }
    }
}

final class ActiveProcessBox: @unchecked Sendable {
    private struct RunningResources {
        let process: Process
        let stdoutReader: NonBlockingPipeReader
        let stderrReader: NonBlockingPipeReader
        let stdinPipe: Pipe
        let askPassHelper: AskPassHelper?
    }

    private let lock = NSLock()
    private var current: RunningResources?
    private var pendingAskPass: AskPassHelper?
    private var terminated = false

    var isTerminated: Bool {
        lock.withLock { terminated }
    }

    /// Registers an in-flight `AskPassHelper` created before `process.run()` so synchronous
    /// termination during pre-flight verification also unlinks the temp script immediately.
    @discardableResult
    func registerPendingAskPass(_ helper: AskPassHelper) -> Bool {
        let accepted: Bool = lock.withLock {
            if terminated {
                return false
            }
            pendingAskPass = helper
            return true
        }
        if !accepted {
            helper.cleanup()
        }
        return accepted
    }

    func clearPendingAskPass(_ helper: AskPassHelper) {
        lock.withLock {
            if pendingAskPass === helper {
                pendingAskPass = nil
            }
        }
    }

    @discardableResult
    func install(
        process: Process,
        stdoutPipe: Pipe,
        stderrPipe: Pipe,
        stdinPipe: Pipe,
        askPassHelper: AskPassHelper?,
        stdoutReader: NonBlockingPipeReader? = nil,
        stderrReader: NonBlockingPipeReader? = nil
    ) -> Bool {
        let incoming = RunningResources(
            process: process,
            stdoutReader: stdoutReader ?? NonBlockingPipeReader(handle: stdoutPipe.fileHandleForReading),
            stderrReader: stderrReader ?? NonBlockingPipeReader(handle: stderrPipe.fileHandleForReading),
            stdinPipe: stdinPipe,
            askPassHelper: askPassHelper
        )
        let (accepted, previous): (Bool, RunningResources?) = lock.withLock {
            if terminated {
                return (false, nil)
            }
            if let askPassHelper, pendingAskPass === askPassHelper {
                pendingAskPass = nil
            }
            let old = current
            current = incoming
            return (true, old)
        }
        if !accepted {
            Self.cleanupIOAndAskPass(incoming)
            return false
        }
        if let previous {
            Self.terminateImmediately(previous, waitForSigkill: false)
        }
        return true
    }

    /// Clears references if `process` is still the active process, cleaning up AskPass and pipes.
    func clearIfMatching(_ process: Process) {
        let removed: RunningResources? = lock.withLock {
            guard current?.process === process else { return nil }
            let old = current
            current = nil
            return old
        }
        if let removed {
            Self.cleanupIOAndAskPass(removed)
        }
    }

    /// Sends `SIGTERM`, awaits graceful exit up to 500ms, and escalates to `SIGKILL` if needed.
    func terminateGracefully() async {
        let (resources, askPass): (RunningResources?, AskPassHelper?) = lock.withLock {
            let old = current
            let oldAskPass = pendingAskPass
            current = nil
            pendingAskPass = nil
            return (old, oldAskPass)
        }
        askPass?.cleanup()
        guard let resources else { return }

        Self.cleanupIOAndAskPass(resources)

        let proc = resources.process
        guard proc.isRunning else { return }

        proc.terminate()
        let deadline = ContinuousClock.now + .milliseconds(500)
        while proc.isRunning && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(40))
        }
        if proc.isRunning {
            _ = kill(proc.processIdentifier, SIGKILL)
        }
    }

    /// Marks the box permanently terminated and synchronously kills any running child process
    /// and unlinks any active/pending `AskPassHelper` temp file.
    ///
    /// - Parameter waitForSigkill: When `true` (e.g. `applicationWillTerminate`), waits briefly
    ///   synchronously (up to 150ms) after `SIGTERM` and escalates to `SIGKILL` before returning
    ///   so `exit(0)` cannot orphan a child process. When `false` (`deinit`), dispatches the
    ///   `SIGKILL` fallback asynchronously.
    func terminateSynchronously(waitForSigkill: Bool) {
        let (resources, askPass): (RunningResources?, AskPassHelper?) = lock.withLock {
            terminated = true
            let old = current
            let oldAskPass = pendingAskPass
            current = nil
            pendingAskPass = nil
            return (old, oldAskPass)
        }
        askPass?.cleanup()
        if let resources {
            Self.terminateImmediately(resources, waitForSigkill: waitForSigkill)
        }
    }

    private static func cleanupIOAndAskPass(_ resources: RunningResources) {
        try? resources.stdinPipe.fileHandleForWriting.close()
        resources.stdoutReader.close()
        resources.stderrReader.close()
        resources.askPassHelper?.cleanup()
    }

    private static func terminateImmediately(_ resources: RunningResources, waitForSigkill: Bool) {
        cleanupIOAndAskPass(resources)
        let proc = resources.process
        guard proc.isRunning else { return }

        proc.terminate()
        if waitForSigkill {
            // Poll briefly (up to 150ms in 5ms steps) so fast-exiting ssh terminates cleanly on SIGTERM;
            // escalate to SIGKILL synchronously if still alive before app exit.
            for _ in 0..<30 {
                if !proc.isRunning {
                    return
                }
                usleep(5_000)
            }
            if proc.isRunning {
                _ = kill(proc.processIdentifier, SIGKILL)
            }
        } else {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                if proc.isRunning {
                    _ = kill(proc.processIdentifier, SIGKILL)
                }
            }
        }
    }
}

private final class BoundedStderrCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limitBytes: Int

    init(limitBytes: Int = 16 * 1024) {
        self.limitBytes = limitBytes
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock {
            guard data.count < limitBytes else { return }
            let remaining = limitBytes - data.count
            if chunk.count <= remaining {
                data.append(chunk)
            } else {
                data.append(chunk.prefix(remaining))
            }
        }
    }

    func string() -> String {
        let bytes = lock.withLock { data }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - SSHStreamSession

/// Single persistent streaming `/usr/bin/ssh` monitoring session for one remote Linux server.
final class SSHStreamSession: SSHMonitoringSession, @unchecked Sendable {
    let serverId: UUID
    let events: AsyncStream<SSHSessionEvent>

    private let processBox = ActiveProcessBox()
    private let continuation: AsyncStream<SSHSessionEvent>.Continuation
    private let controller: SessionController

    init(
        config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool,
        scriptProvider: any RemoteCollectorScriptProviding,
        metricsParser: any MetricsFrameParsing,
        keychainStore: any KeychainStoring,
        hostKeyVerifier: any HostKeyVerifying,
        managedKeyManager: any ManagedSSHKeyManaging = ManagedSSHKeyService(),
        includeVirtualNetwork: @escaping @Sendable () -> Bool = { false }
    ) {
        self.serverId = config.id
        var capturedContinuation: AsyncStream<SSHSessionEvent>.Continuation!
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation
        self.controller = SessionController(
            config: config,
            initialInterval: initialInterval,
            includeProcesses: includeProcesses,
            scriptProvider: scriptProvider,
            metricsParser: metricsParser,
            keychainStore: keychainStore,
            hostKeyVerifier: hostKeyVerifier,
            managedKeyManager: managedKeyManager,
            includeVirtualNetwork: includeVirtualNetwork,
            processBox: self.processBox,
            continuation: capturedContinuation
        )
    }

    deinit {
        processBox.terminateSynchronously(waitForSigkill: false)
        continuation.finish()
        let controller = self.controller
        Task {
            await controller.stopFromDeinit()
        }
    }

    func start() async {
        await controller.start()
    }

    func stop() async {
        await controller.stop()
    }

    /// Synchronously kills any running `/usr/bin/ssh` child process, unlinks any ephemeral
    /// `AskPassHelper` script, and closes the event stream without awaiting an async `Task`.
    /// Intended for `NSApplicationDelegate.applicationWillTerminate`.
    func terminateImmediately() {
        processBox.terminateSynchronously(waitForSigkill: true)
        continuation.finish()
        let controller = self.controller
        Task {
            await controller.stopFromDeinit()
        }
    }

    func updateInterval(_ interval: RefreshInterval) async {
        await controller.updateInterval(interval)
    }

    func setProcessCollectionEnabled(_ enabled: Bool) async {
        await controller.setProcessCollectionEnabled(enabled)
    }

    func pause() async {
        await controller.pause()
    }

    func resume() async {
        await controller.resume()
    }
}

// MARK: - Internal Actor Coordinator

private actor SessionController {
    private enum StreamSignal: Sendable {
        case stdout(Data)
        case exited(Int32)
    }

    private enum RunOutcome: Sendable {
        case stoppedOrPaused
        case reloadRequested
        case awaitingHostKey
        case fatalFailure(String)
        case disconnected(String)
    }

    private let config: ServerConfig
    private let scriptProvider: any RemoteCollectorScriptProviding
    private let metricsParser: any MetricsFrameParsing
    private let keychainStore: any KeychainStoring
    private let hostKeyVerifier: any HostKeyVerifying
    private let managedKeyManager: any ManagedSSHKeyManaging
    private let includeVirtualNetwork: @Sendable () -> Bool
    private let processBox: ActiveProcessBox
    private let continuation: AsyncStream<SSHSessionEvent>.Continuation

    private var interval: RefreshInterval
    private var includeProcesses: Bool
    private var backoff = ReconnectBackoff(initialSeconds: 2, maxSeconds: 30)
    private var generation: UInt64 = 0
    private var isStarted = false
    private var isStopped = false
    private var isPaused = false
    private var reloadPending = false
    private var supervisorTask: Task<Void, Never>?

    init(
        config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool,
        scriptProvider: any RemoteCollectorScriptProviding,
        metricsParser: any MetricsFrameParsing,
        keychainStore: any KeychainStoring,
        hostKeyVerifier: any HostKeyVerifying,
        managedKeyManager: any ManagedSSHKeyManaging,
        includeVirtualNetwork: @escaping @Sendable () -> Bool,
        processBox: ActiveProcessBox,
        continuation: AsyncStream<SSHSessionEvent>.Continuation
    ) {
        self.config = config
        self.interval = initialInterval
        self.includeProcesses = includeProcesses
        self.scriptProvider = scriptProvider
        self.metricsParser = metricsParser
        self.keychainStore = keychainStore
        self.hostKeyVerifier = hostKeyVerifier
        self.managedKeyManager = managedKeyManager
        self.includeVirtualNetwork = includeVirtualNetwork
        self.processBox = processBox
        self.continuation = continuation
    }

    func start() {
        guard !isStopped, !isStarted, !processBox.isTerminated else { return }
        isStarted = true
        isPaused = false
        launchSupervisor()
    }

    func stop() async {
        guard !isStopped else { return }
        isStopped = true
        isPaused = false
        reloadPending = false
        generation &+= 1
        supervisorTask?.cancel()
        supervisorTask = nil
        await processBox.terminateGracefully()
        continuation.yield(.stateChanged(.disconnected))
        continuation.finish()
    }

    func stopFromDeinit() {
        guard !isStopped else { return }
        isStopped = true
        generation &+= 1
        supervisorTask?.cancel()
        supervisorTask = nil
        continuation.finish()
    }

    func updateInterval(_ newInterval: RefreshInterval) async {
        guard interval != newInterval else { return }
        interval = newInterval
        await triggerStreamReloadIfActive()
    }

    func setProcessCollectionEnabled(_ enabled: Bool) async {
        guard includeProcesses != enabled else { return }
        includeProcesses = enabled
        await triggerStreamReloadIfActive()
    }

    func pause() async {
        guard !isStopped, !isPaused else { return }
        isPaused = true
        reloadPending = false
        generation &+= 1
        supervisorTask?.cancel()
        supervisorTask = nil
        await processBox.terminateGracefully()
    }

    func resume() {
        guard !isStopped, isStarted, isPaused else { return }
        isPaused = false
        backoff.reset()
        launchSupervisor()
    }

    // MARK: - Supervision Loop

    private func triggerStreamReloadIfActive() async {
        guard isStarted, !isStopped, !isPaused else { return }
        reloadPending = true
        generation &+= 1
        await processBox.terminateGracefully()
        if supervisorTask == nil {
            reloadPending = false
            launchSupervisor()
        }
    }

    private func launchSupervisor() {
        supervisorTask?.cancel()
        generation &+= 1
        let runGen = generation
        supervisorTask = Task {
            await self.runSupervisionLoop(startingGeneration: runGen)
        }
    }

    private func runSupervisionLoop(startingGeneration: UInt64) async {
        var activeGen = startingGeneration
        var isSilentReload = false

        while !Task.isCancelled && !isStopped && !isPaused && !processBox.isTerminated {
            let outcome = await runSingleAttempt(
                expectedGeneration: activeGen,
                suppressConnectingState: isSilentReload
            )
            isSilentReload = false

            if isStopped || isPaused || Task.isCancelled || processBox.isTerminated {
                break
            }

            switch outcome {
            case .stoppedOrPaused:
                return

            case .reloadRequested:
                reloadPending = false
                isSilentReload = true
                activeGen = generation
                continue

            case .awaitingHostKey:
                // Wait for user to approve or reject host key via MonitorStore.
                supervisorTask = nil
                return

            case .fatalFailure(let message):
                continuation.yield(.stateChanged(.failed(message)))
                supervisorTask = nil
                return

            case .disconnected(let reason):
                let (attempt, delaySeconds) = backoff.nextDelay()
                continuation.yield(.stateChanged(.reconnecting(
                    attempt: attempt,
                    nextRetrySeconds: delaySeconds,
                    lastError: reason
                )))
                do {
                    try await Task.sleep(for: .seconds(delaySeconds))
                } catch {
                    return
                }
                if isStopped || isPaused || Task.isCancelled {
                    return
                }
                activeGen = generation
            }
        }
    }

    // MARK: - Single Connection Attempt

    private func runSingleAttempt(
        expectedGeneration: UInt64,
        suppressConnectingState: Bool
    ) async -> RunOutcome {
        guard !isStopped && !isPaused && !processBox.isTerminated else {
            return .stoppedOrPaused
        }

        if backoff.attempt == 0 && !suppressConnectingState && !reloadPending {
            continuation.yield(.stateChanged(.connecting))
        }

        // 1. Validate key file existence early for crisp error feedback.
        if case .keyFile(let rawPath) = config.authMethod {
            let expanded = SSHCommandBuilder.expandTilde(rawPath.trimmingCharacters(in: .whitespacesAndNewlines))
            if expanded.isEmpty || !FileManager.default.fileExists(atPath: expanded) {
                return .fatalFailure("私钥文件不存在：\(rawPath)")
            }
        }

        // 1.5 Materialize app-managed Ed25519 private key file (0600) when using `.managedKey`.
        var managedKeyPath: String?
        if case .managedKey = config.authMethod {
            do {
                managedKeyPath = try managedKeyManager.materializePrivateKeyFile()
            } catch {
                return .fatalFailure(error.localizedDescription)
            }
        }

        // 2. Load password & prepare AskPassHelper when using Keychain password auth.
        var askPassHelper: AskPassHelper?
        if case .password = config.authMethod {
            let storedPassword: String?
            do {
                storedPassword = try keychainStore.loadPassword(for: config.id)
            } catch {
                return .fatalFailure("读取钥匙串密码失败：\(error.localizedDescription)")
            }
            guard let password = storedPassword, !password.isEmpty else {
                return .fatalFailure("未找到已保存的 SSH 密码，请重新输入")
            }
            do {
                let helper = try AskPassHelper(password: password)
                guard processBox.registerPendingAskPass(helper) else {
                    return .stoppedOrPaused
                }
                askPassHelper = helper
            } catch {
                return .fatalFailure("初始化密码认证失败：\(error.localizedDescription)")
            }
        }

        // 3. Pre-flight Host Key Verification against ~/.ssh/known_hosts.
        let allowPreflightScanFallthrough = SSHCommandBuilder.shouldAllowPreflightKeyscanFallthrough(for: config)
        let verifyHostTarget = config.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? config.effectiveSSHTarget
            : config.host.trimmingCharacters(in: .whitespacesAndNewlines)

        if !verifyHostTarget.isEmpty {
            do {
                let verification = try await hostKeyVerifier.verifyHost(
                    host: verifyHostTarget,
                    port: config.port,
                    serverId: config.id
                )
                guard !isStopped && !isPaused && !Task.isCancelled && !processBox.isTerminated else {
                    askPassHelper?.cleanup()
                    return .stoppedOrPaused
                }
                switch verification {
                case .trusted:
                    break
                case .untrusted(let challenge):
                    askPassHelper?.cleanup()
                    continuation.yield(.stateChanged(.awaitingHostKey(challenge)))
                    return .awaitingHostKey
                case .mismatch(let expected, let actual):
                    askPassHelper?.cleanup()
                    return .fatalFailure("主机密钥不匹配（预期 \(expected)，实际 \(actual.fingerprintSHA256)）")
                case .failed(let reason):
                    if !allowPreflightScanFallthrough {
                        askPassHelper?.cleanup()
                        return .disconnected(reason)
                    }
                    // When ProxyJump or an ~/.ssh/config alias-only entry is used, direct ssh-keyscan
                    // may not resolve or reach the target; continue to /usr/bin/ssh which still
                    // enforces `-o StrictHostKeyChecking=yes`.
                    continuation.yield(.diagnostic("跳过直连主机密钥扫描（由 ssh 原生校验）：\(reason)"))
                }
            } catch {
                if !allowPreflightScanFallthrough {
                    askPassHelper?.cleanup()
                    return .disconnected("主机密钥校验异常：\(error.localizedDescription)")
                }
            }
        }

        // 4. Prepare remote collector script & reset per-session parser delta state.
        let script = scriptProvider.makeCollectorScript(
            intervalSeconds: interval.rawValue,
            includeProcesses: includeProcesses
        )
        await metricsParser.resetState()

        // 5. Launch `/usr/bin/ssh` with non-blocking pipes.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = SSHCommandBuilder.buildArguments(for: config, managedKeyPath: managedKeyPath)
        if let askPassHelper {
            process.environment = askPassHelper.makeEnvironment()
        }

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stderrCollector = BoundedStderrCollector()

        var streamContinuation: AsyncStream<StreamSignal>.Continuation!
        let signalStream = AsyncStream<StreamSignal> { cont in
            streamContinuation = cont
        }
        let signalCont = streamContinuation!

        let stdoutReader = NonBlockingPipeReader(handle: stdoutPipe.fileHandleForReading)
        let stderrReader = NonBlockingPipeReader(handle: stderrPipe.fileHandleForReading)

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            switch stdoutReader.readAvailable() {
            case .data(let chunk):
                signalCont.yield(.stdout(chunk))
            case .wouldBlock:
                break
            case .eofOrClosed:
                handle.readabilityHandler = nil
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            switch stderrReader.readAvailable() {
            case .data(let chunk):
                stderrCollector.append(chunk)
            case .wouldBlock:
                break
            case .eofOrClosed:
                handle.readabilityHandler = nil
            }
        }

        process.terminationHandler = { proc in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil

            let trailingOut = stdoutReader.drainRemaining()
            if !trailingOut.isEmpty {
                signalCont.yield(.stdout(trailingOut))
            }
            let trailingErr = stderrReader.drainRemaining()
            if !trailingErr.isEmpty {
                stderrCollector.append(trailingErr)
            }
            stdoutReader.close()
            stderrReader.close()

            signalCont.yield(.exited(proc.terminationStatus))
            signalCont.finish()
        }

        guard processBox.install(
            process: process,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe,
            stdinPipe: stdinPipe,
            askPassHelper: askPassHelper,
            stdoutReader: stdoutReader,
            stderrReader: stderrReader
        ) else {
            signalCont.finish()
            return .stoppedOrPaused
        }

        let connectStart = ContinuousClock.now
        do {
            try process.run()
        } catch {
            processBox.clearIfMatching(process)
            signalCont.finish()
            return .fatalFailure("无法启动 /usr/bin/ssh：\(error.localizedDescription)")
        }

        // Write the POSIX shell collector script to remote `sh -s` on a background queue and close stdin.
        let scriptPayload = Data((script + "\n").utf8)
        let writeHandle = stdinPipe.fileHandleForWriting
        DispatchQueue.global(qos: .utility).async {
            try? writeHandle.write(contentsOf: scriptPayload)
            try? writeHandle.close()
        }

        // 6. Incrementally consume stdout chunks and parse frames without blocking threads.
        var accumulator = StreamFrameAccumulator(
            staticBeginMarker: scriptProvider.staticBeginMarker,
            staticEndMarker: scriptProvider.staticEndMarker,
            frameBeginMarker: scriptProvider.frameBeginMarker,
            frameEndMarker: scriptProvider.frameEndMarker
        )

        var hasMeasuredLatency = false
        var measuredLatencyMs: Double?
        var hasEstablishedStream = false
        var exitCode: Int32 = 0
        let sshTargetHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? config.effectiveSSHTarget
            : config.host

        for await signal in signalStream {
            if isStopped || isPaused {
                break
            }
            let frames: [StreamFrameAccumulator.ExtractedFrame]
            switch signal {
            case .stdout(let chunk):
                frames = accumulator.append(chunk)
            case .exited(let status):
                exitCode = status
                frames = accumulator.flush()
            }

            for frame in frames {
                if !hasMeasuredLatency {
                    hasMeasuredLatency = true
                    let elapsed = connectStart.duration(to: .now)
                    let ms = Double(elapsed.components.seconds) * 1000.0
                        + Double(elapsed.components.attoseconds) / 1e15
                    let clampedMs = max(0.1, ms)
                    measuredLatencyMs = clampedMs
                    continuation.yield(.latencyMeasured(clampedMs))
                }

                if !hasEstablishedStream {
                    hasEstablishedStream = true
                    backoff.reset()
                    continuation.yield(.stateChanged(.connected))
                    // Password authentication succeeded; delete temp askpass script immediately.
                    askPassHelper?.cleanup()
                }

                switch frame {
                case .staticBlock(let rawStatic):
                    do {
                        let info = try metricsParser.parseStaticHeader(
                            rawStatic,
                            sshTargetHost: sshTargetHost
                        )
                        continuation.yield(.staticInfo(info))
                    } catch {
                        continuation.yield(.diagnostic("静态信息解析失败：\(error.localizedDescription)"))
                    }

                case .metricBlock(let rawFrame):
                    do {
                        let parsed = try await metricsParser.parseMetricFrame(
                            rawFrame,
                            timestamp: Date(),
                            latencyMs: measuredLatencyMs,
                            includeVirtualNetwork: includeVirtualNetwork()
                        )
                        continuation.yield(.metricFrame(parsed))
                    } catch {
                        continuation.yield(.diagnostic("指标帧解析失败：\(error.localizedDescription)"))
                    }
                }
            }
        }

        processBox.clearIfMatching(process)

        if isStopped || isPaused {
            return .stoppedOrPaused
        }

        if reloadPending || generation != expectedGeneration {
            return .reloadRequested
        }

        let stderrText = stderrCollector.string()
        switch SSHStderrClassifier.classify(stderr: stderrText, exitCode: exitCode) {
        case .fatal(let message):
            return .fatalFailure(message)
        case .retryable(let message):
            return .disconnected(message)
        }
    }
}
