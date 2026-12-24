import Darwin
import Foundation

/// Parses OpenSSH client configuration files (`~/.ssh/config` and recursive `Include` globs)
/// into `SSHConfigHostEntry` records for one-click server import.
struct SSHConfigParser: SSHConfigImporting, Sendable {
    let configURL: URL
    let sshDirectoryURL: URL
    let homeDirectoryPath: String

    init(
        configURL: URL? = nil,
        sshDirectoryURL: URL? = nil,
        homeDirectoryPath: String? = nil
    ) {
        let resolvedHome = homeDirectoryPath ?? FileManager.default.homeDirectoryForCurrentUser.path
        let defaultSSHDir = URL(fileURLWithPath: resolvedHome, isDirectory: true)
            .appendingPathComponent(".ssh", isDirectory: true)
        let resolvedSSHDir = sshDirectoryURL ?? defaultSSHDir
        let resolvedConfig = configURL ?? resolvedSSHDir.appendingPathComponent("config", isDirectory: false)

        self.homeDirectoryPath = resolvedHome
        self.sshDirectoryURL = resolvedSSHDir
        self.configURL = resolvedConfig
    }

    func discoverHosts() throws -> [SSHConfigHostEntry] {
        try parse(configURL: configURL)
    }

    /// Parses a specific SSH config file and any recursively included files.
    func parse(configURL: URL) throws -> [SSHConfigHostEntry] {
        var visited: Set<String> = []
        var order: [String] = []
        var builders: [String: HostBuilder] = [:]

        try parseFile(
            at: configURL,
            baseDirectory: sshDirectoryURL,
            visited: &visited,
            order: &order,
            builders: &builders
        )

        return order.compactMap { alias in
            builders[alias]?.build()
        }
    }

    /// Parses raw SSH config text, resolving relative `Include` globs against `baseDirectory`.
    func parse(content: String, baseDirectory: URL) throws -> [SSHConfigHostEntry] {
        var visited: Set<String> = []
        var order: [String] = []
        var builders: [String: HostBuilder] = [:]

        try parseContent(
            content,
            baseDirectory: baseDirectory,
            visited: &visited,
            order: &order,
            builders: &builders
        )

        return order.compactMap { alias in
            builders[alias]?.build()
        }
    }

    // MARK: - Internal Parsing

    private struct HostBuilder {
        let alias: String
        var hostName: String?
        var user: String?
        var port: Int?
        var identityFile: String?
        var proxyJump: String?

        func build() -> SSHConfigHostEntry {
            let resolvedHostName: String
            if let hostName, !hostName.isEmpty {
                resolvedHostName = hostName
            } else {
                resolvedHostName = alias
            }
            return SSHConfigHostEntry(
                alias: alias,
                hostName: resolvedHostName,
                user: user,
                port: port,
                identityFile: identityFile,
                proxyJump: proxyJump
            )
        }
    }

    private func parseFile(
        at url: URL,
        baseDirectory: URL,
        visited: inout Set<String>,
        order: inout [String],
        builders: inout [String: HostBuilder]
    ) throws {
        let standardized = url.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalPath = standardized.path

        guard !visited.contains(canonicalPath) else { return }
        guard FileManager.default.fileExists(atPath: canonicalPath) else { return }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonicalPath, isDirectory: &isDir),
              !isDir.boolValue else {
            return
        }

        visited.insert(canonicalPath)
        let content = try String(contentsOf: standardized, encoding: .utf8)
        try parseContent(
            content,
            baseDirectory: baseDirectory,
            visited: &visited,
            order: &order,
            builders: &builders
        )
    }

    private func parseContent(
        _ content: String,
        baseDirectory: URL,
        visited: inout Set<String>,
        order: inout [String],
        builders: inout [String: HostBuilder]
    ) throws {
        var activeAliases: [String] = []

        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            guard let (keyword, value) = splitDirective(trimmed) else {
                continue
            }

            switch keyword.lowercased() {
            case "include":
                let patterns = tokenizeArguments(value)
                for pattern in patterns {
                    let matchedURLs = resolveIncludePattern(pattern, baseDirectory: baseDirectory)
                    for includedURL in matchedURLs {
                        try parseFile(
                            at: includedURL,
                            baseDirectory: baseDirectory,
                            visited: &visited,
                            order: &order,
                            builders: &builders
                        )
                    }
                }

            case "host":
                let patterns = tokenizeArguments(value)
                var concrete: [String] = []
                for pattern in patterns where !isWildcardOrNegatedPattern(pattern) {
                    concrete.append(pattern)
                    if builders[pattern] == nil {
                        order.append(pattern)
                        builders[pattern] = HostBuilder(alias: pattern)
                    }
                }
                activeAliases = concrete

            case "match":
                // Stop applying subsequent directives to the previous Host block.
                activeAliases = []

            case "hostname":
                let cleaned = unquote(value)
                guard !cleaned.isEmpty else { continue }
                for alias in activeAliases {
                    if builders[alias]?.hostName == nil {
                        builders[alias]?.hostName = cleaned
                    }
                }

            case "user":
                let cleaned = unquote(value)
                guard !cleaned.isEmpty else { continue }
                for alias in activeAliases {
                    if builders[alias]?.user == nil {
                        builders[alias]?.user = cleaned
                    }
                }

            case "port":
                let cleaned = unquote(value)
                guard let parsedPort = Int(cleaned), (1...65535).contains(parsedPort) else { continue }
                for alias in activeAliases {
                    if builders[alias]?.port == nil {
                        builders[alias]?.port = parsedPort
                    }
                }

            case "identityfile":
                let cleaned = unquote(value)
                guard !cleaned.isEmpty else { continue }
                let expanded = expandTilde(cleaned)
                for alias in activeAliases {
                    if builders[alias]?.identityFile == nil {
                        builders[alias]?.identityFile = expanded
                    }
                }

            case "proxyjump":
                let cleaned = unquote(value)
                guard !cleaned.isEmpty, cleaned.lowercased() != "none" else { continue }
                for alias in activeAliases {
                    if builders[alias]?.proxyJump == nil {
                        builders[alias]?.proxyJump = cleaned
                    }
                }

            default:
                continue
            }
        }
    }

    // MARK: - Line & Path Helpers

    /// Splits a config line into `(keyword, rawValue)`, supporting whitespace and `=` separators.
    private func splitDirective(_ line: String) -> (String, String)? {
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == " " || ch == "\t" || ch == "=" {
                break
            }
            idx = line.index(after: idx)
        }
        guard idx > line.startIndex else { return nil }
        let keyword = String(line[..<idx])

        var valStart = idx
        var sawEquals = false
        while valStart < line.endIndex {
            let ch = line[valStart]
            if ch == " " || ch == "\t" {
                valStart = line.index(after: valStart)
            } else if ch == "=" && !sawEquals {
                sawEquals = true
                valStart = line.index(after: valStart)
            } else {
                break
            }
        }

        guard valStart < line.endIndex else { return nil }
        let value = String(line[valStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        return (keyword, value)
    }

    /// Tokenizes space-separated arguments while respecting double quotes.
    private func tokenizeArguments(_ value: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false

        for ch in value {
            if ch == "\"" {
                inQuotes.toggle()
            } else if (ch == " " || ch == "\t") && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private func unquote(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2 && trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") {
            return String(trimmed.dropFirst().dropLast())
        }
        if trimmed.count >= 2 && trimmed.hasPrefix("'") && trimmed.hasSuffix("'") {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private func isWildcardOrNegatedPattern(_ pattern: String) -> Bool {
        pattern.contains("*") || pattern.contains("?") || pattern.hasPrefix("!")
    }

    func expandTilde(_ path: String) -> String {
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

    private func resolveIncludePattern(_ pattern: String, baseDirectory: URL) -> [URL] {
        let expandedPattern = expandTilde(pattern)
        let fullPattern: String
        if expandedPattern.hasPrefix("/") {
            fullPattern = expandedPattern
        } else {
            fullPattern = baseDirectory.appendingPathComponent(expandedPattern).path
        }

        var globResult = glob_t()
        defer { globfree(&globResult) }

        let status = glob(fullPattern, GLOB_TILDE | GLOB_MARK, nil, &globResult)
        guard status == 0 else {
            return []
        }

        var urls: [URL] = []
        let count = Int(globResult.gl_matchc)
        if let pathv = globResult.gl_pathv {
            for index in 0..<count {
                if let cStr = pathv[index] {
                    let matchedPath = String(cString: cStr)
                    // Skip directories marked with trailing slash by GLOB_MARK.
                    if !matchedPath.hasSuffix("/") {
                        urls.append(URL(fileURLWithPath: matchedPath))
                    }
                }
            }
        }
        return urls
    }
}
