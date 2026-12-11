import SwiftUI

/// Object tiles for the menu bar popover (design system §0, v2). Each module
/// is drawn as a thing whose form is its state: a key that sits up while its
/// gesture is live, a cup that drains with the keep-awake countdown, a dot
/// per day. The text under each object still says the state, so the objects
/// are hidden from VoiceOver.

/// One module: object, title and one line of state, switch in the corner.
/// Clicking the tile (anywhere but its controls) opens the module's page.
struct DockTile<Object: View>: View {
    let module: ModuleItem
    let detail: String
    /// What VoiceOver says instead of `detail`, when the short visible line
    /// leans on the object (the key glyph) to name the gesture.
    var spokenDetail: String? = nil
    /// Object beside the text (Keep Awake) instead of above it.
    var wide = false
    /// Optional 0...1 progress ring drawn around the tile perimeter (Keep Awake timer).
    var timerProgress: Double? = nil
    var onOpen: (MainSection) -> Void
    @ViewBuilder var object: Object

    var body: some View {
        let isOn = module.isOn.wrappedValue
        let layout = wide ? AnyLayout(HStackLayout(spacing: UI.spaceMD))
                          : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        Button {
            if let section = module.section { onOpen(section) }
        } label: {
            layout {
                object.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(module.title)
                        .font(UI.cardTitleFont)
                        .foregroundStyle(UI.textPrimary)
                    Text(detail)
                        .font(UI.secondaryFont.monospacedDigit())
                        .foregroundStyle(isOn ? UI.textSecondary : UI.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.trailing, wide ? 84 : 0)   // clear of the timer menu and switch
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(alignment: .topLeading) {
                if isOn {
                    RadialGradient(
                        colors: [module.tint.opacity(0.09), .clear],
                        center: .topLeading,
                        startRadius: 2,
                        endRadius: 96
                    )
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(InteractiveTileButtonStyle())
        .actionTooltip("Open \(module.title)")
        .accessibilityLabel("\(module.title), \(spokenDetail ?? detail)")
        .overlay(alignment: wide ? .trailing : .topTrailing) {
            HStack(spacing: 2) {
                if isOn, let accessory = module.accessory { accessory }
                ModuleSwitch(module.title, isOn: module.isOn)
            }
            // 28 pt popover target (§6): a near miss lands here, not on the tile.
            .frame(minHeight: 28)
            .contentShape(Rectangle())
            .padding(wide ? UI.spaceMD : 9)
        }
        .clipShape(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
        .tileSurface()
        .overlay {
            if module.isOn.wrappedValue, let progress = timerProgress {
                ZStack {
                    TopCenterRoundedRect(cornerRadius: UI.cardRadius)
                        .stroke(module.tint.opacity(0.18), lineWidth: 1.5)
                    TopCenterRoundedRect(cornerRadius: UI.cardRadius)
                        .trim(from: 0, to: max(0.02, min(1.0, progress)))
                        .stroke(
                            module.tint.opacity(0.85),
                            style: StrokeStyle(lineWidth: 1.75, lineCap: .round)
                        )
                }
            }
        }
    }
}

/// A rounded rectangle whose path starts at 12 o'clock (top-center) and runs
/// clockwise, so `.trim(from: 0, to: progress)` draws a clean countdown ring
/// from the top instead of leaving a seam on the right vertical edge.
struct TopCenterRoundedRect: Shape {
    var cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height) / 2)
        var p = Path()
        // Start at top-center (12 o'clock) and trace clockwise
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.maxY - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.maxY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

/// The module tiles, two by two: Writing and Voice, then Keep Awake and
/// Clipboard. One layout for the menu bar popover and the Dashboard.
struct ModuleDock: View {
    var onOpen: (MainSection) -> Void
    @Bindable private var windowModel = MainWindowModel.shared
    @Bindable private var caffeinate = CaffeinateService.shared
    @Bindable private var stt = SpeechToTextService.shared
    @Bindable private var shortcuts = ShortcutStore.shared
    @Bindable private var clipboard = ClipboardService.shared
    @Bindable private var windows = WindowSnapService.shared
    @Bindable private var prompts = PromptStore.shared
    @Bindable private var cleaner = AppCleanerService.shared
    @Bindable private var disk = DiskAnalyzerService.shared
    @Bindable private var stats = SystemStatsService.shared

    var body: some View {
        let modules = Dictionary(uniqueKeysWithValues: LokiModules.current().map { ($0.id, $0) })
        VStack(spacing: UI.spaceSM) {
            HStack(spacing: UI.spaceSM) {
                if let writing = modules["writing"] {
                    let live = windowModel.writingEnabled
                    let rewriteHint = shortcuts.activeCombo(.rewrite).map { "Tap \(shortcuts.writingGestureKey.label) or \($0.display)" }
                        ?? "Tap \(shortcuts.writingGestureKey.label) to rewrite"
                    DockTile(module: writing, detail: gestureDetail(on: windowModel.writingEnabled, hint: rewriteHint),
                             spokenDetail: live ? writing.detail : nil, onOpen: onOpen) {
                        WritingObject(tint: writing.tint, isUp: live)
                    }
                }
                if let voice = modules["voice"] {
                    let live = stt.isEnabled && shortcuts.rightOptionEnabled
                    DockTile(module: voice, detail: stt.isRecording ? voice.detail : gestureDetail(on: stt.isEnabled, hint: "Hold \(shortcuts.voiceGestureKey.label) to dictate"),
                             spokenDetail: live ? voice.detail : nil, onOpen: onOpen) {
                        if stt.isRecording {
                            LevelBars(tint: voice.tint)
                        } else {
                            VoiceObject(tint: voice.tint, isUp: live)
                        }
                    }
                }
            }
            HStack(spacing: UI.spaceSM) {
                if let keepAwake = modules["caffeinate"] {
                    let hasTimer = (caffeinate.session?.endDate != nil)
                    DockTile(
                        module: keepAwake,
                        detail: keepAwake.detail,
                        timerProgress: (caffeinate.isActive && hasTimer) ? CoffeeCup.level(for: caffeinate) : nil,
                        onOpen: onOpen
                    ) {
                        CoffeeCup(service: caffeinate, tint: keepAwake.tint)
                    }
                }
                if let history = modules["clipboard"] {
                    DockTile(module: history,
                             detail: !clipboard.isEnabled ? "Off"
                                 : (clipboard.isPaused ? "Paused" : "\(shortcuts.display(.clipboard)) for history"),
                             spokenDetail: history.detail, onOpen: onOpen) {
                        ClipboardStack(count: clipboard.items.count, tint: history.tint,
                                       isOn: clipboard.isEnabled && !clipboard.isPaused)
                    }
                }
            }
            HStack(spacing: UI.spaceSM) {
                if let winModule = modules["windows"] {
                    DockTile(
                        module: winModule,
                        detail: winModule.detail,
                        onOpen: onOpen
                    ) {
                        WindowObject(layout: windows.lastAppliedLayout, tint: winModule.tint, isUp: windows.isEnabled)
                    }
                }
                if let promptsModule = modules["prompts"] {
                    DockTile(
                        module: promptsModule,
                        detail: !prompts.isEnabled ? "Off"
                            : (shortcuts.activeCombo(.prompts).map { "\($0.display) for snippets" } ?? "\(prompts.prompts.count) saved"),
                        spokenDetail: promptsModule.detail,
                        onOpen: onOpen
                    ) {
                        PromptsStack(count: prompts.prompts.count, tint: promptsModule.tint, isOn: prompts.isEnabled)
                    }
                }
            }

            // Compact 3-up System & Storage Utilities strip (no fake daemon switches)
            HStack(spacing: UI.spaceSM) {
                let leftovers = cleaner.orphanedAppsCount
                let installedApps = cleaner.installedAppsCount
                let appDetail = leftovers > 0 ? "\(leftovers) leftovers" : "\(installedApps) apps"
                UtilityDockPill(
                    title: MainSection.cleaner.title,
                    detail: appDetail,
                    tint: UI.cleanerAccent,
                    tooltip: "Open App Manager (\(installedApps) installed, \(leftovers) leftovers)",
                    action: { onOpen(.cleaner) }
                ) {
                    Image(systemName: MainSection.cleaner.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(UI.cleanerAccent)
                }

                let freeGB = Int((Double(disk.freeVolumeBytes) / 1_000_000_000.0).rounded())
                UtilityDockPill(
                    title: MainSection.disk.title,
                    detail: "\(freeGB) GB free",
                    tint: UI.diskAccent,
                    tooltip: "Open Disk Analyzer (\(freeGB) GB available)",
                    action: { onOpen(.disk) }
                ) {
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(UI.diskAccent)
                }

                let cpuPct = Int(stats.cpu.overallPercent.rounded())
                UtilityDockPill(
                    title: MainSection.stats.title,
                    detail: "\(cpuPct)% · \(stats.memory.usedFormatted)",
                    tint: UI.statsAccent,
                    tooltip: "Open System Stats (\(cpuPct)% CPU, \(stats.memory.usedFormatted) RAM)",
                    action: { onOpen(.stats) }
                ) {
                    Image(systemName: "gauge.with.needle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(UI.statsAccent)
                }
            }
        }
    }

    /// Short line under a gesture key; the key glyph names the key. With the
    /// gesture keys off in Settings the key is pressed flat and says so.
    private func gestureDetail(on: Bool, hint: String) -> String {
        guard on else { return "Off" }
        return shortcuts.rightOptionEnabled ? hint : "On · keys off"
    }
}

/// Compact 3-column utility instrument tile for the Menu Bar Command Center
/// (Apps, Disk, System Stats) — clickable launcher with live telemetry and no fake toggle switch.
struct UtilityDockPill<Glyph: View>: View {
    let title: String
    let detail: String
    let tint: Color
    let tooltip: String
    let action: () -> Void
    @ViewBuilder var glyph: Glyph

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(UI.surfaceRaised)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(UI.controlBorder, lineWidth: 1)
                            )
                            .frame(width: 24, height: 24)
                        glyph
                    }
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(UI.textTertiary.opacity(0.75))
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(UI.textPrimary)
                        .lineLimit(1)
                    Text(detail)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(UI.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .topLeading) {
                RadialGradient(
                    colors: [tint.opacity(0.08), .clear],
                    center: .topLeading,
                    startRadius: 2,
                    endRadius: 64
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(InteractiveTileButtonStyle())
        .clipShape(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
        .tileSurface()
        .actionTooltip(tooltip)
        .accessibilityLabel("\(title), \(detail)")
    }
}

/// Today's count and six weeks at a glance: one dot per day, seven to a row,
/// oldest top-left and today last (ringed), brighter the more you did.
/// Days History no longer covers are hollow, not empty.
struct ActivityTile: View {
    @Bindable private var history = HistoryStore.shared
    static let days = 42

    /// How many of the last `days` days History fully covers. It keeps only
    /// the newest `HistoryStore.maxRecords` texts, so once it's full the
    /// oldest kept text's day, and every day before it, may be missing some.
    nonisolated static func coveredDays(oldest: Date?, isFull: Bool, days: Int, now: Date,
                                        calendar: Calendar = .current) -> Int {
        guard isFull, let oldest else { return days }
        let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: oldest),
                                          to: calendar.startOfDay(for: now)).day ?? 0
        return min(days, max(0, ago))
    }

    /// Rewrites and dictations per day, oldest first; the last is today.
    nonisolated static func dailyCounts(_ dates: [Date], days: Int, now: Date, calendar: Calendar = .current) -> [Int] {
        let today = calendar.startOfDay(for: now)
        var counts = Array(repeating: 0, count: days)
        for date in dates {
            let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? days
            if (0..<days).contains(ago) { counts[days - 1 - ago] += 1 }
        }
        return counts
    }

    /// 0 = nothing that day; 1…4 = the day's share of the busiest day shown.
    nonisolated static func levels(_ counts: [Int]) -> [Int] {
        let peak = counts.max() ?? 0
        guard peak > 0 else { return counts.map { _ in 0 } }
        return counts.map { $0 == 0 ? 0 : max(1, Int((4 * Double($0) / Double(peak)).rounded(.up))) }
    }

    var body: some View {
        let dates = history.records.map(\.date)
        // Once a minute, so "today" rolls over at midnight with the popover open.
        TimelineView(.everyMinute) { context in
            grid(dates: dates, now: context.date)
        }
    }

    private func grid(dates: [Date], now: Date) -> some View {
        let counts = Self.dailyCounts(dates, days: Self.days, now: now)
        let covered = Self.coveredDays(oldest: dates.min(), isFull: dates.count >= HistoryStore.maxRecords,
                                       days: Self.days, now: now)
        let firstKnown = Self.days - covered
        let levels = Self.levels(counts.indices.map { $0 >= firstKnown ? counts[$0] : 0 })
        let total = counts[firstKnown...].reduce(0, +)
        return HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 17)).foregroundStyle(Pop.dim)
                .frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Writing history").font(.system(size: 13, weight: .medium))
                // One line like the tiles beside it; the dot grid beside it shows the weeks.
                Text("\(counts.last ?? 0) today")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Pop.dim)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            HStack(spacing: 1.5) {
                ForEach(0..<(Self.days / 7), id: \.self) { week in
                    VStack(spacing: 1.5) {
                        ForEach(0..<7, id: \.self) { weekday in
                            let day = week * 7 + weekday
                            let shape = RoundedRectangle(cornerRadius: 1, style: .continuous)
                            if day < firstKnown {
                                shape.strokeBorder(Pop.line, lineWidth: 1).frame(width: 3, height: 3)   // History no longer covers it
                            } else {
                                shape.fill(levels[day] == 0 ? Pop.chip : Pop.clip.opacity(Self.stepOpacity[levels[day]]))
                                    .frame(width: 3, height: 3)
                            }
                        }
                    }
                }
            }
            .help(covered < Self.days
                  ? "Texts fixed or dictated. History keeps the last \(HistoryStore.maxRecords), so hollow days aren't counted."
                  : "Texts fixed or dictated, last six weeks")
        }
        .frame(maxHeight: .infinity)
        .padding(.horizontal, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(counts.last ?? 0) texts today, \(total) in the last "
                            + (covered < Self.days ? "\(covered) days" : "six weeks") + ". Nothing sent off this Mac.")
    }

    /// Sequential single-hue ramp (v3 spec): one green, stepped by the day's share of the busiest day.
    private static let stepOpacity: [Double] = [0, 0.35, 0.55, 0.78, 1]
}

/// A keyboard key as the object: it sits up on its ledge while the module's
/// gesture is live and is pressed flat while the module is off.
struct KeyObject: View {
    let glyph: String
    let legend: String
    let tint: Color
    let isUp: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        VStack(spacing: 0) {
            Text(glyph)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint)
            Text(legend)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(UI.textTertiary)
        }
        .frame(width: 40, height: 32)
        .background(shape.fill(isUp ? UI.surfaceRaised : UI.surfaceInset))
        .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
        .background(shape.fill(UI.keyLedge).offset(y: isUp ? 2.5 : 0))   // the key's side
        .offset(y: isUp ? 0 : 1.5)
        .frame(height: 36, alignment: .top)
        .animation(reduceMotion ? nil : UI.Motion.standard, value: isUp)
    }
}

/// A physical silicon chip object on a 2.5pt ledge: sits up while the local
/// engine is loaded and ready, pressed flat when stopped. Used by the sidebar
/// footer and the Dashboard's on-device tile.
struct ChipObject: View {
    let topLabel: String
    let bottomLabel: String
    let tint: Color
    let isUp: Bool
    var isGoogleModel: Bool = false
    var isAppleModel: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        VStack(spacing: 1.5) {
            if isGoogleModel {
                GoogleGMark(size: 12)
            } else if isAppleModel {
                Image(systemName: "apple.logo")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(UI.textPrimary)
            } else {
                Text(topLabel)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint)
            }
            Text(bottomLabel)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(UI.textTertiary)
        }
        .frame(width: 40, height: 32)
        .background(shape.fill(isUp ? UI.surfaceRaised : UI.surfaceInset))
        .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
        .background(shape.fill(UI.keyLedge).offset(y: isUp ? 2.5 : 0))
        .offset(y: isUp ? 0 : 1.5)
        .frame(height: 36, alignment: .top)
        .animation(reduceMotion ? nil : UI.Motion.standard, value: isUp)
    }
}

/// Writing as a tactile keycap/slate showing "Aa" with a live blinking/gliding
/// blue typing caret and underline (Core Animation), sitting on a 2.5pt ledge.
struct WritingObject: View {
    let tint: Color
    let isUp: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 2) {
            Text("Aa")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(isUp ? UI.textPrimary : UI.textTertiary)
            WritingCaretLayer(color: NSColor(tint), active: isUp, animated: isUp && !reduceMotion)
                .frame(width: 6, height: 16)
        }
        .frame(width: 42, height: 34)
        .background(shape.fill(isUp ? UI.surfaceRaised : UI.surfaceInset))
        .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
        .background(shape.fill(UI.keyLedge).offset(y: isUp ? 2.5 : 0))
        .offset(y: isUp ? 0 : 1.5)
        .frame(height: 38, alignment: .top)
        .animation(reduceMotion ? nil : UI.Motion.standard, value: isUp)
    }
}

/// Voice as a tactile keycap/slate with 5 sculpted coral waveform bars that
/// breathe gently in Core Animation when Voice is ready.
struct VoiceObject: View {
    let tint: Color
    let isUp: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VoiceIdleBarsLayer(color: NSColor(tint), active: isUp, animated: isUp && !reduceMotion)
            .frame(width: 42, height: 34)
            .background(shape.fill(isUp ? UI.surfaceRaised : UI.surfaceInset))
            .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
            .background(shape.fill(UI.keyLedge).offset(y: isUp ? 2.5 : 0))
            .offset(y: isUp ? 0 : 1.5)
            .frame(height: 38, alignment: .top)
            .animation(reduceMotion ? nil : UI.Motion.standard, value: isUp)
    }
}

private struct VoiceIdleBarsLayer: NSViewRepresentable {
    let color: NSColor
    let active: Bool
    let animated: Bool

    func makeNSView(context: Context) -> VoiceIdleBarsNSView {
        let v = VoiceIdleBarsNSView()
        v.wantsLayer = true
        return v
    }

    func updateNSView(_ view: VoiceIdleBarsNSView, context: Context) {
        view.color = color
        view.active = active
        view.animated = animated
    }
}

private final class VoiceIdleBarsNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var color: NSColor = .systemRed { didSet { if color != oldValue { rebuild() } } }
    var active: Bool = true { didSet { if active != oldValue { rebuild() } } }
    var animated: Bool = true { didSet { if animated != oldValue { rebuild() } } }
    private var builtSize = CGSize.zero

    override func layout() {
        super.layout()
        guard bounds.size != builtSize else { return }
        builtSize = bounds.size
        rebuild()
    }

    private func rebuild() {
        guard let layer, bounds.width > 0 else { return }
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let heights: [CGFloat] = [7, 13, 18, 12, 8]
        let barW: CGFloat = 2.6
        let gap: CGFloat = 3.2
        let totalW = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
        let startX = (bounds.width - totalW) / 2
        let midY = bounds.height / 2

        for (i, bh) in heights.enumerated() {
            let bar = CAShapeLayer()
            let x = startX + CGFloat(i) * (barW + gap)
            bar.path = CGPath(roundedRect: CGRect(x: 0, y: -bh / 2, width: barW, height: bh), cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil)
            bar.position = CGPoint(x: x, y: midY)
            bar.fillColor = (active ? color : NSColor.labelColor.withAlphaComponent(0.28)).cgColor
            layer.addSublayer(bar)
            guard animated else { continue }

            let pulse = CAKeyframeAnimation(keyPath: "transform.scale.y")
            pulse.values = [1.0, i % 2 == 0 ? 1.28 : 0.76, 1.0]
            pulse.keyTimes = [0, 0.5, 1]
            pulse.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            pulse.duration = 1.9
            pulse.repeatCount = .infinity
            pulse.timeOffset = Double(i) * 0.25
            bar.add(pulse, forKey: "pulse")
        }
    }
}

private struct WritingCaretLayer: NSViewRepresentable {
    let color: NSColor
    let active: Bool
    let animated: Bool

    func makeNSView(context: Context) -> WritingCaretNSView {
        let view = WritingCaretNSView()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: WritingCaretNSView, context: Context) {
        view.color = color
        view.active = active
        view.animated = animated
    }
}

private final class WritingCaretNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var color: NSColor = .systemBlue { didSet { if color != oldValue { rebuild() } } }
    var active: Bool = true { didSet { if active != oldValue { rebuild() } } }
    var animated: Bool = true { didSet { if animated != oldValue { rebuild() } } }
    private var builtSize = CGSize.zero

    override func layout() {
        super.layout()
        guard bounds.size != builtSize else { return }
        builtSize = bounds.size
        rebuild()
    }

    private func rebuild() {
        guard let layer, bounds.width > 0 else { return }
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let h = bounds.height
        let cx = bounds.width / 2

        let caret = CAShapeLayer()
        let path = CGMutablePath()
        path.move(to: CGPoint(x: cx, y: 2))
        path.addLine(to: CGPoint(x: cx, y: h - 2))
        path.move(to: CGPoint(x: cx - 2, y: 2))
        path.addLine(to: CGPoint(x: cx + 2, y: 2))
        path.move(to: CGPoint(x: cx - 2, y: h - 2))
        path.addLine(to: CGPoint(x: cx + 2, y: h - 2))
        caret.path = path
        caret.strokeColor = (active ? color : NSColor.labelColor.withAlphaComponent(0.28)).cgColor
        caret.lineWidth = 1.7
        caret.lineCap = .round
        layer.addSublayer(caret)

        guard animated else { return }

        let pulse = CAKeyframeAnimation(keyPath: "opacity")
        pulse.values = [1.0, 0.25, 1.0]
        pulse.keyTimes = [0, 0.5, 1.0]
        pulse.duration = 1.15
        pulse.repeatCount = .infinity
        caret.add(pulse, forKey: "pulse")
    }
}

/// Clipboard as a stack of slips: taller as history grows (one slip up to
/// 9 copies, two up to 49, then three), the count on the top slip, which
/// is raised while the module is on and flat while it's off.
struct ClipboardStack: View {
    let count: Int
    let tint: Color
    let isOn: Bool
    /// False where the page already prints the count beside the object.
    var showsCount: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func layers(for count: Int) -> Int {
        count < 10 ? 1 : (count < 50 ? 2 : 3)
    }

    var body: some View {
        let layers = Self.layers(for: count)
        ZStack(alignment: .bottomLeading) {
            ForEach((0..<layers).reversed(), id: \.self) { layer in
                let top = layer == 0
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                shape.fill(top && isOn ? UI.surfaceRaised : UI.surfaceInset)
                    .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
                    .background(shape.fill(top && isOn ? UI.keyLedge : Color.clear).offset(y: 2))
                    .frame(width: 34, height: 26)
                    .offset(x: CGFloat(layer) * 3.5, y: -CGFloat(layer) * 4)
            }
            VStack(spacing: 2) {
                Capsule()
                    .fill(UI.textTertiary.opacity(isOn ? 0.45 : 0.25))
                    .frame(width: 14, height: 1.5)
                if showsCount {
                    Text(count > 999 ? "999+" : "\(count)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isOn ? tint : UI.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .contentTransition(.numericText())
                }
            }
            .frame(width: 34, height: 26, alignment: .center)
        }
        .frame(width: 42, height: 38, alignment: .bottomLeading)
        .animation(reduceMotion ? nil : UI.Motion.standard, value: count)
        .animation(reduceMotion ? nil : UI.Motion.standard, value: layers)
    }
}

/// Windows as a tactile keycap/slate showing a miniature screen with the
/// active/last-snapped tile highlighted in `tint` when the module is on.
struct WindowObject: View {
    let layout: WindowTileLayout
    let tint: Color
    let isUp: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        WindowTileDiagram(layout: layout, tint: isUp ? tint : UI.textTertiary)
            .padding(6)
            .frame(width: 42, height: 34)
            .background(shape.fill(isUp ? UI.surfaceRaised : UI.surfaceInset))
            .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
            .background(shape.fill(UI.keyLedge).offset(y: isUp ? 2.5 : 0))
            .offset(y: isUp ? 0 : 1.5)
            .frame(height: 38, alignment: .top)
            .animation(reduceMotion ? nil : UI.Motion.standard, value: isUp)
            .animation(reduceMotion ? nil : UI.Motion.standard, value: layout)
    }
}

/// Prompts as a fanned card stack with a prompt sparkle badge and saved count.
struct PromptsStack: View {
    let count: Int
    let tint: Color
    let isOn: Bool
    /// False where the page already prints the count beside the object.
    var showsCount: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layers = min(3, max(1, count == 0 ? 1 : (count == 1 ? 1 : (count < 5 ? 2 : 3))))
        ZStack(alignment: .bottomLeading) {
            ForEach((0..<layers).reversed(), id: \.self) { layer in
                let top = layer == 0
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                shape.fill(top && isOn ? UI.surfaceRaised : UI.surfaceInset)
                    .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
                    .background(shape.fill(top && isOn ? UI.keyLedge : Color.clear).offset(y: 2))
                    .frame(width: 34, height: 26)
                    .offset(x: CGFloat(layer) * 3.5, y: -CGFloat(layer) * 4)
            }
            HStack(spacing: 2.5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(isOn ? tint : UI.textTertiary)
                if showsCount {
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isOn ? tint : UI.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .contentTransition(.numericText())
                }
            }
            .frame(width: 34, height: 26, alignment: .center)
        }
        .frame(width: 42, height: 38, alignment: .bottomLeading)
        .animation(reduceMotion ? nil : UI.Motion.standard, value: count)
    }
}

/// Redact object: a sealed slip with the number of saved secrets.
struct RedactObject: View {
    let count: Int
    let tint: Color
    let isOn: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        HStack(spacing: 2.5) {
            Image(systemName: "eye.slash").font(.system(size: 8.5, weight: .bold))
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(isOn ? tint : UI.textTertiary)
        .frame(width: 34, height: 26)
        .background(shape.fill(isOn ? UI.surfaceRaised : UI.surfaceInset))
        .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
        .background(shape.fill(isOn ? UI.keyLedge : Color.clear).offset(y: 2))
        .frame(width: 42, height: 38, alignment: .bottomLeading)
        .accessibilityHidden(true)
    }
}

/// App Manager object: application suite badge with item count.
struct CleanerObject: View {
    let tint: Color
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack {
            shape.fill(UI.surfaceRaised)
                .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
                .background(shape.fill(UI.keyLedge).offset(y: 2.5))

            HStack(spacing: 3.5) {
                Image(systemName: "app.badge.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                if count > 0 {
                    Text(count > 99 ? "99+" : count.formatted())
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(tint)
                        .contentTransition(.numericText())
                        .padding(.horizontal, 3.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(tint.opacity(0.18))
                        )
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : UI.Motion.standard, value: count)
        }
        .frame(width: 42, height: 34)
        .frame(height: 38, alignment: .top)
    }
}

/// Storage Disc object: APFS internal drive enclosure with live capacity gauge.
struct StorageDiscObject: View {
    let tint: Color
    @Bindable private var disk = DiskAnalyzerService.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let free = disk.freeVolumeBytes
        let total = disk.totalVolumeBytes
        let usedRatio = total > 0 ? max(0.05, min(0.95, Double(total - free) / Double(total))) : 0.65
        let scanning = disk.isScanning || disk.isScanningLargeFiles || disk.isScanningDeepClean

        ZStack {
            shape.fill(UI.surfaceRaised)
                .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
                .background(shape.fill(UI.keyLedge).offset(y: 2.5))

            VStack(spacing: 3) {
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(tint)
                    .opacity(scanning ? 0.75 : 1.0)
                    .animation(scanning && !reduceMotion ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : .default, value: scanning)

                // Mini APFS capacity bar
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(UI.controlBorder.opacity(0.55))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(2.5, 22.0 * CGFloat(usedRatio)))
                }
                .frame(width: 22, height: 2.5)
            }
        }
        .frame(width: 42, height: 34)
        .frame(height: 38, alignment: .top)
    }
}

/// Telemetry Wave object: hardware performance gauge with live CPU load needle.
struct TelemetryWaveObject: View {
    let tint: Color
    @Bindable private var stats = SystemStatsService.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let cpuPct = stats.cpu.overallPercent

        ZStack {
            shape.fill(UI.surfaceRaised)
                .overlay(shape.strokeBorder(UI.controlBorder, lineWidth: 1))
                .background(shape.fill(UI.keyLedge).offset(y: 2.5))

            VStack(spacing: 2) {
                Image(systemName: "gauge.with.needle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .scaleEffect(cpuPct > 75.0 && !reduceMotion ? 1.08 : 1.0)
                    .animation(reduceMotion ? nil : UI.Motion.settle, value: Int(cpuPct / 10.0))

                Text("\(Int(cpuPct.rounded()))%")
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint.opacity(0.85))
            }
        }
        .frame(width: 42, height: 34)
        .frame(height: 38, alignment: .top)
    }
}

/// Voice while listening: seven bars that rise and fall with the microphone
/// level (a fixed voice-like profile scaled by it; this toolchain has no
/// @State macro plugin to keep a rolling history). Reads the level itself so
/// only the bars redraw at audio rate; still with Reduce Motion (§1 Motion).
struct LevelBars: View {
    let tint: Color
    @Bindable private var stt = SpeechToTextService.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let profile: [CGFloat] = [0.55, 0.85, 0.45, 1.0, 0.65, 0.9, 0.5]

    var body: some View {
        let level = reduceMotion ? 0.5 : CGFloat(LevelTrace.loudness(stt.audioLevel))
        let scale = 0.15 + 0.85 * level
        HStack(spacing: 3) {
            ForEach(Self.profile.indices, id: \.self) { i in
                Capsule()
                    .fill(tint)
                    .frame(width: 3.5, height: max(3.5, 30 * Self.profile[i] * scale))
            }
        }
        .frame(width: 40, height: 36)
        .animation(reduceMotion ? nil : UI.Motion.instant, value: scale)
    }
}

/// Keep Awake as a cup on its saucer: full until you turn it off, draining
/// over a timed session, empty when the Mac may sleep. Steam rises while
/// it's on; a thin stream pours in while something else keeps it full (an
/// app you picked, or a rule). Still wisps and a still line with Reduce Motion.
struct CoffeeCup: View {
    let level: Double
    let isOn: Bool
    var isTopped = false
    let tint: Color
    var size: CGFloat = 40
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor static func level(for service: CaffeinateService) -> Double {
        KeepAwakePolicy.cupLevel(service.holder, now: service.updatedAt)
    }

    @MainActor init(service: CaffeinateService, tint: Color, size: CGFloat = 40) {
        self.init(level: Self.level(for: service), isOn: service.isActive,
                  isTopped: service.isActive && KeepAwakePolicy.isTopped(service.holder), tint: tint, size: size)
    }

    init(level: Double, isOn: Bool, isTopped: Bool = false, tint: Color, size: CGFloat = 40) {
        self.level = level
        self.isOn = isOn
        self.isTopped = isTopped
        self.tint = tint
        self.size = size
    }

    var body: some View {
        ZStack {
            CupBody().fill(UI.insetFill)
            CupBody()
                .fill(LinearGradient(colors: [tint, tint.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                .clipShape(LiquidLevel(level: level))
                // Pours on switch on/off only: countdown ticks move the level
                // < 0.1 pt, and animating each one kept the popover redrawing.
                .animation(reduceMotion ? nil : UI.Motion.pour, value: isOn)
            CupOutline().stroke(UI.textSecondary, style: StrokeStyle(lineWidth: 1.5 * size / 40, lineCap: .round, lineJoin: .round))
            if isOn { Steam(animated: !reduceMotion) }
            if isOn && isTopped { Pour(color: NSColor(tint), animated: !reduceMotion) }
        }
        .frame(width: size, height: size)
    }
}

/// The cup's inside, in unit coordinates of its 40 pt frame.
struct CupBody: Shape {
    static let top = 0.30, bottom = 0.86

    func path(in r: CGRect) -> Path {
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        var p = Path()
        p.move(to: pt(0.10, Self.top))
        p.addLine(to: pt(0.70, Self.top))
        p.addLine(to: pt(0.64, 0.76))
        p.addQuadCurve(to: pt(0.54, Self.bottom), control: pt(0.62, Self.bottom))
        p.addLine(to: pt(0.26, Self.bottom))
        p.addQuadCurve(to: pt(0.16, 0.76), control: pt(0.18, Self.bottom))
        p.closeSubpath()
        return p
    }
}

/// Rim, handle and saucer.
struct CupOutline: Shape {
    func path(in r: CGRect) -> Path {
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        var p = CupBody().path(in: r)
        p.addArc(center: pt(0.70, 0.50), radius: r.width * 0.11,
                 startAngle: .degrees(-75), endAngle: .degrees(75), clockwise: false)
        p.move(to: pt(0.04, 0.94))
        p.addLine(to: pt(0.86, 0.94))
        return p
    }
}

/// Everything below the coffee's surface; animates as the level changes.
struct LiquidLevel: Shape {
    var level: Double
    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func path(in r: CGRect) -> Path {
        let top = r.minY + r.height * (CupBody.bottom - (CupBody.bottom - CupBody.top) * level)
        return Path(CGRect(x: r.minX, y: top, width: r.width, height: r.maxY - top))
    }
}

/// Two wisps that rise and fade over the cup. Core Animation runs the loop
/// outside the app (a SwiftUI TimelineView redrew the whole popover each
/// frame: 7–12% of a core while it was open).
private struct Steam: NSViewRepresentable {
    let animated: Bool

    func makeNSView(context: Context) -> SteamView {
        let view = SteamView()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: SteamView, context: Context) {
        view.animated = animated
    }
}

private final class SteamView: NSView {
    /// Click-through: it sits inside the tile's button, and as a non-key
    /// panel's subview it would eat the first click on the cup.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var animated = true {
        didSet { if animated != oldValue { builtSize = .zero; needsLayout = true } }
    }
    private var builtSize = CGSize.zero

    // Built once per size (or Reduce Motion change), not on every SwiftUI
    // update, so the countdown's ticks don't restart the loop.
    override func layout() {
        super.layout()
        guard bounds.size != builtSize, let layer else { return }
        builtSize = bounds.size
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let w = bounds.width, h = bounds.height      // y up: the rim is at 0.70 h

        // Brewing bubbles rising inside the hot coffee (0.22 h -> 0.64 h)
        if animated {
            for (bIdx, bx) in [0.28, 0.42, 0.52].enumerated() {
                let bubble = CAShapeLayer()
                let r: CGFloat = max(1.3, w * 0.034)
                bubble.path = CGPath(ellipseIn: CGRect(x: w * bx - r, y: h * (0.30 + Double(bIdx) * 0.10), width: r * 2, height: r * 2), transform: nil)
                bubble.fillColor = NSColor(red: 1.0, green: 0.90, blue: 0.70, alpha: 0.75).cgColor
                bubble.opacity = 0.55
                layer.addSublayer(bubble)

                let rise = CABasicAnimation(keyPath: "transform.translation.y")
                rise.fromValue = -h * 0.06
                rise.toValue = h * 0.24
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0.25, 0.75, 0.20]
                fade.keyTimes = [0, 0.5, 1]
                let group = CAAnimationGroup()
                group.animations = [rise, fade]
                group.duration = 1.8
                group.repeatCount = .infinity
                group.timeOffset = Double(bIdx) * 0.6
                bubble.add(group, forKey: "brewBubble")
            }
        }

        // Three warm aroma/smell curls rising and swaying above the rim
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let outerSteamColor = isDark
            ? NSColor.white
            : NSColor(srgbRed: 0.58, green: 0.42, blue: 0.22, alpha: 1.0)
        let innerSteamColor = isDark
            ? NSColor(srgbRed: 1.0, green: 0.82, blue: 0.50, alpha: 1.0)
            : NSColor(srgbRed: 0.82, green: 0.52, blue: 0.14, alpha: 1.0)

        for (i, x) in [0.22, 0.39, 0.56].enumerated() {
            let cx = w * x
            let path = CGMutablePath()
            path.move(to: CGPoint(x: cx, y: h * 0.73))
            path.addCurve(to: CGPoint(x: cx, y: h * 0.97),
                          control1: CGPoint(x: cx + w * 0.09, y: h * 0.80),
                          control2: CGPoint(x: cx - w * 0.09, y: h * 0.89))
            let wisp = CAShapeLayer()
            wisp.path = path
            wisp.fillColor = nil
            wisp.strokeColor = (i == 1 ? innerSteamColor : outerSteamColor).cgColor
            wisp.lineWidth = i == 1 ? 1.65 : 1.4
            wisp.lineCap = .round
            wisp.opacity = 0.60
            layer.addSublayer(wisp)
            guard animated else { continue }

            let rise = CABasicAnimation(keyPath: "transform.translation.y")
            rise.fromValue = -h * 0.02
            rise.toValue = h * 0.07
            let sway = CAKeyframeAnimation(keyPath: "transform.translation.x")
            let dir: CGFloat = (i % 2 == 0) ? 1 : -1
            sway.values = [0, dir * w * 0.04, -dir * w * 0.03, 0]
            sway.keyTimes = [0, 0.35, 0.75, 1]
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0.28, 0.75, 0.50, 0.28]
            fade.keyTimes = [0, 0.4, 0.75, 1]
            fade.timingFunctions = [
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .easeInEaseOut),
                CAMediaTimingFunction(name: .easeIn)
            ]
            let loop = CAAnimationGroup()
            loop.animations = [rise, sway, fade]
            loop.duration = 2.4
            loop.repeatCount = .infinity
            loop.timeOffset = Double(i) * 0.8
            wisp.add(loop, forKey: "steam")
        }
    }
}

/// The stream that keeps the cup topped up: a dashed line flowing into the
/// coffee (Core Animation, like the steam). Reduce Motion: a still line.
private struct Pour: NSViewRepresentable {
    let color: NSColor
    let animated: Bool

    func makeNSView(context: Context) -> PourView {
        let view = PourView()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: PourView, context: Context) {
        view.color = color
        view.animated = animated
    }
}

private final class PourView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var color = NSColor.white {
        didSet { if color != oldValue { builtSize = .zero; needsLayout = true } }
    }
    var animated = true {
        didSet { if animated != oldValue { builtSize = .zero; needsLayout = true } }
    }
    private var builtSize = CGSize.zero

    override func layout() {
        super.layout()
        guard bounds.size != builtSize, let layer else { return }
        builtSize = bounds.size
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let w = bounds.width, h = bounds.height      // y up: the rim is at 0.70 h
        let path = CGMutablePath()
        path.move(to: CGPoint(x: w * 0.62, y: h))
        path.addLine(to: CGPoint(x: w * 0.62, y: h * 0.62))
        let stream = CAShapeLayer()
        stream.path = path
        stream.strokeColor = color.cgColor
        stream.lineWidth = max(1, w / 28)
        stream.lineCap = .round
        stream.opacity = 0.9
        layer.addSublayer(stream)
        guard animated else { return }
        stream.lineDashPattern = [NSNumber(value: Double(h) / 10), NSNumber(value: Double(h) / 16)]
        let flow = CABasicAnimation(keyPath: "lineDashPhase")
        flow.fromValue = 0
        flow.toValue = -(h / 10 + h / 16)
        flow.duration = 0.45
        flow.repeatCount = .infinity
        stream.add(flow, forKey: "pour")
    }
}

/// The optional menu bar cup (template image): the outline, filled to `level`.
struct MenuBarCup: View {
    let level: Double

    var body: some View {
        ZStack {
            CupBody().fill(Color.black).clipShape(LiquidLevel(level: level))
            CupOutline().stroke(Color.black, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
    }
}


// MARK: - Previews

#if DEBUG
// Sample state only. ModuleDock, ActivityTile, StorageDiscObject, TelemetryWaveObject
// and LevelBars read live `.shared` services, so they are left out.
#Preview("Dock objects") {
    let columns = Array(repeating: GridItem(.fixed(96), spacing: 20), count: 4)
    return LazyVGrid(columns: columns, spacing: 24) {
        WritingObject(tint: UI.writingAccent, isUp: true)
        WritingObject(tint: UI.writingAccent, isUp: false)
        VoiceObject(tint: UI.voiceAccent, isUp: true)
        VoiceObject(tint: UI.voiceAccent, isUp: false)
        KeyObject(glyph: "⌥", legend: "option", tint: UI.writingAccent, isUp: true)
        KeyObject(glyph: "⌥", legend: "option", tint: UI.writingAccent, isUp: false)
        ChipObject(topLabel: "Gemma", bottomLabel: "E2B", tint: UI.modelsAccent, isUp: true, isGoogleModel: true)
        ChipObject(topLabel: "Apple", bottomLabel: "AI", tint: UI.modelsAccent, isUp: true, isAppleModel: true)
        ClipboardStack(count: 12, tint: UI.clipboardAccent, isOn: true)
        ClipboardStack(count: 0, tint: UI.clipboardAccent, isOn: false)
        PromptsStack(count: 8, tint: UI.promptsAccent, isOn: true)
        PromptsStack(count: 0, tint: UI.promptsAccent, isOn: false)
        WindowObject(layout: .leftHalf, tint: UI.windowsAccent, isUp: true)
        WindowObject(layout: .maximize, tint: UI.windowsAccent, isUp: false)
        RedactObject(count: 3, tint: UI.redactAccent, isOn: true)
        CleanerObject(tint: UI.cleanerAccent, count: 4)
        CoffeeCup(level: 0.7, isOn: true, tint: UI.caffeinateAccent)
        CoffeeCup(level: 1, isOn: true, isTopped: true, tint: UI.caffeinateAccent)
        CoffeeCup(level: 0, isOn: false, tint: UI.caffeinateAccent)
        MenuBarCup(level: 0.5)
    }
    .padding(32)
    .background(UI.detailBackground)
}

#Preview("Dock tiles") {
    let writing = ModuleItem(id: "writing", title: "Writing", symbol: "pencil", tint: UI.writingAccent,
                             detail: "Rewrite at the caret", isOn: .constant(true), section: .writing)
    let clipboard = ModuleItem(id: "clipboard", title: "Clipboard", symbol: "doc.on.clipboard",
                               tint: UI.clipboardAccent, detail: "Copy history", isOn: .constant(false),
                               section: .clipboard)
    return HStack(spacing: 16) {
        DockTile(module: writing, detail: "Tap for suggestions", onOpen: { _ in }) {
            WritingObject(tint: writing.tint, isUp: true)
        }
        DockTile(module: clipboard, detail: "Off", onOpen: { _ in }) {
            ClipboardStack(count: 0, tint: clipboard.tint, isOn: false)
        }
        DockTile(module: writing, detail: "42 min left", wide: true, timerProgress: 0.6, onOpen: { _ in }) {
            CoffeeCup(level: 0.6, isOn: true, tint: UI.caffeinateAccent)
        }
    }
    .padding(32)
    .background(UI.detailBackground)
}
#endif
