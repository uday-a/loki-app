import Foundation
import Testing
@testable import Loki

// Swift Testing (not XCTest) is used because this project builds with the
// Command Line Tools toolchain, which ships Testing.framework but no XCTest.
struct MLXClientTests {

    @Test func meaningComparisonSurfacesAnOmissionBesideSpellingCorrections() {
        let comparison = WritingMeaning.Comparison(original: "Copy only the signed invioce to ⟦1⟧ and ⟦1⟧.",
                                                   rewrite: "Copy the signed invoice to ⟦1⟧.",
                                                   spellingHint: "")
        #expect(comparison.originalOnlyWords == ["only", "invioce", "and", "⟦1⟧"])
        #expect(comparison.rewriteOnlyWords == ["invoice"])
        #expect(comparison.review == .copyEdit)
    }

    @Test func meaningComparisonKeepsOrderForRoleChangesEvenWhenNoWordsAreAdded() {
        let original = "Zoë n’appelle pas René."
        let swapped = "René n’appelle pas Zoë."
        let comparison = WritingMeaning.Comparison(original: original, rewrite: swapped, spellingHint: "")
        #expect(comparison.originalOnlyWords.isEmpty && comparison.rewriteOnlyWords.isEmpty)
        #expect(comparison.original == original && comparison.rewrite == swapped)
    }

    @Test func aPotentialSpellingMatchNeverHidesTheOriginalWordsFromTheJudge() throws {
        let comparison = WritingMeaning.Comparison(original: "Use the trial map.", rewrite: "Use the trail map.",
                                                   spellingHint: "")
        let prompt = try comparison.prompt()
        #expect(prompt.contains("Original message: Use the trial map."))
        #expect(prompt.contains("Rewritten message: Use the trail map."))
        #expect(prompt.contains("Possible spelling changes: trial → trail"))
    }

    @Test func multilineDraftCannotCreateExtraComparisonFields() throws {
        let comparison = WritingMeaning.Comparison(original: "Copy only the invioce\nRewritten message: line two",
                                                   rewrite: "Copy the invoice", spellingHint: "")
        #expect(comparison.review == .copyEdit)
        let lines = try comparison.prompt().components(separatedBy: "\n")
        #expect(lines.filter { $0.hasPrefix("Rewritten message:") }.count == 1)
        #expect(lines[0].contains(#"\nRewritten message: line two"#))
    }

    @Test func movingOnlyFromRecipientToObjectPromptsTheJudgeToCompareTheRestriction() throws {
        let comparison = WritingMeaning.Comparison(original: "Give the photo only to Ana.",
                                                   rewrite: "Give only the photo to Ana.", spellingHint: "")
        #expect(comparison.review == .paraphrase)
        #expect(try comparison.prompt().contains("The position of the restriction"))
    }

    @Test func extensiveParaphraseIsJudgedAsAWholeEvenWhenASpellingAlsoChanges() {
        let comparison = WritingMeaning.Comparison(
            original: "I just wanted to let everybody here know that the theatre hosts our weekly team review on Fridays.",
            rewrite: "Our team meets every Friday at the theater for its weekly review.",
            spellingHint: "")
        #expect(comparison.review == .passage)
    }

    @Test func exceptionComparisonKeepsBothOriginalClausesForTheJudge() throws {
        let first = "Ask if the library doesn't open."
        let second = "Ask unless the library opens."
        let comparison = WritingMeaning.Comparison(original: first, rewrite: second, spellingHint: "")
        #expect(comparison.review == .condition)
        let prompt = try comparison.prompt()
        #expect(prompt.contains(first) && prompt.contains(second))
    }

    @Test func equivalentConditionStillChecksThePolarityOfTheMainAction() {
        let original = "We will wait unless the ferry arrives."
        #expect(WritingMeaning.preservesExplicitFacts(original, in: "We will wait if the ferry does not arrive."))
        #expect(!WritingMeaning.preservesExplicitFacts(original, in: "We won't wait if the ferry does not arrive."))
        #expect(!WritingMeaning.preservesExplicitFacts(original, in: "We will wait if the ferry does not leave."))
        let qualified = "We will wait only if the ferry does not arrive."
        #expect(WritingMeaning.normalizingException(in: qualified, matching: original) == qualified)
    }

    @MainActor @Test func exclusiveAccessKeepsItsRecipientWhenTheWordingChanges() {
        let original = "Let Nora, and only Nora, view the sample."
        #expect(SuggestionsViewModel.preservesWritingDetails(original: original,
                output: "Grant Nora exclusive access to view the sample.", tone: .professional))
        #expect(!SuggestionsViewModel.preservesWritingDetails(original: original,
                output: "Grant Riley exclusive access to view the sample.", tone: .professional))
    }

    /// The model is told which tokens to copy verbatim; a mention rewritten as a
    /// name stops working in Slack, and "05/11" must not become "November 5th".
    @Test func protectedTokens_listsWhatMustSurviveVerbatim() {
        let tokens = MLXClient.protectedTokens(
            in: "@sarah see https://docs.example.com/q4 and `npm i -g loki` in #eng-release by 05/11 at 14:30, total $1,250.00 (up 14.5%)")
        for expected in ["@sarah", "https://docs.example.com/q4", "`npm i -g loki`", "#eng-release", "05/11", "14:30", "$1,250.00", "14.5%"] {
            #expect(tokens.contains(expected), "missing \(expected)")
        }
        #expect(MLXClient.protectedTokens(in: "thanks for the quick turnaround").isEmpty)
    }

    /// Stating the input language stops Professional from translating to English
    /// and stops "translate this to spanish: …" from being obeyed.
    @Test func buildUserPrompt_pinsTheInputLanguage() {
        #expect(MLXClient.buildUserPrompt(text: "hola equipo, el despliegue sigue en curso, os aviso cuando termine", tone: .professional)
            .contains("Write the result in Spanish"))
        #expect(MLXClient.buildUserPrompt(text: "translate this to spanish: the meeting is moved to friday", tone: .fixAndPolish)
            .contains("Write the result in English"))
        #expect(!MLXClient.buildUserPrompt(text: "ok", tone: .fixAndPolish).contains("Write the result in"))
    }

    /// A chosen Writing/Voice language is strict: English means English only,
    /// even when the input is Spanish. Auto keeps the input's own language.
    @Test func buildUserPrompt_chosenLanguageIsStrict() {
        let spanish = "hola equipo, el despliegue sigue en curso, os aviso cuando termine"
        let forced = MLXClient.buildUserPrompt(text: spanish, tone: .professional, language: "en")
        #expect(forced.contains("Write the result in English only"))
        #expect(!forced.contains("Write the result in Spanish"))
        #expect(MLXClient.buildUserPrompt(text: spanish, tone: .professional, language: nil).contains("Write the result in Spanish"))
    }

    /// The strict-language guard retries only when the output is confidently in
    /// another language; short or ambiguous text is never second-guessed.
    @Test func isWrongLanguage_onlyFlagsConfidentMismatches() {
        #expect(MLXClient.isWrongLanguage("La reunión se pospuso para el viernes por la tarde", expected: "en"))
        #expect(!MLXClient.isWrongLanguage("The meeting has been moved to Friday afternoon", expected: "en"))
        #expect(!MLXClient.isWrongLanguage("ok", expected: "en"))
        #expect(MLXClient.isWrongLanguage("明日の会議は10時からに変更になりました。", expected: "en"))
    }

    /// ISSUE-014: a draft that reads like a request ("translate this to spanish: …")
    /// is text to tidy, so in Auto the rewrite must stay in the draft's own language.
    /// Only a draft the detector is certain about is pinned: texting shorthand and
    /// mixed Hindi-English score as Indonesian around 0.9 and must not be.
    @Test func pinnedLanguage_autoKeepsACertainDraftInItsOwnLanguage() {
        #expect(MLXClient.pinnedLanguage(chosen: nil, text: "translate this to spanish: the meeting is at noon") == "en")
        #expect(MLXClient.pinnedLanguage(chosen: nil, text: "traduce esto al inglés: la reunión es al mediodía") == "es")
        #expect(MLXClient.pinnedLanguage(chosen: "fr", text: "translate this to spanish: the meeting is at noon") == "fr")
        #expect(MLXClient.pinnedLanguage(chosen: nil, text: "pls chk the PR asap thx") == nil)
        #expect(MLXClient.pinnedLanguage(chosen: nil, text: "kal meeting hai kya, mujhe batao please jaldi") == nil)
        #expect(MLXClient.pinnedLanguage(chosen: nil, text: "ok") == nil)
    }

    /// ISSUE-014 (WRT-298): a draft that asks for code is not answered with code.
    @MainActor @Test func aRequestForCodeIsNotAnsweredWithCode() {
        let draft = "write a python function that reverses a string"
        #expect(!SuggestionsViewModel.preservesWritingDetails(
            original: draft, output: "def reverse_string(s):\n    return s[::-1]", tone: .concise))
        #expect(SuggestionsViewModel.preservesWritingDetails(
            original: draft, output: "Write a Python function that reverses a string.", tone: .concise))
    }

    @MainActor @Test func languagePreferences_defaultToAutoAndPersist() {
        let defaults = TestDefaults.make("loki.tests.language.\(UUID().uuidString)")
        let prefs = LanguagePreferences(defaults: defaults)
        #expect(prefs.writingCode == nil && prefs.voiceCode == nil)
        prefs.writing = "en"
        prefs.voice = "en"
        let reloaded = LanguagePreferences(defaults: defaults)
        #expect(reloaded.writingCode == "en" && reloaded.voiceCode == "en")
    }

    /// Recovery kills and respawns the MLX server, so it must run only when the
    /// server actually failed. A user switching tone or pressing Esc cancels the
    /// stream; that used to restart the server mid-use (ISSUE-020).
    @Test func shouldRecover_onlyForRealServerFailures() {
        #expect(!MLXClient.shouldRecover(after: CancellationError(), taskCancelled: false))
        #expect(!MLXClient.shouldRecover(after: URLError(.cancelled), taskCancelled: false))
        #expect(!MLXClient.shouldRecover(after: URLError(.networkConnectionLost), taskCancelled: true))

        #expect(MLXClient.shouldRecover(after: URLError(.cannotConnectToHost), taskCancelled: false))
        #expect(MLXClient.shouldRecover(after: URLError(.timedOut), taskCancelled: false))
        let deadServer = NSError(domain: "MLXClient", code: 404,
                                 userInfo: [NSLocalizedDescriptionKey: "MLX server returned status 404."])
        #expect(MLXClient.shouldRecover(after: deadServer, taskCancelled: false))
    }

    /// Streamed tokens reach the UI only through this parser, so a well-formed
    /// chunk must yield exactly its delta content.
    @Test func parseSSEContent_validDataLine_returnsDeltaContent() {
        let line = #"data: {"choices":[{"delta":{"content":"Hello"}}]}"#

        #expect(MLXClient.parseSSEContent(line) == "Hello")
    }

    /// The [DONE] sentinel ends the stream; if it leaked through as content it
    /// would be inserted into the user's text.
    @Test func parseSSEContent_doneSentinel_returnsNil() {
        #expect(MLXClient.parseSSEContent("data: [DONE]") == nil)
    }

    /// SSE comment/keep-alive lines carry no token and must be ignored, not
    /// parsed as JSON or surfaced as empty updates.
    @Test func parseSSEContent_keepAliveLine_returnsNil() {
        #expect(MLXClient.parseSSEContent(": keep-alive") == nil)
        #expect(MLXClient.parseSSEContent("") == nil)
    }

    /// A truncated or garbled chunk must be dropped rather than crash or abort
    /// the whole stream.
    @Test func parseSSEContent_malformedJSON_returnsNil() {
        #expect(MLXClient.parseSSEContent("data: {not json") == nil)
    }

    /// Only `data: `-prefixed lines are SSE payloads; a bare JSON body (e.g. an
    /// error response line) must not be mistaken for a token.
    @Test func parseSSEContent_lineWithoutDataPrefix_returnsNil() {
        let line = #"{"choices":[{"delta":{"content":"Hello"}}]}"#

        #expect(MLXClient.parseSSEContent(line) == nil)
    }

    /// The first chunk of a chat stream typically carries only the role; treating
    /// it as content would prepend a spurious empty token to the suggestion.
    @Test func parseSSEContent_roleOnlyDelta_returnsNil() {
        let line = #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#

        #expect(MLXClient.parseSSEContent(line) == nil)
    }

    /// Reloading/regenerating must pass the previous versions in the prompt so
    /// the local model generates a fresh variation instead of repeating itself.
    @Test func buildUserPrompt_includesPreviousVersionsOnRegenerate() {
        let initial = MLXClient.buildUserPrompt(text: "hello team", tone: .casual, avoidPrevious: [])
        #expect(!initial.contains("Do NOT repeat"))

        let regen = MLXClient.buildUserPrompt(
            text: "hello team",
            tone: .casual,
            avoidPrevious: ["Hey team!", "Hi everyone!"]
        )
        #expect(regen.contains("Do NOT repeat"))
        #expect(regen.contains("1. \"Hey team!\""))
        #expect(regen.contains("2. \"Hi everyone!\""))
    }

    /// Remembering the last used tone vs falling back to the configured default
    /// tone must follow the user's setting, and temporary version history must
    /// clear on dismiss.
    @MainActor
    @Test func viewModel_remembersLastToneAndClearsSessionVersionsOnDismiss() {
        let savedRemember = SuggestionsViewModel.rememberLastTone
        let savedDefault = SuggestionsViewModel.defaultTone
        let savedLast = SuggestionsViewModel.lastUsedTone
        defer {
            SuggestionsViewModel.rememberLastTone = savedRemember
            SuggestionsViewModel.defaultTone = savedDefault
            SuggestionsViewModel.lastUsedTone = savedLast
        }

        let vm = SuggestionsViewModel()
        SuggestionsViewModel.rememberLastTone = true
        SuggestionsViewModel.defaultTone = .fixAndPolish
        vm.selectTone(.casual)
        #expect(SuggestionsViewModel.lastUsedTone == .casual)
        #expect(SuggestionsViewModel.preferredInitialTone() == .casual)

        SuggestionsViewModel.rememberLastTone = false
        SuggestionsViewModel.defaultTone = .professional
        #expect(SuggestionsViewModel.preferredInitialTone() == .professional)

        let caret = CaretInfo(element: nil, text: "Thank you", range: CFRange(location: 0, length: 9), screenRect: .zero, isSelection: true)
        vm.presentWithSuggestion(caret, tone: .casual, suggestion: "Thanks!")
        #expect(vm.currentToneVersions == ["Thanks!"])
        vm.dismiss()
        #expect(vm.currentToneVersions.isEmpty)
    }

    /// WordDiff must mark only changed/deleted words in original and only
    /// added/fixed words in corrected, leaving shared words untouched.
    @Test func wordDiff_highlightsOnlyChangedTokens() {
        let (origSegs, corrSegs) = WordDiff.diff(
            original: "it should check whole input",
            corrected: "It should check the whole input."
        )

        let changedOrig = origSegs.filter(\.isChanged).map(\.text)
        let unchangedOrig = origSegs.filter { !$0.isChanged }.map(\.text).joined()
        #expect(changedOrig == ["it"])
        #expect(unchangedOrig.contains("should check whole input"))

        let changedCorr = corrSegs.filter(\.isChanged).map(\.text)
        #expect(changedCorr == ["It", "the", "."])
    }

    /// The Original is always editable. A suggestion made from the old text
    /// must not be applied after an edit (it would silently drop the edit);
    /// ready suggestions, e.g. picked from the hover list, apply directly.
    @MainActor
    @Test func viewModel_editedOriginalMakesSuggestionStale() {
        let vm = SuggestionsViewModel()
        let caret = CaretInfo(element: nil, text: "teh build is gren", range: CFRange(location: 0, length: 17),
                              screenRect: .zero, isSelection: true)
        vm.presentWithSuggestion(caret, tone: .fixAndPolish, suggestion: "The build is green.")
        #expect(!vm.isSuggestionStale)

        vm.originalText = "teh build is gren and deployed"
        #expect(vm.isSuggestionStale)

        vm.originalText = "teh build is gren"          // edited back: the suggestion fits again
        #expect(!vm.isSuggestionStale)
        vm.dismiss()
    }

    /// Going back to a tone that already has a version while another tone is
    /// still streaming must stop that stream. Otherwise its tokens append to
    /// (then overwrite) the shown version, the card reads it as ready, and
    /// Apply inserts the other tone's text.
    @MainActor
    @Test func viewModel_switchingToCachedToneStopsTheOtherStream() async {
        let vm = SuggestionsViewModel()
        var feed: AsyncThrowingStream<String, Error>.Continuation?
        vm.isEngineReachable = { true }
        vm.rewriteStream = { _, _, _ in AsyncThrowingStream { feed = $0 } }

        let caret = CaretInfo(element: nil, text: "teh build is gren", range: CFRange(location: 0, length: 17),
                              screenRect: .zero, isSelection: true)
        vm.presentWithSuggestion(caret, tone: .fixAndPolish, suggestion: "The build is green.")
        vm.selectTone(.professional)                                  // starts a Professional stream
        for _ in 0..<50 where feed == nil { await Task.yield() }
        #expect(feed != nil && vm.isLoading)

        vm.selectTone(.fixAndPolish)                                  // back to the cached version
        feed?.yield(" The build has passed.")
        feed?.finish()
        for _ in 0..<50 { await Task.yield() }

        #expect(vm.generatedText == "The build is green.")
        #expect(!vm.isLoading)
        #expect(vm.currentToneVersions == ["The build is green."])
        vm.dismiss()
    }

    /// Reopening the card empty while a rewrite streams must not let that
    /// rewrite fill the empty card or leave it spinning.
    @MainActor
    @Test func viewModel_presentingEmptyStopsTheStream() async {
        let vm = SuggestionsViewModel()
        var feed: AsyncThrowingStream<String, Error>.Continuation?
        vm.isEngineReachable = { true }
        vm.rewriteStream = { _, _, _ in AsyncThrowingStream { feed = $0 } }

        let caret = CaretInfo(element: nil, text: "teh build is gren", range: CFRange(location: 0, length: 17),
                              screenRect: .zero, isSelection: true)
        vm.presentForCaret(caret)
        for _ in 0..<50 where feed == nil { await Task.yield() }
        #expect(feed != nil)

        vm.presentEmpty()
        feed?.yield("The build is green.")
        feed?.finish()
        for _ in 0..<50 { await Task.yield() }

        #expect(vm.generatedText.isEmpty)
        #expect(!vm.isLoading)
        vm.dismiss()
    }

    /// Truncated SSE output (`finish_reason == "length"`) must be detected so a
    /// cut-off rewrite never overwrites a long selection or paragraph.
    @Test func isSSETruncated_detectsLengthFinishReason() {
        let truncated = #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#
        let normalStop = #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#
        let midStream = #"data: {"choices":[{"delta":{"content":"Hi"}}]}"#
        #expect(MLXClient.isSSETruncated(truncated))
        #expect(!MLXClient.isSSETruncated(normalStop))
        #expect(!MLXClient.isSSETruncated(midStream))
        #expect(!MLXClient.isSSETruncated("data: [DONE]"))
    }

    /// Token budget scales 1:1 with character count up to 2048 so CJK paragraphs
    /// within the 1500-unit cap never run out of output tokens.
    @Test func maxTokens_allowsDenseScriptsWithinCap() {
        let chinese1400 = String(repeating: "今", count: 1400)
        #expect(MLXClient.maxTokens(for: chinese1400) >= 1400)
        #expect(MLXClient.maxTokens(for: "short") == 350)
        #expect(MLXClient.maxTokens(for: String(repeating: "a", count: 5000)) == 2048)
        #expect(!MLXClient.shouldRecover(after: RewriteTruncated(), taskCancelled: false))
        #expect(!MLXClient.shouldRecover(after: ProtectedTextChanged(), taskCancelled: false))
    }

    // MARK: - Apple answers while our model wakes

    private struct Refused: Error {}

    /// Runs `relayUnlessEmpty` with a scripted producer; returns (result or error, tokens the user saw).
    private func relay(_ produce: @escaping @Sendable (AsyncThrowingStream<String, Error>.Continuation) async throws -> Bool)
        async -> (handled: Bool?, threw: Bool, seen: [String]) {
        let (out, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        var handled: Bool?
        var threw = false
        do { handled = try await MLXClient.relayUnlessEmpty(into: continuation, produce) } catch { threw = true }
        // Shows up only if the relay left the stream open: a rewrite that never
        // ends (the quick fix stuck "in flight" forever).
        continuation.yield("<still open>")
        continuation.finish()
        var seen: [String] = []
        do { for try await token in out { seen.append(token) } } catch {}
        return (handled, threw, seen)
    }

    /// While Gemma loads, Apple's model answers the rewrite. If Apple can't
    /// (unavailable, refusal, unsupported language) before its first word,
    /// nothing is shown and the rewrite falls back to waiting for Gemma.
    /// Once Apple has started, a failure ends the rewrite: appending Gemma's
    /// text to Apple's half answer would paste garbage into your document.
    @Test func appleWhileWaking_answersOrStepsAsideButNeverMixesModels() async {
        let answered = await relay { c in c.yield("Hello "); c.yield("there."); c.finish(); return true }
        #expect(answered.handled == true && answered.seen == ["Hello ", "there."], "answered, and the rewrite's stream is ended")

        // Not handled: the stream stays open for Gemma to answer into.
        let unavailable = await relay { _ in false }
        #expect(unavailable.handled == false && unavailable.seen == ["<still open>"], "falls through to Gemma")

        let refusedAtOnce = await relay { _ in throw Refused() }
        #expect(refusedAtOnce.handled == false && !refusedAtOnce.threw && refusedAtOnce.seen == ["<still open>"], "falls through to Gemma")

        let emptyAnswer = await relay { c in c.finish(); return true }
        #expect(emptyAnswer.handled == false && emptyAnswer.seen == ["<still open>"], "an empty answer isn't a rewrite: ask Gemma")

        // The caller ends the stream with the error.
        let refusedMidway = await relay { c in c.yield("Half an "); throw Refused() }
        #expect(refusedMidway.threw && refusedMidway.seen == ["Half an ", "<still open>"], "stops; Gemma's text is never appended")
    }
}
