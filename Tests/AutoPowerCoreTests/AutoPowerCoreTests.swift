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

private final class MockInputMonitor: InputMonitoring {
    var includeMouseActivity: Bool = false
    var isMonitoring: Bool = false
    var hasInputMonitoringPermission: Bool = true
    var onActivity: ((InputEventKind) -> Void)?

    @discardableResult
    func start() -> Bool {
        guard hasInputMonitoringPermission else {
            isMonitoring = false
            return false
        }
        isMonitoring = true
        return true
    }

    func stop() {
        isMonitoring = false
    }

    @discardableResult
    func requestPermission() -> Bool {
        hasInputMonitoringPermission
    }

    func emit(_ kind: InputEventKind) {
        onActivity?(kind)
    }
}

private final class MockPowerSourceMonitor: PowerSourceMonitoring {
    var currentPowerSource: PowerSource = .battery
    var onPowerSourceChanged: ((PowerSource) -> Void)?
    var onSystemPowerStateChanged: ((Bool) -> Void)?
    var onSystemWillSleep: (() -> Void)?
    var onSystemDidWake: (() -> Void)?

    func start() {}
    func stop() {}

    func simulatePowerSource(_ source: PowerSource) {
        currentPowerSource = source
        onPowerSourceChanged?(source)
    }

    func simulateSleep() {
        onSystemWillSleep?()
    }

    func simulateWake() {
        onSystemDidWake?()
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
    var inactivityThresholdSeconds: TimeInterval = 300
    var includeMouseActivity: Bool = false
    var didAutoPowerEnableLowPowerMode: Bool = false

    var isLowCPUTriggerEnabled: Bool = false
    var cpuThresholdPercent: Double = 60.0
    var cpuWakeThresholdPercent: Double = 75.0
    var cpuSustainedDurationSeconds: TimeInterval = 60.0
    var cpuSpikeCooldownSeconds: TimeInterval = 30.0
    var triggerPolicy: TriggerPolicy = .either
    var isNotificationsEnabled: Bool = true

    var assumedDeltaWatts: Double = 2.5
    var gridEmissionFactorGramsPerKWh: Double = 708.0
    var nominalPackWattHours: Double = 52.6
    var savingsDayKey: String = ""
    var dailyAutoLowPowerSeconds: TimeInterval = 0
    var lifetimeAutoLowPowerSeconds: TimeInterval = 0
}

private final class FakeOneShotTimerScheduler: OneShotTimerScheduling {
    private(set) var scheduledDelay: TimeInterval?
    private var handler: (() -> Void)?

    var isScheduled: Bool {
        handler != nil
    }

    func schedule(after delay: TimeInterval, handler: @escaping () -> Void) {
        self.scheduledDelay = delay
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
        threshold: TimeInterval = 300,
        includeMouse: Bool = false,
        lowCPUEnabled: Bool = false,
        triggerPolicy: TriggerPolicy = .either,
        cpuThreshold: Double = 60.0,
        cpuWakeThreshold: Double? = nil,
        cpuSustained: TimeInterval = 60.0,
        cpuCooldown: TimeInterval = 30.0,
        calendar: Calendar? = nil
    ) -> (
        controller: AutoPowerController,
        power: MockPowerManager,
        input: MockInputMonitor,
        source: MockPowerSourceMonitor,
        cpu: MockCPUMonitor,
        settings: InMemorySettingsStore,
        timer: FakeOneShotTimerScheduler
    ) {
        let power = MockPowerManager()
        power.batteryMode = batteryMode
        power.systemLowPowerEnabled = (batteryMode == .lowPower)

        let input = MockInputMonitor()
        let source = MockPowerSourceMonitor()
        source.currentPowerSource = powerSource
        let cpu = MockCPUMonitor()

        let settings = InMemorySettingsStore()
        settings.inactivityThresholdSeconds = threshold
        settings.includeMouseActivity = includeMouse
        settings.isLowCPUTriggerEnabled = lowCPUEnabled
        settings.triggerPolicy = triggerPolicy
        settings.cpuThresholdPercent = cpuThreshold
        settings.cpuWakeThresholdPercent = cpuWakeThreshold ?? UserDefaultsSettingsStore.defaultWakeThreshold(for: cpuThreshold)
        settings.cpuSustainedDurationSeconds = cpuSustained
        settings.cpuSpikeCooldownSeconds = cpuCooldown

        let timer = FakeOneShotTimerScheduler()
        let logger = DiagnosticsLogger(logDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("AutoPowerTests"))

        let controller = AutoPowerController(
            powerManager: power,
            inputMonitor: input,
            powerSourceMonitor: source,
            cpuMonitor: cpu,
            settings: settings,
            timerScheduler: timer,
            calendar: calendar ?? utcCalendar(),
            logger: logger,
            now: { [unowned self] in self.currentTime },
            executePowerCommandsSynchronously: true
        )
        return (controller, power, input, source, cpu, settings, timer)
    }

    // MARK: - Core Idle & Power Tests

    func testSwitchesToLowPowerAfterFiveMinutesInactivityAndReturnsOnKeypress() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, threshold: 300)
        h.controller.start()

        XCTAssertTrue(h.timer.isScheduled)
        XCTAssertEqual(h.timer.scheduledDelay ?? 0, 300, accuracy: 0.01)
        XCTAssertEqual(h.power.setModeCalls, [])
        XCTAssertFalse(h.cpu.isMonitoring)

        currentTime = currentTime.addingTimeInterval(300)
        h.timer.fire()

        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertEqual(h.controller.state.batteryPowerMode, .lowPower)
        XCTAssertTrue(h.settings.didAutoPowerEnableLowPowerMode)

        currentTime = currentTime.addingTimeInterval(15)
        h.input.emit(.keyboard)

        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertEqual(h.controller.state.batteryPowerMode, .normal)
        XCTAssertFalse(h.settings.didAutoPowerEnableLowPowerMode)
        XCTAssertTrue(h.timer.isScheduled)
    }

    func testKeyboardActivityResetsInactivityWithoutRedundantPmsetCalls() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, threshold: 300)
        h.controller.start()

        currentTime = currentTime.addingTimeInterval(200)
        h.input.emit(.keyboard)
        XCTAssertEqual(h.power.setModeCalls, [])

        currentTime = currentTime.addingTimeInterval(100)
        h.timer.fire()

        XCTAssertEqual(h.power.setModeCalls, [])
        XCTAssertTrue(h.timer.isScheduled)
        XCTAssertEqual(h.timer.scheduledDelay ?? 0, 200, accuracy: 0.01)

        currentTime = currentTime.addingTimeInterval(200)
        h.timer.fire()

        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
    }

    func testMouseActivityIgnoredByDefaultAndHonoredWhenEnabled() {
        let h = makeHarness(batteryMode: .lowPower, powerSource: .battery, threshold: 300, includeMouse: false)
        h.controller.start()

        h.input.emit(.mouse)
        XCTAssertEqual(h.power.setModeCalls, [])
        XCTAssertEqual(h.controller.state.batteryPowerMode, .lowPower)

        h.controller.setIncludeMouseActivity(true)
        h.input.emit(.mouse)
        XCTAssertEqual(h.power.setModeCalls, [.normal])
        XCTAssertEqual(h.controller.state.batteryPowerMode, .normal)
    }

    func testRestoresNormalOnDisableAndExitOnlyWhenAutoPowerEnabledLowPower() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, threshold: 300)
        h.controller.start()

        currentTime = currentTime.addingTimeInterval(300)
        h.timer.fire()
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertTrue(h.settings.didAutoPowerEnableLowPowerMode)

        h.controller.setEnabled(false)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertFalse(h.settings.didAutoPowerEnableLowPowerMode)

        h.controller.setEnabled(true)
        h.controller.setManualPowerMode(.lowPower)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])
        XCTAssertFalse(h.settings.didAutoPowerEnableLowPowerMode)

        h.controller.shutdown()
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])
    }

    func testRestoresNormalOnShutdownWhenAutoPowerEnabledLowPower() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, threshold: 300)
        h.controller.start()

        currentTime = currentTime.addingTimeInterval(300)
        h.timer.fire()
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        h.controller.shutdown()
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertFalse(h.settings.didAutoPowerEnableLowPowerMode)
    }

    func testACAndBatteryPowerTransitions() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, threshold: 300, lowCPUEnabled: true, triggerPolicy: .either)
        h.controller.start()
        XCTAssertTrue(h.cpu.isMonitoring)

        currentTime = currentTime.addingTimeInterval(300)
        h.timer.fire()
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // AC pauses CPU monitor and restores Normal
        h.source.simulatePowerSource(.acPower)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertFalse(h.timer.isScheduled)
        XCTAssertFalse(h.cpu.isMonitoring)

        currentTime = currentTime.addingTimeInterval(60)
        h.input.emit(.keyboard)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])

        // Battery resumes CPU monitor and timer
        currentTime = currentTime.addingTimeInterval(10)
        h.source.simulatePowerSource(.battery)
        XCTAssertTrue(h.cpu.isMonitoring)
        XCTAssertTrue(h.timer.isScheduled)
        XCTAssertEqual(h.timer.scheduledDelay ?? 0, 290, accuracy: 0.01)
    }

    func testSleepAndWakeHandling() {
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, threshold: 300, lowCPUEnabled: true, triggerPolicy: .either)
        h.controller.start()
        XCTAssertTrue(h.timer.isScheduled)
        XCTAssertTrue(h.cpu.isMonitoring)

        h.source.simulateSleep()
        XCTAssertFalse(h.timer.isScheduled)
        XCTAssertFalse(h.cpu.isMonitoring)

        currentTime = currentTime.addingTimeInterval(3600)
        h.source.simulateWake()
        XCTAssertEqual(h.power.setModeCalls, [])
        XCTAssertTrue(h.timer.isScheduled)
        XCTAssertTrue(h.cpu.isMonitoring)
        XCTAssertEqual(h.timer.scheduledDelay ?? 0, 300, accuracy: 0.01)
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

    // MARK: - Low-CPU Trigger, Hysteresis, Cooldown & Policy Tests

    func testLowCPUOnlyPolicyTriggersAfterSustainedLowUsageAndWakesOnKeypress() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            threshold: 300,
            lowCPUEnabled: true,
            triggerPolicy: .lowCPUOnly,
            cpuThreshold: 15.0,
            cpuSustained: 60.0,
            cpuCooldown: 30.0
        )
        h.controller.start()
        XCTAssertTrue(h.cpu.isMonitoring)
        XCTAssertFalse(h.timer.isScheduled) // Idle timer not needed in lowCPUOnly

        // Start sustained low-CPU window at t=0
        h.cpu.emit(usagePercent: 10.0)
        XCTAssertEqual(h.power.setModeCalls, [])

        // At t=50s still below sustained 60s
        currentTime = currentTime.addingTimeInterval(50)
        h.cpu.emit(usagePercent: 12.0)
        XCTAssertEqual(h.power.setModeCalls, [])

        // At t=60s sustained threshold met -> switches to Low Power Mode
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 11.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertEqual(h.controller.state.autoLowPowerReason, .lowCPU)

        // Immediate keypress wake snaps back to Normal Power Mode
        currentTime = currentTime.addingTimeInterval(5)
        h.input.emit(.keyboard)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertEqual(h.controller.state.batteryPowerMode, .normal)
    }

    func testCPUSpikeHysteresisAndCooldownPreventsFlapping() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            lowCPUEnabled: true,
            triggerPolicy: .lowCPUOnly,
            cpuThreshold: 60.0,
            cpuWakeThreshold: 75.0,
            cpuSustained: 60.0,
            cpuCooldown: 30.0
        )
        h.controller.start()

        // Enter Low Power Mode after 60s of <= 60% CPU
        h.cpu.emit(usagePercent: 45.0)
        currentTime = currentTime.addingTimeInterval(60)
        h.cpu.emit(usagePercent: 58.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // 68% is inside the 15% wake hysteresis deadband (60%..75%) -> does NOT wake/flap
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 68.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // 76% >= 75% wake threshold -> must sustain for >= 5s before waking
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 76.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 76.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertTrue(h.controller.isInCPUCooldown)

        // Drop back to 30% during cooldown (t+10s) -> must NOT start sustained timer yet
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 30.0)
        XCTAssertTrue(h.controller.isInCPUCooldown)

        // Cooldown ends at t+30s; first sample after cooldown starts fresh 60s window
        currentTime = currentTime.addingTimeInterval(25) // total 35s since spike
        h.cpu.emit(usagePercent: 30.0)
        XCTAssertFalse(h.controller.isInCPUCooldown)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])

        // After 60s sustained post-cooldown -> re-enters Low Power Mode cleanly
        currentTime = currentTime.addingTimeInterval(60)
        h.cpu.emit(usagePercent: 30.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal, .lowPower])
    }

    func testHighCPUThresholdUpTo89PercentAndWakeCappingAt95Percent() {
        let suiteName = "AutoPowerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = UserDefaultsSettingsStore(defaults: defaults)
        // Default heuristic is 60% low / 75% wake
        XCTAssertEqual(store.cpuThresholdPercent, 60.0)
        XCTAssertEqual(store.cpuWakeThresholdPercent, 75.0)

        // Strictly < 90% clamp
        store.cpuThresholdPercent = 94.0
        XCTAssertEqual(store.cpuThresholdPercent, 89.0)
        store.cpuWakeThresholdPercent = 99.0
        XCTAssertEqual(store.cpuWakeThresholdPercent, 95.0)

        // Default wake for 85% caps cleanly at 95%
        XCTAssertEqual(UserDefaultsSettingsStore.defaultWakeThreshold(for: 85.0), 95.0)

        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            lowCPUEnabled: true,
            triggerPolicy: .lowCPUOnly,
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

    func testLifetimeSavingsMigratesPreExistingDailySavingsAndTracksLive() {
        let cal = utcCalendar()
        let nowDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 17, minute: 0, second: 0))!

        let settings = InMemorySettingsStore()
        settings.savingsDayKey = "2026-12-29"
        settings.dailyAutoLowPowerSeconds = 241 // 4m 1s pre-existing today savings (~0.17 Wh)
        settings.lifetimeAutoLowPowerSeconds = 0 // upgrading from build without lifetime key

        let tracker = DailySavingsTracker(settings: settings, calendar: cal)
        let initial = tracker.snapshot(at: nowDate)
        XCTAssertEqual(initial.autoLowPowerSeconds, 241, accuracy: 0.1)
        XCTAssertEqual(initial.lifetimeAutoLowPowerSeconds, 241, accuracy: 0.1)
        XCTAssertGreaterThan(initial.lifetimeWattHoursSaved, 0.16)
        XCTAssertGreaterThan(initial.lifetimeCO2GramsSaved, 0.1)

        // Live session increments both Today and Lifetime in real time
        tracker.beginAutoLowPowerSession(at: nowDate)
        let live = tracker.snapshot(at: nowDate.addingTimeInterval(60))
        XCTAssertEqual(live.autoLowPowerSeconds, 301, accuracy: 0.1)
        XCTAssertEqual(live.lifetimeAutoLowPowerSeconds, 301, accuracy: 0.1)
    }

    func testBothPolicyRequiresBothIdleAndSustainedLowCPU() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            threshold: 300,
            lowCPUEnabled: true,
            triggerPolicy: .both,
            cpuThreshold: 15.0,
            cpuSustained: 60.0
        )
        h.controller.start()

        // Sustained low CPU alone (at t=60s, idle < 300s) does NOT trigger
        h.cpu.emit(usagePercent: 10.0)
        currentTime = currentTime.addingTimeInterval(60)
        h.cpu.emit(usagePercent: 10.0)
        XCTAssertEqual(h.power.setModeCalls, [])

        // CPU spikes at t=290s, then idle timer fires at t=300s -> idle met, CPU NOT met -> still Normal
        currentTime = currentTime.addingTimeInterval(230)
        h.cpu.emit(usagePercent: 30.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.timer.fire()
        XCTAssertEqual(h.power.setModeCalls, [])

        // After cooldown (30s) + 60s low CPU while still idle -> both met -> switches to Low Power!
        currentTime = currentTime.addingTimeInterval(35)
        h.cpu.emit(usagePercent: 10.0)
        currentTime = currentTime.addingTimeInterval(60)
        h.cpu.emit(usagePercent: 10.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertEqual(h.controller.state.autoLowPowerReason, .both)
    }

    // MARK: - Daily Savings Estimator & Midnight Rollover Tests

    func testDailySavingsAccumulatesAutoPowerOnlyAndExcludesManualAndSleep() {
        let cal = utcCalendar()
        currentTime = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 10, minute: 0, second: 0))!
        let h = makeHarness(batteryMode: .normal, powerSource: .battery, threshold: 300, calendar: cal)
        h.controller.start()

        // Trigger AutoPower Low Power Mode at 10:05
        currentTime = currentTime.addingTimeInterval(300)
        h.timer.fire()
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // Stay in AutoPower LPM for 1 hour (3600s) -> 2.5 Wh, ~4.75% of 52.6 Wh, 1.77 gCO2
        currentTime = currentTime.addingTimeInterval(3600)
        let snap1 = h.controller.currentSavingsSnapshot
        XCTAssertEqual(snap1.autoLowPowerSeconds, 3600, accuracy: 0.1)
        XCTAssertEqual(snap1.estimatedWattHoursSaved, 2.5, accuracy: 0.001)
        XCTAssertEqual(snap1.estimatedBatteryPercentSaved, (2.5 / 52.6) * 100.0, accuracy: 0.01)
        XCTAssertEqual(snap1.estimatedCO2GramsSaved, (2.5 / 1000.0) * 708.0, accuracy: 0.001)

        // System sleeps for 2 hours -> sleep MUST NOT add to savings!
        h.source.simulateSleep()
        currentTime = currentTime.addingTimeInterval(7200)
        h.source.simulateWake()
        XCTAssertEqual(h.controller.currentSavingsSnapshot.autoLowPowerSeconds, 3600, accuracy: 0.1)

        // Keypress returns to Normal
        h.input.emit(.keyboard)

        // User manually enables Low Power Mode for 30 min -> MUST NOT add to AutoPower savings!
        h.controller.setManualPowerMode(.lowPower)
        currentTime = currentTime.addingTimeInterval(1800)
        XCTAssertEqual(h.controller.currentSavingsSnapshot.autoLowPowerSeconds, 3600, accuracy: 0.1)
    }

    func testDailySavingsResetsCleanlyAtLocalMidnight() {
        let cal = utcCalendar()
        let settings = InMemorySettingsStore()
        let tracker = DailySavingsTracker(settings: settings, calendar: cal)

        let beforeMidnight = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 23, minute: 50, second: 0))!
        let afterMidnight = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 0, minute: 15, second: 0))!

        tracker.beginAutoLowPowerSession(at: beforeMidnight)
        // At 23:55 -> 5 minutes recorded for Dec 29 and lifetime
        let dec29Snap = tracker.snapshot(at: beforeMidnight.addingTimeInterval(300))
        XCTAssertEqual(dec29Snap.dayKey, "2026-12-29")
        XCTAssertEqual(dec29Snap.autoLowPowerSeconds, 300, accuracy: 0.1)
        XCTAssertEqual(dec29Snap.lifetimeAutoLowPowerSeconds, 300, accuracy: 0.1)

        // Session ends at 00:15 on Dec 30 -> today has only post-midnight 15 min (900s),
        // while lifetime preserves the entire 25 min (1500s) across midnight!
        tracker.endAutoLowPowerSession(at: afterMidnight)
        let dec30Snap = tracker.snapshot(at: afterMidnight)
        XCTAssertEqual(dec30Snap.dayKey, "2026-12-30")
        XCTAssertEqual(dec30Snap.autoLowPowerSeconds, 900, accuracy: 0.1)
        XCTAssertEqual(dec30Snap.lifetimeAutoLowPowerSeconds, 1500, accuracy: 0.1)
        XCTAssertEqual(dec30Snap.lifetimeWattHoursSaved, (1500.0 / 3600.0) * 2.5, accuracy: 0.001)
        XCTAssertFalse(dec30Snap.lifetimeFunEquivalent.isEmpty)
    }

    func testAutomaticPowerTransitionNotificationsAndToggle() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            threshold: 300,
            lowCPUEnabled: true,
            triggerPolicy: .either,
            cpuThreshold: 25.0,
            cpuSustained: 60.0
        )
        var events: [PowerTransitionEvent] = []
        h.controller.onAutomaticPowerTransition = { events.append($0) }
        h.controller.start()

        // Low-CPU trigger emits descriptive notification
        h.cpu.emit(usagePercent: 10.0)
        currentTime = currentTime.addingTimeInterval(60)
        h.cpu.emit(usagePercent: 10.0)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].targetMode, .lowPower)
        XCTAssertTrue(events[0].body.contains("CPU usage below 25% for 1m"))

        // Keyboard wake emits restore notification
        currentTime = currentTime.addingTimeInterval(5)
        h.input.emit(.keyboard)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[1].targetMode, .normal)
        XCTAssertTrue(events[1].body.contains("Keyboard activity detected"))

        // Idle trigger emits idle notification, then CPU spike wakes back to Normal
        currentTime = currentTime.addingTimeInterval(300)
        h.timer.fire()
        XCTAssertEqual(events.count, 3)
        XCTAssertTrue(events[2].body.contains("Inactive for 5m"))

        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 45.0)
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 45.0)
        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(events[3].targetMode, .normal)
        XCTAssertTrue(events[3].body.contains("CPU usage rose to 45%"))

        // Disabling notifications suppresses events without blocking power transitions
        h.controller.setNotificationsEnabled(false)
        currentTime = currentTime.addingTimeInterval(300)
        h.timer.fire()
        XCTAssertEqual(h.controller.state.batteryPowerMode, .lowPower)
        XCTAssertEqual(events.count, 4)
    }

    func testEitherPolicyTriggersLowCPUEvenWhenMouseMovesDuringSustainWindow() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            threshold: 60,
            includeMouse: true,
            lowCPUEnabled: true,
            triggerPolicy: .either,
            cpuThreshold: 60.0,
            cpuWakeThreshold: 75.0,
            cpuSustained: 10.0,
            cpuCooldown: 5.0
        )
        h.controller.start()

        // t=0: CPU at 17% starts sustain window
        h.cpu.emit(usagePercent: 17.0)
        XCTAssertEqual(h.power.setModeCalls, [])

        // Mouse moves repeatedly during sustain window -> must NOT wipe low-CPU sustain!
        currentTime = currentTime.addingTimeInterval(3)
        h.input.emit(.mouse)
        currentTime = currentTime.addingTimeInterval(2)
        h.cpu.emit(usagePercent: 17.0)
        XCTAssertEqual(h.power.setModeCalls, [])

        currentTime = currentTime.addingTimeInterval(2)
        h.input.emit(.mouse)
        currentTime = currentTime.addingTimeInterval(3) // total 10s since first low-CPU sample
        h.cpu.emit(usagePercent: 17.0)

        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertEqual(h.controller.state.autoLowPowerReason, .lowCPU)

        // Keypress after 5s minimum dwell wakes to Normal and starts 5s cooldown
        currentTime = currentTime.addingTimeInterval(5)
        h.input.emit(.keyboard)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
        XCTAssertTrue(h.controller.isInCPUCooldown)
    }

    func testSubSecondInputAfterLowCPUEntryDoesNotFlap() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            threshold: 60,
            includeMouse: true,
            lowCPUEnabled: true,
            triggerPolicy: .either,
            cpuThreshold: 60.0,
            cpuWakeThreshold: 75.0,
            cpuSustained: 10.0,
            cpuCooldown: 5.0
        )
        h.controller.start()

        // Enter Low Power Mode via lowCPU after 10s
        h.cpu.emit(usagePercent: 17.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 17.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // Mouse and keyboard input 50ms, 100ms, and 2s later MUST NOT flap back to Normal!
        currentTime = currentTime.addingTimeInterval(0.05)
        h.input.emit(.mouse)
        currentTime = currentTime.addingTimeInterval(0.05)
        h.input.emit(.keyboard)
        currentTime = currentTime.addingTimeInterval(2.0)
        h.input.emit(.mouse)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertEqual(h.controller.state.batteryPowerMode, .lowPower)

        // Once 5s minimum dwell has passed, activity cleanly wakes to Normal
        currentTime = currentTime.addingTimeInterval(3.0) // total 5.1s
        h.input.emit(.keyboard)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
    }

    func testSustainedHighCPUFor5SecondsWakesWhileTransientSpikeDoesNot() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            lowCPUEnabled: true,
            triggerPolicy: .lowCPUOnly,
            cpuThreshold: 60.0,
            cpuWakeThreshold: 75.0,
            cpuSustained: 10.0,
            cpuCooldown: 5.0
        )
        h.controller.start()

        // Enter Low Power Mode
        h.cpu.emit(usagePercent: 20.0)
        currentTime = currentTime.addingTimeInterval(10)
        h.cpu.emit(usagePercent: 20.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // Transient spike (80% then drops back to 50% after 3s) -> does NOT wake
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 80.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        currentTime = currentTime.addingTimeInterval(3)
        h.cpu.emit(usagePercent: 50.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // Sustained >75% for 5s -> cleanly wakes to Normal
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 82.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        currentTime = currentTime.addingTimeInterval(5)
        h.cpu.emit(usagePercent: 81.0)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower, .normal])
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

        // First call starts immediately
        coalescer.enqueue(.lowPower)
        wait(for: [firstStarted], timeout: 1.0)

        // Rapid flips arrive while first is in flight: .normal -> .lowPower -> .normal
        // Stale intermediate targets must coalesce so ONLY final .normal executes after spacing.
        coalescer.enqueue(.normal)
        coalescer.enqueue(.lowPower)
        coalescer.enqueue(.normal) { _ in
            finalDone.fulfill()
        }
        allowFirstFinish.signal()

        wait(for: [finalDone], timeout: 2.0)

        XCTAssertEqual(maxConcurrent, 1, "pmset calls must never overlap")
        XCTAssertEqual(executed, [.lowPower, .normal], "intermediate stale queued flips must be coalesced")
    }

    func testManualLowPowerModeIsNotOverriddenByMouseOrKeyboardActivity() {
        let h = makeHarness(
            batteryMode: .normal,
            powerSource: .battery,
            threshold: 60,
            includeMouse: true,
            lowCPUEnabled: true,
            triggerPolicy: .either
        )
        h.controller.start()

        h.controller.setManualPowerMode(.lowPower)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])

        // Mouse & keyboard activity must NOT override explicit manual Low Power Mode
        currentTime = currentTime.addingTimeInterval(2)
        h.input.emit(.mouse)
        h.input.emit(.keyboard)
        XCTAssertEqual(h.power.setModeCalls, [.lowPower])
        XCTAssertEqual(h.controller.state.batteryPowerMode, .lowPower)
    }
}
