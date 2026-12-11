import AppKit
import Foundation
import SwiftUI

/// Metadata and live state for every macOS permission or helper Loki uses.
public struct PermissionSpec: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    public let modules: [String]
    public let isRequired: Bool
    public let summary: String
    public let whyNeeded: String
    public let privacyBoundary: String
    public let systemSettingsURL: String?

    public static let catalog: [PermissionSpec] = [
        PermissionSpec(
            id: "accessibility",
            title: "Accessibility",
            symbol: "hand.raised.fill",
            modules: ["Writing", "Voice", "Clipboard", "Windows", "Snippets"],
            isRequired: true,
            summary: "Read the focused text field, anchor cards at your caret, and replace text in place.",
            whyNeeded: "macOS isolates text fields across apps. Accessibility lets Loki find your typing cursor, read and replace text at your cursor without stealing focus, and handle popup keys (Esc, Return) while a card is open.",
            privacyBoundary: "Password fields are never read, checked, or modified.",
            systemSettingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ),
        PermissionSpec(
            id: "microphone",
            title: "Microphone",
            symbol: "mic.fill",
            modules: ["Voice"],
            isRequired: true,
            summary: "Capture your voice on-device while holding Right ⌘ or pressing ⌥D.",
            whyNeeded: "Streams audio from your chosen microphone into the on-device speech recognizer while the recording pill is visible.",
            privacyBoundary: "Audio stays in memory only during dictation and is never written to disk or sent over the network.",
            systemSettingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        ),
        PermissionSpec(
            id: "speech",
            title: "Speech recognition",
            symbol: "waveform",
            modules: ["Voice"],
            isRequired: true,
            summary: "Needed for Apple speech. Downloaded local speech models need Microphone access only.",
            whyNeeded: "Apple Speech converts your audio into text on-device before inserting it at your caret or passing it to your on-device model for optional grammar cleanup. Downloaded local speech models use the microphone directly.",
            privacyBoundary: "Runs 100% on-device via Apple's speech recognizer. Transcripts never leave your Mac.",
            systemSettingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        ),
        PermissionSpec(
            id: "lid-helper",
            title: "Closed-lid sleep helper",
            symbol: "laptopcomputer",
            modules: ["Keep Awake"],
            isRequired: false,
            summary: "Keep background tasks and AI agents running when the MacBook lid is closed.",
            whyNeeded: "macOS ignores user-space caffeinate assertions when the lid closes without an external display. Authorizing installs a one-line rule (/etc/sudoers.d/loki-keepawake) allowing only '/usr/bin/pmset -a disablesleep 0|1'.",
            privacyBoundary: "Automatically restores normal sleep on thermal pressure, at your battery floor, or when Loki quits.",
            systemSettingsURL: nil
        )
    ]
}

@Observable
@MainActor
public final class PermissionsModel {
    public static let shared = PermissionsModel()

    public private(set) var lidHelperAuthorized: Bool = false

    private init() {
        refresh()
    }

    public func refresh(promptAccessibility: Bool = false) {
        MainWindowModel.shared.refreshAccessibility(prompt: promptAccessibility)
        SpeechToTextService.shared.refreshPermissionStatus()
        lidHelperAuthorized = LidSleepController.isAuthorized()
    }

    public var requiredGrantedCount: Int {
        let speech = SpeechToTextService.shared
        return Self.requiredGrantedCount(for: speech.speechModel, accessibility: MainWindowModel.shared.accessibilityTrusted,
                                         microphone: speech.microphoneAuthorized, speech: speech.speechRecognitionAuthorized)
    }

    nonisolated static func requiredGrantedCount(for model: SpeechModel, accessibility: Bool, microphone: Bool, speech: Bool) -> Int {
        let requiredIDs = Set(requiredPermissionIDs(for: model))
        var count = 0
        if requiredIDs.contains("accessibility") && accessibility { count += 1 }
        if requiredIDs.contains("microphone") && microphone { count += 1 }
        if requiredIDs.contains("speech") && speech { count += 1 }
        return count
    }

    public var allRequiredGranted: Bool {
        requiredGrantedCount == requiredSpecs.count
    }

    public var requiredSpecs: [PermissionSpec] {
        let requiredIDs = Set(Self.requiredPermissionIDs(for: SpeechToTextService.shared.speechModel))
        return PermissionSpec.catalog.filter { requiredIDs.contains($0.id) }
    }

    public var requiredPermissionCount: Int {
        requiredSpecs.count
    }

    nonisolated public static func requiredPermissionIDs(for model: SpeechModel) -> [String] {
        model == .apple ? ["accessibility", "microphone", "speech"] : ["accessibility", "microphone"]
    }

    public func openSystemSettings(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Required access and the next available grant, followed by per-permission details.
public struct PermissionsView: View {
    @Bindable private var windowModel = MainWindowModel.shared
    @Bindable private var stt = SpeechToTextService.shared
    @Bindable private var caffeinate = CaffeinateService.shared
    @Bindable private var model = PermissionsModel.shared
    @State private var inspectedID: String?

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Permissions",
            subtitle: "What Loki asks macOS for and why each permission is needed.",
            tint: UI.modelsAccent,
            trailing: {
                ActionIconButton(
                    id: "permissions.refresh",
                    symbol: "arrow.clockwise",
                    label: "Check permissions again"
                ) {
                    model.refresh(promptAccessibility: false)
                }
            }
        ) {
            accessOverview

            accessMap
            if let inspected { permissionInspector(inspected) }
            privacyBoundaries
        }
        .onAppear {
            model.refresh(promptAccessibility: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh(promptAccessibility: false)
        }
    }

    private var accessOverview: some View {
        let missing = model.requiredSpecs.filter { !isGranted($0) }
        return HStack(alignment: .center, spacing: UI.spaceXL) {
            VStack(alignment: .leading, spacing: UI.spaceSM) {
                Text("Required access").font(UI.cardTitleFont)
                Text("\(model.requiredGrantedCount) of \(model.requiredPermissionCount)")
                    .font(UI.leadFont.monospacedDigit())
                HStack(spacing: 4) {
                    ForEach(model.requiredSpecs) { spec in
                        Capsule().fill(isGranted(spec) ? UI.lokiGreen : UI.surfaceRaised)
                    }
                }
                .frame(maxWidth: 140).frame(height: 6).accessibilityHidden(true)
            }
            .frame(minWidth: 145, maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(model.requiredGrantedCount) of \(model.requiredPermissionCount) required permissions granted")

            VStack(alignment: .leading, spacing: UI.spaceSM) {
                if let next = missing.first {
                    Label(next.title, systemImage: next.symbol).font(UI.titleFont)
                        .accessibilityLabel(next.title + " access needed")
                    Text(next.summary).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: UI.spaceSM) { actionButtons(for: next, granted: false) }
                } else {
                    ForEach(model.requiredSpecs) { spec in
                        Label(spec.title, systemImage: "checkmark")
                            .font(UI.bodyMediumFont)
                            .labelStyle(.titleAndIcon)
                            .accessibilityLabel(spec.title + " granted")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .moduleLead()
    }

    private var inspected: PermissionSpec? {
        PermissionSpec.catalog.first { $0.id == inspectedID }
            ?? model.requiredSpecs.first { !isGranted($0) } ?? model.requiredSpecs.first
    }

    private var accessMap: some View {
        ModuleSection("Access by feature", symbol: "rectangle.split.3x3") {
            Grid(alignment: .center, horizontalSpacing: UI.spaceSM, verticalSpacing: UI.spaceSM) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                    ForEach(PermissionSpec.catalog) { spec in
                        let selected = inspected?.id == spec.id
                        Button { inspectedID = spec.id } label: {
                            VStack(spacing: UI.spaceXS) {
                                Image(systemName: spec.symbol).frame(height: 17)
                                Text(columnTitle(spec)).font(UI.captionFont)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, UI.spaceSM)
                            .background(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous).fill(selected ? UI.navSelectedFill : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Inspect " + spec.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .actionTooltip("Show access details for " + spec.title)
                    }
                }
                ForEach(MainSection.moduleSections.filter { section in
                    PermissionSpec.catalog.contains { $0.modules.contains(section.title) }
                }) { section in
                    GridRow {
                        HStack(spacing: UI.spaceSM) {
                            Image(systemName: section.symbolName).frame(width: 18)
                            Text(section.title)
                        }
                            .font(UI.bodyMediumFont)
                            .accessibilityElement(children: .combine)
                            .frame(minWidth: 98, alignment: .leading)
                            .gridColumnAlignment(.leading)
                        ForEach(PermissionSpec.catalog) { spec in
                            let used = spec.modules.contains(section.title)
                            Image(systemName: used ? stateSymbol(spec) : "minus")
                                .foregroundStyle(used && isGranted(spec) ? UI.lokiGreen : UI.textMuted)
                                .frame(height: 21)
                                .accessibilityLabel(section.title + ", " + spec.title + ", " + (used ? stateTitle(spec) : "unused"))
                        }
                    }
                }
            }
            HStack(spacing: UI.spaceLG) {
                Label("Granted", systemImage: "checkmark.circle.fill")
                Label("Access needed", systemImage: "exclamationmark.circle")
                Label("Optional", systemImage: "circle.dashed")
            }
            .font(UI.captionFont).foregroundStyle(UI.textSecondary)
        }
    }

    private func columnTitle(_ spec: PermissionSpec) -> String {
        switch spec.id {
        case "lid-helper": "Lid helper"
        case "speech": "Speech"
        default: spec.title
        }
    }

    private func stateSymbol(_ spec: PermissionSpec) -> String {
        isGranted(spec) ? "checkmark.circle.fill" : isRequired(spec) ? "exclamationmark.circle" : "circle.dashed"
    }

    private func stateTitle(_ spec: PermissionSpec) -> String {
        isGranted(spec) ? "Granted" : isRequired(spec) ? "Access needed" : "Optional"
    }

    private func isRequired(_ spec: PermissionSpec) -> Bool {
        PermissionsModel.requiredPermissionIDs(for: stt.speechModel).contains(spec.id)
    }

    private func permissionInspector(_ spec: PermissionSpec) -> some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            HStack {
                Label(spec.title, systemImage: spec.symbol).font(UI.titleFont)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Label(stateTitle(spec), systemImage: stateSymbol(spec))
                    .font(UI.captionFont).foregroundStyle(UI.textSecondary)
            }
            Text(spec.whyNeeded).font(UI.bodyFont).fixedSize(horizontal: false, vertical: true)
            Text(spec.privacyBoundary).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            HStack(spacing: UI.spaceSM) { actionButtons(for: spec, granted: isGranted(spec)) }
            if model.requiredSpecs.filter({ !isGranted($0) }).count > 1 {
                Button("Request all missing permissions…") {
                    if !windowModel.accessibilityTrusted { windowModel.refreshAccessibility(prompt: true) }
                    if !stt.selectedEnginePermissionsGranted {
                        Task {
                            _ = await stt.requestSelectedEnginePermissions()
                            model.refresh()
                        }
                    }
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Request remaining required macOS permissions")
            }
        }
        .padding(UI.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tileSurface()
    }

    private var privacyBoundaries: some View {
        ModuleDisclosure("Privacy boundaries", symbol: "hand.raised", summary: "Local processing and exclusions") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: UI.spaceMD)], alignment: .leading, spacing: UI.spaceMD) {
                neverRow(icon: "wifi.slash", title: "Local writing and voice",
                         detail: "Rewrites and dictation run on this Mac. Redact forwards sanitized requests to the configured agent services.")
                neverRow(icon: "key.slash", title: "Password fields are skipped",
                         detail: "Loki skips password inputs and copies from 1Password, Keychain, Bitwarden, and KeePassXC.")
                neverRow(icon: "eye.slash", title: "Screen and disk access",
                         detail: "Loki does not capture screen pixels. App Manager and Disk Analyzer inspect local apps and storage. Redact reads the selected agents’ settings.")
            }
        }
    }

    private func neverRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: UI.rowSpacing) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(UI.textSecondary)
                .frame(width: 18, alignment: .center)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(UI.bodyMediumFont)
                    .foregroundStyle(UI.textPrimary)
                Text(detail)
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private func isGranted(_ spec: PermissionSpec) -> Bool {
        switch spec.id {
        case "accessibility": return windowModel.accessibilityTrusted
        case "microphone": return stt.microphoneAuthorized
        case "speech": return stt.speechRecognitionAuthorized
        case "lid-helper": return model.lidHelperAuthorized
        default: return false
        }
    }

    @ViewBuilder
    private func actionButtons(for spec: PermissionSpec, granted: Bool) -> some View {
        switch spec.id {
        case "accessibility":
            if !granted {
                Button("Grant access…") {
                    windowModel.refreshAccessibility(prompt: true)
                }
                .buttonStyle(PanelButtonStyle(isPrimary: true))
                .actionTooltip("Prompt macOS for Accessibility access")
            }
            if let url = spec.systemSettingsURL {
                Button("System Settings…") {
                    model.openSystemSettings(url)
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Open System Settings › Privacy & Security › Accessibility")
            }
        case "microphone":
            if !granted {
                Button("Grant access…") {
                    Task {
                        _ = await stt.requestMicrophonePermission()
                        model.refresh()
                    }
                }
                .buttonStyle(PanelButtonStyle(isPrimary: true))
                .actionTooltip("Request microphone permission")
            }
            if let url = spec.systemSettingsURL {
                Button("System Settings…") {
                    model.openSystemSettings(url)
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Open System Settings › Privacy & Security › Microphone")
            }
        case "speech":
            if !granted {
                Button("Grant access…") {
                    Task {
                        _ = await stt.requestSpeechRecognitionPermission()
                        model.refresh()
                    }
                }
                .buttonStyle(PanelButtonStyle(isPrimary: true))
                .actionTooltip("Request speech recognition permission")
            }
            if let url = spec.systemSettingsURL {
                Button("System Settings…") {
                    model.openSystemSettings(url)
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Open System Settings › Privacy & Security › Speech Recognition")
            }
        case "lid-helper":
            if granted {
                Button("Remove helper…") {
                    Task {
                        if await LidSleepController.revokeHelper() {
                            caffeinate.preventLidCloseSleep = false
                            model.refresh()
                        }
                    }
                }
                .buttonStyle(PanelButtonStyle(isDestructive: true))
                .actionTooltip("Remove the closed-lid sleep helper rule")
            } else {
                Button("Authorize…") {
                    Task {
                        if await LidSleepController.authorizeHelper() {
                            model.refresh()
                        }
                    }
                }
                .buttonStyle(PanelButtonStyle(isPrimary: true))
                .actionTooltip("Authorize closed-lid Keep Awake helper")
            }
        default:
            EmptyView()
        }
    }
}
