import Foundation

public struct AutoPowerState: Equatable, Sendable {
    public let isEnabled: Bool
    public let batteryPowerMode: PowerMode
    public let systemLowPowerEnabled: Bool
    public let powerSource: PowerSource
    public let batteryPercent: Int?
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

    // Rule engine, snooze, battery floor & diagnostics
    public let appRules: [AppRule]
    public let fullScreenAction: FullScreenAction
    public let hasAccessibilityPermission: Bool
    public let isFrontmostFullScreen: Bool
    public let frontmostAppName: String?
    public let isLowBatteryFloorEnabled: Bool
    public let lowBatteryFloorPercent: Int
    public let snoozeUntil: Date?
    public let lastDecisionReason: String

    // Floating HUD alert & notifications
    public let isHUDAlertEnabled: Bool
    public let hudAlertDurationSeconds: TimeInterval
    public let isNotificationsEnabled: Bool

    // Daily & lifetime savings state
    public let dailySavings: DailySavingsSnapshot

    public var isSnoozed: Bool {
        guard let snoozeUntil else { return false }
        return snoozeUntil > Date()
    }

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
        if snoozeUntil != nil {
            return "Snoozed"
        }
        if batteryPowerMode == .lowPower {
            return didAutoPowerEnableLowPowerMode ? "Low Power (Auto)" : "Low Power (Manual)"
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
    public var onModeAlertRequested: ((PowerMode, String) -> Void)?

    private let powerManager: PowerManaging
    private let powerSourceMonitor: PowerSourceMonitoring
    private let cpuMonitor: CPUUsageMonitoring
    private let appContextMonitor: AppContextMonitoring
    private let settings: AutoPowerSettingsStore
    private let savingsTracker: DailySavingsTracker
    private let snoozeTimer: ModeAlertTimerScheduling
    private let logger: DiagnosticsLogger
    private let now: () -> Date
    private let executePowerCommandsSynchronously: Bool

    private let powerCommandQueue = DispatchQueue(label: "com.autopower.pmset", qos: .userInitiated)

    private var batteryPowerMode: PowerMode = .normal
    private var systemLowPowerEnabled: Bool = false
    private var powerSource: PowerSource = .unknown
    private var batteryPercent: Int?
    private var isAuthorized: Bool = false
    private var isSleeping: Bool = false
    private var pendingTargetMode: PowerMode?
    private var lastError: String?
    private var isManualLowPowerOverride: Bool = false

    // Rule & snooze state
    private var appContext: AppContextSnapshot = AppContextSnapshot()
    private var snoozeUntil: Date?
    private var lastDecisionReason: String = "Monitoring CPU"

    // CPU trigger tracking
    private var latestCPUUsagePercent: Double?
    private var lowCPUSustainedStartDate: Date?
    private var highCPUSustainedStartDate: Date?
    private var cpuCooldownUntil: Date?

    public init(
        powerManager: PowerManaging,
        powerSourceMonitor: PowerSourceMonitoring,
        cpuMonitor: CPUUsageMonitoring? = nil,
        appContextMonitor: AppContextMonitoring? = nil,
        settings: AutoPowerSettingsStore = UserDefaultsSettingsStore(),
        snoozeTimer: ModeAlertTimerScheduling = DispatchModeAlertTimerScheduler(),
        calendar: Calendar = .autoupdatingCurrent,
        logger: DiagnosticsLogger = .shared,
        now: @escaping () -> Date = Date.init,
        executePowerCommandsSynchronously: Bool = false
    ) {
        self.powerManager = powerManager
        self.powerSourceMonitor = powerSourceMonitor
        self.cpuMonitor = cpuMonitor ?? HostCPUUsageMonitor(logger: logger)
        self.appContextMonitor = appContextMonitor ?? SystemAppContextMonitor(logger: logger)
        self.settings = settings
        self.savingsTracker = DailySavingsTracker(settings: settings, calendar: calendar)
        self.snoozeTimer = snoozeTimer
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

    public var isSnoozedNow: Bool {
        guard let until = snoozeUntil else { return false }
        return now() < until
    }

    public var snoozeRemainingSeconds: TimeInterval {
        guard let until = snoozeUntil else { return 0 }
        return max(0, until.timeIntervalSince(now()))
    }

    public var state: AutoPowerState {
        let currentTime = now()
        let activeSnooze: Date? = (snoozeUntil != nil && currentTime < snoozeUntil!) ? snoozeUntil : nil
        return AutoPowerState(
            isEnabled: settings.isEnabled,
            batteryPowerMode: batteryPowerMode,
            systemLowPowerEnabled: systemLowPowerEnabled,
            powerSource: powerSource,
            batteryPercent: batteryPercent,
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
            appRules: settings.appRules,
            fullScreenAction: settings.fullScreenAction,
            hasAccessibilityPermission: appContextMonitor.hasAccessibilityPermission,
            isFrontmostFullScreen: appContext.isFrontmostFullScreenOrMaximized,
            frontmostAppName: appContext.frontmostAppName,
            isLowBatteryFloorEnabled: settings.isLowBatteryFloorEnabled,
            lowBatteryFloorPercent: settings.lowBatteryFloorPercent,
            snoozeUntil: activeSnooze,
            lastDecisionReason: lastDecisionReason,
            isHUDAlertEnabled: settings.isHUDAlertEnabled,
            hudAlertDurationSeconds: settings.hudAlertDurationSeconds,
            isNotificationsEnabled: settings.isNotificationsEnabled,
            dailySavings: savingsTracker.snapshot(at: currentTime)
        )
    }

    public func start() {
        logger.info("AutoPower starting (enabled=\(settings.isEnabled), enter<=\(Int(settings.cpuThresholdPercent))%, wake>=\(Int(settings.cpuWakeThresholdPercent))%, sustain=\(Int(settings.cpuSustainedDurationSeconds))s, rules=\(settings.appRules.count)).")
        powerSourceMonitor.start()
        powerSource = powerSourceMonitor.currentPowerSource
        batteryPercent = powerSourceMonitor.currentBatteryPercent
        appContextMonitor.start()
        appContext = appContextMonitor.currentContext
        refreshSystemState()
        updateCPUMonitorLifecycle()
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func shutdown() {
        logger.info("AutoPower shutting down.")
        snoozeTimer.cancel()
        cpuMonitor.stop()
        appContextMonitor.stop()
        powerSourceMonitor.stop()
        savingsTracker.endAutoLowPowerSession(at: now())

        if settings.didAutoPowerEnableLowPowerMode {
            logger.info("Restoring Normal Power Mode on exit because AutoPower enabled Low Power Mode.")
            applyBatteryPowerMode(.normal, origin: .autoPower, decisionReason: "Restored on quit", synchronous: true)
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
        batteryPercent = powerSourceMonitor.currentBatteryPercent
        isAuthorized = powerManager.isAuthorizedForPowerControl()
        if isAuthorized, lastError == PowerManagerError.authorizationRequired.localizedDescription {
            lastError = nil
        }
        appContextMonitor.refresh()
        appContext = appContextMonitor.currentContext
        clearExpiredSnoozeIfNeeded()
        updateCPUMonitorLifecycle()
        notifyStateChanged()
    }

    public func listRunningApps() -> [RunningAppInfo] {
        appContextMonitor.listRunningApps()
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
            evaluateRulesNow()
        } else {
            snoozeTimer.cancel()
            snoozeUntil = nil
            cpuMonitor.stop()
            resetCPUTrackingState()
            savingsTracker.endAutoLowPowerSession(at: now())
            lastDecisionReason = "AutoPower disabled"
            if settings.didAutoPowerEnableLowPowerMode {
                logger.info("Restoring Normal Power Mode on disable because AutoPower enabled Low Power Mode.")
                applyBatteryPowerMode(.normal, origin: .autoPower, decisionReason: "AutoPower disabled", synchronous: executePowerCommandsSynchronously)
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
            evaluateRulesNow()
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
        evaluateRulesNow()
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

    public func upsertAppRule(_ rule: AppRule) {
        guard !rule.bundleIdentifier.isEmpty else { return }
        var rules = settings.appRules
        let targetID = rule.bundleIdentifier.lowercased()
        if let idx = rules.firstIndex(where: { $0.bundleIdentifier.lowercased() == targetID }) {
            rules[idx] = rule
        } else {
            rules.append(rule)
        }
        settings.appRules = rules
        logger.info("Saved app rule: \(rule.displayName) (\(rule.bundleIdentifier)) -> \(rule.mode.rawValue).")
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func removeAppRule(bundleIdentifier: String) {
        let targetID = bundleIdentifier.lowercased()
        var rules = settings.appRules
        rules.removeAll { $0.bundleIdentifier.lowercased() == targetID }
        settings.appRules = rules
        logger.info("Removed app rule for \(bundleIdentifier).")
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func setFullScreenAction(_ action: FullScreenAction) {
        guard settings.fullScreenAction != action else { return }
        settings.fullScreenAction = action
        logger.info("Full-screen window action updated to \(action.rawValue).")
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func setLowBatteryFloorEnabled(_ enabled: Bool) {
        guard settings.isLowBatteryFloorEnabled != enabled else { return }
        settings.isLowBatteryFloorEnabled = enabled
        logger.info("Low-battery floor \(enabled ? "enabled" : "disabled") (\(settings.lowBatteryFloorPercent)%).")
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func setLowBatteryFloorPercent(_ percent: Int) {
        let previous = settings.lowBatteryFloorPercent
        settings.lowBatteryFloorPercent = percent
        guard previous != settings.lowBatteryFloorPercent else { return }
        logger.info("Low-battery floor threshold updated to \(settings.lowBatteryFloorPercent)%.")
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func snooze(for seconds: TimeInterval) {
        let duration = max(60, seconds)
        let until = now().addingTimeInterval(duration)
        snoozeUntil = until
        lastDecisionReason = "Snoozed for \(DurationFormatter.formatCompact(duration))"
        logger.info("AutoPower snoozed for \(DurationFormatter.formatCompact(duration)).")
        snoozeTimer.schedule(after: duration) { [weak self] in
            self?.handleSnoozeExpired()
        }
        notifyStateChanged()
    }

    public func cancelSnooze() {
        guard snoozeUntil != nil else { return }
        snoozeTimer.cancel()
        snoozeUntil = nil
        lastDecisionReason = "Snooze ended — monitoring"
        logger.info("AutoPower snooze cancelled.")
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func setHUDAlertEnabled(_ enabled: Bool) {
        guard settings.isHUDAlertEnabled != enabled else { return }
        settings.isHUDAlertEnabled = enabled
        logger.info("Floating mode-change alert \(enabled ? "enabled" : "disabled").")
        notifyStateChanged()
    }

    public func setHUDAlertDuration(seconds: TimeInterval) {
        let previous = settings.hudAlertDurationSeconds
        settings.hudAlertDurationSeconds = seconds
        guard abs(previous - settings.hudAlertDurationSeconds) > 0.01 else { return }
        logger.info("Floating mode-change alert duration updated to \(Int(settings.hudAlertDurationSeconds))s.")
        notifyStateChanged()
    }

    public func setNotificationsEnabled(_ enabled: Bool) {
        guard settings.isNotificationsEnabled != enabled else { return }
        settings.isNotificationsEnabled = enabled
        logger.info("System notifications \(enabled ? "enabled" : "disabled").")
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
        lastDecisionReason = (mode == .lowPower) ? "Manual Low Power override" : "Manual Normal selection"

        applyBatteryPowerMode(mode, origin: .manual, decisionReason: lastDecisionReason, synchronous: executePowerCommandsSynchronously)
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

        appContextMonitor.onContextChanged = { [weak self] context in
            self?.handleAppContextChanged(context)
        }

        powerSourceMonitor.onPowerSourceChanged = { [weak self] newSource in
            self?.handlePowerSourceChanged(newSource)
        }

        powerSourceMonitor.onBatteryPercentChanged = { [weak self] percent in
            self?.handleBatteryPercentChanged(percent)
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

    public func handleAppContextChanged(_ context: AppContextSnapshot) {
        appContext = context
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func handleBatteryPercentChanged(_ percent: Int?) {
        batteryPercent = percent
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func handleCPUSample(_ usagePercent: Double) {
        let clamped = min(100.0, max(0.0, usagePercent))
        latestCPUUsagePercent = clamped

        clearExpiredSnoozeIfNeeded()
        guard settings.isEnabled, !isSleeping, powerSource == .battery, !isSnoozedNow else {
            notifyStateChanged()
            return
        }

        // If a higher-priority rule (Manual, App Rule, Full-Screen, or Low-Battery Floor) is active, it governs.
        if let overrideDecision = evaluateHighPriorityRule() {
            applyRuleDecision(overrideDecision)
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
            lowCPUSustainedStartDate = nil

            if batteryPowerMode == .lowPower && settings.didAutoPowerEnableLowPowerMode {
                if highCPUSustainedStartDate == nil {
                    highCPUSustainedStartDate = currentTime
                } else if currentTime.timeIntervalSince(highCPUSustainedStartDate!) >= Self.cpuWakeSustainedDurationSeconds {
                    highCPUSustainedStartDate = nil
                    cpuCooldownUntil = currentTime.addingTimeInterval(settings.cpuSpikeCooldownSeconds)
                    let reason = "CPU usage rose to \(Int(clamped.rounded()))% (≥ \(Int(wakeThreshold.rounded()))% for 5s)"
                    logger.info("\(reason); restoring Normal Power Mode with \(Int(settings.cpuSpikeCooldownSeconds))s cooldown.")
                    let event = PowerTransitionEvent(
                        targetMode: .normal,
                        title: "Low Power Mode Disabled — Normal Mode",
                        body: "Normal Power Mode restored — \(reason)"
                    )
                    applyBatteryPowerMode(.normal, origin: .autoPower, decisionReason: reason, notificationEvent: event, synchronous: executePowerCommandsSynchronously)
                }
            } else {
                highCPUSustainedStartDate = nil
                cpuCooldownUntil = currentTime.addingTimeInterval(settings.cpuSpikeCooldownSeconds)
            }
            notifyStateChanged()
            return
        }

        highCPUSustainedStartDate = nil

        if clamped <= threshold {
            if let until = cpuCooldownUntil, currentTime < until {
                lowCPUSustainedStartDate = nil
            } else {
                cpuCooldownUntil = nil
                if lowCPUSustainedStartDate == nil {
                    lowCPUSustainedStartDate = currentTime
                }
                evaluateLowCPUEntry()
            }
        }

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
            lastDecisionReason = "Paused on AC Power"
            if settings.didAutoPowerEnableLowPowerMode {
                logger.info("Plugged into AC Power; restoring battery Low Power Mode setting to Normal.")
                applyBatteryPowerMode(.normal, origin: .autoPower, decisionReason: "Paused on AC Power", synchronous: executePowerCommandsSynchronously)
            }
        case .battery:
            refreshBatteryModeFromSystem()
            updateCPUMonitorLifecycle()
            evaluateRulesNow()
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
        batteryPercent = powerSourceMonitor.currentBatteryPercent
        refreshBatteryModeFromSystem()
        logger.info("System did wake (source=\(powerSource.displayName), batteryMode=\(batteryPowerMode.rawValue)).")

        if batteryPowerMode == .lowPower && settings.didAutoPowerEnableLowPowerMode && powerSource == .battery {
            savingsTracker.beginAutoLowPowerSession(at: now())
        }
        clearExpiredSnoozeIfNeeded()
        updateCPUMonitorLifecycle()
        evaluateRulesNow()
        notifyStateChanged()
    }

    public func handleSnoozeExpired() {
        snoozeTimer.cancel()
        snoozeUntil = nil
        lastDecisionReason = "Snooze expired — monitoring"
        logger.info("AutoPower snooze expired; resuming rule evaluation.")
        evaluateRulesNow()
        notifyStateChanged()
    }

    // MARK: - Deterministic Rule Evaluation

    private struct RuleDecision {
        let mode: PowerMode
        let reason: String
        let isManual: Bool
    }

    /// Evaluates high-priority rules in deterministic precedence order:
    /// 1. Manual override
    /// 2. App rules (`Requires Normal` wins if both `Requires Normal` and `Strict Low Power` apps are active;
    ///    otherwise `Strict Low Power` or `Requires Normal`)
    /// 3. Full-screen / maximized window rule
    /// 4. Low-battery floor
    /// Returns nil when control falls through to the rolling 5s CPU trigger.
    private func evaluateHighPriorityRule() -> RuleDecision? {
        // 1. Manual Low Power override
        if isManualLowPowerOverride && batteryPowerMode == .lowPower {
            return RuleDecision(mode: .lowPower, reason: "Manual Low Power override", isManual: true)
        }

        // 2. Per-app rules across active running apps (+ frontmost)
        var activeIDs = appContext.runningBundleIDs
        if let frontID = appContext.frontmostBundleID {
            activeIDs.insert(frontID)
        }

        let matchingNormal = settings.appRules.first {
            $0.mode == .normal && activeIDs.contains($0.bundleIdentifier.lowercased())
        }
        let matchingLowPower = settings.appRules.first {
            $0.mode == .lowPower && activeIDs.contains($0.bundleIdentifier.lowercased())
        }

        if let normalRule = matchingNormal, matchingLowPower != nil {
            return RuleDecision(
                mode: .normal,
                reason: "App rule: \(normalRule.displayName) (Requires Normal wins)",
                isManual: false
            )
        }
        if let lowRule = matchingLowPower {
            return RuleDecision(
                mode: .lowPower,
                reason: "App rule: \(lowRule.displayName) (Strict Low Power)",
                isManual: false
            )
        }
        if let normalRule = matchingNormal {
            return RuleDecision(
                mode: .normal,
                reason: "App rule: \(normalRule.displayName) (Requires Normal)",
                isManual: false
            )
        }

        // 3. Full-screen / maximized window rule
        if appContext.isFrontmostFullScreenOrMaximized && settings.fullScreenAction != .ignore {
            let appLabel = appContext.frontmostAppName ?? "App"
            let target: PowerMode = (settings.fullScreenAction == .lowPower) ? .lowPower : .normal
            return RuleDecision(
                mode: target,
                reason: "Full-screen window (\(appLabel))",
                isManual: false
            )
        }

        // 4. Low-battery floor
        if settings.isLowBatteryFloorEnabled,
           let pct = batteryPercent,
           pct <= settings.lowBatteryFloorPercent {
            return RuleDecision(
                mode: .lowPower,
                reason: "Low-battery floor (\(pct)% ≤ \(settings.lowBatteryFloorPercent)%)",
                isManual: false
            )
        }

        return nil
    }

    private func evaluateRulesNow() {
        clearExpiredSnoozeIfNeeded()
        guard settings.isEnabled, !isSleeping, powerSource == .battery, !isSnoozedNow else {
            return
        }

        if let decision = evaluateHighPriorityRule() {
            applyRuleDecision(decision)
        } else {
            evaluateLowCPUEntry()
        }
    }

    private func applyRuleDecision(_ decision: RuleDecision) {
        lastDecisionReason = decision.reason
        guard !decision.isManual else { return }

        if batteryPowerMode != decision.mode {
            let title = (decision.mode == .lowPower)
                ? "Low Power Mode Enabled"
                : "Low Power Mode Disabled — Normal Mode"
            let event = PowerTransitionEvent(
                targetMode: decision.mode,
                title: title,
                body: "\(title) — \(decision.reason)"
            )
            applyBatteryPowerMode(
                decision.mode,
                origin: .autoPower,
                decisionReason: decision.reason,
                notificationEvent: event,
                synchronous: executePowerCommandsSynchronously
            )
        }
    }

    private func clearExpiredSnoozeIfNeeded() {
        if let until = snoozeUntil, now() >= until {
            snoozeTimer.cancel()
            snoozeUntil = nil
            lastDecisionReason = "Snooze expired — monitoring"
        }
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
        guard settings.isEnabled, !isSleeping, powerSource == .battery, !isSnoozedNow else { return }
        guard evaluateHighPriorityRule() == nil else { return }
        guard isLowCPUSustained else { return }
        guard batteryPowerMode != .lowPower else { return }

        let cpuPct = Int(settings.cpuThresholdPercent.rounded())
        let cpuDur = DurationFormatter.formatCompact(settings.cpuSustainedDurationSeconds)
        let reason = "CPU usage below \(cpuPct)% for \(cpuDur)"
        logger.info("Low-CPU sustained (\(reason)); switching to Low Power Mode.")
        let event = PowerTransitionEvent(
            targetMode: .lowPower,
            title: "Low Power Mode Enabled",
            body: "Low Power Mode enabled — \(reason)"
        )
        applyBatteryPowerMode(.lowPower, origin: .autoPower, decisionReason: reason, notificationEvent: event, synchronous: executePowerCommandsSynchronously)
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
        decisionReason: String,
        notificationEvent: PowerTransitionEvent? = nil,
        synchronous: Bool
    ) {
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
                    self.lastDecisionReason = decisionReason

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
                    if let event = notificationEvent {
                        if self.settings.isNotificationsEnabled {
                            self.onAutomaticPowerTransition?(event)
                        }
                        if self.settings.isHUDAlertEnabled {
                            self.onModeAlertRequested?(target, decisionReason)
                        }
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
