import Foundation

public protocol OneShotTimerScheduling: AnyObject {
    var isScheduled: Bool { get }
    func schedule(after delay: TimeInterval, handler: @escaping () -> Void)
    func cancel()
}

public final class DispatchOneShotTimerScheduler: OneShotTimerScheduling {
    private var timer: DispatchSourceTimer?
    private let queue: DispatchQueue

    public var isScheduled: Bool {
        timer != nil
    }

    public init(queue: DispatchQueue = .main) {
        self.queue = queue
    }

    deinit {
        cancel()
    }

    public func schedule(after delay: TimeInterval, handler: @escaping () -> Void) {
        cancel()
        let clampedDelay = max(0.05, delay)
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + clampedDelay, leeway: .milliseconds(500))
        source.setEventHandler { [weak self] in
            self?.cancel()
            handler()
        }
        timer = source
        source.resume()
    }

    public func cancel() {
        if let timer {
            timer.setEventHandler {}
            timer.cancel()
            self.timer = nil
        }
    }
}

public struct AutoPowerState: Equatable, Sendable {
    public let isEnabled: Bool
    public let batteryPowerMode: PowerMode
    public let systemLowPowerEnabled: Bool
    public let powerSource: PowerSource
    public let inactivityThresholdSeconds: TimeInterval
    public let includeMouseActivity: Bool
    public let hasInputMonitoringPermission: Bool
    public let isMonitoringInput: Bool
    public let isAuthorizedForPowerControl: Bool
    public let didAutoPowerEnableLowPowerMode: Bool
    public let isSleeping: Bool
    public let lastError: String?

    // Low-CPU trigger state
    public let isLowCPUTriggerEnabled: Bool
    public let cpuThresholdPercent: Double
    public let cpuWakeThresholdPercent: Double
    public let cpuSustainedDurationSeconds: TimeInterval
    public let cpuSpikeCooldownSeconds: TimeInterval
    public let triggerPolicy: TriggerPolicy
    public let effectiveTriggerPolicy: TriggerPolicy
    public let latestCPUUsagePercent: Double?
    public let isCPUMonitoring: Bool
    public let isInCPUCooldown: Bool
    public let autoLowPowerReason: AutoLowPowerReason?

    // Notifications
    public let isNotificationsEnabled: Bool

    // Daily & lifetime savings state
    public let dailySavings: DailySavingsSnapshot

    public var effectiveStatusSummary: String {
        if !isEnabled {
            return "Disabled"
        }
        if !hasInputMonitoringPermission || !isMonitoringInput {
            return "Needs Input Monitoring"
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
            if didAutoPowerEnableLowPowerMode {
                switch autoLowPowerReason {
                case .lowCPU:
                    return "Low Power (Low CPU)"
                case .both:
                    return "Low Power (Idle & CPU)"
                case .idle, .none:
                    return "Low Power (Idle)"
                }
            }
            return "Low Power (Manual)"
        }
        if effectiveTriggerPolicy != .idleOnly {
            return "Monitoring (\(effectiveTriggerPolicy.shortName))"
        }
        return "Monitoring Keyboard"
    }
}

public final class AutoPowerController {
    /// Percentage points above `cpuThresholdPercent` required to count as a CPU spike (prevents boundary flapping).
    public static let cpuHysteresisMarginPercent: Double = 5.0
    /// Minimum dwell time after a `lowCPU`-triggered Low Power entry before input activity can flip back to Normal.
    public static let minLowCPUDwellSeconds: TimeInterval = 5.0
    /// In `Either` policy, defer `lowCPU` entry while input was active within this recent window to avoid mid-action races.
    public static let activeInputDeferWindowSeconds: TimeInterval = 3.0
    /// Duration CPU must stay at or above `cpuWakeThresholdPercent` before waking from Low Power Mode.
    public static let cpuWakeSustainedDurationSeconds: TimeInterval = 5.0

    public var onStateChanged: ((AutoPowerState) -> Void)?
    public var onAutomaticPowerTransition: ((PowerTransitionEvent) -> Void)?

    private let powerManager: PowerManaging
    private let inputMonitor: InputMonitoring
    private let powerSourceMonitor: PowerSourceMonitoring
    private let cpuMonitor: CPUUsageMonitoring
    private let settings: AutoPowerSettingsStore
    private let savingsTracker: DailySavingsTracker
    private let timerScheduler: OneShotTimerScheduling
    private let logger: DiagnosticsLogger
    private let now: () -> Date
    private let executePowerCommandsSynchronously: Bool

    private let powerCommandQueue = DispatchQueue(label: "com.autopower.pmset", qos: .userInitiated)

    private var lastActivityDate: Date
    private var batteryPowerMode: PowerMode = .normal
    private var systemLowPowerEnabled: Bool = false
    private var powerSource: PowerSource = .unknown
    private var isAuthorized: Bool = false
    private var isSleeping: Bool = false
    private var pendingTargetMode: PowerMode?
    private var lastError: String?
    private var isManualLowPowerOverride: Bool = false

    // Low-CPU tracking
    private var latestCPUUsagePercent: Double?
    private var lowCPUSustainedStartDate: Date?
    private var highCPUSustainedStartDate: Date?
    private var cpuCooldownUntil: Date?
    private var autoLowPowerReason: AutoLowPowerReason?
    private var lastAutoLowPowerEntryDate: Date?

    public init(
        powerManager: PowerManaging,
        inputMonitor: InputMonitoring,
        powerSourceMonitor: PowerSourceMonitoring,
        cpuMonitor: CPUUsageMonitoring? = nil,
        settings: AutoPowerSettingsStore = UserDefaultsSettingsStore(),
        timerScheduler: OneShotTimerScheduling = DispatchOneShotTimerScheduler(),
        calendar: Calendar = .autoupdatingCurrent,
        logger: DiagnosticsLogger = .shared,
        now: @escaping () -> Date = Date.init,
        executePowerCommandsSynchronously: Bool = false
    ) {
        self.powerManager = powerManager
        self.inputMonitor = inputMonitor
        self.powerSourceMonitor = powerSourceMonitor
        self.cpuMonitor = cpuMonitor ?? HostCPUUsageMonitor(logger: logger)
        self.settings = settings
        self.savingsTracker = DailySavingsTracker(settings: settings, calendar: calendar)
        self.timerScheduler = timerScheduler
        self.logger = logger
        self.now = now
        self.executePowerCommandsSynchronously = executePowerCommandsSynchronously
        self.lastActivityDate = now()

        self.inputMonitor.includeMouseActivity = settings.includeMouseActivity
        bindCallbacks()
    }

    public var currentInactivityDuration: TimeInterval {
        max(0, now().timeIntervalSince(lastActivityDate))
    }

    public var currentSavingsSnapshot: DailySavingsSnapshot {
        savingsTracker.snapshot(at: now())
    }

    public var effectiveTriggerPolicy: TriggerPolicy {
        settings.isLowCPUTriggerEnabled ? settings.triggerPolicy : .idleOnly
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
            inactivityThresholdSeconds: settings.inactivityThresholdSeconds,
            includeMouseActivity: settings.includeMouseActivity,
            hasInputMonitoringPermission: inputMonitor.hasInputMonitoringPermission,
            isMonitoringInput: inputMonitor.isMonitoring,
            isAuthorizedForPowerControl: isAuthorized,
            didAutoPowerEnableLowPowerMode: settings.didAutoPowerEnableLowPowerMode,
            isSleeping: isSleeping,
            lastError: lastError,
            isLowCPUTriggerEnabled: settings.isLowCPUTriggerEnabled,
            cpuThresholdPercent: settings.cpuThresholdPercent,
            cpuWakeThresholdPercent: settings.cpuWakeThresholdPercent,
            cpuSustainedDurationSeconds: settings.cpuSustainedDurationSeconds,
            cpuSpikeCooldownSeconds: settings.cpuSpikeCooldownSeconds,
            triggerPolicy: settings.triggerPolicy,
            effectiveTriggerPolicy: effectiveTriggerPolicy,
            latestCPUUsagePercent: latestCPUUsagePercent,
            isCPUMonitoring: cpuMonitor.isMonitoring,
            isInCPUCooldown: isInCPUCooldown,
            autoLowPowerReason: autoLowPowerReason,
            isNotificationsEnabled: settings.isNotificationsEnabled,
            dailySavings: savingsTracker.snapshot(at: currentTime)
        )
    }

    public func start() {
        logger.info("AutoPower starting (enabled=\(settings.isEnabled), threshold=\(Int(settings.inactivityThresholdSeconds))s, mouse=\(settings.includeMouseActivity), lowCPU=\(settings.isLowCPUTriggerEnabled), policy=\(effectiveTriggerPolicy.rawValue)).")
        powerSourceMonitor.start()
        powerSource = powerSourceMonitor.currentPowerSource
        refreshSystemState()

        if settings.isEnabled {
            startMonitoringIfPossible()
            updateCPUMonitorLifecycle()
            evaluateTimerForCurrentState()
        }

        notifyStateChanged()
    }

    public func shutdown() {
        logger.info("AutoPower shutting down.")
        timerScheduler.cancel()
        inputMonitor.stop()
        cpuMonitor.stop()
        powerSourceMonitor.stop()
        savingsTracker.endAutoLowPowerSession(at: now())

        if settings.didAutoPowerEnableLowPowerMode {
            logger.info("Restoring Normal Power Mode on exit because AutoPower enabled Low Power Mode.")
            applyBatteryPowerMode(.normal, origin: .autoPower, reason: nil, synchronous: true)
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

        if settings.isEnabled && !inputMonitor.isMonitoring && inputMonitor.hasInputMonitoringPermission {
            _ = inputMonitor.start()
            evaluateTimerForCurrentState()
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
            lastActivityDate = now()
            resetCPUTrackingState()
            refreshSystemState()
            startMonitoringIfPossible()
            updateCPUMonitorLifecycle()
            evaluateTimerForCurrentState()
        } else {
            timerScheduler.cancel()
            inputMonitor.stop()
            cpuMonitor.stop()
            resetCPUTrackingState()
            savingsTracker.endAutoLowPowerSession(at: now())
            if settings.didAutoPowerEnableLowPowerMode {
                logger.info("Restoring Normal Power Mode on disable because AutoPower enabled Low Power Mode.")
                applyBatteryPowerMode(.normal, origin: .autoPower, reason: nil, synchronous: executePowerCommandsSynchronously)
            }
        }

        notifyStateChanged()
    }

    public func setInactivityThreshold(seconds: TimeInterval) {
        let previous = settings.inactivityThresholdSeconds
        settings.inactivityThresholdSeconds = seconds
        let updated = settings.inactivityThresholdSeconds
        guard previous != updated else { return }

        logger.info("Inactivity threshold updated to \(Int(updated))s.")
        if settings.isEnabled && !isSleeping && powerSource == .battery {
            timerScheduler.cancel()
            evaluateTriggersAndTimer()
        }
        notifyStateChanged()
    }

    public func setIncludeMouseActivity(_ includeMouse: Bool) {
        guard settings.includeMouseActivity != includeMouse else { return }
        settings.includeMouseActivity = includeMouse
        inputMonitor.includeMouseActivity = includeMouse
        logger.info("Mouse activity detection \(includeMouse ? "enabled" : "disabled").")
        notifyStateChanged()
    }

    public func setLowCPUTriggerEnabled(_ enabled: Bool) {
        guard settings.isLowCPUTriggerEnabled != enabled else { return }
        settings.isLowCPUTriggerEnabled = enabled
        logger.info("Low-CPU trigger \(enabled ? "enabled" : "disabled") (policy=\(effectiveTriggerPolicy.rawValue)).")
        resetCPUTrackingState()
        updateCPUMonitorLifecycle()
        evaluateTimerForCurrentState()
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
        if settings.isEnabled && !isSleeping && powerSource == .battery && effectiveTriggerPolicy != .idleOnly {
            if let latest = latestCPUUsagePercent, latest <= updated, lowCPUSustainedStartDate == nil, !isInCPUCooldown {
                lowCPUSustainedStartDate = now()
            }
            evaluateTriggersAndTimer()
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
        if settings.isEnabled && !isSleeping && powerSource == .battery && effectiveTriggerPolicy != .idleOnly {
            evaluateTriggersAndTimer()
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

    public func setTriggerPolicy(_ policy: TriggerPolicy) {
        guard settings.triggerPolicy != policy else { return }
        settings.triggerPolicy = policy
        logger.info("Trigger policy updated to \(policy.rawValue).")
        resetCPUTrackingState()
        updateCPUMonitorLifecycle()
        evaluateTimerForCurrentState()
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
        autoLowPowerReason = nil
        isManualLowPowerOverride = (mode == .lowPower)
        savingsTracker.endAutoLowPowerSession(at: now())

        if mode == .normal {
            lastActivityDate = now()
            lowCPUSustainedStartDate = nil
        } else {
            timerScheduler.cancel()
        }
        applyBatteryPowerMode(mode, origin: .manual, reason: nil, synchronous: executePowerCommandsSynchronously)
        if mode == .normal {
            evaluateTimerForCurrentState()
        }
        notifyStateChanged()
    }

    @discardableResult
    public func requestInputMonitoringPermission() -> Bool {
        let granted = inputMonitor.requestPermission()
        if granted && settings.isEnabled {
            _ = inputMonitor.start()
            evaluateTimerForCurrentState()
        }
        notifyStateChanged()
        return granted
    }

    public func installOneTimeAuthorization() -> Result<Void, Error> {
        do {
            try powerManager.installOneTimeAuthorization()
            isAuthorized = powerManager.isAuthorizedForPowerControl()
            lastError = nil
            evaluateTimerForCurrentState()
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
        inputMonitor.onActivity = { [weak self] kind in
            self?.handleInputActivity(kind)
        }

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

    public func handleInputActivity(_ kind: InputEventKind) {
        if kind == .mouse && !settings.includeMouseActivity {
            return
        }

        let currentTime = now()
        lastActivityDate = currentTime

        guard settings.isEnabled, !isSleeping, powerSource == .battery else {
            return
        }

        // Respect explicit manual Low Power Mode selection; do not override it on mouse/keyboard activity.
        if isManualLowPowerOverride && batteryPowerMode == .lowPower {
            return
        }

        // Avoid duplicate wake logs/commands while a Normal transition is already in flight.
        if pendingTargetMode == .normal {
            return
        }

        if batteryPowerMode == .lowPower || pendingTargetMode == .lowPower {
            // Prevent zero-dwell sub-second flapping immediately after a Low-CPU entry.
            if autoLowPowerReason == .lowCPU,
               let enteredAt = lastAutoLowPowerEntryDate,
               currentTime.timeIntervalSince(enteredAt) < Self.minLowCPUDwellSeconds {
                return
            }

            // Waking from Low Power Mode resets entry/wake timers and applies cooldown.
            lowCPUSustainedStartDate = nil
            highCPUSustainedStartDate = nil
            lastAutoLowPowerEntryDate = nil
            if effectiveTriggerPolicy != .idleOnly {
                cpuCooldownUntil = currentTime.addingTimeInterval(settings.cpuSpikeCooldownSeconds)
            }
            logger.info("Activity detected (\(kind)); switching immediately to Normal Power Mode.")
            let wakeLabel = (kind == .mouse) ? "Mouse activity detected" : "Keyboard activity detected"
            let event = PowerTransitionEvent(
                targetMode: .normal,
                title: "Normal Power Mode Restored",
                body: "Normal Power Mode restored — \(wakeLabel)"
            )
            applyBatteryPowerMode(.normal, origin: .autoPower, reason: nil, notificationEvent: event, synchronous: executePowerCommandsSynchronously)
            if usesIdleTrigger {
                armInactivityTimer(delay: settings.inactivityThresholdSeconds)
            }
        } else {
            // In Normal Power Mode: do NOT wipe `lowCPUSustainedStartDate` for `either` or `lowCPUOnly`,
            // so mouse movements or light activity do not prevent sustained Low-CPU from triggering.
            if usesIdleTrigger && !timerScheduler.isScheduled {
                armInactivityTimer(delay: settings.inactivityThresholdSeconds)
            }
        }
    }

    public func handleCPUSample(_ usagePercent: Double) {
        let clamped = min(100.0, max(0.0, usagePercent))
        latestCPUUsagePercent = clamped

        let policy = effectiveTriggerPolicy
        guard settings.isEnabled, !isSleeping, powerSource == .battery, policy != .idleOnly else {
            notifyStateChanged()
            return
        }

        let currentTime = now()
        let threshold = settings.cpuThresholdPercent
        let spikeExitThreshold = min(
            UserDefaultsSettingsStore.maxCPUWakeThresholdPercent,
            max(threshold + 1.0, settings.cpuWakeThresholdPercent)
        )

        if clamped >= spikeExitThreshold {
            // CPU above wake threshold: clear sustained low-CPU window.
            lowCPUSustainedStartDate = nil

            if batteryPowerMode == .lowPower && settings.didAutoPowerEnableLowPowerMode {
                let shouldWakeOnSpike = (policy == .lowCPUOnly) || (policy == .both) || (policy == .either)
                if shouldWakeOnSpike {
                    if highCPUSustainedStartDate == nil {
                        highCPUSustainedStartDate = currentTime
                    } else if currentTime.timeIntervalSince(highCPUSustainedStartDate!) >= Self.cpuWakeSustainedDurationSeconds {
                        highCPUSustainedStartDate = nil
                        lastAutoLowPowerEntryDate = nil
                        cpuCooldownUntil = currentTime.addingTimeInterval(settings.cpuSpikeCooldownSeconds)
                        lastActivityDate = currentTime
                        logger.info("CPU sustained above wake threshold (\(String(format: "%.1f", clamped))% >= \(String(format: "%.1f", spikeExitThreshold))% for \(Int(Self.cpuWakeSustainedDurationSeconds))s); restoring Normal Power Mode with \(Int(settings.cpuSpikeCooldownSeconds))s cooldown.")
                        let event = PowerTransitionEvent(
                            targetMode: .normal,
                            title: "Normal Power Mode Restored",
                            body: "Normal Power Mode restored — CPU usage rose to \(Int(clamped.rounded()))%"
                        )
                        applyBatteryPowerMode(.normal, origin: .autoPower, reason: nil, notificationEvent: event, synchronous: executePowerCommandsSynchronously)
                        if usesIdleTrigger {
                            armInactivityTimer(delay: settings.inactivityThresholdSeconds)
                        }
                    }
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
                // Still in post-spike cooldown; do not start sustained timer yet.
                lowCPUSustainedStartDate = nil
            } else {
                cpuCooldownUntil = nil
                if lowCPUSustainedStartDate == nil {
                    lowCPUSustainedStartDate = currentTime
                }
                evaluateTriggersAndTimer()
            }
        }
        // Between `threshold` and `spikeExitThreshold` is the hysteresis deadband: preserve current state without flapping.

        notifyStateChanged()
    }

    public func handlePowerSourceChanged(_ newSource: PowerSource) {
        guard powerSource != newSource else { return }
        let previous = powerSource
        powerSource = newSource
        logger.info("Power source changed: \(previous.displayName) -> \(newSource.displayName).")

        switch newSource {
        case .acPower:
            timerScheduler.cancel()
            cpuMonitor.stop()
            resetCPUTrackingState()
            savingsTracker.endAutoLowPowerSession(at: now())
            if settings.didAutoPowerEnableLowPowerMode {
                logger.info("Plugged into AC Power; restoring battery Low Power Mode setting to Normal.")
                applyBatteryPowerMode(.normal, origin: .autoPower, reason: nil, synchronous: executePowerCommandsSynchronously)
            }
        case .battery:
            refreshBatteryModeFromSystem()
            updateCPUMonitorLifecycle()
            if settings.isEnabled && !isSleeping {
                evaluateTriggersAndTimer()
            }
        case .unknown:
            timerScheduler.cancel()
            cpuMonitor.stop()
            savingsTracker.endAutoLowPowerSession(at: now())
        }

        notifyStateChanged()
    }

    public func handleSystemPowerStateChanged(_ isLowPower: Bool) {
        systemLowPowerEnabled = isLowPower
        refreshBatteryModeFromSystem()

        if powerSource == .battery {
            if batteryPowerMode == .normal {
                isManualLowPowerOverride = false
                if settings.didAutoPowerEnableLowPowerMode && pendingTargetMode != .lowPower {
                    settings.didAutoPowerEnableLowPowerMode = false
                    autoLowPowerReason = nil
                    savingsTracker.endAutoLowPowerSession(at: now())
                }
                evaluateTimerForCurrentState()
            } else if batteryPowerMode == .lowPower {
                timerScheduler.cancel()
            }
        }

        notifyStateChanged()
    }

    public func handleSystemWillSleep() {
        isSleeping = true
        timerScheduler.cancel()
        cpuMonitor.stop()
        resetCPUTrackingState()
        savingsTracker.endAutoLowPowerSession(at: now())
        logger.info("System will sleep; paused inactivity timer, CPU monitor, and savings session.")
        notifyStateChanged()
    }

    public func handleSystemDidWake() {
        isSleeping = false
        powerSource = powerSourceMonitor.currentPowerSource
        refreshBatteryModeFromSystem()
        logger.info("System did wake (source=\(powerSource.displayName), batteryMode=\(batteryPowerMode.rawValue)).")

        if batteryPowerMode == .normal {
            lastActivityDate = now()
        } else if batteryPowerMode == .lowPower && settings.didAutoPowerEnableLowPowerMode && powerSource == .battery {
            savingsTracker.beginAutoLowPowerSession(at: now())
        }
        updateCPUMonitorLifecycle()
        evaluateTimerForCurrentState()
        notifyStateChanged()
    }

    // MARK: - Internal Scheduling & Power Application

    private var usesIdleTrigger: Bool {
        effectiveTriggerPolicy != .lowCPUOnly
    }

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
        let shouldRunCPU = settings.isEnabled
            && !isSleeping
            && powerSource == .battery
            && effectiveTriggerPolicy != .idleOnly

        if shouldRunCPU {
            if !cpuMonitor.isMonitoring {
                cpuMonitor.start(interval: HostCPUUsageMonitor.defaultSampleInterval)
            }
        } else if cpuMonitor.isMonitoring {
            cpuMonitor.stop()
            latestCPUUsagePercent = nil
            lowCPUSustainedStartDate = nil
            cpuCooldownUntil = nil
        }
    }

    private func startMonitoringIfPossible() {
        guard !inputMonitor.isMonitoring else { return }
        _ = inputMonitor.start()
    }

    private func evaluateTimerForCurrentState() {
        guard settings.isEnabled,
              !isSleeping,
              powerSource == .battery,
              inputMonitor.isMonitoring,
              batteryPowerMode == .normal,
              usesIdleTrigger else {
            timerScheduler.cancel()
            return
        }

        let remaining = settings.inactivityThresholdSeconds - currentInactivityDuration
        if remaining <= 0 {
            handleInactivityTimerFired()
        } else {
            armInactivityTimer(delay: remaining)
        }
    }

    private func evaluateTriggersAndTimer() {
        guard settings.isEnabled, !isSleeping, powerSource == .battery else {
            timerScheduler.cancel()
            return
        }

        let policy = effectiveTriggerPolicy
        let idleMet = currentInactivityDuration >= settings.inactivityThresholdSeconds
        let cpuMet = isLowCPUSustained

        let triggeredReason: AutoLowPowerReason?
        switch policy {
        case .idleOnly:
            triggeredReason = (inputMonitor.isMonitoring && idleMet) ? .idle : nil
        case .lowCPUOnly:
            triggeredReason = cpuMet ? .lowCPU : nil
        case .either:
            if inputMonitor.isMonitoring && idleMet && cpuMet {
                triggeredReason = .both
            } else if inputMonitor.isMonitoring && idleMet {
                triggeredReason = .idle
            } else if cpuMet {
                // Avoid triggering Low-CPU in the exact same moment as active mouse/keyboard input.
                if currentInactivityDuration >= Self.activeInputDeferWindowSeconds {
                    triggeredReason = .lowCPU
                } else {
                    triggeredReason = nil
                }
            } else {
                triggeredReason = nil
            }
        case .both:
            triggeredReason = (inputMonitor.isMonitoring && idleMet && cpuMet) ? .both : nil
        }

        if let reason = triggeredReason {
            if batteryPowerMode != .lowPower {
                logger.info("Trigger condition met (\(reason.rawValue), policy=\(policy.rawValue)); switching to Low Power Mode.")
                let event = makeLowPowerTransitionEvent(for: reason)
                applyBatteryPowerMode(.lowPower, origin: .autoPower, reason: reason, notificationEvent: event, synchronous: executePowerCommandsSynchronously)
            }
            timerScheduler.cancel()
        } else if batteryPowerMode == .normal && usesIdleTrigger && inputMonitor.isMonitoring {
            let remaining = settings.inactivityThresholdSeconds - currentInactivityDuration
            if remaining > 0 {
                armInactivityTimer(delay: remaining)
            }
        }
    }

    private func armInactivityTimer(delay: TimeInterval) {
        timerScheduler.schedule(after: delay) { [weak self] in
            self?.handleInactivityTimerFired()
        }
    }

    private func handleInactivityTimerFired() {
        guard settings.isEnabled, !isSleeping, powerSource == .battery, usesIdleTrigger else {
            return
        }

        let elapsed = currentInactivityDuration
        let threshold = settings.inactivityThresholdSeconds
        if elapsed >= threshold {
            evaluateTriggersAndTimer()
        } else if batteryPowerMode == .normal {
            armInactivityTimer(delay: threshold - elapsed)
        }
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

    private func makeLowPowerTransitionEvent(for reason: AutoLowPowerReason) -> PowerTransitionEvent {
        let idleText = DurationFormatter.formatCompact(settings.inactivityThresholdSeconds)
        let cpuPct = Int(settings.cpuThresholdPercent.rounded())
        let cpuDur = DurationFormatter.formatCompact(settings.cpuSustainedDurationSeconds)
        let body: String
        switch reason {
        case .idle:
            body = "Low Power Mode enabled — Inactive for \(idleText)"
        case .lowCPU:
            body = "Low Power Mode enabled — CPU usage below \(cpuPct)% for \(cpuDur)"
        case .both:
            body = "Low Power Mode enabled — Inactive for \(idleText) & CPU below \(cpuPct)% for \(cpuDur)"
        }
        return PowerTransitionEvent(
            targetMode: .lowPower,
            title: "Low Power Mode Enabled",
            body: body
        )
    }

    private func applyBatteryPowerMode(
        _ target: PowerMode,
        origin: PowerModeOrigin,
        reason: AutoLowPowerReason?,
        notificationEvent: PowerTransitionEvent? = nil,
        synchronous: Bool
    ) {
        // Avoid redundant pmset invocations if already in the requested state.
        if batteryPowerMode == target && pendingTargetMode == nil {
            if origin == .autoPower && target == .normal {
                settings.didAutoPowerEnableLowPowerMode = false
                autoLowPowerReason = nil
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
                        self.autoLowPowerReason = reason ?? .idle
                        self.lastAutoLowPowerEntryDate = completionTime
                        self.highCPUSustainedStartDate = nil
                        self.timerScheduler.cancel()
                        self.savingsTracker.beginAutoLowPowerSession(at: completionTime)
                    case (.autoPower, .normal):
                        self.settings.didAutoPowerEnableLowPowerMode = false
                        self.autoLowPowerReason = nil
                        self.lastAutoLowPowerEntryDate = nil
                        self.highCPUSustainedStartDate = nil
                        self.savingsTracker.endAutoLowPowerSession(at: completionTime)
                    case (.manual, _):
                        self.settings.didAutoPowerEnableLowPowerMode = false
                        self.autoLowPowerReason = nil
                        self.lastAutoLowPowerEntryDate = nil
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
