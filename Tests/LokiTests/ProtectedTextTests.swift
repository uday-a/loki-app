import Foundation
import Testing
@testable import Loki

/// Links, emails, mentions, channels and code must reach the user exactly as
/// typed: a "fixed" URL breaks, a rewritten @mention stops notifying, and a
/// corrected variable name breaks the code. The model never sees them.
struct ProtectedTextTests {
    @Test func slackMentionsAndLabelsMustSurviveAsWholeTokens() {
        let source = "@Jordan Lee @Avery chek <https://example.com/a|open file> <!here>"
        #expect(ProtectedText.mask(source).spans == [
            "@Jordan Lee", "@Avery", "<https://example.com/a|open file>", "<!here>"
        ])
        #expect(ProtectedText.preserves(original: source, result: source.replacingOccurrences(of: "chek", with: "check")))
        #expect(!ProtectedText.preserves(original: source, result: source.replacingOccurrences(of: "Jordan Lee", with: "Jordan Li")))
        #expect(!ProtectedText.preserves(original: "Check https://example.com/a.", result: "Check https://example.com/a/new."))
        #expect(!ProtectedText.preserves(original: "Check with @avery.", result: "Check with @avery2."))
    }


    @Test func writingCanKeepNumericFactsInTheirOriginalForm() {
        let text = "We have 3 places and $12.50 in P0s. See `build42`."
        let masked = ProtectedText.mask(text, preserveNumbers: true)

        #expect(masked.text == "We have ⟦1⟧ places and ⟦2⟧ in P0s. See ⟦3⟧.")
        #expect(ProtectedText.unmask("There are ⟦1⟧ places and ⟦2⟧ in P0s. See ⟦3⟧.", spans: masked.spans)
                == "There are 3 places and $12.50 in P0s. See `build42`.")
        #expect(ProtectedText.unmask("There are three places and ⟦2⟧ in P0s. See ⟦3⟧.", spans: masked.spans) == nil)
    }

    @Test func mask_hidesEveryProtectedKind() {
        let text = "hey @sarah, see https://docs.example.com/q4?x=1 or mail ops@example.com in #eng-release. run `npm i -g loki` and:\n```\nlet teh = 1\n```"
        let masked = ProtectedText.mask(text)
        #expect(masked.spans == ["@sarah", "https://docs.example.com/q4?x=1", "ops@example.com", "#eng-release",
                                 "`npm i -g loki`", "```\nlet teh = 1\n```"])
        #expect(masked.text == "hey ⟦1⟧, see ⟦2⟧ or mail ⟦3⟧ in ⟦4⟧. run ⟦5⟧ and:\n⟦6⟧")
        // Nothing the model could misspell survives in what it sees.
        for span in masked.spans { #expect(!masked.text.contains(span)) }
    }

    /// Trailing punctuation after a link is prose, not part of the URL.
    @Test func mask_urlStopsBeforeTrailingPunctuation() {
        #expect(ProtectedText.mask("see https://a.io/x. thanks").spans == ["https://a.io/x"])
        #expect(ProtectedText.mask("(https://a.io/x)").spans == ["https://a.io/x"])
    }

    /// Code wins over what's inside it: a URL in a code block stays in the block.
    @Test func mask_codeBlockSwallowsInnerLinks() {
        let masked = ProtectedText.mask("```\ncurl https://api.io/v1\n```")
        #expect(masked.spans == ["```\ncurl https://api.io/v1\n```"])
    }

    /// Bare code identifiers in prose: the model dropped `system_deleted` from
    /// "only filtered system_deleted by default", silently changing the meaning.
    @Test func mask_hidesSnakeAndCamelCaseIdentifiers() {
        #expect(ProtectedText.mask("only filtered system_deleted by default").spans == ["system_deleted"])
        #expect(ProtectedText.mask("why call fetchUser here").spans == ["fetchUser"])
        #expect(ProtectedText.mask("don't drop _this_ or a lone word_").spans.isEmpty)
    }

    /// Plain prose is untouched (no placeholders, no work).
    @Test func mask_plainTextIsUnchanged() {
        let masked = ProtectedText.mask("teh deploy is done and we shiped it")
        #expect(masked.spans.isEmpty && masked.text == "teh deploy is done and we shiped it")
    }

    @Test func unmask_restoresOriginalsEvenIfReordered() {
        let spans = ["@sarah", "https://a.io/x"]
        #expect(ProtectedText.unmask("Hi ⟦1⟧, see ⟦2⟧.", spans: spans) == "Hi @sarah, see https://a.io/x.")
        #expect(ProtectedText.unmask("See ⟦2⟧, ⟦1⟧.", spans: spans) == "See https://a.io/x, @sarah.")
        #expect(ProtectedText.unmask("Hi ⟦ 1 ⟧, see ⟦2⟧.", spans: spans) == "Hi @sarah, see https://a.io/x.")  // spacing tolerated
    }

    /// The verification: if the model dropped, duplicated, invented or broke a
    /// placeholder, protected text didn't survive — refuse, never paste.
    @Test func unmask_refusesAnyChangeToProtectedText() {
        let spans = ["@sarah", "https://a.io/x"]
        #expect(ProtectedText.unmask("Hi Sarah, see ⟦2⟧.", spans: spans) == nil)           // dropped
        #expect(ProtectedText.unmask("Hi ⟦1⟧ ⟦1⟧, see ⟦2⟧.", spans: spans) == nil)         // repeated
        #expect(ProtectedText.unmask("Hi ⟦1⟧, see ⟦2⟧ and ⟦3⟧.", spans: spans) == nil)     // invented
        #expect(ProtectedText.unmask("Hi ⟦1⟧, see ⟦2", spans: spans) == nil)              // half-written
        #expect(ProtectedText.unmask("anything", spans: []) == "anything")
    }

    @Test func preserves_requiresEverySpanVerbatim() {
        let original = "ping @sarah about `teh_var` at https://a.io"
        #expect(ProtectedText.preserves(original: original, result: "Ping @sarah about `teh_var` at https://a.io."))
        #expect(!ProtectedText.preserves(original: original, result: "Ping @sarah about `the_var` at https://a.io."))
        #expect(!ProtectedText.preserves(original: original, result: "Ping Sarah about `teh_var` at https://a.io."))
    }

    /// Streaming never shows a placeholder: the card displays the real link as
    /// it arrives, and a half-received "⟦2" is held back until it completes.
    @Test func streamRestorer_showsOriginalsLiveAndHoldsPartials() {
        let original = "see https://a.io/x ok"
        let masked = ProtectedText.mask(original)
        var restorer = ProtectedText.StreamRestorer(original: original, spans: masked.spans)
        var shown = ""
        for token in ["See ", "⟦", "1", "⟧", " okay."] {
            let delta = restorer.append(token)
            #expect(!delta.contains("⟦") && !delta.contains("⟧"))
            shown += delta
        }
        shown += restorer.finish() ?? "<refused>"
        #expect(shown == "See https://a.io/x okay.")
    }

    @Test func streamRestorer_refusesAtTheEndIfAPlaceholderWentMissing() {
        let original = "ask @sarah"
        var restorer = ProtectedText.StreamRestorer(original: original, spans: ProtectedText.mask(original).spans)
        _ = restorer.append("Ask Sarah.")
        #expect(restorer.finish() == nil)
    }

    /// The sanitizer drops Markdown escapes the model adds, but never inside
    /// code, where a backslash is real.
    @MainActor @Test func sanitizer_keepsBackslashesInsideCode() {
        #expect(SuggestionsViewModel.sanitizedGeneratedText(#"Set `a\_b` then fix reference\_date"#)
                == #"Set `a\_b` then fix reference_date"#)
    }

    /// Grapheme clusters split across streamed tokens (Hindi matras, ZWJ emoji,
    /// combining accents, CRLF, skin tones, regional indicator flags) must not
    /// drop characters when `StreamRestorer` diffs emitted prefixes.
    @Test func streamRestorer_preservesSplitGraphemeClusters() {
        let cases: [([String], String)] = [
            (["⟦1⟧ नमस्", "ते दोस्त", "ो"], "@bob नमस्ते दोस्तो"),
            (["Hi ⟦1⟧ 👨", "\u{200D}💻", " done"], "Hi @bob 👨‍💻 done"),
            (["⟦1⟧ cafe", "\u{0301}"], "@bob cafe\u{0301}"),
            (["⟦1⟧.\r", "\nok"], "@bob.\r\nok"),
            (["⟦1⟧ 👍", "🏽"], "@bob 👍🏽"),
            (["⟦1⟧ 🇺", "🇸"], "@bob 🇺🇸"),
        ]
        for (tokens, expected) in cases {
            var restorer = ProtectedText.StreamRestorer(original: "@bob नमस्ते", spans: ["@bob"])
            var out = ""
            for token in tokens {
                out += restorer.append(token)
            }
            out += restorer.finish() ?? "<nil>"
            #expect(out == expected)
        }
    }

    /// AppleOnDeviceProvider's cumulative snapshot diff must also slice on
    /// Unicode scalar boundaries so split Hindi/emoji clusters never duplicate.
    @Test func appleProvider_snapshotDelta_handlesSplitGraphemeClusters() {
        var emitted = ""
        var out = ""
        for snap in ["Hi नमस्", "Hi नमस्ते दोस्त", "Hi नमस्ते दोस्तो"] {
            if let d = AppleOnDeviceProvider.snapshotDelta(current: snap, emitted: emitted) {
                emitted = snap
                out += d
            }
        }
        #expect(out == "Hi नमस्ते दोस्तो")
    }

    /// ISSUE-024: a Wikipedia link's own ")" is part of the link, or the model
    /// could drop it and the rewrite would break the link.
    @Test func url_keepsBalancedClosingBracket() {
        #expect(ProtectedText.mask("see https://en.wikipedia.org/wiki/Swift_(programming_language).").spans
                == ["https://en.wikipedia.org/wiki/Swift_(programming_language)"])
        #expect(ProtectedText.mask("(docs at https://a.io/x)").spans == ["https://a.io/x"])
    }
}
