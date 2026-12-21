import AppKit
import Darwin
import Foundation
import SwiftUI

/// Menu bar popover with activity, Keep Awake, system readings, and a compact module row.
/// Tiles open their pages. Keep Awake also has a switch and duration menu.
public struct MenuBarCommandCenterView: View {
    var onOpenDashboard: (MainSection) -> Void
    var onOpenRephraseCard: () -> Void
    var onQuit: () -> Void

    private var engine = EngineStatus.shared
    @Bindable private var windowModel = MainWindowModel.shared
    @Bindable private var stats = SystemStatsService.shared
    private static let googleIcon = (Bundle.main.url(forResource: "GoogleG", withExtension: "png")
        ?? Bundle.module.url(forResource: "GoogleG", withExtension: "png")).flatMap(NSImage.init(contentsOf:))

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Pop.paneRadius, style: .continuous)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Button { onOpenDashboard(.home) } label: {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 25, height: 25)
                        .clipShape(RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(PopPressStyle())
                .actionTooltip("Open Loki", placement: .trailing)
                .accessibilityLabel("Open Loki")
                .padding(.top, UI.spaceSM)
                PopoverTabRail(
                    selection: $stats.selectedPopoverTab,
                    portsCount: stats.listeningPorts.count,
                    orphansCount: stats.orphanedProcesses.count,
                    agentsCount: stats.activeAgents.count
                )
                PopIconButton(symbol: windowModel.appearance == .light ? "moon" : "sun.max",
                              help: "Switch to \(windowModel.appearance == .light ? "dark" : "light") appearance") {
                    windowModel.appearance = (windowModel.appearance == .light) ? .dark : .light
                }
                PopIconButton(symbol: "slider.horizontal.3", help: "Settings") { onOpenDashboard(.settings) }
                    .padding(.bottom, UI.spaceSM)
            }
            .background(UI.sidebarBackground)
            Rectangle().fill(Pop.line).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                header
                tabContent
                    .frame(height: 350, alignment: .top)
                footer
            }
            .padding(UI.spaceMD)
            .frame(width: 600)
        }
        .fixedSize()
        .background(Pop.pane)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Pop.line, lineWidth: 1))
        .foregroundStyle(Pop.ink)
        .focusEffectDisabled()
        .preferredColorScheme(windowModel.appearance.colorScheme)
        .onAppear {
            windowModel.syncFromController()
            Task { await engine.refresh() }
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch stats.selectedPopoverTab {
        case .overview:
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    SystemStatsTile(onOpen: { onOpenDashboard(.stats) })
                    VStack(spacing: 7) {
                        Button { stats.selectedPopoverTab = .power } label: {
                            PopoverBatteryGauge(battery: stats.powerDetails)
                        }
                        .buttonStyle(PopPressStyle())
                        .actionTooltip("Show power readings")
                        .accessibilityHint("Shows power readings")
                        KeepAwakeStatusTile(onOpen: onOpenDashboard)
                            .frame(height: 82)
                    }
                    .frame(width: 303)
                }
                .frame(height: 198)
                ToolRow(onOpen: onOpenDashboard)
                    .frame(height: 57)
                StatusModuleRow(onOpen: onOpenDashboard)
                    .frame(height: 75)
            }
        case .power:
            PowerPopoverView(battery: stats.powerDetails, sensorTemperature: stats.thermal?.batterySensorCelsius,
                             drawHistory: stats.popoverPowerHistory)
        case .thermals:
            PopoverThermalsTab(onOpenFanSettings: openThermalSettings)
        case .ports:
            PopoverPortsTab()
        case .dev:
            PopoverDevTab()
        }
    }

    private func openThermalSettings() {
        stats.selectedPageTab = .thermalsPower
        onOpenDashboard(.stats)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(stats.selectedPopoverTab.title)
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 6)
            switch stats.selectedPopoverTab {
            case .overview: EmptyView()
            case .power: detailLink("Battery details") { onOpenDashboard(.power) }
            case .thermals:
                detailLink("Thermals and power", action: openThermalSettings)
            case .ports:
                detailLink("Port inspector") {
                    stats.selectedPageTab = .ports
                    onOpenDashboard(.stats)
                }
            case .dev:
                detailLink("Dev Monitor details") {
                    stats.selectedDevMonitorTab = .all
                    onOpenDashboard(.devMonitor)
                }
            }
            if let version = UpdateChecker.shared.availableVersion {
                let ready = UpdateChecker.shared.isReadyToInstall
                PopTextButton(title: ready ? "Restart to update" : "Update to \(version)",
                              symbol: "arrow.down.circle.fill", weight: .medium, color: UI.lokiGreen,
                              help: ready ? "Loki \(version) is downloaded. Install it and reopen Loki"
                                          : "Loki \(version) is available. See what is new, then download and install it") {
                    MenuBarCommandCenterController.shared.hide()
                    UpdateChecker.shared.update()
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                let seconds = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
                let uptime = SystemStatsFormatting.formatUptime(seconds)
                Label("Up \(uptime)", systemImage: "clock")
                    .font(UI.secondaryFont)
                    .monospacedDigit()
                    .foregroundStyle(Pop.dim)
                    .accessibilityLabel("Mac uptime since last restart")
                    .accessibilityValue(uptime)
            }
        }
        .frame(height: 28)
        .padding(.horizontal, UI.spaceSM)
        .padding(.top, UI.spaceXS)
        .padding(.bottom, UI.spaceMD)
    }

    private func detailLink(_ title: String, action: @escaping () -> Void) -> some View {
        PopTextButton(title: title, symbol: "arrow.up.right", color: Pop.dim,
                      help: "Open \(title) in the Loki window", action: action)
    }

    private var engineStatus: some View {
        Button { onOpenDashboard(.models) } label: {
            HStack(spacing: 6) {
                Circle().fill(engineColor).frame(width: 6, height: 6)
                if ModelManager.shared.activeModelId.hasPrefix("mlx-community/gemma-"),
                   let icon = Self.googleIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 12, height: 12)
                        .accessibilityHidden(true)
                }
                Text(engineLine)
                    .font(UI.secondaryFont)
                    .foregroundStyle(engine.isProblem ? Pop.attn : Pop.dim)
                    .lineLimit(1)
                if engine.isWaking { ProgressView().controlSize(.mini) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PopPressStyle())
        .actionTooltip("Open Models")
    }

    /// Ready green · waking amber · resting/off grey · offline orange.
    private var engineColor: Color {
        if engine.isWaking { return Pop.awake }
        if engine.isOnline { return Pop.clip }
        return engine.isProblem ? Pop.attn : Pop.dim
    }

    /// The engine in words.
    private var engineLine: String {
        let model = engine.shortModelName
        if engine.isWaking { return "Waking \(model)" }
        if engine.isOnline { return "\(model) is ready" }
        if engine.isAsleep { return "\(model) is resting" }
        return engine.isStoppedByChoice ? "\(model) is off" : "\(model) is offline"
    }

    private var footer: some View {
        let permissions = PermissionsModel.shared
        let required = permissions.requiredPermissionCount
        let granted = permissions.requiredGrantedCount
        let needed = required - granted
        return VStack(spacing: 0) {
            Rectangle().fill(Pop.line).frame(height: 1)
                .padding(.top, UI.spaceMD)
            HStack(spacing: 4) {
                engineStatus
                PopTextButton(title: "Open Loki", symbol: "arrow.up.right", weight: .medium,
                              color: Pop.ink, help: "Open the Loki Dashboard") { onOpenDashboard(.home) }
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                PopTextButton(title: needed > 0 ? "Permissions · \(needed) needed" : "Permissions",
                              symbol: needed > 0 ? "exclamationmark.triangle" : "checkmark.shield",
                              color: needed > 0 ? Pop.attn : Pop.dim, help: "Open Permissions") { onOpenDashboard(.permissions) }
                    .accessibilityValue("\(granted) of \(required) granted")
                    .accessibilityRemoveTraits(.isSelected)
                if RedactService.shared.isEnabled {
                    PopTextButton(title: "\(RedactService.shared.hiddenLastDay) hidden", symbol: "eye.slash", color: Pop.dim,
                                  help: "Secrets Redact hid from Claude Code and Codex in the last 24 hours") { onOpenDashboard(.redact) }
                }
                Rectangle().fill(Pop.line).frame(width: 1, height: 16).padding(.horizontal, 6)
                PopIconButton(symbol: "power", help: "Quit Loki", hoverColor: Pop.attn) { onQuit() }
            }
            .padding(.horizontal, UI.spaceXS)
            .padding(.top, UI.spaceSM)
        }
    }
}

// MARK: - Palette and surfaces

/// Shared window colors with distinct signals for power, temperature, and activity.
enum Pop {
    static let pane = UI.panelFill
    static let tile = UI.tileFill
    static let inset = UI.surfaceInset
    static let hover = UI.surfaceRaised
    static let line = UI.cardBorder
    static let ink = UI.textPrimary
    static let dim = UI.textMuted
    static let chip = UI.insetFill
    static let cup = UI.adaptiveColor(0x414653, 0xD4D4D4)
    static let attn = UI.adaptiveColor(0xFF8F3F, 0xC2410C)
    static let stats = UI.adaptiveColor(0x7AA7FF, 0x2563EB)
    static let voice = UI.adaptiveColor(0xFF6B8B, 0xDB2F5F)
    static let awake = UI.adaptiveColor(0xF0B43C, 0x8B5900)
    static let clip = UI.adaptiveColor(0x4FD18B, 0x14764C)
    static let selectionInk = UI.adaptiveColor(0x85E4B1, 0x186642)
    static let tileRadius: CGFloat = 16
    static let paneRadius: CGFloat = 14
}

/// Press sinks to 98% (feedback on press, no overshoot).
struct PopPressStyle: ButtonStyle {
    var showsFocusCue = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(alignment: .bottom) {
                if showsFocusCue { ButtonFocusCue() }
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : UI.Motion.instant, value: configuration.isPressed)
            .pointerCursor()
    }
}

/// A card or flat launcher that opens a page.
struct PopTile<Content: View>: View {
    enum Surface { case card, flat, inset }

    var help: String
    var spoken: String? = nil
    var tint: Color? = nil
    var surface: Surface = .card
    var action: () -> Void
    @ViewBuilder var content: Content
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: surface == .card ? Pop.tileRadius : 8, style: .continuous)
        let background: Color = switch surface {
        case .card: hovering ? Pop.hover : Pop.tile
        case .flat: hovering ? Pop.chip : .clear
        case .inset: hovering ? Pop.hover : Pop.inset
        }
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background {
                    shape.fill(background)
                    if let tint { shape.fill(tint.opacity(hovering ? 0.12 : 0.08)) }
                }
                .overlay(shape.strokeBorder(surface == .flat ? Color.clear : Pop.line, lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(PopPressStyle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : UI.Motion.quick, value: hovering)
        .actionTooltip(help)
        .modifier(SpokenLabel(text: spoken))
    }
}

private struct SpokenLabel: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        if let text { content.accessibilityLabel(text) } else { content }
    }
}

private struct PopTextButton: View {
    let title: String
    var symbol: String? = nil
    var weight: Font.Weight = .regular
    let color: Color
    let help: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 12)) }
                Text(title).font(.system(size: 13, weight: weight))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous).fill(hovering ? Pop.chip : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PopPressStyle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : UI.Motion.quick, value: hovering)
        .actionTooltip(help)
    }
}

private struct PopIconButton: View {
    let symbol: String
    let help: String
    var hoverColor: Color? = nil
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(hovering ? (hoverColor ?? Pop.ink) : Pop.dim)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous).fill(hovering ? Pop.chip : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PopPressStyle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : UI.Motion.quick, value: hovering)
        .actionTooltip(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Keep Awake

/// Keep Awake: the cup is the state (full, draining over a timed session,
/// empty when off), the menu under the title names and changes the mode, the
/// switch turns it on or off. Anywhere else on the tile opens its page.
struct KeepAwakeStatusTile: View {
    var onOpen: (MainSection) -> Void
    @Bindable private var caffeinate = CaffeinateService.shared

    var body: some View {
        ZStack(alignment: .topLeading) {
            // The page opener sits underneath, so the menu and switch stay their own controls.
            PopTile(help: caffeinate.isActive && caffeinate.preventDisplaySleep ? "Open Keep Awake · Display stays awake" : "Open Keep Awake", spoken: spokenSummary,
                    tint: caffeinate.isActive ? Pop.awake : nil, surface: .flat, action: { onOpen(.caffeinate) }) { Color.clear }
            HStack(spacing: 10) {
                PopCup(level: caffeinate.isActive ? CoffeeCup.level(for: caffeinate) : 0, isOn: caffeinate.isActive)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text("Keep Awake").font(.system(size: 14, weight: .semibold))
                        if caffeinate.isActive && caffeinate.preventDisplaySleep {
                            Image(systemName: "display").font(.caption).foregroundStyle(Pop.dim)
                                .accessibilityHidden(true)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .allowsHitTesting(false)
                    if let waiting = caffeinate.waitingText {
                        AgentNeedsYouBadge(text: waiting).allowsHitTesting(false)
                    } else {
                        figure.allowsHitTesting(false)
                    }
                    CaffeinateDurationMenu(title: caffeinate.isActive ? caffeinate.tileText : "Start session")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                Toggle("Keep Awake", isOn: Binding(get: { caffeinate.isActive }, set: { caffeinate.setActive($0) }))
                    // Loki's own switch keeps its amber when the window isn't key; the system switch turned grey.
                    .labelsHidden().toggleStyle(LokiSwitchToggleStyle(tint: Pop.awake))
                    .actionTooltip("Turn Keep Awake on or off")
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, UI.compactCardHorizontalInset)
            .frame(maxHeight: .infinity, alignment: .center)
        }
    }

    private var spokenSummary: String {
        let state = "Keep Awake, \(caffeinate.isActive ? caffeinate.tileText : "off")"
        let display = caffeinate.isActive && caffeinate.preventDisplaySleep ? "Display stays awake" : nil
        return [state, display, caffeinate.waitingText].compactMap { $0 }.joined(separator: " · ")
    }

    /// The number that matters for the mode: time left on a timed session,
    /// time so far otherwise (once there's a minute to show).
    @ViewBuilder private var figure: some View {
        let now = caffeinate.updatedAt
        if caffeinate.isActive, let session = caffeinate.session {
            if let end = session.endDate {
                figureLine(Self.duration(end.timeIntervalSince(now)), "left")
            } else {
                let elapsed = now.timeIntervalSince(session.startedAt)
                if elapsed < 60 {
                    caption("Just turned on")
                } else {
                    let duration = Self.duration(elapsed)
                    ViewThatFits(in: .horizontal) {
                        figureLine(duration, "so far")
                        figureValue(duration)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(duration) so far")
                }
            }
        } else {
            caption(caffeinate.isActive ? "Held by a rule" : "Off")
        }
    }

    private func figureLine(_ value: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            figureValue(value)
            Text(unit)
                .font(UI.bodyFont)
                .foregroundStyle(Pop.dim)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func figureValue(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 17, weight: .semibold).monospacedDigit())
            .contentTransition(.numericText())
            .fixedSize(horizontal: true, vertical: false)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(UI.bodyFont).foregroundStyle(Pop.dim)
    }

    /// "41 min", "6h 45m": whole minutes, rounded up so a session never reads 0 while it runs.
    nonisolated static func duration(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((interval / 60).rounded(.up)))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60)h \(String(format: "%02d", minutes % 60))m"
    }
}

/// "Claude Code needs you": a calm amber line while an AI agent waits on a
/// question or an approval. Shape (the raised hand) and words carry it, not
/// colour alone.
struct AgentNeedsYouBadge: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    private var adaptiveTint: Color {
        colorScheme == .dark
            ? Color(red: 0.941, green: 0.706, blue: 0.235)   // #F0B43C on dark
            : Color(red: 0.565, green: 0.333, blue: 0.0)     // #905500 (>= 5.5:1 on light)
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(adaptiveTint)      // the raised hand and amber words carry it; no capsule
        .help(text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// The cup: grey body, amber coffee at `level`, steam while it's on.
private struct PopCup: View {
    let level: Double
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            let k = g.size.width / 64
            ZStack(alignment: .topLeading) {
                if isOn { PopSteam(scale: k) }
                PopCupBody(k: k).fill(Pop.cup)
                Rectangle().fill(Pop.awake)
                    .overlay(alignment: .top) { Rectangle().fill(Color(red: 0.42, green: 0.26, blue: 0.06)).frame(height: 3 * k) }
                    .frame(height: 28 * k * level)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .frame(height: 56 * k, alignment: .bottom)
                    .clipShape(PopCupBody(k: k))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.5), value: isOn)
                Path { p in
                    p.move(to: CGPoint(x: 50 * k, y: 33 * k))
                    p.addLine(to: CGPoint(x: 53 * k, y: 33 * k))
                    p.addArc(center: CGPoint(x: 53 * k, y: 39 * k), radius: 6 * k, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                    p.addLine(to: CGPoint(x: 49 * k, y: 45 * k))
                }
                .stroke(isOn ? Pop.awake : Pop.cup, lineWidth: 4 * k)
            }
        }
    }
}

/// Cup outline: M12 28 h38 v14 a14 14 0 0 1 -14 14 h-10 a14 14 0 0 1 -14 -14z (64 pt box).
private struct PopCupBody: Shape {
    let k: CGFloat
    func path(in _: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 12 * k, y: 28 * k))
        p.addLine(to: CGPoint(x: 50 * k, y: 28 * k))
        p.addLine(to: CGPoint(x: 50 * k, y: 42 * k))
        p.addArc(center: CGPoint(x: 36 * k, y: 42 * k), radius: 14 * k, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: 26 * k, y: 56 * k))
        p.addArc(center: CGPoint(x: 26 * k, y: 42 * k), radius: 14 * k, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Three static wisps keep the cup readable without a per-frame SwiftUI redraw.
private struct PopSteam: View {
    let scale: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<3, id: \.self) { i in
                let x = [22.0, 31.0, 40.0][i] * scale
                Path { p in
                    p.move(to: CGPoint(x: x, y: 22 * scale))
                    p.addCurve(to: CGPoint(x: x, y: 8 * scale), control1: CGPoint(x: x - 4 * scale, y: 17 * scale),
                               control2: CGPoint(x: x + 4 * scale, y: 14 * scale))
                }
                .stroke(Pop.dim, style: StrokeStyle(lineWidth: 2.4 * scale, lineCap: .round))
                .offset(y: 2 * scale)
                .opacity(0.8)
            }
        }
    }
}

// MARK: - Modules

/// Module shortcuts show their configured key and current status.
private struct StatusModuleRow: View {
    var onOpen: (MainSection) -> Void
    @Bindable private var windowModel = MainWindowModel.shared
    @Bindable private var stt = SpeechToTextService.shared
    @Bindable private var shortcuts = ShortcutStore.shared
    @Bindable private var clipboard = ClipboardService.shared
    @Bindable private var windows = WindowSnapService.shared
    @Bindable private var prompts = PromptStore.shared

    var body: some View {
        HStack(spacing: 4) {
            let writingNeedsAccess = windowModel.writingEnabled && !windowModel.accessibilityTrusted
            ModuleTile(
                section: .writing,
                detail: writingNeedsAccess ? "Needs access"
                    : gestureDetail(windowModel.writingEnabled, key: shortcuts.writingGestureKey, verb: "Tap"),
                isOn: windowModel.writingEnabled, accent: writingNeedsAccess ? Pop.attn : nil,
                onOpen: onOpen
            )

            let micBlocked = stt.isEnabled && !stt.microphoneAuthorized
            ModuleTile(
                section: .voice,
                detail: stt.isRecording ? (stt.partialTranscript.isEmpty ? "Listening…" : stt.partialTranscript)
                    : (micBlocked ? "Needs access" : gestureDetail(stt.isEnabled, key: shortcuts.voiceGestureKey, verb: "Hold")),
                isOn: stt.isEnabled, accent: micBlocked ? Pop.attn : (stt.isRecording ? Pop.voice : nil),
                isLive: stt.isRecording, onOpen: onOpen
            )

            let saved = clipboard.items.count
            ModuleTile(
                section: .clipboard,
                detail: !clipboard.isEnabled ? "Off" : clipboard.isPaused ? "Paused · \(saved)" : saved == 0 ? "Nothing yet" : "\(saved) saved",
                key: shortcuts.activeCombo(.clipboard)?.display, isOn: clipboard.isEnabled && !clipboard.isPaused,
                onOpen: onOpen
            )

            let picker = shortcuts.activeCombo(.windowPicker)?.display
            ModuleTile(
                section: .windows,
                detail: windowsDetail,
                key: picker, isOn: windows.isEnabled, onOpen: onOpen
            )

            ModuleTile(
                section: .prompts,
                detail: prompts.isEnabled ? "\(prompts.prompts.count) saved" : "Off · \(prompts.prompts.count) saved",
                key: shortcuts.activeCombo(.prompts)?.display, isOn: prompts.isEnabled,
                onOpen: onOpen
            )
        }
    }

    private var windowsDetail: String {
        guard windows.isEnabled else { return "Off" }
        guard windows.dragToSnapEnabled else { return "Drag off" }
        switch windows.dragSnapModifier {
        case .none: return "Edge drag"
        case .option: return "⌥ + drag"
        case .control: return "⌃ + drag"
        case .command: return "⌘ + drag"
        }
    }

    private func gestureDetail(_ on: Bool, key: ModifierTriggerKey, verb: String) -> String {
        guard on else { return "Off" }
        guard shortcuts.rightOptionEnabled, key != .off else { return "Gesture off" }
        return "\(verb) \(key.label)"
    }
}

private struct ModuleTile: View {
    let section: MainSection
    let detail: String
    var key: String? = nil
    let isOn: Bool
    var accent: Color? = nil
    var isLive = false
    var onOpen: (MainSection) -> Void

    var body: some View {
        let title = section.title
        let status = isOn && accent == nil ? "on, " : ""
        PopTile(help: "Open \(title)", spoken: "\(title), \(status)\(detail)\(key.map { ", \($0)" } ?? "")",
                surface: .flat, action: { onOpen(section) }) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 3) {
                    Image(systemName: section.symbolName)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(accent ?? (isOn ? Pop.selectionInk : Pop.dim))
                        .accessibilityHidden(true)
                    if let key {
                        Spacer(minLength: 0)
                        Text(key)
                            .font(UI.captionFont.monospaced())
                            .foregroundStyle(Pop.dim)
                            .lineLimit(1)
                            .padding(.horizontal, UI.spaceXS)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Pop.chip))
                    }
                }
                .frame(height: 20)
                Text(title)
                    .font(UI.cardTitleFont)
                    .foregroundStyle(isOn ? Pop.ink : Pop.dim)
                Text(detail)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(accent ?? Pop.dim)
                    .lineLimit(1)
                    .truncationMode(isLive ? .head : .tail)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, UI.spaceSM)
        }
    }
}

// MARK: - System row

/// History, installed apps and disk share a single utility strip.
private struct ToolRow: View {
    var onOpen: (MainSection) -> Void
    @Bindable private var cleaner = AppCleanerService.shared
    @Bindable private var disk = DiskAnalyzerService.shared

    var body: some View {
        HStack(spacing: 0) {
            PopTile(help: "Open writing history", surface: .flat, action: { onOpen(.history) }) {
                ActivityTile()
            }
            .frame(width: 206)
            Divider().padding(.vertical, 9)
            appManagerTile
            Divider().padding(.vertical, 9)
            diskTile
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Pop.tile))
    }

    private var appManagerTile: some View {
        let installedApps = cleaner.installedAppsCount
        return PopTile(help: "Open \(MainSection.cleaner.title)",
                spoken: "\(MainSection.cleaner.title), \(installedApps) apps, \(cleaner.orphanedAppsCount) leftovers",
                surface: .flat, action: { onOpen(.cleaner) }) {
            HStack(spacing: 7) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 18))
                    .foregroundStyle(Pop.dim)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(MainSection.cleaner.title).font(UI.bodyMediumFont)
                    (Text("\(installedApps) apps · ") + Text("\(cleaner.orphanedAppsCount)").fontWeight(.semibold).foregroundStyle(Pop.ink) + Text(" leftovers"))
                        .font(UI.secondaryFont.monospacedDigit())
                        .foregroundStyle(Pop.dim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .padding(.horizontal, 10)
        }
    }

    private var diskTile: some View {
        let gb = 1_000_000_000.0
        let freeGB = Int((Double(disk.freeVolumeBytes) / gb).rounded())
        let totalGB = Int((Double(disk.totalVolumeBytes) / gb).rounded())
        let diskUsed = disk.totalVolumeBytes > 0
            ? max(0, min(1, 1 - Double(disk.freeVolumeBytes) / Double(disk.totalVolumeBytes))) : 0
        let usage = disk.totalVolumeBytes > 0 ? "\(diskUsed.formatted(.percent.precision(.fractionLength(0)))) used" : nil
        let freeSpace = "\(freeGB) GB free"
        let detail = usage.map { "\($0) · \(freeSpace)" } ?? freeSpace

        return PopTile(help: "Open \(MainSection.disk.title)",
                       spoken: "\(MainSection.disk.title), \(freeGB) of \(totalGB) gigabytes free\(usage.map { ", \($0)" } ?? "")",
                       surface: .flat, action: { onOpen(.disk) }) {
            HStack(spacing: 7) {
                ZStack {
                    Image(systemName: "internaldrive").font(.system(size: 11, weight: .medium)).foregroundStyle(Pop.dim)
                    Circle().stroke(Pop.chip, lineWidth: 3)
                    Circle().trim(from: 0, to: max(0.02, diskUsed))
                        .stroke(diskUsed > 0.9 ? Pop.attn : Pop.dim, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(MainSection.disk.title).font(UI.bodyMediumFont).lineLimit(1)
                    Text(detail)
                        .font(UI.secondaryFont.monospacedDigit()).foregroundStyle(Pop.dim).lineLimit(1)
                        .minimumScaleFactor(0.9)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .padding(.horizontal, 10)
        }
    }

}

struct SystemStatsTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var onOpen: () -> Void
    @Bindable private var stats = SystemStatsService.shared

    var body: some View {
        let gb = 1_073_741_824.0
        let memory = stats.memory
        let ramUsed = min(1, memory.usedPercentage / 100)
        let ram = String(format: "%.1f of %.0f GB", Double(memory.usedBytes) / gb, Double(memory.totalBytes) / gb)
        let usedGB = memory.totalBytes > 0 ? String(format: "%.1f", Double(memory.usedBytes) / gb) : "…"
        let totalGB = memory.totalBytes > 0 ? String(format: "/ %.0f GB", Double(memory.totalBytes) / gb) : nil
        let compressed = SystemStatsFormatting.formatBytes(memory.compressedBytes)
        let pressure = memory.pressure
        let pressureColor: Color = switch pressure {
        case .normal, .unavailable: Pop.ink
        case .warning: Pop.attn
        case .critical: UI.stateError
        }
        let cpu = stats.hasCPUSample ? "\(Int(stats.cpu.overallPercent.rounded()))%" : "…"
        let cpuUsed = stats.hasCPUSample ? stats.cpu.overallPercent / 100 : 0
        let swap = stats.hasSwapSample ? memory.swapFormatted : "…"
        let download = stats.hasNetworkSample ? stats.network.downFormatted : "…"
        let upload = stats.hasNetworkSample ? stats.network.upFormatted : "…"
        let networkStatus = stats.hasNetworkSample ? "download \(download), upload \(upload)" : "sampling network"
        let thermal: (label: String, color: Color)? = {
            if let t = stats.thermal {
                var parts = [t.level.title]
                if let temp = t.socTemperatureCelsius { parts.append("\(Int(temp.rounded())) °C") }
                if let rpm = t.primaryFanRPM, rpm > 0 { parts.append("\(String(rpm)) RPM") }
                let color: Color = switch t.level {
                case .cool: Pop.dim
                case .warm: Pop.awake
                case .hot: Pop.attn
                case .throttling: UI.stateError
                }
                return (parts.joined(separator: " · "), color)
            }
            switch stats.popoverThermalState {
            case .serious: return ("Running hot", Pop.attn)
            case .critical: return ("Critical heat", UI.stateError)
            default: return nil
            }
        }()
        let thermalStatus = thermal.map { ", \($0.label)" } ?? ""
        let topApp = stats.popoverTopCPUApp
        let appStatus = topApp.map { ", busiest app \($0)" } ?? ""
        let title = MainSection.stats.title
        let spoken = "\(title), CPU \(stats.hasCPUSample ? cpu : "sampling")\(appStatus), \(ram) RAM used, \(compressed) compressed, memory pressure \(pressure.rawValue), swap \(swap), \(networkStatus)\(thermalStatus)"

        PopTile(help: "Open \(title)", spoken: spoken, surface: .flat, action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Label(title, systemImage: "cpu").font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Pop.dim)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                HStack(alignment: .top, spacing: 14) {
                    meter("CPU", value: cpu, fill: cpuUsed, tint: Pop.stats)
                    meter("Memory", value: usedGB, unit: totalGB, fill: ramUsed, tint: Pop.dim)
                }
                HStack(spacing: 6) {
                    reading("Pressure", value: pressure.rawValue, tint: pressureColor)
                    reading("Compressed", value: compressed, tint: Pop.ink)
                    reading("Swap", value: swap, tint: Pop.ink)
                }
                Spacer(minLength: 0)
                Rectangle().fill(Pop.line).frame(height: 1)
                if let thermal {
                    Label(thermal.label, systemImage: "thermometer.medium")
                        .foregroundStyle(thermal.color)
                }
                if let topApp {
                    HStack(spacing: 4) {
                        Text("Busiest app").foregroundStyle(Pop.dim)
                        Text(topApp).fontWeight(.medium)
                    }
                }
                HStack(spacing: 12) {
                    Label(download, systemImage: "arrow.down")
                    Label(upload, systemImage: "arrow.up")
                }
                .foregroundStyle(Pop.dim)
            }
            .font(.system(size: 11).monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 5)
        }
    }

    private func meter(_ label: String, value: String, unit: String? = nil, fill: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(Pop.dim)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(UI.statFont.monospacedDigit())
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : UI.Motion.quick, value: value)
                if let unit { Text(unit).foregroundStyle(Pop.dim) }
            }
            .minimumScaleFactor(0.8)
            Capsule().fill(Pop.chip)
                .overlay(alignment: .leading) {
                    GeometryReader { geometry in
                        Capsule().fill(tint).frame(width: geometry.size.width * min(1, max(0, fill)))
                    }
                }
                .frame(height: 3)
        }
        .frame(maxWidth: .infinity)
    }

    private func reading(_ label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(Pop.dim)
            Text(value).font(UI.bodyMediumFont.monospacedDigit()).foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
public final class MenuBarCommandCenterController {
    public static let shared = MenuBarCommandCenterController()
    static let focusRailNotification = Notification.Name("com.uday.loki.focusMenuBarRail")

    private var panel: KeyablePanel?
    private weak var statusButtonWindow: NSWindow?
    private var clickMonitors: [Any] = []
    private var workspaceObserver: NSObjectProtocol?
    private var presentationGeneration = 0

    public private(set) var isPresented = false

    private init() {}

    public func syncAppearance(_ appearance: NSAppearance?) {
        panel?.appearance = appearance
    }

    public func toggle(relativeTo statusButton: NSStatusBarButton?, focusRail: Bool = false) {
        if isPresented {
            hide()
        } else {
            show(relativeTo: statusButton, focusRail: focusRail)
        }
    }

    public func show(relativeTo statusButton: NSStatusBarButton?, focusRail: Bool = false) {
        if !isPresented {
            presentationGeneration += 1
            // Each menu-bar invocation starts at the command center overview;
            // tab changes remain intact while this presentation is open.
            SystemStatsService.shared.selectedPopoverTab = .overview
        }
        let panel = makePanelIfNeeded()
        statusButtonWindow = statusButton?.window
        panel.appearance = MainWindowModel.shared.appearance.nsAppearance
        // Exactly the content: a larger frame left a transparent margin that caught clicks.
        let size = (panel.contentView as? MeasuredHostingView)?.measuredSize() ?? CGSize(width: 320, height: 330)

        let origin: CGPoint
        if let buttonWindow = statusButton?.window {
            let buttonFrame = buttonWindow.frame
            guard let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }  // no screen (display reconfiguring): skip, don't crash
            let visible = screen.visibleFrame
            let proposedX = buttonFrame.midX - size.width / 2
            let x = max(visible.minX + 8, min(proposedX, visible.maxX - size.width - 8))
            let y = buttonFrame.minY - size.height - 6
            origin = CGPoint(x: x, y: y)
        } else {
            guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }  // no screen (display reconfiguring): skip, don't crash
            let visible = screen.visibleFrame
            origin = CGPoint(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 8)
        }

        let targetFrame = NSRect(origin: origin, size: size)
        // A background launch can leave Loki hidden even though the menu bar icon is visible.
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()
        } else {
            let startFrame = NSRect(origin: CGPoint(x: origin.x, y: origin.y + 6), size: size)
            panel.alphaValue = 0
            panel.setFrame(startFrame, display: true)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = UI.Motion.enter
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(targetFrame, display: true)
            }
        }
        panel.contentView?.needsLayout = true
        isPresented = true
        if focusRail {
            // The nonactivating panel takes keyboard input without activating Loki.
            panel.makeKey()
            NotificationCenter.default.post(name: Self.focusRailNotification, object: nil)
        }
        installDismissMonitors()
        SystemStatsService.shared.setPopoverVisible(true)
        Task { await CaffeinateService.shared.refreshWaitingAgents() }
    }

    public func hide() {
        guard isPresented else { return }
        isPresented = false
        InfoTooltipPanel.shared.dismissAll()
        removeDismissMonitors()
        SystemStatsService.shared.setPopoverVisible(false)
        guard let panel else { return }
        let generation = presentationGeneration
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            tearDown(panel, generation: generation)
            return
        }
        // Leave faster than we arrive: fade and lift back toward the menu bar.
        let frame = panel.frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = UI.Motion.exit
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(frame.offsetBy(dx: 0, dy: 4), display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor in
                // Reopened mid-exit: show() owns the panel now.
                self?.tearDown(panel, generation: generation)
            }
        }
    }

    private func tearDown(_ panel: KeyablePanel, generation: Int) {
        guard self.panel === panel, presentationGeneration == generation, !isPresented else { return }
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
    }

    private func makePanelIfNeeded() -> KeyablePanel {
        if let panel { return panel }

        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 330),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        // Opening leaves the editor focused. Clicking inside lets the rail and search fields receive keys.
        panel.allowsKeyWindow = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let rootView = MenuBarCommandCenterView(
            onOpenDashboard: { [weak self] section in
                self?.hide()
                AppDelegate.shared?.openMainWindow(section: section)
            },
            onOpenRephraseCard: { [weak self] in
                self?.hide()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    let caret = AccessibilityService.shared.getCaretContext()
                    FloatingPanelController.shared.show(for: caret)
                }
            },
            onQuit: { [weak self] in
                self?.hide()
                NSApplication.shared.terminate(nil)
            }
        )
        let hosting = FirstMouseHostingView(rootView: rootView)
        panel.contentView = hosting

        self.panel = panel
        return panel
    }

    private func isClickInsidePopoverOrStatusItem(_ screenPoint: CGPoint, eventWindow: NSWindow? = nil) -> Bool {
        if let panel, (eventWindow === panel || panel.frame.contains(screenPoint)) {
            return true
        }
        if let statusWin = statusButtonWindow, (eventWindow === statusWin || statusWin.frame.contains(screenPoint)) {
            return true
        }
        return false
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        // 1. Clicks in other applications
        if let globalClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            let mouse = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self, self.isPresented else { return }
                if self.isClickInsidePopoverOrStatusItem(mouse) { return }
                self.hide()
            }
        }) {
            clickMonitors.append(globalClick)
        }
        // 2. Clicks inside Loki's own windows (e.g. MainWindowView behind the popover)
        if let localClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] event in
            let mouse = NSEvent.mouseLocation
            let win = event.window
            MainActor.assumeIsolated {
                guard let self, self.isPresented else { return }
                if self.isClickInsidePopoverOrStatusItem(mouse, eventWindow: win) { return }
                self.hide()
            }
            return event
        }) {
            clickMonitors.append(localClick)
        }
        // 3. Escape key (when Loki is active or when another app is active)
        if let localKey = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in self?.hide() }
                return nil
            }
            return event
        }) {
            clickMonitors.append(localKey)
        }
        if let globalKey = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in self?.hide() }
            }
        }) {
            clickMonitors.append(globalKey)
        }
        // 4. App switch (⌘Tab or Dock click)
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hide()
            }
        }
    }

    private func removeDismissMonitors() {
        for monitor in clickMonitors {
            NSEvent.removeMonitor(monitor)
        }
        clickMonitors.removeAll()
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
    }
}
