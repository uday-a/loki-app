@preconcurrency import ApplicationServices
import AppKit
import SwiftUI

/// Zero-idle-CPU drag-to-snap monitor.
///
/// Performance contract:
/// 1. No `mouseMoved` monitor is ever installed.
/// 2. Ordinary clicks (`leftMouseDown` → `leftMouseUp` without dragging) perform **zero** `AXUIElement` queries.
/// 3. A two-point position/size probe distinguishes window moves from drags inside the window and resizing.
///    If no movement is visible yet, only a release at a snap edge can trigger one final check.
/// 4. Confirmed window drags use pure `CGRect` screen-edge math and display a translucent footprint `NSPanel`.
@MainActor
public final class WindowDragSnapMonitor {
    public static let shared = WindowDragSnapMonitor()

    private enum DragState {
        case idle
        case mouseDown(startMouse: CGPoint, windowID: CGWindowID?)
        case probing(probeMouse: CGPoint, candidate: DragCandidate)
        case awaitingRelease(DragCandidate)
        case draggingWindow(DragCandidate)
        case ignored
    }

    private struct DragCandidate {
        let windowElement: AXUIElement
        let pid: pid_t
        let initialAXFrame: CGRect
        let windowID: CGWindowID?
        let initialServerFrame: CGRect?
    }

    private var monitors: [Any] = []
    private var state: DragState = .idle
    private var activeZone: WindowTileLayout?
    private var activePreviewFrame: CGRect?
    private var previewPanel: NSPanel?

    private init() {}

    public func sync() {
        let service = WindowSnapService.shared
        if service.isEnabled && service.dragToSnapEnabled {
            start()
        } else {
            stop()
        }
    }

    public func start() {
        guard monitors.isEmpty else { return }
        if let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleMouseDown(event) }
        }) {
            monitors.append(down)
        }
        if let drag = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleMouseDragged(event) }
        }) {
            monitors.append(drag)
        }
        if let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleMouseUp(event) }
        }) {
            monitors.append(up)
        }
    }

    public func stop() {
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
        monitors.removeAll()
        state = .idle
        hidePreview()
    }

    private func handleMouseDown(_ event: NSEvent) {
        let mouse = event.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation
        let windowNumber = event.windowNumber > 0 ? event.windowNumber
            : NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0)
        state = .mouseDown(startMouse: mouse, windowID: CGWindowID(exactly: windowNumber))
        hidePreview()
    }

    private func handleMouseDragged(_ event: NSEvent) {
        let service = WindowSnapService.shared
        guard service.isEnabled, service.dragToSnapEnabled else { return }
        let mouse = event.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation

        switch state {
        case .idle, .awaitingRelease, .ignored:
            return

        case .mouseDown(let startMouse, let windowID):
            guard hypot(mouse.x - startMouse.x, mouse.y - startMouse.y) >= 10 else { return }
            guard AXIsProcessTrusted(),
                  let front = NSWorkspace.shared.frontmostApplication,
                  front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                state = .ignored
                return
            }
            let pid = front.processIdentifier
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.15)
            var winRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
                  let rawWin = winRef,
                  CFGetTypeID(rawWin) == AXUIElementGetTypeID() else {
                state = .ignored
                return
            }
            let winEl = unsafeDowncast(rawWin, to: AXUIElement.self)
            guard let initialFrame = service.readQuartzFrame(of: winEl), let primaryScreen = NSScreen.screens.first else {
                state = .ignored
                return
            }
            let hitFrame = WindowSnapMath.quartzToAppKit(initialFrame, primaryScreenHeight: primaryScreen.frame.height)
                .insetBy(dx: -2, dy: -2)
            guard hitFrame.contains(startMouse) || hitFrame.contains(mouse) else {
                state = .ignored
                return
            }
            let serverFrame = windowID.flatMap { Self.windowServerFrame(id: $0, pid: pid) }
            let candidate = DragCandidate(windowElement: winEl, pid: pid, initialAXFrame: initialFrame,
                                          windowID: windowID, initialServerFrame: serverFrame)
            state = .probing(probeMouse: mouse, candidate: candidate)

        case .probing(let probeMouse, let candidate):
            guard hypot(mouse.x - probeMouse.x, mouse.y - probeMouse.y) >= 6 else { return }
            // AppKit may leave the AX frame unchanged during a native window drag.
            let movedOnScreen: Bool
            if let id = candidate.windowID, let initial = candidate.initialServerFrame,
               abs(initial.width - candidate.initialAXFrame.width) <= 2,
               abs(initial.height - candidate.initialAXFrame.height) <= 2,
               let current = Self.windowServerFrame(id: id, pid: candidate.pid) {
                movedOnScreen = WindowSnapMath.movedWithoutResizing(from: initial, to: current)
            } else {
                movedOnScreen = false
            }
            if movedOnScreen || WindowSnapMath.movedWithoutResizing(from: candidate.initialAXFrame,
                                                                    to: service.readQuartzFrame(of: candidate.windowElement)) {
                state = .draggingWindow(candidate)
                updateSnapZone(at: mouse, flags: event.modifierFlags)
            } else {
                state = .awaitingRelease(candidate)
            }

        case .draggingWindow:
            updateSnapZone(at: mouse, flags: event.modifierFlags)
        }
    }

    private func handleMouseUp(_ event: NSEvent) {
        defer {
            state = .idle
            hidePreview()
        }
        let candidate: DragCandidate
        let confirmed: Bool
        switch state {
        case .draggingWindow(let drag):
            candidate = drag
            confirmed = true
        case .probing(_, let drag), .awaitingRelease(let drag):
            candidate = drag
            confirmed = false
        case .idle, .mouseDown, .ignored:
            return
        }
        let mouse = event.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation
        guard let (screen, zone) = snapTarget(at: mouse, flags: event.modifierFlags) else { return }

        // Give the window's app a chance to process the mouse-up before reading its AX frame.
        DispatchQueue.main.async { [weak self] in
            guard let self, case .idle = state else { return }
            let service = WindowSnapService.shared
            guard service.dragToSnapEnabled else { return }
            service.snapDraggedWindow(zone, windowElement: candidate.windowElement, pid: candidate.pid, on: screen,
                                      confirmingMoveFrom: confirmed ? nil : candidate.initialAXFrame)
        }
    }

    private static func windowServerFrame(id: CGWindowID, pid: pid_t) -> CGRect? {
        guard id != kCGNullWindowID,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              info[kCGWindowOwnerPID as String] as? pid_t == pid,
              let bounds = info[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    private func snapTarget(at mouse: CGPoint, flags: NSEvent.ModifierFlags) -> (NSScreen, WindowTileLayout)? {
        let service = WindowSnapService.shared
        guard service.dragSnapModifier.matches(flags) else { return nil }
        let screens = NSScreen.screens
        if let screen = screens.first(where: { $0.frame.contains(mouse) }) {
            return WindowSnapMath.dragSnapZone(at: mouse, in: screen.frame).map { (screen, $0) }
        }
        for screen in screens {
            if let zone = WindowSnapMath.dragSnapZone(at: mouse, in: screen.frame) {
                return (screen, zone)
            }
        }
        return nil
    }

    private func updateSnapZone(at mouse: CGPoint, flags: NSEvent.ModifierFlags) {
        let service = WindowSnapService.shared
        guard let (screen, zone) = snapTarget(at: mouse, flags: flags) else {
            hidePreview()
            return
        }

        let targetFrame = WindowSnapMath.targetAppKitFrame(
            for: zone,
            in: screen.visibleFrame,
            currentFrame: nil,
            gap: CGFloat(service.windowGap)
        )
        showPreview(for: zone, frame: targetFrame)
    }

    private func showPreview(for zone: WindowTileLayout, frame: CGRect) {
        let panel = makePreviewPanelIfNeeded()
        if activeZone == zone, activePreviewFrame == frame, panel.isVisible {
            return
        }
        if activeZone != zone {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        activeZone = zone
        activePreviewFrame = frame

        if !panel.isVisible {
            panel.alphaValue = 0
            panel.setFrame(frame.insetBy(dx: 10, dy: 10), display: true)
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func hidePreview() {
        activeZone = nil
        activePreviewFrame = nil
        guard let panel = previewPanel else { return }
        panel.orderOut(nil)
        panel.contentView = nil
        previewPanel = nil
    }

    private func makePreviewPanelIfNeeded() -> NSPanel {
        if let previewPanel { return previewPanel }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 400),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let hosting = NSHostingView(rootView: SnapFootprintPreviewView())
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.previewPanel = panel
        return panel
    }
}

private struct SnapFootprintPreviewView: View {
    var body: some View {
        RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
            .fill(UI.windowsAccent.opacity(0.14))
            .overlay(
                RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
                    .strokeBorder(UI.windowsAccent.opacity(0.72), lineWidth: 2)
            )
            .padding(2)
    }
}
