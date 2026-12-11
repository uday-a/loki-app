import AppKit
import Foundation
import QuartzCore
import SwiftUI

struct SelectionIconView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: HoverSuggestionsModel
    var anchor: IconAnchor
    var onTap: () -> Void
    var onDragChanged: (CGSize) -> Void
    var onDragEnded: (CGSize) -> Void
    var onSelectAnchor: (IconAnchor) -> Void
    var onHideIcon: () -> Void

    /// Spoken equivalent of the badge: color and count alone are not enough.
    private var badgeAccessibilityValue: String {
        if let count = model.badgeCount, count > 0 {
            return count == 1 ? "1 suggestion available" : "\(count) suggestions available"
        }
        if model.isChecking { return "Checking writing" }
        if model.badgeCount == 0 { return "No issues found" }
        return "No check yet"
    }

    @State private var isHovering = false

    private var issueCount: Int? {
        if let count = model.badgeCount, count > 0 { return count }
        return nil
    }

    private let tileShape = RoundedRectangle(cornerRadius: 5, style: .continuous)
    private let tileColor = Color(red: 48.0 / 255, green: 78.0 / 255, blue: 145.0 / 255)

    /// The four strokes from the gallery's Aligned text icon, scaled to 15pt.
    private var alignedTextMark: some View {
        Path { path in
            for (row, width) in [10.0, 10.0, 6.25, 8.125].enumerated() {
                let y = CGFloat(row + 1) * 3.125
                path.move(to: CGPoint(x: 2.5, y: y))
                path.addLine(to: CGPoint(x: 2.5 + width, y: y))
            }
        }
        .stroke(.white, style: StrokeStyle(lineWidth: 1.375, lineCap: .round))
        .frame(width: 15, height: 15)
    }

    private var iconTile: some View {
        alignedTextMark
        .frame(width: 22, height: 22)
        .background(
            tileShape
                .fill(tileColor)
                .overlay(tileShape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
        )
        .overlay {
            if model.isChecking && issueCount == nil {
                if reduceMotion {
                    tileShape.strokeBorder(.white.opacity(0.8), lineWidth: 1.3)
                } else {
                    CheckingPerimeter()
                        .frame(width: 22, height: 22)
                }
            } else if model.badgeCount == 0 {
                tileShape.strokeBorder(.white.opacity(0.6), lineWidth: 1.2)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let count = issueCount {
                Text(count > 9 ? "9+" : "\(count)")
                    .font(.system(size: 8.3, weight: .bold).monospacedDigit())
                    .foregroundColor(.white)
                    .padding(.horizontal, 3.2)
                    .frame(minWidth: 12.8, minHeight: 12.8)
                    .background(Capsule().fill(UI.stateError))
                    .overlay(Capsule().strokeBorder(tileColor, lineWidth: 1.2).padding(-1.2))
                    .offset(x: 7, y: -7)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
    }

    var body: some View {
        let enlargeOnHover = isHovering && !reduceMotion
        Button {
            onTap()
        } label: {
            // 44x44 hit target with the smaller tile centered inside.
            // The backing rect uses a near-invisible fill (not Color.clear,
            // which does not hit-test) so the whole square is tappable.
            // The rim signals checking or clean text. The badge shows fixes.
            ZStack {
                Rectangle()
                    .fill(Color.white.opacity(0.001))
                    .frame(width: 44, height: 44)

                iconTile
                    .scaleEffect(enlargeOnHover ? 1.1 : 1)
                    .animation(reduceMotion ? nil : UI.Motion.quick, value: enlargeOnHover)   // hover: no bounce
                    .animation(reduceMotion ? nil : UI.Motion.settle, value: model.badgeCount)
            }
            // The ZStack must itself be 44x44: sized to the visual tile,
            // its content shape would leave a dead ring unclickable.
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .frame(width: 44, height: 44)
        .onHover { hovering in
            isHovering = hovering
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { value in onDragChanged(value.translation) }
                .onEnded { value in onDragEnded(value.translation) }
        )
        .contextMenu {
            ForEach(IconAnchor.allCases, id: \.self) { spot in
                Button {
                    onSelectAnchor(spot)
                } label: {
                    if spot == anchor {
                        Label(spot.title, systemImage: "checkmark")
                    } else {
                        Text(spot.title)
                    }
                }
            }
            Divider()
            if let app = AccessibilityService.shared.resolveTargetApp(),
               let bundleId = app.bundleIdentifier,
               let name = app.localizedName {
                Button("Disable in \(name)") {
                    AppFilterStore.shared.setEnabled(false, for: bundleId)
                }
            }
            Button("Hide Floating Icon Everywhere") { onHideIcon() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Loki writing suggestions")
        .accessibilityValue(badgeAccessibilityValue)
        .accessibilityHint("Opens the editor. Drag toward a corner of the text field to move the icon there, or use the Floating icon menu in the menu bar.")
        .accessibilityAction { onTap() }
        .help("Loki suggestions · drag to a field corner, right-click for placement options")
    }
}

/// A compositor-owned checking arc. The previous SwiftUI TimelineView
/// invalidated the complete floating icon tree 30 times per second.
private struct CheckingPerimeter: NSViewRepresentable {
    func makeNSView(context: Context) -> CheckingPerimeterView {
        CheckingPerimeterView()
    }

    func updateNSView(_ nsView: CheckingPerimeterView, context: Context) {
        nsView.ensureAnimation()
    }
}

private final class CheckingPerimeterView: NSView {
    private let arc = CAShapeLayer()
    private let wrappedArc = CAShapeLayer()
    private var builtSize = CGSize.zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        arc.fillColor = nil
        arc.strokeColor = NSColor.white.withAlphaComponent(0.8).cgColor
        arc.lineWidth = 1.3
        arc.lineCap = .round
        arc.strokeStart = 0
        arc.strokeEnd = 0.28
        layer?.addSublayer(arc)
        wrappedArc.fillColor = nil
        wrappedArc.strokeColor = arc.strokeColor
        wrappedArc.lineWidth = arc.lineWidth
        wrappedArc.lineCap = arc.lineCap
        wrappedArc.strokeStart = 0
        wrappedArc.strokeEnd = 0
        layer?.addSublayer(wrappedArc)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard bounds.size != builtSize else {
            ensureAnimation()
            return
        }
        builtSize = bounds.size
        arc.frame = bounds
        wrappedArc.frame = bounds
        let path = CGPath(
            roundedRect: bounds.insetBy(dx: 0.65, dy: 0.65),
            cornerWidth: 4.35,
            cornerHeight: 4.35,
            transform: nil
        )
        arc.path = path
        wrappedArc.path = path
        ensureAnimation()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            arc.removeAnimation(forKey: "checkingRotation")
            wrappedArc.removeAnimation(forKey: "checkingRotation")
        }
    }

    func ensureAnimation() {
        guard window != nil, arc.animation(forKey: "checkingRotation") == nil else { return }
        let keyTimes: [NSNumber] = [0, 0.72, 1]
        let start = CAKeyframeAnimation(keyPath: "strokeStart")
        start.values = [0, 0.72, 1]
        start.keyTimes = keyTimes
        let end = CAKeyframeAnimation(keyPath: "strokeEnd")
        end.values = [0.28, 1, 1]
        end.keyTimes = keyTimes
        let primary = CAAnimationGroup()
        primary.animations = [start, end]
        primary.duration = 1.1
        primary.repeatCount = .infinity
        arc.add(primary, forKey: "checkingRotation")

        let wrappedEnd = CAKeyframeAnimation(keyPath: "strokeEnd")
        wrappedEnd.values = [0, 0, 0.28]
        wrappedEnd.keyTimes = keyTimes
        wrappedEnd.duration = 1.1
        wrappedEnd.repeatCount = .infinity
        wrappedArc.add(wrappedEnd, forKey: "checkingRotation")
    }
}

struct HoverSuggestionsView: View {
    @Bindable var model: HoverSuggestionsModel
    var onApplyTone: (TonePreset, String) -> Void
    var onPick: (TonePreset, String) -> Void
    var onApplyFix: (GrammarIssue) -> Void
    var onApplySpelling: (SpellingChoice, String) -> Void
    var onOpenEditor: () -> Void
    var onHoverChanged: (Bool) -> Void
    /// The list's height changed (fixes arrived or cleared): the owner resizes the panel.
    var onHeightChanged: () -> Void = {}

    /// Panel padding, header row and the gap above the list.
    static let fixesChrome: CGFloat = 54

    /// One height for the view and its panel.
    static func panelHeight(for model: HoverSuggestionsModel) -> CGFloat {
        if model.displayMode == .tones {
            return 320
        }
        if model.issues.isEmpty && model.spelling == nil {
            return 92
        }
        // Measured once laid out (short fixes leave no dead band, long ones aren't cut);
        // until then an estimate. Over 320 pt the list scrolls.
        if let measured = model.fixesContentHeight, measured > 0 {
            return min(320, (Self.fixesChrome + measured).rounded(.up))
        }
        return min(320, CGFloat(54 + model.issues.count * 84 + (model.spelling?.choices.count ?? 0) * 42))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.displayMode == .tones {
                tonesBody
            } else {
                correctionsBody
            }
        }
        .padding(UI.rowSpacing)
        .frame(width: 360, height: Self.panelHeight(for: model))
        .onChange(of: Self.panelHeight(for: model)) { onHeightChanged() }
        .objectPanelSurface()            // v2: the same glass as the rephrase card
        .preferredColorScheme(MainWindowModel.shared.appearance.colorScheme)
        .onHover { hovering in
            onHoverChanged(hovering)
        }
    }

    @ViewBuilder
    private var tonesBody: some View {
        HStack(spacing: 6) {
            LokiMark(color: UI.lokiGreen, showRing: true)
                .frame(width: 14, height: 14)
            Text(model.spelling == nil ? "Click a tone to replace in place"
                 : model.spelling?.choices.contains { $0.ruleKind != nil } == true ? "Choose a fix or tone" : "Choose a spelling or tone")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(UI.textPrimary)
            Spacer()
            Button {
                onOpenEditor()
            } label: {
                HStack(spacing: 3) {
                    Text("Rephrase card")
                    Image(systemName: "arrow.up.right")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(UI.textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(UI.insetFill, in: Capsule())
            }
            .buttonStyle(ScalePressButtonStyle())
            .actionTooltip("Open the rephrase card")
        }

        if !model.sourceText.isEmpty {
            Text(model.sourceText)
                .font(.system(size: 11))
                .foregroundColor(UI.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .insetWell(cornerRadius: UI.keycapRadius)      // sunk: the text as it is
        }

        let defaultTone = SuggestionsViewModel.preferredInitialTone()    // the row Return applies
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {     // room for each slip's ledge
                spellingChoices
                ForEach(TonePreset.allCases) { tone in
                    suggestionRow(tone, isDefault: tone == defaultTone)
                }
            }
            .padding(.bottom, 12)      // the fade's height, so the last row scrolls clear of it
        }
        // Rows dissolve at the panel's edge instead of being cut by it (as in PopupListViewport).
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 12)
            }
        }
    }

    @ViewBuilder
    private var correctionsBody: some View {
        HStack(spacing: 6) {
            LokiMark(color: UI.lokiGreen, showRing: true)
                .frame(width: 14, height: 14)
            Text(model.issues.isEmpty ? "Suggestions" : "Suggestions · click to fix in place")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(UI.textPrimary)
            Spacer()
            if model.isChecking && !model.issues.isEmpty {
                ProgressView()
                    .controlSize(.mini)
            }
            Button {
                onOpenEditor()
            } label: {
                HStack(spacing: 3) {
                    Text("Rephrase card")
                    Image(systemName: "arrow.up.right")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(UI.textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(UI.insetFill, in: Capsule())
            }
            .buttonStyle(ScalePressButtonStyle())
            .actionTooltip("Open the rephrase card")
        }

        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                spellingChoices
                if model.issues.isEmpty && model.spelling == nil {
                    if model.isChecking {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Checking your writing…")
                                .font(.system(size: 12))
                                .foregroundColor(UI.textSecondary)
                        }
                        .padding(10)
                    } else if model.badgeCount == 0 {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(UI.lokiGreen)
                            Text("No fixes needed here.")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(UI.textPrimary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .insetWell(cornerRadius: UI.controlRadius)
                    } else {
                        Text("Nothing checked here yet. Open the rephrase card to rewrite it.")
                            .font(.system(size: 12))
                            .foregroundColor(UI.textSecondary)
                            .padding(10)
                    }
                } else {
                    ForEach(model.issues) { issue in
                        correctionRow(issue)
                    }
                }
            }
            .padding(.bottom, 3)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                // The list's own height inside the scroll view: independent of the panel's, so no loop.
                if (!model.issues.isEmpty || model.spelling != nil), model.fixesContentHeight != height { model.fixesContentHeight = height }
            }
        }
    }

    @ViewBuilder
    private var spellingChoices: some View {
        if let spelling = model.spelling {
            SpellingChoicesView(choices: spelling.choices, expanded: $model.expandedSpelling, apply: onApplySpelling)
        }
    }

    @ViewBuilder
    private func correctionRow(_ issue: GrammarIssue) -> some View {
        let isDefault = issue.id == model.issues.first?.id      // Return applies the first fix only
        Button {
            onApplyFix(issue)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                // The action sits on the line it changes, not on a line of its own.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(WordDiff.originalDiffAttributed(original: issue.original, corrected: issue.corrected, fontSize: 11.5))
                        .lineSpacing(2)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        Text("Apply")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(UI.textSecondary)
                        if isDefault { Keycap("↩") }
                    }
                    .fixedSize()
                }
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(UI.writingAccent)
                        .padding(.top, 2)
                    Text(WordDiff.correctedDiffAttributed(original: issue.original, corrected: issue.corrected, fontSize: 12.5))
                        .lineSpacing(2)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(10)
            .objectSlip(isUp: true)         // a found fix is ready to apply
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(ScalePressButtonStyle())
        .actionTooltip(isDefault ? "Apply this fix (↩)" : "Apply this fix")
    }

    @ViewBuilder
    private func suggestionRow(_ tone: TonePreset, isDefault: Bool) -> some View {
        let state = model.states[tone] ?? .idle

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(tone.displayTitle)          // text only, like the card's tone track; "Correct", as everywhere else
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(UI.textSecondary)
                Spacer()
                if state == .loading {
                    ProgressView()
                        .controlSize(.mini)
                } else if case .loaded(let text) = state {
                    if isDefault {
                        Keycap("↩")
                            .accessibilityLabel("Return applies this version")
                    }
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        model.copiedTone = tone
                        Task { @MainActor in        // same 1.5 s as the card's "Copied"
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            if model.copiedTone == tone { model.copiedTone = nil }
                        }
                    } label: {
                        Image(systemName: model.copiedTone == tone ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                            .foregroundColor(model.copiedTone == tone ? UI.writingAccent : UI.textTertiary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .actionTooltip("Copy suggestion")
                    .accessibilityLabel("Copy \(tone.displayTitle) suggestion")

                    Button {
                        onPick(tone, text)
                    } label: {
                        Text("Edit")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(UI.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(UI.insetFill, in: RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .actionTooltip("Open in rephrase card")
                    .accessibilityLabel("Edit \(tone.displayTitle) suggestion in the rephrase card")
                }
            }

            // Only a loaded suggestion is a button; status lines are plain text,
            // so they aren't dimmed as a disabled control (was ≈ 1.6:1).
            switch state {
            case .loaded(let text):
                Button {
                    onApplyTone(tone, text)
                } label: {
                    Text(text)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(UI.textPrimary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ScalePressButtonStyle())
                .actionTooltip(isDefault ? "Replace with this version (↩)" : "Replace with this version")
                .accessibilityLabel("\(tone.displayTitle): \(text)")
            case .unchanged:
                Text("No changes suggested.")
                    .font(.system(size: 11.5))
                    .foregroundColor(UI.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .failed, .rejected:
                Text(state == .rejected ? "Suggestion changed details from your original." : "Couldn't rewrite. Reopen to try again.")
                    .font(.system(size: 11.5))
                    .foregroundColor(UI.stateError)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .timedOut(let seconds):
                Text("Timed out after \(seconds) \(seconds == 1 ? "second" : "seconds").")
                    .font(.system(size: 11.5))
                    .foregroundColor(UI.stateError)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .idle, .loading:
                Text("Rewriting…")
                    .font(.system(size: 11.5))
                    .foregroundColor(UI.textTertiary)          // ≥ 4.5:1 on the sunk slip
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(9)
        .objectSlip(isUp: {                 // sits up once it can be applied
            if case .loaded = state { return true }
            return false
        }())
    }
}
