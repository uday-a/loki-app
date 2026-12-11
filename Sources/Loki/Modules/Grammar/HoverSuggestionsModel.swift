import AppKit
import Foundation
import SwiftUI

struct GrammarIssue: Identifiable, Equatable {
    let id = UUID()
    let original: String
    let corrected: String
    let rangeLocation: Int
    let rangeLength: Int
}

enum HoverDisplayMode {
    case tones
    case corrections
}

/// Loads one fixed version per tone for the hover suggestions list.
@Observable
@MainActor
final class HoverSuggestionsModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded(String)
        case unchanged
        case rejected
        case failed
        case timedOut(Int)
    }

    var states: [TonePreset: LoadState] = [:]
    private(set) var sourceText: String = ""
    private var sourceLanguage: String?

    var displayMode: HoverDisplayMode = .tones
    var badgeCount: Int?
    var isChecking = false
    var issues: [GrammarIssue] = []
    var spelling: SpellingSuggestions?
    @ObservationIgnored private var rulesTask: Task<Void, Never>?

    /// Spelling choices for `caret` now; grammar rule fixes join them a moment
    /// later if the field still holds the same text. nil clears both.
    func showSpelling(for caret: CaretInfo?) {
        rulesTask?.cancel()
        spelling = caret.flatMap { SpellingSuggestions(for: $0) }
        guard let caret, !caret.text.isEmpty else { return }
        rulesTask = Task { [weak self] in
            let rules = await GrammarRules.shared.choices(in: caret.text)
            guard !Task.isCancelled, !rules.isEmpty, let self else { return }
            self.spelling = SpellingSuggestions(for: caret, rules: rules) ?? self.spelling
        }
    }
    var expandedSpelling: NSRange?
    var copiedTone: TonePreset? = nil
    /// The fix list's laid-out height, so the panel fits it (nil until measured).
    var fixesContentHeight: CGFloat? = nil
    private struct CheckTarget: Equatable {
        let text: String
        let offset: Int
        let language: String?
    }

    private struct EngineIdentity: Equatable {
        let modelId: String
        let restartGeneration: Int
    }

    private var engine: EngineIdentity?
    private var checkedTarget: CheckTarget?
    private var failedCheck: (target: CheckTarget, retryAfter: ContinuousClock.Instant?)?

    static let maxCacheEntries = 64
    static let maxAutoCheckCharacters = 4_000
    private var loadTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var pendingTarget: CheckTarget?

    struct CacheKey: Hashable {
        let text: String
        let tone: TonePreset
        let language: String?
        let screenContext: String?
    }

    internal var resultsCache: [CacheKey: String] = [:]

    /// Clear work and results from the previous selected engine, including a restart of the same model.
    @discardableResult
    func refreshEngineIdentity() -> Bool {
        let current = EngineIdentity(modelId: ModelManager.shared.activeModelId,
                                     restartGeneration: MLXServerController.shared.restartGeneration)
        guard engine != current else { return true }
        let wasInitialized = engine != nil
        engine = current
        if wasInitialized {
            reset()
            resultsCache.removeAll()
        }
        return !wasInitialized
    }

    internal func storeCachedResult(_ value: String, forKey key: CacheKey) {
        if resultsCache.count >= Self.maxCacheEntries && resultsCache[key] == nil {
            if let firstKey = resultsCache.keys.first {
                resultsCache.removeValue(forKey: firstKey)
            }
        }
        resultsCache[key] = value
    }

    private var currentWritingDraft: (any WritingDraft)?

    func load(text: String, writingDraft: (any WritingDraft)? = nil, retryTimedOut: Bool = false) {
        refreshEngineIdentity()
        let language = LanguagePreferences.shared.writingCode
        let needsRetry = retryTimedOut && states.values.contains {
            switch $0 {
            case .timedOut, .failed: true      // a reopen tries these again; loaded rows come back from the cache
            default: false
            }
        }
        if !needsRetry && currentWritingDraft === writingDraft && sourceText == text && sourceLanguage == language && (loadTask != nil || states.values.contains(where: {
            switch $0 {
            case .loaded, .unchanged: return true
            default: return false
            }
        })) { return }
        cancel()
        currentWritingDraft = writingDraft
        sourceText = text
        sourceLanguage = language
        copiedTone = nil
        for tone in TonePreset.allCases {
            states[tone] = .loading
        }

        loadTask = Task {
            let screenContext = await WritingEditor(bundleIdentifier: AccessibilityService.shared.resolveTargetApp()?.bundleIdentifier).rewriteContext()
            for tone in TonePreset.allCases {
                guard !Task.isCancelled, refreshEngineIdentity() else { return }
                let key = CacheKey(text: text, tone: tone, language: language, screenContext: screenContext)
                if writingDraft == nil, let cached = resultsCache[key] {
                    states[tone] = Self.displayState(original: text, suggestion: cached)
                    continue
                }
                do {
                    let suggestion = try await WritingModule.withSuggestionTimeout {
                        if let writingDraft {
                            return try await writingDraft.rewrite(tone: tone, language: language, context: screenContext)
                        }
                        let raw = try await MLXClient.shared.rephrase(
                            text: text, tone: tone, language: language, screenContext: screenContext, personalization: .writing
                        )
                        try Task.checkCancellation()
                        let cleaned = try await SuggestionsViewModel.finishGeneratedOutput(raw, original: text, tone: tone, language: language,
                                                                                            screenContext: screenContext, logAs: "hover list")
                        return try await SuggestionsViewModel.retryWritingEcho(cleaned, original: text, tone: tone) { excluded in
                            try await MLXClient.shared.rephrase(
                                text: text, tone: tone, avoidPrevious: excluded, language: language,
                                screenContext: screenContext, personalization: .writing
                            )
                        }
                    }
                    guard !Task.isCancelled, refreshEngineIdentity() else { return }
                    if writingDraft == nil { storeCachedResult(suggestion, forKey: key) }
                    states[tone] = Self.displayState(original: text, suggestion: suggestion)
                } catch let timeout as WritingSuggestionTimedOut {
                    guard !Task.isCancelled, refreshEngineIdentity() else { return }
                    states[tone] = .timedOut(timeout.seconds)
                } catch {
                    guard !Task.isCancelled, refreshEngineIdentity() else { return }
                    states[tone] = error is WritingOutputRejected || error is ProtectedTextChanged ? .rejected : .failed
                }
            }
        }
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
    }

    func reset() {
        cancel()
        cancelCheck()
        states = [:]
        currentWritingDraft = nil
        showSpelling(for: nil)
        expandedSpelling = nil
        sourceText = ""
        badgeCount = nil
        issues = []
        copiedTone = nil
        fixesContentHeight = nil
        checkedTarget = nil
    }

    // MARK: - Grammarly-style automatic checks

    /// Smart apostrophes can be reinserted by the host after a paste.
    static func needsFix(original: String, corrected: String) -> Bool {
        SuggestionsViewModel.hasWritingChange(original: original, corrected: corrected)
    }

    static func displayState(original: String, suggestion: String) -> LoadState {
        needsFix(original: original, corrected: suggestion) ? .loaded(suggestion) : .unchanged
    }

    /// The paragraph (newline-delimited block) containing a UTF-16 location,
    /// plus its starting offset in the full text.
    static func paragraph(in text: String, around location: Int) -> (String, Int) {
        let ns = text as NSString
        let clamped = max(0, min(location, ns.length))

        var start = 0
        if clamped > 0 {
            let before = ns.range(of: "\n", options: [.backwards], range: NSRange(location: 0, length: clamped))
            if before.location != NSNotFound {
                start = before.location + 1
            }
        }
        var end = ns.length
        if clamped < ns.length {
            let after = ns.range(of: "\n", options: [], range: NSRange(location: clamped, length: ns.length - clamped))
            if after.location != NSNotFound {
                end = after.location
            }
        }
        return (ns.substring(with: NSRange(location: start, length: end - start)), start)
    }

    static func checkScope(in text: String, around location: Int) -> (String, Int) {
        if text.count <= maxAutoCheckCharacters { return (text, 0) }
        let block = paragraph(in: text, around: location)
        if block.0.count <= maxAutoCheckCharacters { return block }
        let (sentence, range) = AccessibilityService.sentenceRange(in: text, at: location)
        return (sentence, range.location)
    }

    func scheduleCheck(in field: FocusedFieldInfo) {
        let (text, offset) = Self.checkScope(in: field.fullText, around: max(0, field.caretRange.location - field.textOffset))
        let target = CaretInfo(element: field.element, text: text,
                               range: CFRange(location: field.textOffset + offset, length: text.utf16.count),
                               screenRect: field.elementRect, isSelection: false)
        guard AccessibilityService.shared.isPlainWritingTarget(target, probeSlack: false) else {
            scheduleCheck(paragraph: "", offset: 0)
            return
        }
        scheduleCheck(paragraph: text, offset: field.textOffset + offset)
    }

    /// Builds issues by zipping original and corrected sentences. Returns
    /// nil when the counts differ, meaning sentence-by-sentence alignment is
    /// unsafe and the caller should fall back to per-sentence checks.
    static func issues(original: String, corrected: String, offset: Int) -> [GrammarIssue]? {
        guard SuggestionsViewModel.preservesWritingDetails(
            original: original, output: corrected, tone: .fixAndPolish
        ) else { return nil }
        let originalSentences = AccessibilityService.sentences(in: original)
        let correctedSentences = AccessibilityService.sentences(in: corrected)
        guard originalSentences.count == correctedSentences.count else { return nil }

        let originalText = Set(originalSentences.map { $0.0.lowercased() })
        var found: [GrammarIssue] = []
        for ((sentence, range), (fixed, _)) in zip(originalSentences, correctedSentences) {
            let trimmedFixed = fixed.trimmingCharacters(in: .whitespacesAndNewlines)
            if needsFix(original: sentence, corrected: trimmedFixed) {
                guard trimmedFixed.lowercased() == sentence.lowercased()
                    || !originalText.contains(trimmedFixed.lowercased()) else { return nil }
                guard SuggestionsViewModel.preservesWritingDetails(
                    original: sentence, output: trimmedFixed, tone: .fixAndPolish
                ) else { return nil }
                found.append(GrammarIssue(
                    original: sentence,
                    corrected: trimmedFixed,
                    rangeLocation: offset + range.location,
                    rangeLength: range.length
                ))
            }
        }
        return found
    }

    /// Debounced check of one paragraph. One request fixes the whole
    /// paragraph; per-sentence requests only run when the corrected text
    /// cannot be aligned sentence-by-sentence. Re-calling with the same
    /// pending or checked text is a no-op, so per-tick polling can never
    /// keep resetting the debounce.
    func scheduleCheck(paragraph: String, offset: Int) {
        refreshEngineIdentity()
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= Self.maxAutoCheckCharacters else {
            cancelCheck()
            checkedTarget = nil
            badgeCount = nil
            issues = []
            return
        }
        let target = CheckTarget(text: paragraph, offset: offset, language: LanguagePreferences.shared.writingCode)
        guard target != checkedTarget, target != pendingTarget else { return }
        if let failure = failedCheck, failure.target == target {
            guard let retryAfter = failure.retryAfter, ContinuousClock.now >= retryAfter else { return }
        } else {
            failedCheck = nil
        }

        checkTask?.cancel()
        pendingTarget = target
        checkedTarget = nil
        issues = []
        badgeCount = nil
        isChecking = true

        checkTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }

            do {
                let screenContext = await WritingEditor(bundleIdentifier: AccessibilityService.shared.resolveTargetApp()?.bundleIdentifier).rewriteContext()
                guard !Task.isCancelled else { return }
                let correctedParagraph: String?
                do {
                    correctedParagraph = try await checkedCorrection(
                        paragraph, language: target.language, screenContext: screenContext
                    )
                } catch is WritingOutputRejected {
                    correctedParagraph = nil
                } catch is ProtectedTextChanged {
                    correctedParagraph = nil
                }
                guard !Task.isCancelled else { return }
                var found = correctedParagraph.flatMap {
                    Self.issues(original: paragraph, corrected: $0, offset: offset)
                }
                var completeCheck = true

                if found == nil {
                    var perSentence: [GrammarIssue] = []
                    let sentences = AccessibilityService.sentences(in: paragraph)
                    completeCheck = sentences.count <= 6
                    for (sentence, range) in sentences.prefix(6) {
                        guard !Task.isCancelled else { return }
                        guard sentence.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 else { continue }
                        let fixed: String
                        do {
                            fixed = try await checkedCorrection(
                                sentence, language: target.language, screenContext: screenContext
                            )
                        } catch is WritingOutputRejected {
                            completeCheck = false
                            continue
                        } catch is ProtectedTextChanged {
                            completeCheck = false
                            continue
                        }
                        if Self.needsFix(original: sentence, corrected: fixed) {
                            perSentence.append(GrammarIssue(
                                original: sentence,
                                corrected: fixed,
                                rangeLocation: offset + range.location,
                                rangeLength: range.length
                            ))
                        }
                    }
                    found = perSentence
                }

                guard !Task.isCancelled, self.pendingTarget == target else { return }
                self.checkedTarget = target
                self.pendingTarget = nil
                self.failedCheck = nil
                self.issues = found ?? []
                self.badgeCount = completeCheck || !self.issues.isEmpty ? self.issues.count : nil
                self.isChecking = false
            } catch {
                guard !Task.isCancelled, self.pendingTarget == target else { return }
                // Polling may retry once after a pause. Keep the badge unset when the check fails.
                let retryAfter = self.failedCheck == nil ? ContinuousClock.now + .seconds(5) : nil
                self.failedCheck = (target, retryAfter)
                self.pendingTarget = nil
                self.isChecking = false
                self.badgeCount = nil
            }
        }
    }

    private func checkedCorrection(_ text: String, language: String?, screenContext: String?) async throws -> String {
        guard refreshEngineIdentity() else { throw CancellationError() }
        let key = CacheKey(text: text, tone: .fixAndPolish, language: language, screenContext: screenContext)
        if let cached = resultsCache[key] { return cached }
        let corrected = try await WritingModule.withSuggestionTimeout {
            let raw = try await MLXClient.shared.rephrase(text: text, tone: .fixAndPolish, language: language,
                                               screenContext: screenContext, personalization: .writing)
            try Task.checkCancellation()
            return try await SuggestionsViewModel.finishGeneratedOutput(raw, original: text, tone: .fixAndPolish, language: language, screenContext: screenContext)
        }
        try Task.checkCancellation()
        guard refreshEngineIdentity() else { throw CancellationError() }
        storeCachedResult(corrected, forKey: key)
        return corrected
    }

    func invalidateCheck() {
        cancelCheck()
        checkedTarget = nil
        issues = []
        badgeCount = nil
    }

    func cancelCheck() {
        checkTask?.cancel()
        checkTask = nil
        pendingTarget = nil
        failedCheck = nil
        isChecking = false
    }
}
