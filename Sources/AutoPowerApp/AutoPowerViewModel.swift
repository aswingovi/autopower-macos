import AppKit
import AutoPowerCore
import Combine
import Foundation

final class AutoPowerViewModel: ObservableObject {
    @Published var state: AutoPowerState
    @Published var liveSavings: DailySavingsSnapshot
    @Published var startAtLogin: Bool
    @Published var cpuUsageLast5Seconds: Double?
    @Published var cpuHistory: [Double] = []
    @Published var snoozeRemainingSeconds: TimeInterval = 0
    @Published var runningApps: [RunningAppInfo] = []

    let controller: AutoPowerController
    private let loginItemManager: LoginItemManager
    private let logger: DiagnosticsLogger
    private var liveTimer: Timer?
    private var recentCPUTicks: [(date: Date, ticks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64))] = []

    var onRequestCustomCPUThreshold: (() -> Void)?
    var onRequestCustomAppRule: (() -> Void)?
    var onRequestAuthorizePower: (() -> Void)?
    var onRequestRevokePower: (() -> Void)?
    var onRequestOpenAccessibilitySettings: (() -> Void)?
    var onRequestOpenDiagnosticLog: (() -> Void)?
    var onRequestQuit: (() -> Void)?
    var onNotificationsToggled: ((Bool) -> Void)?
    var onHUDAlertToggled: ((Bool) -> Void)?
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
        self.cpuUsageLast5Seconds = controller.state.latestCPUUsagePercent
        self.snoozeRemainingSeconds = controller.snoozeRemainingSeconds
    }

    func applyState(_ newState: AutoPowerState) {
        state = newState
        liveSavings = controller.currentSavingsSnapshot
        startAtLogin = loginItemManager.isEnabled
        snoozeRemainingSeconds = controller.snoozeRemainingSeconds
        if cpuUsageLast5Seconds == nil, let latest = newState.latestCPUUsagePercent {
            cpuUsageLast5Seconds = latest
            if cpuHistory.isEmpty {
                cpuHistory = [latest]
            }
        }
    }

    func startLiveUpdates() {
        controller.refreshSystemState()
        applyState(controller.state)
        runningApps = controller.listRunningApps()
        stopLiveUpdates()

        recentCPUTicks.removeAll()
        if let seed = cpuUsageLast5Seconds ?? controller.state.latestCPUUsagePercent {
            cpuHistory = [seed]
        } else {
            cpuHistory.removeAll()
        }
        sampleLive5sCPU()

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.liveSavings = self.controller.currentSavingsSnapshot
            self.snoozeRemainingSeconds = self.controller.snoozeRemainingSeconds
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

        let cutoff = now.addingTimeInterval(-5.5)
        while recentCPUTicks.count > 2, let first = recentCPUTicks.first, first.date < cutoff {
            recentCPUTicks.removeFirst()
        }

        if recentCPUTicks.count >= 2, let baseline = recentCPUTicks.first {
            if let usage = HostCPUUsageMonitor.computeUsagePercent(from: baseline.ticks, to: ticks) {
                cpuUsageLast5Seconds = usage
                appendCPUHistory(usage)
            }
        } else if let latest = state.latestCPUUsagePercent {
            cpuUsageLast5Seconds = latest
            if cpuHistory.isEmpty {
                appendCPUHistory(latest)
            }
        }
    }

    private func appendCPUHistory(_ usage: Double) {
        cpuHistory.append(usage)
        if cpuHistory.count > 24 {
            cpuHistory.removeFirst(cpuHistory.count - 24)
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
