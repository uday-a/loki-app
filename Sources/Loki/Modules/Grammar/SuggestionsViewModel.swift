import AppKit
import Foundation
import os
import SwiftUI

enum WritingOutputRejected: LocalizedError {
    case empty, instructions, meaning, numbers, protectedText, lineBreaks, formatting, richText

    var errorDescription: String? {
        switch self {
        case .richText: "Loki rewrites plain text only. Select a plain-text passage."
        case .empty: "The model returned an empty suggestion. Try again."
        case .instructions: "Loki couldn’t verify a restriction or instruction in the rewrite. Try again."
        case .meaning: "The suggestion could change your meaning. Try another phrasing."
        case .numbers: "A number in the rewrite didn’t match the original. Try again."
        case .protectedText: "A link, mention, or code identifier changed in the rewrite. Try again."
        case .lineBreaks: "The correction changed the original line breaks. Try again."
        case .formatting: "Loki couldn’t match the correction to the original formatting. Select a shorter passage to correct."
        }
    }
}

@Observable
@MainActor
public final class SuggestionsViewModel {
    public var originalText: String = ""
    /// Height of the suggestion box, chosen from the text when the card opens
    /// (the panel is measured once, so it never jumps while the answer streams).
    var suggestionBoxHeight: CGFloat = SuggestionsViewModel.suggestionBoxHeight(for: "")
    public var generatedText: String = ""
    public var currentTone: TonePreset = .fixAndPolish
    public var isLoading: Bool = false
    public var errorMessage: String? = nil
    public var isServerOnline: Bool = true
    public var hasCaretTarget: Bool = false
    public var copiedFeedback: Bool = false
    /// The Original text the current suggestion was generated from.
    public private(set) var generatedFrom: String = ""
    private var noChangeSource: String?

    var noChangesSuggested: Bool {
        !isLoading && generatedText.isEmpty && noChangeSource == originalText
    }

    /// The Original was edited after the suggestion was made: applying it
    /// would ignore the edit, so Apply waits for Return to regenerate.
    public var isSuggestionStale: Bool {
        !generatedText.isEmpty && !isLoading && originalText != generatedFrom
    }

    /// Only a complete, successful answer may replace the user's entire target.
    public var canApply: Bool {
        guard !isLoading, errorMessage == nil, !generatedText.isEmpty, !isSuggestionStale else { return false }
        if hasCaretTarget, let caret = currentCaretInfo {
            return Self.hasWritingChange(original: caret.text, corrected: generatedText)
        }
        return true
    }

    /// Temporary per-open session history of generated versions per tone.
    /// Cleared whenever the popup is dismissed or opened on a new target.
    public private(set) var versionsByTone: [TonePreset: [String]] = [:]
    public private(set) var currentVersionIndexByTone: [TonePreset: Int] = [:]

    public var currentToneVersions: [String] {
        versionsByTone[currentTone] ?? []
    }

    public var currentVersionIndex: Int {
        let count = currentToneVersions.count
        guard count > 0 else { return 0 }
        let idx = currentVersionIndexByTone[currentTone] ?? (count - 1)
        return max(0, min(idx, count - 1))
    }

    public var canGoPreviousVersion: Bool {
        !isLoading && currentToneVersions.count > 1 && currentVersionIndex > 0
    }

    public var canGoNextVersion: Bool {
        !isLoading && currentToneVersions.count > 1 && currentVersionIndex < currentToneVersions.count - 1
    }

    public static let rememberLastToneKey = "rememberLastTone"
    public static let defaultToneKey = "defaultTone"
    public static let lastUsedToneKey = "lastUsedTone"

    /// Whether opening the card reuses the last tone the user picked (default: true).
    public static var rememberLastTone: Bool {
        get {
            let defaults = UserDefaults.standard
            if defaults.object(forKey: rememberLastToneKey) == nil {
                return true
            }
            return defaults.bool(forKey: rememberLastToneKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: rememberLastToneKey)
        }
    }

    /// Fallback / fixed default tone when "Remember last used tone" is off.
    public static var defaultTone: TonePreset {
        get {
            if let raw = UserDefaults.standard.string(forKey: defaultToneKey),
               let tone = TonePreset(rawValue: raw) {
                return tone
            }
            return .fixAndPolish
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultToneKey)
        }
    }

    /// Last tone selected by the user in the card.
    public static var lastUsedTone: TonePreset? {
        get {
            guard let raw = UserDefaults.standard.string(forKey: lastUsedToneKey) else { return nil }
            return TonePreset(rawValue: raw)
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.rawValue, forKey: lastUsedToneKey)
            } else {
                UserDefaults.standard.removeObject(forKey: lastUsedToneKey)
            }
        }
    }

    /// Resolves which tone the popup should start with on open.
    public static func preferredInitialTone() -> TonePreset {
        if rememberLastTone, let last = lastUsedTone {
            return last
        }
        return defaultTone
    }

    private var activeTask: Task<Void, Never>? = nil
    private var streamGeneration: Int = 0
    private var usesCustomStream = false
    private var capturedWritingTargetIsSupported = true
    /// Where rewrites come from, and whether an engine answers. Tests swap in
    /// a scripted stream; the app always uses the defaults.
    @ObservationIgnored var rewriteStream: @MainActor (String, TonePreset, [String]) -> AsyncThrowingStream<String, Error> = {
        MLXClient.shared.streamRephrase(text: $0, tone: $1, avoidPrevious: $2,
                                       language: LanguagePreferences.shared.writingCode, personalization: .writing)
    } {
        didSet { usesCustomStream = true }
    }
    @ObservationIgnored var isEngineReachable: @MainActor () async -> Bool = {
        // Apple first: with it, a waking model never holds up the card (it answers meanwhile).
        if ModelManager.isAppleIntelligenceAvailable { return true }
        return await MLXClient.shared.waitUntilReady()
    }
    internal var currentCaretInfo: CaretInfo? = nil
    private(set) var spelling: SpellingSuggestions?
    @ObservationIgnored private var rulesTask: Task<Void, Never>?
    private var currentTargetApplication: NSRunningApplication?

    public var onDismiss: (() -> Void)? = nil

    public init() {}

    /// 3 lines for a sentence, growing with the text to 12 lines, then it scrolls.
    /// About 60 characters fit a line of the 492 pt card at 13.5 pt.
    nonisolated static func suggestionBoxHeight(for text: String) -> CGFloat {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, Int((Double($1.count) / 60).rounded(.up))) }
        return CGFloat(min(12, max(3, lines))) * 19 + 20
    }

    public func presentForCaret(_ target: CaretInfo) {
        let caret = AccessibilityService.shared.prepareWritingTarget(target)
        captureCurrentTargetApp()
        self.currentCaretInfo = caret
        self.versionsByTone = [:]
        self.currentVersionIndexByTone = [:]
        self.copiedFeedback = false
        let trimmed = caret.text.trimmingCharacters(in: .whitespacesAndNewlines)
        capturedWritingTargetIsSupported = AccessibilityService.shared.isPlainWritingTarget(caret)
        spelling = capturedWritingTargetIsSupported ? SpellingSuggestions(for: caret) : nil
        checkRules(caret)

        if !trimmed.isEmpty {
            let initialTone = Self.preferredInitialTone()
            self.hasCaretTarget = true
            self.originalText = caret.text
            self.suggestionBoxHeight = Self.suggestionBoxHeight(for: caret.text)
            self.generatedText = ""
            self.errorMessage = nil
            self.currentTone = initialTone
            startStreaming(tone: initialTone)
        } else {
            presentEmptyWithCaret(caret)
        }
    }

    /// Opens pre-filled from the hover list: original text plus an already
    /// generated suggestion for the chosen tone, ready to apply or convert.
    public func presentWithSuggestion(_ caret: CaretInfo, tone: TonePreset, suggestion: String) {
        let app = AccessibilityService.shared.resolveTargetApp()
        presentWithSuggestion(caret, tone: tone, suggestion: suggestion,
                             targetApp: app)
    }

    func presentWithSuggestion(_ caret: CaretInfo, tone: TonePreset, suggestion: String,
                               targetApp: NSRunningApplication?) {
        currentTargetApplication = targetApp
        cancelStream()
        self.currentCaretInfo = caret
        self.hasCaretTarget = true
        self.originalText = caret.text
        self.suggestionBoxHeight = Self.suggestionBoxHeight(for: caret.text)
        self.currentTone = tone
        Self.lastUsedTone = tone
        let cleaned = Self.checkedSuggestion(suggestion, for: caret, tone: tone) ?? ""
        capturedWritingTargetIsSupported = !caret.unsupportedWritingContent && (caret.writingDraft != nil || ProofreadingFormat.isPlainWritingText(caret.text))
        spelling = capturedWritingTargetIsSupported ? SpellingSuggestions(for: caret) : nil
        checkRules(caret)
        self.generatedFrom = caret.text
        self.generatedText = cleaned
        self.versionsByTone = cleaned.isEmpty ? [:] : [tone: [cleaned]]
        self.currentVersionIndexByTone = cleaned.isEmpty ? [:] : [tone: 0]
        self.copiedFeedback = false
        self.errorMessage = capturedWritingTargetIsSupported ? nil : WritingOutputRejected.richText.localizedDescription
        self.isLoading = false
    }

    public func presentEmptyWithCaret(_ caret: CaretInfo) {
        spelling = nil
        suggestionBoxHeight = Self.suggestionBoxHeight(for: "")
        captureCurrentTargetApp()
        cancelStream()
        capturedWritingTargetIsSupported = true
        self.currentCaretInfo = caret
        self.hasCaretTarget = false
        self.originalText = ""
        self.generatedText = ""
        self.versionsByTone = [:]
        self.currentVersionIndexByTone = [:]
        self.copiedFeedback = false
        self.errorMessage = nil
        self.currentTone = Self.preferredInitialTone()
    }

    public func presentEmpty() {
        spelling = nil
        suggestionBoxHeight = Self.suggestionBoxHeight(for: "")
        captureCurrentTargetApp()
        cancelStream()
        capturedWritingTargetIsSupported = true
        self.currentCaretInfo = nil
        self.hasCaretTarget = false
        self.originalText = ""
        self.generatedText = ""
        self.versionsByTone = [:]
        self.currentVersionIndexByTone = [:]
        self.copiedFeedback = false
        self.errorMessage = nil
        self.currentTone = Self.preferredInitialTone()
    }

    public func submitCustomText() {
        let trimmed = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        versionsByTone = [:]
        currentVersionIndexByTone = [:]
        startStreaming(tone: currentTone)
    }

    public func selectTone(_ tone: TonePreset) {
        self.currentTone = tone
        Self.lastUsedTone = tone
        self.copiedFeedback = false
        let hasText = !originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasText, let existing = versionsByTone[tone], !existing.isEmpty {
            cancelStream()          // another tone may still be streaming into the card
            let idx = max(0, min(currentVersionIndexByTone[tone] ?? (existing.count - 1), existing.count - 1))
            self.generatedText = existing[idx]
            self.errorMessage = nil
            return
        }
        if hasText {
            startStreaming(tone: tone)
        }
    }

    /// Generates a new version for the current tone, passing all previously
    /// generated versions in this popup session so the model produces a
    /// distinct alternative.
    public func regenerate() {
        self.copiedFeedback = false
        guard !originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var previous = versionsByTone[currentTone] ?? []
        let currentTrimmed = generatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentTrimmed.isEmpty && !previous.contains(currentTrimmed) {
            previous.append(currentTrimmed)
            versionsByTone[currentTone] = previous
        }
        startStreaming(tone: currentTone, avoidPrevious: previous)
    }

    public func showPreviousVersion() {
        guard canGoPreviousVersion else { return }
        let newIdx = currentVersionIndex - 1
        currentVersionIndexByTone[currentTone] = newIdx
        generatedText = currentToneVersions[newIdx]
        errorMessage = nil
        copiedFeedback = false
    }

    public func showNextVersion() {
        guard canGoNextVersion else { return }
        let newIdx = currentVersionIndex + 1
        currentVersionIndexByTone[currentTone] = newIdx
        generatedText = currentToneVersions[newIdx]
        errorMessage = nil
        copiedFeedback = false
    }

    public func copyGeneratedText() {
        guard !generatedText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(generatedText, forType: .string)
        copiedFeedback = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self?.copiedFeedback = false
        }
    }

    public func cycleNextTone() {
        let all = TonePreset.allCases
        if let idx = all.firstIndex(of: currentTone) {
            let nextIdx = (idx + 1) % all.count
            selectTone(all[nextIdx])
        }
    }

    /// ⌘↩ pressed while the rewrite is still being written: apply it the moment
    /// it is complete and passes its checks (ISSUE-019: the key used to be dropped).
    /// A new rewrite, a failure, or closing the card forgets the request.
    public private(set) var appliesWhenReady = false

    public func requestApply() {
        if canApply { applyReplacement() } else if isLoading, !isSuggestionStale { appliesWhenReady = true }
    }

    public func applyReplacement() {
        guard canApply else { return }

        let textToInsert = generatedText
        let caret = currentCaretInfo
        let originalForHistory = caret?.text ?? originalText
        let toneForHistory = currentTone
        let targetApp = currentTargetApplication
        let appNameForHistory = targetApp?.localizedName

        dismiss()

        Task { @MainActor in
            let replaced: Bool
            if let caret = caret, caret.element != nil {
                replaced = AccessibilityService.shared.replaceText(
                    in: caret.element,
                    targetRange: caret.range,
                    replacementText: textToInsert,
                    isSelection: caret.isSelection,
                    expectedText: caret.text, writingDraft: caret.writingDraft
                )
            } else {
                guard let targetApp, WritingEditor(bundleIdentifier: targetApp.bundleIdentifier) == .generic else {
                    FeedbackPill.shared.show("Paste not sent", symbol: "exclamationmark", tint: UI.writingAccent)
                    return
                }
                AccessibilityService.shared.pasteViaClipboard(text: textToInsert, targetApp: targetApp) { outcome in
                    guard outcome == .posted else {
                        FeedbackPill.shared.show("Paste not sent", symbol: "exclamationmark", tint: UI.writingAccent)
                        return
                    }
                    HistoryStore.shared.add(
                        originalText: originalForHistory,
                        convertedText: textToInsert,
                        tone: toneForHistory,
                        appName: appNameForHistory
                    )
                }
                return
            }
            if replaced {
                HistoryStore.shared.add(
                    originalText: originalForHistory,
                    convertedText: textToInsert,
                    tone: toneForHistory,
                    appName: appNameForHistory
                )
            } else {
                FeedbackPill.shared.show(WritingEditor(bundleIdentifier: targetApp?.bundleIdentifier).refusedEditNotice, symbol: "exclamationmark", tint: UI.writingAccent)
            }
        }
    }

    func applySpelling(_ word: SpellingChoice, replacement: String) {
        guard let spelling, originalText == spelling.target.text else { return }
        let applied = spelling.apply(word, replacement: replacement)
        dismiss()
        if !applied { FeedbackPill.shared.show("Reopen spelling to check the current draft", symbol: "textformat", tint: UI.writingAccent) }
    }

    /// Grammar fixes arrive a moment after the card opens and join
    /// the spelling list, if the card still shows the same text.
    private func checkRules(_ caret: CaretInfo) {
        rulesTask?.cancel()
        guard capturedWritingTargetIsSupported, !caret.text.isEmpty else { return }
        rulesTask = Task { [weak self] in
            let rules = await GrammarRules.shared.choices(in: caret.text)
            guard !Task.isCancelled, !rules.isEmpty, let self,
                  self.currentCaretInfo?.text == caret.text, self.originalText == caret.text else { return }
            self.spelling = SpellingSuggestions(for: caret, rules: rules) ?? self.spelling
        }
    }

    public func dismiss() {
        rulesTask?.cancel()
        spelling = nil
        cancelStream()
        currentCaretInfo = nil
        currentTargetApplication = nil
        generatedText = ""
        versionsByTone = [:]
        currentVersionIndexByTone = [:]
        copiedFeedback = false
        onDismiss?()
    }

    private func captureCurrentTargetApp() {
        let app = AccessibilityService.shared.resolveTargetApp()
        currentTargetApplication = app
    }

    /// Stops the in-flight rewrite and drops its remaining tokens. Every path
    /// that replaces the card's content without starting a new rewrite calls
    /// this; otherwise the old stream keeps writing into the new content.
    func cancelStream() {
        streamGeneration += 1
        activeTask?.cancel()
        activeTask = nil
        isLoading = false
        appliesWhenReady = false
        noChangeSource = nil
    }

    /// Trims streamed output for in-place application: drops a leading
    /// model preamble line ("Here is the rewritten text:") and added
    /// wrapping quotes. The preamble must end in `:` AND read like a
    /// preamble — a bare colon is not enough, or real content headers
    /// ("Agenda:\n- one") would be eaten on Apply.
    /// Drops `\_`-style Markdown escapes in prose only; inside inline code or a
    /// code block a backslash is real and stays.
    nonisolated static func unescapingMarkdownOutsideCode(_ text: String) -> String {
        guard let code = try? NSRegularExpression(pattern: #"```[\s\S]*?```|`[^`\n]+`"#) else { return text }
        let ns = text as NSString
        var out = "", cursor = 0
        func unescape(_ s: String) -> String {
            s.replacingOccurrences(of: #"\\([_*\[\]()#~`>!+\-.|{}])"#, with: "$1", options: .regularExpression)
        }
        for match in code.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += unescape(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            out += ns.substring(with: match.range)
            cursor = match.range.location + match.range.length
        }
        return out + unescape(ns.substring(from: cursor))
    }

    private static let numericFactPattern = try! NSRegularExpression(
        pattern: #"[$€£¥]?[−-]?\p{Nd}+(?:[.,:/–-]\p{Nd}+)*%?"#
    )

    private static let instructionContraction = try! NSRegularExpression(
        pattern: #"\b(do|does|did|could|would|should|must)n['’;]?t\b"#
    )
    /// Intensifiers and articles between the cue and the word are skipped: in
    /// "never ever send" the action is "send", not "ever", and "without phone
    /// number" matches "without a phone number". "just" and "really" are not
    /// skipped: "don't just email" is not "don't email".
    private static let negativeAction = try! NSRegularExpression(
        pattern: #"\b(could not|can not|did not|unable to|do not|does not|must not|should not|will not|never|without|avoid)\s+(?:(?:ever|even|under\s+any\s+circumstances|the|a|an|any|my|your|our|their|his|her|its)\s+)*(?:be\s+)?([a-z]+)\b"#
    )
    /// Shorthand a rewrite is expected to spell out; compared as the full word.
    private static let scopeShorthand = ["msg": "message", "msgs": "messages", "pls": "please", "plz": "please",
                                         "u": "you", "ur": "your", "info": "information", "thx": "thanks",
                                         "env": "environment", "envs": "environments", "org": "organization",
                                         "orgs": "organizations", "prod": "production", "repo": "repository",
                                         "config": "configuration", "db": "database"]
    /// Formal words a Professional rewrite swaps in, compared as the plain word.
    private static let scopeSynonyms = ["retain": "keep", "display": "show", "shown": "show", "requir": "need",
                                        "utiliz": "use", "obtain": "get", "provid": "give"]
    // Corrections the system dictionary misses or ranks too low.
    private static let scopeCorrections = ["josn": "json", "cvs": "csv", "yalm": "yaml",
                                           "xmll": "xml", "finl": "final"]
    private static let exclusiveScope = try! NSRegularExpression(
        pattern: #"(?<!not )\b(only|just|solely|exclusively)\b"#
    )
    // “Grant Casey exclusive access” restricts the recipient, not the
    // infinitive or object that follows “access”.
    private static let exclusiveRecipient = try! NSRegularExpression(pattern:
        #"\b(give|gives|gave|grant|grants|granted)[ \t]+([\p{L}’'-]+(?:[ \t]+[\p{L}’'-]+){0,4})[ \t]+exclusive[ \t]+access\b"#)
    private static let originalExclusiveScope = try! NSRegularExpression(pattern: #"(?<!not )(?<![\w-])only(?![\w-])"#)

    /// A plain negation word. Words that only mean something negative ("skip",
    /// "stop", "exclude", "instead") do not count: "Don't skip the tests" →
    /// "Skip the tests" must not pass because "skip" sounds negative.
    private static let anyNegation = try! NSRegularExpression(
        pattern: #"\b(?:not|no|never|none|nothing|nobody|neither|nor|without|unable|unrun|unverified|untested|unchecked)\b|n['’]t\b"#
    )
    /// For counting only: a rewrite may say "don't change anything" as "to prevent
    /// any changes" or "refrain from". These never count as the negation beside a
    /// kept verb ("Don't skip" → "Skip" stays rejected).
    private static let negativeMeaning = try! NSRegularExpression(
        pattern: #"\b(?:not|no|never|none|nothing|nobody|neither|nor|without|unable|unrun|unverified|untested|unchecked|avoid(?:s|ed|ing)?|prevent(?:s|ed|ing)?|refrain(?:s|ed|ing)?|lack(?:s|ed|ing)?|except)\b|n['’]t\b"#
    )

    /// `rewording`: a tone rewrite, expected to change words. A negated verb it
    /// reworded ("can't find" → "unable to locate") is left to the meaning check.
    /// It is still rejected when the rewrite keeps fewer negations than the
    /// original had negated actions, or keeps the verb without a negation right
    /// beside it ("don't fix" → "fix"; "make no changes" counts as negated).
    /// Exact verbs were required before, and 108 of 240 tone rewrites of real
    /// drafts were thrown away for it (ai_docs/quality-eval-2026-11-27.md).
    private static func preservesInstructions(_ source: String, in result: String, rewording: Bool = false) -> Bool {
        func normalize(_ text: String) -> String {
            let lower = text.lowercased()
            let text = exclusiveRecipient.stringByReplacingMatches(in: lower, range: NSRange(lower.startIndex..., in: lower),
                                                                  withTemplate: "$1 only $2 access")
            return instructionContraction.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1 not"
            ).replacingOccurrences(of: "won’t", with: "will not")
                .replacingOccurrences(of: "won't", with: "will not")
                .replacingOccurrences(of: #"\b(can['’]?t|cannot)\b"#, with: "can not", options: .regularExpression)
        }

        func actions(_ text: String) -> [(reporting: Bool, verb: String)] {
            let ns = text as NSString
            return negativeAction.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
                let cue = ns.substring(with: match.range(at: 1))
                return (["could not", "can not", "did not", "unable to"].contains(cue), ns.substring(with: match.range(at: 2)))
            }
        }

        func verbForms(_ verb: String) -> Set<String> {
            if verb.hasSuffix("ied"), verb.count > 4 { return [verb, String(verb.dropLast(3)) + "y"] }
            let suffixLength = verb.hasSuffix("ing") ? 3 : verb.hasSuffix("ed") ? 2 : 0
            guard suffixLength > 0, verb.count > suffixLength + 1 else { return [verb] }
            let stem = verb.dropLast(suffixLength)
            var forms: Set<String> = [verb, String(stem), String(stem) + "e"]
            if stem.last == stem.dropLast().last { forms.insert(String(stem.dropLast())) }
            return forms
        }

        func separatingLabels(_ text: String) -> String {
            text.replacingOccurrences(of: #"[ \t]+(?:[-–—]+)[ \t]+|[·•|…]"#, with: "\n", options: .regularExpression)
        }
        let original = separatingLabels(normalize(ProtectedText.mask(source).text))
        let rewritten = separatingLabels(normalize(ProtectedText.mask(result).text))
        let originalActions = actions(original)
        let clauses = original.components(separatedBy: CharacterSet(charactersIn: ".!?;,\n"))
        let restrictedClauses = clauses.compactMap { clause -> (String, Range<String.Index>)? in
            guard let marker = originalExclusiveScope.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
                  let range = Range(marker.range, in: clause) else { return nil }
            return (clause, range)
        }
        guard !originalActions.isEmpty || !restrictedClauses.isEmpty else { return true }
        // A rewrite may explicitly translate the draft. English lexical rules
        // cannot judge whether a translated instruction was preserved.
        if MLXClient.languageName(of: source) == "English",
           let language = MLXClient.languageName(of: result), language != "English" { return true }

        let rewrittenActions = actions(rewritten)
        func negations(in text: String) -> Int {
            anyNegation.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        }
        /// Uses of the verb not negated right beside it, within its own clause:
        /// a negation up to three words before ("do not send", "never ever send")
        /// with no weakener after it ("don't always deploy", "won't need to share"
        /// no longer forbid), or "no"/"nothing" straight after ("make no changes").
        func bareUses(of forms: Set<String>, in text: String) -> Int {
            // Words that cancel or soften the negation before the verb: "don't
            // forget to cancel", "don't hesitate to delete", "can't wait to announce",
            // "not necessary to attach", "nobody minds rescheduling".
            let weakeners: Set<String> = ["always", "necessarily", "usually", "often", "sometimes", "typically", "generally",
                                          "need", "needs", "have", "has", "required", "all", "every", "completely", "entirely",
                                          "forget", "hesitate", "wait", "fail", "mind", "minds", "reason", "necessary",
                                          "obligated", "strictly", "prohibited", "wrong", "problem", "ideal", "but",
                                          "stop", "stops", "prevent", "prevents", "afraid", "worry"]
            return text.components(separatedBy: CharacterSet(charactersIn: ",.;:!?\n—–()")).reduce(0) { count, clause in
                // Filler between a negation and its verb doesn't push the verb out of reach:
                // "do not under any circumstances share" is a negated "share".
                let filler: Set<String> = ["under", "any", "circumstances", "ever", "even", "the", "a", "an"]
                let words = clause.components(separatedBy: CharacterSet.letters.inverted.subtracting(["'", "’"]))
                    .filter { !$0.isEmpty && !filler.contains($0) }
                return count + words.indices.filter { i in
                    guard forms.contains(words[i]) else { return false }
                    // "make no changes" is negated; "submit no later than" is not.
                    if i + 1 < words.count, ["no", "nothing", "none"].contains(words[i + 1]),
                       !(i + 2 < words.count && ["later", "sooner", "more", "less", "longer", "matter"].contains(words[i + 2])) { return false }
                    let before = Array(words[max(0, i - 3)..<i])
                    guard let cue = before.lastIndex(where: { negations(in: $0) > 0 }) else { return true }
                    // Two negations cancel out: "no reason not to approve".
                    if before.filter({ negations(in: $0) > 0 }).count > 1 { return true }
                    return before.contains(where: weakeners.contains) || before[(cue + 1)...].contains(where: weakeners.contains)
                }.count
            }
        }
        let reportedAlternatives = ["run": "unrun", "verify": "unverified", "test": "untested", "check": "unchecked"]
        func negativeCount(_ text: String) -> Int {
            negativeMeaning.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        }
        guard originalActions.isEmpty || !rewording || negativeCount(rewritten) >= negativeCount(original) else { return false }
        guard originalActions.allSatisfy({ action in
            if action.reporting, let alternative = reportedAlternatives[action.verb],
               rewritten.range(of: "\\b\(alternative)\\b", options: .regularExpression) != nil { return true }
            // No spelling guesses here: the first guess for "rejct" is "react", and
            // "don't rejct" → "do not react" would pass.
            let forms = verbForms(action.verb).union(inflections(of: action.verb))
            if rewrittenActions.contains(where: {
                $0.reporting == action.reporting && !verbForms($0.verb).isDisjoint(with: forms)
            }) { return true }
            // Reworded: fine for a tone rewrite unless the verb is used bare more
            // often than in the original ("don't fix the code" → "Fix the code"),
            // or the new negated verb is its opposite ("don't lock" → "don't unlock").
            guard rewording else { return false }
            if rewrittenActions.contains(where: { Self.areOpposites(action.verb, $0.verb) }) { return false }
            return bareUses(of: forms, in: rewritten) <= bareUses(of: forms, in: original)
        }) else { return false }

        /// The words that say what a restriction allows. Helper words ("you can only
        /// do a draft here"), shorthand and plural endings don't change that, so a
        /// rewrite may reword them; "and"/"or" still count (an added "and heatmaps").
        func scopeWords(_ clause: some StringProtocol) -> Set<String> {
            let ignored: Set<String> = ["only", "just", "solely", "exclusively", "the", "a", "an", "please", "to", "for",
                                        "do", "does", "did", "can", "could", "will", "would", "may", "might", "be", "is", "are",
                                        "being", "been", "if", "when", "now", "also", "then",
                                        "am", "it", "this", "that", "here", "there", "so"]
            return Set(String(clause).components(separatedBy: CharacterSet.alphanumerics.inverted).compactMap { raw in
                let word = scopeShorthand[raw] ?? raw
                guard !word.isEmpty, !ignored.contains(word) else { return nil }
                return word
            })
        }
        /// Compare exact words for proofreading, apart from “retain” and “keep”,
        /// which express the same restriction. Tone rewrites also allow stems and synonyms.
        func canon(_ word: String) -> String {
            guard rewording || word == "retain" else { return word }
            let stem = scopeStem(word)
            return scopeSynonyms[stem] ?? stem
        }
        func canon(_ words: Set<String>) -> Set<String> { Set(words.map(canon)) }
        /// The restriction after "only" runs to the next conjunction: in "only
        /// needed to run once now and later when needed", "and later…" is a new
        /// thought. The full clause still feeds the widening check below.
        func leadingScopeWords(_ text: some StringProtocol) -> Set<String> {
            let stops: Set<String> = ["but", "so", "because", "since", "as", "while", "although"]
            let words = String(text).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            return scopeWords(words.prefix { !stops.contains($0) }.joined(separator: " "))
        }
        /// When "only" ends the clause ("for 60 minutes only") the restriction
        /// is the two words before it, not the whole clause.
        func lastScopeWords(_ text: some StringProtocol) -> Set<String> {
            let words = String(text).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !scopeWords($0).isEmpty }
            return scopeWords(words.suffix(2).joined(separator: " "))
        }
        guard !restrictedClauses.isEmpty else { return true }
        let rewrittenScopes = rewritten.components(separatedBy: CharacterSet(charactersIn: ".!?;,\n"))
            .compactMap { clause -> (before: Substring, after: Substring)? in
                guard let marker = exclusiveScope.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
                      let range = Range(marker.range, in: clause) else { return nil }
                return (clause[..<range.lowerBound], clause[range.upperBound...])
            }
        return restrictedClauses.allSatisfy { clause, marker in
            let suffix = clause[marker.upperBound...]
            let after = leadingScopeWords(suffix)
            let expected = after.isEmpty ? lastScopeWords(clause[..<marker.lowerBound]) : after
            let originalScope = scopeWords(suffix).union(expected)
            let modifier = suffix.split(whereSeparator: \.isWhitespace).first
            let prepositionalScope = ["for", "with", "to"].contains(modifier.map(String.init) ?? "")
            let candidates = rewrittenScopes.compactMap { scope -> Set<String>? in
                let before = scopeWords(scope.before)
                let after = scopeWords(scope.after)
                guard prepositionalScope else { return before.union(after) }
                // For “only for analytics,” a mention elsewhere in the
                // sentence cannot satisfy the restriction.
                if modifier != "for" {
                    if after.isEmpty {
                        guard let modifier, let marker = scope.before.range(of: " \(modifier) ", options: .backwards) else { return nil }
                        return scopeWords(scope.before[marker.lowerBound...])
                    }
                    guard scope.after.split(whereSeparator: \.isWhitespace).first == modifier else { return nil }
                }
                let limited = after.isEmpty || scope.before.hasSuffix(" the ") ? before : after
                guard limited.intersection(["and", "or"]).isSubset(of: expected) else { return nil }
                return limited
            }
            guard !candidates.isEmpty else { return false }
            // Words that widen or flip a restriction must not appear in the rewrite's
            // restricted part unless the original had them: "only read access" →
            // "just read and write access", "only the signed copies" → "just the
            // copies that have not been signed", "only shipped items" → "all items".
            let wideners: Set<String> = ["and", "or", "all", "any", "every", "everyone", "anyone", "everything",
                                         "not", "no", "never", "except", "without", "unless", "plus", "also",
                                         "yet", "pending", "awaiting", "still", "un", "before"]
            // Only the words right after "only" (as many as the original scope, plus two):
            // "only draft messages here for manual review and posting" keeps its scope;
            // "just read and write access" widens it.
            let restrictedParts = rewrittenScopes.map { scope -> Set<String> in
                let ordered = String(scope.after).components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !scopeWords($0).isEmpty }
                return Set(ordered.prefix(expected.count + 2))
            }
            guard restrictedParts.contains(where: { $0.intersection(wideners).isSubset(of: originalScope) }) else { return false }
            let scopes = candidates.map(canon)
            // Correcting a misspelling in the scope is safe ("neded" → "needed").
            // Words the local dictionary already recognizes, like “staging”, must match.
            let options = expected.map { word in
                // “cvs” may refer to résumés or a name. Require a file-format cue.
                if let correction = scopeCorrections[word],
                   word != "cvs" || source.range(of: #"\b(?:(?:as|in|report|summary|export)[ \t]+cvs|cvs[ \t]+(?:file|format))\b"#,
                                                options: .regularExpression) != nil {
                    return canon([word, correction])
                }
                return canon(spellingOptions(word, guesses: 3))
            }
            return scopes.contains { scope in
                options.allSatisfy { !$0.isDisjoint(with: scope) }
            }
        }
    }

    /// -ing, -ed and -s forms of a base verb: "merge" → "merging", "merged", "merges".
    static func inflections(of verb: String) -> Set<String> {
        guard verb.count > 2, verb.allSatisfy(\.isLetter) else { return [verb] }
        var stem = verb
        if verb.hasSuffix("e"), !verb.hasSuffix("ee") { stem.removeLast() }
        var forms: Set<String> = [verb, stem + "ing", stem + "ed", verb + "s", verb + "es", verb + "d"]
        if let last = verb.last, !"aeiouwxy".contains(last), verb.count <= 5,
           let mid = verb.dropLast().last, "aeiou".contains(mid) {
            forms.formUnion([verb + String(last) + "ing", verb + String(last) + "ed"])   // stop → stopping
        }
        if verb.hasSuffix("y"), verb.count > 3 { forms.insert(String(verb.dropLast()) + "ied") }
        return forms
    }

    /// Opposite actions a rewrite may swap while keeping its "don't".
    private static let opposites: [Set<String>] = [
        ["approve", "reject", "deny", "decline", "block", "refuse"], ["accept", "decline", "reject", "refuse"],
        ["enable", "disable"], ["lock", "unlock"], ["add", "remove", "delete", "drop"],
        ["include", "exclude", "remove", "omit", "drop"], ["increase", "reduce", "decrease", "lower", "cut"],
        ["renew", "cancel", "end", "terminate"], ["extend", "end", "shorten", "cancel"], ["start", "stop", "end", "pause"],
        ["open", "close"], ["show", "hide"], ["share", "hide", "withhold", "keep"], ["disclose", "withhold", "hide"],
        ["announce", "hide"], ["keep", "delete", "remove", "discard", "drop"], ["allow", "block", "deny", "forbid", "prevent"],
        ["publish", "unpublish", "withdraw"], ["subscribe", "unsubscribe"], ["send", "withhold"],
        ["merge", "revert"], ["install", "uninstall", "remove"], ["follow", "unfollow"], ["mute", "unmute"],
        ["hire", "fire"], ["buy", "sell"], ["raise", "lower", "cut"], ["upgrade", "downgrade"],
    ]

    static func areOpposites(_ a: String, _ b: String) -> Bool {
        guard a != b else { return false }
        if b == "un" + a || a == "un" + b || b == "dis" + a || a == "dis" + b { return true }
        return opposites.contains { $0.contains(a) && $0.contains(b) }
    }

    /// The word, plus the dictionary's top guesses when it is misspelled.
    private static func spellingOptions(_ word: String, guesses count: Int) -> Set<String> {
        let checker = NSSpellChecker.shared
        guard word.count >= 3, word.allSatisfy(\.isLetter),
              checker.checkSpelling(of: word, startingAt: 0, language: "en_US", wrap: false,
                                    inSpellDocumentWithTag: 0, wordCount: nil).location != NSNotFound else { return [word] }
        let guesses = checker.guesses(forWordRange: NSRange(word.startIndex..., in: word),
                                       in: word, language: "en_US", inSpellDocumentWithTag: 0) ?? []
        return Set([word] + guesses.prefix(count).map { $0.lowercased() })
    }

    /// One form per word for scope comparison: "replicate", "replicated" and
    /// "replicates" all become "replicat"; "flags" becomes "flag".
    static func scopeStem(_ word: String) -> String {
        guard word.count > 4, word.allSatisfy(\.isLetter) else { return word }
        for suffix in ["ing", "ed", "es", "s", "e"] where word.hasSuffix(suffix) && !word.hasSuffix("ss") {
            return String(word.dropLast(suffix.count))
        }
        return word
    }

    nonisolated static func hasWritingChange(original: String, corrected: String) -> Bool {
        func comparable(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "’", with: "'")
        }
        let result = comparable(corrected)
        return !result.isEmpty && comparable(original) != result
    }

    static func preservesWritingDetails(original: String, output: String, tone: TonePreset) -> Bool {
        rejectionReason(original: original, output: output, tone: tone) == nil
    }

    private static func rejectionReason(original: String, output: String, tone: TonePreset) -> WritingOutputRejected? {
        func numbers(in text: String) -> [String] {
            let ns = text as NSString
            return numericFactPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
                .map { ns.substring(with: $0.range) }
        }
        let source = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return .empty }
        guard numbers(in: source) == numbers(in: result) else { return .numbers }
        guard ProtectedText.preserves(original: source, result: result) else { return .protectedText }
        guard preservesInstructions(source, in: result, rewording: tone != .fixAndPolish) else { return .instructions }
        if !WritingMeaning.preservesExplicitFacts(source, in: result) {
            // English cue words cannot be compared literally across translations.
            // The model meaning check still compares both passages before use.
            guard let sourceLanguage = MLXClient.languageName(of: source),
                  let resultLanguage = MLXClient.languageName(of: result),
                  sourceLanguage != resultLanguage else { return .meaning }
        }
        if tone == .fixAndPolish, source.filter(\.isNewline).count != result.filter(\.isNewline).count { return .lineBreaks }
        return nil
    }

    static func validatedWritingOutput(_ text: String, original: String, tone: TonePreset) throws -> String {
        let output = sanitizedGeneratedText(text, original: original)
        if let reason = rejectionReason(original: original, output: output, tone: tone) {
            throw reason
        }
        guard ProofreadingFormat.preservesFormatting(of: original, in: output) else {
            throw WritingOutputRejected.formatting
        }
        return output
    }

    static func finishedWritingOutput(_ text: String, original: String, tone: TonePreset) throws -> String {
        guard tone == .fixAndPolish else { return try validatedWritingOutput(text, original: original, tone: tone) }
        if ProofreadingFormat.isVerbatimDocument(original) { return original }
        let cleaned = sanitizedGeneratedText(text, original: original)
        guard !cleaned.isEmpty else { throw WritingOutputRejected.empty }
        guard let output = ProofreadingFormat.restoringLayout(of: original, in: cleaned) else {
            throw WritingOutputRejected.formatting
        }
        if let reason = rejectionReason(original: original, output: output, tone: tone) { throw reason }
        return output
    }

    static func checkedSuggestion(_ suggestion: String, for caret: CaretInfo, tone: TonePreset) -> String? {
        if let draft = caret.writingDraft { return draft.paste(for: suggestion) == nil ? nil : suggestion }
        return try? finishedPlainWritingOutput(suggestion, original: caret.text, tone: tone)
    }

    static func finishedPlainWritingOutput(_ text: String, original: String, tone: TonePreset,
                                           checkContent: Bool = true) throws -> String {
        let cleaned = sanitizedGeneratedText(text, original: original)
        guard ProofreadingFormat.isPlainWritingText(original), ProofreadingFormat.isPlainWritingText(cleaned) else {
            throw WritingOutputRejected.richText
        }
        guard !cleaned.isEmpty else { throw WritingOutputRejected.empty }
        let bounded = String(original.prefix(while: \.isWhitespace)) + cleaned +
            String(original.reversed().prefix(while: \.isWhitespace).reversed())
        if !ProofreadingFormat.preservesFormatting(of: original, in: bounded) {
            guard let restored = ProofreadingFormat.restoringLayout(of: original, in: bounded, wordEditsOnly: true),
                  ProofreadingFormat.preservesFormatting(of: original, in: restored) else {
                throw WritingOutputRejected.formatting
            }
            if checkContent, let reason = rejectionReason(original: original, output: restored, tone: tone) { throw reason }
            return restored
        }
        if checkContent, let reason = rejectionReason(original: original, output: bounded, tone: tone) { throw reason }
        return bounded
    }

    /// `logAs`: where the suggestion was shown ("hover list", "card"); a rejection
    /// there goes to the activity log with the model's text. Nil for the automatic
    /// check that runs as you type, which would flood the log.
    private static func checkedGeneratedOutput(_ text: String, original: String, tone: TonePreset,
                                      language: String?, screenContext: String?, logAs: String? = nil,
                                      client: MLXClient = .shared, verifyMeaning: Bool = true) async throws -> String {
        do {
            let output: String
            do {
                let english = language == nil || language?.lowercased().hasPrefix("en") == true
                let candidate = english ? ProofreadingFormat.keepingUncertainSpellings(in: text, original: original) : text
                output = try finishedPlainWritingOutput(candidate, original: original, tone: tone)
            } catch WritingOutputRejected.formatting {
                guard tone == .fixAndPolish else { throw WritingOutputRejected.formatting }
                output = try await ProofreadingFormat.recover(original: original, language: language, screenContext: screenContext,
                                                              client: client, after: WritingOutputRejected.formatting)
            }
            if verifyMeaning, hasWritingChange(original: original, corrected: output),
               tone == .fixAndPolish || output != sanitizedGeneratedText(text, original: original) {
                try await client.verifyCorrection(of: output, against: original)
            }
            // Nothing to apply looks like a failed apply from outside: keep what
            // the model said, to tell an echoed draft from a correction undone here.
            if let logAs, !hasWritingChange(original: original, corrected: output) {
                let modelChanged = hasWritingChange(original: original, corrected: sanitizedGeneratedText(text, original: original))
                Logger(subsystem: "com.uday.loki", category: "writing")
                    .notice("\(logAs, privacy: .public): no change to apply (model changed the text: \(modelChanged), \(original.count) chars)")
                ActivityLog.record(.init(kind: "rewriteNoChange", app: NSWorkspace.shared.frontmostApplication?.localizedName,
                                         tone: tone.rawValue, model: ModelManager.shared.activeModelId,
                                         before: original, after: text, note: "\(logAs), model changed the text: \(modelChanged)"))
            }
            return output
        } catch where error is WritingOutputRejected || error is ProtectedTextChanged {
            if let logAs {
                ActivityLog.record(.init(kind: "rewriteFailed", app: NSWorkspace.shared.frontmostApplication?.localizedName,
                                         tone: tone.rawValue, model: ModelManager.shared.activeModelId,
                                         before: original, after: text, note: "\(logAs), word check: \(error)"))
            }
            throw error
        }
    }

    /// Never refuse over content: when every check and retry still finds a changed
    /// fact, number, instruction or link, show the model's rewrite anyway (like a
    /// plain dictation clean-up). Only text that can't be pasted safely (empty,
    /// formatting, rich content) is still refused.
    static func finishGeneratedOutput(_ text: String, original: String, tone: TonePreset,
                                      language: String?, screenContext: String?, logAs: String? = nil,
                                      client: MLXClient = .shared, verifyMeaning: Bool = true) async throws -> String {
        do {
            return try await strictlyFinishedOutput(text, original: original, tone: tone, language: language,
                                                    screenContext: screenContext, logAs: logAs, client: client,
                                                    verifyMeaning: verifyMeaning)
        } catch let reason as WritingOutputRejected where [.meaning, .instructions, .numbers, .lineBreaks, .protectedText].contains(reason) {
            try Task.checkCancellation()
            let english = language == nil || language?.lowercased().hasPrefix("en") == true
            let candidate = english ? ProofreadingFormat.keepingUncertainSpellings(in: text, original: original) : text
            return try finishedPlainWritingOutput(candidate, original: original, tone: tone, checkContent: false)
        }
    }

    /// A rejected screen-assisted correction gets one pass using just the draft.
    /// Both attempts share the caller's deadline and the same final checks.
    private static func strictlyFinishedOutput(_ text: String, original: String, tone: TonePreset,
                                               language: String?, screenContext: String?, logAs: String? = nil,
                                               client: MLXClient = .shared, verifyMeaning: Bool = true) async throws -> String {
        func checked(_ raw: String, context: String?) async throws -> String {
            try Task.checkCancellation()
            return try await checkedGeneratedOutput(raw, original: original, tone: tone, language: language,
                                                    screenContext: context, logAs: logAs, client: client, verifyMeaning: verifyMeaning)
        }
        do {
            return try await checked(text, context: screenContext)
        } catch let reason as WritingOutputRejected where verifyMeaning && tone != .fixAndPolish &&
            (reason == .instructions || reason == .meaning) {
            try Task.checkCancellation()
            let alternate = try await client.rephrase(text: original, tone: tone, avoidPrevious: [text],
                                                      language: language, personalization: .writing)
            if alternate != text {
                do { return try await checked(alternate, context: nil) }
                catch let retryReason as WritingOutputRejected where retryReason == .instructions || retryReason == .meaning { }
            }
            // Both phrasings changed a fact. Offer a verified correction in
            // the writer's existing tone when their draft can still be fixed.
            let correction = try await client.rephrase(text: original, tone: .fixAndPolish, language: language, personalization: .writing)
            return try await strictlyFinishedOutput(correction, original: original, tone: .fixAndPolish,
                                                    language: language, screenContext: nil, logAs: logAs, client: client)
        } catch WritingOutputRejected.meaning where tone == .fixAndPolish && verifyMeaning {
            try Task.checkCancellation()
            if let minimal = ProofreadingFormat.restoringContractions(in: original, from: text) ??
                ProofreadingFormat.restoringSpelling(in: original, from: text),
               language.map({ !MLXClient.isWrongLanguage(minimal, expected: $0) }) ?? true {
                do {
                    return try await checked(minimal, context: nil)
                } catch is WritingOutputRejected {
                    // The context-free retry below must pass the same checks.
                }
            }
            // Including the rejected answer as a previous version can seed the
            // same invented detail again. Start from the writer's words alone.
            let retry = try await client.rephrase(text: original, tone: .fixAndPolish, language: language,
                                                  personalization: .writing)
            guard retry != text else { throw WritingOutputRejected.meaning }
            return try await checked(retry, context: nil)
        }
    }

    /// A clean proofreading result is allowed to be unchanged. Give a tone
    /// rewrite one more chance to vary its wording before reporting no change.
    static func retryWritingEcho(
        _ output: String, original: String, tone: TonePreset, avoidPrevious: [String] = [],
        verifyMeaning: Bool = true,
        retry: ([String]) async throws -> String
    ) async throws -> String {
        guard tone != .fixAndPolish, !hasWritingChange(original: original, corrected: output),
              !avoidPrevious.contains(original) else { return output }
        do {
            let alternate = try await retry(avoidPrevious + [original])
            try Task.checkCancellation()
            let cleaned = try await finishGeneratedOutput(
                alternate, original: original, tone: tone, language: nil, screenContext: nil, verifyMeaning: verifyMeaning
            )
            if tone == .concise && cleaned.count >= output.count { return output }
            return cleaned
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return output
        }
    }

    static func sanitizedGeneratedText(_ text: String, original: String? = nil) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = original?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Strip <think>...</think> reasoning blocks if emitted by a model.
        if !source.hasPrefix("<think>"),
           let thinkRange = result.range(of: #"(?s)^<think>.*?</think>\s*"#, options: .regularExpression) {
            result.removeSubrange(thinkRange)
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // "\r\n" is a single grapheme cluster, so firstIndex(of: "\n")
        // would miss CRLF output entirely.
        if let newlineIndex = result.firstIndex(where: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
            let firstLine = String(result[..<newlineIndex])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let remainder = String(result[result.index(after: newlineIndex)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceHeading = source.prefix(while: { !$0.isNewline })
                .trimmingCharacters(in: .whitespaces)
            let preamble = #"(?i)^(?:(?:here is|here['’]s) (?:the |your )?)?(?:(?:corrected|rewritten|revised|fixed|polished|edited) (?:text|sentence|paragraph|version)|rewrite|correction|output|result):$"#
            if !remainder.isEmpty, firstLine.caseInsensitiveCompare(sourceHeading) != .orderedSame,
               firstLine.range(of: preamble, options: .regularExpression) != nil {
                result = remainder
            }
        }

        // Strip echoed triple-quote delimiters ("""...""" or '''...''') first.
        for triple in ["\"\"\"", "'''"] where result.count >= 6 {
            if result.hasPrefix(triple) && result.hasSuffix(triple)
                && !(source.hasPrefix(triple) && source.hasSuffix(triple)) {
                result = String(result.dropFirst(3).dropLast(3))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        // Small models write Markdown and escape its punctuation:
        // "reference_date" came back as "reference\_date", and the backslash
        // was pasted into Slack. Text fields are plain text, so drop escapes
        // before Markdown punctuation (a backslash before a letter, as in a
        // path, is kept).
        result = unescapingMarkdownOutsideCode(result)

        let quotePairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("'", "'")]
        if !quotePairs.contains(where: { source.first == $0.0 && source.last == $0.1 }) {
            while result.count >= 2, quotePairs.contains(where: { result.first == $0.0 && result.last == $0.1 }) {
                result = String(result.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func startStreaming(tone: TonePreset, avoidPrevious: [String] = []) {
        activeTask?.cancel()
        streamGeneration += 1
        let generation = streamGeneration
        generatedText = ""
        noChangeSource = nil
        isLoading = true
        appliesWhenReady = false
        errorMessage = nil

        let textToRephrase = originalText
        generatedFrom = textToRephrase

        activeTask = Task {
            do {
                let suggestion = try await WritingModule.withSuggestionTimeout {
                    try await self.generateSuggestion(textToRephrase, tone: tone, avoidPrevious: avoidPrevious)
                }
                guard generation == self.streamGeneration else { return }
                if Self.hasWritingChange(original: textToRephrase, corrected: suggestion) {
                    self.generatedText = suggestion
                    var list = self.versionsByTone[tone] ?? []
                    if list.last != suggestion {
                        list.append(suggestion)
                    }
                    self.versionsByTone[tone] = list
                    self.currentVersionIndexByTone[tone] = list.count - 1
                } else {
                    self.generatedText = ""
                    self.noChangeSource = textToRephrase
                }
            } catch {
                guard generation == self.streamGeneration else { return }
                self.generatedText = ""
                if !Task.isCancelled {
                    self.errorMessage = error.localizedDescription   // logged where it was rejected
                }
            }
            guard generation == self.streamGeneration else { return }
            self.isLoading = false
            if self.appliesWhenReady {
                self.appliesWhenReady = false
                self.applyReplacement()   // only a finished, checked rewrite: canApply decides
            }
        }
    }

    private func generateSuggestion(_ textToRephrase: String, tone: TonePreset, avoidPrevious: [String]) async throws -> String {
        if let draft = currentCaretInfo?.writingDraft {
            guard textToRephrase == draft.original else { throw WritingOutputRejected.formatting }
            let context = await WritingEditor(bundleIdentifier: currentTargetApplication?.bundleIdentifier).rewriteContext()
            return try await draft.rewrite(tone: tone, language: LanguagePreferences.shared.writingCode, context: context)
        }
        guard capturedWritingTargetIsSupported, ProofreadingFormat.isPlainWritingText(textToRephrase) else {
            if WritingEditor(bundleIdentifier: currentTargetApplication?.bundleIdentifier) != .generic {
                throw WritingOutputRejected.formatting
            }
            throw WritingOutputRejected.richText
        }
        if tone == .fixAndPolish, ProofreadingFormat.isVerbatimDocument(textToRephrase) { return textToRephrase }
        let online = await isEngineReachable()
        try Task.checkCancellation()
        isServerOnline = online
        guard online else {
            throw CocoaError(.executableNotLoadable, userInfo: [NSLocalizedDescriptionKey: "The writing model is unavailable. Check its status in Models."])
        }
        let language = LanguagePreferences.shared.writingCode
        let screenContext = self.usesCustomStream ? nil : await WritingEditor(bundleIdentifier: currentTargetApplication?.bundleIdentifier).rewriteContext()
        try Task.checkCancellation()
        let stream: AsyncThrowingStream<String, Error>
        if self.usesCustomStream {
            stream = self.rewriteStream(textToRephrase, tone, avoidPrevious)
        } else {
            stream = MLXClient.shared.streamRephrase(
                text: textToRephrase,
                tone: tone,
                avoidPrevious: avoidPrevious,
                language: language,
                screenContext: screenContext,
                personalization: .writing
            )
        }
        do {
            for try await token in stream {
                try Task.checkCancellation()
                self.generatedText += token
            }
        } catch let error as ProtectedTextChanged where tone == .fixAndPolish {
            try Task.checkCancellation()
            self.generatedText = try await ProofreadingFormat.recover(
                original: textToRephrase, language: language, screenContext: screenContext, after: error
            )
        }
        try Task.checkCancellation()
        var raw = self.generatedText
        // Writing language is strict: replace a wrong-language result
        // with an explicit translation pass.
        // An injected stream (tests) has no model to ask again in Auto.
        if let code = usesCustomStream ? language : MLXClient.pinnedLanguage(chosen: language, text: textToRephrase),
           MLXClient.isWrongLanguage(Self.sanitizedGeneratedText(raw, original: textToRephrase), expected: code) {
            raw = try await MLXClient.shared.rephrase(text: textToRephrase, tone: tone, avoidPrevious: avoidPrevious,
                                                      language: code, strictLanguage: true,
                                                      screenContext: screenContext, personalization: .writing)
            try Task.checkCancellation()
        }
        let cleaned = try await Self.finishGeneratedOutput(
            raw, original: textToRephrase, tone: tone, language: language, screenContext: screenContext,
            logAs: "card", verifyMeaning: !usesCustomStream
        )
        return try await Self.retryWritingEcho(
            cleaned, original: textToRephrase, tone: tone, avoidPrevious: avoidPrevious, verifyMeaning: !usesCustomStream
        ) { excluded in
            self.generatedText = ""
            if self.usesCustomStream {
                var alternative = ""
                for try await token in self.rewriteStream(textToRephrase, tone, excluded) {
                    try Task.checkCancellation()
                    alternative += token
                }
                return alternative
            }
            return try await MLXClient.shared.rephrase(
                text: textToRephrase, tone: tone, avoidPrevious: excluded, language: language,
                screenContext: screenContext, personalization: .writing
            )
        }
    }
}
