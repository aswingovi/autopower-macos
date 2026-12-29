import AutoPowerCore
import Foundation
import UserNotifications

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    private let logger: DiagnosticsLogger
    private let isBundledApp: Bool

    init(logger: DiagnosticsLogger = .shared) {
        self.logger = logger
        self.isBundledApp = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        super.init()
        if isBundledApp {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    func requestAuthorizationIfNeeded() {
        guard isBundledApp else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            switch settings.authorizationStatus {
            case .notDetermined:
                center.requestAuthorization(options: [.alert]) { granted, error in
                    if let error {
                        self.logger.warning("Notification authorization request error: \(error.localizedDescription)")
                    } else {
                        self.logger.info("Notification authorization \(granted ? "granted" : "denied").")
                    }
                }
            case .denied:
                self.logger.info("Notifications are denied in macOS System Settings; skipping notification prompt.")
            default:
                break
            }
        }
    }

    func post(_ event: PowerTransitionEvent) {
        guard isBundledApp else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                return
            }

            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body

            // Replace any previous power-mode notification so the Notification Center stays clean.
            let request = UNNotificationRequest(
                identifier: "com.autopower.power-transition",
                content: content,
                trigger: nil
            )
            center.add(request) { error in
                if let error {
                    self.logger.warning("Failed to deliver notification: \(error.localizedDescription)")
                }
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner])
    }
}
