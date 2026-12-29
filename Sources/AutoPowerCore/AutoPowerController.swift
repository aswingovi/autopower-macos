import Foundation

public struct AutoPowerState: Equatable, Sendable {
    public let isEnabled: Bool
    public let batteryPowerMode: PowerMode
    public let systemLowPowerEnabled: Bool
    public let powerSource: PowerSource
    public let isAuthorizedForPowerControl: Bool
    public let didAutoPowerEnableLowPowerMode: Bool
    public let isSleeping: Bool
    public let lastError: String?

    // CPU-only trigger state
    public let cpuThresholdPercent: Double
    public let cpuWakeThresholdPercent: Double
    public let cpuSustainedDurationSeconds: TimeInterval
    public let cpuSpikeCooldownSeconds: TimeInterval
    public let latestCPUUsagePercent: Double?
    public let isCPUMonitoring: Bool
    public let isInCPUCooldown: Bool

    // Notifications
    public let isNotificationsEnabled: Bool

    // Daily & lifetime savings state
    public let dailySavings: DailySavingsSnapshot

    public var effectiveStatusSummary: String {
        if !isEnabled {
            return "Disabled"
        }
        if !isAuthorizedForPowerControl {
            return "Needs One-Time Auth"
        }
        if isSleeping {
            return "System Sleeping"
        }
        if powerSource == .acPower {
            return "Paused on AC Power"
        }
        if batteryPowerMode == .lowPower {
            return didAutoPowerEnableLowPowerMode ? "Low Power (Low CPU)" : "Low Power (Manual)"
        }
        if isInCPUCooldown {
            return "Monitoring CPU (Cooldown)"
        }
        return "Monitoring CPU"
    }
}

public final class AutoPowerController {
    /// Duration rolling 5s CPU must stay at or above `cpuWakeThresholdPercent` before waking back to Normal Power Mode.
    public static let cpuWakeSustainedDurationSeconds: TimeInterval = 5.0

    public var onStateChanged: ((AutoPowerState) -> Void)?
    public var onAutomaticPowerTransition: ((PowerTransitionEvent) -> Void)?

    private let powerManager: PowerManaging
    private let powerSourceMonitor: PowerSourceMonitoring
    private let cpuMonitor: CPUUsageMonitoring
    private let settings: AutoPowerSettingsStore
    private let savingsTracker: DailySavingsTracker
    private let logger: DiagnosticsLogger
    private let now: () -> Date
    private let executePowerCommandsSynchronously: Bool

    private let powerCommandQueue = DispatchQueue(label: "com.autopower.pmset", qos: .userInitiated)

    private var batteryPowerMode: PowerMode = .normal
    private var systemLowPowerEnabled: Bool = false
    private var powerSource: PowerSource = .unknown
    private var isAuthorized: Bool = false
    private var isSleeping: Bool = false
    private var pendingTargetMode: PowerMode?
    private var lastError: String?
    private var isManualLowPowerOverride: Bool = false

    // CPU-only trigger tracking
    private var latestCPUUsagePercent: Double?
    private var lowCPUSustainedStartDate: Date?
    private var highCPUSustainedStartDate: Date?
    private var cpuCooldownUntil: Date?

    public init(
        powerManager: PowerManaging,
        powerSourceMonitor: PowerSourceMonitoring,
        cpuMonitor: CPUUsageMonitoring? = nil,
        settings: AutoPowerSettingsStore = UserDefaultsSettingsStore(),
        calendar: Calendar = .autoupdatingCurrent,
        logger: DiagnosticsLogger = .shared,
        now: @escaping () -> Date = Date.init,
        executePowerCommandsSynchronously: Bool = false
    ) {
        self.powerManager = powerManager
        self.powerSourceMonitor = powerSourceMonitor
        self.cpuMonitor = cpuMonitor ?? HostCPUUsageMonitor(logger: logger)
        self.settings = settings
        self.savingsTracker = DailySavingsTracker(settings: settings, calendar: calendar)
        self.logger = logger
        self.now = now
        self.executePowerCommandsSynchronously = executePowerCommandsSynchronously

        bindCallbacks()
    }

    public var currentSavingsSnapshot: DailySavingsSnapshot {
        savingsTracker.snapshot(at: now())
    }

    public var isInCPUCooldown: Bool {
        guard let until = cpuCooldownUntil else { return false }
        return now() < until
    }

    public var state: AutoPowerState {
        let currentTime = now()
        return AutoPowerState(
            isEnabled: settings.isEnabled,
            batteryPowerMode: batteryPowerMode,
            systemLowPowerEnabled: systemLowPowerEnabled,
            powerSource: powerSource,
            isAuthorizedForPowerControl: isAuthorized,
            didAutoPowerEnableLowPowerMode: settings.didAutoPowerEnableLowPowerMode,
            isSleeping: isSleeping,
            lastError: lastError,
            cpuThresholdPercent: settings.cpuThresholdPercent,
            cpuWakeThresholdPercent: settings.cpuWakeThresholdPercent,
            cpuSustainedDurationSeconds: settings.cpuSustainedDurationSeconds,
            cpuSpikeCooldownSeconds: settings.cpuSpikeCooldownSeconds,
            latestCPUUsagePercent: latestCPUUsagePercent,
            isCPUMonitoring: cpuMonitor.isMonitoring,
            isInCPUCooldown: isInCPUCooldown,
            isNotificationsEnabled: settings.isNotificationsEnabled,
            dailySavings: savingsTracker.snapshot(at: currentTime)
        )
    }

    public func start() {
        logger.info("AutoPower starting (CPU-only, enabled=\(settings.isEnabled), enter<=\(Int(settings.cpuThresholdPercent))%, wake>=\(Int(settings.cpuWakeThresholdPercent))%, sustain=\(Int(settings.cpuSustainedDurationSeconds))s, cooldown=\(Int(settings.cpuSpikeCooldownSeconds))s).")
        powerSourceMonitor.start()
        powerSource = powerSourceMonitor.currentPowerSource
        refreshSystemState()
        updateCPUMonitorLifecycle()
        notifyStateChanged()
    }

    public func shutdown() {
        logger.info("AutoPower shutting down.")
        cpuMonitor.stop()
        powerSourceMonitor.stop()
        savingsTracker.endAutoLowPowerSession(at: now())

        if settings.didAutoPowerEnableLowPowerMode {
            logger.info("Restoring Normal Power Mode on exit because AutoPower enabled Low Power Mode.")
            applyBatteryPowerMode(.normal, origin: .autoPower, synchronous: true)
        }
    }

    public func refreshSystemState() {
        let snapshot = powerManager.readCurrentState()
        systemLowPowerEnabled = snapshot.systemLowPowerEnabled
        if let battery = snapshot.batteryMode {
            batteryPowerMode = battery
        } else if powerSource == .battery {
            batteryPowerMode = snapshot.systemLowPowerEnabled ? .lowPower : .normal
        }
        isAuthorized = powerManager.isAuthorizedForPowerControl()
        if isAuthorized, lastError == PowerManagerError.authorizationRequired.localizedDescription {
            lastError = nil
        }
        updateCPUMonitorLifecycle()
        notifyStateChanged()
    }

    // MARK: - User Configuration Setters

    public func setEnabled(_ enabled: Bool) {
        guard settings.isEnabled != enabled else { return }
        settings.isEnabled = enabled
        logger.info("AutoPower \(enabled ? "enabled" : "disabled") by user.")

        if enabled {
            resetCPUTrackingState()
            refreshSystemState()
            updateCPUMonitorLifecycle()
        } else {
            cpuMonitor.stop()
            resetCPUTrackingState()
            savingsTracker.endAutoLowPowerSession(at: now())
            if settings.didAutoPowerEnableLowPowerMode {
                logger.info("Restoring Normal Power Mode on disable because AutoPower enabled Low Power Mode.")
                applyBatteryPowerMode(.normal, origin: .autoPower, synchronous: executePowerCommandsSynchronously)
            }
        }

        notifyStateChanged()
    }

    public func setCPUThreshold(percent: Double, syncDefaultWakeThreshold: Bool = false) {
        let previous = settings.cpuThresholdPercent
        let previousDefaultWake = UserDefaultsSettingsStore.defaultWakeThreshold(for: previous)
        let wasUsingDefaultWake = abs(settings.cpuWakeThresholdPercent - previousDefaultWake) < 0.5

        settings.cpuThresholdPercent = percent
        let updated = settings.cpuThresholdPercent

        if syncDefaultWakeThreshold || wasUsingDefaultWake || settings.cpuWakeThresholdPercent <= updated {
            settings.cpuWakeThresholdPercent = UserDefaultsSettingsStore.defaultWakeThreshold(for: updated)
        }

        if abs(previous - updated) > 0.01 {
            logger.info("Low-CPU threshold updated to \(Int(updated.rounded()))% (wake above \(Int(settings.cpuWakeThresholdPercent.rounded()))%).")
        }
        if settings.isEnabled && !isSleeping && powerSource == .battery {
            if let latest = latestCPUUsagePercent, latest <= updated, lowCPUSustainedStartDate == nil, !isInCPUCooldown {
                lowCPUSustainedStartDate = now()
            }
            evaluateLowCPUEntry()
        }
        notifyStateChanged()
    }

    public func setCPUWakeThreshold(percent: Double) {
        let previous = settings.cpuWakeThresholdPercent
        settings.cpuWakeThresholdPercent = percent
        let updated = settings.cpuWakeThresholdPercent
        guard abs(previous - updated) > 0.01 else { return }
        logger.info("CPU wake-above threshold updated to \(Int(updated.rounded()))%.")
        notifyStateChanged()
    }

    public func setCPUSustainedDuration(seconds: TimeInterval) {
        let previous = settings.cpuSustainedDurationSeconds
        settings.cpuSustainedDurationSeconds = seconds
        let updated = settings.cpuSustainedDurationSeconds
        guard abs(previous - updated) > 0.01 else { return }
        logger.info("Low-CPU sustained duration updated to \(Int(updated))s.")
        if settings.isEnabled && !isSleeping && powerSource == .battery {
            evaluateLowCPUEntry()
        }
        notifyStateChanged()
    }

    public func setCPUSpikeCooldown(seconds: TimeInterval) {
        let previous = settings.cpuSpikeCooldownSeconds
        settings.cpuSpikeCooldownSeconds = seconds
        let updated = settings.cpuSpikeCooldownSeconds
        guard abs(previous - updated) > 0.01 else { return }
        logger.info("CPU spike cooldown updated to \(Int(updated))s.")
        notifyStateChanged()
    }

    public func setNotificationsEnabled(_ enabled: Bool) {
        guard settings.isNotificationsEnabled != enabled else { return }
        settings.isNotificationsEnabled = enabled
        logger.info("Automatic power-mode notifications \(enabled ? "enabled" : "disabled").")
        notifyStateChanged()
    }

    public func setAssumedDeltaWatts(_ watts: Double) {
        settings.assumedDeltaWatts = watts
        notifyStateChanged()
    }

    public func setGridEmissionFactor(_ gramsPerKWh: Double) {
        settings.gridEmissionFactorGramsPerKWh = gramsPerKWh
        notifyStateChanged()
    }

    public func setNominalPackWattHours(_ wh: Double) {
        settings.nominalPackWattHours = wh
        notifyStateChanged()
    }

    public func resetTodaySavings() {
        savingsTracker.resetToday(at: now())
        logger.info("Reset today's estimated savings counters.")
        notifyStateChanged()
    }

    public func setManualPowerMode(_ mode: PowerMode) {
        logger.info("Manual selection requested: \(mode.displayName).")
        settings.didAutoPowerEnableLowPowerMode = false
        isManualLowPowerOverride = (mode == .lowPower)
        lowCPUSustainedStartDate = nil
        highCPUSustainedStartDate = nil
        savingsTracker.endAutoLowPowerSession(at: now())

        applyBatteryPowerMode(mode, origin: .manual, synchronous: executePowerCommandsSynchronously)
        notifyStateChanged()
    }

    public func installOneTimeAuthorization() -> Result<Void, Error> {
        do {
            try powerManager.installOneTimeAuthorization()
            isAuthorized = powerManager.isAuthorizedForPowerControl()
            lastError = nil
            updateCPUMonitorLifecycle()
            notifyStateChanged()
            return .success(())
        } catch {
            lastError = error.localizedDescription
            notifyStateChanged()
            return .failure(error)
        }
    }

    public func revokeOneTimeAuthorization() -> Result<Void, Error> {
        do {
            try powerManager.revokeOneTimeAuthorization()
            isAuthorized = powerManager.isAuthorizedForPowerControl()
            notifyStateChanged()
            return .success(())
        } catch {
            lastError = error.localizedDescription
            notifyStateChanged()
            return .failure(error)
        }
    }

    // MARK: - Event Handling

    private func bindCallbacks() {
        cpuMonitor.onSample = { [weak self] usagePercent in
            self?.handleCPUSample(usagePercent)
        }

        powerSourceMonitor.onPowerSourceChanged = { [weak self] newSource in
            self?.handlePowerSourceChanged(newSource)
        }

        powerSourceMonitor.onSystemPowerStateChanged = { [weak self] isLowPower in
            self?.handleSystemPowerStateChanged(isLowPower)
        }

        powerSourceMonitor.onSystemWillSleep = { [weak self] in
            self?.handleSystemWillSleep()
        }

        powerSourceMonitor.onSystemDidWake = { [weak self] in
            self?.handleSystemDidWake()
        }
    }

    public func handleCPUSample(_ usagePercent: Double) {
        let clamped = min(100.0, max(0.0, usagePercent))
        latestCPUUsagePercent = clamped

        guard settings.isEnabled, !isSleeping, powerSource == .battery else {
            notifyStateChanged()
            return
        }

        // Respect explicit manual Low Power Mode override.
        if isManualLowPowerOverride && batteryPowerMode == .lowPower {
            notifyStateChanged()
            return
        }

        let currentTime = now()
        let threshold = settings.cpuThresholdPercent
        let wakeThreshold = min(
            UserDefaultsSettingsStore.maxCPUWakeThresholdPercent,
            max(threshold + 1.0, settings.cpuWakeThresholdPercent)
        )

        if clamped >= wakeThreshold {
            // CPU at or above wake threshold: clear sustained low-CPU entry window.
            lowCPUSustainedStartDate = nil

            if batteryPowerMode == .lowPower && settings.didAutoPowerEnableLowPowerMode {
                if highCPUSustainedStartDate == nil {
                    highCPUSustainedStartDate = currentTime
                } else if currentTime.timeIntervalSince(highCPUSustainedStartDate!) >= Self.cpuWakeSustainedDurationSeconds {
                    highCPUSustainedStartDate = nil
                    cpuCooldownUntil = currentTime.addingTimeInterval(settings.cpuSpikeCooldownSeconds)
                    logger.info("CPU sustained above wake threshold (\(String(format: "%.1f", clamped))% >= \(String(format: "%.1f", wakeThreshold))% for \(Int(Self.cpuWakeSustainedDurationSeconds))s); restoring Normal Power Mode with \(Int(settings.cpuSpikeCooldownSeconds))s cooldown.")
                    let event = PowerTransitionEvent(
                        targetMode: .normal,
                        title: "Normal Power Mode Restored",
                        body: "Normal Power Mode restored — CPU usage rose to \(Int(clamped.rounded()))%"
                    )
                    applyBatteryPowerMode(.normal, origin: .autoPower, notificationEvent: event, synchronous: executePowerCommandsSynchronously)
                }
            } else {
                highCPUSustainedStartDate = nil
                cpuCooldownUntil = currentTime.addingTimeInterval(settings.cpuSpikeCooldownSeconds)
            }
            notifyStateChanged()
            return
        }

        // Below wake threshold: reset sustained high-CPU wake window.
        highCPUSustainedStartDate = nil

        if clamped <= threshold {
            if let until = cpuCooldownUntil, currentTime < until {
                // Still in post-spike cooldown; do not start sustained entry window yet.
                lowCPUSustainedStartDate = nil
            } else {
                cpuCooldownUntil = nil
                if lowCPUSustainedStartDate == nil {
                    lowCPUSustainedStartDate = currentTime
                }
                evaluateLowCPUEntry()
            }
        }
        // Between `threshold` and `wakeThreshold` is the hysteresis deadband: preserve current state without flapping.

        notifyStateChanged()
    }

    public func handlePowerSourceChanged(_ newSource: PowerSource) {
        guard powerSource != newSource else { return }
        let previous = powerSource
        powerSource = newSource
        logger.info("Power source changed: \(previous.displayName) -> \(newSource.displayName).")

        switch newSource {
        case .acPower:
            cpuMonitor.stop()
            resetCPUTrackingState()
            savingsTracker.endAutoLowPowerSession(at: now())
            if settings.didAutoPowerEnableLowPowerMode {
                logger.info("Plugged into AC Power; restoring battery Low Power Mode setting to Normal.")
                applyBatteryPowerMode(.normal, origin: .autoPower, synchronous: executePowerCommandsSynchronously)
            }
        case .battery:
            refreshBatteryModeFromSystem()
            updateCPUMonitorLifecycle()
        case .unknown:
            cpuMonitor.stop()
            savingsTracker.endAutoLowPowerSession(at: now())
        }

        notifyStateChanged()
    }

    public func handleSystemPowerStateChanged(_ isLowPower: Bool) {
        systemLowPowerEnabled = isLowPower
        refreshBatteryModeFromSystem()

        if powerSource == .battery && batteryPowerMode == .normal {
            isManualLowPowerOverride = false
            if settings.didAutoPowerEnableLowPowerMode && pendingTargetMode != .lowPower {
                settings.didAutoPowerEnableLowPowerMode = false
                savingsTracker.endAutoLowPowerSession(at: now())
            }
        }

        notifyStateChanged()
    }

    public func handleSystemWillSleep() {
        isSleeping = true
        cpuMonitor.stop()
        resetCPUTrackingState()
        savingsTracker.endAutoLowPowerSession(at: now())
        logger.info("System will sleep; paused CPU monitor and savings session.")
        notifyStateChanged()
    }

    public func handleSystemDidWake() {
        isSleeping = false
        powerSource = powerSourceMonitor.currentPowerSource
        refreshBatteryModeFromSystem()
        logger.info("System did wake (source=\(powerSource.displayName), batteryMode=\(batteryPowerMode.rawValue)).")

        if batteryPowerMode == .lowPower && settings.didAutoPowerEnableLowPowerMode && powerSource == .battery {
            savingsTracker.beginAutoLowPowerSession(at: now())
        }
        updateCPUMonitorLifecycle()
        notifyStateChanged()
    }

    // MARK: - Internal Evaluation & Power Application

    private var isLowCPUSustained: Bool {
        guard let start = lowCPUSustainedStartDate else { return false }
        return now().timeIntervalSince(start) >= settings.cpuSustainedDurationSeconds
    }

    private func resetCPUTrackingState() {
        lowCPUSustainedStartDate = nil
        highCPUSustainedStartDate = nil
        cpuCooldownUntil = nil
        if !cpuMonitor.isMonitoring {
            latestCPUUsagePercent = nil
        }
    }

    private func updateCPUMonitorLifecycle() {
        let shouldRunCPU = settings.isEnabled && !isSleeping && powerSource == .battery

        if shouldRunCPU {
            if !cpuMonitor.isMonitoring {
                cpuMonitor.start(interval: HostCPUUsageMonitor.defaultSampleInterval)
            }
        } else if cpuMonitor.isMonitoring {
            cpuMonitor.stop()
            latestCPUUsagePercent = nil
            lowCPUSustainedStartDate = nil
            highCPUSustainedStartDate = nil
            cpuCooldownUntil = nil
        }
    }

    private func evaluateLowCPUEntry() {
        guard settings.isEnabled, !isSleeping, powerSource == .battery else { return }
        guard isLowCPUSustained else { return }
        guard batteryPowerMode != .lowPower else { return }

        let cpuPct = Int(settings.cpuThresholdPercent.rounded())
        let cpuDur = DurationFormatter.formatCompact(settings.cpuSustainedDurationSeconds)
        logger.info("Low-CPU sustained below \(cpuPct)% for \(cpuDur); switching to Low Power Mode.")
        let event = PowerTransitionEvent(
            targetMode: .lowPower,
            title: "Low Power Mode Enabled",
            body: "Low Power Mode enabled — CPU usage below \(cpuPct)% for \(cpuDur)"
        )
        applyBatteryPowerMode(.lowPower, origin: .autoPower, notificationEvent: event, synchronous: executePowerCommandsSynchronously)
    }

    private func refreshBatteryModeFromSystem() {
        let snapshot = powerManager.readCurrentState()
        systemLowPowerEnabled = snapshot.systemLowPowerEnabled
        if let battery = snapshot.batteryMode {
            batteryPowerMode = battery
        } else if powerSource == .battery {
            batteryPowerMode = snapshot.systemLowPowerEnabled ? .lowPower : .normal
        }
    }

    private func applyBatteryPowerMode(
        _ target: PowerMode,
        origin: PowerModeOrigin,
        notificationEvent: PowerTransitionEvent? = nil,
        synchronous: Bool
    ) {
        // Avoid redundant pmset invocations if already in the requested state.
        if batteryPowerMode == target && pendingTargetMode == nil {
            if origin == .autoPower && target == .normal {
                settings.didAutoPowerEnableLowPowerMode = false
                savingsTracker.endAutoLowPowerSession(at: now())
            }
            return
        }
        if pendingTargetMode == target {
            return
        }

        pendingTargetMode = target

        let handleCompletion: (Result<PowerMode, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            let applyResult = {
                switch result {
                case .success:
                    let completionTime = self.now()
                    if self.pendingTargetMode == target {
                        self.pendingTargetMode = nil
                    }
                    self.batteryPowerMode = target
                    if self.powerSource == .battery {
                        self.systemLowPowerEnabled = (target == .lowPower)
                    }
                    self.isAuthorized = true
                    self.lastError = nil

                    switch (origin, target) {
                    case (.autoPower, .lowPower):
                        self.settings.didAutoPowerEnableLowPowerMode = true
                        self.highCPUSustainedStartDate = nil
                        self.savingsTracker.beginAutoLowPowerSession(at: completionTime)
                    case (.autoPower, .normal):
                        self.settings.didAutoPowerEnableLowPowerMode = false
                        self.lowCPUSustainedStartDate = nil
                        self.highCPUSustainedStartDate = nil
                        self.savingsTracker.endAutoLowPowerSession(at: completionTime)
                    case (.manual, _):
                        self.settings.didAutoPowerEnableLowPowerMode = false
                        self.lowCPUSustainedStartDate = nil
                        self.highCPUSustainedStartDate = nil
                        self.savingsTracker.endAutoLowPowerSession(at: completionTime)
                    case (.external, _):
                        break
                    }

                    self.notifyStateChanged()
                    if let event = notificationEvent, self.settings.isNotificationsEnabled {
                        self.onAutomaticPowerTransition?(event)
                    }
                case .failure(let error):
                    if self.pendingTargetMode == target {
                        self.pendingTargetMode = nil
                    }
                    if let pmError = error as? PowerManagerError, pmError == .authorizationRequired {
                        self.isAuthorized = false
                    }
                    self.lastError = error.localizedDescription
                    self.notifyStateChanged()
                }
            }
            if synchronous || Thread.isMainThread {
                applyResult()
            } else {
                DispatchQueue.main.async(execute: applyResult)
            }
        }

        if synchronous {
            do {
                try powerManager.setBatteryPowerMode(target)
                handleCompletion(.success(target))
            } catch {
                handleCompletion(.failure(error))
            }
        } else if let systemPM = powerManager as? SystemPowerManager {
            systemPM.setBatteryPowerModeCoalesced(target, completion: handleCompletion)
        } else {
            powerCommandQueue.async { [weak self] in
                guard let self else { return }
                do {
                    try self.powerManager.setBatteryPowerMode(target)
                    handleCompletion(.success(target))
                } catch {
                    handleCompletion(.failure(error))
                }
            }
        }
    }

    private func notifyStateChanged() {
        onStateChanged?(state)
    }
}
