import Charts
import SwiftUI

/// Redact page: the switch that routes Claude Code and Codex through Loki, what it
/// does, and the secrets it has hidden (each one a reference the model can still use).
struct RedactView: View {
    @Bindable private var redact = RedactService.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsAllSecrets = false
    private static let collapsedVaultRows = 8

    var body: some View {
        DetailPageScaffold(
            title: "Redact",
            subtitle: "Keeps keys and tokens out of what Claude Code and Codex send, on this Mac.",
            tint: UI.redactAccent,
            trailing: { ModuleSwitch("Redact", isOn: $redact.isEnabled) }
        ) {
            HStack(alignment: .top, spacing: UI.spaceXL) {
                VStack(alignment: .leading, spacing: UI.spaceSM) {
                    Label("Request protection", systemImage: "shield.lefthalf.filled")
                        .font(UI.bodyMediumFont)
                    Text(statusTitle).font(UI.leadFont)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(statusDetail).font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let problem = redact.problem, redact.isEnabled {
                        Text(problem).font(UI.secondaryFont).foregroundStyle(UI.stateError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                hourlyActivity.frame(width: 196)
            }
            .moduleLead()

            protectedApps

            ModuleSection("Secret vault", symbol: "lock.doc") {
                if redact.entries.isEmpty {
                    Text("No saved references").font(UI.bodyMediumFont).foregroundStyle(UI.textSecondary)
                } else {
                    // Narrow window: Folder and Last seen move into the row's tooltip.
                    ViewThatFits(in: .horizontal) {
                        secretsTable(compact: false).frame(minWidth: 820)
                        secretsTable(compact: true)
                    }
                    if redact.entries.count > Self.collapsedVaultRows {
                        Button(showsAllSecrets ? "Show fewer" : "Show all (\(redact.entries.count))") {
                            withAnimation(reduceMotion ? nil : UI.Motion.standard) { showsAllSecrets.toggle() }
                        }
                        .buttonStyle(PanelButtonStyle())
                        .actionTooltip(showsAllSecrets ? "Show only the first \(Self.collapsedVaultRows) references"
                                                       : "Show every saved reference")
                    }
                }
                addRow
                HStack(spacing: UI.spaceMD) {
                    Text("Values are kept owner-only in ~/.loki/secrets and excluded from backups. Copy a reference to use the value.")
                        .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                    Spacer()
                    if !redact.entries.isEmpty {
                        Button("Clear all…") { redact.isConfirmingClear = true }
                            .buttonStyle(PanelButtonStyle(isDestructive: true))
                            .actionTooltip("Forget every hidden secret")
                    }
                }
            }

            ModuleDisclosure("Custom patterns", symbol: "text.magnifyingglass", summary: "\(redact.patterns.count) patterns") {
                Text("Regular expressions run after the built-in rules. Wrap the secret portion in parentheses to match only that portion.")
                    .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                VStack(alignment: .leading, spacing: UI.rowSpacing) {
                    patternRow
                    if let problem = redact.patternProblem {
                        Text(problem)
                            .font(UI.secondaryFont)
                            .foregroundStyle(UI.stateError)
                    }
                    ForEach(redact.patterns) { pattern in
                        PanelDivider()
                        HStack(spacing: UI.rowSpacing) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pattern.name)
                                    .font(UI.bodyMediumFont)
                                    .foregroundStyle(UI.textPrimary)
                                    .lineLimit(1)
                                Text(pattern.pattern)
                                    .font(UI.monoFont)
                                    .foregroundStyle(UI.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: UI.spaceSM)
                            InlineConfirmDeleteButton(id: "redact.pattern.\(pattern.id)", tooltip: "Remove this pattern",
                                                      confirmLabel: "Remove") {
                                redact.removePattern(pattern)
                            }
                        }
                    }
                }
                .animation(reduceMotion ? nil : UI.Motion.standard, value: redact.patterns.map(\.id))
            }

            ModuleDisclosure("How protection works", symbol: "info.circle",
                             summary: "\(SecretRedactor.rules.count) built-in patterns") {
                VStack(alignment: .leading, spacing: UI.rowSpacing) {
                    IconRow(icon: "eye.slash", label: "Swaps each secret for a reference before it leaves") { EmptyView() }
                    IconRow(icon: "terminal", label: "Commands and file edits still use the real value") { EmptyView() }
                    IconRow(icon: "arrow.uturn.backward", label: "Off or quitting Loki puts both back as they were") { EmptyView() }
                }
                Text("Covers Claude Code in Terminal, and Codex in Terminal and in the ChatGPT app · not the Claude desktop app. Restart them after switching.")
                    .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          alignment: .leading, spacing: 9) {
                    ForEach(SecretRedactor.rules.indices, id: \.self) { index in
                        Text(SecretRedactor.rules[index].label)
                            .font(UI.secondaryFont)
                            .foregroundStyle(UI.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("\(SecretRedactor.rules.count) patterns, checked on every request.")
                    .font(UI.captionFont).foregroundStyle(UI.textSecondary)
            }
        }
        .onAppear { redact.refreshEntries() }
        .alert("Forget all hidden secrets?", isPresented: $redact.isConfirmingClear) {
            Button("Forget", role: .destructive) { redact.removeAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes all \(redact.entries.count) saved values. Commands in past chats that read them will stop working; new ones are hidden again as they appear.")
        }
        .alert("Restart to apply?", isPresented: Binding(get: { redact.restartPrompt != nil },
                                                         set: { if !$0 { redact.restartPrompt = nil } })) {
            Button("Restart now") { redact.applyRestart() }
            Button("Later", role: .cancel) {}
        } message: {
            Text(redact.restartPrompt?.message ?? "")
        }
    }

    private var hourlyActivity: some View {
        let hourStart = Date(timeIntervalSince1970: TimeInterval(RedactService.hour(Date()) * 3600))
        return TimelineView(.periodic(from: hourStart, by: 3600)) { tick in
            let hour = RedactService.hour(tick.date)
            let hours = (hour - 23)...hour
            let counts = redact.hiddenByHour
            let total = RedactService.lastDay(counts, at: tick.date)
            let peak = hours.map { counts[$0, default: 0] }.max() ?? 0
            VStack(alignment: .leading, spacing: 4) {
                Text("Hidden in 24 hours").font(UI.bodyMediumFont)
                Text(total.formatted()).font(UI.figureFont)
                if total == 0 {
                    Text("Nothing hidden in the last day")
                        .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                        .frame(height: 46, alignment: .leading)
                } else {
                    Chart {
                        RuleMark(y: .value("Baseline", 0))
                            .foregroundStyle(UI.cardBorder)
                        ForEach(hours, id: \.self) { bucket in
                            BarMark(x: .value("Hour", bucket), y: .value("Redactions", counts[bucket, default: 0]))
                                .foregroundStyle(UI.redactAccent)
                        }
                    }
                    .chartXAxis(.hidden).chartYAxis(.hidden)
                    .chartXScale(domain: Double(hour - 23) - 0.5...Double(hour) + 0.5)
                    .chartYScale(domain: 0...max(1, peak))
                    .frame(height: 46)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Hourly redactions")
                    .accessibilityValue("\(total) in 24 hours, peak \(peak) in one hour")
                    HStack {
                        Text("24h ago")
                        Spacer()
                        Text("Now")
                    }
                    .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                }
            }
        }
    }

    private var protectedApps: some View {
        ModuleSection("App routes", symbol: "arrow.triangle.branch") {
            HStack(alignment: .top, spacing: UI.spaceMD) {
                toolRoute(icon: "terminal", label: "Claude Code", info: "Terminal sessions",
                          isOn: $redact.claudeEnabled, isGuarding: redact.isGuardingClaude, problem: redact.claudeProblem)
                toolRoute(icon: "chevron.left.forwardslash.chevron.right", label: "Codex", info: "Terminal and Codex in ChatGPT",
                          isOn: $redact.codexEnabled, isGuarding: redact.isGuardingCodex,
                          problem: redact.codexProblem ?? (redact.chatGPTNeedsRestart ? "Quit and reopen ChatGPT to use this route." : nil))
            }
            VStack(alignment: .leading, spacing: UI.rowSpacing) {
                coverageRow(icon: "checkmark.shield", title: "Works in",
                            detail: "Claude Code in Terminal · Codex in Terminal · Codex in the ChatGPT app")
                coverageRow(icon: "xmark.shield", title: "Not covered",
                            detail: "Claude desktop app · ChatGPT chats · websites like claude.ai. They send straight to their servers, so Loki never sees them.")
            }
            Text("Restart open sessions after you change a route.").font(UI.captionFont).foregroundStyle(UI.textSecondary)
        }
    }

    private var patternRow: some View {
        HStack(spacing: 8) {
            TextField("Name (e.g. Stripe key)", text: $redact.draftPatternName)
                .textFieldStyle(.plain)
                .font(UI.bodyFont)
                .padding(.horizontal, UI.spaceMD)
                .padding(.vertical, UI.spaceSM)
                .insetWell()
                .frame(maxWidth: 200)
            TextField("Pattern (e.g. papi_[a-f0-9]{32})", text: $redact.draftPattern)
                .textFieldStyle(.plain)
                .font(UI.monoFont)
                .padding(.horizontal, UI.spaceMD)
                .padding(.vertical, UI.spaceSM)
                .insetWell()
                .onSubmit { redact.addPattern() }
                .onChange(of: redact.draftPattern) { redact.patternProblem = nil }
            Button("Add") { redact.addPattern() }
                .buttonStyle(PanelButtonStyle(isPrimary: true))
                .disabled(redact.draftPattern.trimmingCharacters(in: .whitespaces).isEmpty)
                .actionTooltip("Hide whatever this pattern matches from the model")
        }
    }

    private var addRow: some View {
        HStack(spacing: 8) {
            TextField("Name (e.g. Stripe key)", text: $redact.draftName)
                .textFieldStyle(.plain)
                .font(UI.bodyFont)
                .padding(.horizontal, UI.spaceMD)
                .padding(.vertical, UI.spaceSM)
                .insetWell()
                .frame(maxWidth: 200)
            SecureField("Paste a value to hide", text: $redact.draftValue)
                .textFieldStyle(.plain)
                .font(UI.bodyFont)
                .padding(.horizontal, UI.spaceMD)
                .padding(.vertical, UI.spaceSM)
                .insetWell()
                .onSubmit { redact.addDraft() }
            Button("Hide") { redact.addDraft() }
                .buttonStyle(PanelButtonStyle(isPrimary: true))
                .disabled(!redact.canAddDraft)
                .actionTooltip("Hide this value from the model wherever it appears (8 characters or more)")
        }
    }

    /// "31 Oct, 10:54"; the year only when it isn't this one.
    private static func shortDate(_ date: Date) -> String {
        let thisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated).hour().minute()
        return date.formatted(thisYear ? style : style.year())
    }

    /// Vault table columns. Secret and Folder share the spare width, so the
    /// table spans the page at any window size; the rest keep fixed widths.
    private enum VaultColumn {
        static let sentBy: CGFloat = 128
        static let firstCaught: CGFloat = 124
        static let lastSeen: CGFloat = 92
        static let times: CGFloat = 52
        static let actions: CGFloat = 56
    }

    /// One row per saved secret: what it is, which tools sent it, from which
    /// folder, when it was first caught and last seen, and how often it was hidden.
    private func secretsTable(compact: Bool) -> some View {
        let visible = showsAllSecrets ? redact.entries : Array(redact.entries.prefix(Self.collapsedVaultRows))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: UI.spaceMD) {
                Text("Secret").frame(maxWidth: .infinity, alignment: .leading)
                Text("Sent by").frame(width: VaultColumn.sentBy, alignment: .leading)
                if !compact { Text("Folder").frame(maxWidth: .infinity, alignment: .leading) }
                Text("First caught").frame(width: VaultColumn.firstCaught, alignment: .leading)
                if !compact { Text("Last seen").frame(width: VaultColumn.lastSeen, alignment: .leading) }
                Text("Times hidden").lineLimit(1).fixedSize().frame(width: VaultColumn.times, alignment: .trailing)
                Color.clear.frame(width: VaultColumn.actions, height: 1)
            }
            .font(UI.overlineFont).foregroundStyle(UI.textSecondary)
            .padding(.bottom, UI.spaceSM)
            PanelDivider()
            ForEach(visible) { entry in
                HStack(alignment: .firstTextBaseline, spacing: UI.spaceMD) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.type).font(UI.bodyMediumFont)
                        Text(entry.masked).font(UI.monoFont).foregroundStyle(UI.textSecondary)
                    }
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .help(compact ? "\(entry.type) · folder: \(entry.lastSeenFolder ?? "not recorded") · last seen \(entry.lastSeen.map { $0.formatted(.relative(presentation: .named)) } ?? "never")" : entry.type)
                    VStack(alignment: .leading, spacing: 2) {
                        if entry.tools.isEmpty {
                            Text("Not recorded").foregroundStyle(UI.textSecondary)
                        } else {
                            ForEach(entry.tools, id: \.name) { tool in
                                Text("\(tool.name) · \(tool.requests.formatted())")
                            }
                        }
                    }
                    .font(UI.secondaryFont).lineLimit(1)
                    .frame(width: VaultColumn.sentBy, alignment: .leading)
                    if !compact {
                    Text(entry.lastSeenFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not recorded")
                        .font(UI.secondaryFont).foregroundStyle(entry.lastSeenFolder == nil ? UI.textSecondary : .primary)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(entry.lastSeenFolder ?? "No folder was sent with this request")
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text((entry.firstSeen ?? (entry.added == .distantPast ? nil : entry.added))
                                .map(Self.shortDate) ?? "Not recorded")
                        if let tool = entry.firstTool {
                            Text("in \(tool)").foregroundStyle(UI.textSecondary)
                        }
                    }
                    .font(UI.secondaryFont.monospacedDigit()).lineLimit(1)
                    .frame(width: VaultColumn.firstCaught, alignment: .leading)
                    .help(entry.firstFolder.map { "First caught in \($0)" } ?? "Where it was first caught wasn't recorded")
                    if !compact {
                    Text(entry.lastSeen.map { $0.formatted(.relative(presentation: .named)) } ?? "Never")
                        .font(UI.secondaryFont).lineLimit(1)
                        .frame(width: VaultColumn.lastSeen, alignment: .leading)
                        .help(entry.lastSeen.map { $0.formatted(date: .complete, time: .shortened) } ?? "Not sent since it was saved")
                    }
                    Text(entry.requests.formatted()).font(UI.bodyMediumFont.monospacedDigit())
                        .frame(width: VaultColumn.times, alignment: .trailing)
                        .help("Requests this secret was hidden from")
                    HStack(spacing: UI.spaceXS) {
                        ActionIconButton(id: "redact.\(entry.id).copy", symbol: "doc.on.doc", label: "Copy the reference the model sees") {
                            redact.copyReference(entry)
                        }
                        InlineConfirmDeleteButton(id: "redact.\(entry.id).delete", tooltip: "Forget this secret", confirmLabel: "Forget") {
                            redact.remove(entry)
                        }
                    }
                    .fixedSize()
                    .frame(width: VaultColumn.actions, alignment: .trailing)
                }
                .padding(.vertical, UI.spaceSM)
                if entry.id != visible.last?.id { PanelDivider() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func coverageRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: UI.rowSpacing) {
            Image(systemName: icon).foregroundStyle(UI.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(UI.bodyMediumFont)
                Text(detail).font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toolRoute(icon: String, label: String, info: String, isOn: Binding<Bool>, isGuarding: Bool, problem: String?) -> some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            HStack(spacing: UI.spaceSM) {
                Image(systemName: icon).foregroundStyle(UI.redactAccent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(UI.cardTitleFont)
                    Text(info).font(UI.captionFont).foregroundStyle(UI.textSecondary)
                }
                Spacer()
                ModuleSwitch(label, isOn: isOn).disabled(!redact.isEnabled)
            }
            Label(isGuarding ? "Routed through Loki" : "Outside Loki",
                  systemImage: isGuarding ? "arrow.turn.down.right" : "arrow.up.right")
                .font(UI.bodyMediumFont)
                .foregroundStyle(isGuarding ? UI.lokiGreen : UI.textSecondary)
            if let problem, redact.isEnabled, isOn.wrappedValue {
                Text(problem).font(UI.secondaryFont).foregroundStyle(UI.stateError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(UI.spaceMD).frame(maxWidth: .infinity, alignment: .topLeading)
        .tileSurface()
    }

    private var statusTitle: String {
        guard redact.isEnabled else { return "Protection off" }
        if redact.isRunning {
            switch (redact.isGuardingClaude, redact.isGuardingCodex) {
            case (true, true): return "2 apps protected"
            case (true, false): return "Guarding Claude Code"
            case (false, true): return "Guarding Codex"
            case (false, false): return "No apps protected"
            }
        }
        return redact.problem == nil ? "Starting…" : "Not running"
    }

    private var statusDetail: String {
        guard redact.isEnabled else { return "Turn on to send Claude Code and Codex through Loki, so secrets never reach the model." }
        guard redact.isRunning else { return redact.problem == nil ? "Opening Loki's local port…" : "Claude Code and Codex talk to their APIs directly for now." }
        return "\(redact.hiddenCount) hidden · \(redact.requestCount) requests since Loki opened"
    }
}
