import Darwin
import Foundation

/// Errors raised while preparing an ephemeral `SSH_ASKPASS` helper script.
enum AskPassHelperError: LocalizedError, Sendable {
    case creationFailed(Int32)
    case writeFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .creationFailed(let code):
            return "无法创建临时认证脚本（errno=\(code)）"
        case .writeFailed(let code):
            return "无法写入临时认证脚本（errno=\(code)）"
        }
    }
}

/// Ephemeral, 0700-permissioned `SSH_ASKPASS` helper for `/usr/bin/ssh` password authentication.
///
/// The password itself is never written to disk: it is passed exclusively to the child `ssh`
/// process via a private environment variable (`SM_SSH_ASKPASS_SECRET`) while the temporary
/// 0700 script simply echoes that environment variable and is unlinked immediately on teardown.
final class AskPassHelper: @unchecked Sendable {
    static let secretEnvVarName = "SM_SSH_ASKPASS_SECRET"

    let scriptURL: URL
    private let password: String
    private let lock = NSLock()
    private var isCleanedUp = false

    init(password: String, temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws {
        self.password = password

        let filename = "sm-askpass-\(UUID().uuidString).sh"
        let url = temporaryDirectory.appendingPathComponent(filename, isDirectory: false)
        self.scriptURL = url

        // Atomically create the file with mode 0700 so it is never readable by other users.
        let fd = url.path.withCString { cPath in
            open(cPath, O_CREAT | O_EXCL | O_WRONLY, S_IRWXU)
        }
        guard fd >= 0 else {
            throw AskPassHelperError.creationFailed(errno)
        }

        let scriptBody = "#!/bin/sh\nprintf '%s\\n' \"${\(Self.secretEnvVarName)}\"\n"
        let bytes = Array(scriptBody.utf8)

        var totalWritten = 0
        var writeErrno: Int32 = 0
        bytes.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            while totalWritten < bytes.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), bytes.count - totalWritten)
                if written < 0 {
                    writeErrno = errno
                    break
                }
                totalWritten += written
            }
        }
        Darwin.close(fd)

        guard writeErrno == 0 && totalWritten == bytes.count else {
            unlink(url.path)
            throw AskPassHelperError.writeFailed(writeErrno)
        }
    }

    deinit {
        cleanup()
    }

    /// Merges the required `SSH_ASKPASS` variables into a base process environment.
    func makeEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env["SSH_ASKPASS"] = scriptURL.path
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["DISPLAY"] = ":0"
        env[Self.secretEnvVarName] = password
        return env
    }

    /// Deletes the temporary askpass script immediately (idempotent and thread-safe).
    func cleanup() {
        let shouldUnlink: Bool = lock.withLock {
            if isCleanedUp {
                return false
            }
            isCleanedUp = true
            return true
        }
        guard shouldUnlink else { return }
        _ = unlink(scriptURL.path)
    }
}
