import AutoPowerCore
import SwiftUI

struct AutoPowerPopoverView: View {
    @ObservedObject var vm: AutoPowerViewModel
    @State private var showEstimatorSettings = false

    private let idlePresets: [(label: String, seconds: TimeInterval)] = [
        ("1m", 60),
        ("2m", 120),
        ("5m", 300),
        ("10m", 600),
        ("15m", 900)
    ]

    private let sustainedPresets: [(label: String, seconds: TimeInterval)] = [
        ("30s", 30),
        ("1m", 60),
        ("2m", 120),
        ("5m", 300)
    ]

    private let cooldownPresets: [(label: String, seconds: TimeInterval)] = [
        ("15s", 15),
        ("30s", 30),
        ("60s", 60)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerSection
            setupBannersIfNeeded
            savingsCard
            triggerControlsCard
            footerSection
        }
        .padding(12)
        .frame(width: 312)
        .background(.regularMaterial)
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: statusSymbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(statusTint)
                    .frame(width: 24, height: 24)
                    .background(statusTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text("AutoPower")
                        .font(.system(size: 13, weight: .semibold))
                    Text(vm.state.effectiveStatusSummary)
                        .font(.system(size: 11))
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

            HStack(spacing: 6) {
                statusPill(
                    icon: vm.state.batteryPowerMode == .lowPower ? "leaf.fill" : "bolt.fill",
                    text: vm.state.batteryPowerMode.shortName,
                    tint: vm.state.batteryPowerMode == .lowPower ? .green : .accentColor
                )

                statusPill(
                    icon: vm.state.powerSource == .acPower ? "powerplug.fill" : "battery.75",
                    text: vm.state.powerSource == .acPower ? "AC Power" : "Battery",
                    tint: vm.state.powerSource == .acPower ? .orange : .secondary
                )

                Spacer()

                if let cpu = vm.state.latestCPUUsagePercent, vm.state.isCPUMonitoring {
                    Text("CPU \(Int(cpu.rounded()))%")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(vm.state.isInCPUCooldown ? .orange : .secondary)
                }

                Text("Idle \(DurationFormatter.formatCompact(vm.idleDuration))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if let error = vm.state.lastError, !error.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - Setup Banners

    @ViewBuilder
    private var setupBannersIfNeeded: some View {
        let needsInput = !vm.state.hasInputMonitoringPermission || (vm.state.isEnabled && !vm.state.isMonitoringInput)
        let needsAuth = !vm.state.isAuthorizedForPowerControl

        if needsInput || needsAuth {
            VStack(spacing: 6) {
                if needsInput {
                    Button {
                        vm.onRequestGrantInputPermission?()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "keyboard.badge.ellipsis")
                            Text("Grant Input Monitoring Permission…")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                if needsAuth {
                    Button {
                        vm.onRequestAuthorizePower?()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.shield")
                            Text("Authorize Power Control (One-Time)…")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Daily Savings Card

    private var savingsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("Today's Estimated Savings", systemImage: "leaf.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text(DurationFormatter.formatCompact(vm.liveSavings.autoLowPowerSeconds))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .help("Time spent in AutoPower-triggered Low Power Mode today")
            }

            HStack(spacing: 6) {
                savingsMetric(
                    value: String(format: "%.2f Wh", vm.liveSavings.estimatedWattHoursSaved),
                    label: "Energy"
                )
                savingsMetric(
                    value: String(format: "~%.1f%%", vm.liveSavings.estimatedBatteryPercentSaved),
                    label: "Battery Eq."
                )
                savingsMetric(
                    value: String(format: "~%.1f g", vm.liveSavings.estimatedCO2GramsSaved),
                    label: "CO₂ Saved"
                )
            }

            HStack {
                Text("Rough estimate (\(String(format: "%.1f", vm.liveSavings.assumedDeltaWatts))W Δ • \(Int(vm.liveSavings.gridEmissionFactorGramsPerKWh)) g/kWh)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(showEstimatorSettings ? "Done" : "Tune") {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showEstimatorSettings.toggle()
                    }
                }
                .font(.system(size: 10, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }

            if showEstimatorSettings {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Assumed LPM Savings")
                            .font(.system(size: 10.5))
                        Spacer()
                        Text(String(format: "%.1f W", vm.state.dailySavings.assumedDeltaWatts))
                            .font(.system(size: 10.5, design: .monospaced))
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

                    HStack {
                        Text("Grid CO₂ Factor")
                            .font(.system(size: 10.5))
                        Spacer()
                        Text("\(Int(vm.state.dailySavings.gridEmissionFactorGramsPerKWh)) g/kWh")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 4) {
                        gridPresetButton(label: "India 708", value: 708)
                        gridPresetButton(label: "Global 475", value: 475)
                        gridPresetButton(label: "US 386", value: 386)
                        gridPresetButton(label: "EU 251", value: 251)
                    }

                    HStack {
                        Text("Pack: \(String(format: "%.1f", vm.state.dailySavings.nominalPackWattHours)) Wh")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset Today") {
                            vm.controller.resetTodaySavings()
                        }
                        .font(.system(size: 10))
                        .buttonStyle(.plain)
                        .foregroundStyle(.red.opacity(0.85))
                    }
                }
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Trigger Controls Card

    private var triggerControlsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Keyboard Idle Threshold
            HStack {
                Text("Idle Threshold")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(DurationFormatter.formatCompact(vm.state.inactivityThresholdSeconds))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 4) {
                ForEach(idlePresets, id: \.seconds) { preset in
                    chipButton(
                        title: preset.label,
                        isSelected: Int(vm.state.inactivityThresholdSeconds.rounded()) == Int(preset.seconds)
                    ) {
                        vm.controller.setInactivityThreshold(seconds: preset.seconds)
                    }
                }
                chipButton(
                    title: "Custom",
                    isSelected: !idlePresets.contains { Int($0.seconds) == Int(vm.state.inactivityThresholdSeconds.rounded()) }
                ) {
                    vm.onRequestCustomThreshold?()
                }
            }

            Toggle(isOn: Binding(
                get: { vm.state.includeMouseActivity },
                set: { vm.controller.setIncludeMouseActivity($0) }
            )) {
                Text("Count mouse activity as active")
                    .font(.system(size: 11))
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)

            Divider()

            // Low-CPU Trigger
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Low-CPU Trigger")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Sampled every 8s on battery only")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { vm.state.isLowCPUTriggerEnabled },
                    set: { vm.controller.setLowCPUTriggerEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            if vm.state.isLowCPUTriggerEnabled {
                VStack(alignment: .leading, spacing: 7) {
                    // Policy Picker
                    Picker("Policy", selection: Binding(
                        get: { vm.state.triggerPolicy },
                        set: { vm.controller.setTriggerPolicy($0) }
                    )) {
                        ForEach(TriggerPolicy.allCases, id: \.self) { policy in
                            Text(policy.shortName).tag(policy)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)

                    // CPU Threshold Slider
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("CPU Threshold")
                                .font(.system(size: 10.5))
                            Spacer()
                            Text("≤ \(Int(vm.state.cpuThresholdPercent.rounded()))%")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { vm.state.cpuThresholdPercent },
                                set: { vm.controller.setCPUThreshold(percent: $0) }
                            ),
                            in: 5...40,
                            step: 1
                        )
                        .controlSize(.mini)
                    }

                    // Sustained Duration
                    HStack(spacing: 4) {
                        Text("Sustain")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .leading)
                        ForEach(sustainedPresets, id: \.seconds) { preset in
                            chipButton(
                                title: preset.label,
                                isSelected: Int(vm.state.cpuSustainedDurationSeconds.rounded()) == Int(preset.seconds)
                            ) {
                                vm.controller.setCPUSustainedDuration(seconds: preset.seconds)
                            }
                        }
                    }

                    // Spike Cooldown
                    HStack(spacing: 4) {
                        Text("Cooldown")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .leading)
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
                .padding(.top, 2)
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Footer

    private var footerSection: some View {
        VStack(spacing: 8) {
            // Manual Mode Override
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
                        .font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)

                Spacer()

                Menu {
                    Text("Input Monitoring: \(vm.state.hasInputMonitoringPermission ? "Granted" : "Not Granted")")
                    Button("Open Input Monitoring Settings…") {
                        vm.onRequestOpenInputSettings?()
                    }
                    Divider()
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
                    Button("Refresh Status") {
                        vm.controller.refreshSystemState()
                    }
                    Button("Open Diagnostic Log…") {
                        vm.onRequestOpenDiagnosticLog?()
                    }
                } label: {
                    Label("Diagnostics", systemImage: "wrench.and.screwdriver")
                        .font(.system(size: 11))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button("Quit") {
                    vm.onRequestQuit?()
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            }
        }
    }

    // MARK: - Helper Components

    private var statusSymbolName: String {
        if !vm.state.isEnabled { return "bolt.slash.fill" }
        if !vm.state.hasInputMonitoringPermission || !vm.state.isAuthorizedForPowerControl { return "exclamationmark.triangle.fill" }
        if vm.state.powerSource == .acPower { return "powerplug.fill" }
        return vm.state.batteryPowerMode == .lowPower ? "leaf.fill" : "bolt.fill"
    }

    private var statusTint: Color {
        if !vm.state.isEnabled { return .secondary }
        if !vm.state.hasInputMonitoringPermission || !vm.state.isAuthorizedForPowerControl { return .orange }
        if vm.state.powerSource == .acPower { return .orange }
        return vm.state.batteryPowerMode == .lowPower ? .green : .accentColor
    }

    private func statusPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9.5))
            Text(text)
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(tint.opacity(0.12), in: Capsule())
    }

    private func savingsMetric(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func chipButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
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
                    .font(.system(size: 10.5))
                Text(title)
                    .font(.system(size: 11, weight: isActive ? .semibold : .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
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
