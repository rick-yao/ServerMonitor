import Foundation
import Testing
@testable import ServerMonitor

@Suite("SSHTransportTests")
struct SSHTransportTests {
    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sm-ssh-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - SSHConfigParser Tests

    @Test("Parses hosts, defaults HostName to alias, expands tilde, skips wildcards and Match blocks")
    func parsesSSHConfigWithWildcardsAndDirectives() throws {
        let tmpDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let configContent = """
        # Global comment
        Host prod-web
            HostName 10.20.30.40
            User deploy
            Port 2222
            IdentityFile ~/.ssh/id_ed25519_prod
            ProxyJump bastion.example.com

        Host db-primary db-replica *.internal !db-blocked ?-tmp
            User postgres
            Port=5432
            IdentityFile = "~/keys/db_key"

        Host *
            User fallback-should-not-override
            Port 9999
            ServerAliveInterval 60

        Match host *.corp.local
            User match-user

        Host bare-host
            User ubuntu
        """

        let configURL = tmpDir.appendingPathComponent("config")
        try configContent.write(to: configURL, atomically: true, encoding: .utf8)

        let parser = SSHConfigParser(
            configURL: configURL,
            sshDirectoryURL: tmpDir,
            homeDirectoryPath: "/Users/tester"
        )
        let hosts = try parser.discoverHosts()

        #expect(hosts.count == 4)
        #expect(hosts.map(\.alias) == ["prod-web", "db-primary", "db-replica", "bare-host"])

        let prod = hosts[0]
        #expect(prod.hostName == "10.20.30.40")
        #expect(prod.user == "deploy")
        #expect(prod.port == 2222)
        #expect(prod.identityFile == "/Users/tester/.ssh/id_ed25519_prod")
        #expect(prod.proxyJump == "bastion.example.com")

        let dbPrimary = hosts[1]
        #expect(dbPrimary.hostName == "db-primary")
        #expect(dbPrimary.user == "postgres")
        #expect(dbPrimary.port == 5432)
        #expect(dbPrimary.identityFile == "/Users/tester/keys/db_key")
        #expect(dbPrimary.proxyJump == nil)

        let dbReplica = hosts[2]
        #expect(dbReplica.hostName == "db-replica")
        #expect(dbReplica.user == "postgres")
        #expect(dbReplica.port == 5432)

        let bare = hosts[3]
        #expect(bare.hostName == "bare-host")
        #expect(bare.user == "ubuntu")
        #expect(bare.port == nil)
    }

    @Test("Recursively resolves relative Include globs and prevents include cycles")
    func parsesRecursiveIncludeGlobsWithCycleProtection() throws {
        let tmpDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let confD = tmpDir.appendingPathComponent("config.d", isDirectory: true)
        let nestedDir = confD.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let rootConfig = """
        Include config.d/*.conf

        Host root-node
            HostName 192.168.1.10
            User root
        """

        let incA = """
        Include config.d/nested/*.conf
        # Cycle back to root config must not loop forever
        Include config

        Host edge-01
            HostName 203.0.113.10
            User ops
            Port 2200
            ProxyJump jump-gw
        """

        let incNested = """
        Host gpu-worker
            HostName 10.0.5.9
            User mlops
            IdentityFile ~/.ssh/ml_key
        """

        let configURL = tmpDir.appendingPathComponent("config")
        try rootConfig.write(to: configURL, atomically: true, encoding: .utf8)
        try incA.write(to: confD.appendingPathComponent("10-edge.conf"), atomically: true, encoding: .utf8)
        try incNested.write(to: nestedDir.appendingPathComponent("20-gpu.conf"), atomically: true, encoding: .utf8)

        let parser = SSHConfigParser(
            configURL: configURL,
            sshDirectoryURL: tmpDir,
            homeDirectoryPath: "/Users/tester"
        )
        let hosts = try parser.discoverHosts()

        #expect(hosts.map(\.alias) == ["gpu-worker", "edge-01", "root-node"])
        #expect(hosts[0].identityFile == "/Users/tester/.ssh/ml_key")
        #expect(hosts[1].port == 2200)
        #expect(hosts[1].proxyJump == "jump-gw")
        #expect(hosts[2].hostName == "192.168.1.10")
    }

    @Test("Returns empty list when ~/.ssh/config does not exist")
    func missingSSHConfigReturnsEmpty() throws {
        let tmpDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let missingURL = tmpDir.appendingPathComponent("does-not-exist")
        let parser = SSHConfigParser(configURL: missingURL, sshDirectoryURL: tmpDir)
        let hosts = try parser.discoverHosts()
        #expect(hosts.isEmpty)
    }

    // MARK: - ServerConfigStore Tests

    @Test("Round-trips ServerConfig array atomically in a temporary directory")
    func serverConfigStoreRoundTrip() throws {
        let tmpDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let storeURL = tmpDir
            .appendingPathComponent("NestedAppSupport", isDirectory: true)
            .appendingPathComponent("servers.json")
        let store = ServerConfigStore(fileURL: storeURL)

        // Initially missing file returns empty array.
        #expect(try store.loadServers().isEmpty)

        let s1 = ServerConfig(
            name: "东京 VPS",
            group: "生产环境",
            host: "203.0.113.10",
            port: 2222,
            username: "deploy",
            authMethod: .keyFile(path: "~/.ssh/id_ed25519"),
            proxyJump: "bastion",
            sshConfigAlias: "tokyo-vps",
            notes: "Debian 12",
            isEnabled: true,
            sortOrder: 0
        )
        let s2 = ServerConfig(
            name: "测试机",
            group: "测试环境",
            host: "10.0.0.50",
            port: 22,
            username: "ubuntu",
            authMethod: .password,
            proxyJump: nil,
            sshConfigAlias: nil,
            notes: "",
            isEnabled: false,
            sortOrder: 1
        )
        let s3 = ServerConfig(
            name: "默认配置机",
            group: "SSH 导入",
            host: "192.168.1.20",
            port: 22,
            username: "root",
            authMethod: .sshConfig,
            sshConfigAlias: "home-lab",
            sortOrder: 2
        )

        try store.saveServers([s1, s2, s3])
        #expect(FileManager.default.fileExists(atPath: storeURL.path))

        let loaded = try store.loadServers()
        #expect(loaded == [s1, s2, s3])

        // Overwrite with updated list
        try store.saveServers([s2])
        let reloaded = try store.loadServers()
        #expect(reloaded == [s2])
    }

    // MARK: - HostKeyVerifier Tests

    @Test("Formats known_hosts target and selects preferred key type from keyscan output")
    func hostKeyParsingHelpers() {
        #expect(HostKeyVerifier.formatKnownHostsTarget(host: "10.0.0.1", port: 22) == "10.0.0.1")
        #expect(HostKeyVerifier.formatKnownHostsTarget(host: "10.0.0.1", port: 2222) == "[10.0.0.1]:2222")

        let keyscanStdout = """
        # 10.0.0.1:22 SSH-2.0-OpenSSH_9.2p1 Debian-2
        10.0.0.1 ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQCtestRsaKey
        # 10.0.0.1:22 SSH-2.0-OpenSSH_9.2p1 Debian-2
        10.0.0.1 ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYtestEcdsa
        10.0.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestEd25519KeyMaterial
        """

        let preferred = HostKeyVerifier.selectPreferredPublicKeyLine(from: keyscanStdout)
        #expect(preferred == "10.0.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestEd25519KeyMaterial")
        #expect(HostKeyVerifier.extractKeyType(fromPublicKeyLine: preferred!) == "ssh-ed25519")

        let fpOutput = "256 SHA256:nThbg6kXUpJWGl7E1IGOCspRomTxdCARLviKw6E5SY8 10.0.0.1 (ED25519)\n"
        let parsed = HostKeyVerifier.parseKeygenFingerprint(from: fpOutput)
        #expect(parsed?.bits == 256)
        #expect(parsed?.fingerprint == "SHA256:nThbg6kXUpJWGl7E1IGOCspRomTxdCARLviKw6E5SY8")
        #expect(parsed?.algorithm == "ED25519")
    }

    @Test("Verifies trusted vs untrusted host keys and appends approved key safely to known_hosts")
    func hostKeyVerificationAndTrustFlow() async throws {
        let tmpDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sshDir = tmpDir.appendingPathComponent(".ssh", isDirectory: true)
        let knownHosts = sshDir.appendingPathComponent("known_hosts", isDirectory: false)
        let serverId = UUID()

        let mockKeyLine = "[example.org]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockKeyData12345"
        let mockFP = "SHA256:MockFingerprintValue1234567890"

        let verifier = HostKeyVerifier(
            sshDirectoryURL: sshDir,
            knownHostsURL: knownHosts
        ) { executable, arguments, _ in
            if executable == "/usr/bin/ssh-keygen" && arguments.first == "-F" {
                if let content = try? String(contentsOf: knownHosts, encoding: .utf8),
                   content.contains("[example.org]:2222") {
                    return LocalCommandOutput(
                        terminationStatus: 0,
                        stdout: "# Host [example.org]:2222 found: line 1\n\(mockKeyLine)\n",
                        stderr: ""
                    )
                }
                return LocalCommandOutput(terminationStatus: 1, stdout: "", stderr: "")
            }
            if executable == "/usr/bin/ssh-keyscan" {
                return LocalCommandOutput(
                    terminationStatus: 0,
                    stdout: "# example.org:2222 SSH-2.0-OpenSSH_9.6\n\(mockKeyLine)\n",
                    stderr: ""
                )
            }
            if executable == "/usr/bin/ssh-keygen" && arguments == ["-lf", "-"] {
                return LocalCommandOutput(
                    terminationStatus: 0,
                    stdout: "256 \(mockFP) [example.org]:2222 (ED25519)\n",
                    stderr: ""
                )
            }
            return LocalCommandOutput(terminationStatus: 1, stdout: "", stderr: "unexpected command")
        }

        // 1. Unknown host yields .untrusted(HostKeyChallenge)
        let initialResult = try await verifier.verifyHost(host: "example.org", port: 2222, serverId: serverId)
        guard case .untrusted(let challenge) = initialResult else {
            Issue.record("Expected .untrusted, got \(initialResult)")
            return
        }
        #expect(challenge.serverId == serverId)
        #expect(challenge.host == "example.org")
        #expect(challenge.port == 2222)
        #expect(challenge.keyType == "ssh-ed25519")
        #expect(challenge.fingerprintSHA256 == mockFP)
        #expect(challenge.publicKeyLine == mockKeyLine)

        // 2. Trusting the key creates ~/.ssh (0700) and appends the line to known_hosts
        try await verifier.trustHostKey(challenge)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: sshDir.path)
        let posixPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(posixPerms == 0o700)

        let storedKnownHosts = try String(contentsOf: knownHosts, encoding: .utf8)
        #expect(storedKnownHosts == mockKeyLine + "\n")

        // 3. Subsequent verification finds the entry and returns .trusted
        let afterTrust = try await verifier.verifyHost(host: "example.org", port: 2222, serverId: serverId)
        #expect(afterTrust == .trusted)

        // 4. Rejects malicious multi-line injection
        let malicious = HostKeyChallenge(
            serverId: serverId,
            host: "evil.test",
            port: 22,
            keyType: "ssh-ed25519",
            fingerprintSHA256: "SHA256:bad",
            publicKeyLine: "evil.test ssh-ed25519 AAA\nsecond-line ssh-ed25519 BBB"
        )
        await #expect(throws: HostKeyVerifierError.invalidPublicKeyLine) {
            try await verifier.trustHostKey(malicious)
        }
    }

    // MARK: - AskPassHelper Tests

    @Test("Creates 0700 askpass script without plaintext password on disk and deletes on cleanup")
    func askPassHelperSecurityAndCleanup() throws {
        let tmpDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let secret = "S3cr3t-Passw0rd!@#"
        let helper = try AskPassHelper(password: secret, temporaryDirectory: tmpDir)

        let scriptPath = helper.scriptURL.path
        #expect(FileManager.default.fileExists(atPath: scriptPath))

        let attrs = try FileManager.default.attributesOfItem(atPath: scriptPath)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o700)

        // Password must NEVER appear inside the script file on disk.
        let onDiskScript = try String(contentsOf: helper.scriptURL, encoding: .utf8)
        #expect(!onDiskScript.contains(secret))
        #expect(onDiskScript.contains(AskPassHelper.secretEnvVarName))

        let env = helper.makeEnvironment(base: [:])
        #expect(env["SSH_ASKPASS"] == scriptPath)
        #expect(env["SSH_ASKPASS_REQUIRE"] == "force")
        #expect(env["DISPLAY"] == ":0")
        #expect(env[AskPassHelper.secretEnvVarName] == secret)

        helper.cleanup()
        #expect(!FileManager.default.fileExists(atPath: scriptPath))
        // Idempotent second cleanup
        helper.cleanup()
    }

    // MARK: - Reconnect Backoff, Frame Accumulator & SSH Command Builder Tests

    @Test("ReconnectBackoff follows 2s, 4s, 8s, 16s, 30s cap and resets cleanly")
    func reconnectBackoffSequence() {
        var backoff = ReconnectBackoff(initialSeconds: 2, maxSeconds: 30)

        let expected = [(1, 2), (2, 4), (3, 8), (4, 16), (5, 30), (6, 30), (7, 30)]
        for (expAttempt, expSeconds) in expected {
            let next = backoff.nextDelay()
            #expect(next.attempt == expAttempt)
            #expect(next.seconds == expSeconds)
        }

        // Large attempt must not overflow
        #expect(backoff.delay(forAttempt: 100) == 30)

        backoff.reset()
        #expect(backoff.attempt == 0)
        let afterReset = backoff.nextDelay()
        #expect(afterReset.attempt == 1)
        #expect(afterReset.seconds == 2)
    }

    @Test("StreamFrameAccumulator extracts frames across split chunks, CRLF, and banner noise")
    func streamFrameAccumulatorHandlesChunkBoundaries() throws {
        var acc = StreamFrameAccumulator()

        let fullStream = """
        Welcome to Debian GNU/Linux 12
        ===SM_STATIC_START===
        ---HOSTNAME---
        prod-01\r
        ===SM_STATIC_END===
        ===SM_FRAME_START===
        ---UPTIME---
        12345.67 89012.34
        ---LABEL---
        中文标签测试
        ===SM_FRAME_END===
        ===SM_FRAME_START===
        ---UPTIME---
        12347.67 89014.34
        ===SM_FRAME_END===
        """

        let bytes = Array(fullStream.utf8)
        var collected: [StreamFrameAccumulator.ExtractedFrame] = []

        // Feed small 7-byte chunks to force splits mid-line and mid-UTF8-character.
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + 7, bytes.count)
            let slice = Data(bytes[offset..<end])
            collected.append(contentsOf: acc.append(slice))
            offset = end
        }
        // Final frame has no trailing newline; flush() handles EOF cleanly.
        collected.append(contentsOf: acc.flush())

        try #require(collected.count == 3)
        #expect(collected[0] == .staticBlock("---HOSTNAME---\nprod-01"))
        #expect(collected[1] == .metricBlock("---UPTIME---\n12345.67 89012.34\n---LABEL---\n中文标签测试"))
        #expect(collected[2] == .metricBlock("---UPTIME---\n12347.67 89014.34"))
    }

    @Test("StreamFrameAccumulator drops oversized newline-free floods without losing subsequent frames")
    func streamFrameAccumulatorCapsOversizedLines() throws {
        var acc = StreamFrameAccumulator(maxBufferBytes: 4096, maxLineBytes: 512)
        // Flood 4 KB with zero newlines — must be discarded cleanly.
        for _ in 0..<16 {
            let frames = acc.append(Data(repeating: 0x41, count: 256))
            #expect(frames.isEmpty)
        }
        // Finish the garbage line with a newline followed immediately by a valid frame.
        let recovery = "\n===SM_FRAME_START===\n---UPTIME---\n99.5 100.0\n===SM_FRAME_END===\n"
        let recovered = acc.append(Data(recovery.utf8))
        try #require(recovered.count == 1)
        #expect(recovered[0] == .metricBlock("---UPTIME---\n99.5 100.0"))
    }

    @Test("SSHCommandBuilder constructs expected arguments for sshConfig, keyFile, password, ProxyJump, and Port")
    func sshCommandBuilderArguments() {
        let aliasConfig = ServerConfig(
            name: "AliasHost",
            host: "10.0.0.1",
            port: 22,
            username: "ops",
            authMethod: .sshConfig,
            proxyJump: nil,
            sshConfigAlias: "prod-alias"
        )
        let aliasArgs = SSHCommandBuilder.buildArguments(for: aliasConfig, homeDirectoryPath: "/Users/tester")
        #expect(aliasArgs.contains("-T"))
        #expect(aliasArgs.contains("StrictHostKeyChecking=yes"))
        #expect(aliasArgs.contains("ConnectTimeout=8"))
        #expect(aliasArgs.contains("ServerAliveInterval=10"))
        #expect(aliasArgs.contains("ServerAliveCountMax=3"))
        #expect(aliasArgs.contains("BatchMode=yes"))
        #expect(!aliasArgs.contains("-p"))
        #expect(aliasArgs.suffix(2) == ["prod-alias", "sh -s"])

        let keyConfig = ServerConfig(
            name: "KeyHost",
            host: "203.0.113.5",
            port: 2222,
            username: "deploy",
            authMethod: .keyFile(path: "~/.ssh/custom_key"),
            proxyJump: "bastion.local"
        )
        let keyArgs = SSHCommandBuilder.buildArguments(for: keyConfig, homeDirectoryPath: "/Users/tester")
        #expect(keyArgs.contains("-i"))
        #expect(keyArgs.contains("/Users/tester/.ssh/custom_key"))
        #expect(keyArgs.contains("BatchMode=yes"))
        #expect(keyArgs.contains("-J"))
        #expect(keyArgs.contains("bastion.local"))
        #expect(keyArgs.contains("-p"))
        #expect(keyArgs.contains("2222"))
        #expect(keyArgs.suffix(2) == ["deploy@203.0.113.5", "sh -s"])

        let passwordConfig = ServerConfig(
            name: "PassHost",
            host: "192.168.1.50",
            port: 2200,
            username: "ubuntu",
            authMethod: .password
        )
        let passArgs = SSHCommandBuilder.buildArguments(for: passwordConfig, homeDirectoryPath: "/Users/tester")
        #expect(passArgs.contains("BatchMode=no"))
        #expect(passArgs.contains("NumberOfPasswordPrompts=1"))
        #expect(passArgs.contains("-p"))
        #expect(passArgs.contains("2200"))
        #expect(passArgs.suffix(2) == ["ubuntu@192.168.1.50", "sh -s"])
    }

    @Test("SSHStderrClassifier maps OpenSSH errors to concise Simplified Chinese classifications")
    func stderrClassification() {
        #expect(
            SSHStderrClassifier.classify(stderr: "Permission denied (publickey,password).", exitCode: 255)
            == .fatal("SSH 认证失败，请检查用户名、私钥或密码")
        )
        #expect(
            SSHStderrClassifier.classify(stderr: "@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@", exitCode: 255)
            == .fatal("主机密钥已变更，请检查 ~/.ssh/known_hosts")
        )
        #expect(
            SSHStderrClassifier.classify(stderr: "ssh: connect to host 10.0.0.1 port 22: Connection refused", exitCode: 255)
            == .retryable("连接被拒绝，请检查端口与 SSH 服务")
        )
        #expect(
            SSHStderrClassifier.classify(stderr: "ssh: connect to host 10.0.0.1 port 22: Operation timed out", exitCode: 255)
            == .retryable("SSH 连接超时")
        )
    }

    @Test("Preflight keyscan fallthrough allows ProxyJump and alias-only sshConfig entries")
    func preflightKeyscanFallthroughRules() {
        let aliasOnly = ServerConfig(
            name: "AliasOnly",
            host: "prod-alias",
            port: 22,
            username: "ops",
            authMethod: .sshConfig,
            proxyJump: nil,
            sshConfigAlias: "prod-alias"
        )
        #expect(SSHCommandBuilder.shouldAllowPreflightKeyscanFallthrough(for: aliasOnly) == true)

        let aliasEmptyHost = ServerConfig(
            name: "AliasEmptyHost",
            host: "",
            port: 22,
            username: "ops",
            authMethod: .sshConfig,
            proxyJump: nil,
            sshConfigAlias: "prod-alias"
        )
        #expect(SSHCommandBuilder.shouldAllowPreflightKeyscanFallthrough(for: aliasEmptyHost) == true)

        let proxyJumpConfig = ServerConfig(
            name: "JumpHost",
            host: "10.0.0.5",
            port: 22,
            username: "ops",
            authMethod: .keyFile(path: "~/.ssh/id_ed25519"),
            proxyJump: "bastion.example.com"
        )
        #expect(SSHCommandBuilder.shouldAllowPreflightKeyscanFallthrough(for: proxyJumpConfig) == true)

        let directIP = ServerConfig(
            name: "DirectIP",
            host: "203.0.113.10",
            port: 22,
            username: "ops",
            authMethod: .sshConfig,
            proxyJump: nil,
            sshConfigAlias: "prod-alias"
        )
        #expect(SSHCommandBuilder.shouldAllowPreflightKeyscanFallthrough(for: directIP) == false)

        let directKey = ServerConfig(
            name: "DirectKey",
            host: "prod-alias",
            port: 22,
            username: "ops",
            authMethod: .keyFile(path: "~/.ssh/id_ed25519"),
            proxyJump: nil,
            sshConfigAlias: "prod-alias"
        )
        #expect(SSHCommandBuilder.shouldAllowPreflightKeyscanFallthrough(for: directKey) == false)
    }

    @Test("terminateImmediately synchronously kills child process, unlinks AskPassHelper, and closes event stream")
    func terminateImmediatelySynchronouslyCleansUpProcessAndAskPass() async throws {
        let tmpDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Verify ActiveProcessBox synchronously terminates a real running child process and unlinks AskPassHelper.
        let box = ActiveProcessBox()
        let askPass = try AskPassHelper(password: "top-secret", temporaryDirectory: tmpDir)
        let askPassPath = askPass.scriptURL.path
        #expect(FileManager.default.fileExists(atPath: askPassPath))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let installed = box.install(
            process: process,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe,
            stdinPipe: stdinPipe,
            askPassHelper: askPass
        )
        #expect(installed == true)

        try process.run()
        #expect(process.isRunning == true)

        // Synchronous termination (as invoked during NSApplicationDelegate.applicationWillTerminate)
        box.terminateSynchronously(waitForSigkill: true)

        #expect(box.isTerminated == true)
        #expect(process.isRunning == false)
        #expect(!FileManager.default.fileExists(atPath: askPassPath))

        // Post-termination registrations must be rejected and immediately cleaned up.
        let lateAskPass = try AskPassHelper(password: "late-secret", temporaryDirectory: tmpDir)
        let latePath = lateAskPass.scriptURL.path
        #expect(box.registerPendingAskPass(lateAskPass) == false)
        #expect(!FileManager.default.fileExists(atPath: latePath))

        // 2. Verify SSHStreamSession.terminateImmediately() synchronously closes its events stream.
        let config = ServerConfig(
            name: "QuitTest",
            host: "127.0.0.1",
            port: 22,
            username: "root",
            authMethod: .sshConfig
        )
        let session = SSHStreamSession(
            config: config,
            initialInterval: .twoSeconds,
            includeProcesses: false,
            scriptProvider: RemoteCollectorScriptProvider(),
            metricsParser: LinuxMetricsParser(),
            keychainStore: StubKeychainStore(),
            hostKeyVerifier: StubHostKeyVerifier()
        )
        session.terminateImmediately()
        await session.start()

        var receivedEvents: [SSHSessionEvent] = []
        for await event in session.events {
            receivedEvents.append(event)
        }
        #expect(receivedEvents.isEmpty)
    }
}
