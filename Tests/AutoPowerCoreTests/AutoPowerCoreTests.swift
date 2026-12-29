import AutoPowerCore
import Foundation
import XCTest

private final class MockPowerManager: PowerManaging {
    var batteryMode: PowerMode = .normal
    var acMode: PowerMode = .normal
    var systemLowPowerEnabled: Bool = false
    var authorized: Bool = true
    var setModeCalls: [PowerMode] = []
    var shouldFailNextSetWith: Error?

    func readCurrentState() -> PowerModeSnapshot {
        PowerModeSnapshot(
            batteryMode: batteryMode,
            acMode: acMode,
            systemLowPowerEnabled: systemLowPowerEnabled
        )
    }

    func isAuthorizedForPowerControl() -> Bool {
        authorized
    }

    func setBatteryPowerMode(_ mode: PowerMode) throws {
        if let error = shouldFailNextSetWith {
            shouldFailNextSetWith = nil
            throw error
        }
        setModeCalls.append(mode)
        batteryMode = mode
        systemLowPowerEnabled = (mode == .lowPower)
    }

    func installOneTimeAuthorization() throws {
        authorized = true
    }

    func revokeOneTimeAuthorization() throws {
        authorized = false
    }
}

private final class MockPowerSourceMonitor: PowerSourceMonitoring {
    var currentPowerSource: PowerSource = .battery
    var currentBatteryPercent: Int? = 80
    var onPowerSourceChanged: ((PowerSource) -> Void)?
    var onBatteryPercentChanged: ((Int?) -> Void)?
    var onSystemPowerStateChanged: ((Bool) -> Void)?
    var onSystemWillSleep: (() -> Void)?
    var onSystemDidWake: (() -> Void)?

    func start() {}
    func stop() {}

    func simulatePowerSource(_ source: PowerSource) {
        currentPowerSource = source
        onPowerSourceChanged?(source)
    }

    func simulateBatteryPercent(_ percent: Int?) {
        currentBatteryPercent = percent
        onBatteryPercentChanged?(percent)
    }

    func simulateSleep() {
        onSystemWillSleep?()
    }

    func simulateWake() {
        onSystemDidWake?()
    }
}

private final class MockAppContextMonitor: AppContextMonitoring {
    var currentContext: AppContextSnapshot = AppContextSnapshot()
    var hasAccessibilityPermission: Bool = true
    var onContextChanged: ((AppContextSnapshot) -> Void)?
    var runningAppsList: [RunningAppInfo] = []

    func start() {}
    func stop() {}
    func refresh() {}
    func listRunningApps() -> [RunningAppInfo] { runningAppsList }

    func simulateContext(_ context: AppContextSnapshot) {
        currentContext = context
        onContextChanged?(context)
    }
}

private final class FakeModeAlertTimerScheduler: ModeAlertTimerScheduling {
    private(set) var scheduledDelay: TimeInterval?
    private var handler: (() -> Void)?
    private(set) var scheduleCount: Int = 0

    var isScheduled: Bool { handler != nil }

    func schedule(after delay: TimeInterval, handler: @escaping () -> Void) {
        scheduleCount += 1
        scheduledDelay = delay
        self.handler = handler
    }

    func cancel() {
        scheduledDelay = nil
        handler = nil
    }

    func fire() {
        guard let currentHandler = handler else { return }
        scheduledDelay = nil
        handler = nil
        currentHandler()
    }
}

private final class MockCPUMonitor: CPUUsageMonitoring {
    var latestUsagePercent: Double?
    var isMonitoring: Bool = false
    var onSample: ((Double) -> Void)?

    func start(interval: TimeInterval) {
        isMonitoring = true
    }

    func stop() {
        isMonitoring = false
    }

    func emit(usagePercent: Double) {
        latestUsagePercent = usagePercent
        onSample?(usagePercent)
    }
}

private final class InMemorySettingsStore: AutoPowerSettingsStore {
    var isEnabled: Bool = true
    var didAutoPowerEnableLowPowerMode: Bool = false

    var cpuThresholdPercent: Double = 60.0
    var cpuWakeThresholdPercent: Double = 75.0
    var cpuSustainedDurationSeconds: TimeInterval = 60.0
    var cpuSpikeCooldownSeconds: TimeInterval = 30.0
    var appRules: [AppRule] = []
    var fullScreenAction: FullScreenAction = .ignore
    var isLowBatteryFloorEnabled: Bool = false
    var lowBatteryFloorPercent: Int = 20
    var isHUDAlertEnabled: Bool = true
    var hudAlertDurationSeconds: TimeInterval = 10.0
    var isNotificationsEnabled: Bool = true

    var assumedDeltaWatts: Double = 2.5
    var gridEmissionFactorGramsPerKWh: Double = 708.0
    var nominalPackWattHours: Double = 52.6
    var savingsDayKey: String = ""
    var dailyAutoLowPowerSeconds: TimeInterval = 0
    var lifetimeAutoLowPowerSeconds: TimeInterval = 0
}

final class AutoPowerCoreTests: XCTestCase {
    private var currentTime = Date(timeIntervalSince1970: 1_767_000_000)

    private func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func makeHarness(
        batteryMode: PowerMode = .normal,
        powerSource: PowerSource = .battery,
        batteryPercent: Int? = 80,
        cpuThreshold: Double = 60.0,
        cpuWakeThreshold: Double? = nil,
        cpuSustained: TimeInterval = 60.0,
        cpuCooldown: TimeInterval = 30.0,
        calendar: Calendar? = nil
    ) -> (
        controller: AutoPowerController,
        power: MockPowerManager,
        source: MockPowerSourceMonitor,
        cpu: MockCPUMonitor,
        appContext: MockAppContextMonitor,
        snoozeTimer: FakeModeAlertTimerScheduler,
        settings: InMemorySettingsStore
    ) {
        let power = MockPowerManager()
        power.batteryMode = batteryMode
        power.systemLowPowerEnabled = (batteryMode == .lowPower)

        let source = MockPowerSourceMonitor()
        source.currentPowerSource = powerSource
        source.currentBatteryPercent = batteryPercent
        let cpu = MockCPUMonitor()
        let appContext = MockAppContextMonitor()
        let snoozeTimer = FakeModeAlertTimerScheduler()

        let settings = InMemorySettingsStore()
        settings.cpuThresholdPercent = cpuThreshold
        settings.cpuWakeThresholdPercent = cpuWakeThreshold ?? UserDefaultsSettingsStore.defaultWakeThreshold(for: cpuThreshold)
        settings.cpuSustainedDurationSeconds = cpuSustained
        settings.cpuSpikeCooldownSeconds = cpuCooldown

        let logger = DiagnosticsLogger(logDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("AutoPowerTests"))

        let controller = AutoPowerController(
            powerManager: power,
            powerSourceMonitor: source,
            cpuMonitor: cpu,
            appContextMonitor: appContext,
            settings: settings,
            snoozeTimer: snoozeTimer,
            calendar: calendar ?? utcCalendar(),
            logger: logger,
            now: { [unowned self] in self.currentTime },
            executePowerCommandsSynchronously: true
        )
        return (controller, power, source, cpu, appContext, snoozeTimer, settings)
    }

    // MARK: - CPU-Only Enter / Hold / Wake Hysteresis & Cooldown

    func testCPUOnlyEnterHoldAndSustainedWakeWithHysteresisAndCooldown() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            cpuThreshold: 60.0,
            cpuWakeThreshold: 75.0,
            cpuSustained: 60.0,
            cpuCooldown: 30.0
        )
        h.controller.start()
        XCTAssertTrue(h.cpu.isMonitoring)

        // Start low-CPU window at t=0
        h.cpu.emit(usagePercent: 40.0)
        XCTAssertEqual(h.power.setModeCalls, [])

        // At t=50s still below 60s sustain
        currentTime = currentTime.addingTimeInterval(50)
        h.cpu.emit(usagePercent: 58.0)
        XCTAssertEqual(h.power.setModeCalls, [])

        // At t=60s sustain met -> enters Low Power Mode (no redundant calls on further low samples)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 55.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertTrue(h.settings.didAutoPowerEnableLowPowerMode)

        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 20.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // 68% is inside the hysteresis deadband (60%..75%) -> holds Low Power Mode without flapping
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 68.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // Transient spike >= 75% then drops back below 75% after 3s -> does NOT wake prematurely
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 80.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        currentTime = currentTime.addingTimeInterval(3)
        h.cpu.emit(usagePercent: 50.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // Sustained >= 75% for 5s -> cleanly wakes to Normal Power Mode & enters 30s cooldown
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 78.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 79.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertFalse(h.settings.didAutoPowerEnableLowPowerMode)
        XCTAssertTrue(h.controller.isInCPUCooldown)

        // Drop back to 25% during cooldown (t+10s) -> must NOT start sustain window yet
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 25.0)
        XCTAssertTrue(h.controller.isInCPUCooldown)

        // After 30s cooldown ends, fresh 60s sustain re-enters Low Power Mode
        currentTime = currentTime.addingTimeInterval(25)
        h.cpu.emit(usagePercent: 25.0)
        XCTAssertFalse(h.controller.isInCPUCooldown)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])

        currentTime = currentTime.addingTimeInterval(60)
        h.cpu.emit(usagePercent: 25.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])
    }

    func testHighCPUThresholdUpTo89PercentAndWakeCappingAt95Percent() {
        let suiteName = "AutoPowerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = UserDefaultsSettingsStore(defaults: defaults)
        XCTAssertEqual(store.cpuThresholdPercent, 60.0)
        XCTAssertEqual(store.cpuWakeThresholdPercent, 75.0)

        store.cpuThresholdPercent = 94.0
        XCTAssertEqual(store.cpuThresholdPercent, 89.0)
        store.cpuWakeThresholdPercent = 99.0
        XCTAssertEqual(store.cpuWakeThresholdPercent, 95.0)
        XCTAssertEqual(UserDefaultsSettingsStore.defaultWakeThreshold(for: 85.0), 95.0)

        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            cpuThreshold: 89.0,
            cpuWakeThreshold: 95.0,
            cpuSustained: 10.0,
            cpuCooldown: 5.0
        )
        h.controller.start()

        h.cpu.emit(usagePercent: 88.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 89.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // 92% stays in hysteresis band (< 95%)
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 92.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // 95% sustained for 5s wakes to Normal
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 95.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 95.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
    }

    // MARK: - Power Lifecycle, Manual Respect & Notifications

    func testRestoresNormalOnDisableAndExitOnlyWhenAutoPowerEnabledLowPower() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, cpuSustained: 10.0)
        h.controller.start()

        h.cpu.emit(usagePercent: 20.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 20.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertTrue(h.settings.didAutoPowerEnableLowPowerMode)

        // Disabling AutoPower restores Normal Power Mode
        h.controller.setEnabled(false)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertFalse(h.cpu.isMonitoring)

        // Re-enable and manually select Low Power Mode -> CPU spikes and shutdown must NOT override manual LPM
        h.controller.setEnabled(true)
        h.controller.setManualPowerMode(.lowPower)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])

        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 90.0)
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 90.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])

        h.controller.shutdown()
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])
    }

    func testRestoresNormalOnShutdownWhenAutoPowerEnabledLowPower() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, cpuSustained: 10.0)
        h.controller.start()

        h.cpu.emit(usagePercent: 20.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 20.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        h.controller.shutdown()
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertFalse(h.settings.didAutoPowerEnableLowPowerMode)
    }

    func testACBatteryAndSleepWakeTransitions() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, cpuSustained: 10.0)
        h.controller.start()
        XCTAssertTrue(h.cpu.isMonitoring)

        h.cpu.emit(usagePercent: 20.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 20.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // AC pauses CPU monitor and restores Normal
        h.source.simulatePowerSource(.acPower)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertFalse(h.cpu.isMonitoring)

        // Battery resumes CPU monitor
        h.source.simulatePowerSource(.battery)
        XCTAssertTrue(h.cpu.isMonitoring)

        // Sleep pauses CPU monitor, wake resumes it
        h.source.simulateSleep()
        XCTAssertFalse(h.cpu.isMonitoring)
        h.source.simulateWake()
        XCTAssertTrue(h.cpu.isMonitoring)
    }

    func testAutomaticNotificationsAndToggle() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            cpuThreshold: 60.0,
            cpuWakeThreshold: 75.0,
            cpuSustained: 60.0,
            cpuCooldown: 10.0
        )
        var events: [PowerTransitionEvent] = []
        h.controller.onAutomaticPowerTransition = { events.append($0) }
        h.controller.start()

        h.cpu.emit(usagePercent: 25.0)
        currentTime = currentTime.addingTimeInterval(60)
        h.cpu.emit(usagePercent: 25.0)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].targetMode, .lowPower)
        XCTAssertTrue(events[0].body.contains("CPU usage below 60% for 1m"))

        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 82.0)
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 82.0)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[1].targetMode, .normal)
        XCTAssertTrue(events[1].body.contains("CPU usage rose to 82%"))

        // Disabling notifications suppresses events without blocking transitions
        h.controller.setNotificationsEnabled(false)
        currentTime = currentTime.addingTimeInterval(15)
        h.cpu.emit(usagePercent: 25.0)
        currentTime = currentTime.addingTimeInterval(60)
        h.cpu.emit(usagePercent: 25.0)
        XCTAssertEqual(h.controller.state.batteryPowerMode, .lowPower)
        XCTAssertEqual(events.count, 2)
    }

    // MARK: - Daily & Lifetime Savings + Coalescer + Parser

    func testDailyAndLifetimeSavingsExcludeManualAndSleepAndRolloverAtMidnight() {
        let cal = utcCalendar()
        currentTime = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 23, minute: 50, second: 0))!
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, cpuSustained: 10.0, calendar: cal)
        h.controller.start()

        // Enter AutoPower LPM at 23:50:10
        h.cpu.emit(usagePercent: 20.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 20.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // 5 minutes before midnight -> 300s today and lifetime
        currentTime = currentTime.addingTimeInterval(300)
        let beforeMidnight = h.controller.currentSavingsSnapshot
        XCTAssertEqual(beforeMidnight.dayKey, "2026-12-29")
        XCTAssertEqual(beforeMidnight.autoLowPowerSeconds, 300, accuracy: 0.1)
        XCTAssertEqual(beforeMidnight.lifetimeAutoLowPowerSeconds, 300, accuracy: 0.1)

        // Cross midnight to 00:15:10 -> today resets to post-midnight 910s, lifetime preserves full 1500s
        currentTime = currentTime.addingTimeInterval(1200)
        let afterMidnight = h.controller.currentSavingsSnapshot
        XCTAssertEqual(afterMidnight.dayKey, "2026-12-30")
        XCTAssertEqual(afterMidnight.autoLowPowerSeconds, 910, accuracy: 0.1)
        XCTAssertEqual(afterMidnight.lifetimeAutoLowPowerSeconds, 1500, accuracy: 0.1)

        // Sleep does not add to savings
        h.source.simulateSleep()
        currentTime = currentTime.addingTimeInterval(3600)
        h.source.simulateWake()
        XCTAssertEqual(h.controller.currentSavingsSnapshot.autoLowPowerSeconds, 910, accuracy: 0.1)

        // Manual LPM does not add to savings
        h.controller.setManualPowerMode(.lowPower)
        currentTime = currentTime.addingTimeInterval(1800)
        XCTAssertEqual(h.controller.currentSavingsSnapshot.autoLowPowerSeconds, 910, accuracy: 0.1)
    }

    func testLifetimeSavingsMigratesPreExistingDailySavings() {
        let cal = utcCalendar()
        let nowDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 17, minute: 0, second: 0))!
        let settings = InMemorySettingsStore()
        settings.savingsDayKey = "2026-12-29"
        settings.dailyAutoLowPowerSeconds = 241
        settings.lifetimeAutoLowPowerSeconds = 0

        let tracker = DailySavingsTracker(settings: settings, calendar: cal)
        let snap = tracker.snapshot(at: nowDate)
        XCTAssertEqual(snap.autoLowPowerSeconds, 241, accuracy: 0.1)
        XCTAssertEqual(snap.lifetimeAutoLowPowerSeconds, 241, accuracy: 0.1)
    }

    func testPmsetCommandCoalescerSerializesCoalescesAndRateLimits() {
        let lock = NSLock()
        var executed: [PowerMode] = []
        var activeCount = 0
        var maxConcurrent = 0
        let firstStarted = expectation(description: "first pmset started")
        let allowFirstFinish = DispatchSemaphore(value: 0)
        let finalDone = expectation(description: "final coalesced pmset done")

        let coalescer = PmsetCommandCoalescer(minSpacingSeconds: 0.15) { mode in
            lock.lock()
            activeCount += 1
            maxConcurrent = max(maxConcurrent, activeCount)
            let isFirst = executed.isEmpty
            lock.unlock()

            if isFirst {
                firstStarted.fulfill()
                allowFirstFinish.wait()
            }

            lock.lock()
            executed.append(mode)
            activeCount -= 1
            lock.unlock()
        }

        coalescer.enqueue(.lowPower)
        wait(for: [firstStarted], timeout: 1.0)

        coalescer.enqueue(.normal)
        coalescer.enqueue(.lowPower)
        coalescer.enqueue(.normal) { _ in
            finalDone.fulfill()
        }
        allowFirstFinish.signal()

        wait(for: [finalDone], timeout: 2.0)

        XCTAssertEqual(maxConcurrent, 1)
        XCTAssertEqual(executed, [.lowPower, .normal])
    }

    func testPmsetCustomOutputParser() {
        let sample = """
        Battery Power:
         Sleep On Power Button 1
         lowpowermode         1
         displaysleep         2
        AC Power:
         Sleep On Power Button 1
         lowpowermode         0
         displaysleep         10
        """

        let parsed = PmsetParser.parseCustomOutput(sample)
        XCTAssertEqual(parsed.battery, .lowPower)
        XCTAssertEqual(parsed.ac, .normal)
    }

    // MARK: - Rule Precedence, App Overrides, Full-Screen, Battery Floor, Snooze & Floating HUD Alert

    func testRulePrecedenceAppOverridesRequiresNormalWinsAndManualBeatsAll() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, cpuSustained: 10.0)
        h.controller.start()

        h.controller.upsertAppRule(AppRule(bundleIdentifier: "com.apple.Safari", displayName: "Safari", mode: .lowPower))
        h.controller.upsertAppRule(AppRule(bundleIdentifier: "com.apple.dt.Xcode", displayName: "Xcode", mode: .normal))
        h.controller.setFullScreenAction(.normal)

        // 1. Strict Low Power app (Safari) beats Full-Screen Normal rule
        h.appContext.simulateContext(AppContextSnapshot(
            frontmostBundleID: "com.apple.safari",
            frontmostAppName: "Safari",
            runningBundleIDs: ["com.apple.safari"],
            isFrontmostFullScreenOrMaximized: true
        ))
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertTrue(h.controller.state.lastDecisionReason.contains("Safari"))

        // 2. When BOTH Requires Normal (Xcode) and Strict Low Power (Safari) are active -> Requires Normal wins!
        h.appContext.simulateContext(AppContextSnapshot(
            frontmostBundleID: "com.apple.safari",
            frontmostAppName: "Safari",
            runningBundleIDs: ["com.apple.safari", "com.apple.dt.xcode"],
            isFrontmostFullScreenOrMaximized: false
        ))
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertTrue(h.controller.state.lastDecisionReason.contains("Requires Normal wins"))

        // 3. Manual Low Power override beats Requires Normal app rule
        h.controller.setManualPowerMode(.lowPower)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])
        h.cpu.emit(usagePercent: 90.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 90.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])
        XCTAssertEqual(h.controller.state.lastDecisionReason, "Manual Low Power override")
    }

    func testFullScreenRuleAndLowBatteryFloor() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, batteryPercent: 50, cpuSustained: 10.0)
        h.controller.start()

        // Full-screen Low Power switches to Low Power
        h.controller.setFullScreenAction(.lowPower)
        h.appContext.simulateContext(AppContextSnapshot(
            frontmostBundleID: "com.apple.quicktimeplayerx",
            frontmostAppName: "QuickTime Player",
            runningBundleIDs: ["com.apple.quicktimeplayerx"],
            isFrontmostFullScreenOrMaximized: true
        ))
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertTrue(h.controller.state.lastDecisionReason.contains("Full-screen"))

        // Switching full-screen action to Normal switches to Normal
        h.controller.setFullScreenAction(.normal)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])

        // Exit full-screen & trigger Low-Battery Floor (18% <= 20%)
        h.appContext.simulateContext(AppContextSnapshot(
            frontmostBundleID: "com.apple.finder",
            frontmostAppName: "Finder",
            runningBundleIDs: ["com.apple.finder"],
            isFrontmostFullScreenOrMaximized: false
        ))
        h.controller.setLowBatteryFloorPercent(20)
        h.controller.setLowBatteryFloorEnabled(true)
        h.source.simulateBatteryPercent(18)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])
        XCTAssertTrue(h.controller.state.lastDecisionReason.contains("Low-battery floor"))
    }

    func testSnoozePausesAutomationAndResumesOnExpiry() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, cpuSustained: 10.0)
        h.controller.start()

        h.controller.snooze(for: 900) // 15m
        XCTAssertTrue(h.controller.isSnoozedNow)
        XCTAssertTrue(h.snoozeTimer.isScheduled)

        // Low CPU during snooze does NOT switch to Low Power Mode
        h.cpu.emit(usagePercent: 10.0)
        currentTime = currentTime.addingTimeInterval(60)
        h.cpu.emit(usagePercent: 10.0)
        XCTAssertEqual(h.power.setModeCalls, [])

        // Advance past snooze & fire snooze expiry -> resumes evaluation
        currentTime = currentTime.addingTimeInterval(850)
        h.snoozeTimer.fire()
        XCTAssertFalse(h.controller.isSnoozedNow)

        h.cpu.emit(usagePercent: 10.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 10.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
    }

    func testFloatingModeAlertAutoDismiss10sAnd10mAndInPlaceReplacement() {
        let timer = FakeModeAlertTimerScheduler()
        let coordinator = ModeAlertCoordinator(timerScheduler: timer)
        var shown: [ModeAlertContent] = []
        var dismissCount = 0

        coordinator.onShowOrUpdate = { shown.append($0) }
        coordinator.onDismiss = { dismissCount += 1 }

        // Default 10s alert
        coordinator.present(mode: .lowPower, reason: "CPU usage below 60% for 1m", enabled: true, durationSeconds: 10)
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown[0].headline, "Low Power Mode Enabled")
        XCTAssertEqual(timer.scheduledDelay, 10.0)

        // Second transition replaces in place (no dismiss/stack) and resets timer to 10m (600s)
        coordinator.present(mode: .normal, reason: "App rule: Xcode", enabled: true, durationSeconds: 600)
        XCTAssertEqual(shown.count, 2)
        XCTAssertEqual(shown[1].headline, "Low Power Mode Disabled — Normal Mode")
        XCTAssertEqual(coordinator.activeAlert?.reason, "App rule: Xcode")
        XCTAssertEqual(timer.scheduledDelay, 600.0)
        XCTAssertEqual(dismissCount, 0)

        // Firing timer auto-dismisses cleanly
        timer.fire()
        XCTAssertNil(coordinator.activeAlert)
        XCTAssertEqual(dismissCount, 1)

        // Disabled alert does not present
        coordinator.present(mode: .lowPower, reason: "Disabled test", enabled: false, durationSeconds: 10)
        XCTAssertNil(coordinator.activeAlert)
        XCTAssertEqual(shown.count, 2)
    }
}
