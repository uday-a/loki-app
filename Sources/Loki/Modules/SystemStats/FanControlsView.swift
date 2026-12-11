import Charts
import LokiFanKit
import SwiftUI

private extension FanMode {
    static let quickModes: [FanMode] = [.system, .curve, .max]

    var usesTemperature: Bool { self == .autoMax || self == .curve }

    func savedTitle(_ settings: FanSettings) -> String {
        switch self {
        case .manual: "\(coolingName) · \(settings.manualPercent)%"
        case .autoMax: "\(title) · \(settings.threshold) °C"
        case .curve: "\(coolingName) · \(settings.startTemperature)–\(settings.fullTemperature) °C"
        default: title
        }
    }

    func quickActionHelp(_ settings: FanSettings) -> String {
        switch self {
        case .system: "Let macOS control the fans"
        case .max: "Run both fans at maximum speed"
        case .autoMax: "Use maximum speed when the chip reaches \(settings.threshold) °C"
        case .curve: "Ease fan speeds up and down with chip temperature"
        default: savedTitle(settings)
        }
    }
}

@MainActor func fanControlUnavailable(_ thermal: ThermalTelemetry?, supported: Bool = FanControlService.supportsHardware) -> String? {
    guard supported else { return "Fan adjustments are unavailable on this Mac." }
    guard let thermal else { return "Reading the fan speed limits…" }
    guard !thermal.fans.isEmpty else { return "This Mac isn’t reporting any controllable fans." }
    guard thermal.fans.map(\.id).sorted() == [0, 1] else { return "Waiting for readings from both fans." }
    guard thermal.fans.allSatisfy({ fan in
        guard let low = fan.minRPM, let high = fan.maxRPM else { return false }
        return high > low && low > 0
    }) else { return "Waiting for the speed range of each fan." }
    return nil
}

private extension FanControlService {
    func useSavedMode(_ selected: FanMode) {
        if selected != mode || stateUnconfirmed || isApplying || needsApproval || message != nil {
            apply(selected, settings: settings)
        }
    }
}

private struct FanModeButtons: View {
    let thermal: ThermalTelemetry?
    var autoMaxDraft: FanSettings? = nil
    var onSelect: ((FanMode) -> Void)? = nil
    private let service = FanControlService.shared

    var body: some View {
        let unavailable = fanControlUnavailable(thermal)
        HStack(spacing: UI.spaceSM) {
            ForEach(FanMode.quickModes) { mode in
                let selected = service.mode == mode && !service.stateUnconfirmed && !service.isApplying
                let missingTemperature = mode.usesTemperature && !FanSettings.isUsableTemperature(thermal?.socTemperatureCelsius)
                let reason = mode == .system ? nil : unavailable ?? (missingTemperature ? "Waiting for a chip temperature" : nil)
                let enabled = mode == .system || (!service.isApplying && reason == nil)
                let choose = {
                    if let onSelect { onSelect(mode) }
                    else { service.useSavedMode(mode) }
                }
                Button(mode == .curve ? "Auto Gradual" : mode.title, action: choose)
                .buttonStyle(PanelButtonStyle(isPrimary: selected))
                .focusable(enabled, interactions: [.activate, .edit])
                .onKeyPress(keys: [.space, .return], phases: .down) { press in
                    guard enabled, press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return .ignored }
                    choose()
                    return .handled
                }
                .disabled(!enabled)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .actionTooltip(reason ?? mode.quickActionHelp(autoMaxDraft ?? service.settings))
            }
        }
        .fixedSize()
    }
}

struct FanControlsView: View {
    let thermal: ThermalTelemetry?
    private let service = FanControlService.shared
    @State private var editor: FanMode?
    @State private var draft = FanSettings()
    @State private var glideDraft = 15

    var body: some View {
        let unavailable = fanControlUnavailable(thermal)
        SectionCard {
            Label("Fan control", systemImage: "fanblades")
                .font(UI.titleFont).accessibilityAddTraits(.isHeader)

            if let unavailable {
                detail(unavailable)
                if service.mode != .system || service.isApplying || service.stateUnconfirmed || service.needsApproval {
                    Button("Return to System") { editor = nil; service.useSavedMode(.system) }
                        .buttonStyle(PanelButtonStyle()).actionTooltip("Let macOS control the fans")
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: UI.spaceMD) {
                        quickModeButtons
                        Spacer(minLength: UI.spaceSM)
                        status.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: UI.spaceSM) {
                        quickModeButtons
                        status
                    }
                }
            }

            if let message = service.message {
                detail(message)
            }
            if service.needsApproval {
                Button(service.approvalActionTitle) { service.showApprovalSettings() }
                    .buttonStyle(PanelButtonStyle()).actionTooltip(service.approvalActionTitle)
            }
            if unavailable == nil {
                Divider()
                ViewThatFits(in: .horizontal) {
                    VStack(alignment: .leading, spacing: UI.spaceMD) {
                        HStack(alignment: .top, spacing: UI.spaceSM) { settingsChoices(stacked: false) }
                            .fixedSize(horizontal: false, vertical: true)
                        if let editor { settingsEditor(editor) }
                    }
                    .frame(minWidth: 555, idealWidth: 555, maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: UI.spaceXS) { settingsChoices(stacked: true) }
                }
            }
        }
    }

    private var quickModeButtons: some View {
        FanModeButtons(thermal: thermal, autoMaxDraft: editor == .autoMax ? draft : nil, onSelect: selectMode)
    }

    private var status: some View {
        let text = if service.isApplying { "Applying…" }
        else if service.stateUnconfirmed { service.statusText }
        else if service.mode == .manual { service.mode.savedTitle(service.settings) }
        else if service.mode == .curve { "Gradual cooling · \(service.statusText)" }
        else { service.statusText }
        return Text(text).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
    }

    private func selectMode(_ mode: FanMode) {
        if editor == mode {
            applyEditor(mode)
        } else {
            editor = nil
            service.useSavedMode(mode)
        }
    }

    private func applyEditor(_ mode: FanMode) {
        var settings = service.settings
        switch mode {
        case .manual: settings.manualPercent = draft.manualPercent
        case .autoMax: settings.threshold = draft.threshold
        case .curve:
            settings.startTemperature = draft.startTemperature
            settings.startPercent = draft.startPercent
            settings.fullTemperature = draft.fullTemperature
            service.glideSeconds = glideDraft
        case .system, .max: return
        }
        editor = nil
        service.apply(mode, settings: settings)
    }

    @ViewBuilder private func settingsChoices(stacked: Bool) -> some View {
        let saved = service.settings
        choice(.manual, title: FanMode.manual.coolingName, symbol: "fanblades",
               summary: "Hold at \(saved.manualPercent)% of each fan’s speed range.", action: "Edit fixed speed", stacked: stacked)
        choice(.curve, title: FanMode.curve.coolingName, symbol: "chart.xyaxis.line",
               summary: "Fans ease up and down from \(saved.startTemperature) to \(saved.fullTemperature)\u{00A0}°C.", action: "Edit gradual cooling", stacked: stacked)
    }

    @ViewBuilder private func choice(_ mode: FanMode, title: String, symbol: String, summary: String, action: String, stacked: Bool) -> some View {
        let expanded = editor == mode
        Button {
            InfoTooltipPanel.shared.dismissAll()
            draft = service.settings
            glideDraft = service.glideSeconds
            editor = expanded ? nil : mode
        } label: {
            VStack(alignment: .leading, spacing: UI.spaceXS) {
                HStack(spacing: UI.spaceSM) {
                    Image(systemName: symbol).foregroundStyle(UI.statsAccent)
                    Text(title).font(UI.cardTitleFont)
                    Spacer(minLength: 2)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                }
                detail(summary)
            }
            .padding(UI.spaceMD)
            .frame(maxWidth: .infinity, maxHeight: stacked ? nil : .infinity, alignment: .topLeading)
            .background(expanded ? UI.navSelectedFill : UI.insetFill, in: RoundedRectangle(cornerRadius: UI.controlRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(InteractiveTileButtonStyle())
        .accessibilityLabel(action)
        .accessibilityValue("\(expanded ? "Expanded" : "Collapsed"). \(summary)")
        .actionTooltip(action, enabled: false)
        if stacked && expanded {
            VStack(alignment: .leading, spacing: UI.spaceMD) { settingsEditor(mode) }
                .padding(UI.spaceMD)
        }
    }

    @ViewBuilder private func settingsEditor(_ mode: FanMode) -> some View {
        switch mode {
        case .manual:
            adjustment("Fixed fan speed", value: $draft.manualPercent, range: 0...100, unit: "%")
            let targets = (thermal?.fans ?? []).compactMap { fan -> String? in
                guard let low = fan.minRPM, let high = fan.maxRPM else { return nil }
                let rpm = low + Int((Double(high - low) * Double(draft.manualPercent) / 100).rounded())
                return "Fan \(fan.id + 1) · \(rpm.formatted()) RPM"
            }
            detail(targets.joined(separator: "     "))
            if draft.manualPercent == 0 { detail("At 0%, each fan runs at its minimum speed.") }
        case .autoMax:
            adjustment("Switch to full speed at", value: $draft.threshold, range: 15...105, unit: " °C")
            detail("macOS takes over again when the chip cools below \(draft.threshold - 3) °C.")
        case .curve:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: UI.spaceLG) {
                    curveInputs.frame(minWidth: 310)
                    curvePreview.frame(minWidth: 200)
                }
                VStack(alignment: .leading, spacing: UI.spaceMD) {
                    curveInputs
                    curvePreview
                }
            }
            detail("At \(draft.startTemperature) °C the target is \(draft.startPercent)% of each fan’s speed range. The fans ease up as the chip warms, reach full speed at \(draft.fullTemperature) °C, and hold the starting speed until the chip cools below \(draft.startTemperature - 3) °C, then ease down before macOS takes over. Speed changes glide: a move across the whole range takes \(glideDraft) s, smaller moves take their share. At \(draft.fullTemperature) °C the fans go to full speed at once.")
        case .system, .max: EmptyView()
        }
        HStack(spacing: UI.spaceSM) {
            let missingTemperature = mode.usesTemperature && !FanSettings.isUsableTemperature(thermal?.socTemperatureCelsius)
            let applyTitle = switch mode {
            case .manual: draft.manualPercent == 0 ? "Use minimum speed" : "Use fixed speed"
            case .autoMax: "Use Auto Max at \(draft.threshold) °C"
            default: "Use gradual cooling"
            }
            Button(applyTitle) { applyEditor(mode) }
            .buttonStyle(PanelButtonStyle(isPrimary: true))
            .disabled(service.isApplying || missingTemperature)
            .actionTooltip("Apply to both fans", enabled: false)
            Button("Cancel") { editor = nil }
                .buttonStyle(PanelButtonStyle()).actionTooltip("Close without applying changes")
            if missingTemperature { detail("Waiting for a chip temperature.") }
        }
    }

    private var curveInputs: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            adjustment("Start increasing speed at", value: $draft.startTemperature, range: 15...Double(draft.fullTemperature - 1), unit: " °C")
            adjustment("Starting speed", value: $draft.startPercent, range: 0...100, unit: "%")
            adjustment("Full speed at", value: $draft.fullTemperature, range: Double(draft.startTemperature + 1)...105, unit: " °C")
            adjustment("Minimum to full speed takes", value: $glideDraft, range: 5...60, unit: " s")
        }
    }

    private var curvePreview: some View {
        Chart {
            LineMark(x: .value("Chip temperature", draft.startTemperature), y: .value("Fan speed", draft.startPercent))
                .symbol(.circle)
            LineMark(x: .value("Chip temperature", draft.fullTemperature), y: .value("Fan speed", 100))
                .symbol(.circle)
        }
        .foregroundStyle(UI.statsAccent)
        .chartYScale(domain: 0...100)
        .chartXScale(domain: draft.startTemperature...draft.fullTemperature,
                     range: .plotDimension(startPadding: 2, endPadding: 26))
        .chartXAxis {
            AxisMarks(values: [draft.startTemperature, draft.fullTemperature]) { value in
                AxisValueLabel { if let t = value.as(Int.self) { Text("\(t)°") } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                AxisGridLine()
                AxisValueLabel { if let v = value.as(Int.self) { Text("\(v)%") } }
            }
        }
        .frame(height: 90).accessibilityHidden(true)
    }

    private func adjustment(_ title: String, value: Binding<Int>, range: ClosedRange<Double>, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value.wrappedValue)\(unit)").monospacedDigit()
            }
            let hasRange = range.lowerBound < range.upperBound
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                   in: hasRange ? range : range.lowerBound...(range.upperBound + 1), step: 1) { Text(title) }
                .labelsHidden().tint(UI.statsAccent)
                .disabled(!hasRange)
                .accessibilityValue("\(value.wrappedValue)\(unit)")
                .actionTooltip(title)
        }
        .font(UI.secondaryFont)
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct FanControlMenu: View {
    let thermal: ThermalTelemetry?
    let openSettings: (() -> Void)?
    private let service = FanControlService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: UI.spaceSM) {
                FanModeButtons(thermal: thermal)
                Spacer(minLength: 0)
                moreOptions
            }
            if let message = service.message ?? fanControlUnavailable(thermal) {
                Text(message).fixedSize(horizontal: false, vertical: true)
            } else if service.isApplying {
                Text("Applying…")
            } else if service.stateUnconfirmed || service.mode == .autoMax || service.mode == .curve {
                Text(service.statusText)
            } else if service.mode == .manual {
                Text(service.mode.savedTitle(service.settings))
            }
            if service.needsApproval {
                Button(service.approvalActionTitle) { service.showApprovalSettings() }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip(service.approvalActionTitle)
            }
        }
        .font(UI.captionFont).foregroundStyle(UI.textSecondary)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fan control")
    }

    private var moreOptions: some View {
        Menu {
            fixedSpeedButton
            if let openSettings {
                Divider()
                Button("Fan settings…", action: openSettings)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 16)).frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("More fan settings")
        .actionTooltip("More fan settings", enabled: false)
    }

    private var fixedSpeedButton: some View {
        Button {
            service.useSavedMode(.manual)
        } label: {
            let title = FanMode.manual.savedTitle(service.settings)
            if service.mode == .manual && !service.stateUnconfirmed && !service.isApplying {
                Label(title, systemImage: "checkmark")
            } else { Text(title) }
        }
        .disabled(service.isApplying || fanControlUnavailable(thermal) != nil)
    }
}
