import SwiftUI

/// Extensible plugin contract for any Loki feature module (`Writing`, `Voice`,
/// `Keep Awake`, `Clipboard`, and future modules). Conforming a new module
/// registers its identity, sidebar badge, lifecycle, and page view in one place.
@MainActor
public protocol LokiFeatureModule: Identifiable {
    var id: String { get }
    var title: String { get }
    var symbol: String { get }
    var tint: Color { get }
    var section: MainSection { get }
    var isEnabled: Bool { get set }
    var sidebarStatusText: String { get }
    var requiresLocalModel: Bool { get }
    func makeDetailView() -> AnyView
}

/// Central registry of feature modules so sidebar badges, demand checks, and
/// future module extensions share one source of truth.
@MainActor
public enum LokiModuleRegistry {
    public static var registeredIds: [String] {
        LokiModules.current().map(\.id)
    }

    public static func sidebarStatus(for section: MainSection) -> (text: String, isOn: Bool)? {
        let window = MainWindowModel.shared
        let stt = SpeechToTextService.shared
        let caffeinate = CaffeinateService.shared
        let clipboard = ClipboardService.shared
        let windows = WindowSnapService.shared
        let prompts = PromptStore.shared
        switch section {
        case .writing, .applications, .history:
            return (window.writingEnabled ? "On" : "Off", window.writingEnabled)
        case .voice:
            return (stt.isRecording ? "Recording" : (stt.isEnabled ? "On" : "Off"), stt.isEnabled)
        case .caffeinate:
            return (caffeinate.sidebarText, caffeinate.isActive)
        case .clipboard:
            return (clipboard.isEnabled ? "On" : "Off", clipboard.isEnabled)
        case .windows:
            return (windows.isEnabled ? "On" : "Off", windows.isEnabled)
        case .prompts:
            return (prompts.isEnabled ? "On" : "Off", prompts.isEnabled)
        case .redact:
            let redact = RedactService.shared
            return (redact.isEnabled ? "On" : "Off", redact.isEnabled)
        case .cleaner:
            let count = AppCleanerService.shared.installedAppsCount
            guard count > 0 else { return nil }
            return ("\(count) apps", false)
        case .disk:
            let free = DiskAnalyzerService.shared.freeVolumeBytes
            let freeGB = Double(free) / 1_000_000_000.0
            guard free > 0 else { return nil }
            return ("\(Int(freeGB.rounded())) GB free", false)
        case .stats:
            let cpuPct = SystemStatsService.shared.cpu.overallPercent
            return (cpuPct > 0 ? "\(Int(cpuPct.rounded()))% CPU" : "Live", false)
        case .devMonitor:
            let stats = SystemStatsService.shared
            // Quiet until both scans have measured something; never claim a state it hasn't read.
            guard stats.hasScannedAgents && stats.hasScannedPorts else { return nil }
            let agents = stats.activeAgents.count
            let ports = stats.listeningPorts.count
            let orphans = stats.orphanedProcesses.count
            if agents > 0 {
                return ("\(String(agents)) \(agents == 1 ? "agent" : "agents")", true)
            }
            if orphans > 0 {
                return ("\(String(orphans)) orphaned", true)
            }
            if ports > 0 {
                return ("\(String(ports)) \(ports == 1 ? "port" : "ports")", false)
            }
            return nil
        case .permissions:
            let perms = PermissionsModel.shared
            return ("\(perms.requiredGrantedCount)/\(perms.requiredPermissionCount)", perms.allRequiredGranted)
        default:
            return nil
        }
    }
}

/// One module as shown in the menu bar popover and on the Dashboard (`ModuleDock`).
/// Adding a module = adding one entry in `LokiModules.current()`.
/// Modules that aren't built yet ("Soon") appear only in the sidebar and
/// on their own page, not here (design system §3); none are left today.
struct ModuleItem: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let tint: Color
    let detail: String
    let isOn: Binding<Bool>
    /// Optional quick control shown before the switch while on (e.g. a duration menu).
    var accessory: AnyView? = nil
    /// Where its settings live in the main window.
    var section: MainSection? = nil
}

@MainActor
enum LokiModules {
    static func current() -> [ModuleItem] {
        let window = MainWindowModel.shared
        let stt = SpeechToTextService.shared
        let caffeinate = CaffeinateService.shared
        let clipboard = ClipboardService.shared
        let windows = WindowSnapService.shared
        let prompts = PromptStore.shared
        return [
            ModuleItem(id: "writing", title: "Writing", symbol: "character.cursor.ibeam", tint: UI.writingAccent,
                       detail: window.writingEnabled ? "Tap Right ⌥ for suggestions" : "Off",
                       isOn: Binding(get: { window.writingEnabled }, set: { window.writingEnabled = $0 }),
                       section: .writing),
            ModuleItem(id: "voice", title: "Voice", symbol: stt.isRecording ? "waveform.circle.fill" : "waveform",
                       tint: UI.voiceAccent,
                       detail: !stt.isEnabled ? "Off"
                           : (stt.isRecording ? (stt.partialTranscript.isEmpty ? "Listening…" : stt.partialTranscript)
                                              : "Hold Right ⌘ to dictate"),
                       isOn: Binding(get: { stt.isEnabled }, set: { stt.isEnabled = $0 }),
                       section: .voice),
            ModuleItem(id: "caffeinate", title: "Keep Awake",
                       symbol: caffeinate.isActive ? "cup.and.saucer.fill" : "cup.and.saucer",
                       tint: UI.caffeinateAccent,
                       detail: caffeinate.tileText,
                       isOn: Binding(get: { caffeinate.isActive }, set: { caffeinate.setActive($0) }),
                       accessory: AnyView(CaffeinateDurationMenu()),
                       section: .caffeinate),
            ModuleItem(id: "clipboard", title: "Clipboard", symbol: "doc.on.clipboard", tint: UI.clipboardAccent,
                       detail: !clipboard.isEnabled ? "Off"
                           : (clipboard.isPaused ? "Paused · \(clipboard.items.count) saved"
                              : "\(clipboard.items.count) saved · \(ShortcutStore.shared.display(.clipboard)) opens history"),
                       isOn: Binding(get: { clipboard.isEnabled }, set: { clipboard.isEnabled = $0 }),
                       section: .clipboard),
            ModuleItem(id: "windows", title: "Windows", symbol: "uiwindow.split.2x1", tint: UI.windowsAccent,
                       detail: !windows.isEnabled ? "Off"
                           : (ShortcutStore.shared.activeCombo(.windowPicker).map { "\($0.display) or ⌃⌥ to snap" } ?? "⌃⌥ keys · edge snap"),
                       isOn: Binding(get: { windows.isEnabled }, set: { windows.isEnabled = $0 }),
                       section: .windows),
            ModuleItem(id: "prompts", title: "Snippets", symbol: "text.bubble", tint: UI.promptsAccent,
                       detail: !prompts.isEnabled ? "Off"
                           : "\(prompts.prompts.count) saved\(ShortcutStore.shared.activeCombo(.prompts).map { " · \($0.display) opens prompts" } ?? "")",
                       isOn: Binding(get: { prompts.isEnabled }, set: { prompts.isEnabled = $0 }),
                       section: .prompts),
            ModuleItem(id: "cleaner", title: MainSection.cleaner.title, symbol: MainSection.cleaner.symbolName, tint: UI.cleanerAccent,
                       detail: "\(AppCleanerService.shared.installedAppsCount) apps · \(AppCleanerService.shared.orphanedAppsCount) leftovers",
                       isOn: .constant(true),
                       section: .cleaner),
            ModuleItem(id: "disk", title: MainSection.disk.title, symbol: MainSection.disk.symbolName, tint: UI.diskAccent,
                       detail: "\(Int((Double(DiskAnalyzerService.shared.freeVolumeBytes) / 1_000_000_000.0).rounded())) GB free",
                       isOn: .constant(true),
                       section: .disk),
            ModuleItem(id: "power", title: MainSection.power.title, symbol: MainSection.power.symbolName, tint: UI.lokiGreen,
                       detail: "Battery charge, health, and cycles", isOn: .constant(true), section: .power),
            ModuleItem(id: "stats", title: MainSection.stats.title, symbol: MainSection.stats.symbolName, tint: UI.statsAccent,
                       detail: "\(Int(SystemStatsService.shared.cpu.overallPercent.rounded()))% CPU · \(SystemStatsService.shared.memory.usedFormatted) RAM",
                       isOn: Binding(get: { !SystemStatsService.shared.isPaused }, set: { SystemStatsService.shared.setPaused(!$0) }),
                       section: .stats),
        ]
    }
}

/// Keep Awake's length menu (shown while it's on): the same items as
/// `KeepAwakeMenu` in the right-click menu and the menu bar cup.
struct CaffeinateDurationMenu: View {
    @Bindable private var caffeinate = CaffeinateService.shared
    /// Shown as the menu's label with a chevron (the popover); nil keeps the timer icon.
    var title: String? = nil

    init(title: String? = nil) {
        self.title = title
    }

    var body: some View {
        Menu {
            ForEach(CaffeinatePreset.all) { preset in
                Button(KeepAwakeText.lengthTitle(preset.seconds)) {
                    caffeinate.selectPreset(preset.seconds, activateImmediately: true)
                }
            }
            Menu("While an app runs") {
                ForEach(KeepAwakeMenu.runningApps(), id: \.processIdentifier) { app in
                    Button(app.localizedName ?? app.bundleIdentifier ?? "") {
                        if let id = app.bundleIdentifier { caffeinate.start(.whenAppQuits(bundleID: id, name: app.localizedName ?? id)) }
                    }
                }
            }
            Button("Custom…") { AppDelegate.shared?.openMainWindow(section: .caffeinate) }
            Divider()
            Toggle("Keep display on", isOn: $caffeinate.preventDisplaySleep)
        } label: {
            if let title {
                Text(title)
                    .font(UI.secondaryFont)
                    .lineLimit(1)
                    .foregroundStyle(UI.textSecondary)
            } else {
                Image(systemName: "timer")
                    .font(.system(size: 12))
                    .foregroundStyle(UI.textSecondary)
                    .frame(width: 24, height: 24)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(title == nil ? .hidden : .visible)
        .fixedSize(horizontal: title == nil, vertical: true)
        .pointerCursor()
        .actionTooltip("Choose a Keep Awake duration")
        .accessibilityLabel("Keep awake for")
    }
}
