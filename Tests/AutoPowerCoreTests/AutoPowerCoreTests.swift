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
    var didAutoPowerEnableLowPowerMode: Bool = false

    var cpuThresholdPercent: Double = 60.0
    var cpuWakeThresholdPercent: Double = 75.0
    var cpuSustainedDurationSeconds: TimeInterval = 60.0
    var cpuSpikeCooldownSeconds: TimeInterval = 30.0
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
        settings: InMemorySettingsStore
    ) {
        let power = MockPowerManager()
        power.batteryMode = batteryMode
        power.systemLowPowerEnabled = (batteryMode == .lowPower)

        let source = MockPowerSourceMonitor()
        source.currentPowerSource = powerSource
        let cpu = MockCPUMonitor()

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
            settings: settings,
            calendar: calendar ?? utcCalendar(),
            logger: logger,
            now: { [unowned self] in self.currentTime },
            executePowerCommandsSynchronously: true
        )
        return (controller, power, source, cpu, settings)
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
}
