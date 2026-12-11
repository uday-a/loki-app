import AppKit
import SwiftUI

/// Global Super App preferences: startup/login item, menu bar & Dock presence,
/// shared local AI engine controls, and app metadata. Module-specific settings
/// live inside their respective module pages (`Writing`, `Voice`, `Caffeinate`).
public struct SettingsView: View {
    private var engine = EngineStatus.shared
    @Bindable private var windowModel = MainWindowModel.shared
    @Bindable private var loginItem = LoginItemSettings.shared
    @Bindable private var shortcuts = ShortcutStore.shared
    @Bindable private var menuBarLook = MenuBarLookStore.shared
    @Bindable private var updates = UpdateChecker.shared
    @Bindable private var crashes = CrashReporter.shared
    @FocusState private var focusedAppearance: AppAppearance?

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Settings",
            subtitle: "Appearance, menu bar, and keyboard shortcuts."
        ) {
            appearanceChooser

            ModuleSection("Menu bar", symbol: "menubar.rectangle") {
                menuBarReadoutCard
            }

            ModuleSection("Loki on your Mac", symbol: "macwindow") {
                HStack(alignment: .top, spacing: UI.spaceMD) {
                    loginItemTile
                    presenceTile("Show in Dock", symbol: "dock.rectangle", help: "Show Loki in the Dock", value: $windowModel.showInDock)
                }
            }

            ModuleSection("Keyboard shortcuts", symbol: "keyboard") {
                AdaptiveCardGrid(minimumColumnWidth: 290, maximumColumns: 3, spacing: UI.spaceMD) {
                    shortcutTile(
                        section: .writing,
                        detail: shortcuts.rightOptionEnabled && shortcuts.writingGestureKey != .off
                            ? "Tap \(shortcuts.writingGestureKey.label) · double-tap quick fix"
                            : "Modifier gesture off",
                        keycap: shortcuts.activeCombo(.rewrite)?.display ?? (shortcuts.rightOptionEnabled && shortcuts.writingGestureKey != .off ? shortcuts.writingGestureKey.label : "Not set")
                    )
                    shortcutTile(
                        section: .voice,
                        detail: shortcuts.rightOptionEnabled && shortcuts.voiceGestureKey != .off
                            ? "Hold \(shortcuts.voiceGestureKey.label) to talk · double-tap hands-free"
                            : "Modifier gesture off",
                        keycap: shortcuts.activeCombo(.dictation)?.display ?? (shortcuts.rightOptionEnabled && shortcuts.voiceGestureKey != .off ? shortcuts.voiceGestureKey.label : "Not set")
                    )
                    shortcutTile(
                        section: .caffeinate,
                        detail: "Toggle Keep Awake from any app",
                        keycap: shortcuts.activeCombo(.keepAwake)?.display ?? "Not set"
                    )
                    shortcutTile(
                        section: .clipboard,
                        detail: "Open clipboard history at cursor",
                        keycap: shortcuts.activeCombo(.clipboard)?.display ?? "Not set"
                    )
                    shortcutTile(
                        section: .windows,
                        detail: "Open window layout picker · ⌃⌥ keys snap",
                        keycap: shortcuts.activeCombo(.windowPicker)?.display ?? "Not set"
                    )
                    shortcutTile(
                        section: .prompts,
                        detail: "Open saved snippets at cursor",
                        keycap: shortcuts.activeCombo(.prompts)?.display ?? "Not set"
                    )
                }

                ModuleDisclosure("Gesture options", symbol: "command", summary: shortcuts.rightOptionEnabled ? "Single-key gestures on" : "Single-key gestures off") {
                    IconRow(icon: "keyboard", label: "Single-key modifier gestures",
                            info: "Tap or hold a single modifier key to trigger its assigned action.") {
                        ModuleSwitch("Enable single-key modifier gestures", isOn: $shortcuts.rightOptionEnabled)
                    }
                    Button("Reset shortcuts and gestures…") { shortcuts.isConfirmingResetAll = true }
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip("Restore default modifier gestures and keyboard shortcuts")
                }
            }

            ModuleDisclosure("About Loki", symbol: "info.circle", summary: "Version " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")) {
                Label("Writing and Voice run on this Mac", systemImage: "cpu")
                Label("Application Support/Loki/", systemImage: "folder").textSelection(.enabled)
                updatesRow
                crashReportsRow
                if let notices = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt") {
                    Button("Open-source licences") { NSWorkspace.shared.open(notices) }
                        .actionTooltip("The models, grammar data and libraries Loki is built with, and their licences")
                }
                if let report = Self.reportProblemURL() {
                    Button("Report a problem") { NSWorkspace.shared.open(report) }
                        .actionTooltip("Opens a new issue in your browser with your Loki version, macOS version and Mac model filled in · nothing is sent until you submit it")
                }
            }
        }
        .alert("Reset all shortcuts and modifier gestures?", isPresented: $shortcuts.isConfirmingResetAll) {
            Button("Reset all", role: .destructive) { shortcuts.resetAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This restores all global keyboard shortcuts and modifier key gestures to their default settings.")
        }
        .onAppear {
            loginItem.refresh()
            windowModel.syncFromController()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
        .onDisappear {
            ShortcutRecording.stop()
        }
        .task { await engine.refresh() }
    }

    /// Sparkle updates: automatic check and install switches and "Check now". Builds
    /// without an update key (local builds) say so instead.
    @ViewBuilder private var updatesRow: some View {
        if updates.isAvailable {
            Toggle(isOn: $updates.checksAutomatically) {
                Label("Check for updates automatically", systemImage: "arrow.down.circle")
            }
            .toggleStyle(.switch)
            .actionTooltip("Check the release feed once a day")
            Toggle(isOn: $updates.installsAutomatically) {
                Label("Download and install updates automatically", systemImage: "arrow.triangle.2.circlepath")
            }
            .toggleStyle(.switch)
            .disabled(!updates.checksAutomatically)
            .actionTooltip("New versions download in the background and install when Loki next quits or restarts")
            Button("Check now") { updates.checkNow() }
                .disabled(!updates.canCheck)
                .actionTooltip("Look for a newer version of Loki")
        } else {
            Label("Updates aren't set up in this build", systemImage: "arrow.down.circle")
                .foregroundStyle(UI.textSecondary)
        }
    }

    /// Crash reports: a switch, only in builds that can send them.
    /// A new issue on the public repo with only the version, macOS and Mac model
    /// filled in; the person reads it in the browser before anything is sent.
    static func reportProblemURL(
        version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
        build: String = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?",
        os: String = ProcessInfo.processInfo.operatingSystemVersionString,
        mac: String = macModel()
    ) -> URL? {
        var parts = URLComponents(string: "https://github.com/uday-a/loki-app/issues/new")
        parts?.queryItems = [URLQueryItem(name: "body", value:
            "What happened:\n\n\nWhat you expected:\n\n\n---\nLoki \(version) (\(build)) · macOS \(os) · \(mac)")]
        return parts?.url
    }

    static func macModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var bytes = [UInt8](repeating: 0, count: size)
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    @ViewBuilder private var crashReportsRow: some View {
        if crashes.isAvailable {
            Toggle(isOn: $crashes.isEnabled) {
                Label("Send crash reports", systemImage: "ladybug")
            }
            .toggleStyle(.switch)
            .actionTooltip("When Loki crashes, send the crash details so it can be fixed · never your text, dictation or copies")
        }
    }

    private var appearanceChooser: some View {
        HStack(alignment: .center, spacing: UI.spaceXL) {
            VStack(alignment: .leading, spacing: UI.spaceXS) {
                Text("Window appearance").font(UI.cardTitleFont)
                Text(windowModel.appearance.title).font(UI.leadFont)
                if windowModel.appearance == .system {
                    Text("Follows your Mac").font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                }
            }
            .frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)

            HStack(spacing: UI.spaceMD) {
                ForEach(AppAppearance.allCases) { mode in
                    let selected = windowModel.appearance == mode
                    Button { windowModel.appearance = mode } label: {
                        VStack(spacing: UI.spaceSM) {
                            AppearanceSample(mode: mode)
                            HStack(spacing: UI.spaceXS) {
                                if selected { Image(systemName: "checkmark") }
                                Text(mode.title)
                            }
                            .font(UI.bodyMediumFont)
                            .underline(focusedAppearance == mode)
                            .foregroundStyle(selected ? UI.textPrimary : UI.textSecondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focused($focusedAppearance, equals: mode)
                    .accessibilityLabel(mode.title + " appearance")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .actionTooltip(mode == .system ? "Follow your Mac’s appearance" : "Use " + mode.title.lowercased() + " appearance")
                }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                let choices = AppAppearance.allCases
                guard let current = focusedAppearance, let index = choices.firstIndex(of: current) else { return .ignored }
                let next = index + (press.key == .leftArrow ? -1 : 1)
                guard choices.indices.contains(next) else { return .handled }
                focusedAppearance = choices[next]
                windowModel.appearance = choices[next]
                return .handled
            }
            .accessibilityRepresentation {
                Picker("Window appearance", selection: $windowModel.appearance) {
                    ForEach(AppAppearance.allCases) { mode in Text(mode.title).tag(mode) }
                }
                .pickerStyle(.radioGroup)
            }
        }
        .moduleLead()
    }

    private var menuBarReadoutCard: some View {
        VStack(alignment: .leading, spacing: UI.spaceLG) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: UI.spaceSM) {
                    Text("Preview").font(UI.captionFont).foregroundStyle(UI.textSecondary)
                    SettingsMenuBarReadoutPreview(items: menuBarLook.items,
                                                  showsOutline: menuBarLook.showsOutline,
                                                  isWindowVisible: windowModel.isWindowVisible)
                        .frame(height: AppDelegate.menuBarPillHeight)
                }
                Spacer(minLength: UI.spaceMD)
                HStack(spacing: UI.spaceSM) {
                    Text("Show in menu bar").font(UI.bodyFont)
                    Toggle("Show in menu bar", isOn: $windowModel.showInMenuBar)
                        .labelsHidden()
                        .toggleStyle(LokiSwitchToggleStyle())
                }
                .fixedSize()
                .actionTooltip("Show or hide Loki’s menu bar item")
            }
            PanelDivider(inset: 0)
            HStack(alignment: .top, spacing: UI.spaceLG) {
                menuBarGroup("Appearance") {
                    menuBarChoice(.logo, help: menuBarLook.items == [.logo]
                                  ? "Choose a reading or status dot to hide the icon"
                                  : "Include the Loki icon")
                    menuBarChoice(.statusDot, help: "Show system load as a colored dot")
                    Toggle("Pill outline", isOn: $menuBarLook.showsOutline)
                        .actionTooltip("Draw a faint border around the menu bar item")
                }
                menuBarGroup("Cooling") {
                    menuBarChoice(.temperature, help: "Show the hottest chip sensor in degrees Celsius")
                    menuBarChoice(.fanSpeed, help: "Show the fastest fan’s current speed in RPM")
                }
                menuBarGroup("System") {
                    menuBarChoice(.cpu, help: "Show the percentage of CPU in use")
                    menuBarChoice(.memory, help: "Show the percentage of memory in use")
                }
                menuBarGroup("Network") {
                    menuBarChoice(.download, help: "Show incoming data per second")
                    menuBarChoice(.upload, help: "Show outgoing data per second")
                }
            }
            .toggleStyle(.checkbox)
        }
        .padding(UI.spaceLG)
        .tileSurface()
    }

    private func menuBarGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: UI.spaceSM) {
            Text(title)
                .font(UI.bodyMediumFont)
                .foregroundStyle(UI.textSecondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func menuBarChoice(_ item: MenuBarPillItem, help: String) -> some View {
        Toggle(item.title, isOn: Binding(
            get: { menuBarLook.items.contains(item) },
            set: { menuBarLook.setItem(item, shown: $0) }
        ))
        .disabled(item == .logo && menuBarLook.items == [.logo])
        .actionTooltip(help)
    }

    private func presenceTile(_ title: String, symbol: String, help: String, value: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            HStack {
                Image(systemName: symbol).font(.title3)
                    .foregroundStyle(value.wrappedValue ? UI.textPrimary : UI.iconGray)
                Spacer()
                Toggle(help, isOn: value).labelsHidden().toggleStyle(LokiSwitchToggleStyle())
                    .actionTooltip(help)
            }
            Text(title).font(UI.bodyMediumFont)
        }
        .padding(UI.spaceMD)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tileSurface()
    }

    private var loginItemTile: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            HStack {
                Image(systemName: "power").font(.title3)
                    .foregroundStyle(loginItem.isEnabled || loginItem.hasSeparateLoginItem ? UI.textPrimary : UI.iconGray)
                Spacer()
                if !loginItem.isManagedInSystemSettings {
                    Toggle("Open Loki at login", isOn: Binding(
                        get: { loginItem.isEnabled },
                        set: { enabled in Task { await loginItem.setEnabled(enabled) } }
                    ))
                    .labelsHidden()
                    .toggleStyle(LokiSwitchToggleStyle())
                    .disabled(loginItem.isUpdating)
                    .actionTooltip("Open Loki when you sign in")
                }
            }
            Text("Open at login").font(UI.bodyMediumFont)
            Text(loginItem.statusMessage)
                .font(UI.captionFont)
                .foregroundStyle(UI.textSecondary)
            if loginItem.hasSeparateLoginItem || loginItem.status == .requiresApproval {
                Button("Open Login Items") { loginItem.openSystemLoginItems() }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Open Login Items in System Settings")
            }
            if let error = loginItem.errorMessage {
                Text(error).font(UI.captionFont).foregroundStyle(UI.stateError)
            }
        }
        .padding(UI.spaceMD)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tileSurface()
    }

    private func shortcutTile(section: MainSection, detail: String, keycap: String) -> some View {
        Button {
            if section == .writing { windowModel.openWriting(subtab: .preferences) }
            else { windowModel.selection = section }
        } label: {
            VStack(alignment: .leading, spacing: UI.spaceSM) {
                HStack {
                    Label(section.title, systemImage: section.symbolName)
                        .font(UI.bodyMediumFont).foregroundStyle(UI.textSecondary)
                    Spacer()
                    Image(systemName: "arrow.up.right").font(UI.captionFont).foregroundStyle(UI.iconGray)
                }
                Text(keycap).font(.system(size: 21, weight: .semibold)).foregroundStyle(UI.textPrimary)
                Text(detail).font(UI.captionFont).foregroundStyle(UI.textSecondary)
                    .lineLimit(2, reservesSpace: true)
            }
            .padding(UI.spaceMD)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tileSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .actionTooltip("Configure shortcuts on the " + section.title + " page")
    }

}

private struct SettingsMenuBarReadoutPreview: View {
    let items: Set<MenuBarPillItem>
    let showsOutline: Bool
    let isWindowVisible: Bool
    private var stats = SystemStatsService.shared

    var body: some View {
        MenuBarLookPreview(readout: isWindowVisible ? stats.menuBarReadout(for: items) : MenuBarReadout(items: items),
                           showsOutline: showsOutline)
    }
}

/// A small sample of Loki's sidebar and content in each available appearance.
private struct AppearanceSample: View {
    let mode: AppAppearance

    var body: some View {
        GeometryReader { proxy in
            sample.environment(\.colorScheme, mode == .dark ? .dark : .light)
                .overlay {
                    if mode == .system {
                        sample.environment(\.colorScheme, .dark)
                            .mask(alignment: .trailing) { Rectangle().frame(width: proxy.size.width / 2) }
                    }
                }
        }
        .frame(minWidth: 66, maxWidth: 125)
        .frame(height: 65)
        .clipShape(RoundedRectangle(cornerRadius: UI.controlRadius))
        .accessibilityHidden(true)
    }

    private var sample: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Image(systemName: "square.grid.2x2.fill").foregroundStyle(UI.textPrimary)
                Image(systemName: "mic").foregroundStyle(UI.iconGray)
                Image(systemName: "clipboard").foregroundStyle(UI.iconGray)
            }
            .font(.system(size: 7))
            .frame(width: 21)
            .frame(maxHeight: .infinity)
            .background(UI.sidebarBackground)
            VStack(alignment: .leading, spacing: UI.spaceXS) {
                Text("Aa").font(.system(size: 19, weight: .semibold)).foregroundStyle(UI.textPrimary)
                Capsule().fill(UI.iconGray).frame(maxWidth: 32).frame(height: 3)
            }
            .padding(.horizontal, UI.spaceSM)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(UI.detailBackground)
        }
    }
}

/// Click, then press the new shortcut. Esc cancels. Global hotkeys are paused
/// while recording so the old shortcut doesn't fire. Recording state lives in
/// ShortcutStore (this toolchain has no SwiftUI @State macro plugin).
public struct ShortcutRecorder: View {
    public let action: ShortcutAction
    @Bindable private var store = ShortcutStore.shared

    public init(action: ShortcutAction) {
        self.action = action
    }

    public var body: some View {
        let recording = store.recording == action
        let isUnset = store.isUnset(action)
        let warn = store.warning(for: action)

        HStack(spacing: UI.spaceSM) {
            if recording, let message = store.recordingMessage {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(message)
                        .font(UI.secondaryFont)
                }
                .foregroundStyle(.orange)
            } else if let warn {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(warn)
                        .font(UI.secondaryFont)
                }
                .foregroundStyle(.orange)
            }

            Button(recording ? "Press keys… (⌫ clear)" : store.display(action)) {
                recording ? ShortcutRecording.stop() : ShortcutRecording.start(action)
            }
            .buttonStyle(PanelButtonStyle(isPrimary: recording))
            .actionTooltip(recording ? "Press new shortcut or Esc to cancel" : "Click to record shortcut for \(action.title)")
            .accessibilityLabel("\(action.title): \(store.display(action))")

            if !isUnset && !recording {
                ActionIconButton(
                    id: "shortcut.\(action.id).unset",
                    symbol: "xmark.circle.fill",
                    label: "Unset \(action.title) shortcut",
                    isDestructive: true
                ) {
                    store.clear(action)
                }
            }

            if !store.isDefault(action) && !recording {
                Button("Reset") {
                    store.reset(action)
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Reset \(action.title) to default")
            }
        }
        .onDisappear { if recording { ShortcutRecording.stop() } }
    }
}

@MainActor
internal enum ShortcutRecording {
    static var monitor: Any?

    static func start(_ action: ShortcutAction) {
        stop()
        let store = ShortcutStore.shared
        store.recording = action
        store.recordingMessage = nil
        HotkeyManager.shared.stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if event.keyCode == 53 { stop(); return }          // Esc cancels
                // Plain Delete / Forward-Delete (with no modifiers) unsets the shortcut!
                let mods = KeyCombo.carbonModifiers(event.modifierFlags)
                if (event.keyCode == 51 || event.keyCode == 117) && mods == 0 {
                    store.clear(action)
                    stop()
                    return
                }
                let combo = KeyCombo(keyCode: UInt32(event.keyCode),
                                     modifiers: mods,
                                     key: KeyCombo.label(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers))
                if !combo.isValidGlobalShortcut {
                    store.recordingMessage = "Include ⌘, ⌥ or ⌃ (or press ⌫ to unset)"
                } else if let other = store.conflict(for: combo, excluding: action) {
                    store.recordingMessage = "Already used by \"\(other.title)\""
                } else if let sysWarn = ShortcutStore.systemConflictWarning(for: combo) {
                    store.set(combo, for: action)
                    stop()
                    _ = sysWarn // shown inline via store.warning(for: action)
                } else {
                    store.set(combo, for: action)
                    stop()
                }
            }
            return nil
        }
    }

    static func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let store = ShortcutStore.shared
        if store.recording != nil { HotkeyManager.shared.start() }
        store.recording = nil
        store.recordingMessage = nil
    }
}
