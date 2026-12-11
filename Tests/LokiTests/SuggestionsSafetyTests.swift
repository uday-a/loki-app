import Foundation
import Testing
@testable import Loki

@MainActor
struct SuggestionsSafetyTests {
    // d2b74ca: never refuse over content. A rewrite that changes a number is
    // shown instead of an error, so the writer can still apply or dismiss it.
    @Test func aRewriteThatChangesTheAmountIsShownInsteadOfAnError() async throws {
        let vm = SuggestionsViewModel()
        let (stream, feed) = AsyncThrowingStream<String, Error>.makeStream()
        vm.isEngineReachable = { true }
        vm.rewriteStream = { _, _, _ in stream }
        vm.originalText = "i paid $48.75 already"
        vm.submitCustomText()
        feed.yield("I paid $49 already.")
        feed.finish()
        await waitUntil { !vm.isLoading }
        #expect(vm.errorMessage == nil)
        #expect(vm.generatedText == "I paid $49 already.")
        #expect(vm.canApply)
    }

    /// ISSUE-019: ⌘↩ pressed while the rewrite is still streaming used to be dropped,
    /// so Apply looked dead. It now waits and applies the finished rewrite, and
    /// never a partial or failed one.
    @Test func applyPressedWhileStreamingAppliesOnceTheRewriteIsReady() async throws {
        func card(_ text: String) -> (SuggestionsViewModel, AsyncThrowingStream<String, Error>.Continuation) {
            let vm = SuggestionsViewModel()
            let (stream, feed) = AsyncThrowingStream<String, Error>.makeStream()
            vm.isEngineReachable = { true }
            vm.rewriteStream = { _, _, _ in stream }
            vm.presentForCaret(CaretInfo(element: nil, text: text, range: CFRange(location: 0, length: text.utf16.count),
                                         screenRect: .zero, isSelection: true))
            return (vm, feed)
        }
        let (vm, feed) = card("i will send teh report today")
        var dismissed = false
        vm.onDismiss = { dismissed = true }
        feed.yield("I will send ")
        await waitUntil { !vm.generatedText.isEmpty }
        vm.requestApply()
        #expect(vm.appliesWhenReady && !dismissed, "nothing is applied while the rewrite is partial")
        feed.yield("the report today.")
        feed.finish()
        await waitUntil { dismissed }
        #expect(dismissed && !vm.appliesWhenReady)

        let (failing, failingFeed) = card("First sentence. Keep the second sentence.")
        var failingDismissed = false
        failing.onDismiss = { failingDismissed = true }
        failingFeed.yield("Partial.")
        await waitUntil { !failing.generatedText.isEmpty }
        failing.requestApply()
        failingFeed.finish(throwing: RewriteTruncated())
        await waitUntil { !failing.isLoading }
        #expect(!failingDismissed && !failing.appliesWhenReady && failing.errorMessage != nil)
    }

    /// A partial rewrite must never replace the whole selection, including when
    /// the user clicks Apply before streaming ends or after the stream fails.
    @Test func onlySuccessfulCompletedRewritesCanBeApplied() async throws {
        let vm = SuggestionsViewModel()
        let (stream, feed) = AsyncThrowingStream<String, Error>.makeStream()
        vm.isEngineReachable = { true }
        vm.rewriteStream = { _, _, _ in stream }
        let caret = CaretInfo(element: nil, text: "First sentence. Keep the second sentence.",
                              range: CFRange(location: 0, length: 41), screenRect: .zero, isSelection: true)
        vm.presentForCaret(caret)
        feed.yield("Partial.")
        await waitUntil { !vm.generatedText.isEmpty }
        try #require(!vm.generatedText.isEmpty && vm.isLoading)
        #expect(!vm.canApply)
        var dismissed = false
        vm.onDismiss = { dismissed = true }
        vm.applyReplacement()
        #expect(!dismissed, "blocked Apply must keep the target and stream intact")

        feed.finish(throwing: RewriteTruncated())
        await waitUntil { !vm.isLoading }
        try #require(vm.errorMessage != nil)
        #expect(vm.generatedText.isEmpty, "a failed answer must not be reused as a completed version")
        #expect(!vm.canApply)
        vm.applyReplacement()
        #expect(!dismissed)
        vm.dismiss()
    }

    @Test func completedAndCachedSuggestionsRemainApplicable() async throws {
        let savedTone = SuggestionsViewModel.lastUsedTone
        defer { SuggestionsViewModel.lastUsedTone = savedTone }
        let vm = SuggestionsViewModel()
        let (stream, feed) = AsyncThrowingStream<String, Error>.makeStream()
        vm.isEngineReachable = { true }
        vm.rewriteStream = { _, _, _ in stream }
        vm.originalText = "finish this"
        vm.submitCustomText()
        feed.yield("Complete.")
        feed.finish()
        await waitUntil { !vm.isLoading }
        #expect(vm.canApply)
        vm.originalText = "edited input"
        #expect(!vm.canApply, "a completed answer still belongs to the original input")

        let caret = CaretInfo(element: nil, text: "original", range: CFRange(location: 0, length: 8),
                              screenRect: .zero, isSelection: true)
        vm.presentWithSuggestion(caret, tone: .fixAndPolish, suggestion: "Ready.")
        #expect(vm.canApply)
        vm.dismiss()
    }

    @Test func echoedProofreadingShowsNoChangesWithoutAnApplicableVersion() async {
        let input = "The report is ready for review."
        let vm = SuggestionsViewModel()
        vm.isEngineReachable = { true }
        var calls = 0
        vm.rewriteStream = { _, _, _ in
            calls += 1
            return AsyncThrowingStream {
                $0.yield(input)
                $0.finish()
            }
        }
        vm.originalText = input
        vm.submitCustomText()
        await waitUntil { !vm.isLoading }

        #expect(calls == 1)
        #expect(vm.noChangesSuggested)
        #expect(vm.generatedText.isEmpty)
        #expect(vm.currentToneVersions.isEmpty)
        #expect(!vm.canApply)
        #expect(HoverSuggestionsModel.displayState(original: input, suggestion: input) == .unchanged)
        vm.originalText += " Another sentence."
        #expect(!vm.noChangesSuggested)
    }

    @Test func echoedToneRetriesOnceAndUsesTheAlternative() async {
        let input = "The report is ready for review."
        let alternative = "The report is ready for you to look over."
        let vm = SuggestionsViewModel()
        vm.isEngineReachable = { true }
        var attempts: [[String]] = []
        vm.rewriteStream = { _, _, excluded in
            attempts.append(excluded)
            return AsyncThrowingStream {
                $0.yield(excluded.isEmpty ? input : alternative)
                $0.finish()
            }
        }
        vm.originalText = input
        vm.currentTone = .casual
        vm.submitCustomText()
        await waitUntil { !vm.isLoading }

        #expect(attempts == [[], [input]])
        #expect(vm.generatedText == alternative)
        #expect(vm.currentToneVersions == [alternative])
        #expect(vm.canApply)
    }

    // Concise must come back shorter. Since d2b74ca a changed fact no longer
    // refuses the alternative: the writer sees it and decides.
    @Test func conciseEchoOnlyAcceptsAShorterAlternative() async throws {
        let input = "Send the $48.75 invoice by Friday."
        let longer = try await SuggestionsViewModel.retryWritingEcho(input, original: input, tone: .concise) { _ in
            "Please deliver the $48.75 invoice by Friday."
        }
        let changedAmount = try await SuggestionsViewModel.retryWritingEcho(input, original: input, tone: .concise) { _ in
            "Send $49 invoice by Friday."
        }
        #expect(longer == input)
        #expect(changedAmount == "Send $49 invoice by Friday.")
    }
}
