import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
@testable import Loki

@Observable
@MainActor
private final class HostingProbeModel {
    var tick = 0
}

private struct HostingProbeView: View {
    let model: HostingProbeModel

    var body: some View {
        Text("Tick \(model.tick)")
            .frame(width: 240, height: 64)
    }
}

// FloatingPanelController is @MainActor, so its static helpers are main-actor isolated.
// Swift Testing (not XCTest) is used because this project builds with the
// Command Line Tools toolchain, which ships Testing.framework but no XCTest.
@MainActor
@Suite(.serialized)
struct FloatingPanelControllerTests {

    private let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let panelSize = CGSize(width: 420, height: 260)

    /// Every key the popup handles must be claimed here so the event tap
    /// swallows it — in caret mode the host window below still has focus,
    /// and a leaked Escape closes its sheet/Find bar while a leaked Return
    /// (plain or ⌘) sends its message. Return is therefore always claimed
    /// (it applies); typing and plain Tab pass through. Typing ↩ in the
    /// card's own Original field is let through by the tap itself.
    @Test func popupAction_claimsOnlyPopupShortcuts() {
        #expect(FloatingPanelController.popupAction(keyCode: 53, command: false, option: false, control: false) == .dismiss)
        #expect(FloatingPanelController.popupAction(keyCode: 36, command: true, option: false, control: false) == .apply)
        #expect(FloatingPanelController.popupAction(keyCode: 36, command: false, option: true, control: false) == .apply)
        #expect(FloatingPanelController.popupAction(keyCode: 76, command: true, option: false, control: false) == .apply)
        #expect(FloatingPanelController.popupAction(keyCode: 48, command: false, option: true, control: false) == .cycleTone)
        #expect(FloatingPanelController.popupAction(keyCode: 48, command: false, option: false, control: true) == .cycleTone)

        #expect(FloatingPanelController.popupAction(keyCode: 36, command: false, option: false, control: false) == .apply)
        #expect(FloatingPanelController.popupAction(keyCode: 76, command: false, option: false, control: false) == .apply)
        #expect(FloatingPanelController.popupAction(keyCode: 48, command: false, option: false, control: false) == nil)
        #expect(FloatingPanelController.popupAction(keyCode: 48, command: true, option: false, control: false) == nil)
        #expect(FloatingPanelController.popupAction(keyCode: 0, command: true, option: true, control: true) == nil)
    }

    /// The panel anchors to the caret: left-aligned with it and sitting just below,
    /// so it reads as attached to the text being rewritten without covering it.
    @Test func panelOrigin_normalCaret_placesPanelBelowLeftAligned() {
        let caret = CGRect(x: 200, y: 500, width: 2, height: 18)

        let origin = FloatingPanelController.panelOrigin(
            caretRect: caret, panelSize: panelSize, visibleFrame: visibleFrame
        )

        #expect(origin == CGPoint(x: 200, y: 232))
        #expect(origin.x == caret.origin.x)
        #expect(origin.y + panelSize.height == caret.origin.y - 8)
    }

    /// When the caret is near the bottom of the screen there is no room below it;
    /// the panel must flip above the caret instead of sliding off-screen.
    @Test func panelOrigin_caretNearBottom_flipsPanelAboveCaret() {
        let caret = CGRect(x: 200, y: 100, width: 2, height: 18)

        let origin = FloatingPanelController.panelOrigin(
            caretRect: caret, panelSize: panelSize, visibleFrame: visibleFrame
        )

        #expect(origin == CGPoint(x: 200, y: 126))
        #expect(origin.y >= caret.maxY)
    }

    /// A caret near the right edge would push most of the panel off-screen; the
    /// origin must clamp so the whole panel stays inside the visible frame.
    @Test func panelOrigin_caretNearRightEdge_clampsInsideVisibleFrame() {
        let caret = CGRect(x: 1400, y: 500, width: 2, height: 18)

        let origin = FloatingPanelController.panelOrigin(
            caretRect: caret, panelSize: panelSize, visibleFrame: visibleFrame
        )

        #expect(origin == CGPoint(x: 1004, y: 232))
        #expect(origin.x + panelSize.width <= visibleFrame.maxX - 16)
    }

    /// ISSUE-009: panels must refuse key-window status unless a caller
    /// explicitly opts in. A key-capable nonactivating panel grabs keyboard
    /// focus from the host editor on click without activating the app, so
    /// typed characters vanish. The interactive empty mode is the only
    /// presentation allowed to set allowsKeyWindow.
    @Test func keyablePanel_deniesKeyByDefault_allowsKeyOnlyWhenOptedIn() {
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 44, height: 44),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )

        #expect(panel.canBecomeKey == false)
        #expect(panel.canBecomeMain == false)

        panel.allowsKeyWindow = true
        #expect(panel.canBecomeKey == true)
        #expect(panel.canBecomeMain == false)

        panel.allowsKeyWindow = false
        #expect(panel.canBecomeKey == false)
    }

    /// Displays arranged to the left of or below the primary monitor have
    /// negative AppKit coordinates; `hasValidCaretOrigin` must accept them while
    /// still rejecting uninitialized `(0, 0)` bounds.
    @Test func hasValidCaretOrigin_acceptsNegativeMultiDisplayCoordinates() {
        #expect(FloatingPanelController.hasValidCaretOrigin(CGRect(x: -820, y: 400, width: 2, height: 18)))
        #expect(FloatingPanelController.hasValidCaretOrigin(CGRect(x: 300, y: -500, width: 2, height: 18)))
        #expect(FloatingPanelController.hasValidCaretOrigin(CGRect(x: 200, y: 500, width: 2, height: 18)))
        #expect(!FloatingPanelController.hasValidCaretOrigin(.zero))
        #expect(!FloatingPanelController.hasValidCaretOrigin(CGRect(x: 0, y: 0, width: 2, height: 18)))
    }

    @Test func firstMouseHostingView_disablesLiveSizingAndIgnoresHiddenWindowLayout() async {
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        app.setActivationPolicy(.prohibited)

        let model = HostingProbeModel()
        let hosting = FirstMouseHostingView(rootView: HostingProbeView(model: model))
        #expect(hosting.sizingOptions == [])

        let measured = hosting.measuredSize()
        #expect(measured.width >= 240)
        #expect(measured.height >= 64)
        #expect(hosting.sizingOptions == [])

        let panel = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: measured),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
            app.setActivationPolicy(previousPolicy)
        }
        panel.contentView = hosting
        panel.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()

        panel.orderOut(nil)
        #expect(!panel.isVisible)
        for i in 1...10 {
            model.tick = i
            hosting.needsLayout = true
            #expect(!hosting.needsLayout)
        }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!hosting.needsLayout)
    }

    @Test func overlayControllers_lazyCreateAndReleasePanelsOnHide() async {
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        app.setActivationPolicy(.prohibited)

        let floating = FloatingPanelController.shared
        let clipboard = ClipboardPopupController.shared
        let prompts = PromptsPopupController.shared
        let hud = WindowSnapHUDController.shared

        let wasClipboardEnabled = ClipboardService.shared.isEnabled
        let wasPromptsEnabled = PromptStore.shared.isEnabled
        let wasWindowsEnabled = WindowSnapService.shared.isEnabled
        defer {
            floating.hide()
            clipboard.hide()
            prompts.hide()
            hud.hide()
            ClipboardService.shared.isEnabled = wasClipboardEnabled
            PromptStore.shared.isEnabled = wasPromptsEnabled
            WindowSnapService.shared.isEnabled = wasWindowsEnabled
            app.setActivationPolicy(previousPolicy)
        }

        // AppKit lets go of a closed panel a little later, on the main thread.
        // Polls instead of one fixed 250 ms sleep: with other suites holding the
        // main actor that was sometimes too short (failed about 1 full run in 10).
        func settle(_ released: () -> Bool) async {
            var polls = 0
            while !released() && polls < 300 {
                try? await Task.sleep(for: .milliseconds(10))
                polls += 1
            }
        }

        func reflectedPanel(of controller: Any) -> NSPanel? {
            Mirror(reflecting: controller).children.first { $0.label == "panel" }?.value as? NSPanel
        }

        // FloatingPanelController must not eagerly allocate a panel while hidden.
        floating.hide()
        #expect(floating.panel == nil)
        weak var weakFloatingPanel: NSPanel?
        autoreleasepool {
            floating.show(for: nil)
            let floatingPanel = floating.panel
            weakFloatingPanel = floatingPanel
            #expect(floatingPanel != nil)
            floating.hide()
        }
        #expect(floating.panel == nil)
        await settle { weakFloatingPanel == nil }
        #expect(weakFloatingPanel == nil)

        // ClipboardPopupController releases its panel graph on hide.
        ClipboardService.shared.isEnabled = true
        weak var weakClipboardPanel: NSPanel?
        autoreleasepool {
            clipboard.show()
            let clipboardPanel = reflectedPanel(of: clipboard)
            weakClipboardPanel = clipboardPanel
            #expect(clipboardPanel != nil)
            clipboard.hide()
        }
        #expect(reflectedPanel(of: clipboard) == nil)
        await settle { weakClipboardPanel == nil }
        #expect(weakClipboardPanel == nil)

        // PromptsPopupController releases its panel graph on hide.
        PromptStore.shared.isEnabled = true
        weak var weakPromptsPanel: NSPanel?
        autoreleasepool {
            prompts.show()
            let promptsPanel = reflectedPanel(of: prompts)
            weakPromptsPanel = promptsPanel
            #expect(promptsPanel != nil)
            prompts.hide()
        }
        #expect(reflectedPanel(of: prompts) == nil)
        await settle { weakPromptsPanel == nil }
        #expect(weakPromptsPanel == nil)

        // WindowSnapHUDController releases its panel graph on hide.
        WindowSnapService.shared.isEnabled = true
        weak var weakHudPanel: NSPanel?
        autoreleasepool {
            hud.show()
            let hudPanel = reflectedPanel(of: hud)
            weakHudPanel = hudPanel
            #expect(hudPanel != nil)
            hud.hide()
        }
        #expect(reflectedPanel(of: hud) == nil)
        await settle { weakHudPanel == nil }
        #expect(weakHudPanel == nil)
    }
}
