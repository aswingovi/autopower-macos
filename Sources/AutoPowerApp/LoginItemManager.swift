import AutoPowerCore
import Foundation
import ServiceManagement

final class LoginItemManager {
    private let logger: DiagnosticsLogger

    init(logger: DiagnosticsLogger = .shared) {
        self.logger = logger
    }

    var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    var statusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled:
            return "Enabled"
        case .notRegistered:
            return "Disabled"
        case .requiresApproval:
            return "Requires Approval in System Settings"
        case .notFound:
            return "App Bundle Required"
        @unknown default:
            return "Unknown"
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
            logger.info("Registered AutoPower login item via SMAppService.")
        } else {
            try SMAppService.mainApp.unregister()
            logger.info("Unregistered AutoPower login item via SMAppService.")
        }
    }
}
