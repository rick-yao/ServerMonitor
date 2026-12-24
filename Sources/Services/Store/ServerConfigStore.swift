import Foundation

/// Persists `ServerConfig` records atomically as JSON in Application Support
/// (`~/Library/Application Support/ServerMonitor/servers.json`).
final class ServerConfigStore: ServerConfigStoring, @unchecked Sendable {
    let fileURL: URL
    private let lock = NSLock()

    static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return appSupport
            .appendingPathComponent("ServerMonitor", isDirectory: true)
            .appendingPathComponent("servers.json", isDirectory: false)
    }

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL
    }

    func loadServers() throws -> [ServerConfig] {
        try lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return []
            }
            let data = try Data(contentsOf: fileURL)
            if data.isEmpty {
                return []
            }
            let decoder = JSONDecoder()
            return try decoder.decode([ServerConfig].self, from: data)
        }
    }

    func saveServers(_ servers: [ServerConfig]) throws {
        try lock.withLock {
            let directory = fileURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(servers)
            try data.write(to: fileURL, options: .atomic)
        }
    }
}
