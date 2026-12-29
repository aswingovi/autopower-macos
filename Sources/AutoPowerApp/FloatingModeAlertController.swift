import AppKit
import AutoPowerCore
import SwiftUI

private final class NonActivatingAlertPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct FloatingModeAlertView: View {
    let alertID: UUID
    let content: ModeAlertContent
    let durationSeconds: TimeInterval
    let onClose: () -> Void

    @State private var appeared = false
    @State private var progress: CGFloat = 1.0

    private var primaryColor: Color {
        content.mode == .lowPower
            ? Color(red: 0.06, green: 0.78, blue: 0.56) // Emerald
            : Color(red: 0.08, green: 0.58, blue: 1.0)  // Electric Blue
    }

    private var secondaryColor: Color {
        content.mode == .lowPower
            ? Color(red: 0.08, green: 0.72, blue: 0.68) // Teal
            : Color(red: 0.20, green: 0.85, blue: 0.98) // Cyan
    }

    private var symbolName: String {
        content.mode == .lowPower ? "leaf.fill" : "bolt.fill"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [primaryColor.opacity(0.28), secondaryColor.opacity(0.14)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: symbolName)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [primaryColor, secondaryColor],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
                .frame(width: 32, height: 32)
                .shadow(color: primaryColor.opacity(0.35), radius: 6, x: 0, y: 0)

                VStack(alignment: .leading, spacing: 2) {
                    Text(content.headline)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(content.reason)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Dismiss alert")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            // Thin shrinking auto-dismiss progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [primaryColor, secondaryColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(0, geo.size.width * progress))
                }
            }
            .frame(height: 2.5)
        }
        .frame(width: 332)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [primaryColor.opacity(0.14), Color.clear, secondaryColor.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [primaryColor.opacity(0.55), secondaryColor.opacity(0.25)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: primaryColor.opacity(0.22), radius: 12, x: 0, y: 4)
        .padding(8)
        .offset(y: appeared ? 0 : -14)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                appeared = true
            }
            restartProgressAnimation()
        }
        .onChange(of: alertID) { _ in
            restartProgressAnimation()
        }
    }

    private func restartProgressAnimation() {
        progress = 1.0
        DispatchQueue.main.async {
            withAnimation(.linear(duration: max(0.5, durationSeconds))) {
                progress = 0.0
            }
        }
    }
}

final class FloatingModeAlertController {
    private let coordinator = ModeAlertCoordinator()
    private var panel: NonActivatingAlertPanel?
    private var currentDurationSeconds: TimeInterval = UserDefaultsSettingsStore.defaultHUDAlertDurationSeconds

    init() {
        coordinator.onShowOrUpdate = { [weak self] content in
            DispatchQueue.main.async {
                self?.showOrUpdatePanel(with: content)
            }
        }
        coordinator.onDismiss = { [weak self] in
            DispatchQueue.main.async {
                self?.hidePanel()
            }
        }
    }

    func present(mode: PowerMode, reason: String, enabled: Bool, durationSeconds: TimeInterval) {
        currentDurationSeconds = min(
            UserDefaultsSettingsStore.maxHUDAlertDurationSeconds,
            max(UserDefaultsSettingsStore.minHUDAlertDurationSeconds, durationSeconds)
        )
        coordinator.present(mode: mode, reason: reason, enabled: enabled, durationSeconds: currentDurationSeconds)
    }

    func dismiss() {
        coordinator.dismiss()
    }

    private func showOrUpdatePanel(with content: ModeAlertContent) {
        let rootView = FloatingModeAlertView(
            alertID: UUID(),
            content: content,
            durationSeconds: currentDurationSeconds
        ) { [weak self] in
            self?.coordinator.dismiss()
        }

        if let panel, let hosting = panel.contentViewController as? NSHostingController<FloatingModeAlertView> {
            hosting.rootView = rootView
            hosting.view.layoutSubtreeIfNeeded()
            positionPanel(panel, size: hosting.view.fittingSize)
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
            return
        }

        let hosting = NSHostingController(rootView: rootView)
        hosting.view.layoutSubtreeIfNeeded()
        let size = hosting.view.fittingSize

        let newPanel = NonActivatingAlertPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.hidesOnDeactivate = false
        newPanel.isReleasedWhenClosed = false
        newPanel.contentViewController = hosting

        positionPanel(newPanel, size: size)
        newPanel.orderFrontRegardless()
        self.panel = newPanel
    }

    private func positionPanel(_ panel: NSPanel, size: NSSize) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let margin: CGFloat = 10
        let origin = NSPoint(
            x: visible.maxX - size.width - margin,
            y: visible.maxY - size.height - margin
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func hidePanel() {
        panel?.orderOut(nil)
    }
}
