import Foundation

/// Lightweight IPC over `DistributedNotificationCenter` between the pure-AppKit resident
/// menu-bar process and the on-demand SwiftUI Main/Settings UI process.
enum DualProcessIPC {
    static let openMainWindowNotification = Notification.Name("com.servermonitor.app.ipc.openMainWindow")
    static let openSettingsNotification = Notification.Name("com.servermonitor.app.ipc.openSettings")
    static let stateDidChangeNotification = Notification.Name("com.servermonitor.app.ipc.stateDidChange")
    static let liveSnapshotNotification = Notification.Name("com.servermonitor.app.ipc.liveSnapshot")
    static let reconnectAllNotification = Notification.Name("com.servermonitor.app.ipc.reconnectAll")
    static let reconnectServerNotification = Notification.Name("com.servermonitor.app.ipc.reconnectServer")
    static let quitAllNotification = Notification.Name("com.servermonitor.app.ipc.quitAll")

    static let senderPIDKey = "senderPID"
    static let serverIDKey = "serverID"
    static let payloadKey = "payload"

    static var currentPID: Int32 {
        ProcessInfo.processInfo.processIdentifier
    }

    static func isFromSelf(_ notification: Notification) -> Bool {
        if let pid = notification.userInfo?[senderPIDKey] as? Int32 {
            return pid == currentPID
        }
        if let num = notification.userInfo?[senderPIDKey] as? NSNumber {
            return num.int32Value == currentPID
        }
        return false
    }

    static func post(_ name: Notification.Name, extraInfo: [String: Any] = [:]) {
        var info: [String: Any] = extraInfo
        info[senderPIDKey] = currentPID
        DistributedNotificationCenter.default().postNotificationName(
            name,
            object: nil,
            userInfo: info,
            deliverImmediately: true
        )
    }

    static func postOpenMainWindow(selecting serverID: UUID? = nil) {
        var info: [String: Any] = [:]
        if let serverID {
            info[serverIDKey] = serverID.uuidString
        }
        post(openMainWindowNotification, extraInfo: info)
    }

    static func postOpenSettings() {
        post(openSettingsNotification)
    }

    static func postStateDidChange() {
        post(stateDidChangeNotification)
    }

    static func postReconnectAll() {
        post(reconnectAllNotification)
    }

    static func postReconnectServer(_ serverID: UUID) {
        post(reconnectServerNotification, extraInfo: [serverIDKey: serverID.uuidString])
    }

    static func postQuitAll() {
        post(quitAllNotification)
    }

    static func postLiveSnapshot(_ snapshot: IPCProcessLiveSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        post(liveSnapshotNotification, extraInfo: [payloadKey: json])
    }

    static func decodeLiveSnapshot(from notification: Notification) -> IPCProcessLiveSnapshot? {
        guard let json = notification.userInfo?[payloadKey] as? String,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(IPCProcessLiveSnapshot.self, from: data)
    }
}

/// Compact serializable state pushed from the UI process to the resident menu-bar process
/// while the Main Window is open, preventing duplicate SSH sessions.
struct IPCProcessLiveSnapshot: Codable, Sendable {
    struct ServerItem: Codable, Sendable {
        let id: UUID
        let statusKind: String
        let statusLabel: String
        let errorDetail: String?
        let reconnectAttempt: Int?
        let reconnectNextRetrySeconds: Int?
        let hostKeyChallenge: HostKeyChallenge?
        let staticInfo: StaticSystemInfo?
        let latestSnapshot: MetricSnapshot?

        init(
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

    let servers: [ServerItem]
}
