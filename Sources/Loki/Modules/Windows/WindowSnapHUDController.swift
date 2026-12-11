import AppKit
import SwiftUI

/// Mosaic-style non-activating floating layout picker (`⌥W` by default).
/// Never steals focus from the active window; a session `KeyConsumerTap` swallows
/// single-key layout triggers (`←`, `→`, `↑`, `↓`, `↩`, `A`, `C`, `⌫`, `1–9`, `[`, `]`, `Esc`)
/// while the picker is visible.
@MainActor
public final class WindowSnapHUDController {
    public static let shared = WindowSnapHUDController()

    public enum KeyAction: Equatable, Sendable {
        case close
        case snap(WindowTileLayout)
        case passThrough
        case ignore
    }

    /// Pure key-routing rules for the HUD popup so they are unit-testable.
    nonisolated public static func keyAction(
        keyCode: Int64,
        flags: CGEventFlags,
        characters: String
    ) -> KeyAction {
        let cmd = flags.contains(.maskCommand)
        let ctrl = flags.contains(.maskControl)
        if cmd || ctrl {
            return .passThrough
        }
        if flags.contains(.maskAlternate), !characters.isEmpty {
            return .passThrough
        }

        switch keyCode {
        case 53: return .close                         // Esc
        case 123: return .snap(.leftHalf)              // ←
        case 124: return .snap(.rightHalf)             // →
        case 126: return .snap(.topHalf)               // ↑
        case 125: return .snap(.bottomHalf)            // ↓
        case 36, 76: return .snap(.maximize)           // Return / Enter
        case 51, 117: return .snap(.restore)           // Delete
        case 18: return .snap(.topLeft)                // 1
        case 19: return .snap(.topRight)               // 2
        case 20: return .snap(.bottomLeft)             // 3
        case 21: return .snap(.bottomRight)            // 4
        case 23: return .snap(.firstThird)             // 5
        case 22: return .snap(.centerThird)            // 6
        case 26: return .snap(.lastThird)              // 7
        case 28: return .snap(.firstTwoThirds)         // 8
        case 25: return .snap(.lastTwoThirds)          // 9
        default: break
        }

        switch characters.uppercased() {
        case "A": return .snap(.almostMaximize)
        case "C": return .snap(.center)
        case "]": return .snap(.nextDisplay)
        case "[": return .snap(.previousDisplay)
        default: return .ignore
        }
    }

    private var panel: KeyablePanel?
    private var clickMonitors: [Any] = []
    public private(set) var isPresented = false
    public private(set) var targetPID: pid_t?
    public private(set) var targetAppName: String = "Active window"

    private lazy var keyTap = KeyConsumerTap { [weak self] keyCode, flags, characters, isRepeat in
        self?.handleKey(keyCode: keyCode, flags: flags, characters: characters, isRepeat: isRepeat) ?? false
    }

    private init() {}

    public func toggle() {
        isPresented ? hide() : show()
    }

    public func show() {
        guard WindowSnapService.shared.isEnabled else { return }
        if isPresented {
            hide()
            return
        }

        let front = NSWorkspace.shared.frontmostApplication
        let myPID = ProcessInfo.processInfo.processIdentifier
        if let front, front.processIdentifier != myPID {
            targetPID = front.processIdentifier
            targetAppName = front.localizedName ?? "Active window"
        } else if let fallback = AccessibilityService.shared.resolveTargetApp() {
            targetPID = fallback.processIdentifier
            targetAppName = fallback.localizedName ?? "Active window"
        } else {
            targetPID = myPID
            targetAppName = "Loki"
        }

        let panel = makePanelIfNeeded()
        panel.appearance = MainWindowModel.shared.appearance.nsAppearance
        if let hosting = panel.contentView as? FirstMouseHostingView<WindowSnapHUDView> {
            hosting.rootView = makeHUDView()
        }
        let size = (panel.contentView as? MeasuredHostingView)?.measuredSize() ?? CGSize(width: 496, height: 356)

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let origin = CGPoint(
            x: round(visible.midX - size.width / 2),
            y: round(visible.midY - size.height / 2 + 24)
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = UI.Motion.keyboardEnter
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }

        isPresented = true
        keyTap.start()
        installDismissMonitors()
    }

    public func syncAppearance(_ appearance: NSAppearance?) {
        panel?.appearance = appearance
    }

    public func hide() {
        dismiss(passingKeyThrough: false)
    }

    private func dismiss(passingKeyThrough: Bool) {
        guard isPresented else { return }
        isPresented = false
        InfoTooltipPanel.shared.dismissAll()
        keyTap.stopWhenReleased(passingActiveKeyThrough: passingKeyThrough)
        removeDismissMonitors()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func selectLayout(_ layout: WindowTileLayout) {
        let pid = targetPID
        hide()
        _ = WindowSnapService.shared.snap(layout, preferredPID: pid, allowCycling: true, announce: true)
    }

    private func handleKey(keyCode: Int64, flags: CGEventFlags, characters: String, isRepeat: Bool) -> Bool {
        HotkeyManager.shared.interruptGestures()
        let shortcuts = ShortcutStore.shared
        if shortcuts.matchesRegisteredPopupShortcut(.windowPicker, keyCode: keyCode, flags: flags) {
            if !isRepeat { hide() }
            return true
        }
        if shortcuts.matchesOtherPopupShortcut(keyCode: keyCode, flags: flags, excluding: .windowPicker) {
            dismiss(passingKeyThrough: true)
            return false
        }
        switch Self.keyAction(keyCode: keyCode, flags: flags, characters: characters) {
        case .close:
            hide()
            return true
        case .snap(let layout):
            selectLayout(layout)
            return true
        case .passThrough:
            hide()
            return false
        case .ignore:
            return true
        }
    }

    private func makeHUDView() -> WindowSnapHUDView {
        WindowSnapHUDView(
            targetAppName: targetAppName,
            onSelect: { [weak self] layout in
                self?.selectLayout(layout)
            },
            onClose: { [weak self] in
                self?.hide()
            },
            onOpenSettings: { [weak self] in
                self?.hide()
                AppDelegate.shared?.openMainWindow(section: .windows)
            }
        )
    }

    private func makePanelIfNeeded() -> KeyablePanel {
        if let panel { return panel }
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 496, height: 356),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let hosting = FirstMouseHostingView(rootView: makeHUDView())
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        if let globalClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            let mouse = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self, self.isPresented else { return }
                if let frame = self.panel?.frame, frame.contains(mouse) { return }
                self.hide()
            }
        }) {
            clickMonitors.append(globalClick)
        }
        if let localClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] event in
            let mouse = NSEvent.mouseLocation
            let win = event.window
            MainActor.assumeIsolated {
                guard let self, self.isPresented else { return }
                if win === self.panel { return }
                if let frame = self.panel?.frame, frame.contains(mouse) { return }
                self.hide()
            }
            return event
        }) {
            clickMonitors.append(localClick)
        }
        if let localKey = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard let self, self.isPresented else { return event }
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            let consumed = self.handleKey(
                keyCode: Int64(event.keyCode),
                flags: flags,
                characters: event.charactersIgnoringModifiers ?? "",
                isRepeat: event.isARepeat
            )
            return consumed ? nil : event
        }) {
            clickMonitors.append(localKey)
        }
    }

    private func removeDismissMonitors() {
        for monitor in clickMonitors {
            NSEvent.removeMonitor(monitor)
        }
        clickMonitors.removeAll()
    }
}

/// Visual layout grid inside the floating HUD (`⌥W`).
struct WindowSnapHUDView: View {
    let targetAppName: String
    let onSelect: (WindowTileLayout) -> Void
    let onClose: () -> Void
    let onOpenSettings: () -> Void

    @Bindable private var windowModel = MainWindowModel.shared

    private static let rows: [[WindowTileLayout]] = [
        [.leftHalf, .rightHalf, .topHalf, .bottomHalf],
        [.maximize, .almostMaximize, .center, .restore],
        [.topLeft, .topRight, .bottomLeft, .bottomRight],
        [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds]
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ForEach(Array(Self.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    ForEach(row) { layout in
                        HUDLayoutTile(layout: layout) {
                            onSelect(layout)
                        }
                    }
                }
            }
            footer
        }
        .padding(12)
        .frame(width: 496)
        .objectPanelSurface()
        .preferredColorScheme(windowModel.appearance.colorScheme)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "uiwindow.split.2x1")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(UI.windowsAccent)
            Text("Snap window")
                .font(UI.cardTitleFont)
                .foregroundStyle(UI.textPrimary)
            Text("· \(targetAppName)")
                .font(UI.secondaryFont)
                .foregroundStyle(UI.textSecondary)
                .lineLimit(1)
            Spacer()
            Button(action: onOpenSettings) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(UI.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(UI.tileFill))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(UI.controlBorder, lineWidth: 1))
            }
            .buttonStyle(ScalePressButtonStyle())
            .actionTooltip("Open Windows settings")
            .accessibilityLabel("Open Windows settings")
        }
        .padding(.horizontal, 2)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("Press any key shown on a tile or click to snap")
                .font(UI.captionFont)
                .foregroundStyle(UI.textTertiary)
            Spacer()
            HStack(spacing: 4) {
                Button { onSelect(.previousDisplay) } label: { Keycap("[") }
                    .buttonStyle(.plain)
                    .actionTooltip("Move to previous display ([)")
                Button { onSelect(.nextDisplay) } label: { Keycap("]") }
                    .buttonStyle(.plain)
                    .actionTooltip("Move to next display (])")
                Text("Displays")
                    .font(UI.captionFont)
                    .foregroundStyle(UI.textSecondary)
            }
            Button { onClose() } label: {
                PopupShortcutHint(key: "Esc", label: "Close")
                    .font(UI.captionFont)
                    .foregroundStyle(UI.textSecondary)
            }
            .buttonStyle(.plain)
            .actionTooltip("Close picker (Esc)")
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }
}

private struct HUDLayoutTile: View {
    let layout: WindowTileLayout
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                HStack(alignment: .top) {
                    WindowTileDiagram(layout: layout, tint: UI.windowsAccent)
                        .frame(width: 38, height: 24)
                    Spacer(minLength: 2)
                    Keycap(layout.hudKeyLabel)
                }
                Text(layout.hudTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(UI.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .tileSurface(cornerRadius: 10)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(InteractiveTileButtonStyle())
        .actionTooltip("Snap to \(layout.title) (\(layout.hudKeyLabel))")
        .accessibilityLabel("\(layout.title), key \(layout.hudKeyLabel)")
    }
}

/// Miniature screen footprint illustration showing where `layout` places a window.
public struct WindowTileDiagram: View {
    public let layout: WindowTileLayout
    public var tint: Color = UI.windowsAccent

    public init(layout: WindowTileLayout, tint: Color = UI.windowsAccent) {
        self.layout = layout
        self.tint = tint
    }

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let inset: CGFloat = 2.5
            let innerW = max(4, w - inset * 2)
            let innerH = max(4, h - inset * 2)
            let unit = layout.unitRect

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(UI.surfaceInset)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(UI.controlBorder, lineWidth: 1)
                    )

                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(tint.opacity(0.28))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .strokeBorder(tint, lineWidth: 1.2)
                    )
                    .frame(
                        width: max(4, unit.width * innerW),
                        height: max(4, unit.height * innerH)
                    )
                    .offset(
                        x: inset + unit.minX * innerW,
                        y: inset + unit.minY * innerH
                    )
            }
        }
        .accessibilityHidden(true)
    }
}
