import Foundation

public enum PowerMode: String, Equatable, Sendable {
    case normal
    case lowPower

    public var displayName: String {
        switch self {
        case .normal:
            return "Normal Power Mode"
        case .lowPower:
            return "Low Power Mode"
        }
    }

    public var shortName: String {
        switch self {
        case .normal:
            return "Normal"
        case .lowPower:
            return "Low Power"
        }
    }

    public var pmsetValue: String {
        switch self {
        case .normal:
            return "0"
        case .lowPower:
            return "1"
        }
    }
}

public enum PowerSource: String, Equatable, Sendable {
    case battery
    case acPower
    case unknown

    public var displayName: String {
        switch self {
        case .battery:
            return "Battery Power"
        case .acPower:
            return "AC Power"
        case .unknown:
            return "Unknown Power Source"
        }
    }
}

public enum PowerModeOrigin: String, Equatable, Sendable {
    case autoPower
    case manual
    case external
}

public enum TriggerPolicy: String, CaseIterable, Equatable, Sendable {
    case idleOnly
    case lowCPUOnly
    case either
    case both

    public var displayName: String {
        switch self {
        case .idleOnly:
            return "Idle Only"
        case .lowCPUOnly:
            return "Low CPU Only"
        case .either:
            return "Either (Idle or CPU)"
        case .both:
            return "Both (Idle & CPU)"
        }
    }

    public var shortName: String {
        switch self {
        case .idleOnly:
            return "Idle"
        case .lowCPUOnly:
            return "Low CPU"
        case .either:
            return "Either"
        case .both:
            return "Both"
        }
    }
}

public enum AutoLowPowerReason: String, Equatable, Sendable {
    case idle
    case lowCPU
    case both
}

public struct PowerTransitionEvent: Equatable, Sendable {
    public let targetMode: PowerMode
    public let title: String
    public let body: String

    public init(targetMode: PowerMode, title: String, body: String) {
        self.targetMode = targetMode
        self.title = title
        self.body = body
    }
}

public struct PowerModeSnapshot: Equatable, Sendable {
    public let batteryMode: PowerMode?
    public let acMode: PowerMode?
    public let systemLowPowerEnabled: Bool

    public init(batteryMode: PowerMode?, acMode: PowerMode?, systemLowPowerEnabled: Bool) {
        self.batteryMode = batteryMode
        self.acMode = acMode
        self.systemLowPowerEnabled = systemLowPowerEnabled
    }
}

public protocol AutoPowerSettingsStore: AnyObject {
    var isEnabled: Bool { get set }
    var inactivityThresholdSeconds: TimeInterval { get set }
    var includeMouseActivity: Bool { get set }
    var didAutoPowerEnableLowPowerMode: Bool { get set }

    // Low-CPU trigger settings
    var isLowCPUTriggerEnabled: Bool { get set }
    var cpuThresholdPercent: Double { get set }
    var cpuWakeThresholdPercent: Double { get set }
    var cpuSustainedDurationSeconds: TimeInterval { get set }
    var cpuSpikeCooldownSeconds: TimeInterval { get set }
    var triggerPolicy: TriggerPolicy { get set }

    // Notifications
    var isNotificationsEnabled: Bool { get set }

    // Daily & lifetime savings estimator settings & persisted counters
    var assumedDeltaWatts: Double { get set }
    var gridEmissionFactorGramsPerKWh: Double { get set }
    var nominalPackWattHours: Double { get set }
    var savingsDayKey: String { get set }
    var dailyAutoLowPowerSeconds: TimeInterval { get set }
    var lifetimeAutoLowPowerSeconds: TimeInterval { get set }
}

public final class UserDefaultsSettingsStore: AutoPowerSettingsStore {
    public static let defaultThresholdSeconds: TimeInterval = 300 // 5 minutes
    public static let minThresholdSeconds: TimeInterval = 10
    public static let maxThresholdSeconds: TimeInterval = 7200 // 2 hours

    public static let defaultCPUThresholdPercent: Double = 60.0
    public static let minCPUThresholdPercent: Double = 5.0
    public static let maxCPUThresholdPercent: Double = 89.0

    public static let defaultCPUWakeHysteresisDelta: Double = 15.0
    public static let maxCPUWakeThresholdPercent: Double = 95.0

    public static let defaultCPUSustainedSeconds: TimeInterval = 60.0
    public static let minCPUSustainedSeconds: TimeInterval = 10.0
    public static let maxCPUSustainedSeconds: TimeInterval = 300.0

    public static let defaultCPUSpikeCooldownSeconds: TimeInterval = 30.0
    public static let minCPUSpikeCooldownSeconds: TimeInterval = 5.0
    public static let maxCPUSpikeCooldownSeconds: TimeInterval = 180.0

    public static let defaultAssumedDeltaWatts: Double = 2.5
    public static let minAssumedDeltaWatts: Double = 0.5
    public static let maxAssumedDeltaWatts: Double = 10.0

    /// Default India national grid average (CEA ~708 gCO2/kWh). User-configurable.
    public static let defaultGridEmissionFactor: Double = 708.0
    public static let minGridEmissionFactor: Double = 50.0
    public static let maxGridEmissionFactor: Double = 1200.0

    /// Default Apple Silicon MacBook Air nominal pack capacity (~52.6 Wh).
    public static let defaultNominalPackWattHours: Double = 52.6
    public static let minNominalPackWattHours: Double = 20.0
    public static let maxNominalPackWattHours: Double = 120.0

    private enum Keys {
        static let isEnabled = "AutoPower.isEnabled"
        static let inactivityThresholdSeconds = "AutoPower.inactivityThresholdSeconds"
        static let includeMouseActivity = "AutoPower.includeMouseActivity"
        static let didAutoPowerEnableLowPowerMode = "AutoPower.didAutoPowerEnableLowPowerMode"

        static let isLowCPUTriggerEnabled = "AutoPower.isLowCPUTriggerEnabled"
        static let cpuThresholdPercent = "AutoPower.cpuThresholdPercent"
        static let cpuWakeThresholdPercent = "AutoPower.cpuWakeThresholdPercent"
        static let cpuSustainedDurationSeconds = "AutoPower.cpuSustainedDurationSeconds"
        static let cpuSpikeCooldownSeconds = "AutoPower.cpuSpikeCooldownSeconds"
        static let triggerPolicy = "AutoPower.triggerPolicy"

        static let isNotificationsEnabled = "AutoPower.isNotificationsEnabled"

        static let assumedDeltaWatts = "AutoPower.assumedDeltaWatts"
        static let gridEmissionFactorGramsPerKWh = "AutoPower.gridEmissionFactorGramsPerKWh"
        static let nominalPackWattHours = "AutoPower.nominalPackWattHours"
        static let savingsDayKey = "AutoPower.savingsDayKey"
        static let dailyAutoLowPowerSeconds = "AutoPower.dailyAutoLowPowerSeconds"
        static let lifetimeAutoLowPowerSeconds = "AutoPower.lifetimeAutoLowPowerSeconds"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.isEnabled: true,
            Keys.inactivityThresholdSeconds: Self.defaultThresholdSeconds,
            Keys.includeMouseActivity: false,
            Keys.didAutoPowerEnableLowPowerMode: false,
            Keys.isLowCPUTriggerEnabled: false,
            Keys.cpuThresholdPercent: Self.defaultCPUThresholdPercent,
            Keys.cpuWakeThresholdPercent: Self.defaultWakeThreshold(for: Self.defaultCPUThresholdPercent),
            Keys.cpuSustainedDurationSeconds: Self.defaultCPUSustainedSeconds,
            Keys.cpuSpikeCooldownSeconds: Self.defaultCPUSpikeCooldownSeconds,
            Keys.triggerPolicy: TriggerPolicy.either.rawValue,
            Keys.isNotificationsEnabled: true,
            Keys.assumedDeltaWatts: Self.defaultAssumedDeltaWatts,
            Keys.gridEmissionFactorGramsPerKWh: Self.defaultGridEmissionFactor,
            Keys.nominalPackWattHours: Self.defaultNominalPackWattHours,
            Keys.savingsDayKey: "",
            Keys.dailyAutoLowPowerSeconds: 0.0,
            Keys.lifetimeAutoLowPowerSeconds: 0.0
        ])
    }

    public var isEnabled: Bool {
        get { defaults.bool(forKey: Keys.isEnabled) }
        set { defaults.set(newValue, forKey: Keys.isEnabled) }
    }

    public var inactivityThresholdSeconds: TimeInterval {
        get {
            let stored = defaults.double(forKey: Keys.inactivityThresholdSeconds)
            if stored <= 0 {
                return Self.defaultThresholdSeconds
            }
            return min(max(stored, Self.minThresholdSeconds), Self.maxThresholdSeconds)
        }
        set {
            let clamped = min(max(newValue, Self.minThresholdSeconds), Self.maxThresholdSeconds)
            defaults.set(clamped, forKey: Keys.inactivityThresholdSeconds)
        }
    }

    public var includeMouseActivity: Bool {
        get { defaults.bool(forKey: Keys.includeMouseActivity) }
        set { defaults.set(newValue, forKey: Keys.includeMouseActivity) }
    }

    public var didAutoPowerEnableLowPowerMode: Bool {
        get { defaults.bool(forKey: Keys.didAutoPowerEnableLowPowerMode) }
        set { defaults.set(newValue, forKey: Keys.didAutoPowerEnableLowPowerMode) }
    }

    public var isLowCPUTriggerEnabled: Bool {
        get { defaults.bool(forKey: Keys.isLowCPUTriggerEnabled) }
        set { defaults.set(newValue, forKey: Keys.isLowCPUTriggerEnabled) }
    }

    public static func defaultWakeThreshold(for lowThreshold: Double) -> Double {
        min(maxCPUWakeThresholdPercent, max(lowThreshold + 1.0, lowThreshold + defaultCPUWakeHysteresisDelta))
    }

    public var cpuThresholdPercent: Double {
        get {
            let stored = defaults.double(forKey: Keys.cpuThresholdPercent)
            if stored <= 0 { return Self.defaultCPUThresholdPercent }
            return min(max(stored, Self.minCPUThresholdPercent), Self.maxCPUThresholdPercent)
        }
        set {
            let clamped = min(max(newValue, Self.minCPUThresholdPercent), Self.maxCPUThresholdPercent)
            defaults.set(clamped, forKey: Keys.cpuThresholdPercent)
        }
    }

    public var cpuWakeThresholdPercent: Double {
        get {
            let low = cpuThresholdPercent
            let stored = defaults.double(forKey: Keys.cpuWakeThresholdPercent)
            let base = stored > 0 ? stored : Self.defaultWakeThreshold(for: low)
            return min(Self.maxCPUWakeThresholdPercent, max(low + 1.0, base))
        }
        set {
            let low = cpuThresholdPercent
            let clamped = min(Self.maxCPUWakeThresholdPercent, max(low + 1.0, newValue))
            defaults.set(clamped, forKey: Keys.cpuWakeThresholdPercent)
        }
    }

    public var cpuSustainedDurationSeconds: TimeInterval {
        get {
            let stored = defaults.double(forKey: Keys.cpuSustainedDurationSeconds)
            if stored <= 0 { return Self.defaultCPUSustainedSeconds }
            return min(max(stored, Self.minCPUSustainedSeconds), Self.maxCPUSustainedSeconds)
        }
        set {
            let clamped = min(max(newValue, Self.minCPUSustainedSeconds), Self.maxCPUSustainedSeconds)
            defaults.set(clamped, forKey: Keys.cpuSustainedDurationSeconds)
        }
    }

    public var cpuSpikeCooldownSeconds: TimeInterval {
        get {
            let stored = defaults.double(forKey: Keys.cpuSpikeCooldownSeconds)
            if stored <= 0 { return Self.defaultCPUSpikeCooldownSeconds }
            return min(max(stored, Self.minCPUSpikeCooldownSeconds), Self.maxCPUSpikeCooldownSeconds)
        }
        set {
            let clamped = min(max(newValue, Self.minCPUSpikeCooldownSeconds), Self.maxCPUSpikeCooldownSeconds)
            defaults.set(clamped, forKey: Keys.cpuSpikeCooldownSeconds)
        }
    }

    public var triggerPolicy: TriggerPolicy {
        get {
            guard let raw = defaults.string(forKey: Keys.triggerPolicy),
                  let policy = TriggerPolicy(rawValue: raw) else {
                return .either
            }
            return policy
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.triggerPolicy)
        }
    }

    public var isNotificationsEnabled: Bool {
        get { defaults.bool(forKey: Keys.isNotificationsEnabled) }
        set { defaults.set(newValue, forKey: Keys.isNotificationsEnabled) }
    }

    public var assumedDeltaWatts: Double {
        get {
            let stored = defaults.double(forKey: Keys.assumedDeltaWatts)
            if stored <= 0 { return Self.defaultAssumedDeltaWatts }
            return min(max(stored, Self.minAssumedDeltaWatts), Self.maxAssumedDeltaWatts)
        }
        set {
            let clamped = min(max(newValue, Self.minAssumedDeltaWatts), Self.maxAssumedDeltaWatts)
            defaults.set(clamped, forKey: Keys.assumedDeltaWatts)
        }
    }

    public var gridEmissionFactorGramsPerKWh: Double {
        get {
            let stored = defaults.double(forKey: Keys.gridEmissionFactorGramsPerKWh)
            if stored <= 0 { return Self.defaultGridEmissionFactor }
            return min(max(stored, Self.minGridEmissionFactor), Self.maxGridEmissionFactor)
        }
        set {
            let clamped = min(max(newValue, Self.minGridEmissionFactor), Self.maxGridEmissionFactor)
            defaults.set(clamped, forKey: Keys.gridEmissionFactorGramsPerKWh)
        }
    }

    public var nominalPackWattHours: Double {
        get {
            let stored = defaults.double(forKey: Keys.nominalPackWattHours)
            if stored <= 0 { return Self.defaultNominalPackWattHours }
            return min(max(stored, Self.minNominalPackWattHours), Self.maxNominalPackWattHours)
        }
        set {
            let clamped = min(max(newValue, Self.minNominalPackWattHours), Self.maxNominalPackWattHours)
            defaults.set(clamped, forKey: Keys.nominalPackWattHours)
        }
    }

    public var savingsDayKey: String {
        get { defaults.string(forKey: Keys.savingsDayKey) ?? "" }
        set { defaults.set(newValue, forKey: Keys.savingsDayKey) }
    }

    public var dailyAutoLowPowerSeconds: TimeInterval {
        get { max(0, defaults.double(forKey: Keys.dailyAutoLowPowerSeconds)) }
        set { defaults.set(max(0, newValue), forKey: Keys.dailyAutoLowPowerSeconds) }
    }

    public var lifetimeAutoLowPowerSeconds: TimeInterval {
        get { max(0, defaults.double(forKey: Keys.lifetimeAutoLowPowerSeconds)) }
        set { defaults.set(max(0, newValue), forKey: Keys.lifetimeAutoLowPowerSeconds) }
    }
}

public enum DurationFormatter {
    public static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%dh %02dm %02ds", hours, minutes, secs)
        }
        if minutes > 0 {
            return String(format: "%dm %02ds", minutes, secs)
        }
        return "\(secs)s"
    }

    public static func formatCompact(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        if minutes > 0 {
            return secs == 0 ? "\(minutes)m" : "\(minutes)m \(secs)s"
        }
        return "\(secs)s"
    }
}
