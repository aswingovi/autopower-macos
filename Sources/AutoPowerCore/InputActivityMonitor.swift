import CoreGraphics
import Foundation

public enum InputEventKind: Equatable, Sendable {
    case keyboard
    case mouse
}

public protocol InputMonitoring: AnyObject {
    var includeMouseActivity: Bool { get set }
    var isMonitoring: Bool { get }
    var hasInputMonitoringPermission: Bool { get }
    var onActivity: ((InputEventKind) -> Void)? { get set }
    @discardableResult
    func start() -> Bool
    func stop()
    @discardableResult
    func requestPermission() -> Bool
}

public final class GlobalInputActivityMonitor: InputMonitoring {
    public var onActivity: ((InputEventKind) -> Void)?

    public var includeMouseActivity: Bool = false {
        didSet {
            guard oldValue != includeMouseActivity else { return }
            if isMonitoring {
                stop()
                _ = start()
            }
        }
    }

    public private(set) var isMonitoring: Bool = false

    public var hasInputMonitoringPermission: Bool {
        CGPreflightListenEventAccess()
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let logger: DiagnosticsLogger

    public init(includeMouseActivity: Bool = false, logger: DiagnosticsLogger = .shared) {
        self.includeMouseActivity = includeMouseActivity
        self.logger = logger
    }

    deinit {
        stop()
    }

    @discardableResult
    public func requestPermission() -> Bool {
        CGRequestListenEventAccess()
    }

    @discardableResult
    public func start() -> Bool {
        stop()

        let mask = buildEventMask(includeMouse: includeMouseActivity)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        // .listenOnly guarantees AutoPower can NEVER intercept, delay, or alter keyboard or mouse input.
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let monitor = Unmanaged<GlobalInputActivityMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                monitor.handleEvent(type: type)
                return Unmanaged.passUnretained(event)
            },
            userInfo: userInfo
        ) else {
            isMonitoring = false
            logger.warning("Could not create listen-only CGEventTap. Input Monitoring permission is required.")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        guard let source else {
            CFMachPortInvalidate(tap)
            isMonitoring = false
            logger.error("Failed to create CFRunLoopSource for CGEventTap.")
            return false
        }

        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isMonitoring = true
        logger.info("Started listen-only global input monitor (mouseActivity=\(includeMouseActivity)).")
        return true
    }

    public func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if isMonitoring {
            isMonitoring = false
            logger.info("Stopped global input monitor.")
        }
    }

    private func handleEvent(type: CGEventType) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                logger.warning("CGEventTap was disabled by macOS (\(type.rawValue)); re-enabling.")
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        switch type {
        case .keyDown, .flagsChanged:
            // Never inspect or log keycodes/characters for user privacy.
            onActivity?(.keyboard)
        case .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            if includeMouseActivity {
                onActivity?(.mouse)
            }
        default:
            break
        }
    }

    private func buildEventMask(includeMouse: Bool) -> CGEventMask {
        var mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        if includeMouse {
            mask |= (1 << CGEventType.mouseMoved.rawValue)
            mask |= (1 << CGEventType.leftMouseDown.rawValue)
            mask |= (1 << CGEventType.rightMouseDown.rawValue)
            mask |= (1 << CGEventType.otherMouseDown.rawValue)
            mask |= (1 << CGEventType.scrollWheel.rawValue)
        }

        return mask
    }
}
