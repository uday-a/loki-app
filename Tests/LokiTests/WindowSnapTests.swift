import AppKit
import Carbon
import SwiftUI
import Testing
@testable import Loki

@MainActor
struct WindowSnapTests {
    @Test(arguments: [CGRect.null, .infinite, .zero,
                      CGRect(x: CGFloat.nan, y: 0, width: 400, height: 200),
                      CGRect(x: 0, y: 0, width: -400, height: 200),
                      CGRect(x: 0, y: 0, width: 400, height: CGFloat.nan)])
    func unusableHostGeometryNeverMovesAWindowOrBecomesARestorePoint(invalid: CGRect) {
        let valid = CGRect(x: -1100, y: 24, width: 600, height: 400)
        for (current, requested) in [(invalid, valid), (valid, invalid)] {
            #expect(!WindowSnapService.geometryCanBeApplied(currentFrame: current, requestedFrame: requested,
                                                           positionSettable: true, sizeSettable: true))
        }
        #expect(WindowSnapService.verifiedFrame(invalid, for: invalid) == nil)
    }

    @Test func galleryTargetDoesNotFallThroughToAnotherApp() {
        let loki: pid_t = 12
        #expect(WindowSnapService.targetCandidates(preferredPID: loki, allowFallback: false) { [20, 30] } == [loki])
        #expect(WindowSnapService.targetCandidates(preferredPID: nil, allowFallback: false) { [20, 30] }.isEmpty)
        #expect(WindowSnapService.targetCandidates(preferredPID: loki, allowFallback: true) { [20, loki, 30] } == [loki, 20, 30])
    }

    @Test func coordinateInversion_roundTripsBetweenAppKitAndQuartz() {
        let primaryHeight: CGFloat = 1080
        // Top-left half in AppKit (y = 0 at bottom, so top half starts at y = 540)
        let appKitTopHalf = CGRect(x: 0, y: 540, width: 1920, height: 540)
        let quartz = WindowSnapMath.appKitToQuartz(appKitTopHalf, primaryScreenHeight: primaryHeight)
        #expect(quartz == CGRect(x: 0, y: 0, width: 1920, height: 540))

        let roundTripped = WindowSnapMath.quartzToAppKit(quartz, primaryScreenHeight: primaryHeight)
        #expect(roundTripped == appKitTopHalf)
    }

    @Test func targetAppKitFrame_computesHalvesQuartersAndThirdsCorrectly() {
        // Screen with 25 pt menu bar at top and 55 pt Dock at bottom:
        // visibleFrame is (x: 0, y: 55, width: 1800, height: 1000)
        let visible = CGRect(x: 0, y: 55, width: 1800, height: 1000)

        let left = WindowSnapMath.targetAppKitFrame(for: .leftHalf, in: visible, gap: 0)
        #expect(left == CGRect(x: 0, y: 55, width: 900, height: 1000))

        let right = WindowSnapMath.targetAppKitFrame(for: .rightHalf, in: visible, gap: 0)
        #expect(right == CGRect(x: 900, y: 55, width: 900, height: 1000))

        let topHalf = WindowSnapMath.targetAppKitFrame(for: .topHalf, in: visible, gap: 0)
        #expect(topHalf == CGRect(x: 0, y: 555, width: 1800, height: 500))

        let bottomHalf = WindowSnapMath.targetAppKitFrame(for: .bottomHalf, in: visible, gap: 0)
        #expect(bottomHalf == CGRect(x: 0, y: 55, width: 1800, height: 500))

        let topLeft = WindowSnapMath.targetAppKitFrame(for: .topLeft, in: visible, gap: 0)
        #expect(topLeft == CGRect(x: 0, y: 555, width: 900, height: 500))

        let bottomRight = WindowSnapMath.targetAppKitFrame(for: .bottomRight, in: visible, gap: 0)
        #expect(bottomRight == CGRect(x: 900, y: 55, width: 900, height: 500))

        let firstThird = WindowSnapMath.targetAppKitFrame(for: .firstThird, in: visible, gap: 0)
        #expect(firstThird == CGRect(x: 0, y: 55, width: 600, height: 1000))

        let centerThird = WindowSnapMath.targetAppKitFrame(for: .centerThird, in: visible, gap: 0)
        #expect(centerThird == CGRect(x: 600, y: 55, width: 600, height: 1000))

        let firstTwoThirds = WindowSnapMath.targetAppKitFrame(for: .firstTwoThirds, in: visible, gap: 0)
        #expect(firstTwoThirds == CGRect(x: 0, y: 55, width: 1200, height: 1000))
    }

    /// Odd-sized screens: neighbouring tiles must share an edge, or windows overlap
    /// (two 517 pt halves of a 1033 pt screen overlapped by 1 pt) or leave a sliver.
    @Test func targetAppKitFrame_adjacentTilesMeetExactlyOnOddSizes() {
        let visible = CGRect(x: 0, y: 51, width: 1727, height: 1033)
        for gap in [CGFloat(0), 5] {
            let top = WindowSnapMath.targetAppKitFrame(for: .topHalf, in: visible, gap: gap)
            let bottom = WindowSnapMath.targetAppKitFrame(for: .bottomHalf, in: visible, gap: gap)
            #expect(top.minY - bottom.maxY == gap)
            let left = WindowSnapMath.targetAppKitFrame(for: .firstThird, in: visible, gap: gap)
            let center = WindowSnapMath.targetAppKitFrame(for: .centerThird, in: visible, gap: gap)
            let right = WindowSnapMath.targetAppKitFrame(for: .lastThird, in: visible, gap: gap)
            #expect(center.minX - left.maxX == gap && right.minX - center.maxX == gap)
            #expect(right.maxX == visible.maxX - gap && bottom.minY == visible.minY + gap)
        }
    }

    @Test func targetAppKitFrame_appliesEvenOuterAndInnerSplitGaps() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let gap: CGFloat = 8

        let left = WindowSnapMath.targetAppKitFrame(for: .leftHalf, in: visible, gap: gap)
        let right = WindowSnapMath.targetAppKitFrame(for: .rightHalf, in: visible, gap: gap)

        // Outer left margin = 8, inner split seam between left.maxX and right.minX = 8, outer right margin = 8
        #expect(left == CGRect(x: 8, y: 8, width: 488, height: 784))
        #expect(right == CGRect(x: 504, y: 8, width: 488, height: 784))
        #expect(right.minX - left.maxX == 8)
        #expect(visible.maxX - right.maxX == 8)
    }

    @Test func centerLayout_preservesCurrentWindowSizeWhenItFits() {
        let visible = CGRect(x: 0, y: 40, width: 1600, height: 900)
        let current = CGRect(x: 100, y: 100, width: 800, height: 500)
        let centered = WindowSnapMath.targetAppKitFrame(for: .center, in: visible, currentFrame: current, gap: 8)
        #expect(centered == CGRect(x: 400, y: 240, width: 800, height: 500))
    }

    @Test func fixedSizeWindowRejectsResizeBeforePositionWrite() {
        let current = CGRect(x: 80, y: 120, width: 520, height: 194)
        let requested = CGRect(x: 0, y: 0, width: 900, height: 1000)
        var writes = 0

        let canApply = WindowSnapService.geometryCanBeApplied(
            currentFrame: current,
            requestedFrame: requested,
            positionSettable: true,
            sizeSettable: false
        )
        if canApply { writes += 1 }

        #expect(!canApply)
        #expect(writes == 0)
    }

    @Test func fixedSizeWindowCanCenterAndRestoreWithoutResizing() {
        let current = CGRect(x: 80, y: 120, width: 520, height: 194)
        let centered = CGRect(x: 300, y: 240, width: 520, height: 194)
        let restored = current

        let canCenter = WindowSnapService.geometryCanBeApplied(
            currentFrame: current,
            requestedFrame: centered,
            positionSettable: true,
            sizeSettable: false
        )
        let canRestore = WindowSnapService.geometryCanBeApplied(
            currentFrame: centered,
            requestedFrame: restored,
            positionSettable: true,
            sizeSettable: false
        )

        #expect(canCenter)
        #expect(canRestore)
    }

    @Test func frameUpdateRequiresExactObservedGeometry() {
        let current = CGRect(x: 80, y: 120, width: 520, height: 194)
        let requested = CGRect(x: 0, y: 0, width: 900, height: 1000)
        let clamped = CGRect(x: 0, y: 0, width: 520, height: 194)

        #expect(WindowSnapService.verifiedFrame(clamped, for: requested) == nil)
    }

    @Test func nextCycledLayout_cyclesHalvesTwoThirdsAndThirds() {
        // Left Half: 1/2 -> 2/3 -> 1/3 -> 1/2
        let step1 = WindowSnapMath.nextCycledLayout(requested: .leftHalf, lastApplied: .leftHalf, sameWindowAndRecent: true)
        #expect(step1 == .firstTwoThirds)
        let step2 = WindowSnapMath.nextCycledLayout(requested: .leftHalf, lastApplied: step1, sameWindowAndRecent: true)
        #expect(step2 == .firstThird)
        let step3 = WindowSnapMath.nextCycledLayout(requested: .leftHalf, lastApplied: step2, sameWindowAndRecent: true)
        #expect(step3 == .leftHalf)

        // Different window or expired timer starts fresh at 1/2
        #expect(WindowSnapMath.nextCycledLayout(requested: .leftHalf, lastApplied: .leftHalf, sameWindowAndRecent: false) == .leftHalf)

        // Right Half: 1/2 -> 2/3 -> 1/3 -> 1/2
        let r1 = WindowSnapMath.nextCycledLayout(requested: .rightHalf, lastApplied: .rightHalf, sameWindowAndRecent: true)
        #expect(r1 == .lastTwoThirds)
        let r2 = WindowSnapMath.nextCycledLayout(requested: .rightHalf, lastApplied: r1, sameWindowAndRecent: true)
        #expect(r2 == .lastThird)
        let r3 = WindowSnapMath.nextCycledLayout(requested: .rightHalf, lastApplied: r2, sameWindowAndRecent: true)
        #expect(r3 == .rightHalf)

        // Maximize: Maximize <-> Almost Maximize on repeated press
        let m1 = WindowSnapMath.nextCycledLayout(requested: .maximize, lastApplied: .maximize, sameWindowAndRecent: true)
        #expect(m1 == .almostMaximize)
        let m2 = WindowSnapMath.nextCycledLayout(requested: .maximize, lastApplied: m1, sameWindowAndRecent: true)
        #expect(m2 == .maximize)
    }

    @Test func dragSnapZone_detectsCornersEdgesAndBottomThirds() {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1000)

        // Corners -> Quarters
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 5, y: 995), in: screen) == .topLeft)
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 1795, y: 995), in: screen) == .topRight)
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 5, y: 5), in: screen) == .bottomLeft)
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 1795, y: 5), in: screen) == .bottomRight)

        // Top edge -> Maximize
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 900, y: 995), in: screen) == .maximize)

        // Left / Right edges -> Halves
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 5, y: 500), in: screen) == .leftHalf)
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 1795, y: 500), in: screen) == .rightHalf)

        // Bottom edge -> Thirds
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 300, y: 5), in: screen) == .firstThird)
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 900, y: 5), in: screen) == .centerThird)
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 1500, y: 5), in: screen) == .lastThird)

        // Interior of screen -> nil
        #expect(WindowSnapMath.dragSnapZone(at: CGPoint(x: 900, y: 500), in: screen) == nil)
    }

    @Test func hudKeyAction_routesArrowsNumbersAndEscape() {
        #expect(WindowSnapHUDController.keyAction(keyCode: 53, flags: [], characters: "") == .close)
        #expect(WindowSnapHUDController.keyAction(keyCode: 123, flags: [], characters: "") == .snap(.leftHalf))
        #expect(WindowSnapHUDController.keyAction(keyCode: 124, flags: [], characters: "") == .snap(.rightHalf))
        #expect(WindowSnapHUDController.keyAction(keyCode: 36, flags: [], characters: "\r") == .snap(.maximize))
        #expect(WindowSnapHUDController.keyAction(keyCode: 8, flags: [], characters: "c") == .snap(.center))
        #expect(WindowSnapHUDController.keyAction(keyCode: 18, flags: [], characters: "1") == .snap(.topLeft))
        #expect(WindowSnapHUDController.keyAction(keyCode: 48, flags: .maskCommand, characters: "") == .passThrough)
    }

    @Test func windowShortcuts_persistClearAndReset() {
        let suite = "loki.tests.windows.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        let service = WindowSnapService(defaults: defaults)

        #expect(service.display(.leftHalf) == "⌃⌥←")
        #expect(service.isDefault(.leftHalf))

        service.clearShortcut(.leftHalf)
        #expect(service.isUnset(.leftHalf))
        #expect(service.display(.leftHalf) == "Not set")
        #expect(service.activeCombo(.leftHalf) == nil)

        let reloaded = WindowSnapService(defaults: defaults)
        #expect(reloaded.isUnset(.leftHalf))

        reloaded.resetShortcut(.leftHalf)
        #expect(!reloaded.isUnset(.leftHalf))
        #expect(reloaded.display(.leftHalf) == "⌃⌥←")
        #expect(reloaded.isDefault(.leftHalf))
    }

    @Test func allLayouts_haveUniqueDefaultCombosAndHotKeyIDs() {
        let layouts = WindowTileLayout.allCases
        #expect(layouts.count == 19)
        let ids = Set(layouts.map(\.hotKeyID))
        #expect(ids.count == layouts.count)
        for layout in layouts {
            #expect(WindowTileLayout.from(hotKeyID: layout.hotKeyID) == layout)
            #expect(layout.defaultCombo.isValidGlobalShortcut)
        }
        let combos = layouts.map { "\($0.defaultCombo.modifiers):\($0.defaultCombo.keyCode)" }
        #expect(Set(combos).count == layouts.count)
    }

    @Test func hudController_togglesPresentationAndHonorsMasterSwitch() {
        let hud = WindowSnapHUDController.shared
        let service = WindowSnapService.shared
        let wasEnabled = service.isEnabled
        defer {
            hud.hide()
            service.isEnabled = wasEnabled
        }

        service.isEnabled = true
        hud.show()
        #expect(hud.isPresented)
        hud.toggle()
        #expect(!hud.isPresented)

        // Turning the module off hides the HUD and prevents opening
        hud.show()
        #expect(hud.isPresented)
        service.isEnabled = false
        #expect(!hud.isPresented)
        hud.show()
        #expect(!hud.isPresented)
    }

    @Test func renderSnapshotsIfRequested() throws {
        guard ProcessInfo.processInfo.environment["LOKI_DUMP_SNAPSHOTS"] == "1" else { return }
        let outDir = URL(fileURLWithPath: "/var/folders/gb/cvqszv_j4nlczyrlhp6y7gtm0000gn/T/opencode")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func snapshot<V: View>(_ view: V, size: CGSize, name: String, appearance: AppAppearance = .dark) throws {
            MainWindowModel.shared.appearance = appearance
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = appearance.nsAppearance
            let hosting = NSHostingView(rootView: view.preferredColorScheme(appearance.colorScheme))
            hosting.frame = NSRect(origin: .zero, size: size)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent(name))
            }
        }

        MainWindowModel.shared.selection = .windows
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 1180), name: "01-windows-dark.png", appearance: .dark)
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 1180), name: "02-windows-light.png", appearance: .light)

        MainWindowModel.shared.selection = .home
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 860), name: "03-dashboard-dark.png", appearance: .dark)
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 860), name: "03b-dashboard-light.png", appearance: .light)

        MainWindowModel.shared.selection = .writing
        MainWindowModel.shared.writingSubtab = .preferences
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 820), name: "07-writing-dark.png", appearance: .dark)

        MainWindowModel.shared.selection = .voice
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 880), name: "08-voice-dark.png", appearance: .dark)

        MainWindowModel.shared.selection = .caffeinate
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 920), name: "09-keepawake-dark.png", appearance: .dark)

        MainWindowModel.shared.selection = .clipboard
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 860), name: "10-clipboard-dark.png", appearance: .dark)

        MainWindowModel.shared.selection = .prompts
        if let firstPrompt = PromptStore.shared.filteredPrompts.first {
            ActionFeedbackStore.shared.hoveredKey = "prompt.\(firstPrompt.id).edit"
            if PromptStore.shared.filteredPrompts.count > 1 {
                let secondPrompt = PromptStore.shared.filteredPrompts[1]
                ActionFeedbackStore.shared.confirmingKey = "prompt.\(secondPrompt.id).delete"
            }
        }
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 880), name: "11-prompts-dark.png", appearance: .dark)
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 880), name: "11b-prompts-light.png", appearance: .light)
        ActionFeedbackStore.shared.hoveredKey = nil
        ActionFeedbackStore.shared.confirmingKey = nil

        MainWindowModel.shared.selection = .models
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 720), name: "12-models-dark.png", appearance: .dark)

        MainWindowModel.shared.selection = .permissions
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 820), name: "13-permissions-dark.png", appearance: .dark)

        MainWindowModel.shared.selection = .settings
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 820), name: "14-settings-dark.png", appearance: .dark)

        MainWindowModel.shared.selection = .home
        MainWindowModel.shared.isShowingFeedbackPopup = true
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 740), name: "16-feedback-popup-dark.png", appearance: .dark)
        try snapshot(MainWindowView(), size: CGSize(width: 980, height: 740), name: "16b-feedback-popup-light.png", appearance: .light)
        MainWindowModel.shared.isShowingFeedbackPopup = false

        let promptsPopup = PromptsPopupView(model: PromptsPopupController.shared.model, onPaste: { _ in })
        try snapshot(promptsPopup, size: PromptsPopupController.size, name: "15-prompts-popup-dark.png", appearance: .dark)
        try snapshot(promptsPopup, size: PromptsPopupController.size, name: "15b-prompts-popup-light.png", appearance: .light)

        let hudView = WindowSnapHUDView(
            targetAppName: "Safari",
            onSelect: { _ in },
            onClose: {},
            onOpenSettings: {}
        )
        try snapshot(hudView, size: CGSize(width: 496, height: 356), name: "04-window-hud-dark.png", appearance: .dark)
        try snapshot(hudView, size: CGSize(width: 496, height: 356), name: "05-window-hud-light.png", appearance: .light)

        let popover = MenuBarCommandCenterView(
            onOpenDashboard: { _ in },
            onOpenRephraseCard: {},
            onQuit: {}
        )
        let menuSize = NSHostingView(rootView: popover).fittingSize
        try snapshot(popover, size: menuSize, name: "06-popover-dark.png", appearance: .dark)
        try snapshot(popover, size: menuSize, name: "06b-popover-light.png", appearance: .light)
        MainWindowModel.shared.appearance = .dark
    }
}
