import Darwin
import Foundation

// MARK: - SSH Command Builder (macOS /usr/bin/ssh)

enum SSHControlMasterMode: Sendable {
    case none
    case master(socketPath: String)
    case slave(socketPath: String)
}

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

    /// Generates a short, private Unix domain socket path (< 96 bytes for macOS `sockaddr_un.sun_path`).
    static func makeControlSocketPath(serverId: UUID) -> String {
        let shortId = serverId.uuidString.replacingOccurrences(of: "-", with: "").prefix(10)
        let pid = getpid()
        let filename = "sm-\(pid)-\(shortId).sock"
        let tmpDir = NSTemporaryDirectory()
        let candidate = (tmpDir as NSString).appendingPathComponent(filename)
        if candidate.utf8.count < 96 {
            return candidate
        }
        return "/tmp/sm-\(getuid())-\(pid)-\(shortId).sock"
    }

    static func buildArguments(
        for config: ServerConfig,
        managedKeyPath: String? = nil,
        controlMasterMode: SSHControlMasterMode = .none,
        remoteCommand: String = "sh -s",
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

        switch controlMasterMode {
        case .none:
            break
        case .master(let socketPath):
            args.append(contentsOf: [
                "-o", "ControlMaster=auto",
                "-o", "ControlPath=\(socketPath)",
                "-o", "ControlPersist=no"
            ])
        case .slave(let socketPath):
            args.append(contentsOf: [
                "-o", "ControlMaster=no",
                "-o", "ControlPath=\(socketPath)",
                "-o", "ControlPersist=no",
                "-o", "BatchMode=yes"
            ])
        }

        let trimmedAlias = config.sshConfigAlias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProxyJump = config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let target: String
        switch config.authMethod {
        case .sshConfig:
            if case .slave = controlMasterMode {
                // BatchMode=yes already added
            } else {
                args.append(contentsOf: ["-o", "BatchMode=yes"])
            }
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
            if case .slave = controlMasterMode {
                // BatchMode=yes already added
            } else {
                args.append(contentsOf: ["-o", "BatchMode=yes"])
            }
            let destinationHost = trimmedHost.isEmpty ? trimmedAlias : trimmedHost
            target = trimmedUser.isEmpty ? destinationHost : "\(trimmedUser)@\(destinationHost)"

        case .managedKey:
            if let managedKeyPath, !managedKeyPath.isEmpty {
                args.append(contentsOf: ["-i", managedKeyPath, "-o", "IdentitiesOnly=yes"])
            }
            if case .slave = controlMasterMode {
                // BatchMode=yes already added
            } else {
                args.append(contentsOf: ["-o", "BatchMode=yes"])
            }
            let destinationHost = trimmedHost.isEmpty ? trimmedAlias : trimmedHost
            target = trimmedUser.isEmpty ? destinationHost : "\(trimmedUser)@\(destinationHost)"

        case .password:
            if case .slave = controlMasterMode {
                // Reusing existing ControlMaster socket — no password prompt needed
            } else {
                args.append(contentsOf: [
                    "-o", "BatchMode=no",
                    "-o", "NumberOfPasswordPrompts=1",
                    "-o", "PreferredAuthentications=password,keyboard-interactive",
                    "-o", "PubkeyAuthentication=no"
                ])
            }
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
        args.append(remoteCommand)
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

    private let config: ServerConfig
    private let keychainStore: any KeychainStoring
    private let managedKeyManager: any ManagedSSHKeyManaging
    private let controlSocketPath: String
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
        self.config = config
        self.keychainStore = keychainStore
        self.managedKeyManager = managedKeyManager
        self.controlSocketPath = SSHCommandBuilder.makeControlSocketPath(serverId: config.id)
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
            controlSocketPath: self.controlSocketPath,
            processBox: self.processBox,
            continuation: capturedContinuation
        )
    }

    deinit {
        processBox.terminateSynchronously(waitForSigkill: false)
        unlink(controlSocketPath)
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
        unlink(controlSocketPath)
    }

    /// Synchronously kills any running `/usr/bin/ssh` child process, unlinks any ephemeral
    /// `AskPassHelper` script, and closes the event stream without awaiting an async `Task`.
    /// Intended for `NSApplicationDelegate.applicationWillTerminate`.
    func terminateImmediately() {
        processBox.terminateSynchronously(waitForSigkill: true)
        unlink(controlSocketPath)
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
        unlink(controlSocketPath)
    }

    func resume() async {
        await controller.resume()
    }

    // MARK: - Multiplexed Container Control, Inspect & Live Logs

    func executeContainerAction(
        _ action: ContainerAction,
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerEntry? {
        let script = try ContainerCommandBuilder.makeActionAndRefreshCommand(
            runtime: runtime,
            action: action,
            containerId: containerId
        )
        let result = try await runMultiplexedScript(script, timeoutSeconds: 30.0)
        guard result.exitCode == 0 else {
            let errText = String(decoding: result.stderr, as: UTF8.self)
            throw ContainerControlError.commandFailed(errText)
        }
        let outText = String(decoding: result.stdout, as: UTF8.self)
        return ContainerCommandBuilder.parseSinglePSRow(outText)
    }

    func inspectContainer(
        containerId: String,
        runtime: ContainerRuntimeKind?
    ) async throws -> ContainerInspectInfo {
        let script = try ContainerCommandBuilder.makeInspectCommand(
            runtime: runtime,
            containerId: containerId
        )
        let result = try await runMultiplexedScript(script, timeoutSeconds: 15.0)
        guard result.exitCode == 0 else {
            let errText = String(decoding: result.stderr, as: UTF8.self)
            throw ContainerControlError.commandFailed(errText)
        }
        return try ContainerInspectInfo.parseInspectJSON(result.stdout, runtime: runtime ?? .docker)
    }

    func streamContainerLogs(
        containerId: String,
        runtime: ContainerRuntimeKind?,
        tailLines: Int,
        timestamps: Bool
    ) async throws -> AsyncThrowingStream<Data, Error> {
        let remoteCommand = try ContainerCommandBuilder.makeLogsCommand(
            runtime: runtime,
            containerId: containerId,
            tailLines: tailLines,
            timestamps: timestamps
        )
        let useControlSocket = FileManager.default.fileExists(atPath: controlSocketPath)
        let (args, askPassHelper) = try prepareSSHInvocation(
            useControlSocket: useControlSocket,
            remoteCommand: remoteCommand
        )

        final class StdinShutdownGuard: @unchecked Sendable {
            private let lock = NSLock()
            private let handle: FileHandle
            private var closed = false

            init(handle: FileHandle) {
                self.handle = handle
            }

            func signalShutdownAndClose() {
                let shouldSignal = lock.withLock { () -> Bool in
                    guard !closed else { return false }
                    closed = true
                    return true
                }
                guard shouldSignal else { return }
                // Sending `\n` + EOF immediately wakes the remote `IFS= read -r _ <&3` watchdog
                // so `docker/podman logs --follow` is terminated cleanly even on quiet containers.
                try? handle.write(contentsOf: Data([0x0A]))
                try? handle.close()
            }

            func closeOnly() {
                let shouldClose = lock.withLock { () -> Bool in
                    guard !closed else { return false }
                    closed = true
                    return true
                }
                guard shouldClose else { return }
                try? handle.close()
            }
        }

        return AsyncThrowingStream { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            proc.arguments = args
            if let askPassHelper {
                proc.environment = askPassHelper.makeEnvironment()
            }

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardInput = stdinPipe
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe

            // Keep stdin OPEN for the entire lifetime of the log stream so the remote fd-3
            // watchdog only triggers when the stream terminates or the SSH connection drops.
            let stdinGuard = StdinShutdownGuard(handle: stdinPipe.fileHandleForWriting)
            let stdoutReader = NonBlockingPipeReader(handle: stdoutPipe.fileHandleForReading)
            let stderrReader = NonBlockingPipeReader(handle: stderrPipe.fileHandleForReading)
            let stderrCollector = BoundedStderrCollector(limitBytes: 8 * 1024)

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                switch stdoutReader.readAvailable() {
                case .data(let chunk):
                    askPassHelper?.cleanup()
                    continuation.yield(chunk)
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

            proc.terminationHandler = { finished in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                let trailing = stdoutReader.drainRemaining()
                if !trailing.isEmpty {
                    continuation.yield(trailing)
                }
                let trailingErr = stderrReader.drainRemaining()
                if !trailingErr.isEmpty {
                    stderrCollector.append(trailingErr)
                }
                stdoutReader.close()
                stderrReader.close()
                stdinGuard.closeOnly()
                askPassHelper?.cleanup()

                if finished.terminationStatus != 0 && finished.terminationReason == .exit {
                    let msg = stderrCollector.string().trimmingCharacters(in: .whitespacesAndNewlines)
                    if !msg.isEmpty {
                        continuation.finish(throwing: ContainerControlError.commandFailed(msg))
                        return
                    }
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                stdoutReader.close()
                stderrReader.close()
                askPassHelper?.cleanup()
                // Signal remote watchdog first on a utility queue so we never block the caller,
                // then enforce local ssh termination shortly after if it has not already exited.
                DispatchQueue.global(qos: .utility).async {
                    stdinGuard.signalShutdownAndClose()
                }
                if proc.isRunning {
                    let pid = proc.processIdentifier
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
                        if proc.isRunning {
                            proc.terminate()
                        }
                    }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.65) {
                        if proc.isRunning {
                            _ = kill(pid, SIGKILL)
                        }
                    }
                }
            }

            do {
                try proc.run()
            } catch {
                stdoutReader.close()
                stderrReader.close()
                stdinGuard.closeOnly()
                askPassHelper?.cleanup()
                continuation.finish(throwing: ContainerControlError.commandFailed(error.localizedDescription))
            }
        }
    }

    private func prepareSSHInvocation(
        useControlSocket: Bool,
        remoteCommand: String = "sh -s"
    ) throws -> (arguments: [String], askPass: AskPassHelper?) {
        var managedKeyPath: String?
        if case .managedKey = config.authMethod {
            managedKeyPath = try managedKeyManager.materializePrivateKeyFile()
        }

        if useControlSocket {
            let args = SSHCommandBuilder.buildArguments(
                for: config,
                managedKeyPath: managedKeyPath,
                controlMasterMode: .slave(socketPath: controlSocketPath),
                remoteCommand: remoteCommand
            )
            return (args, nil)
        }

        var askPass: AskPassHelper?
        if case .password = config.authMethod {
            if let password = try keychainStore.loadPassword(for: config.id), !password.isEmpty {
                askPass = try AskPassHelper(password: password)
            }
        }
        let args = SSHCommandBuilder.buildArguments(
            for: config,
            managedKeyPath: managedKeyPath,
            controlMasterMode: .none,
            remoteCommand: remoteCommand
        )
        return (args, askPass)
    }

    private func runMultiplexedScript(
        _ script: String,
        timeoutSeconds: Double
    ) async throws -> (stdout: Data, stderr: Data, exitCode: Int32) {
        let hasSocket = FileManager.default.fileExists(atPath: controlSocketPath)
        if hasSocket {
            let (slaveArgs, _) = try prepareSSHInvocation(useControlSocket: true)
            let result = try await Self.runOneShotSSH(
                arguments: slaveArgs,
                environment: nil,
                script: script,
                timeoutSeconds: timeoutSeconds
            )
            // Exit 255 indicates SSH transport/mux failure (e.g. remote MaxSessions 1); seamlessly fall back to direct ssh.
            if result.exitCode != 255 {
                return result
            }
        }

        let (directArgs, askPass) = try prepareSSHInvocation(useControlSocket: false)
        defer { askPass?.cleanup() }
        return try await Self.runOneShotSSH(
            arguments: directArgs,
            environment: askPass?.makeEnvironment(),
            script: script,
            timeoutSeconds: timeoutSeconds
        )
    }

    private static func runOneShotSSH(
        arguments: [String],
        environment: [String: String]?,
        script: String,
        timeoutSeconds: Double
    ) async throws -> (stdout: Data, stderr: Data, exitCode: Int32) {
        final class ProcessCancelGuard: @unchecked Sendable {
            private let lock = NSLock()
            private var process: Process?
            private var cancelled = false

            func install(_ proc: Process) -> Bool {
                lock.withLock {
                    if cancelled { return false }
                    process = proc
                    return true
                }
            }

            func clear() {
                lock.withLock { process = nil }
            }

            func cancel() {
                let proc: Process? = lock.withLock {
                    cancelled = true
                    let p = process
                    process = nil
                    return p
                }
                guard let proc, proc.isRunning else { return }
                proc.terminate()
                let pid = proc.processIdentifier
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
                    if proc.isRunning {
                        _ = kill(pid, SIGKILL)
                    }
                }
            }
        }

        let cancelGuard = ProcessCancelGuard()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    final class Box: @unchecked Sendable {
                        var stdout = Data()
                        var stderr = Data()
                    }
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                    proc.arguments = arguments
                    if let environment {
                        proc.environment = environment
                    }
                    let stdinPipe = Pipe()
                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    proc.standardInput = stdinPipe
                    proc.standardOutput = outPipe
                    proc.standardError = errPipe

                    guard cancelGuard.install(proc) else {
                        try? stdinPipe.fileHandleForWriting.close()
                        try? outPipe.fileHandleForReading.close()
                        try? errPipe.fileHandleForReading.close()
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    let exited = DispatchSemaphore(value: 0)
                    proc.terminationHandler = { _ in exited.signal() }

                    do {
                        try proc.run()
                    } catch {
                        cancelGuard.clear()
                        proc.terminationHandler = nil
                        continuation.resume(throwing: ContainerControlError.commandFailed(error.localizedDescription))
                        return
                    }

                    let payload = Data((script + "\n").utf8)
                    let inHandle = stdinPipe.fileHandleForWriting
                    DispatchQueue.global(qos: .utility).async {
                        try? inHandle.write(contentsOf: payload)
                        try? inHandle.close()
                    }

                    let box = Box()
                    let group = DispatchGroup()
                    let outHandle = outPipe.fileHandleForReading
                    let errHandle = errPipe.fileHandleForReading

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        box.stdout = outHandle.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        box.stderr = errHandle.readDataToEndOfFile()
                        group.leave()
                    }

                    if exited.wait(timeout: .now() + timeoutSeconds) == .timedOut {
                        if proc.isRunning {
                            proc.terminate()
                        }
                        if exited.wait(timeout: .now() + 0.25) == .timedOut, proc.isRunning {
                            _ = kill(proc.processIdentifier, SIGKILL)
                        }
                        cancelGuard.clear()
                        try? outHandle.close()
                        try? errHandle.close()
                        continuation.resume(throwing: ContainerControlError.commandFailed("远程容器命令执行超时"))
                        return
                    }

                    cancelGuard.clear()
                    _ = group.wait(timeout: .now() + 1.0)
                    try? outHandle.close()
                    try? errHandle.close()
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(returning: (box.stdout, box.stderr, proc.terminationStatus))
                    }
                }
            }
        } onCancel: {
            cancelGuard.cancel()
        }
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
    private let controlSocketPath: String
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
        controlSocketPath: String,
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
        self.controlSocketPath = controlSocketPath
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

        // 5. Launch `/usr/bin/ssh` with ControlMaster multiplexing and non-blocking pipes.
        unlink(controlSocketPath)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = SSHCommandBuilder.buildArguments(
            for: config,
            managedKeyPath: managedKeyPath,
            controlMasterMode: .master(socketPath: controlSocketPath)
        )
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
