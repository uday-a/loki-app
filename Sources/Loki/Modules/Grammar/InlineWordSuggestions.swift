import AppKit
import SwiftUI

struct InlineWordView: View {
    let choice: SpellingChoice
    let apply: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: choice.explanation == nil ? "textformat.abc" : "text.bubble")
                    .foregroundStyle(UI.writingAccent)
                Text(choice.category).fontWeight(.semibold)
                Spacer()
                Text(choice.word).strikethrough().foregroundStyle(UI.textSecondary).lineLimit(1)
            }
            let columns = [GridItem(.adaptive(minimum: 72), spacing: 5)]
            let grid = LazyVGrid(columns: columns, alignment: .leading, spacing: 5) {
                ForEach(choice.alternatives, id: \.self) { word in
                    Button { apply(word) } label: {
                        Text(verbatim: word).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6).padding(.vertical, UI.spaceXS)
                            .frame(maxWidth: .infinity)
                            .background(UI.writingAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Replace \(choice.word) with \(word)")
                    .actionTooltip("Use \(word)")
                }
            }
            ViewThatFits(in: .vertical) {
                grid.fixedSize(horizontal: false, vertical: true)
                ScrollView { grid }
            }.frame(maxHeight: 100)
            Text(choice.explanation ?? "“\(choice.word)” isn’t in the spelling dictionary.")
                .foregroundStyle(UI.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(UI.secondaryFont).foregroundStyle(UI.textPrimary)
        .padding(UI.spaceMD).frame(width: 280, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .objectPanelSurface()
    }
}

@MainActor
private final class UnderlinesView: NSView {
    var lines: [CGRect] = [] { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemBlue.setFill()
        for line in lines { NSBezierPath(roundedRect: line, xRadius: 1, yRadius: 1).fill() }
    }
}

/// Typing or scrolling can bring a new underline under a stationary pointer.
struct InlineHoverIntent {
    var suppressed: NSRange?

    mutating func pointerMoved(over range: NSRange?, alreadyOpen: Bool) -> Bool {
        if range != suppressed { suppressed = nil }
        return range != nil && suppressed == nil && !alreadyOpen
    }
}

/// Draw over the focused editor without modifying its text attributes. Only a
/// deliberate button click captures rich content and writes to the host.
@MainActor
final class InlineWordSuggestions {
    private struct Mark: Equatable { let choice: SpellingChoice; let rect: CGRect }
    private(set) var isApplying = false
    private var field: FocusedFieldInfo?
    private var candidates: [SpellingChoice] = []
    private var marks: [Mark] = []
    private var scopeOffset = 0
    private var source = ""
    private var check: Task<Void, Never>?
    private var nextBoundsCheck = Date.distantPast
    private var underlines: NSPanel?
    private var bubble: NSPanel?
    private var openMark: Mark?
    private var pendingMark: Mark?
    private var hoverTask: Task<Void, Never>?
    private var hoverIntent = InlineHoverIntent()
    private var lastInside = Date.distantPast
    private lazy var escape = KeyConsumerTap { [weak self] key, _, _, _ in
        guard key == 53, let self, let mark = self.openMark else { return false }
        self.hoverIntent.suppressed = mark.choice.range
        self.closeBubble()
        return true
    }

    func reset() {
        waitForHover(nil)
        check?.cancel()
        check = nil
        field = nil
        source = ""
        candidates = []
        marks = []
        hoverIntent.suppressed = nil
        closeBubble()
        underlines?.orderOut(nil)
    }

    func update(_ current: FocusedFieldInfo, editor: WritingEditor) {
        let caret = max(0, current.caretRange.location - current.textOffset)
        let (text, offset) = HoverSuggestionsModel.checkScope(in: current.fullText, around: caret)
        if field?.element != current.element || field?.fullText != current.fullText || source != text || scopeOffset != current.textOffset + offset {
            reset()
            field = current
            source = text
            scopeOffset = current.textOffset + offset
            let allowed = editor == .slack ? SlackTextParser.proseRanges(in: text) : GenericTextParser.proseRanges(in: text)
            let vocabulary = PersonalizationProfile.current?.recognitionVocabulary() ?? []
            candidates = SpellingSuggestions.choices(in: text, editable: allowed, vocabulary: vocabulary)
            if candidates.isEmpty {
                let (sentence, span) = AccessibilityService.sentenceRange(in: text, at: max(0, caret - offset))
                let range = NSRange(location: span.location, length: span.length)
                if sentence.utf16.count <= 420, sentence.split(whereSeparator: \.isWhitespace).count >= 4,
                   allowed.contains(where: { NSIntersectionRange($0, range) == range }) {
                    check = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled,
                              let choice = try? await MLXClient.shared.wordChoice(in: sentence), !Task.isCancelled,
                              !vocabulary.contains(where: { $0.caseInsensitiveCompare(choice.word) == .orderedSame }),
                              let self else { return }
                        let local = NSRange(location: range.location + choice.range.location, length: choice.range.length)
                        self.candidates.append(SpellingChoice(word: choice.word, range: local, alternatives: choice.alternatives, explanation: choice.explanation))
                        self.nextBoundsCheck = .distantPast
                    }
                }
            }
            nextBoundsCheck = .distantPast
        }
        if field?.elementRect != current.elementRect { nextBoundsCheck = .distantPast }
        field = current
        if Date() >= nextBoundsCheck, !candidates.isEmpty {
            nextBoundsCheck = Date().addingTimeInterval(0.7)
            let visible = candidates.sorted { abs($0.range.location + offset - caret) < abs($1.range.location + offset - caret) }
            let found: [Mark] = visible.prefix(12).compactMap { choice in
                let range = CFRange(location: scopeOffset + choice.range.location, length: choice.range.length)
                guard let rect = AccessibilityService.shared.wordBounds(in: current.element, range: range, word: choice.word),
                      rect.width >= 2, rect.height >= 5, rect.height <= 75,
                      current.elementRect.insetBy(dx: -2, dy: -2).contains(rect),
                      rect.width < current.elementRect.width - 1 else { return nil }
                return Mark(choice: choice, rect: rect)
            }
            if found != marks {
                marks = found
                waitForHover(nil)
                if let openMark, !found.contains(openMark) { closeBubble() }
                // A word can appear under a parked pointer as the user types or scrolls.
                hoverIntent.suppressed = mark(at: NSEvent.mouseLocation)?.choice.range
                drawUnderlines()
            }
        }
        dismissIfPointerLeft(at: NSEvent.mouseLocation)
    }

    private func panel() -> NSPanel {
        let panel = KeyablePanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }

    private func drawUnderlines() {
        guard !marks.isEmpty else { underlines?.orderOut(nil); return }
        let lines = marks.map { CGRect(x: $0.rect.minX, y: $0.rect.minY, width: $0.rect.width, height: 2) }
        let frame = lines.reduce(CGRect.null) { $0.union($1) }.integral
        let overlay = underlines ?? panel()
        overlay.ignoresMouseEvents = true
        overlay.hasShadow = false
        let view = overlay.contentView as? UnderlinesView ?? UnderlinesView()
        if overlay.contentView !== view { overlay.contentView = view }
        overlay.setFrame(frame, display: false)
        view.lines = lines.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        overlay.orderFrontRegardless()
        underlines = overlay
    }

    private func mark(at point: CGPoint) -> Mark? {
        marks.first { $0.rect.contains(point) }
    }

    func pointerMoved(to point: CGPoint) {
        let hovered = bubble?.frame.contains(point) == true ? nil : mark(at: point)
        let startHover = hoverIntent.pointerMoved(over: hovered?.choice.range, alreadyOpen: hovered == openMark)
        waitForHover(startHover ? hovered : nil)
        dismissIfPointerLeft(at: point)
    }

    private func waitForHover(_ mark: Mark?) {
        guard mark != pendingMark else { return }
        hoverTask?.cancel()
        pendingMark = mark
        guard let mark else { return }
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.pendingMark = nil
            guard self.mark(at: NSEvent.mouseLocation) == mark,
                  let field = self.field, self.unchangedValue(in: field) != nil else { return }
            self.show(mark)
        }
    }

    func cancelHover() {
        waitForHover(nil)
        hoverIntent.suppressed = mark(at: NSEvent.mouseLocation)?.choice.range
        closeBubble()
    }

    private func dismissIfPointerLeft(at point: CGPoint) {
        guard let openMark, let bubble else { return }
        if openMark.rect.contains(point) || bubble.frame.contains(point) {
            lastInside = Date()
        } else if Date().timeIntervalSince(lastInside) > 0.35 {
            closeBubble()
        }
    }

    func outsideClick() {
        if bubble?.frame.contains(NSEvent.mouseLocation) != true { cancelHover() }
    }

    static func origin(for word: CGRect, size: CGSize, screen: CGRect) -> CGPoint {
        let y = word.minY - size.height - 3
        return SelectionAffordanceController.clampedOrigin(
            CGPoint(x: word.minX, y: y >= screen.minY ? y : word.maxY + 3),
            iconSize: size, visibleFrame: screen)
    }

    private func show(_ mark: Mark) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(mark.rect) }) else { return }
        closeBubble()
        let window = panel()
        window.acceptsMouseMovedEvents = true
        let view = FirstMouseHostingView(rootView: InlineWordView(choice: mark.choice) { [weak self] value in
            guard let self, self.openMark == mark, !self.isApplying else { return }
            self.isApplying = true
            defer { self.isApplying = false }
            self.closeBubble()
            let applied = self.apply(mark.choice, replacement: value)
            self.reset()
            if !applied { FeedbackPill.shared.show("Reopen the word to check this draft", symbol: "textformat", tint: UI.writingAccent) }
        })
        window.contentView = view
        window.hasShadow = true
        let size = view.measuredSize()
        window.setFrame(CGRect(origin: Self.origin(for: mark.rect, size: size, screen: screen.visibleFrame), size: size), display: true)
        bubble = window
        openMark = mark
        lastInside = Date()
        window.orderFrontRegardless()
        escape.start()
    }

    private func closeBubble() {
        guard bubble != nil else { return }
        bubble?.orderOut(nil)
        bubble = nil
        openMark = nil
        escape.stopWhenReleased()
    }

    private func unchangedValue(in field: FocusedFieldInfo) -> String? {
        guard let value = AccessibilityService.shared.stringValue(of: field.element) else { return nil }
        let text = value as NSString
        guard field.textOffset <= text.length,
              text.substring(from: field.textOffset) == field.fullText else { return nil }
        return value
    }

    private func apply(_ choice: SpellingChoice, replacement: String) -> Bool {
        let service = AccessibilityService.shared
        guard let field, let app = NSWorkspace.shared.frontmostApplication,
              let focused = service.focusedEditableElement(in: app), CFEqual(field.element, focused),
              let value = unchangedValue(in: field) else { return false }
        let editor = WritingEditor(bundleIdentifier: app.bundleIdentifier)
        let start = scopeOffset + choice.range.location
        if editor == .slack {
            return SpellingSuggestions.apply(choice, replacement: replacement, to: CaretInfo(
                element: focused, text: source, range: CFRange(location: scopeOffset, length: source.utf16.count),
                screenRect: field.elementRect, isSelection: false), fieldValue: value)
        }
        let text = editor == .generic ? choice.word : source
        let capture = CaretInfo(element: focused, text: text, range: CFRange(location: editor == .generic ? start : scopeOffset, length: text.utf16.count),
                                screenRect: field.elementRect, isSelection: false)
        let target = service.prepareWritingTarget(capture)
        let relative = start - target.range.location
        guard relative >= 0, relative + choice.range.length <= target.range.length, service.isPlainWritingTarget(target) else { return false }
        let pick = SpellingChoice(word: choice.word, range: NSRange(location: relative, length: choice.range.length), alternatives: choice.alternatives, explanation: choice.explanation)
        return SpellingSuggestions.apply(pick, replacement: replacement, to: target, fieldValue: value)
    }
}
