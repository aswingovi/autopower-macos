import Foundation
import IOKit

public struct DailySavingsSnapshot: Equatable, Sendable {
    public let dayKey: String
    public let autoLowPowerSeconds: TimeInterval
    public let estimatedWattHoursSaved: Double
    public let estimatedBatteryPercentSaved: Double
    public let estimatedCO2GramsSaved: Double

    // Lifetime cumulative totals (survive midnight rollover)
    public let lifetimeAutoLowPowerSeconds: TimeInterval
    public let lifetimeWattHoursSaved: Double
    public let lifetimeCO2GramsSaved: Double

    public let assumedDeltaWatts: Double
    public let gridEmissionFactorGramsPerKWh: Double
    public let nominalPackWattHours: Double

    public init(
        dayKey: String,
        autoLowPowerSeconds: TimeInterval,
        estimatedWattHoursSaved: Double,
        estimatedBatteryPercentSaved: Double,
        estimatedCO2GramsSaved: Double,
        lifetimeAutoLowPowerSeconds: TimeInterval = 0,
        lifetimeWattHoursSaved: Double = 0,
        lifetimeCO2GramsSaved: Double = 0,
        assumedDeltaWatts: Double,
        gridEmissionFactorGramsPerKWh: Double,
        nominalPackWattHours: Double
    ) {
        self.dayKey = dayKey
        self.autoLowPowerSeconds = autoLowPowerSeconds
        self.estimatedWattHoursSaved = estimatedWattHoursSaved
        self.estimatedBatteryPercentSaved = estimatedBatteryPercentSaved
        self.estimatedCO2GramsSaved = estimatedCO2GramsSaved
        self.lifetimeAutoLowPowerSeconds = lifetimeAutoLowPowerSeconds
        self.lifetimeWattHoursSaved = lifetimeWattHoursSaved
        self.lifetimeCO2GramsSaved = lifetimeCO2GramsSaved
        self.assumedDeltaWatts = assumedDeltaWatts
        self.gridEmissionFactorGramsPerKWh = gridEmissionFactorGramsPerKWh
        self.nominalPackWattHours = nominalPackWattHours
    }

    /// Formats lifetime CO2 as grams below 1 kg and kilograms at 1 kg+.
    public var formattedLifetimeCO2: String {
        if lifetimeCO2GramsSaved >= 1000.0 {
            return String(format: "%.2f kg", lifetimeCO2GramsSaved / 1000.0)
        }
        return String(format: "%.1f g", lifetimeCO2GramsSaved)
    }

    /// Fun, directional real-world equivalent for lifetime savings (~12 Wh per smartphone charge, ~120 gCO2/km car).
    public var lifetimeFunEquivalent: String {
        let phoneCharges = lifetimeWattHoursSaved / 12.0
        let carMeters = lifetimeCO2GramsSaved / 0.12
        if carMeters >= 1000.0 {
            return String(format: "≈ %.1f phone charges • %.1f km car", phoneCharges, carMeters / 1000.0)
        }
        return String(format: "≈ %.1f phone charges • %d m car", phoneCharges, Int(carMeters.rounded()))
    }
}

/// Tracks cumulative time spent strictly in AutoPower-triggered Low Power Mode per local calendar day
/// and across lifetime usage. Excludes manual/OS Low Power Mode and sleep, and rolls over cleanly at local midnight.
public final class DailySavingsTracker {
    private let settings: AutoPowerSettingsStore
    private let calendar: Calendar
    private var activeSessionStart: Date?

    public init(settings: AutoPowerSettingsStore, calendar: Calendar = .autoupdatingCurrent) {
        self.settings = settings
        self.calendar = calendar
        // Migrate/sync persisted lifetime if upgrading from a version that only tracked daily savings.
        if settings.lifetimeAutoLowPowerSeconds < settings.dailyAutoLowPowerSeconds {
            settings.lifetimeAutoLowPowerSeconds = settings.dailyAutoLowPowerSeconds
        }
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

        if settings.lifetimeAutoLowPowerSeconds < settings.dailyAutoLowPowerSeconds {
            settings.lifetimeAutoLowPowerSeconds = settings.dailyAutoLowPowerSeconds
        }

        var todaySeconds = settings.dailyAutoLowPowerSeconds
        var lifetimeSeconds = settings.lifetimeAutoLowPowerSeconds

        if let start = activeSessionStart, date > start {
            let liveElapsed = date.timeIntervalSince(start)
            todaySeconds += liveElapsed
            lifetimeSeconds += liveElapsed
        }
        lifetimeSeconds = max(lifetimeSeconds, todaySeconds)

        let deltaWatts = settings.assumedDeltaWatts
        let emissionFactor = settings.gridEmissionFactorGramsPerKWh
        let packWh = max(1.0, settings.nominalPackWattHours)

        let todayHours = todaySeconds / 3600.0
        let todayWh = todayHours * deltaWatts
        let todayBattPct = (todayWh / packWh) * 100.0
        let todayCO2 = (todayWh / 1000.0) * emissionFactor

        let lifetimeHours = lifetimeSeconds / 3600.0
        let lifetimeWh = lifetimeHours * deltaWatts
        let lifetimeCO2 = (lifetimeWh / 1000.0) * emissionFactor

        return DailySavingsSnapshot(
            dayKey: settings.savingsDayKey,
            autoLowPowerSeconds: todaySeconds,
            estimatedWattHoursSaved: todayWh,
            estimatedBatteryPercentSaved: todayBattPct,
            estimatedCO2GramsSaved: todayCO2,
            lifetimeAutoLowPowerSeconds: lifetimeSeconds,
            lifetimeWattHoursSaved: lifetimeWh,
            lifetimeCO2GramsSaved: lifetimeCO2,
            assumedDeltaWatts: deltaWatts,
            gridEmissionFactorGramsPerKWh: emissionFactor,
            nominalPackWattHours: packWh
        )
    }

    public func resetToday(at date: Date) {
        settings.savingsDayKey = dayKey(for: date)
        settings.dailyAutoLowPowerSeconds = 0
        if let start = activeSessionStart, date > start {
            // Preserve elapsed seconds in lifetime before resetting today's session clock.
            settings.lifetimeAutoLowPowerSeconds += date.timeIntervalSince(start)
            activeSessionStart = date
        }
    }

    private func recordInterval(from start: Date, to end: Date) {
        let currentKey = dayKey(for: end)
        let crossedMidnight = (settings.savingsDayKey != currentKey)
        if crossedMidnight {
            settings.savingsDayKey = currentKey
            settings.dailyAutoLowPowerSeconds = 0
        }
        guard end > start else { return }

        let totalElapsed = end.timeIntervalSince(start)
        settings.lifetimeAutoLowPowerSeconds += totalElapsed

        let todayStart = calendar.startOfDay(for: end)
        let effectiveDailyStart = max(start, todayStart)
        let dailyElapsed = max(0, end.timeIntervalSince(effectiveDailyStart))
        settings.dailyAutoLowPowerSeconds += dailyElapsed
    }

    private func rolloverIfNeeded(now: Date) {
        if settings.lifetimeAutoLowPowerSeconds < settings.dailyAutoLowPowerSeconds {
            settings.lifetimeAutoLowPowerSeconds = settings.dailyAutoLowPowerSeconds
        }
        let currentKey = dayKey(for: now)
        if settings.savingsDayKey != currentKey {
            settings.savingsDayKey = currentKey
            settings.dailyAutoLowPowerSeconds = 0
            if let start = activeSessionStart {
                let todayStart = calendar.startOfDay(for: now)
                if start < todayStart {
                    // Persist pre-midnight portion into lifetime before moving activeSessionStart to midnight.
                    settings.lifetimeAutoLowPowerSeconds += todayStart.timeIntervalSince(start)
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
