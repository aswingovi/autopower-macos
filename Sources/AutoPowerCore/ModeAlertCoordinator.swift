import Foundation

public struct ModeAlertContent: Equatable, Sendable {
    public let mode: PowerMode
    public let headline: String
    public let reason: String

    public init(mode: PowerMode, reason: String) {
        self.mode = mode
        self.headline = (mode == .lowPower)
            ? "Low Power Mode Enabled"
            : "Low Power Mode Disabled — Normal Mode"
        self.reason = reason
    }
}

public protocol ModeAlertTimerScheduling: AnyObject {
    var isScheduled: Bool { get }
    var scheduledDelay: TimeInterval? { get }
    func schedule(after delay: TimeInterval, handler: @escaping () -> Void)
    func cancel()
}

public final class DispatchModeAlertTimerScheduler: ModeAlertTimerScheduling {
    private var timer: DispatchSourceTimer?
    public private(set) var scheduledDelay: TimeInterval?
    private let queue: DispatchQueue

    public var isScheduled: Bool { timer != nil }

    public init(queue: DispatchQueue = .main) {
        self.queue = queue
    }

    deinit {
        cancel()
    }

    public func schedule(after delay: TimeInterval, handler: @escaping () -> Void) {
        cancel()
        let clamped = max(0.1, delay)
        scheduledDelay = clamped
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + clamped, leeway: .milliseconds(250))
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
        scheduledDelay = nil
    }
}

/// Coordinates the non-blocking floating mode-change alert.
/// Replaces any existing alert in place (never stacks), resets the auto-dismiss timer on update,
/// and supports configurable durations from 10s up to 10m (or completely disabled).
public final class ModeAlertCoordinator {
    public var onShowOrUpdate: ((ModeAlertContent) -> Void)?
    public var onDismiss: (() -> Void)?

    public private(set) var activeAlert: ModeAlertContent?
    private let timerScheduler: ModeAlertTimerScheduling

    public init(timerScheduler: ModeAlertTimerScheduling = DispatchModeAlertTimerScheduler()) {
        self.timerScheduler = timerScheduler
    }

    public func present(
        mode: PowerMode,
        reason: String,
        enabled: Bool,
        durationSeconds: TimeInterval
    ) {
        guard enabled else {
            dismiss()
            return
        }

        let content = ModeAlertContent(mode: mode, reason: reason)
        activeAlert = content
        onShowOrUpdate?(content)

        let clampedDuration = min(
            UserDefaultsSettingsStore.maxHUDAlertDurationSeconds,
            max(UserDefaultsSettingsStore.minHUDAlertDurationSeconds, durationSeconds)
        )
        timerScheduler.schedule(after: clampedDuration) { [weak self] in
            self?.dismiss()
        }
    }

    public func dismiss() {
        timerScheduler.cancel()
        guard activeAlert != nil else { return }
        activeAlert = nil
        onDismiss?()
    }
}
