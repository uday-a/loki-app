import AppKit
import Testing
@testable import Loki

@MainActor
struct MenuBarCommandCenterLifecycleTests {
    private func wait(_ milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    /// Polls instead of a fixed sleep: under a loaded full-suite run the fade and
    /// release can take longer than 220–320 ms, which made this test flaky.
    private func waitUntil(timeoutMs: Int = 2000, _ condition: () -> Bool) async {
        var waited = 0
        while !condition() && waited < timeoutMs {
            await wait(20)
            waited += 20
        }
    }

    private func retainedPanel(_ controller: MenuBarCommandCenterController) -> NSPanel? {
        Mirror(reflecting: controller).children
            .first { $0.label == "panel" }?.value as? NSPanel
    }

    @Test func hideDisposesCommandCenterAndStaleExitCannotHideReopen() async {
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        defer {
            MenuBarCommandCenterController.shared.hide()
            app.setActivationPolicy(previousPolicy)
        }
        app.setActivationPolicy(.prohibited)
        let controller = MenuBarCommandCenterController.shared
        if controller.isPresented {
            controller.hide()
            await wait(300)
        }

        let baseline = Set(app.windows.map(\.windowNumber))
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        controller.show(relativeTo: nil)
        await waitUntil { retainedPanel(controller)?.isVisible == true }
        var firstPanel = retainedPanel(controller)
        weak let weakFirstPanel = firstPanel
        #expect(controller.isPresented)
        #expect(firstPanel?.isVisible == true)
        #expect(!app.isActive)

        controller.hide()
        firstPanel = nil
        await waitUntil { weakFirstPanel == nil }
        #expect(!controller.isPresented)
        #expect(weakFirstPanel == nil, "Completed hide should release the retained panel graph")

        // A new presentation during the previous fade must remain the owner of that panel.
        controller.show(relativeTo: nil)
        await wait(80)
        var reopeningPanel = retainedPanel(controller)
        let reopeningID = reopeningPanel?.windowNumber
        weak let weakReopeningPanel = reopeningPanel
        controller.hide()
        await wait(40)
        controller.show(relativeTo: nil)
        await wait(320)
        var reopenedPanel = retainedPanel(controller)
        let reopenedID = reopenedPanel?.windowNumber
        #expect(controller.isPresented)
        #expect(reopenedPanel?.isVisible == true)
        if reduceMotion {
            #expect(reopeningID != reopenedID, "Reduced-motion hide should dispose before the next presentation")
        } else {
            #expect(reopeningID == reopenedID, "A normal fade reopen should retain the panel until its stale completion")
        }
        reopeningPanel = nil

        controller.hide()
        weak let weakReopenedPanel = reopenedPanel
        reopenedPanel = nil
        await waitUntil { weakReopeningPanel == nil && weakReopenedPanel == nil }
        #expect(!controller.isPresented)
        #expect(!NSApp.windows.contains { !baseline.contains($0.windowNumber) && $0 is NSPanel && $0.isVisible })
        #expect(weakReopeningPanel == nil, "Final hide should release the previous panel graph")
        #expect(weakReopenedPanel == nil, "Final hide should release the active panel graph")
        #expect(!app.isActive)
    }
}
