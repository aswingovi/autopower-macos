import AppKit
import AutoPowerCore
import Foundation
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var controller: AutoPowerController!
    private var viewModel: AutoPowerViewModel!
    private let loginItemManager = LoginItemManager()
    private let notificationManager = NotificationManager()
    private let logger = DiagnosticsLogger.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Prevent duplicate running instances
        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            if running.count > 1 {
                logger.info("Another instance of AutoPower is already running; exiting duplicate instance.")
                NSApp.terminate(nil)
                return
            }
        }

        let settings = UserDefaultsSettingsStore()
        if let detectedWh = BatteryPackSpecReader.readNominalWattHours(),
           abs(settings.nominalPackWattHours - UserDefaultsSettingsStore.defaultNominalPackWattHours) < 0.05 {
            settings.nominalPackWattHours = detectedWh
        }

        let powerManager = SystemPowerManager(logger: logger)
        let inputMonitor = GlobalInputActivityMonitor(logger: logger)
        let powerSourceMonitor = SystemPowerSourceMonitor(logger: logger)
        let cpuMonitor = HostCPUUsageMonitor(logger: logger)

        controller = AutoPowerController(
            powerManager: powerManager,
            inputMonitor: inputMonitor,
            powerSourceMonitor: powerSourceMonitor,
            cpuMonitor: cpuMonitor,
            settings: settings,
            logger: logger
        )

        viewModel = AutoPowerViewModel(
            controller: controller,
            loginItemManager: loginItemManager,
            logger: logger
        )
        bindViewModelActions()
        setupStatusBarAndPopover()

        controller.onStateChanged = { [weak self] state in
            DispatchQueue.main.async {
                self?.updateStatusIcon(for: state)
                self?.viewModel.applyState(state)
            }
        }

        controller.onAutomaticPowerTransition = { [weak self] event in
            DispatchQueue.main.async {
                self?.notificationManager.post(event)
            }
        }

        if settings.isNotificationsEnabled {
            notificationManager.requestAuthorizationIfNeeded()
        }

        controller.start()
        updateStatusIcon(for: controller.state)
        viewModel.applyState(controller.state)
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.stopLiveUpdates()
        controller?.shutdown()
    }

    // MARK: - Status Bar & Popover Setup

    private func setupStatusBarAndPopover() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        let hostingController = NSHostingController(rootView: AutoPowerPopoverView(vm: viewModel))
        hostingController.sizingOptions = [.preferredContentSize]
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = hostingController
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - NSPopoverDelegate (Live Timer Only While Open)

    func popoverWillShow(_ notification: Notification) {
        viewModel.startLiveUpdates()
        popover.contentViewController?.view.layoutSubtreeIfNeeded()
    }

    func popoverDidClose(_ notification: Notification) {
        viewModel.stopLiveUpdates()
    }

    // MARK: - Status Icon

    private func updateStatusIcon(for state: AutoPowerState) {
        guard let button = statusItem?.button else { return }

        let symbolName: String
        let description: String

        if !state.isEnabled {
            symbolName = "bolt.slash"
            description = "AutoPower Disabled"
        } else if !state.hasInputMonitoringPermission || !state.isAuthorizedForPowerControl {
            symbolName = "exclamationmark.triangle"
            description = "AutoPower Setup Needed"
        } else if state.powerSource == .acPower {
            symbolName = "powerplug.fill"
            description = "AutoPower Paused on AC Power"
        } else if state.batteryPowerMode == .lowPower {
            symbolName = "leaf.fill"
            description = "AutoPower: Low Power Mode"
        } else {
            symbolName = "bolt.fill"
            description = "AutoPower: Normal Power Mode"
        }

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: description) {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.title = state.batteryPowerMode == .lowPower ? "LP" : "NP"
        }
        button.toolTip = "\(description) — \(state.effectiveStatusSummary)"
    }

    // MARK: - ViewModel Actions

    private func bindViewModelActions() {
        viewModel.onRequestCustomThreshold = { [weak self] in
            self?.handleCustomThreshold()
        }
        viewModel.onRequestCustomCPUThreshold = { [weak self] in
            self?.handleCustomCPUThreshold()
        }
        viewModel.onRequestAuthorizePower = { [weak self] in
            self?.handleAuthorizePowerControl()
        }
        viewModel.onRequestRevokePower = { [weak self] in
            self?.handleRevokePowerControl()
        }
        viewModel.onRequestGrantInputPermission = { [weak self] in
            self?.handleGrantInputPermission()
        }
        viewModel.onRequestOpenInputSettings = { [weak self] in
            self?.openInputMonitoringSettings()
        }
        viewModel.onRequestOpenDiagnosticLog = { [weak self] in
            self?.handleOpenDiagnosticLog()
        }
        viewModel.onRequestQuit = {
            NSApp.terminate(nil)
        }
        viewModel.onNotificationsToggled = { [weak self] enabled in
            if enabled {
                self?.notificationManager.requestAuthorizationIfNeeded()
            }
        }
        viewModel.onAlert = { [weak self] title, message in
            self?.showInfoAlert(title: title, message: message)
        }
    }

    private func handleCustomThreshold() {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Custom Inactivity Threshold"
        alert.informativeText = "Enter keyboard inactivity duration in minutes (e.g. 5, 0.5 for 30 seconds, up to 120):"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Set Threshold")
        alert.addButton(withTitle: "Cancel")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        let currentMinutes = controller.state.inactivityThresholdSeconds / 60.0
        input.stringValue = currentMinutes.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(currentMinutes))
            : String(format: "%.1f", currentMinutes)
        alert.accessoryView = input

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        let raw = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let minutes = Double(raw), minutes >= (10.0 / 60.0), minutes <= 120.0 else {
            showInfoAlert(
                title: "Invalid Threshold",
                message: "Please enter a number between 0.2 (12 seconds) and 120 minutes."
            )
            return
        }
        controller.setInactivityThreshold(seconds: (minutes * 60.0).rounded())
    }

    private func handleCustomCPUThreshold() {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Custom Low-CPU Threshold"
        alert.informativeText = "Enter a CPU usage threshold between 5% and 89% (strictly < 90%).\n60% is a practical heuristic, not a fixed Apple throttle limit."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Set Threshold")
        alert.addButton(withTitle: "Cancel")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        input.stringValue = String(Int(controller.state.cpuThresholdPercent.rounded()))
        alert.accessoryView = input

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        let raw = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value >= 5.0, value <= 89.0 else {
            showInfoAlert(
                title: "Invalid CPU Threshold",
                message: "Please enter a number between 5 and 89."
            )
            return
        }
        controller.setCPUThreshold(percent: value.rounded(), syncDefaultWakeThreshold: true)
    }

    private func handleGrantInputPermission() {
        popover.performClose(nil)
        let granted = controller.requestInputMonitoringPermission()
        if !granted {
            openInputMonitoringSettings()
            showInfoAlert(
                title: "Enable Input Monitoring",
                message: "Enable AutoPower in System Settings → Privacy & Security → Input Monitoring.\n\nIf AutoPower is already checked after an update, toggle it off and back on, then relaunch AutoPower."
            )
        }
    }

    private func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    private func handleAuthorizePowerControl() {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let confirm = NSAlert()
        confirm.messageText = "One-Time Power Control Authorization"
        confirm.informativeText = """
        macOS requires administrator privileges to toggle Low Power Mode via pmset.

        AutoPower will install a minimal, validated rule at /etc/sudoers.d/autopower that ONLY permits:
        • /usr/bin/pmset -b lowpowermode 0
        • /usr/bin/pmset -b lowpowermode 1

        You will only be asked for your administrator password once, and you can revoke it anytime from Setup & Diagnostics or the uninstall script.
        """
        confirm.addButton(withTitle: "Authorize")
        confirm.addButton(withTitle: "Cancel")

        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        switch controller.installOneTimeAuthorization() {
        case .success:
            showInfoAlert(
                title: "Authorization Complete",
                message: "AutoPower can now switch between Normal Power Mode and Low Power Mode automatically without prompting for a password."
            )
        case .failure(let error):
            if let pmError = error as? PowerManagerError, pmError == .authorizationCancelled {
                return
            }
            showInfoAlert(
                title: "Authorization Failed",
                message: error.localizedDescription
            )
        }
    }

    private func handleRevokePowerControl() {
        popover.performClose(nil)
        switch controller.revokeOneTimeAuthorization() {
        case .success:
            showInfoAlert(
                title: "Authorization Revoked",
                message: "Removed /etc/sudoers.d/autopower. AutoPower will no longer be able to run pmset until re-authorized."
            )
        case .failure(let error):
            if let pmError = error as? PowerManagerError, pmError == .authorizationCancelled {
                return
            }
            showInfoAlert(
                title: "Revocation Failed",
                message: error.localizedDescription
            )
        }
    }

    private func handleOpenDiagnosticLog() {
        popover.performClose(nil)
        let logURL = logger.logFileURL
        if FileManager.default.fileExists(atPath: logURL.path) {
            NSWorkspace.shared.open(logURL)
        } else {
            showInfoAlert(
                title: "No Log File Yet",
                message: "Diagnostic logs will be written to:\n\(logURL.path)"
            )
        }
    }

    private func showInfoAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
