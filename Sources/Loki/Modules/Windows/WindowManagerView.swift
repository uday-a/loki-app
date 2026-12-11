import AppKit
import SwiftUI

/// Windows module page: status card, visual layout picker shortcut, window gap,
/// drag-to-snap rules, and Rectangle-style direct per-layout shortcuts.
public struct WindowManagerView: View {
    @Bindable private var windows = WindowSnapService.shared
    @Bindable private var shortcuts = ShortcutStore.shared

    @State private var layoutGroup: WindowLayoutGroup = .halves
    @State private var failedLayout: WindowTileLayout?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct GapChoice: Identifiable {
        let value: Int
        var id: Int { value }
        var title: String { value == 0 ? "0 pt" : "\(value) pt" }
    }

    private static let gapChoices = WindowSnapMath.gapChoices.map(GapChoice.init(value:))

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Windows",
            subtitle: "Snap windows from the keyboard, screen edges, or the picker.",
            tint: UI.windowsAccent,
            trailing: { ModuleSwitch("Windows", isOn: $windows.isEnabled) }
        ) {
            layoutConsole
            layoutShortcutsCard
            gapPalette
            spacingCard
            dragCard
        }
        .alert("Reset all window shortcuts?", isPresented: $windows.isConfirmingResetAll) {
            Button("Reset shortcuts", role: .destructive) { windows.resetAllShortcuts() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This restores all \(WindowTileLayout.allCases.count) direct window tiling shortcuts to their default ⌃⌥ key combinations.")
        }
        .onDisappear {
            WindowLayoutShortcutRecording.stop()
        }
    }

    private var layoutConsole: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                Text("Arrange this window").font(UI.leadFont)
                Spacer(minLength: 6)
                Button("Open picker") { WindowSnapHUDController.shared.show() }
                    .buttonStyle(PanelButtonStyle())
                    .disabled(!windows.isEnabled)
                    .actionTooltip(windows.isEnabled ? "Open the layout picker for the active app" : "Turn on Windows to use the picker")
            }
            Text(windows.isEnabled
                 ? "Choose a layout to move the Loki window. Use the floating picker from another app to arrange its window."
                 : "Turn on Windows to arrange a window.")
                .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            PageTabs(label: "Window layout groups", items: WindowLayoutGroup.allCases,
                     selection: $layoutGroup, title: \.title)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: UI.spaceMD), count: 4), alignment: .leading, spacing: UI.spaceMD) {
                ForEach(WindowTileLayout.layouts(in: layoutGroup)) { layout in
                    Button {
                        let moved = windows.snap(layout, preferredPID: ProcessInfo.processInfo.processIdentifier,
                                                 allowTargetFallback: false, allowCycling: false)
                        failedLayout = moved ? nil : layout
                    } label: {
                        VStack(spacing: 8) {
                            WindowTileDiagram(layout: layout, tint: windows.isEnabled ? UI.windowsAccent : UI.textMuted)
                                .frame(width: 58, height: 34).accessibilityHidden(true)
                            Text(layout.title).font(UI.secondaryFont).foregroundStyle(UI.textPrimary)
                        }
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background {
                            RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous).fill(UI.surfaceInset)
                                .overlay {
                                    if windows.lastSnappedAppName != nil, layout == windows.lastAppliedLayout {
                                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                                            .strokeBorder(UI.windowsAccent, lineWidth: 1.5)
                                    }
                                }
                        }
                    }
                    .buttonStyle(ScalePressButtonStyle()).disabled(!windows.isEnabled)
                    .actionTooltip(windows.isEnabled ? "Apply \(layout.title) to this Loki window" : "Turn on Windows to use layouts")
                }
            }
            if let failedLayout {
                Text("Couldn’t apply \(failedLayout.title) to this window.")
                    .font(UI.secondaryFont).foregroundStyle(UI.stateError)
            } else if let app = windows.lastSnappedAppName {
                Label("Last arranged · \(app) · \(windows.lastAppliedLayout.title)", systemImage: "macwindow")
                    .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            }
        }
        .moduleLead()
    }

    private var gapPalette: some View {
        ModuleSection("Window spacing", symbol: "arrow.left.and.right") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: UI.spaceMD)], spacing: UI.spaceMD) {
                ForEach(Self.gapChoices) { choice in
                    let selected = windows.windowGap == choice.value
                    let previewGap = CGFloat(choice.value) / 3
                    Button {
                        windows.windowGap = choice.value
                    } label: {
                        VStack(spacing: 6) {
                            HStack(spacing: previewGap) {
                                Rectangle().fill(UI.windowsAccent.opacity(0.65))
                                Rectangle().fill(UI.windowsAccent.opacity(0.35))
                            }
                            .padding(previewGap)
                            .frame(width: 48, height: 28)
                            .background(UI.textMuted.opacity(0.15), in: RoundedRectangle(cornerRadius: 2))
                            HStack(spacing: 4) {
                                if selected { Image(systemName: "checkmark") }
                                Text(choice.title)
                            }
                            .font(UI.secondaryFont.monospacedDigit())
                            .foregroundStyle(selected ? UI.windowsAccent : UI.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(UI.spaceMD)
                        .cardSurface(isSelected: selected)
                        .contentShape(Rectangle())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: selected)
                    }
                    .buttonStyle(InteractiveTileButtonStyle())
                    .accessibilityLabel("\(choice.value) point window gap")
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .actionTooltip("Use a \(choice.value) point gap between snapped windows")
                }
            }
        }
    }

    private var spacingCard: some View {
        ModuleDisclosure("Picker and repeat behavior", symbol: "rectangle.split.2x1",
                         summary: shortcuts.activeCombo(.windowPicker)?.display ?? "Picker shortcut off") {
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(
                    icon: "uiwindow.split.2x1",
                    label: "Open window layout picker",
                    info: "Opens a floating visual layout grid where you can press a single key or click a tile."
                ) {
                    ShortcutRecorder(action: .windowPicker)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(
                    icon: "repeat",
                    label: "Cycle 1/2 · 2/3 · 1/3 on repeated Left or Right half",
                    info: "Pressing Left half or Right half repeatedly within 2.5 seconds cycles through half, two-thirds, and one-third widths."
                ) {
                    ModuleSwitch("Cycle widths on repeat", isOn: $windows.cycleSizesOnRepeat)
                }
                PanelDivider(inset: UI.rowLabelInset)
                IconRow(
                    icon: "rectangle.bottomhalf.inset.filled",
                    label: "Show confirmation pill when snapping"
                ) {
                    ModuleSwitch("Show confirmation pill when snapping", isOn: $windows.showFeedbackPill)
                }
            }
        }
    }

    private var dragCard: some View {
        ModuleDisclosure("Drag to snap", symbol: "cursorarrow.motionlines",
                         summary: windows.dragToSnapEnabled ? windows.dragSnapModifier.title : "Off") {
            Text("Drag to the top to maximize, a side for halves, a corner for quarters, or the bottom for thirds.")
                .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                IconRow(
                    icon: "cursorarrow.motionlines",
                    label: "Snap at screen edges"
                ) {
                    ModuleSwitch("Snap windows when dragged to screen edges", isOn: $windows.dragToSnapEnabled)
                }
                if windows.dragToSnapEnabled {
                    PanelDivider(inset: UI.rowLabelInset)
                    IconRow(
                        icon: "command",
                        label: "Drag modifier",
                        info: "Require holding a modifier key while dragging so normal window moves never trigger a snap accidentally."
                    ) {
                        LokiDropdownPill(windows.dragSnapModifier.title) {
                            ForEach(DragSnapModifier.allCases) { modifier in
                                Button { windows.dragSnapModifier = modifier } label: {
                                    if windows.dragSnapModifier == modifier {
                                        Label(modifier.title, systemImage: "checkmark")
                                    } else {
                                        Text(modifier.title)
                                    }
                                }
                            }
                        }
                        .actionTooltip("Choose which modifier to hold while dragging a window")
                    }
                }
            }
        }
    }

    private var layoutShortcutsCard: some View {
        ModuleSection("Layout keymap", symbol: "keyboard") {
            HStack(spacing: UI.spaceMD) {
                Text("Direct shortcuts").font(UI.bodyMediumFont)
                Spacer()
                if windows.directShortcutsEnabled {
                    Button("Reset shortcuts…") { windows.isConfirmingResetAll = true }
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip("Restore all direct layout shortcuts to their defaults")
                }
                ModuleSwitch("Enable direct layout shortcuts", isOn: $windows.directShortcutsEnabled,
                             tooltip: "Enable keyboard shortcuts that apply a layout directly")
            }
            PageTabs(label: "Shortcut groups", items: WindowLayoutGroup.allCases, selection: $layoutGroup, title: \.title)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 236), spacing: UI.spaceMD)], spacing: UI.spaceMD) {
                ForEach(WindowTileLayout.layouts(in: layoutGroup)) { layout in
                    HStack(spacing: 10) {
                        WindowTileDiagram(layout: layout, tint: UI.windowsAccent)
                            .frame(width: 44, height: 30)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(layout.title).font(UI.bodyMediumFont)
                            if windows.directShortcutsEnabled {
                                WindowLayoutShortcutRecorder(layout: layout)
                            } else {
                                Text(windows.display(layout)).font(UI.secondaryFont)
                                    .foregroundStyle(UI.textSecondary)
                                    .accessibilityLabel("Saved shortcut: \(windows.display(layout))")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .padding(UI.spaceMD)
                    .tileSurface()
                }
            }
        }
    }

}

/// Per-layout shortcut recorder used on the Windows module page.
struct WindowLayoutShortcutRecorder: View {
    let layout: WindowTileLayout
    @Bindable private var service = WindowSnapService.shared

    var body: some View {
        let recording = service.recordingLayout == layout
        let isUnset = service.isUnset(layout)

        HStack(spacing: UI.spaceSM) {
            if recording, let message = service.recordingMessage {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(UI.captionFont)
                    Text(message)
                        .font(UI.secondaryFont)
                }
                .foregroundStyle(UI.stateError)
            } else if !isUnset, service.registrationFailed.contains(layout) {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(UI.captionFont)
                    Text("In use by another app")
                        .font(UI.secondaryFont)
                }
                .foregroundStyle(UI.stateError)
            }

            Button {
                recording ? WindowLayoutShortcutRecording.stop() : WindowLayoutShortcutRecording.start(layout)
            } label: {
                if recording {
                    Text("Press keys… (⌫ clear)")
                } else {
                    Text(service.display(layout))
                }
            }
            .buttonStyle(PanelButtonStyle(isPrimary: recording))
            .actionTooltip(recording ? "Press new shortcut or Esc to cancel" : "Click to record shortcut for \(layout.title)")
            .accessibilityLabel("\(layout.title): \(service.display(layout))")

            if !isUnset && !recording {
                ActionIconButton(
                    id: "winshortcut.\(layout.id).unset",
                    symbol: "xmark.circle.fill",
                    label: "Unset \(layout.title) shortcut",
                    isDestructive: true
                ) {
                    service.clearShortcut(layout)
                }
            }

            if !service.isDefault(layout) && !recording {
                Button("Reset") {
                    service.resetShortcut(layout)
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Reset \(layout.title) shortcut to default")
            }
        }
        .onDisappear {
            if recording { WindowLayoutShortcutRecording.stop() }
        }
    }
}

@MainActor
internal enum WindowLayoutShortcutRecording {
    static var monitor: Any?

    static func start(_ layout: WindowTileLayout) {
        stop()
        ShortcutRecording.stop()
        let service = WindowSnapService.shared
        service.recordingLayout = layout
        service.recordingMessage = nil
        HotkeyManager.shared.stop()

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if event.keyCode == 53 {
                    stop()
                    return
                }
                let mods = KeyCombo.carbonModifiers(event.modifierFlags)
                if (event.keyCode == 51 || event.keyCode == 117) && mods == 0 {
                    service.clearShortcut(layout)
                    stop()
                    return
                }
                let combo = KeyCombo(
                    keyCode: UInt32(event.keyCode),
                    modifiers: mods,
                    key: KeyCombo.label(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers)
                )
                if !combo.isValidGlobalShortcut {
                    service.recordingMessage = "Include ⌘, ⌥ or ⌃ (or press ⌫ to unset)"
                } else if let conflictTitle = service.conflict(for: combo, excluding: layout) {
                    service.recordingMessage = "Already used by \"\(conflictTitle)\""
                } else {
                    service.setShortcut(combo, for: layout)
                    stop()
                }
            }
            return nil
        }
    }

    static func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let service = WindowSnapService.shared
        if service.recordingLayout != nil {
            HotkeyManager.shared.start()
        }
        service.recordingLayout = nil
        service.recordingMessage = nil
    }
}
