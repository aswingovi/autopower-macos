import AppKit
import AutoPowerCore
import Combine
import Foundation

final class AutoPowerViewModel: ObservableObject {
    @Published var state: AutoPowerState
    @Published var idleDuration: TimeInterval = 0
    @Published var liveSavings: DailySavingsSnapshot
    @Published var startAtLogin: Bool

    let controller: AutoPowerController
    private let loginItemManager: LoginItemManager
    private let logger: DiagnosticsLogger
    private var liveTimer: Timer?

    var onRequestCustomThreshold: (() -> Void)?
    var onRequestCustomCPUThreshold: (() -> Void)?
    var onRequestAuthorizePower: (() -> Void)?
    var onRequestRevokePower: (() -> Void)?
    var onRequestGrantInputPermission: (() -> Void)?
    var onRequestOpenInputSettings: (() -> Void)?
    var onRequestOpenDiagnosticLog: (() -> Void)?
    var onRequestQuit: (() -> Void)?
    var onNotificationsToggled: ((Bool) -> Void)?
    var onAlert: ((String, String) -> Void)?

    init(
        controller: AutoPowerController,
        loginItemManager: LoginItemManager,
        logger: DiagnosticsLogger = .shared
    ) {
        self.controller = controller
        self.loginItemManager = loginItemManager
        self.logger = logger
        self.state = controller.state
        self.liveSavings = controller.currentSavingsSnapshot
        self.startAtLogin = loginItemManager.isEnabled
    }

    func applyState(_ newState: AutoPowerState) {
        state = newState
        idleDuration = controller.currentInactivityDuration
        liveSavings = controller.currentSavingsSnapshot
        startAtLogin = loginItemManager.isEnabled
    }

    func startLiveUpdates() {
        controller.refreshSystemState()
        applyState(controller.state)
        stopLiveUpdates()

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.idleDuration = self.controller.currentInactivityDuration
            self.liveSavings = self.controller.currentSavingsSnapshot
        }
        RunLoop.main.add(timer, forMode: .common)
        liveTimer = timer
    }

    func stopLiveUpdates() {
        liveTimer?.invalidate()
        liveTimer = nil
    }

    func toggleStartAtLogin(_ enabled: Bool) {
        do {
            try loginItemManager.setEnabled(enabled)
        } catch {
            logger.error("Failed to toggle Start at Login: \(error.localizedDescription)")
            onAlert?(
                "Start at Login Unavailable",
                "Could not update Login Items: \(error.localizedDescription)\n\nMake sure AutoPower.app is installed in /Applications."
            )
        }
        startAtLogin = loginItemManager.isEnabled
    }
}
