import Foundation

#if os(macOS)
/// Lightweight IPC over `DistributedNotificationCenter` between the pure-AppKit resident
/// menu-bar process and the on-demand SwiftUI Main/Settings UI process (macOS only).
public enum DualProcessIPC {
    public static let openMainWindowNotification = Notification.Name("com.servermonitor.app.ipc.openMainWindow")
    public static let openSettingsNotification = Notification.Name("com.servermonitor.app.ipc.openSettings")
    public static let stateDidChangeNotification = Notification.Name("com.servermonitor.app.ipc.stateDidChange")
    public static let liveSnapshotNotification = Notification.Name("com.servermonitor.app.ipc.liveSnapshot")
    public static let popoverVisibilityNotification = Notification.Name("com.servermonitor.app.ipc.popoverVisibility")
    public static let reconnectAllNotification = Notification.Name("com.servermonitor.app.ipc.reconnectAll")
    public static let reconnectServerNotification = Notification.Name("com.servermonitor.app.ipc.reconnectServer")
    public static let quitAllNotification = Notification.Name("com.servermonitor.app.ipc.quitAll")

    public static let senderPIDKey = "senderPID"
    public static let serverIDKey = "serverID"
    public static let payloadKey = "payload"
    public static let isOpenKey = "isOpen"

    public static var currentPID: Int32 {
        ProcessInfo.processInfo.processIdentifier
    }

    public static func isFromSelf(_ notification: Notification) -> Bool {
        if let pid = notification.userInfo?[senderPIDKey] as? Int32 {
            return pid == currentPID
        }
        if let num = notification.userInfo?[senderPIDKey] as? NSNumber {
            return num.int32Value == currentPID
        }
        return false
    }

    public static func post(_ name: Notification.Name, extraInfo: [String: Any] = [:]) {
        var info: [String: Any] = extraInfo
        info[senderPIDKey] = currentPID
        DistributedNotificationCenter.default().postNotificationName(
            name,
            object: nil,
            userInfo: info,
            deliverImmediately: true
        )
    }

    public static func postOpenMainWindow(selecting serverID: UUID? = nil) {
        var info: [String: Any] = [:]
        if let serverID {
            info[serverIDKey] = serverID.uuidString
        }
        post(openMainWindowNotification, extraInfo: info)
    }

    public static func postOpenSettings() {
        post(openSettingsNotification)
    }

    public static func postStateDidChange() {
        post(stateDidChangeNotification)
    }

    public static func postReconnectAll() {
        post(reconnectAllNotification)
    }

    public static func postReconnectServer(_ serverID: UUID) {
        post(reconnectServerNotification, extraInfo: [serverIDKey: serverID.uuidString])
    }

    public static func postQuitAll() {
        post(quitAllNotification)
    }

    public static func postPopoverVisibility(isOpen: Bool) {
        post(popoverVisibilityNotification, extraInfo: [isOpenKey: isOpen])
    }

    public static func postLiveSnapshot(_ snapshot: IPCProcessLiveSnapshot) {
        // Offload JSON serialization off the MainActor so periodic menu-bar sync never spikes UI thread CPU.
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(snapshot),
                  let json = String(data: data, encoding: .utf8) else {
                return
            }
            post(liveSnapshotNotification, extraInfo: [payloadKey: json])
        }
    }

    public static func decodeLiveSnapshot(from notification: Notification) -> IPCProcessLiveSnapshot? {
        guard let json = notification.userInfo?[payloadKey] as? String,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(IPCProcessLiveSnapshot.self, from: data)
    }
}
#endif

/// Compact serializable state pushed between processes (macOS menu bar agent <-> UI worker).
public struct IPCProcessLiveSnapshot: Codable, Sendable {
    public struct ServerItem: Codable, Sendable {
        public let id: UUID
        public let statusKind: String
        public let statusLabel: String
        public let errorDetail: String?
        public let reconnectAttempt: Int?
        public let reconnectNextRetrySeconds: Int?
        public let hostKeyChallenge: HostKeyChallenge?
        public let staticInfo: StaticSystemInfo?
        public let latestSnapshot: MetricSnapshot?

        public init(
            id: UUID,
            statusKind: String,
            statusLabel: String,
            errorDetail: String?,
            reconnectAttempt: Int? = nil,
            reconnectNextRetrySeconds: Int? = nil,
            hostKeyChallenge: HostKeyChallenge? = nil,
            staticInfo: StaticSystemInfo?,
            latestSnapshot: MetricSnapshot?
        ) {
            self.id = id
            self.statusKind = statusKind
            self.statusLabel = statusLabel
            self.errorDetail = errorDetail
            self.reconnectAttempt = reconnectAttempt
            self.reconnectNextRetrySeconds = reconnectNextRetrySeconds
            self.hostKeyChallenge = hostKeyChallenge
            self.staticInfo = staticInfo
            self.latestSnapshot = latestSnapshot
        }
    }

    public let servers: [ServerItem]

    public init(servers: [ServerItem]) {
        self.servers = servers
    }
}
