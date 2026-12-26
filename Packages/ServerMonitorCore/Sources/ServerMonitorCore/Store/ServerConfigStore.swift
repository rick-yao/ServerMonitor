import Foundation

/// Persists `ServerConfig` records atomically as JSON in Application Support (`servers.json`).
/// Cross-platform for macOS and iOS.
public final class ServerConfigStore: ServerConfigStoring, @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public static var defaultFileURL: URL {
        let appSupport: URL
        if let found = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            appSupport = found
        } else {
            #if os(macOS)
            appSupport = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            #else
            appSupport = FileManager.default.temporaryDirectory
            #endif
        }

        return appSupport
            .appendingPathComponent("ServerMonitor", isDirectory: true)
            .appendingPathComponent("servers.json", isDirectory: false)
    }

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL
    }

    public func loadServers() throws -> [ServerConfig] {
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

    public func saveServers(_ servers: [ServerConfig]) throws {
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
