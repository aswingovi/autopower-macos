import AutoPowerCore
import SwiftUI

private enum PopoverTab: String, CaseIterable {
    case overview = "Overview"
    case rules = "Rules & Alerts"
}

// MARK: - Theme Palette

private enum AutoPowerPalette {
    static let electricBlue = Color(red: 0.08, green: 0.56, blue: 1.0)
    static let electricCyan = Color(red: 0.18, green: 0.86, blue: 0.98)
    static let emerald = Color(red: 0.07, green: 0.78, blue: 0.55)
    static let teal = Color(red: 0.08, green: 0.72, blue: 0.70)
    static let amber = Color(red: 0.98, green: 0.65, blue: 0.12)
    static let warmOrange = Color(red: 0.98, green: 0.48, blue: 0.18)
}

// MARK: - Live CPU Gauge Ring & Sparkline

private struct CPUGaugeRing: View {
    let usagePercent: Double
    let enterThreshold: Double
    let wakeThreshold: Double

    private var ringColors: [Color] {
        if usagePercent <= enterThreshold {
            return [AutoPowerPalette.emerald, AutoPowerPalette.teal]
        } else if usagePercent >= wakeThreshold {
            return [AutoPowerPalette.amber, AutoPowerPalette.warmOrange]
        } else {
            return [AutoPowerPalette.electricBlue, AutoPowerPalette.electricCyan]
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.10), lineWidth: 5)
            Circle()
                .trim(from: 0, to: CGFloat(min(1.0, max(0.02, usagePercent / 100.0))))
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: ringColors + [ringColors[0]]),
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 5, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.spring(response: 0.45, dampingFraction: 0.82), value: usagePercent)

            VStack(spacing: -1) {
                Text("\(Int(usagePercent.rounded()))%")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("5s")
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 46, height: 46)
    }
}

private struct CPUSparklineView: View {
    let samples: [Double]
    let enterThreshold: Double
    let wakeThreshold: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pts: [Double] = samples.isEmpty ? [0, 0] : (samples.count == 1 ? [samples[0], samples[0]] : samples)
            let enterY = h * CGFloat(1.0 - min(1.0, max(0.0, enterThreshold / 100.0)))
            let wakeY = h * CGFloat(1.0 - min(1.0, max(0.0, wakeThreshold / 100.0)))
            let latest = pts.last ?? 0
            let lineColor = latest <= enterThreshold
                ? AutoPowerPalette.emerald
                : (latest >= wakeThreshold ? AutoPowerPalette.amber : AutoPowerPalette.electricCyan)

            ZStack {
                // Wake threshold reference line
                Path { p in
                    p.move(to: CGPoint(x: 0, y: wakeY))
                    p.addLine(to: CGPoint(x: w, y: wakeY))
                }
                .stroke(AutoPowerPalette.amber.opacity(0.42), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

                // Enter threshold reference line
                Path { p in
                    p.move(to: CGPoint(x: 0, y: enterY))
                    p.addLine(to: CGPoint(x: w, y: enterY))
                }
                .stroke(AutoPowerPalette.emerald.opacity(0.65), style: StrokeStyle(lineWidth: 1, dash: [4, 2]))

                // Gradient area under sparkline
                Path { p in
                    for (idx, val) in pts.enumerated() {
                        let x = pts.count > 1 ? w * CGFloat(idx) / CGFloat(pts.count - 1) : w
                        let y = h * CGFloat(1.0 - min(1.0, max(0.0, val / 100.0)))
                        if idx == 0 {
                            p.move(to: CGPoint(x: x, y: h))
                            p.addLine(to: CGPoint(x: x, y: y))
                        } else {
                            p.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                    p.addLine(to: CGPoint(x: w, y: h))
                    p.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [lineColor.opacity(0.32), lineColor.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Sparkline stroke
                Path { p in
                    for (idx, val) in pts.enumerated() {
                        let x = pts.count > 1 ? w * CGFloat(idx) / CGFloat(pts.count - 1) : w
                        let y = h * CGFloat(1.0 - min(1.0, max(0.0, val / 100.0)))
                        if idx == 0 {
                            p.move(to: CGPoint(x: x, y: y))
                        } else {
                            p.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(lineColor, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

                // Live endpoint dot
                let lastY = h * CGFloat(1.0 - min(1.0, max(0.0, latest / 100.0)))
                Circle()
                    .fill(lineColor)
                    .frame(width: 5, height: 5)
                    .shadow(color: lineColor.opacity(0.75), radius: 3)
                    .position(x: max(2.5, w - 2.5), y: min(max(2.5, lastY), h - 2.5))
            }
        }
        .frame(height: 44)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

// MARK: - Main Popover View

struct AutoPowerPopoverView: View {
    @ObservedObject var vm: AutoPowerViewModel
    @State private var selectedTab: PopoverTab = .overview
    @State private var showEstimatorSettings = false
    @State private var pulseActive = false

    private let cpuPresets: [Double] = [15, 25, 40, 60, 75, 85]

    private let sustainedPresets: [(label: String, seconds: TimeInterval)] = [
        ("10s", 10), ("15s", 15), ("30s", 30), ("1m", 60), ("2m", 120), ("5m", 300)
    ]

    private let cooldownPresets: [(label: String, seconds: TimeInterval)] = [
        ("5s", 5), ("10s", 10), ("15s", 15), ("30s", 30), ("60s", 60)
    ]

    private let snoozePresets: [(label: String, seconds: TimeInterval)] = [
        ("15m", 900), ("30m", 1800), ("1h", 3600)
    ]

    private let alertDurationPresets: [(label: String, seconds: TimeInterval)] = [
        ("10s", 10), ("30s", 30), ("1m", 60), ("5m", 300), ("10m", 600)
    ]

    private let batteryFloorPresets: [Int] = [10, 15, 20, 25, 30]

    private var themeGradient: [Color] {
        if !vm.state.isEnabled {
            return [.gray, .secondary]
        }
        if !vm.state.isAuthorizedForPowerControl || vm.snoozeRemainingSeconds > 0 || vm.state.powerSource == .acPower {
            return [AutoPowerPalette.amber, AutoPowerPalette.warmOrange]
        }
        if vm.state.batteryPowerMode == .lowPower {
            return [AutoPowerPalette.emerald, AutoPowerPalette.teal]
        }
        return [AutoPowerPalette.electricBlue, AutoPowerPalette.electricCyan]
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Subtle mode-reactive ambient glow
            RadialGradient(
                colors: [themeGradient[0].opacity(0.20), themeGradient[1].opacity(0.06), Color.clear],
                center: .topLeading,
                startRadius: 10,
                endRadius: 230
            )
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.45), value: vm.state.batteryPowerMode)
            .animation(.easeInOut(duration: 0.45), value: vm.snoozeRemainingSeconds > 0)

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
        }
        .frame(width: 326)
        .fixedSize(horizontal: false, vertical: true)
        .background(.ultraThinMaterial)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                pulseActive = true
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                ZStack {
                    if vm.state.isEnabled && vm.state.batteryPowerMode == .lowPower && vm.state.powerSource == .battery {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AutoPowerPalette.emerald.opacity(pulseActive ? 0.34 : 0.14))
                            .scaleEffect(pulseActive ? 1.12 : 1.0)
                    }
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [themeGradient[0].opacity(0.28), themeGradient[1].opacity(0.14)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: statusSymbolName)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: themeGradient,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .scaleEffect(vm.state.batteryPowerMode == .lowPower ? 1.05 : 1.0)
                        .animation(.spring(response: 0.35, dampingFraction: 0.65), value: vm.state.batteryPowerMode)
                }
                .frame(width: 28, height: 28)
                .shadow(color: themeGradient[0].opacity(0.35), radius: 5)

                VStack(alignment: .leading, spacing: 0.5) {
                    HStack(spacing: 4) {
                        Text("AutoPower")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        Text("by Stillform Tools")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                    Text(vm.state.effectiveStatusSummary)
                        .font(.system(size: 10.5, weight: .medium))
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
                glowPill(
                    icon: vm.state.batteryPowerMode == .lowPower ? "leaf.fill" : "bolt.fill",
                    text: vm.state.batteryPowerMode.shortName,
                    colors: vm.state.batteryPowerMode == .lowPower
                        ? [AutoPowerPalette.emerald, AutoPowerPalette.teal]
                        : [AutoPowerPalette.electricBlue, AutoPowerPalette.electricCyan]
                )

                let battText: String = {
                    if vm.state.powerSource == .acPower { return "AC" }
                    if let pct = vm.state.batteryPercent { return "Batt \(pct)%" }
                    return "Battery"
                }()
                glowPill(
                    icon: vm.state.powerSource == .acPower ? "powerplug.fill" : "battery.75",
                    text: battText,
                    colors: vm.state.powerSource == .acPower
                        ? [AutoPowerPalette.amber, AutoPowerPalette.warmOrange]
                        : [.secondary, .secondary]
                )

                Spacer()

                if vm.snoozeRemainingSeconds > 0 {
                    Button {
                        vm.controller.cancelSnooze()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "moon.zzz.fill")
                                .font(.system(size: 8.5))
                            Text(DurationFormatter.formatCompact(vm.snoozeRemainingSeconds))
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        }
                        .foregroundStyle(AutoPowerPalette.amber)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AutoPowerPalette.amber.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Click to cancel snooze")
                } else if let cpu = vm.cpuUsageLast5Seconds ?? vm.state.latestCPUUsagePercent {
                    Text("CPU (5s) \(Int(cpu.rounded()))%")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(vm.state.isInCPUCooldown ? AutoPowerPalette.amber : .secondary)
                        .contentTransition(.numericText())
                }
            }

            HStack(spacing: 4) {
                Image(systemName: "sparkle")
                    .font(.system(size: 8.5))
                    .foregroundStyle(themeGradient[0].opacity(0.8))
                Text(vm.state.lastDecisionReason)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }

            if let error = vm.state.lastError, !error.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AutoPowerPalette.amber)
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
                    Image(systemName: "lock.shield.fill")
                    Text("Authorize Power Control (One-Time)…")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5))
                }
                .font(.system(size: 10.5, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(
                        colors: [AutoPowerPalette.amber.opacity(0.22), AutoPowerPalette.warmOrange.opacity(0.14)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(AutoPowerPalette.amber.opacity(0.4), lineWidth: 0.8)
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Overview Tab: Playful Savings Card

    private var savingsCard: some View {
        let phoneCharges = vm.liveSavings.lifetimeWattHoursSaved / 12.0
        let carMeters = vm.liveSavings.lifetimeCO2GramsSaved / 0.12
        let carText = carMeters >= 1000.0
            ? String(format: "%.1f km", carMeters / 1000.0)
            : "\(Int(carMeters.rounded())) m"
        let leafGoal: Double = vm.liveSavings.lifetimeCO2GramsSaved < 10.0 ? 10.0
            : (vm.liveSavings.lifetimeCO2GramsSaved < 100.0 ? 100.0 : 1000.0)
        let leafProgress = min(1.0, max(0.04, vm.liveSavings.lifetimeCO2GramsSaved / leafGoal))

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                HStack(spacing: 4) {
                    Image(systemName: "leaf.circle.fill")
                        .foregroundStyle(
                            LinearGradient(
                                colors: [AutoPowerPalette.emerald, AutoPowerPalette.teal],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Text("Today's Estimated Savings")
                        .font(.system(size: 11, weight: .semibold))
                }
                Spacer()
                Text(DurationFormatter.formatCompact(vm.liveSavings.autoLowPowerSeconds))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(AutoPowerPalette.emerald)
            }

            HStack(spacing: 5) {
                savingsMetric(
                    value: String(format: "%.2f Wh", vm.liveSavings.estimatedWattHoursSaved),
                    label: "Energy",
                    tint: AutoPowerPalette.electricCyan
                )
                savingsMetric(
                    value: String(format: "~%.1f%%", vm.liveSavings.estimatedBatteryPercentSaved),
                    label: "Battery Eq.",
                    tint: AutoPowerPalette.emerald
                )
                savingsMetric(
                    value: String(format: "~%.1f g", vm.liveSavings.estimatedCO2GramsSaved),
                    label: "CO₂ Saved",
                    tint: AutoPowerPalette.teal
                )
            }

            // Lifetime playful micro-badges + leaf meter
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text("Lifetime:")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.2f Wh • %@", vm.liveSavings.lifetimeWattHoursSaved, vm.liveSavings.formattedLifetimeCO2))
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .contentTransition(.numericText())
                    Spacer()
                }

                HStack(spacing: 5) {
                    microBadge(icon: "battery.100.bolt", text: String(format: "%.1f phones", phoneCharges), tint: AutoPowerPalette.electricCyan)
                    microBadge(icon: "car.fill", text: carText, tint: AutoPowerPalette.teal)

                    Spacer(minLength: 2)

                    // Tiny CO2 leaf meter
                    HStack(spacing: 3) {
                        Image(systemName: "leaf.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(AutoPowerPalette.emerald)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.10))
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [AutoPowerPalette.emerald, AutoPowerPalette.teal],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: max(3, geo.size.width * CGFloat(leafProgress)))
                                    .animation(.spring(response: 0.4, dampingFraction: 0.8), value: leafProgress)
                            }
                        }
                        .frame(width: 40, height: 5)
                    }
                    .help("Fun CO₂ milestone meter toward \(Int(leafGoal))g")
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(AutoPowerPalette.emerald.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            HStack {
                Text("Fun rough est. (\(String(format: "%.1f", vm.liveSavings.assumedDeltaWatts))W Δ • \(Int(vm.liveSavings.gridEmissionFactorGramsPerKWh)) g/kWh)")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(showEstimatorSettings ? "Done" : "Tune") {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showEstimatorSettings.toggle()
                    }
                }
                .font(.system(size: 9.5, weight: .semibold))
                .buttonStyle(.plain)
                .foregroundStyle(AutoPowerPalette.electricCyan)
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
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [AutoPowerPalette.emerald.opacity(0.45), AutoPowerPalette.teal.opacity(0.18)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
        )
    }

    // MARK: - Overview Tab: Live CPU Gauge + Sparkline + Controls

    private var cpuControlsCard: some View {
        let liveCPU = vm.cpuUsageLast5Seconds ?? vm.state.latestCPUUsagePercent ?? 0

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                CPUGaugeRing(
                    usagePercent: liveCPU,
                    enterThreshold: vm.state.cpuThresholdPercent,
                    wakeThreshold: vm.state.cpuWakeThresholdPercent
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Live CPU (5s)")
                            .font(.system(size: 10, weight: .semibold))
                        Spacer()
                        Text("≤\(Int(vm.state.cpuThresholdPercent.rounded()))% / ≥\(Int(vm.state.cpuWakeThresholdPercent.rounded()))%")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    CPUSparklineView(
                        samples: vm.cpuHistory,
                        enterThreshold: vm.state.cpuThresholdPercent,
                        wakeThreshold: vm.state.cpuWakeThresholdPercent
                    )
                }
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
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private var snoozeRow: some View {
        HStack(spacing: 4) {
            HStack(spacing: 3) {
                Image(systemName: "moon.zzz")
                    .font(.system(size: 9.5))
                    .foregroundStyle(AutoPowerPalette.amber)
                Text("Snooze")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 54, alignment: .leading)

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
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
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
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AutoPowerPalette.electricCyan)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if vm.state.appRules.isEmpty {
                Text("No app overrides yet. Requires Normal wins if both Normal & Low Power apps are running.")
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
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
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
                    .font(.system(size: 9.5, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(AutoPowerPalette.amber)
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
                    .foregroundStyle(AutoPowerPalette.amber)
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
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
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
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    // MARK: - Footer

    private var footerSection: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                manualModeButton(
                    mode: .normal,
                    icon: "bolt.fill",
                    title: "Normal",
                    colors: [AutoPowerPalette.electricBlue, AutoPowerPalette.electricCyan]
                )
                manualModeButton(
                    mode: .lowPower,
                    icon: "leaf.fill",
                    title: "Low Power",
                    colors: [AutoPowerPalette.emerald, AutoPowerPalette.teal]
                )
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

    private func glowPill(icon: String, text: String, colors: [Color]) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
            Text(text)
                .font(.system(size: 9.5, weight: .semibold))
        }
        .foregroundStyle(colors[0])
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(
            LinearGradient(
                colors: [colors[0].opacity(0.18), colors[1].opacity(0.10)],
                startPoint: .leading,
                endPoint: .trailing
            ),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(colors[0].opacity(0.32), lineWidth: 0.6)
        )
    }

    private func savingsMetric(value: String, label: String, tint: Color) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(tint.opacity(0.9))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func microBadge(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 8.5))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }

    private func chipButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3.5)
                .background(
                    isSelected
                        ? AnyShapeStyle(LinearGradient(
                            colors: [themeGradient[0].opacity(0.28), themeGradient[1].opacity(0.16)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        : AnyShapeStyle(Color.primary.opacity(0.05)),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .foregroundStyle(isSelected ? themeGradient[0] : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func gridPresetButton(label: String, value: Double) -> some View {
        let isSelected = Int(vm.state.dailySavings.gridEmissionFactorGramsPerKWh.rounded()) == Int(value)
        return chipButton(title: label, isSelected: isSelected) {
            vm.controller.setGridEmissionFactor(value)
        }
    }

    private func manualModeButton(mode: PowerMode, icon: String, title: String, colors: [Color]) -> some View {
        let isActive = vm.state.batteryPowerMode == mode
        return Button {
            vm.controller.setManualPowerMode(mode)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: isActive ? .bold : .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                isActive
                    ? AnyShapeStyle(LinearGradient(
                        colors: [colors[0].opacity(0.25), colors[1].opacity(0.14)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    : AnyShapeStyle(Color.primary.opacity(0.06)),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isActive ? colors[0].opacity(0.55) : Color.clear, lineWidth: 1)
            )
            .foregroundStyle(isActive ? colors[0] : Color.primary)
            .shadow(color: isActive ? colors[0].opacity(0.22) : .clear, radius: 5)
        }
        .buttonStyle(.plain)
        .disabled(!vm.state.isAuthorizedForPowerControl)
        .opacity(vm.state.isAuthorizedForPowerControl ? 1.0 : 0.45)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isActive)
    }
}
