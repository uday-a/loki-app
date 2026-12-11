import AppKit
import SwiftUI
import Testing
@testable import Loki

@MainActor
struct PopupListComponentsTests {
    @Test func escapeHintPrioritizesDeleteThenRewriteThenClose() {
        #expect(PopupShortcutHint.escapeLabel(confirmingDelete: true, rewriting: true) == "Cancel")
        #expect(PopupShortcutHint.escapeLabel(confirmingDelete: true, rewriting: false) == "Cancel")
        #expect(PopupShortcutHint.escapeLabel(confirmingDelete: false, rewriting: true) == "Back")
        #expect(PopupShortcutHint.escapeLabel(confirmingDelete: false, rewriting: false) == "Close")
    }

    @Test func filteredClipboardPopupPutsFirstResultAtTopAfterDeepScroll() async throws {
        let items = (1...35).map {
            ClipboardItem(text: "Sample record \($0)", copiedAt: .now,
                          sourceAppName: "Fixture", isPinned: $0 == 1)
        }
        let model = ClipboardPopupModel()
        model.source = { items }

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 420),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        defer { panel.orderOut(nil) }
        let host = NSHostingView(rootView: ClipboardPopupView(model: model, onPaste: { _ in }))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderBack(nil)
        host.layoutSubtreeIfNeeded()

        let initialScroll = try #require(findScrollView(in: host))
        let initialDocument = try #require(initialScroll.documentView)
        model.move(30)
        try await Task.sleep(for: .milliseconds(330))
        host.layoutSubtreeIfNeeded()
        let deepOffset = max(0, initialDocument.frame.height - initialScroll.contentView.bounds.height)
        #expect(deepOffset > 0, "Fixture must have enough content to scroll")
        #expect(initialScroll.contentView.bounds.minY > 0, "Selection must move the popup away from the top")

        // Query-only update while the same nonactivating panel remains open.
        model.query = "record 2"
        try await Task.sleep(for: .milliseconds(330))
        host.layoutSubtreeIfNeeded()
        #expect(model.results.count == 13)

        let filteredScroll = try #require(findScrollView(in: host))
        let filteredDocument = try #require(filteredScroll.documentView)
        let image = try #require(bitmap(for: host))
        let upperInk = neutralInk(image, yRange: 100..<min(700, image.pixelsHigh))
        #expect(filteredScroll.contentView.bounds.minY == 0)
        #expect(filteredDocument.frame.height > 0)
        #expect(upperInk > 40, "First filtered Clipboard result must render near the viewport top")
        #expect(!panel.isKeyWindow, "Nonactivating fixture panel must not become key")
    }

    private func findScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = findScrollView(in: child) { return scroll }
        }
        return nil
    }

    private func bitmap(for view: NSView) -> NSBitmapImageRep? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private func neutralInk(_ image: NSBitmapImageRep, yRange: Range<Int>) -> Int {
        var count = 0
        for y in yRange {
            for x in 24..<max(24, image.pixelsWide - 24) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let brightness = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                if brightness > 0.56 && max(color.redComponent, color.greenComponent, color.blueComponent)
                    - min(color.redComponent, color.greenComponent, color.blueComponent) < 0.24 {
                    count += 1
                }
            }
        }
        return count
    }
}
