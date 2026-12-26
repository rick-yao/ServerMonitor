import Foundation

/// Errors raised when trusting or validating an SSH host key.
enum HostKeyVerifierError: LocalizedError, Equatable, Sendable {
    case invalidPublicKeyLine
    case directoryCreationFailed(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidPublicKeyLine:
            return "主机公钥格式无效，无法写入 known_hosts"
        case .directoryCreationFailed(let detail):
            return "无法创建 ~/.ssh 目录：\(detail)"
        case .writeFailed(let detail):
            return "写入 known_hosts 失败：\(detail)"
        }
    }
}

/// Output captured from a short-lived local subprocess (`/usr/bin/ssh-keygen`, `/usr/bin/ssh-keyscan`).
struct LocalCommandOutput: Sendable {
    let terminationStatus: Int32
    let stdout: String
    let stderr: String
}

/// Verifies remote SSH host keys against `~/.ssh/known_hosts` via `/usr/bin/ssh-keygen`
/// and `/usr/bin/ssh-keyscan`, and appends user-approved public keys safely.
final class HostKeyVerifier: HostKeyVerifying, @unchecked Sendable {
    typealias CommandRunner = @Sendable (
        _ executablePath: String,
        _ arguments: [String],
        _ stdinData: Data?
    ) async throws -> LocalCommandOutput

    static let keyTypePriority: [String] = [
        "ssh-ed25519",
        "ecdsa-sha2-nistp256",
        "ecdsa-sha2-nistp384",
        "ecdsa-sha2-nistp521",
        "ssh-rsa"
    ]

    let sshDirectoryURL: URL
    let knownHostsURL: URL
    private let runCommand: CommandRunner
    private let fileWriteLock = NSLock()

    init(
        sshDirectoryURL: URL? = nil,
        knownHostsURL: URL? = nil,
        commandRunner: CommandRunner? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let resolvedSSHDir = sshDirectoryURL ?? home.appendingPathComponent(".ssh", isDirectory: true)
        let resolvedKnownHosts = knownHostsURL ?? resolvedSSHDir.appendingPathComponent("known_hosts", isDirectory: false)

        self.sshDirectoryURL = resolvedSSHDir
        self.knownHostsURL = resolvedKnownHosts
        self.runCommand = commandRunner ?? Self.defaultRunCommand
    }

    func verifyHost(host: String, port: Int, serverId: UUID) async throws -> HostKeyVerificationResult {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            return .failed("主机地址为空")
        }

        let target = Self.formatKnownHostsTarget(host: trimmedHost, port: port)

        // 1. Check ~/.ssh/known_hosts via `ssh-keygen -F` (natively supports hashed |1|... and [host]:port).
        if FileManager.default.fileExists(atPath: knownHostsURL.path) {
            let lookup = try await runCommand(
                "/usr/bin/ssh-keygen",
                ["-F", target, "-f", knownHostsURL.path],
                nil
            )
            if lookup.terminationStatus == 0 && !Self.extractNonCommentLines(from: lookup.stdout).isEmpty {
                return .trusted
            }
        }

        // 2. Host not found in known_hosts -> fetch its public key via `ssh-keyscan`.
        let scan = try await runCommand(
            "/usr/bin/ssh-keyscan",
            ["-T", "5", "-p", String(port), trimmedHost],
            nil
        )

        guard let selectedLine = Self.selectPreferredPublicKeyLine(from: scan.stdout) else {
            let detail = Self.summarizeKeyscanFailure(stderr: scan.stderr, status: scan.terminationStatus)
            return .failed(detail)
        }

        // 3. Compute SHA-256 fingerprint via `ssh-keygen -lf -`.
        let fpOutput = try await runCommand(
            "/usr/bin/ssh-keygen",
            ["-lf", "-"],
            Data((selectedLine + "\n").utf8)
        )

        guard fpOutput.terminationStatus == 0,
              let parsedFP = Self.parseKeygenFingerprint(from: fpOutput.stdout) else {
            return .failed("无法计算主机公钥 SHA-256 指纹")
        }

        let keyType = Self.extractKeyType(fromPublicKeyLine: selectedLine) ?? parsedFP.algorithm ?? "unknown"
        let challenge = HostKeyChallenge(
            serverId: serverId,
            host: trimmedHost,
            port: port,
            keyType: keyType,
            fingerprintSHA256: parsedFP.fingerprint,
            publicKeyLine: selectedLine
        )
        return .untrusted(challenge)
    }

    func trustHostKey(_ challenge: HostKeyChallenge) async throws {
        let normalizedLine = challenge.publicKeyLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidPublicKeyLine(normalizedLine) else {
            throw HostKeyVerifierError.invalidPublicKeyLine
        }

        try fileWriteLock.withLock {
            let fm = FileManager.default
            if !fm.fileExists(atPath: sshDirectoryURL.path) {
                do {
                    try fm.createDirectory(
                        at: sshDirectoryURL,
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700]
                    )
                } catch {
                    throw HostKeyVerifierError.directoryCreationFailed(error.localizedDescription)
                }
            } else {
                // Best-effort ensure ~/.ssh directory is not group/world writable.
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sshDirectoryURL.path)
            }

            if !fm.fileExists(atPath: knownHostsURL.path) {
                let created = fm.createFile(
                    atPath: knownHostsURL.path,
                    contents: Data(),
                    attributes: [.posixPermissions: 0o600]
                )
                if !created {
                    throw HostKeyVerifierError.writeFailed("无法创建 \(knownHostsURL.path)")
                }
            }

            do {
                let existingData = try Data(contentsOf: knownHostsURL)
                var toAppend = Data()
                if let lastByte = existingData.last, lastByte != UInt8(ascii: "\n") {
                    toAppend.append(UInt8(ascii: "\n"))
                }
                toAppend.append(Data((normalizedLine + "\n").utf8))

                let handle = try FileHandle(forWritingTo: knownHostsURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: toAppend)
            } catch let error as HostKeyVerifierError {
                throw error
            } catch {
                throw HostKeyVerifierError.writeFailed(error.localizedDescription)
            }
        }
    }

    // MARK: - Pure Parsing Helpers (Unit-Testable)

    /// Formats a host and port as OpenSSH expects for `known_hosts` lookups (`[host]:port` for non-22).
    static func formatKnownHostsTarget(host: String, port: Int) -> String {
        if port == 22 {
            return host
        }
        return "[\(host)]:\(port)"
    }

    /// Extracts non-empty, non-comment lines from `ssh-keygen -F` or `ssh-keyscan` output.
    static func extractNonCommentLines(from output: String) -> [String] {
        output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// Selects the highest-priority valid public key line from `ssh-keyscan` stdout.
    static func selectPreferredPublicKeyLine(from keyscanOutput: String) -> String? {
        let candidates = extractNonCommentLines(from: keyscanOutput)
            .filter { isValidPublicKeyLine($0) }
        guard !candidates.isEmpty else { return nil }

        for preferredType in keyTypePriority {
            if let match = candidates.first(where: { extractKeyType(fromPublicKeyLine: $0) == preferredType }) {
                return match
            }
        }
        return candidates.first
    }

    /// Validates that a `known_hosts` public key line is a single line with at least 3 whitespace-separated fields.
    static func isValidPublicKeyLine(_ line: String) -> Bool {
        guard !line.isEmpty,
              !line.contains("\n"),
              !line.contains("\r"),
              !line.hasPrefix("#") else {
            return false
        }
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        return parts.count >= 3
    }

    /// Extracts the key type field (column 2, e.g. `ssh-ed25519`) from a `known_hosts` line.
    static func extractKeyType(fromPublicKeyLine line: String) -> String? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 3 else { return nil }
        return String(parts[1])
    }

    struct ParsedFingerprint: Equatable, Sendable {
        let bits: Int?
        let fingerprint: String
        let algorithm: String?
    }

    /// Parses `ssh-keygen -lf -` output, e.g. `256 SHA256:abc123... example.com (ED25519)`.
    static func parseKeygenFingerprint(from output: String) -> ParsedFingerprint? {
        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }

            let bits = Int(parts[0])
            let fingerprint = String(parts[1])
            guard fingerprint.hasPrefix("SHA256:") || fingerprint.hasPrefix("MD5:") else {
                continue
            }

            var algorithm: String?
            if let last = parts.last, last.hasPrefix("("), last.hasSuffix(")"), last.count > 2 {
                algorithm = String(last.dropFirst().dropLast())
            }
            return ParsedFingerprint(bits: bits, fingerprint: fingerprint, algorithm: algorithm)
        }
        return nil
    }

    static func summarizeKeyscanFailure(stderr: String, status: Int32) -> String {
        let lower = stderr.lowercased()
        if lower.contains("nodename nor servname") || lower.contains("name or service not known") || lower.contains("could not resolve") {
            return "无法解析主机名"
        }
        if lower.contains("connection refused") {
            return "连接被拒绝，无法获取主机密钥"
        }
        if lower.contains("timed out") || lower.contains("timeout") {
            return "获取主机密钥超时"
        }
        if lower.contains("no route to host") || lower.contains("network is unreachable") {
            return "网络不可达，无法获取主机密钥"
        }
        if status != 0 {
            return "无法获取主机密钥（连接超时或主机不可达）"
        }
        return "未从远程主机获取到有效 SSH 公钥"
    }

    // MARK: - Non-Blocking Subprocess Runner

    private final class LockedDataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.withLock { data.append(chunk) }
        }

        func snapshot() -> Data {
            lock.withLock { data }
        }
    }

    static func defaultRunCommand(
        executablePath: String,
        arguments: [String],
        stdinData: Data?
    ) async throws -> LocalCommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let stdinPipe: Pipe?
                if stdinData != nil {
                    let pipe = Pipe()
                    process.standardInput = pipe
                    stdinPipe = pipe
                } else {
                    process.standardInput = FileHandle.nullDevice
                    stdinPipe = nil
                }

                let stdoutBox = LockedDataBox()
                let stderrBox = LockedDataBox()

                let stdoutReader = NonBlockingPipeReader(handle: stdoutPipe.fileHandleForReading)
                let stderrReader = NonBlockingPipeReader(handle: stderrPipe.fileHandleForReading)

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    switch stdoutReader.readAvailable() {
                    case .data(let chunk):
                        stdoutBox.append(chunk)
                    case .wouldBlock:
                        break
                    case .eofOrClosed:
                        handle.readabilityHandler = nil
                    }
                }

                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    switch stderrReader.readAvailable() {
                    case .data(let chunk):
                        stderrBox.append(chunk)
                    case .wouldBlock:
                        break
                    case .eofOrClosed:
                        handle.readabilityHandler = nil
                    }
                }

                process.terminationHandler = { proc in
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    let remainingOut = stdoutReader.drainRemaining()
                    if !remainingOut.isEmpty {
                        stdoutBox.append(remainingOut)
                    }
                    let remainingErr = stderrReader.drainRemaining()
                    if !remainingErr.isEmpty {
                        stderrBox.append(remainingErr)
                    }
                    stdoutReader.close()
                    stderrReader.close()

                    let output = LocalCommandOutput(
                        terminationStatus: proc.terminationStatus,
                        stdout: String(decoding: stdoutBox.snapshot(), as: UTF8.self),
                        stderr: String(decoding: stderrBox.snapshot(), as: UTF8.self)
                    )
                    continuation.resume(returning: output)
                }

                do {
                    try process.run()
                    if let stdinData, let stdinPipe {
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    if let stdinPipe {
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }
}
