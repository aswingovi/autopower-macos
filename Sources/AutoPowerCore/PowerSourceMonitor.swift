import AppKit
import Foundation
import IOKit.ps

public protocol PowerSourceMonitoring: AnyObject {
    var currentPowerSource: PowerSource { get }
    var currentBatteryPercent: Int? { get }
    var onPowerSourceChanged: ((PowerSource) -> Void)? { get set }
    var onBatteryPercentChanged: ((Int?) -> Void)? { get set }
    var onSystemPowerStateChanged: ((Bool) -> Void)? { get set }
    var onSystemWillSleep: (() -> Void)? { get set }
    var onSystemDidWake: (() -> Void)? { get set }
    func start()
    func stop()
}

public final class SystemPowerSourceMonitor: PowerSourceMonitoring {
    public var onPowerSourceChanged: ((PowerSource) -> Void)?
    public var onBatteryPercentChanged: ((Int?) -> Void)?
    public var onSystemPowerStateChanged: ((Bool) -> Void)?
    public var onSystemWillSleep: (() -> Void)?
    public var onSystemDidWake: (() -> Void)?

    public private(set) var currentPowerSource: PowerSource = .unknown
    public private(set) var currentBatteryPercent: Int?

    private var runLoopSource: CFRunLoopSource?
    private var powerStateObserver: NSObjectProtocol?
    private var willSleepObserver: NSObjectProtocol?
    private var didWakeObserver: NSObjectProtocol?
    private let logger: DiagnosticsLogger

    public init(logger: DiagnosticsLogger = .shared) {
        self.logger = logger
        self.currentPowerSource = Self.readCurrentPowerSource()
        self.currentBatteryPercent = Self.readCurrentBatteryPercent()
    }

    deinit {
        stop()
    }

    public func start() {
        stop()

        currentPowerSource = Self.readCurrentPowerSource()
        currentBatteryPercent = Self.readCurrentBatteryPercent()

        // Event-driven IOKit power source notifications (AC <-> Battery transitions)
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let unmanagedSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<SystemPowerSourceMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.handlePowerSourceCallback()
        }, context) {
            let source = unmanagedSource.takeRetainedValue()
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        } else {
            logger.warning("Failed to create IOPSNotificationCreateRunLoopSource.")
        }

        // Native Low Power Mode change notification
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.onSystemPowerStateChanged?(ProcessInfo.processInfo.isLowPowerModeEnabled)
        }

        // Sleep and wake notifications
        let wsCenter = NSWorkspace.shared.notificationCenter
        willSleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.onSystemWillSleep?()
        }

        didWakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.handlePowerSourceCallback()
            self.onSystemDidWake?()
        }
    }

    public func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = nil
        }
        if let observer = powerStateObserver {
            NotificationCenter.default.removeObserver(observer)
            powerStateObserver = nil
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let observer = willSleepObserver {
            wsCenter.removeObserver(observer)
            willSleepObserver = nil
        }
        if let observer = didWakeObserver {
            wsCenter.removeObserver(observer)
            didWakeObserver = nil
        }
    }

    private func handlePowerSourceCallback() {
        let updatedSource = Self.readCurrentPowerSource()
        if updatedSource != currentPowerSource {
            currentPowerSource = updatedSource
            DispatchQueue.main.async { [weak self] in
                self?.onPowerSourceChanged?(updatedSource)
            }
        }
        let updatedPercent = Self.readCurrentBatteryPercent()
        if updatedPercent != currentBatteryPercent {
            currentBatteryPercent = updatedPercent
            DispatchQueue.main.async { [weak self] in
                self?.onBatteryPercentChanged?(updatedPercent)
            }
        }
    }

    public static func readCurrentBatteryPercent() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                  maxCap > 0 else {
                continue
            }
            return min(100, max(0, Int((Double(current) / Double(maxCap) * 100.0).rounded())))
        }
        return nil
    }

    public static func readCurrentPowerSource() -> PowerSource {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else {
            return .unknown
        }

        if type == kIOPSBatteryPowerValue {
            return .battery
        } else if type == kIOPSACPowerValue {
            return .acPower
        } else {
            return .unknown
        }
    }
}
