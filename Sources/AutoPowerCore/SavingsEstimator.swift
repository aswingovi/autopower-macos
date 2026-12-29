import Foundation
import IOKit

public struct DailySavingsSnapshot: Equatable, Sendable {
    public let dayKey: String
    public let autoLowPowerSeconds: TimeInterval
    public let estimatedWattHoursSaved: Double
    public let estimatedBatteryPercentSaved: Double
    public let estimatedCO2GramsSaved: Double
    public let assumedDeltaWatts: Double
    public let gridEmissionFactorGramsPerKWh: Double
    public let nominalPackWattHours: Double

    public init(
        dayKey: String,
        autoLowPowerSeconds: TimeInterval,
        estimatedWattHoursSaved: Double,
        estimatedBatteryPercentSaved: Double,
        estimatedCO2GramsSaved: Double,
        assumedDeltaWatts: Double,
        gridEmissionFactorGramsPerKWh: Double,
        nominalPackWattHours: Double
    ) {
        self.dayKey = dayKey
        self.autoLowPowerSeconds = autoLowPowerSeconds
        self.estimatedWattHoursSaved = estimatedWattHoursSaved
        self.estimatedBatteryPercentSaved = estimatedBatteryPercentSaved
        self.estimatedCO2GramsSaved = estimatedCO2GramsSaved
        self.assumedDeltaWatts = assumedDeltaWatts
        self.gridEmissionFactorGramsPerKWh = gridEmissionFactorGramsPerKWh
        self.nominalPackWattHours = nominalPackWattHours
    }
}

/// Tracks cumulative time spent strictly in AutoPower-triggered Low Power Mode per local calendar day.
/// Excludes manual and OS-triggered Low Power Mode, and resets cleanly at local midnight.
public final class DailySavingsTracker {
    private let settings: AutoPowerSettingsStore
    private let calendar: Calendar
    private var activeSessionStart: Date?

    public init(settings: AutoPowerSettingsStore, calendar: Calendar = .autoupdatingCurrent) {
        self.settings = settings
        self.calendar = calendar
    }

    public var isSessionActive: Bool {
        activeSessionStart != nil
    }

    public func beginAutoLowPowerSession(at date: Date) {
        rolloverIfNeeded(now: date)
        if activeSessionStart == nil {
            activeSessionStart = date
        }
    }

    public func endAutoLowPowerSession(at date: Date) {
        guard let start = activeSessionStart else {
            rolloverIfNeeded(now: date)
            return
        }
        activeSessionStart = nil
        recordInterval(from: start, to: date)
    }

    public func snapshot(at date: Date) -> DailySavingsSnapshot {
        rolloverIfNeeded(now: date)
        var totalSeconds = settings.dailyAutoLowPowerSeconds
        if let start = activeSessionStart {
            let todayStart = calendar.startOfDay(for: date)
            let effectiveStart = max(start, todayStart)
            if date > effectiveStart {
                totalSeconds += date.timeIntervalSince(effectiveStart)
            }
        }

        let deltaWatts = settings.assumedDeltaWatts
        let emissionFactor = settings.gridEmissionFactorGramsPerKWh
        let packWh = max(1.0, settings.nominalPackWattHours)

        let hours = totalSeconds / 3600.0
        let whSaved = hours * deltaWatts
        let batteryPercent = (whSaved / packWh) * 100.0
        let co2Grams = (whSaved / 1000.0) * emissionFactor

        return DailySavingsSnapshot(
            dayKey: settings.savingsDayKey,
            autoLowPowerSeconds: totalSeconds,
            estimatedWattHoursSaved: whSaved,
            estimatedBatteryPercentSaved: batteryPercent,
            estimatedCO2GramsSaved: co2Grams,
            assumedDeltaWatts: deltaWatts,
            gridEmissionFactorGramsPerKWh: emissionFactor,
            nominalPackWattHours: packWh
        )
    }

    public func resetToday(at date: Date) {
        settings.savingsDayKey = dayKey(for: date)
        settings.dailyAutoLowPowerSeconds = 0
        if activeSessionStart != nil {
            activeSessionStart = date
        }
    }

    private func recordInterval(from start: Date, to end: Date) {
        let currentKey = dayKey(for: end)
        if settings.savingsDayKey != currentKey {
            settings.savingsDayKey = currentKey
            settings.dailyAutoLowPowerSeconds = 0
        }
        guard end > start else { return }

        // If the session spanned local midnight, count only the portion belonging to `end`'s calendar day.
        let todayStart = calendar.startOfDay(for: end)
        let effectiveStart = max(start, todayStart)
        let elapsed = max(0, end.timeIntervalSince(effectiveStart))
        settings.dailyAutoLowPowerSeconds += elapsed
    }

    private func rolloverIfNeeded(now: Date) {
        let currentKey = dayKey(for: now)
        if settings.savingsDayKey != currentKey {
            settings.savingsDayKey = currentKey
            settings.dailyAutoLowPowerSeconds = 0
            if let start = activeSessionStart {
                let todayStart = calendar.startOfDay(for: now)
                if start < todayStart {
                    activeSessionStart = todayStart
                }
            }
        }
    }

    public func dayKey(for date: Date) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
}

public enum BatteryPackSpecReader {
    /// Best-effort read of nominal battery pack Wh from IOKit `AppleSmartBattery` (`DesignCapacity` in mAh).
    /// Returns nil if unavailable so caller can fall back to the configured default.
    public static func readNominalWattHours() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var designCapacityMah: Double?
        if let batteryData = IORegistryEntryCreateCFProperty(service, "BatteryData" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
           let design = batteryData["DesignCapacity"] as? NSNumber {
            designCapacityMah = design.doubleValue
        } else if let design = IORegistryEntryCreateCFProperty(service, "DesignCapacity" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber {
            designCapacityMah = design.doubleValue
        }

        guard let mAh = designCapacityMah, mAh > 1000, mAh < 20000 else {
            return nil
        }
        // Standard 3-cell Apple Silicon MacBook pack nominal voltage is ~11.55V.
        let estimatedWh = (mAh * 11.55) / 1000.0
        return (estimatedWh * 10.0).rounded() / 10.0
    }
}
