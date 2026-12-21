import AppKit
import SwiftUI

/// Primary navigation sections of the Loki Super App window.
public enum MainSection: String, CaseIterable, Identifiable, Hashable {
    case home
    case writing
    case voice
    case caffeinate
    case clipboard
    case windows
    case prompts
    case redact
    case cleaner
    case disk
    case stats
    case power
    case devMonitor
    case models
    case permissions
    case settings
    // Legacy aliases retained for deep-linking into Writing subtabs
    case applications
    case history

    public var id: String { rawValue }

    public static var overviewSections: [MainSection] { [.home] }
    public static var moduleSections: [MainSection] { [.writing, .voice, .caffeinate, .clipboard, .windows, .prompts, .redact] }
    public static var utilitySections: [MainSection] { [.power, .cleaner, .disk, .stats, .devMonitor] }
    public static var systemSections: [MainSection] { [.models, .permissions, .settings] }

    public var title: String {
        switch self {
        case .home: return "Dashboard"
        case .writing: return "Writing"
        case .voice: return "Voice"
        case .caffeinate: return "Keep Awake"
        case .clipboard: return "Clipboard"
        case .windows: return "Windows"
        case .prompts: return "Snippets"
        case .redact: return "Redact"
        case .cleaner: return "App Manager"
        case .disk: return "Disk Analyzer"
        case .stats: return "System Stats"
        case .power: return "Power"
        case .devMonitor: return "Dev Monitor"
        case .models: return "Models"
        case .permissions: return "Permissions"
        case .settings: return "Settings"
        case .applications: return "Applications"
        case .history: return "History"
        }
    }

    /// Page colour (design system §1): modules keep their identity colour,
    /// Dashboard is white, Models teal, Permissions green, Settings grey (nil).
    public var accent: Color? {
        switch self {
        case .home: return UI.textPrimary
        case .writing, .applications, .history: return UI.writingAccent
        case .voice: return UI.voiceAccent
        case .caffeinate: return UI.caffeinateAccent
        case .clipboard: return UI.clipboardAccent
        case .windows: return UI.windowsAccent
        case .prompts: return UI.promptsAccent
        case .redact: return UI.redactAccent
        case .cleaner: return UI.cleanerAccent
        case .disk: return UI.diskAccent
        case .stats: return UI.statsAccent
        case .power: return UI.lokiGreen
        case .devMonitor: return UI.devMonitorAccent
        case .models: return UI.modelsAccent
        case .permissions: return UI.modelsAccent
        case .settings: return nil
        }
    }

    /// Shown as "Beta" beside the sidebar title.
    public var isBeta: Bool { self == .redact }

    public var symbolName: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .writing: return "character.cursor.ibeam"
        case .voice: return "waveform"
        case .caffeinate: return "cup.and.saucer"
        case .clipboard: return "doc.on.clipboard"
        case .windows: return "uiwindow.split.2x1"
        case .prompts: return "text.bubble"
        case .redact: return "eye.slash"
        case .cleaner: return "app.badge"
        case .disk: return "internaldrive"
        case .stats: return "gauge.with.needle"
        case .power: return "battery.75percent"
        case .devMonitor: return "hammer.circle"
        case .models: return "cpu"
        case .permissions: return "lock.shield"
        case .settings: return "gearshape"
        case .applications: return "square.grid.2x2"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

/// Window-scoped UI state.
@Observable
@MainActor
public final class MainWindowModel {
    public static let shared = MainWindowModel()

    private static let sectionKey = "mainWindowSection"
    private static let appearanceKey = "appAppearance"

    public var appearance: AppAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey)
            AppDelegate.shared?.applyAppearance(appearance)
        }
    }

    public var selection: MainSection? {
        didSet {
            if let selection {
                UserDefaults.standard.set(selection.rawValue, forKey: Self.sectionKey)
            }
            ActionFeedbackStore.shared.cancelConfirm()
            InfoTooltipPanel.shared.dismissAll()
            if selection != oldValue, isWindowVisible { updateStatsVisibility() }
        }
    }

    private(set) var isWindowVisible = false

    func setWindowVisible(_ visible: Bool) {
        guard isWindowVisible != visible else { return }
        isWindowVisible = visible
        updateStatsVisibility()
    }

    private func updateStatsVisibility() {
        SystemStatsService.shared.setMainWindowPage(isWindowVisible ? (selection ?? .home) : nil)
    }

    public static let developerEmail = "hi@uday.cc"

    public var writingSubtab: WritingSubtab = .preferences
    public var hoveredSection: MainSection? = nil
    public var hoveredFeedback: Bool = false
    public var isShowingFeedbackPopup: Bool = false
    public var copiedFeedbackEmail: Bool = false

    /// Dashboard: last-known Accessibility grant state.
    public var accessibilityTrusted = false

    /// Mirrors of `SelectionAffordanceController` state.
    public var iconAnchor: IconAnchor {
        didSet {
            if iconAnchor != oldValue {
                SelectionAffordanceController.shared.setAnchor(iconAnchor)
            }
        }
    }
    public var iconHidden: Bool {
        didSet {
            if iconHidden != oldValue {
                SelectionAffordanceController.shared.setIconHidden(iconHidden)
            }
        }
    }
    /// Writing master switch: hotkeys, floating icon, Right ⌥ tap, and (with
    /// Voice AI polish also off) the Gemma server.
    public var writingEnabled: Bool = WritingModule.isEnabled {
        didSet {
            guard writingEnabled != oldValue else { return }
            UserDefaults.standard.set(writingEnabled, forKey: WritingModule.enabledKey)
            let affordance = SelectionAffordanceController.shared
            if writingEnabled { affordance.start() } else { affordance.stop() }
            if !writingEnabled { FloatingPanelController.shared.hide() }
            HotkeyManager.shared.reload()
            MLXServerController.shared.syncWithDemand()
        }
    }
    public var showFloatingIcon: Bool {
        get { !iconHidden }
        set { iconHidden = !newValue }
    }
    public var rememberLastTone: Bool {
        didSet {
            if rememberLastTone != oldValue {
                SuggestionsViewModel.rememberLastTone = rememberLastTone
            }
        }
    }
    public var defaultTone: TonePreset {
        didSet {
            if defaultTone != oldValue {
                SuggestionsViewModel.defaultTone = defaultTone
            }
        }
    }
    public var showInMenuBar: Bool {
        didSet {
            if showInMenuBar != oldValue {
                AppDelegate.showInMenuBar = showInMenuBar
            }
        }
    }
    public var showInDock: Bool {
        didSet {
            if showInDock != oldValue {
                AppDelegate.showInDock = showInDock
            }
        }
    }
    public var copiedManualCommand = false

    private init() {
        let savedAppearance = UserDefaults.standard.string(forKey: Self.appearanceKey)
            .flatMap(AppAppearance.init(rawValue:)) ?? .dark
        self.appearance = savedAppearance
        let raw = UserDefaults.standard.string(forKey: Self.sectionKey)
        let saved = raw.flatMap(MainSection.init(rawValue:)) ?? .home
        switch saved {
        case .applications:
            selection = .writing
            writingSubtab = .applications
        case .history:
            selection = .writing
            writingSubtab = .history
        default:
            selection = saved
        }
        let controller = SelectionAffordanceController.shared
        iconAnchor = controller.anchor
        iconHidden = controller.isIconHidden
        rememberLastTone = SuggestionsViewModel.rememberLastTone
        defaultTone = SuggestionsViewModel.defaultTone
        showInMenuBar = AppDelegate.showInMenuBar
        showInDock = AppDelegate.showInDock
    }

    public func openWriting(subtab: WritingSubtab) {
        writingSubtab = subtab
        selection = .writing
    }

    public func syncFromController() {
        let controller = SelectionAffordanceController.shared
        if iconAnchor != controller.anchor { iconAnchor = controller.anchor }
        if iconHidden != controller.isIconHidden { iconHidden = controller.isIconHidden }
        if rememberLastTone != SuggestionsViewModel.rememberLastTone {
            rememberLastTone = SuggestionsViewModel.rememberLastTone
        }
        if defaultTone != SuggestionsViewModel.defaultTone {
            defaultTone = SuggestionsViewModel.defaultTone
        }
        if showInMenuBar != AppDelegate.showInMenuBar {
            showInMenuBar = AppDelegate.showInMenuBar
        }
        if showInDock != AppDelegate.showInDock {
            showInDock = AppDelegate.showInDock
        }
    }

    public func refreshAccessibility(prompt: Bool) {
        accessibilityTrusted = AccessibilityService.shared.checkAccessibilityPermissions(promptIfNeeded: prompt)
    }
}

public struct MainWindowView: View {
    private enum SidebarGroup: String, CaseIterable, Hashable {
        case modules = "Modules"
        case utilities = "Utilities"
        case system = "System"

        var sections: [MainSection] {
            switch self {
            case .modules: MainSection.moduleSections
            case .utilities: MainSection.utilitySections
            case .system: MainSection.systemSections
            }
        }
    }

    @Bindable private var model = MainWindowModel.shared
    private var engine = EngineStatus.shared
    private var updates = UpdateChecker.shared
    @Bindable private var caffeinate = CaffeinateService.shared
    @Bindable private var stt = SpeechToTextService.shared
    @Bindable private var feedback = ActionFeedbackStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var feedbackButtonFocused: Bool
    @AccessibilityFocusState private var feedbackButtonAccessibilityFocused: Bool
    @State private var expandedSidebarGroups = Set(SidebarGroup.allCases)

    static let minimumSize = NSSize(width: 880, height: 560)

    public init() {}

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 212)
                .frame(maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: .top)

            Rectangle().fill(UI.hairline).frame(width: 1)
                .ignoresSafeArea(.container, edges: .top)
            detail
                .id(model.selection ?? .home)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: .top)
        }
        .disabled(model.isShowingFeedbackPopup)
        .accessibilityHidden(model.isShowingFeedbackPopup)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .background(UI.sidebarBackground)
        .tint(UI.lokiGreen)
        .preferredColorScheme(model.appearance.colorScheme)
        .sheet(isPresented: $model.isShowingFeedbackPopup, onDismiss: {
            feedbackButtonFocused = true
            feedbackButtonAccessibilityFocused = true
        }) {
            FeedbackSheet(model: model)
        }
        .focusEffectDisabled()
        .task { await engine.refresh() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LokiAppBadge(size: 25)
                Text("Loki").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(UI.textPrimary)
                Spacer()
            }
            .padding(.horizontal, UI.spaceLG)
            // The full-size content view starts behind the unified titlebar.
            // Keep the brand below its 52pt traffic-light strip.
            .padding(.top, 56)
            .padding(.bottom, 11)

            navRow(.home)
                .padding(.horizontal, UI.spaceSM)
                .padding(.bottom, UI.spaceSM)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(SidebarGroup.allCases, id: \.self) { group in
                            sidebarGroup(group)
                        }
                    }
                    .padding(.horizontal, UI.spaceSM)
                    .padding(.bottom, 10)
                }
                .onChange(of: model.selection, initial: true) { _, selection in
                    let target = sidebarTarget(for: selection)
                    if let group = sidebarGroup(containing: target) {
                        expandedSidebarGroups.insert(group)
                    }
                    DispatchQueue.main.async {
                        proxy.scrollTo(target)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            if let version = updates.availableVersion {
                sidebarUpdateCard(version: version)
                    .padding(.horizontal, UI.spaceSM)
                    .padding(.bottom, 6)
            }
            Divider().padding(.horizontal, UI.spaceMD)
            sidebarFeedbackRow
                .padding(.horizontal, UI.spaceSM)
                .padding(.top, UI.spaceXS)
            sidebarEngineCard
                .padding(.horizontal, UI.spaceSM)
                .padding(.bottom, 7)
        }
    }

    private var sidebarEngineCard: some View {
        let isModelsSelected = (model.selection == .models)
        let stateColor: Color = engine.isOnline
            ? UI.lokiGreen
            : (engine.isProblem ? UI.stateError : UI.textTertiary)
        let sizeText: String = {
            guard let info = engine.activeModelInfo else { return "On-Device" }
            if info.isBuiltInAppleModel { return "Built-in · On-Device" }
            let ram = info.ramRequired.replacingOccurrences(of: " RAM", with: "")
            return "\(info.sizeDisplay) · \(ram)"
        }()

        return Button {
            model.selection = .models
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "cpu")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(UI.iconGray)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(engine.shortModelName)
                        .font(UI.cardTitleFont)
                        .foregroundStyle(UI.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(stateColor)
                            .frame(width: 6, height: 6)
                        Text(engine.stateWord)
                            .font(UI.captionFont.monospacedDigit())
                            .foregroundStyle(engine.isOnline ? UI.textSecondary : (engine.isProblem ? UI.stateError : UI.textSecondary))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(SidebarNavButtonStyle())
        .background(RoundedRectangle(cornerRadius: UI.controlRadius).fill(isModelsSelected ? UI.navSelectedFill : .clear))
        .actionTooltip("\(engine.shortModelName) · \(sizeText) · Open Models")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(engine.shortModelName), \(engine.stateWord), \(sizeText)")
    }

    private func sidebarGroup(containing section: MainSection) -> SidebarGroup? {
        SidebarGroup.allCases.first { $0.sections.contains(section) }
    }

    private func sidebarTarget(for selection: MainSection?) -> MainSection {
        switch selection ?? .home {
        case .applications, .history: return .writing
        default: return selection ?? .home
        }
    }

    @ViewBuilder
    private func sidebarGroup(_ group: SidebarGroup) -> some View {
        let expanded = expandedSidebarGroups.contains(group)
        let selected = sidebarTarget(for: model.selection)
        VStack(alignment: .leading, spacing: 1) {
            Button {
                withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                    if expanded {
                        expandedSidebarGroups.remove(group)
                    } else {
                        expandedSidebarGroups.insert(group)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(group.rawValue)
                        .font(UI.captionFont)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(UI.textMuted)
                .padding(.leading, 10)
                .padding(.trailing, UI.spaceSM)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .actionTooltip("\(expanded ? "Hide" : "Show") \(group.rawValue.lowercased())", placement: .trailing)
            .accessibilityLabel(group.rawValue)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isHeader)

            if expanded {
                ForEach(group.sections) { section in
                    navRow(section).id(section)
                }
            } else if group.sections.contains(selected) {
                navRow(selected).id(selected)
            }
        }
    }

    /// A newer version was found: one click opens the update window.
    private func sidebarUpdateCard(version: String) -> some View {
        Button {
            InfoTooltipPanel.shared.dismissAll()
            updates.update()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(UI.lokiGreen)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(updates.isReadyToInstall ? "Loki \(version) is ready" : "Loki \(version) is available")
                        .font(UI.cardTitleFont)
                        .foregroundStyle(UI.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(updates.isReadyToInstall ? "Restart to update" : "Download and update")
                        .font(UI.captionFont)
                        .foregroundStyle(UI.lokiGreen)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous))
        }
        .buttonStyle(SidebarNavButtonStyle())
        .background(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous).fill(UI.lokiGreen.opacity(0.14)))
        .actionTooltip(updates.isReadyToInstall
                       ? "Loki \(version) is downloaded. Install it and reopen Loki"
                       : "See what is new in Loki \(version), then download and install it", placement: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(updates.isReadyToInstall
                            ? "Loki \(version) is ready. Restart to update"
                            : "Loki \(version) is available. Download and update")
    }

    private var sidebarFeedbackRow: some View {
        let hoverId = "nav.feedback"
        let hovered = model.hoveredFeedback || feedback.hoveredKey == hoverId
        let selected = model.isShowingFeedbackPopup
        return Button {
            InfoTooltipPanel.shared.dismissAll()
            model.copiedFeedbackEmail = false
            model.isShowingFeedbackPopup = true
        } label: {
            SidebarRowLabel(
                title: "Feedback",
                selected: selected,
                hovered: hovered
            ) {
                Image(systemName: "envelope")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(selected ? .semibold : .medium)
                    .frame(width: 15, height: 15)
                    .foregroundStyle(selected || hovered ? UI.textPrimary : UI.iconGray)
                    .scaleEffect(hovered && !selected && !reduceMotion ? 1.05 : 1.0)
            }
        }
        .buttonStyle(SidebarNavButtonStyle())
        .focusable(true, interactions: [.activate, .edit])
        .focused($feedbackButtonFocused)
        .accessibilityFocused($feedbackButtonAccessibilityFocused)
        .onHover { inside in
            model.hoveredFeedback = inside
        }
        .actionTooltip("Send feedback", hoverId: hoverId, placement: .trailing)
        .accessibilityLabel("Feedback")
    }

    private func navRow(_ section: MainSection) -> some View {
        let current = model.selection ?? .home
        let selected = current == section
            || (section == .writing && (current == .applications || current == .history))
        let hoverId = "nav.\(section.rawValue)"
        let hovered = model.hoveredSection == section || feedback.hoveredKey == hoverId
        return Button {
            InfoTooltipPanel.shared.dismissAll()
            model.selection = section
        } label: {
            SidebarRowLabel(
                title: section.title,
                tag: section.isBeta ? "Beta" : nil,
                tagTint: section.accent ?? UI.textSecondary,
                selected: selected,
                hovered: hovered
            ) {
                // Every symbol is fitted into a box at one weight so wide
                // glyphs (cup) and thin ones (sparkles, waveform) read as the
                // same size; square glyphs get a smaller box (optical sizing)
                // because they fill all of it.
                let box: CGFloat = switch section {
                case .home, .models: 14
                case .settings: 15
                default: 16
                }
                Image(systemName: section.symbolName)
                    .resizable()
                    .symbolVariant(selected ? .fill : .none)
                    .scaledToFit()
                    .fontWeight(selected ? .semibold : .medium)
                    .frame(width: box, height: box)
                    .foregroundStyle(selected || hovered ? UI.textPrimary : UI.iconGray)
                    .scaleEffect(hovered && !selected && !reduceMotion ? 1.05 : 1.0)
            } trailing: {
                ViewThatFits(in: .horizontal) {
                    sidebarTrailingBadge(for: section, isRowSelected: selected || hovered)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
        }
        .buttonStyle(SidebarNavButtonStyle())
        .actionTooltip(navTooltip(for: section), hoverId: hoverId, placement: .trailing)
        .onHover { inside in
            if inside {
                model.hoveredSection = section
            } else if model.hoveredSection == section {
                model.hoveredSection = nil
            }
        }
        .accessibilityLabel(section.isBeta ? "\(section.title), Beta" : section.title)
        .accessibilityValue(LokiModuleRegistry.sidebarStatus(for: section)?.text ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func navTooltip(for section: MainSection) -> String {
        let keys = ShortcutStore.shared
        switch section {
        case .home:
            return "Dashboard · Activity and overview"
        case .writing, .applications, .history:
            return "Writing · \(keys.writingGestureKey.label) to rewrite"
        case .voice:
            return "Voice · \(keys.voiceGestureKey.label) to dictate"
        case .caffeinate:
            return "Keep Awake · Prevent Mac sleep"
        case .clipboard:
            return "Clipboard · \(keys.display(.clipboard)) for history"
        case .windows:
            return "Windows · \(keys.display(.windowPicker)) to snap"
        case .prompts:
            return "Snippets · \(keys.display(.prompts)) for saved snippets"
        case .redact:
            return "Redact · Hide secrets from Claude Code"
        case .cleaner:
            return "App Manager · Manage applications, architecture, and clean debris"
        case .disk:
            return "Disk Analyzer · APFS storage breakdown and developer cache purger"
        case .stats:
            return "System Stats · Real-time CPU, RAM, and network telemetry"
        case .power:
            return "Power · Battery charge, estimates, health, and cycles"
        case .devMonitor:
            return "Dev Monitor · Active AI agents, ports, and dev processes"
        case .models:
            return "Models · On-device AI engine"
        case .permissions:
            return "Permissions · macOS access status"
        case .settings:
            return "Settings · Startup and global shortcuts (⌘,)"
        }
    }

    /// Every sidebar icon wears its page colour (identity); on/off is the
    /// plain text at the end of the row, never the colour.
    /// Quiet trailing status: routine On/Off uses plain muted text (no stacked
    /// traffic-light dots, and Off is never red); a live dot appears only when a
    /// session is actively running (Voice recording, Keep Awake active) or when
    /// required permissions are missing.
    @ViewBuilder
    private func sidebarTrailingBadge(for section: MainSection, isRowSelected: Bool) -> some View {
        if let state = LokiModuleRegistry.sidebarStatus(for: section) {
            let dotColor: Color? = {
                switch section {
                case .voice where stt.isRecording:
                    return UI.voiceAccent
                case .caffeinate where caffeinate.isActive:
                    return UI.lokiGreen
                case .permissions where !state.isOn:
                    return UI.stateError
                default:
                    return nil
                }
            }()
            let textColor: Color = {
                if section == .permissions && !state.isOn {
                    return UI.stateError
                }
                if state.isOn {
                    return isRowSelected ? UI.textSecondary : UI.textMuted
                }
                return UI.textMuted
            }()
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5.5, height: 5.5)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                // The row itself and its switch already communicate routine
                // enabled state, and a live dot needs no "On" beside it (no
                // dot-and-word badges). Keep exceptional states and live readings.
                if state.text != "On" {
                    let compact = section == .disk ? state.text.replacingOccurrences(of: " GB free", with: " GB")
                        : section == .stats ? state.text.replacingOccurrences(of: "% CPU", with: "%") : state.text
                    Text(compact)
                        .font(.system(size: 11, weight: state.isOn ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .animation(reduceMotion ? nil : UI.Motion.quick, value: state.isOn)
            .animation(reduceMotion ? nil : UI.Motion.quick, value: state.text)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection ?? .home {
        case .home:
            HomeView()
        case .writing, .applications, .history:
            WritingModuleView()
        case .voice:
            SpeechToTextView()
        case .caffeinate:
            CaffeinateView()
        case .clipboard:
            ClipboardView()
        case .windows:
            WindowManagerView()
        case .prompts:
            PromptsView()
        case .redact:
            RedactView()
        case .cleaner:
            AppCleanerView()
        case .disk:
            DiskAnalyzerView()
        case .stats:
            SystemStatsView()
        case .power:
            PowerView()
        case .devMonitor:
            DevMonitorView()
        case .models:
            ModelManagerView()
        case .permissions:
            PermissionsView()
        case .settings:
            SettingsView()
        }
    }
}

private struct SidebarRowLabel<Icon: View, Trailing: View>: View {
    let title: String
    /// A small badge after the title ("Beta"), in the page's colour.
    let tag: String?
    var tagTint: Color = UI.textSecondary
    let selected: Bool
    let hovered: Bool
    @ViewBuilder var icon: Icon
    @ViewBuilder var trailing: Trailing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        title: String,
        tag: String? = nil,
        tagTint: Color = UI.textSecondary,
        selected: Bool,
        hovered: Bool,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.tag = tag
        self.tagTint = tagTint
        self.selected = selected
        self.hovered = hovered
        self.icon = icon()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 20, alignment: .center)
            Text(title)
                .font(selected ? UI.bodyMediumFont : UI.bodyFont)
                .foregroundStyle(selected || hovered ? UI.textPrimary : UI.textSecondary)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            if let tag {
                Text(tag.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(tagTint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(tagTint.opacity(0.14)))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(tagTint.opacity(0.35), lineWidth: 0.5))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                .fill(selected ? UI.navSelectedFill : (hovered ? UI.navHoverFill : Color.clear))
        )
        .contentShape(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous))
        .animation(reduceMotion ? nil : UI.Motion.quick, value: selected)
        .animation(reduceMotion ? nil : UI.Motion.instant, value: hovered)
    }
}

private struct SidebarNavButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .overlay(alignment: .bottom) { ButtonFocusCue() }
            .overlay(
                RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                    .fill(UI.insetFill.opacity(pressed ? 1.2 : 0))
                    .allowsHitTesting(false)
            )
            .scaleEffect(pressed && !reduceMotion ? 0.98 : 1.0)
            .offset(y: pressed && !reduceMotion ? 0.5 : 0)
            .animation(reduceMotion ? nil : UI.Motion.instant, value: pressed)
    }
}

private struct FeedbackSheet: View {
    @Bindable var model: MainWindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: UI.spaceLG) {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(UI.textSecondary)
                    .frame(width: 32, height: 32)
                    .insetWell()
                    .accessibilityHidden(true)

                Text("Send feedback")
                    .font(UI.titleFont)
                    .foregroundStyle(UI.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }

            Text("Email the developer to share feedback, report a bug, or request a feature.")
                .font(UI.secondaryFont)
                .foregroundStyle(UI.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Image(systemName: "envelope.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(UI.textTertiary)
                    .accessibilityHidden(true)
                Text(MainWindowModel.developerEmail)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(UI.textPrimary)
                    .textSelection(.enabled)
                Spacer()
            }
            .padding(.horizontal, UI.spaceMD)
            .padding(.vertical, UI.spaceSM)
            .insetWell()

            HStack {
                Spacer()
                FeedbackSheetActions(
                    copied: model.copiedFeedbackEmail,
                    onCopy: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(MainWindowModel.developerEmail, forType: .string)
                        model.copiedFeedbackEmail = true
                    },
                    onClose: { model.isShowingFeedbackPopup = false },
                    onEmail: {
                        if let url = URL(string: "mailto:\(MainWindowModel.developerEmail)?subject=Loki%20Feedback") {
                            NSWorkspace.shared.open(url)
                        }
                        model.isShowingFeedbackPopup = false
                    }
                )
                .fixedSize()
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

private struct FeedbackSheetActions: NSViewRepresentable {
    let copied: Bool
    let onCopy: () -> Void
    let onClose: () -> Void
    let onEmail: () -> Void

    func makeNSView(context: Context) -> ActionRow {
        ActionRow()
    }

    func updateNSView(_ row: ActionRow, context: Context) {
        row.copy.title = copied ? "Copied" : "Copy"
        row.onCopy = onCopy
        row.onClose = onClose
        row.onEmail = onEmail
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ActionRow, context: Context) -> CGSize? {
        nsView.fittingSize
    }

    final class ActionRow: NSStackView {
        let copy = ActionButton(title: "Copy", target: nil, action: nil)
        private let close = ActionButton(title: "Close", target: nil, action: nil)
        private let email = ActionButton(title: "Email developer…", target: nil, action: nil)

        var onCopy: (() -> Void)?
        var onClose: (() -> Void)?
        var onEmail: (() -> Void)?

        init() {
            super.init(frame: .zero)
            orientation = .horizontal
            distribution = .fill
            spacing = UI.spaceSM
            for button in [copy, close, email] {
                button.bezelStyle = .rounded
                button.target = self
                addArrangedSubview(button)
            }
            copy.action = #selector(copyAddress)
            copy.toolTip = "Copy email address"
            close.action = #selector(closeSheet)
            close.keyEquivalent = "\u{1b}"
            close.setAccessibilityLabel("Close feedback")
            close.toolTip = "Close feedback"
            email.action = #selector(openEmail)
            email.toolTip = "Open default email app"
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.initialFirstResponder = close
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                // SwiftUI can rebuild its key-view list while attaching a sheet.
                window.autorecalculatesKeyViewLoop = false
                self.copy.nextKeyView = self.close
                self.close.nextKeyView = self.email
                self.email.nextKeyView = self.copy
                window.makeFirstResponder(self.close)
            }
        }

        @objc private func copyAddress() { onCopy?() }
        @objc private func closeSheet() { onClose?() }
        @objc private func openEmail() { onEmail?() }
    }

    final class ActionButton: NSButton {
        override var acceptsFirstResponder: Bool { isEnabled }
        override var canBecomeKeyView: Bool { isEnabled }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift {
                let destination = modifiers.contains(.shift) ? previousKeyView : nextKeyView
                if let destination {
                    window?.makeFirstResponder(destination)
                    return
                }
            }
            super.keyDown(with: event)
        }
    }
}
