import TokoCore
import ServiceManagement

/// Opening Toko at login, through the system's own list of login items.
enum LoginItemService {
    static var state: LoginItem.State {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    static func turnOn() throws { try SMAppService.mainApp.register() }
    static func turnOff() throws { try SMAppService.mainApp.unregister() }
    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
