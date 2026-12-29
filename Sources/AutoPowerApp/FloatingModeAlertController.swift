import AppKit
import AutoPowerCore
import SwiftUI

private final class NonActivatingAlertPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct FloatingModeAlertView: View {
    let content: ModeAlertContent
    let onClose: () -> Void

    private var tint: Color {
        content.mode == .lowPower ? .green : .accentColor
    }

    private var symbolName: String {
        content.mode == .lowPower ? "leaf.fill" : "bolt.fill"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbolName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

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
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Dismiss alert")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
    }
}

final class FloatingModeAlertController {
    private let coordinator = ModeAlertCoordinator()
    private var panel: NonActivatingAlertPanel?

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
        coordinator.present(mode: mode, reason: reason, enabled: enabled, durationSeconds: durationSeconds)
    }

    func dismiss() {
        coordinator.dismiss()
    }

    private func showOrUpdatePanel(with content: ModeAlertContent) {
        let rootView = FloatingModeAlertView(content: content) { [weak self] in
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
        newPanel.hasShadow = true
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
        let margin: CGFloat = 14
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
