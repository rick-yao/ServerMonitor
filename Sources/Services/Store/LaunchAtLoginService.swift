import Foundation
import ServiceManagement

/// Manages macOS "Open at Login" registration via `SMAppService.mainApp`.
struct LaunchAtLoginService: LaunchAtLoginManaging {
    init() {}

    func currentStatus() -> LaunchAtLoginStatus {
        Self.mapStatus(SMAppService.mainApp.status)
    }

    func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
        let current = SMAppService.mainApp.status
        if enabled {
            if current != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if current == .enabled || current == .requiresApproval {
                try SMAppService.mainApp.unregister()
            }
        }
        return currentStatus()
    }

    func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func mapStatus(_ status: SMAppService.Status) -> LaunchAtLoginStatus {
        switch status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered:
            return .disabled
        case .notFound:
            return .unavailable
        @unknown default:
            return .disabled
        }
    }
}
