import AppKit
import AutoPowerCore
import Combine
import Foundation

final class AutoPowerViewModel: ObservableObject {
    @Published var state: AutoPowerState
    @Published var idleDuration: TimeInterval = 0
    @Published var liveSavings: DailySavingsSnapshot
    @Published var startAtLogin: Bool
    @Published var cpuUsageLast5Seconds: Double?

    let controller: AutoPowerController
    private let loginItemManager: LoginItemManager
    private let logger: DiagnosticsLogger
    private var liveTimer: Timer?
    private var recentCPUTicks: [(date: Date, ticks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64))] = []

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
        if cpuUsageLast5Seconds == nil, let latest = newState.latestCPUUsagePercent {
            cpuUsageLast5Seconds = latest
        }
    }

    func startLiveUpdates() {
        controller.refreshSystemState()
        applyState(controller.state)
        stopLiveUpdates()

        recentCPUTicks.removeAll()
        sampleLive5sCPU()

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.idleDuration = self.controller.currentInactivityDuration
            self.liveSavings = self.controller.currentSavingsSnapshot
            self.sampleLive5sCPU()
        }
        RunLoop.main.add(timer, forMode: .common)
        liveTimer = timer
    }

    func stopLiveUpdates() {
        liveTimer?.invalidate()
        liveTimer = nil
        recentCPUTicks.removeAll()
    }

    private func sampleLive5sCPU() {
        guard let ticks = HostCPUUsageMonitor.captureHostCPUTicks() else { return }
        let now = Date()
        recentCPUTicks.append((now, ticks))

        // Keep samples within ~6 seconds so we always have a clean 5-second trailing window.
        let cutoff = now.addingTimeInterval(-5.5)
        while recentCPUTicks.count > 2, let first = recentCPUTicks.first, first.date < cutoff {
            recentCPUTicks.removeFirst()
        }

        if recentCPUTicks.count >= 2, let baseline = recentCPUTicks.first {
            if let usage = HostCPUUsageMonitor.computeUsagePercent(from: baseline.ticks, to: ticks) {
                cpuUsageLast5Seconds = usage
            }
        } else if let latest = state.latestCPUUsagePercent {
            cpuUsageLast5Seconds = latest
        }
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
