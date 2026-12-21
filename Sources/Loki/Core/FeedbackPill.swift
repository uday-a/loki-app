import AppKit
import SwiftUI

/// The confirmation for a hidden gesture (design system §5): "Keep Awake on
/// · 1 hr", bottom centre where the voice pill sits, gone after 1.2 s.
/// Non-activating and click-through, so it never takes focus or a click.
@MainActor
final class FeedbackPill {
    static let shared = FeedbackPill()

    private var panel: NSPanel?
    private let model = FeedbackPillModel()
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    func show(_ text: String, symbol: String, tint: Color) {
        generation += 1
        let token = generation
        model.text = text
        model.symbol = symbol
        model.tint = tint
        let panel = makePanelIfNeeded()
        panel.appearance = MainWindowModel.shared.appearance.nsAppearance
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let size = (panel.contentView as? MeasuredHostingView)?.measuredSize() ?? CGSize(width: 220, height: 40)
        let visible = screen.visibleFrame
        let targetFrame = NSRect(x: visible.midX - size.width / 2, y: visible.minY + 40, width: size.width, height: size.height)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.setFrame(reduceMotion ? targetFrame : targetFrame.offsetBy(dx: 0, dy: -4), display: true)
            panel.orderFrontRegardless()
        } else {
            panel.setFrame(targetFrame, display: true)
        }
        panel.contentView?.needsLayout = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = UI.Motion.enter
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            if !reduceMotion {
                panel.animator().setFrame(targetFrame, display: true)
            }
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, let panel = self.panel else { return }
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if rm {
                panel.orderOut(nil)
                panel.contentView = nil
                if self.panel === panel { self.panel = nil }
                return
            }
            let exitFrame = panel.frame.offsetBy(dx: 0, dy: -4)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = UI.Motion.exit
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0
                panel.animator().setFrame(exitFrame, display: true)
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == token else { return }
                    panel.orderOut(nil)
                    panel.contentView = nil
                    if self.panel === panel { self.panel = nil }
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func makePanelIfNeeded() -> NSPanel {
        if let panel { return panel }
        let panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 40),
                                 styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = FirstMouseHostingView(rootView: FeedbackPillView(model: model))
        self.panel = panel
        return panel
    }
}

@Observable
@MainActor
final class FeedbackPillModel {
    var text = ""
    var symbol = "checkmark"
    var tint = UI.textSecondary
}

private struct FeedbackPillView: View {
    let model: FeedbackPillModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(model.tint)
            Text(model.text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(UI.textPrimary)
                .monospacedDigit()
        }
        .padding(.horizontal, UI.spaceLG)
        .frame(height: 40)
        .fixedSize()
        .tileSurface(cornerRadius: UI.objectPanelRadius)
        .clipShape(RoundedRectangle(cornerRadius: UI.objectPanelRadius, style: .continuous))
        .preferredColorScheme(MainWindowModel.shared.appearance.colorScheme)
        .accessibilityHidden(true)                       // announced instead
    }
}
