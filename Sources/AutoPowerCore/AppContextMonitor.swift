import AppKit
import ApplicationServices
import Foundation

public struct RunningAppInfo: Equatable, Identifiable, Sendable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let displayName: String

    public init(bundleIdentifier: String, displayName: String) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
    }
}

public struct AppContextSnapshot: Equatable, Sendable {
    public let frontmostBundleID: String?
    public let frontmostAppName: String?
    public let runningBundleIDs: Set<String>
    public let isFrontmostFullScreenOrMaximized: Bool

    public init(
        frontmostBundleID: String? = nil,
        frontmostAppName: String? = nil,
        runningBundleIDs: Set<String> = [],
        isFrontmostFullScreenOrMaximized: Bool = false
    ) {
        self.frontmostBundleID = frontmostBundleID
        self.frontmostAppName = frontmostAppName
        self.runningBundleIDs = runningBundleIDs
        self.isFrontmostFullScreenOrMaximized = isFrontmostFullScreenOrMaximized
    }
}

public protocol AppContextMonitoring: AnyObject {
    var currentContext: AppContextSnapshot { get }
    var hasAccessibilityPermission: Bool { get }
    var onContextChanged: ((AppContextSnapshot) -> Void)? { get set }
    func start()
    func stop()
    func refresh()
    func listRunningApps() -> [RunningAppInfo]
}

/// Event-driven monitor for running/frontmost apps and full-screen/maximized window state.
/// Gracefully degrades full-screen detection when macOS Accessibility permission is absent.
public final class SystemAppContextMonitor: AppContextMonitoring {
    public var onContextChanged: ((AppContextSnapshot) -> Void)?
    public private(set) var currentContext: AppContextSnapshot = AppContextSnapshot()

    public var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    private var observers: [NSObjectProtocol] = []
    private let logger: DiagnosticsLogger

    public init(logger: DiagnosticsLogger = .shared) {
        self.logger = logger
    }

    deinit {
        stop()
    }

    public func start() {
        stop()
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification
        ]
        for name in names {
            let obs = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            }
            observers.append(obs)
        }
        refresh()
    }

    public func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for obs in observers {
            center.removeObserver(obs)
        }
        observers.removeAll()
    }

    public func refresh() {
        let workspace = NSWorkspace.shared
        let frontmost = workspace.frontmostApplication
        let regularApps = workspace.runningApplications.filter { $0.activationPolicy == .regular }
        let runningIDs = Set(regularApps.compactMap { $0.bundleIdentifier?.lowercased() })

        let frontmostID = frontmost?.bundleIdentifier?.lowercased()
        let frontmostName = frontmost?.localizedName
        let isFullScreen = detectFullScreenOrMaximized(for: frontmost)

        let updated = AppContextSnapshot(
            frontmostBundleID: frontmostID,
            frontmostAppName: frontmostName,
            runningBundleIDs: runningIDs,
            isFrontmostFullScreenOrMaximized: isFullScreen
        )
        if updated != currentContext {
            currentContext = updated
            onContextChanged?(updated)
        }
    }

    public func listRunningApps() -> [RunningAppInfo] {
        let ownBundleID = Bundle.main.bundleIdentifier?.lowercased()
        var seen = Set<String>()
        var result: [RunningAppInfo] = []

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { continue }
            let lower = bundleID.lowercased()
            if lower == ownBundleID || seen.contains(lower) { continue }
            seen.insert(lower)
            result.append(RunningAppInfo(
                bundleIdentifier: bundleID,
                displayName: app.localizedName ?? bundleID
            ))
        }
        return result.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private func detectFullScreenOrMaximized(for app: NSRunningApplication?) -> Bool {
        guard let app, AXIsProcessTrusted() else {
            return false
        }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var focusedWindowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef) == .success,
              let windowRef = focusedWindowRef else {
            return false
        }
        let windowElement = windowRef as! AXUIElement

        // 1. Native macOS Full-Screen attribute
        var fullScreenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(windowElement, "AXFullScreen" as CFString, &fullScreenRef) == .success,
           let isFS = fullScreenRef as? Bool, isFS {
            return true
        }

        // 2. Maximized window heuristic (>= 95% of main screen visible frame)
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let sizeVal = sizeRef,
           CFGetTypeID(sizeVal) == AXValueGetTypeID() {
            var winSize = CGSize.zero
            if AXValueGetValue(sizeVal as! AXValue, .cgSize, &winSize),
               let screenFrame = NSScreen.main?.visibleFrame,
               screenFrame.width > 0, screenFrame.height > 0 {
                let widthRatio = winSize.width / screenFrame.width
                let heightRatio = winSize.height / screenFrame.height
                if widthRatio >= 0.95 && heightRatio >= 0.95 {
                    return true
                }
            }
        }
        return false
    }
}
