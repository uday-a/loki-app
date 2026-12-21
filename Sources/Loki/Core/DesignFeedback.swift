import AppKit
import SwiftUI

/// Shared interaction feedback store for hover states and inline delete confirmations
/// across all Loki modules (`Prompts`, `Clipboard`, `Writing`, `Voice`, `Keep Awake`, `Windows`, `Models`, `Settings`).
@Observable
@MainActor
public final class ActionFeedbackStore {
    public static let shared = ActionFeedbackStore()

    public var hoveredKey: String? = nil
    public var confirmingKey: String? = nil
    public var confirmTimeoutSeconds: Double = 5.0
    private var confirmDismissTask: Task<Void, Never>?

    private init() {}

    public func isConfirming(_ key: String) -> Bool {
        confirmingKey == key
    }

    public func requestConfirm(_ key: String) {
        confirmDismissTask?.cancel()
        confirmingKey = key
        let timeout = confirmTimeoutSeconds
        confirmDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.confirmingKey == key else { return }
            withAnimation(UI.Motion.quick) {
                self.confirmingKey = nil
            }
        }
    }

    public func cancelConfirm(_ key: String? = nil) {
        if key == nil || confirmingKey == key {
            confirmDismissTask?.cancel()
            confirmDismissTask = nil
            confirmingKey = nil
        }
    }
}

public enum TooltipPlacement: Sendable {
    case top
    case trailing
}

public extension View {
    /// Shows a crisp floating tooltip bubble after a deliberate hover and
    /// tracks `hoverId` in `ActionFeedbackStore`.
    func actionTooltip(
        _ text: String,
        hoverId: String? = nil,
        enabled: Bool = true,
        placement: TooltipPlacement = .top
    ) -> some View {
        overlay(
            InfoHoverOverlay(text: text, hoverId: hoverId, enabled: enabled, placement: placement)
                .allowsHitTesting(false)
        )
        .accessibilityHint(text)
    }
}

/// Tactile 26x26 action icon button with instant hover surface pill, semantic
/// destructive red hover state, loading spinner swap, press scale (0.96), and
/// floating tooltip bubble.
public struct ActionIconButton: View {
    let id: String
    let symbol: String
    let label: String
    var tint: Color = UI.textSecondary
    var isActive: Bool = false
    var isDestructive: Bool = false
    var isLoading: Bool = false
    let action: () -> Void

    @Bindable private var feedback = ActionFeedbackStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        id: String,
        symbol: String,
        label: String,
        tint: Color = UI.textSecondary,
        isActive: Bool = false,
        isDestructive: Bool = false,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) {
        self.id = id
        self.symbol = symbol
        self.label = label
        self.tint = tint
        self.isActive = isActive
        self.isDestructive = isDestructive
        self.isLoading = isLoading
        self.action = action
    }

    public var body: some View {
        let hovered = feedback.hoveredKey == id
        let fgColor: Color = {
            if isDestructive && hovered { return UI.stateError }
            if isActive { return tint }
            if hovered { return UI.textPrimary }
            return tint
        }()
        let bgFill: Color = {
            guard hovered else { return .clear }
            return isDestructive ? UI.stateError.opacity(0.14) : UI.surfaceRaised
        }()
        let borderColor: Color = {
            guard hovered else { return .clear }
            return isDestructive ? UI.stateError.opacity(0.28) : UI.controlBorder
        }()

        Button {
            InfoTooltipPanel.shared.dismissAll()
            action()
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                    .fill(bgFill)
                RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(fgColor)
                        .scaleEffect(isActive && !reduceMotion ? 1.06 : 1.0)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : UI.Motion.instant, value: hovered)
            .animation(reduceMotion ? nil : UI.Motion.quick, value: symbol)
            .animation(reduceMotion ? nil : UI.Motion.quick, value: isActive)
            .animation(reduceMotion ? nil : UI.Motion.quick, value: isLoading)
        }
        .buttonStyle(ScalePressButtonStyle())
        .disabled(isLoading)
        .actionTooltip(label, hoverId: id, enabled: !isLoading)
        .accessibilityLabel(label)
    }
}

/// Unified liquid-glass transient status / undo banner with a 5-second visual
/// countdown hairline, top-edge specular rim, optional action pill (`Undo`),
/// and smooth asymmetric slide + fade transitions.
/// A wait that names its work ("Reading battery…"). Shows nothing for the first
/// 2 s, so a quick read never flashes a spinner, then fades in a small spinner
/// and label. It always takes its space, so nothing below jumps when it appears.
public struct LoadingRow: View {
    let work: String
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ work: String) { self.work = work }

    public var body: some View {
        HStack(spacing: UI.spaceSM) {
            ProgressView().controlSize(.small)
            Text(work).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
        }
        .opacity(visible ? 1 : 0)
        .animation(reduceMotion ? nil : UI.Motion.quick, value: visible)
        .accessibilityElement(children: .combine)
        .task {
            try? await Task.sleep(for: .seconds(2))
            visible = true
        }
    }
}

public struct AutoDismissBanner: View {
    let id: String
    let icon: String
    let tint: Color
    let message: String
    var actionTitle: String? = nil
    var actionTooltip: String? = nil
    var durationSeconds: Double = 5.0
    var onAction: (() -> Void)? = nil
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let startDate = Date()

    public init(
        id: String,
        icon: String,
        tint: Color = UI.lokiGreen,
        message: String,
        actionTitle: String? = nil,
        actionTooltip: String? = nil,
        durationSeconds: Double = 5.0,
        onAction: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.id = id
        self.icon = icon
        self.tint = tint
        self.message = message
        self.actionTitle = actionTitle
        self.actionTooltip = actionTooltip
        self.durationSeconds = durationSeconds
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(message)
                .font(UI.bodyMediumFont)
                .foregroundStyle(UI.textPrimary)
            Spacer()
            if let actionTitle, let onAction {
                Button(actionTitle) {
                    onAction()
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip(actionTooltip ?? actionTitle, hoverId: "\(id).action")
            }
            ActionIconButton(
                id: "\(id).dismiss",
                symbol: "xmark",
                label: "Dismiss notification"
            ) {
                onDismiss()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(shape.fill(self.tint.opacity(0.08)))
        .background(shape.fill(UI.surfaceRaised))
        .overlay(alignment: .bottomLeading) {
            if !reduceMotion && durationSeconds > 0 {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let elapsed = context.date.timeIntervalSince(startDate)
                    let remaining = max(0.0, min(1.0, 1.0 - (elapsed / durationSeconds)))
                    GeometryReader { geo in
                        Rectangle()
                            .fill(self.tint.opacity(0.55))
                            .frame(width: geo.size.width * remaining, height: 1.5)
                    }
                    .frame(height: 1.5)
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(self.tint.opacity(0.28), lineWidth: 1)
        )
        .overlay(alignment: .top) {
            shape.strokeBorder(
                LinearGradient(
                    colors: [UI.rimTop, .clear],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        }
        .transition(
            .asymmetric(
                insertion: .move(edge: .top).combined(with: .opacity),
                removal: .opacity.combined(with: .scale(scale: 0.98))
            )
        )
    }
}

/// Two-step inline delete confirmation button: renders a quiet `ActionIconButton`
/// at rest (highlighting red with a tooltip on hover), and when clicked smoothly
/// morphs into `[Delete] [Cancel]` pills in place so no item is ever deleted by accident.
public struct InlineConfirmDeleteButton: View {
    let id: String
    var symbol: String = "xmark"
    var tooltip: String = "Delete"
    var confirmLabel: String = "Delete"
    var confirmTooltip: String = "Confirm delete"
    let onConfirm: () -> Void

    @Bindable private var feedback = ActionFeedbackStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        id: String,
        symbol: String = "xmark",
        tooltip: String = "Delete",
        confirmLabel: String = "Delete",
        confirmTooltip: String = "Confirm delete",
        onConfirm: @escaping () -> Void
    ) {
        self.id = id
        self.symbol = symbol
        self.tooltip = tooltip
        self.confirmLabel = confirmLabel
        self.confirmTooltip = confirmTooltip
        self.onConfirm = onConfirm
    }

    public var body: some View {
        let confirming = feedback.confirmingKey == id
        HStack(spacing: 4) {
            if confirming {
                Button(confirmLabel) {
                    InfoTooltipPanel.shared.dismissAll()
                    withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                        feedback.cancelConfirm(id)
                        onConfirm()
                    }
                }
                .buttonStyle(PanelButtonStyle(isDestructive: true))
                .actionTooltip(confirmTooltip, hoverId: "\(id).confirm")
                .accessibilityLabel(confirmTooltip)
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .trailing)))

                Button("Cancel") {
                    InfoTooltipPanel.shared.dismissAll()
                    withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                        feedback.cancelConfirm(id)
                    }
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Cancel", hoverId: "\(id).cancel")
                .accessibilityLabel("Cancel delete")
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .trailing)))
            } else {
                ActionIconButton(
                    id: id,
                    symbol: symbol,
                    label: tooltip,
                    isDestructive: true
                ) {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.0)) {
                        feedback.requestConfirm(id)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.0), value: confirming)
    }
}

/// Tooltip badge (`ⓘ`) that opens a non-activating floating bubble after a deliberate hover.
public struct InfoBadge: View {
    let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 12, weight: .regular))
            .foregroundStyle(UI.textTertiary)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
            .overlay(InfoHoverOverlay(text: text, hoverId: nil, enabled: true))
            .accessibilityLabel("Info: \(text)")
    }
}

private struct InfoHoverOverlay: NSViewRepresentable {
    let text: String
    var hoverId: String? = nil
    var enabled: Bool = true
    var placement: TooltipPlacement = .top

    func makeNSView(context: Context) -> InfoHoverNSView {
        let view = InfoHoverNSView()
        view.infoText = text
        view.hoverId = hoverId
        view.enabled = enabled
        view.placement = placement
        view.installTrackingArea()
        return view
    }

    func updateNSView(_ nsView: InfoHoverNSView, context: Context) {
        let changed = nsView.infoText != text || nsView.hoverId != hoverId
            || nsView.enabled != enabled || nsView.placement != placement
        let previousHoverId = nsView.hoverId
        if changed { nsView.configurationWillChange(previousHoverId: previousHoverId) }
        nsView.infoText = text
        nsView.hoverId = hoverId
        nsView.enabled = enabled
        nsView.placement = placement
    }
}

private final class InfoHoverNSView: NSView {
    var infoText: String = ""
    var hoverId: String? = nil
    var enabled: Bool = true
    var placement: TooltipPlacement = .top
    private var trackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        installTrackingArea()
    }

    func installTrackingArea() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard enabled else { return }
        let text = infoText
        let hid = hoverId
        let place = placement
        MainActor.assumeIsolated {
            if let hid {
                ActionFeedbackStore.shared.hoveredKey = hid
            }
            InfoTooltipPanel.shared.show(text: text, from: self, placement: place)
        }
    }

    func configurationWillChange(previousHoverId: String?) {
        MainActor.assumeIsolated {
            if let previousHoverId, ActionFeedbackStore.shared.hoveredKey == previousHoverId {
                ActionFeedbackStore.shared.hoveredKey = nil
            }
            InfoTooltipPanel.shared.hide(from: self)
        }
    }

    override func mouseExited(with event: NSEvent) {
        let hid = hoverId
        MainActor.assumeIsolated {
            if let hid, ActionFeedbackStore.shared.hoveredKey == hid {
                ActionFeedbackStore.shared.hoveredKey = nil
            }
            InfoTooltipPanel.shared.hide(from: self)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            let hid = hoverId
            MainActor.assumeIsolated {
                if let hid, ActionFeedbackStore.shared.hoveredKey == hid {
                    ActionFeedbackStore.shared.hoveredKey = nil
                }
                InfoTooltipPanel.shared.hide(from: self)
            }
        }
    }
}

@MainActor
public final class InfoTooltipPanel {
    public static let shared = InfoTooltipPanel()
    private static let hoverDelay: TimeInterval = 0.7
    private var bubbleHost: TooltipHostingView?
    private weak var activeOwner: NSView?
    private weak var ownerWindow: NSWindow?
    private var showWorkItem: DispatchWorkItem?
    private var clickMonitors: [Any] = []
    private var lifecycleObservers: [NSObjectProtocol] = []

    public func show(text: String, from anchorView: NSView, placement: TooltipPlacement = .top) {
        showWorkItem?.cancel()
        guard !text.isEmpty, let window = anchorView.window else {
            dismissAll()
            return
        }
        activeOwner = anchorView
        ownerWindow = window
        installClickMonitorsIfNeeded()
        installLifecycleObservers(for: window)
        bubbleHost?.removeFromSuperview()
        bubbleHost = nil
        let work = DispatchWorkItem { [weak self, weak anchorView, weak window] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let anchorView, let window,
                      self.activeOwner === anchorView, self.ownerWindow === window,
                      self.isEligible(anchorView, in: window) else {
                    self.dismissAll()
                    return
                }
                self.presentNow(text: text, from: anchorView, placement: placement, animateEntrance: true)
            }
        }
        showWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    }

    private func presentNow(text: String, from anchorView: NSView, placement: TooltipPlacement, animateEntrance: Bool) {
        guard let window = anchorView.window, ownerWindow === window,
              let contentView = window.contentView, isEligible(anchorView, in: window) else {
            dismissAll()
            return
        }
        // NSHostingView reconciles its own subviews and can discard an
        // unmanaged bubble. Mount above it in the same window's AppKit frame.
        let container = contentView.superview ?? contentView
        let appearance = MainWindowModel.shared.appearance
        let scheme: ColorScheme? = appearance == .light ? .light : (appearance == .dark ? .dark : nil)
        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let singleLineWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let isCompact = singleLineWidth <= 240 && !text.contains("\n")
        let textWidth: CGFloat? = isCompact ? nil : min(240, max(140, singleLineWidth + 8))

        let hosting = TooltipHostingView(rootView: AnyView(
            InfoTooltipBubble(text: text, textWidth: textWidth, isCompact: isCompact)
                .preferredColorScheme(scheme)
        ))
        hosting.appearance = appearance.nsAppearance
        hosting.setAccessibilityElement(false)
        hosting.setAccessibilityChildren([])
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        let anchorRect = anchorView.convert(anchorView.bounds, to: container)
        let available = container.bounds.insetBy(dx: 8, dy: 8)
        let size = NSSize(
            width: min(max(36, fitting.width), max(1, available.width)),
            height: min(max(26, fitting.height), max(1, available.height))
        )
        hosting.frame = NSRect(origin: .zero, size: size)

        var x: CGFloat
        var y: CGFloat
        switch placement {
        case .trailing:
            x = round(anchorRect.maxX + 6)
            if x + size.width > available.maxX {
                x = round(anchorRect.midX - size.width / 2)
            }
            y = round(anchorRect.midY - size.height / 2)
        case .top:
            x = round(anchorRect.midX - size.width / 2)
            if container.isFlipped {
                y = round(anchorRect.minY - size.height - 3)
                if y < available.minY { y = round(anchorRect.maxY + 3) }
            } else {
                y = round(anchorRect.maxY + 3)
                if y + size.height > available.maxY {
                    y = round(anchorRect.minY - size.height - 3)
                }
            }
        }
        x = max(available.minX, min(x, available.maxX - size.width))
        y = max(available.minY, min(y, available.maxY - size.height))
        let targetFrame = NSRect(x: x, y: y, width: size.width, height: size.height)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animateEntrance && !reduceMotion {
            hosting.alphaValue = 0
            let startFrame = placement == .trailing
                ? targetFrame.offsetBy(dx: -3, dy: 0)
                : targetFrame.offsetBy(dx: 0, dy: -2)
            hosting.frame = startFrame
            container.addSubview(hosting, positioned: .above, relativeTo: nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                hosting.animator().alphaValue = 1
                hosting.animator().frame = targetFrame
            }
        } else {
            hosting.alphaValue = 1
            hosting.frame = targetFrame
            container.addSubview(hosting, positioned: .above, relativeTo: nil)
        }
        bubbleHost = hosting
    }

    public func hide(from owner: NSView) {
        guard activeOwner === owner else { return }
        dismissAll()
    }

    public func dismissAll() {
        showWorkItem?.cancel()
        showWorkItem = nil
        activeOwner = nil
        ownerWindow = nil
        bubbleHost?.removeFromSuperview()
        bubbleHost = nil
        removeClickMonitors()
        removeLifecycleObservers()
    }

    private func installClickMonitorsIfNeeded() {
        guard clickMonitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            Task { @MainActor in self?.dismissAll() }
        }) {
            clickMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            Task { @MainActor in self?.dismissAll() }
            return event
        }) {
            clickMonitors.append(local)
        }
    }

    private func removeClickMonitors() {
        for monitor in clickMonitors { NSEvent.removeMonitor(monitor) }
        clickMonitors.removeAll()
    }

    private func installLifecycleObservers(for window: NSWindow) {
        removeLifecycleObservers()
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            lifecycleObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismissAll() }
            })
        }
        lifecycleObservers.append(center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                if window?.occlusionState.contains(.visible) != true { self?.dismissAll() }
            }
        })
        lifecycleObservers.append(center.addObserver(
            forName: NSApplication.didHideNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissAll() }
        })
        lifecycleObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissAll() }
        })
        lifecycleObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                // Nonactivating popovers intentionally remain over the host app.
                if !(window is NSPanel) { self.dismissAll() }
            }
        })
    }

    private func removeLifecycleObservers() {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        lifecycleObservers.removeAll()
    }

    private func isEligible(_ anchor: NSView, in window: NSWindow) -> Bool {
        guard anchor.window === window, anchor.superview != nil,
              window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible) else { return false }
        if !(window is NSPanel), !NSApp.isActive { return false }
        let screenPoint = NSEvent.mouseLocation
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let localPoint = anchor.convert(windowPoint, from: nil)
        guard anchor.bounds.contains(localPoint) else { return false }
        return NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber
    }
}

private final class TooltipHostingView: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct InfoTooltipBubble: View {
    let text: String
    let textWidth: CGFloat?
    var isCompact: Bool = true

    var body: some View {
        Group {
            if isCompact {
                Text(text)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(UI.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
            } else {
                Text(text)
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textPrimary)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: textWidth, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.vertical, UI.spaceSM)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: isCompact ? 7 : 9, style: .continuous)
                .fill(UI.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: isCompact ? 7 : 9, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [UI.rimTop, UI.controlBorder], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
        )
        .padding(3)
    }
}
