import AutoPowerCore
import SwiftUI

private enum PopoverTab: String, CaseIterable {
    case overview = "Overview"
    case rules = "Rules & Alerts"
}

struct AutoPowerPopoverView: View {
    @ObservedObject var vm: AutoPowerViewModel
    @State private var selectedTab: PopoverTab = .overview
    @State private var showEstimatorSettings = false

    private let cpuPresets: [Double] = [15, 25, 40, 60, 75, 85]

    private let sustainedPresets: [(label: String, seconds: TimeInterval)] = [
        ("10s", 10),
        ("15s", 15),
        ("30s", 30),
        ("1m", 60),
        ("2m", 120),
        ("5m", 300)
    ]

    private let cooldownPresets: [(label: String, seconds: TimeInterval)] = [
        ("5s", 5),
        ("10s", 10),
        ("15s", 15),
        ("30s", 30),
        ("60s", 60)
    ]

    private let snoozePresets: [(label: String, seconds: TimeInterval)] = [
        ("15m", 900),
        ("30m", 1800),
        ("1h", 3600)
    ]

    private let alertDurationPresets: [(label: String, seconds: TimeInterval)] = [
        ("10s", 10),
        ("30s", 30),
        ("1m", 60),
        ("5m", 300),
        ("10m", 600)
    ]

    private let batteryFloorPresets: [Int] = [10, 15, 20, 25, 30]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerSection
            setupBannerIfNeeded

            Picker("", selection: $selectedTab) {
                ForEach(PopoverTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            if selectedTab == .overview {
                savingsCard
                cpuControlsCard
                snoozeRow
            } else {
                appRulesCard
                fullScreenAndBatteryCard
                alertsCard
            }

            footerSection
        }
        .padding(10)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial)
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: statusSymbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(statusTint)
                    .frame(width: 24, height: 24)
                    .background(statusTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 0.5) {
                    HStack(spacing: 4) {
                        Text("AutoPower")
                            .font(.system(size: 13, weight: .semibold))
                        Text("by Stillform Tools")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                    Text(vm.state.effectiveStatusSummary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { vm.state.isEnabled },
                    set: { vm.controller.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            HStack(spacing: 5) {
                statusPill(
                    icon: vm.state.batteryPowerMode == .lowPower ? "leaf.fill" : "bolt.fill",
                    text: vm.state.batteryPowerMode.shortName,
                    tint: vm.state.batteryPowerMode == .lowPower ? .green : .accentColor
                )

                let battText: String = {
                    if vm.state.powerSource == .acPower { return "AC" }
                    if let pct = vm.state.batteryPercent { return "Batt \(pct)%" }
                    return "Battery"
                }()
                statusPill(
                    icon: vm.state.powerSource == .acPower ? "powerplug.fill" : "battery.75",
                    text: battText,
                    tint: vm.state.powerSource == .acPower ? .orange : .secondary
                )

                Spacer()

                if let cpu = vm.cpuUsageLast5Seconds ?? vm.state.latestCPUUsagePercent {
                    Text("CPU (5s) \(Int(cpu.rounded()))%")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(vm.state.isInCPUCooldown ? .orange : .secondary)
                        .help("Host CPU usage over the last 5 seconds")
                }
            }

            HStack(spacing: 4) {
                Text("Last:")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(vm.state.lastDecisionReason)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if vm.snoozeRemainingSeconds > 0 {
                    Button("Resume (\(DurationFormatter.formatCompact(vm.snoozeRemainingSeconds)))") {
                        vm.controller.cancelSnooze()
                    }
                    .font(.system(size: 9, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                }
            }

            if let error = vm.state.lastError, !error.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    // MARK: - Setup Banner

    @ViewBuilder
    private var setupBannerIfNeeded: some View {
        if !vm.state.isAuthorizedForPowerControl {
            Button {
                vm.onRequestAuthorizePower?()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                    Text("Authorize Power Control (One-Time)…")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5))
                }
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Overview Tab: Savings Card

    private var savingsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Today's Estimated Savings", systemImage: "leaf.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(DurationFormatter.formatCompact(vm.liveSavings.autoLowPowerSeconds))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 5) {
                savingsMetric(value: String(format: "%.2f Wh", vm.liveSavings.estimatedWattHoursSaved), label: "Energy")
                savingsMetric(value: String(format: "~%.1f%%", vm.liveSavings.estimatedBatteryPercentSaved), label: "Battery Eq.")
                savingsMetric(value: String(format: "~%.1f g", vm.liveSavings.estimatedCO2GramsSaved), label: "CO₂ Saved")
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    Text("Lifetime (fun est.):")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.2f Wh • %@", vm.liveSavings.lifetimeWattHoursSaved, vm.liveSavings.formattedLifetimeCO2))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    Spacer()
                }
                Text(vm.liveSavings.lifetimeFunEquivalent)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            HStack {
                Text("Rough est. (\(String(format: "%.1f", vm.liveSavings.assumedDeltaWatts))W Δ • \(Int(vm.liveSavings.gridEmissionFactorGramsPerKWh)) g/kWh)")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(showEstimatorSettings ? "Done" : "Tune") {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showEstimatorSettings.toggle()
                    }
                }
                .font(.system(size: 9.5, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }

            if showEstimatorSettings {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Assumed LPM Savings")
                            .font(.system(size: 10))
                        Spacer()
                        Text(String(format: "%.1f W", vm.state.dailySavings.assumedDeltaWatts))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { vm.state.dailySavings.assumedDeltaWatts },
                            set: { vm.controller.setAssumedDeltaWatts($0) }
                        ),
                        in: 0.5...8.0,
                        step: 0.5
                    )
                    .controlSize(.mini)

                    HStack(spacing: 4) {
                        gridPresetButton(label: "India 708", value: 708)
                        gridPresetButton(label: "Global 475", value: 475)
                        gridPresetButton(label: "US 386", value: 386)
                        gridPresetButton(label: "EU 251", value: 251)
                    }

                    HStack {
                        Text("Pack: \(String(format: "%.1f", vm.state.dailySavings.nominalPackWattHours)) Wh")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset Today") {
                            vm.controller.resetTodaySavings()
                        }
                        .font(.system(size: 9.5))
                        .buttonStyle(.plain)
                        .foregroundStyle(.red.opacity(0.85))
                    }
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Overview Tab: CPU Controls

    private var cpuControlsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("CPU Trigger (5s avg on battery)")
                    .font(.system(size: 10.5, weight: .semibold))
                Spacer()
                Text("≤ \(Int(vm.state.cpuThresholdPercent.rounded()))% / ≥ \(Int(vm.state.cpuWakeThresholdPercent.rounded()))%")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Slider(
                    value: Binding(
                        get: { vm.state.cpuThresholdPercent },
                        set: { vm.controller.setCPUThreshold(percent: $0) }
                    ),
                    in: 5...89,
                    step: 1
                )
                .controlSize(.mini)

                HStack(spacing: 3) {
                    ForEach(cpuPresets, id: \.self) { preset in
                        chipButton(
                            title: "\(Int(preset))%",
                            isSelected: Int(vm.state.cpuThresholdPercent.rounded()) == Int(preset)
                        ) {
                            vm.controller.setCPUThreshold(percent: preset, syncDefaultWakeThreshold: true)
                        }
                    }
                    chipButton(
                        title: "…",
                        isSelected: !cpuPresets.contains { Int($0) == Int(vm.state.cpuThresholdPercent.rounded()) }
                    ) {
                        vm.onRequestCustomCPUThreshold?()
                    }
                    .help("Enter custom CPU threshold (5%–89%)")
                }
            }

            HStack(spacing: 6) {
                Text("Wake ≥ (5s)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                let minWake = min(94.0, vm.state.cpuThresholdPercent + 1.0)
                Slider(
                    value: Binding(
                        get: { max(minWake, vm.state.cpuWakeThresholdPercent) },
                        set: { vm.controller.setCPUWakeThreshold(percent: $0) }
                    ),
                    in: minWake...95,
                    step: 1
                )
                .controlSize(.mini)
                Text("\(Int(vm.state.cpuWakeThresholdPercent.rounded()))%")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .trailing)
            }

            Text("60% is a practical heuristic, not a fixed Apple throttle limit.")
                .font(.system(size: 8.5))
                .foregroundStyle(.tertiary)

            HStack(spacing: 3) {
                Text("Sustain")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .leading)
                ForEach(sustainedPresets, id: \.seconds) { preset in
                    chipButton(
                        title: preset.label,
                        isSelected: Int(vm.state.cpuSustainedDurationSeconds.rounded()) == Int(preset.seconds)
                    ) {
                        vm.controller.setCPUSustainedDuration(seconds: preset.seconds)
                    }
                }
            }

            HStack(spacing: 3) {
                Text("Cooldown")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .leading)
                ForEach(cooldownPresets, id: \.seconds) { preset in
                    chipButton(
                        title: preset.label,
                        isSelected: Int(vm.state.cpuSpikeCooldownSeconds.rounded()) == Int(preset.seconds)
                    ) {
                        vm.controller.setCPUSpikeCooldown(seconds: preset.seconds)
                    }
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var snoozeRow: some View {
        HStack(spacing: 4) {
            Text("Snooze")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)

            ForEach(snoozePresets, id: \.seconds) { preset in
                chipButton(title: preset.label, isSelected: false) {
                    vm.controller.snooze(for: preset.seconds)
                }
            }

            if vm.snoozeRemainingSeconds > 0 {
                chipButton(title: "Off", isSelected: true) {
                    vm.controller.cancelSnooze()
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Rules & Alerts Tab

    private var appRulesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Per-App Overrides")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Menu {
                    if vm.runningApps.isEmpty {
                        Text("No running apps found")
                    } else {
                        ForEach(vm.runningApps) { app in
                            Menu(app.displayName) {
                                Button("Requires Normal") {
                                    vm.controller.upsertAppRule(AppRule(bundleIdentifier: app.bundleIdentifier, displayName: app.displayName, mode: .normal))
                                }
                                Button("Strict Low Power") {
                                    vm.controller.upsertAppRule(AppRule(bundleIdentifier: app.bundleIdentifier, displayName: app.displayName, mode: .lowPower))
                                }
                                Button("Auto") {
                                    vm.controller.upsertAppRule(AppRule(bundleIdentifier: app.bundleIdentifier, displayName: app.displayName, mode: .auto))
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Custom Bundle ID…") {
                        vm.onRequestCustomAppRule?()
                    }
                } label: {
                    Label("Add", systemImage: "plus.circle.fill")
                        .font(.system(size: 10, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if vm.state.appRules.isEmpty {
                Text("No app overrides. Add a running app or bundle ID (Requires Normal wins if both are active).")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(vm.state.appRules) { rule in
                            HStack(spacing: 5) {
                                Text(rule.displayName)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { rule.mode },
                                    set: { newMode in
                                        var updated = rule
                                        updated.mode = newMode
                                        vm.controller.upsertAppRule(updated)
                                    }
                                )) {
                                    ForEach(AppRuleMode.allCases, id: \.self) { m in
                                        Text(m.shortName).tag(m)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .controlSize(.mini)
                                .frame(width: 66)

                                Button {
                                    vm.controller.removeAppRule(bundleIdentifier: rule.bundleIdentifier)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(maxHeight: 92)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var fullScreenAndBatteryCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Full-Screen / Maximized")
                    .font(.system(size: 10.5, weight: .semibold))
                Spacer()
                if !vm.state.hasAccessibilityPermission {
                    Button("Grant AX…") {
                        vm.onRequestOpenAccessibilitySettings?()
                    }
                    .font(.system(size: 9.5, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                }
            }

            Picker("", selection: Binding(
                get: { vm.state.fullScreenAction },
                set: { vm.controller.setFullScreenAction($0) }
            )) {
                ForEach(FullScreenAction.allCases, id: \.self) { action in
                    Text(action.displayName).tag(action)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            if !vm.state.hasAccessibilityPermission && vm.state.fullScreenAction != .ignore {
                Text("Accessibility permission needed to detect full-screen windows (ignored gracefully until granted).")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.orange)
            }

            Divider()

            HStack {
                Toggle(isOn: Binding(
                    get: { vm.state.isLowBatteryFloorEnabled },
                    set: { vm.controller.setLowBatteryFloorEnabled($0) }
                )) {
                    Text("Low-Battery Floor")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                Spacer()
                Text("≤ \(vm.state.lowBatteryFloorPercent)%")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if vm.state.isLowBatteryFloorEnabled {
                HStack(spacing: 4) {
                    ForEach(batteryFloorPresets, id: \.self) { pct in
                        chipButton(
                            title: "\(pct)%",
                            isSelected: vm.state.lowBatteryFloorPercent == pct
                        ) {
                            vm.controller.setLowBatteryFloorPercent(pct)
                        }
                    }
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var alertsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(isOn: Binding(
                    get: { vm.state.isHUDAlertEnabled },
                    set: { enabled in
                        vm.controller.setHUDAlertEnabled(enabled)
                        vm.onHUDAlertToggled?(enabled)
                    }
                )) {
                    Text("Floating Mode Alert")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)

                Spacer()

                Toggle(isOn: Binding(
                    get: { vm.state.isNotificationsEnabled },
                    set: { enabled in
                        vm.controller.setNotificationsEnabled(enabled)
                        vm.onNotificationsToggled?(enabled)
                    }
                )) {
                    Text("System Banner")
                        .font(.system(size: 10))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
            }

            if vm.state.isHUDAlertEnabled {
                HStack(spacing: 3) {
                    Text("Auto-hide")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .leading)
                    ForEach(alertDurationPresets, id: \.seconds) { preset in
                        chipButton(
                            title: preset.label,
                            isSelected: Int(vm.state.hudAlertDurationSeconds.rounded()) == Int(preset.seconds)
                        ) {
                            vm.controller.setHUDAlertDuration(seconds: preset.seconds)
                        }
                    }
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Footer

    private var footerSection: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                manualModeButton(mode: .normal, icon: "bolt.fill", title: "Normal")
                manualModeButton(mode: .lowPower, icon: "leaf.fill", title: "Low Power")
            }

            HStack {
                Toggle(isOn: Binding(
                    get: { vm.startAtLogin },
                    set: { vm.toggleStartAtLogin($0) }
                )) {
                    Text("Start at Login")
                        .font(.system(size: 10.5))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)

                Spacer()

                Menu {
                    Text("Power Control Auth: \(vm.state.isAuthorizedForPowerControl ? "Authorized" : "Not Authorized")")
                    Button("Authorize Power Control (One-Time)…") {
                        vm.onRequestAuthorizePower?()
                    }
                    .disabled(vm.state.isAuthorizedForPowerControl)
                    Button("Revoke Power Control Authorization…") {
                        vm.onRequestRevokePower?()
                    }
                    .disabled(!vm.state.isAuthorizedForPowerControl)
                    Divider()
                    Text("Accessibility (Full-Screen): \(vm.state.hasAccessibilityPermission ? "Granted" : "Not Granted")")
                    Button("Open Accessibility Settings…") {
                        vm.onRequestOpenAccessibilitySettings?()
                    }
                    Divider()
                    Button("Refresh Status") {
                        vm.controller.refreshSystemState()
                    }
                    Button("Open Diagnostic Log…") {
                        vm.onRequestOpenDiagnosticLog?()
                    }
                } label: {
                    Label("Diagnostics", systemImage: "wrench.and.screwdriver")
                        .font(.system(size: 10.5))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button("Quit") {
                    vm.onRequestQuit?()
                }
                .font(.system(size: 10.5, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            }
        }
    }

    // MARK: - Helpers

    private var statusSymbolName: String {
        if !vm.state.isEnabled { return "bolt.slash.fill" }
        if !vm.state.isAuthorizedForPowerControl { return "exclamationmark.triangle.fill" }
        if vm.state.powerSource == .acPower { return "powerplug.fill" }
        if vm.snoozeRemainingSeconds > 0 { return "moon.zzz.fill" }
        return vm.state.batteryPowerMode == .lowPower ? "leaf.fill" : "bolt.fill"
    }

    private var statusTint: Color {
        if !vm.state.isEnabled { return .secondary }
        if !vm.state.isAuthorizedForPowerControl { return .orange }
        if vm.state.powerSource == .acPower { return .orange }
        if vm.snoozeRemainingSeconds > 0 { return .orange }
        return vm.state.batteryPowerMode == .lowPower ? .green : .accentColor
    }

    private func statusPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9))
            Text(text)
                .font(.system(size: 9.5, weight: .medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.12), in: Capsule())
    }

    private func savingsMetric(value: String, label: String) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func chipButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3.5)
                .background(
                    isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func gridPresetButton(label: String, value: Double) -> some View {
        let isSelected = Int(vm.state.dailySavings.gridEmissionFactorGramsPerKWh.rounded()) == Int(value)
        return chipButton(title: label, isSelected: isSelected) {
            vm.controller.setGridEmissionFactor(value)
        }
    }

    private func manualModeButton(mode: PowerMode, icon: String, title: String) -> some View {
        let isActive = vm.state.batteryPowerMode == mode
        let tint: Color = mode == .lowPower ? .green : .accentColor
        return Button {
            vm.controller.setManualPowerMode(mode)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                Text(title)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5.5)
            .background(
                isActive ? tint.opacity(0.18) : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isActive ? tint.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .foregroundStyle(isActive ? tint : Color.primary)
        }
        .buttonStyle(.plain)
        .disabled(!vm.state.isAuthorizedForPowerControl)
        .opacity(vm.state.isAuthorizedForPowerControl ? 1.0 : 0.45)
    }
}
