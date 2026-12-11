import AppKit
@preconcurrency import CoreServices
import Foundation
import ServiceManagement
import SwiftUI

@MainActor protocol LoginItemRegistering {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() async throws
}

extension SMAppService: LoginItemRegistering {}

@Observable
@MainActor
final class LoginItemSettings {
    static let shared = LoginItemSettings(registrar: SMAppService.mainApp) {
        LoginItemSettings.hasSeparateLoginItem(for: Bundle.main.bundleURL)
    }

    private let registrar: any LoginItemRegistering
    private let checkSeparateLoginItem: () -> Bool
    private(set) var status: SMAppService.Status
    private(set) var hasSeparateLoginItem: Bool
    private(set) var errorMessage: String?
    private(set) var isUpdating = false
    private var requestedEnabled: Bool?

    var isEnabled: Bool {
        requestedEnabled ?? (status == .enabled || status == .requiresApproval)
    }

    var isManagedInSystemSettings: Bool {
        hasSeparateLoginItem && !isUpdating
    }

    var statusMessage: String {
        if hasSeparateLoginItem {
            return "A separate Login Items entry opens Loki when you sign in."
        }
        return switch status {
        case .enabled: "Loki opens when you sign in."
        case .requiresApproval: "Allow Loki in System Settings → General → Login Items."
        case .notRegistered: "Loki’s login registration is off."
        case .notFound: "macOS can’t find Loki’s login item."
        @unknown default: "Couldn’t confirm Loki’s login status."
        }
    }

    init(registrar: any LoginItemRegistering, checkSeparateLoginItem: @escaping () -> Bool = { false }) {
        self.registrar = registrar
        self.checkSeparateLoginItem = checkSeparateLoginItem
        self.status = registrar.status
        self.hasSeparateLoginItem = false
        updateStatus()
    }

    func refresh() {
        updateStatus()
    }

    func setEnabled(_ enabled: Bool) async {
        guard !isUpdating else { return }
        updateStatus()
        guard !enabled || !hasSeparateLoginItem else { return }
        isUpdating = true
        requestedEnabled = enabled
        errorMessage = nil
        defer {
            updateStatus()
            requestedEnabled = nil
            isUpdating = false
        }
        do {
            if enabled {
                try registrar.register()
            } else {
                try await registrar.unregister()
            }
        } catch {
            errorMessage = "Couldn’t update Open at login. \(error.localizedDescription)"
        }
    }

    func openSystemLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Open at login is on by default: the first launch from an Applications folder
    /// turns it on, once. After that the choice is the user's (Settings, or macOS
    /// Login Items). A copy run from anywhere else (Downloads, a build folder) waits,
    /// so no login item ever points at a place the app won't stay.
    func enableByDefaultOnce(defaults: UserDefaults = .standard, bundlePath: String = Bundle.main.bundlePath) async {
        let key = "loginItemDefaultApplied"
        guard !defaults.bool(forKey: key), bundlePath.contains("/Applications/") else { return }
        defaults.set(true, forKey: key)
        if !isEnabled { await setEnabled(true) }
    }

    private func updateStatus() {
        let current = registrar.status
        // The session list includes modern registrations too. Only consult it
        // when Service Management says the current app has no registration.
        let separateItem = (current == .notRegistered || current == .notFound) && checkSeparateLoginItem()
        if current != status || separateItem != hasSeparateLoginItem {
            status = current
            hasSeparateLoginItem = separateItem
            errorMessage = nil
        }
    }

    private static func hasSeparateLoginItem(for bundleURL: URL) -> Bool {
        // SMAppService reports this bundle ID's registration. The old session list
        // can also open this exact bundle path, including entries added before a rename.
        guard let list = LSSharedFileListCreate(nil, kLSSharedFileListSessionLoginItems.takeUnretainedValue(), nil)?.takeRetainedValue(),
              let items = LSSharedFileListCopySnapshot(list, nil)?.takeRetainedValue() else { return false }
        let target = bundleURL.resolvingSymlinksInPath().path
        let flags = LSSharedFileListResolutionFlags(kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes)
        for index in 0..<CFArrayGetCount(items) {
            guard let raw = CFArrayGetValueAtIndex(items, index) else { continue }
            let item = Unmanaged<LSSharedFileListItem>.fromOpaque(raw).takeUnretainedValue()
            guard let url = LSSharedFileListItemCopyResolvedURL(item, flags, nil)?.takeRetainedValue() else { continue }
            if (url as URL).resolvingSymlinksInPath().path == target { return true }
        }
        return false
    }
}

private final class MenuBarPillHost: NSHostingView<MenuBarLookPreview> {
    private var verticalConstraints: [NSLayoutConstraint] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NSLayoutConstraint.deactivate(verticalConstraints)
        guard let bar = window?.contentView else {
            verticalConstraints = []
            return
        }
        verticalConstraints = [
            topAnchor.constraint(equalTo: bar.topAnchor, constant: MenuBarLookPreview.edgeInset),
            bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -MenuBarLookPreview.edgeInset)
        ]
        NSLayoutConstraint.activate(verticalConstraints)
    }

    override func layout() {
        super.layout()
        guard let button = superview as? NSStatusBarButton, bounds.height > 0,
              button.image?.size.height != bounds.height else { return }
        // AppKit uses the image height for the native button’s clickable area.
        button.image = NSImage(size: NSSize(width: 1, height: bounds.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    static weak var shared: AppDelegate?

    private static let showInMenuBarKey = "showInMenuBar"
    private static let showInDockKey = "showInDock"
    private static var launchAgentPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.uday.GemmaWriter.plist")
    }

    static var showInMenuBar: Bool {
        get {
            let defaults = UserDefaults.standard
            if defaults.object(forKey: showInMenuBarKey) == nil { return true }
            return defaults.bool(forKey: showInMenuBarKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: showInMenuBarKey)
            shared?.statusItem?.isVisible = newValue
            shared?.syncMenuBarReadout()
        }
    }

    static var showInDock: Bool {
        get {
            let defaults = UserDefaults.standard
            if defaults.object(forKey: showInDockKey) == nil { return false }
            return defaults.bool(forKey: showInDockKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: showInDockKey)
            shared?.applyDockPolicy(newValue)
        }
    }

    private var statusItem: NSStatusItem!
    private var menuBarPillHost: MenuBarPillHost?

    static var menuBarPillHeight: CGFloat {
        let height = shared?.statusItem?.button?.window?.contentView?.bounds.height ?? NSStatusBar.system.thickness
        return height - 2 * MenuBarLookPreview.edgeInset
    }
    private var contextMenu: NSMenu!
    private var engineMenuItem: NSMenuItem!
    private var checkUpdatesMenuItem: NSMenuItem!
    private var writingMenuItem: NSMenuItem!
    private var voiceMenuItem: NSMenuItem!
    private var clipboardMenuItem: NSMenuItem!
    private var clipboardHistoryMenuItem: NSMenuItem!
    private var clipboardPauseMenuItem: NSMenuItem!
    private var windowsMenuItem: NSMenuItem!
    private var windowPickerMenuItem: NSMenuItem!
    private var promptsMenuItem: NSMenuItem!
    private var promptsPopupMenuItem: NSMenuItem!
    private var caffeinateToggleMenuItem: NSMenuItem!
    private var rewriteMenuItem: NSMenuItem!
    private var openCardMenuItem: NSMenuItem!
    private var voiceDictationMenuItem: NSMenuItem!
    private var anchorMenuItems: [NSMenuItem] = []
    private var hideIconMenuItem: NSMenuItem!
    private var healthTimer: Timer?
    private var mainWindow: NSWindow?
    private var mainWindowObservers: [NSObjectProtocol] = []
    private var preZoomCompactFrame: NSRect?
    private var titlebarDoubleClickMonitor: Any?

    private struct MenuBarPillSignature: Equatable {
        let items: Set<MenuBarPillItem>
        let showsOutline: Bool
        let level: MenuBarReadout.Level?
        let title: String?
        let columns: [[String]]
        let accessibilityText: String
    }
    private var lastMenuBarPillSignature: MenuBarPillSignature?

    static func migrateLegacyDefaultsIfNeeded(
        target: UserDefaults = .standard,
        legacySuiteName: String = "com.uday.GemmaWriter"
    ) {
        let flagKey = "migratedFromLegacyGemmaWriterDefaults"
        guard !target.bool(forKey: flagKey) else { return }
        if let legacy = UserDefaults(suiteName: legacySuiteName) {
            let dict = legacy.persistentDomain(forName: legacySuiteName) ?? [:]
            for (key, value) in dict where target.object(forKey: key) == nil {
                target.set(value, forKey: key)
            }
        }
        target.set(true, forKey: flagKey)
    }

    static func main() {
        migrateLegacyDefaultsIfNeeded()

        // Single-instance guard: never allow two Loki processes to run at once.
        let myPid = ProcessInfo.processInfo.processIdentifier
        let bundleId = Bundle.main.bundleIdentifier ?? "com.uday.loki"
        let existing = (
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            + NSRunningApplication.runningApplications(withBundleIdentifier: "com.uday.GemmaWriter")
        ).filter { $0.processIdentifier != myPid && !$0.isTerminated }
        if !existing.isEmpty {
            exit(0)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        Self.shared = delegate
        app.delegate = delegate
        app.setActivationPolicy(Self.showInDock ? .regular : .accessory)
        app.run()
    }

    func applyDockPolicy(_ show: Bool) {
        let wasWindowVisible = mainWindow?.isVisible == true
        mainWindow?.canHide = false
        mainWindow?.hidesOnDeactivate = false
        NSApp.setActivationPolicy(show ? .regular : .accessory)
        guard wasWindowVisible, let window = mainWindow else { return }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for delay in [0.05, 0.15] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                window.orderFrontRegardless()
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindowAction()
        return true
    }

    /// Standard macOS application main menu so responder-chain editing and
    /// window shortcuts (⌘,, ⌘V/C/X/A/Z, ⌘W, ⌘M, Zoom, ⌃⌘F, ⌘Q) work in all Loki windows.
    static func buildMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Loki")
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(AppDelegate.openSettingsWindowAction), keyEquivalent: ",")
        settingsItem.target = Self.shared
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Loki", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        // No ⌘Q: an accidental press must not quit a background toolkit. Quit stays in the menus.
        appMenu.addItem(withTitle: "Quit Loki", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let findItem = NSMenuItem(title: "Find…", action: #selector(AppDelegate.focusSearchFieldAction), keyEquivalent: "f")
        findItem.target = Self.shared
        editMenu.addItem(findItem)
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        let fullScreen = NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        windowMenu.addItem(fullScreen)
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        return mainMenu
    }

    @objc private func openSettingsWindowAction() {
        openMainWindow(section: .settings)
    }

    @objc private func focusSearchFieldAction() {
        let model = MainWindowModel.shared
        if model.selection == .writing && model.writingSubtab == .preferences {
            model.writingSubtab = .applications
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                NotificationCenter.default.post(name: .lokiFocusSearchField, object: nil)
            }
            return
        }
        NotificationCenter.default.post(name: .lokiFocusSearchField, object: nil)
    }

    private var quitSignals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        CrashReporter.shared.start()   // first, so a crash during launch is caught
        // `kill`, an uninstaller, a shutdown that stops waiting: quit the normal way, so
        // applicationWillTerminate puts back Redact's settings, lid sleep and the fans.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            quitSignals.append(source)
        }
        // A save cut short by a force quit leaves its half-written draft ("name.sb-…") behind.
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Loki") {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: support.path)) ?? [] where name.contains(".json.sb-") {
                try? FileManager.default.removeItem(at: support.appendingPathComponent(name))
            }
        }
        let menu = Self.buildMainMenu()
        NSApp.mainMenu = menu
        if let winMenu = menu.item(withTitle: "Window")?.submenu {
            NSApp.windowsMenu = winMenu
        }
        applyAppearance(MainWindowModel.shared.appearance)
        setupMenuBar()
        statusItem.isVisible = Self.showInMenuBar
        Task { await LoginItemSettings.shared.enableByDefaultOnce() }
        // Menu bar readout: samples only while a dot or figures are shown.
        MenuBarLookStore.shared.onChange = { [weak self] in self?.syncMenuBarReadout() }
        SystemStatsService.shared.onReadoutSample = { [weak self] in self?.renderMenuBarReadout() }
        syncMenuBarReadout()

        // Remove any legacy LaunchAgent plist on launch; only explicit toggle changes
        // register/unregister with SMAppService.
        try? FileManager.default.removeItem(at: Self.launchAgentPlistURL)

        // 1. Check & prompt for accessibility permissions
        _ = AccessibilityService.shared.checkAccessibilityPermissions(promptIfNeeded: true)

        // 1b. Keep Awake: a session that would still be running comes back
        // after a quit or restart; the optional menu bar cup follows it.
        CaffeinateService.shared.onChange = { KeepAwakeStatusItem.shared.sync() }
        CaffeinateService.shared.restoreAfterLaunch()   // no-op if a launch link already restored it
        KeepAwakeStatusItem.shared.sync()
        if FanControlService.supportsHardware { FanControlService.shared.restoreChosenMode() }

        // 1c. Clipboard history starts watching what you copy (when it's on)
        ClipboardService.shared.start()

        // 1d. Windows drag-to-snap starts watching window drags (when it's on)
        WindowSnapService.shared.start()

        // 1e. Redact routes Claude Code through Loki (when it's on); when off,
        // undo a connection a crash left behind
        RedactService.shared.start()

        // 1f. App updates (release builds with an update key only)
        UpdateChecker.shared.start()

        // 2. Start global hotkey monitoring
        HotkeyManager.shared.start()

        // Repro/QA only: `LOKI_DEBUG_HOOKS=1` lets a script trigger the Right ⌥
        // double-tap quick fix (a synthetic key press can't, by design).
        if ProcessInfo.processInfo.environment["LOKI_DEBUG_HOOKS"] == "1" {
            for prefix in ["com.uday.loki.debug", "com.uday.GemmaWriter.debug"] {
                DistributedNotificationCenter.default().addObserver(
                    forName: Notification.Name("\(prefix).quickFix"), object: nil, queue: .main
                ) { _ in
                    MainActor.assumeIsolated { SelectionAffordanceController.shared.quickFixAtCaret() }
                }
                DistributedNotificationCenter.default().addObserver(
                    forName: Notification.Name("\(prefix).rephraseCard"), object: nil, queue: .main
                ) { _ in
                    MainActor.assumeIsolated {
                        FloatingPanelController.shared.show(for: AccessibilityService.shared.getCaretContext())
                    }
                }
            }
        }
        if ProcessInfo.processInfo.environment["LOKI_PREVIEW_VOICE_OVERLAY"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { SpeechToTextService.shared.startOverlayPreview() }
        }

        // 2b. Watch for text selections and show the floating rewrite icon
        SelectionAffordanceController.shared.start()

        // 3. The built-in MLX server starts on first use (typing, a selection, a
        // rewrite), not at launch; this only stops one nothing needs
        MLXServerController.shared.syncWithDemand()

        // 3b. Learned words and style start from the rewrites already in History.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            let records = HistoryStore.shared.records
            LearnedWords.shared.startUp(accepted: records.map(\.convertedText), drafts: records.map(\.originalText))
        }

        // 4. Periodic MLX server health check every 4 seconds; also stops the
        // server after the Models page idle time (10 minutes by default)
        checkServerHealth()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkServerHealth()
            }
        }

        // 5. Recover cleanly after macOS wakes from sleep:
        // re-verify the local MLX server, refresh Accessibility activation state,
        // and re-enable any active key event tap.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                AccessibilityService.shared.resetAccessibilityActivationCache()
                FloatingPanelController.shared.reenableKeyEventTap()
                MLXServerController.shared.syncWithDemand()
                self?.checkServerHealth()
            }
        }
    }

    /// `loki://keep-awake/on?minutes=30` and friends; anything else is ignored.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let command = KeepAwakeURL.parse(url, now: Date()) { CaffeinateService.shared.handle(command) }
        }
        // Opened without -g (a Shortcuts automation), the link activates Loki
        // with nothing to show: hand focus back to the app you were in.
        if NSApp.isActive, NSApp.keyWindow == nil { AccessibilityService.shared.resolveTargetApp()?.activate() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        FanControlService.shared.endSession()
        SpeechToTextService.shared.cancelRecording()
        // Release only: the saved session comes back at next launch.
        CaffeinateService.shared.releaseAssertions()
        MLXServerController.shared.stopOwnedServer()
        // Claude Code goes back to the API directly while Loki is closed.
        RedactService.shared.shutdown()
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // Right-click menu: a native mirror of the popover (design system v2
        // §3). Titles are refreshed in menuWillOpen; shortcuts are rebindable,
        // so titles show the live binding instead of fixed key equivalents.
        let menu = NSMenu()
        menu.autoenablesItems = false
        @discardableResult
        func item(_ title: String, _ action: Selector?, key: String = "", in menu: NSMenu = menu) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
            return item
        }

        engineMenuItem = item("Engine", nil)                    // "Gemma 4 E2B · Ready", as in the popover header
        engineMenuItem.isEnabled = false
        menu.addItem(.separator())

        writingMenuItem = item("Writing", #selector(toggleWritingAction))
        voiceMenuItem = item("Voice", #selector(toggleVoiceAction))
        clipboardMenuItem = item("Clipboard", #selector(toggleClipboardAction))
        windowsMenuItem = item("Windows", #selector(toggleWindowsAction))
        promptsMenuItem = item("Snippets", #selector(togglePromptsAction))
        // No fixed key equivalent: it only worked while the menu was open
        // and disagreed with the global ⌥K, which the title shows instead.
        caffeinateToggleMenuItem = item("Keep Awake", #selector(toggleCaffeinateAction))
        item("Keep awake for", nil).submenu = KeepAwakeMenu.shared.make()
        menu.addItem(.separator())

        rewriteMenuItem = item(ShortcutAction.rewrite.title, #selector(triggerAction))
        openCardMenuItem = item(ShortcutAction.rephraseCard.title, #selector(openCardAction))
        voiceDictationMenuItem = item("Start dictation", #selector(toggleVoiceDictationAction))
        clipboardHistoryMenuItem = item(ShortcutAction.clipboard.title, #selector(openClipboardHistoryAction))
        clipboardPauseMenuItem = item("Pause clipboard", #selector(toggleClipboardPauseAction))
        windowPickerMenuItem = item(ShortcutAction.windowPicker.title, #selector(openWindowPickerAction))
        promptsPopupMenuItem = item(ShortcutAction.prompts.title, #selector(openPromptsPopupAction))
        menu.addItem(.separator())

        item("\(MainSection.cleaner.title)…", #selector(openAppCleanerAction))
        item("\(MainSection.disk.title)…", #selector(openDiskAnalyzerAction))
        item("\(MainSection.stats.title)…", #selector(openSystemStatsAction))
        item("\(MainSection.power.title)…", #selector(openPowerAction))
        item("\(MainSection.devMonitor.title)…", #selector(openDevMonitorAction))
        menu.addItem(.separator())

        item("Open Loki…", #selector(openMainWindowAction), key: ",")
        checkUpdatesMenuItem = item("Check for Updates…", #selector(checkForUpdatesAction))
        // Floating icon anchor: the keyboard/menu alternative to dragging
        // the icon toward a corner of the text field.
        let iconMenu = NSMenu(title: "Floating icon")
        for spot in IconAnchor.allCases {
            let anchorItem = item(spot.title, #selector(setAnchorAction(_:)), in: iconMenu)
            anchorItem.representedObject = spot.rawValue
            anchorMenuItems.append(anchorItem)
        }
        iconMenu.addItem(.separator())
        hideIconMenuItem = item("Hide floating icon", #selector(toggleIconHiddenAction), in: iconMenu)
        item("Floating icon", nil).submenu = iconMenu
        item("Restart engine", #selector(restartServerAction))
        menu.addItem(.separator())

        item("Quit Loki", #selector(quitAction))

        menu.delegate = self
        contextMenu = menu
        updateActiveModelDisplay()
    }

    // MARK: - Menu bar readout

    func syncMenuBarReadout() {
        let store = MenuBarLookStore.shared
        let visible = statusItem?.isVisible ?? false
        SystemStatsService.shared.setMenuBarReadout(store.sampledItems(menuBarVisible: visible))
        renderMenuBarReadout()
    }

    private func renderMenuBarReadout() {
        guard let button = statusItem?.button else { return }
        let store = MenuBarLookStore.shared
        let readout = SystemStatsService.shared.menuBarReadout(for: store.items)
        let spoken = readout.accessibilityText
        let signature = MenuBarPillSignature(
            items: readout.items,
            showsOutline: store.showsOutline,
            level: readout.level,
            title: readout.title,
            columns: readout.figureColumns,
            accessibilityText: spoken
        )
        if menuBarPillHost != nil && signature == lastMenuBarPillSignature {
            return
        }
        lastMenuBarPillSignature = signature
        let pill = MenuBarLookPreview(readout: readout, showsOutline: store.showsOutline)
        updateMenuBarPill(pill, in: button)
        button.setAccessibilityLabel(spoken)
        button.toolTip = store.items == [.logo] ? nil : spoken
    }

    /// Keep the native button as the click and VoiceOver target for every layout.
    private func updateMenuBarPill(_ pill: MenuBarLookPreview, in button: NSStatusBarButton) {
        let host: MenuBarPillHost
        if let existing = menuBarPillHost {
            host = existing
            host.rootView = pill
        } else {
            host = MenuBarPillHost(rootView: pill)
            host.sizingOptions = [.intrinsicContentSize]
            host.translatesAutoresizingMaskIntoConstraints = false
            host.setAccessibilityElement(false)
            host.setAccessibilityChildren([])
            button.addSubview(host)
            host.centerXAnchor.constraint(equalTo: button.centerXAnchor).isActive = true
            menuBarPillHost = host
        }
        let width = ceil(host.fittingSize.width)
        // Keep neighboring items still for a one-digit fluctuation. Reclaim the
        // slot when a wider field disappears, such as a running fan reaching zero.
        let spare = statusItem.length - width
        if spare < 0 || spare > 7 { statusItem.length = width }
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        let clickedWithMouse = event?.window === statusItem.button?.window
            && (event?.type == .leftMouseUp || event?.type == .rightMouseUp)
        if clickedWithMouse && (event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true) {
            MenuBarCommandCenterController.shared.hide()
            statusItem.menu = contextMenu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            MenuBarCommandCenterController.shared.toggle(relativeTo: statusItem.button, focusRail: !clickedWithMouse)
        }
    }

    /// The popover header's engine line: "Gemma 4 E2B · Ready".
    private func updateActiveModelDisplay() {
        let engine = EngineStatus.shared
        engineMenuItem.title = "\(engine.shortModelName) · \(engine.stateWord)"
    }

    private func checkServerHealth() {
        MLXServerController.shared.stopIfIdle()
        Task {
            await EngineStatus.shared.refresh()
            self.updateActiveModelDisplay()
        }
    }

    // MARK: - Floating icon anchor

    func menuWillOpen(_ menu: NSMenu) {
        let controller = SelectionAffordanceController.shared
        for item in anchorMenuItems {
            item.state = (item.representedObject as? String) == controller.anchor.rawValue ? .on : .off
        }
        hideIconMenuItem.title = controller.isIconHidden ? "Show floating icon" : "Hide floating icon"
        // Only builds that can update themselves (see UpdateChecker).
        checkUpdatesMenuItem.isHidden = !UpdateChecker.shared.isAvailable
        checkUpdatesMenuItem.title = UpdateChecker.shared.availableVersion.map {
            UpdateChecker.shared.isReadyToInstall ? "Restart to Update to Loki \($0)" : "Update to Loki \($0)…"
        } ?? "Check for Updates…"
        checkUpdatesMenuItem.isEnabled = UpdateChecker.shared.canCheck || UpdateChecker.shared.availableVersion != nil

        updateActiveModelDisplay()
        let writingEnabled = MainWindowModel.shared.writingEnabled
        writingMenuItem.state = writingEnabled ? .on : .off
        rewriteMenuItem.isEnabled = writingEnabled
        openCardMenuItem.isEnabled = writingEnabled
        let stt = SpeechToTextService.shared
        voiceMenuItem.state = stt.isEnabled ? .on : .off

        let caffeinate = CaffeinateService.shared
        let keys = ShortcutStore.shared
        caffeinateToggleMenuItem.state = caffeinate.isActive ? .on : .off
        caffeinateToggleMenuItem.title = "\(caffeinate.menuTitle) (\(keys.display(.keepAwake)))"
        rewriteMenuItem.title = "\(ShortcutAction.rewrite.title) (\(keys.display(.rewrite)))"
        openCardMenuItem.title = "\(ShortcutAction.rephraseCard.title) (\(keys.display(.rephraseCard)))"
        voiceDictationMenuItem.title = "\(stt.isRecording ? "Finish" : "Start") dictation (\(keys.display(.dictation)))"
        voiceDictationMenuItem.isEnabled = stt.isEnabled
        let clipboard = ClipboardService.shared
        clipboardMenuItem.state = clipboard.isEnabled ? .on : .off
        clipboardHistoryMenuItem.title = "\(ShortcutAction.clipboard.title) (\(keys.display(.clipboard)))"
        clipboardHistoryMenuItem.isEnabled = clipboard.isEnabled
        clipboardPauseMenuItem.title = clipboard.isPaused ? "Resume clipboard" : "Pause clipboard"
        clipboardPauseMenuItem.isEnabled = clipboard.isEnabled
        let windows = WindowSnapService.shared
        windowsMenuItem.state = windows.isEnabled ? .on : .off
        windowPickerMenuItem.title = "\(ShortcutAction.windowPicker.title) (\(keys.display(.windowPicker)))"
        windowPickerMenuItem.isEnabled = windows.isEnabled
        let prompts = PromptStore.shared
        promptsMenuItem.state = prompts.isEnabled ? .on : .off
        promptsPopupMenuItem.title = "\(ShortcutAction.prompts.title) (\(keys.display(.prompts)))"
        promptsPopupMenuItem.isEnabled = prompts.isEnabled
    }

    @objc private func togglePromptsAction() {
        PromptStore.shared.isEnabled.toggle()
    }

    @objc private func openAppCleanerAction() {
        openMainWindow(section: .cleaner)
    }

    @objc private func openDiskAnalyzerAction() {
        openMainWindow(section: .disk)
    }

    @objc private func openSystemStatsAction() {
        openMainWindow(section: .stats)
    }

    @objc private func openPowerAction() {
        openMainWindow(section: .power)
    }

    @objc private func openDevMonitorAction() {
        openMainWindow(section: .devMonitor)
    }

    @objc private func openPromptsPopupAction() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            PromptsPopupController.shared.show()
        }
    }

    @objc private func toggleWindowsAction() {
        WindowSnapService.shared.isEnabled.toggle()
    }

    @objc private func openWindowPickerAction() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            WindowSnapHUDController.shared.show()
        }
    }

    @objc private func toggleClipboardPauseAction() {
        let clipboard = ClipboardService.shared
        clipboard.isPaused ? clipboard.resume() : clipboard.pause(for: nil)
    }

    @objc private func toggleClipboardAction() {
        ClipboardService.shared.isEnabled.toggle()
    }

    @objc private func openClipboardHistoryAction() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            ClipboardPopupController.shared.show()
        }
    }

    @objc private func toggleWritingAction() {
        MainWindowModel.shared.writingEnabled.toggle()
    }

    @objc private func toggleVoiceAction() {
        SpeechToTextService.shared.isEnabled.toggle()
    }

    @objc private func toggleVoiceDictationAction() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            SpeechToTextService.shared.toggleRecording()
        }
    }

    @objc private func toggleCaffeinateAction() {
        CaffeinateService.shared.toggle()
    }

    @objc private func setAnchorAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let spot = IconAnchor(rawValue: raw) else { return }
        SelectionAffordanceController.shared.setAnchor(spot)
    }

    @objc private func toggleIconHiddenAction() {
        let controller = SelectionAffordanceController.shared
        controller.setIconHidden(!controller.isIconHidden)
    }

    @objc private func triggerAction() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            HotkeyManager.shared.triggerAssistant()
        }
    }

    @objc private func openCardAction() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard WritingModule.isEnabled else { return }
            let caret = AccessibilityService.shared.getCaretContext()
            FloatingPanelController.shared.show(for: caret)
        }
    }

    func applyAppearance(_ mode: AppAppearance) {
        let nsApp = mode.nsAppearance
        NSApp.appearance = nsApp
        mainWindow?.appearance = nsApp
        FloatingPanelController.shared.panel?.appearance = nsApp
        MenuBarCommandCenterController.shared.syncAppearance(nsApp)
        ClipboardPopupController.shared.syncAppearance(nsApp)
        PromptsPopupController.shared.syncAppearance(nsApp)
        WindowSnapHUDController.shared.syncAppearance(nsApp)
    }

    func openMainWindow(section: MainSection? = nil) {
        if let section {
            MainWindowModel.shared.selection = section
        }
        openMainWindowAction()
    }

    @objc private func checkForUpdatesAction() {
        UpdateChecker.shared.update()
    }

    @objc private func openMainWindowAction() {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if let window = mainWindow {
            window.appearance = MainWindowModel.shared.appearance.nsAppearance
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            updateMainWindowVisibility()
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // Attaching a unified NSToolbar switches AppKit from the legacy 28pt
        // mini-titlebar (which draws smaller traffic lights crammed near the corner)
        // to the standard modern macOS 52pt unified titlebar with full-size traffic lights.
        let toolbar = NSToolbar(identifier: "LokiMainWindowToolbar")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // Keep dragging in the title bar so scrolling does not invalidate window drag regions.
        window.isMovableByWindowBackground = false
        window.canHide = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.appearance = MainWindowModel.shared.appearance.nsAppearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.title = "Loki"
        window.delegate = self
        window.center()
        _ = window.setFrameAutosaveName("LokiSuperAppWindow")
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: MainWindowView())
        // AppKit owns the minimum frame, including the unified title bar.
        hosting.sizingOptions = []
        window.contentView = hosting
        window.minSize = MainWindowView.minimumSize

        installTitlebarDoubleClickMonitor(for: window)

        let nc = NotificationCenter.default
        for obs in mainWindowObservers {
            nc.removeObserver(obs)
        }
        mainWindowObservers.removeAll()
        for name in [
            NSWindow.willStartLiveResizeNotification,
            NSWindow.willMiniaturizeNotification,
            NSWindow.willEnterFullScreenNotification,
            NSWindow.willCloseNotification
        ] {
            let obs = nc.addObserver(forName: name, object: window, queue: .main) { _ in
                MainActor.assumeIsolated {
                    InfoTooltipPanel.shared.dismissAll()
                    MenuBarCommandCenterController.shared.hide()
                }
            }
            mainWindowObservers.append(obs)
        }

        self.mainWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateMainWindowVisibility()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard notification.object as? NSWindow === mainWindow else { return }
        updateMainWindowVisibility()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        MainWindowModel.shared.setWindowVisible(false)
        if let monitor = titlebarDoubleClickMonitor {
            NSEvent.removeMonitor(monitor)
            titlebarDoubleClickMonitor = nil
        }
        for obs in mainWindowObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        mainWindowObservers.removeAll()
        window.contentView = nil
        mainWindow = nil
    }

    func windowWillMiniaturize(_ notification: Notification) {
        guard notification.object as? NSWindow === mainWindow else { return }
        MainWindowModel.shared.setWindowVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard notification.object as? NSWindow === mainWindow else { return }
        updateMainWindowVisibility()
    }

    func applicationDidHide(_ notification: Notification) {
        updateMainWindowVisibility()
    }

    func applicationDidUnhide(_ notification: Notification) {
        updateMainWindowVisibility()
    }

    private func updateMainWindowVisibility() {
        guard let window = mainWindow else { return }
        MainWindowModel.shared.setWindowVisible(
            window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible) && !NSApp.isHidden
        )
    }

    /// Handles double-clicking in the top 56pt titlebar/header strip of `mainWindow`
    /// so `.fullSizeContentView` + `NSHostingView` still supports native macOS
    /// titlebar double-click to Zoom (Maximize ↔ Compact 980×660) or Minimize.
    private func installTitlebarDoubleClickMonitor(for window: NSWindow) {
        if let existing = titlebarDoubleClickMonitor {
            NSEvent.removeMonitor(existing)
            titlebarDoubleClickMonitor = nil
        }
        titlebarDoubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self, weak window] event in
            guard let self, let window, event.window === window, event.clickCount == 2 else {
                return event
            }
            let loc = event.locationInWindow
            let topBandHeight: CGFloat = 56
            guard loc.y >= window.frame.height - topBandHeight else {
                return event
            }
            // Ignore double-clicks directly on the traffic light buttons (x < 92, top 42pt)
            if loc.x < 92 && loc.y >= window.frame.height - 42 {
                return event
            }
            // Ignore double-clicks on interactive controls (buttons, switches, text fields)
            if let hit = window.contentView?.hitTest(loc), Self.isInteractiveControl(hit) {
                return event
            }
            MainActor.assumeIsolated {
                self.handleTitlebarDoubleClick(on: window)
            }
            return nil
        }
    }

    private static func isInteractiveControl(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let v = current {
            if v is NSControl || v is NSTextView {
                return true
            }
            let className = NSStringFromClass(type(of: v))
            if className.contains("Button") || className.contains("Toggle") || className.contains("Switch") {
                return true
            }
            current = v.superview
        }
        return false
    }

    private func handleTitlebarDoubleClick(on window: NSWindow) {
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        if action.caseInsensitiveCompare("None") == .orderedSame {
            return
        }
        if action.caseInsensitiveCompare("Minimize") == .orderedSame {
            window.performMiniaturize(nil)
            return
        }
        toggleMainWindowZoom(window)
    }

    func toggleMainWindowZoom(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let current = window.frame
        let isCurrentlyMaximized = current.width >= visible.width - 24 && current.height >= visible.height - 24

        if isCurrentlyMaximized {
            let compact: NSRect
            if let saved = preZoomCompactFrame,
               saved.width < visible.width - 40 || saved.height < visible.height - 40 {
                compact = saved
            } else {
                let w = min(980, visible.width - 80)
                let h = min(660, visible.height - 80)
                compact = NSRect(
                    x: round(visible.midX - w / 2),
                    y: round(visible.midY - h / 2),
                    width: w,
                    height: h
                )
            }
            window.setFrame(compact, display: true, animate: true)
        } else {
            preZoomCompactFrame = current
            window.setFrame(visible, display: true, animate: true)
        }
    }

    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        toggleMainWindowZoom(window)
        return false
    }

    @objc private func restartServerAction() {
        MLXServerController.shared.restart(modelId: ModelManager.shared.activeModelId)
        Task { await EngineStatus.shared.refresh() }
    }

    @objc private func quitAction() {
        NSApplication.shared.terminate(nil)
    }
}
