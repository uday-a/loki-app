import AppKit
import Testing
@testable import Loki

@MainActor
struct SlackRichDraftTests {
    @Test func correctingADateQualifierAfterALinkKeepsItMidSentence() async throws {
        let draft = try #require(SlackRichDraft(plainMarkup: "Please check https://example.com/review befor merging"))
        let result = try await draft.rewriting { $0 == "befor merging" ? "Before merging" : $0 } verify: { _ in }
        #expect(result == "Please check https://example.com/review before merging")
    }

    @Test(arguments: ["👩🏽‍💻", "e\u{301}", "עברית"])
    func duplicateMentionLabelsAndUnicodeKeepTheirIdentitiesWhenOnlyTheLastTypoIsEdited(prefix: String) throws {
        let text = "@Alex " + prefix + " nmae @Alex nmae"
        let ops: [[String: Any]] = [["insert": ["user": "U111"]], ["insert": " " + prefix + " nmae "],
                                    ["insert": ["user": "U222"]], ["insert": " nmae", "attributes": ["italic": true]]]
        let draft = try capture(ops, text: text)
        let range = (text as NSString).range(of: "nmae", options: .backwards)
        let edited = try #require(draft.replacingSpelling(in: range, with: "name"))
        #expect(edited == "@Alex " + prefix + " nmae @Alex name")
        let data = try #require(draft.payload(for: edited).flatMap(SlackRichDraft.deltaJSON))
        var expected = ops
        expected[3]["insert"] = " name"
        let actual = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        #expect(actual.isEqual(to: ["ops": expected]))
    }

    @Test func spellingPickerKeepsTheChosenOccurrenceAndBothNativeMentions() throws {
        let text = "@Stephen Djohan @Manish 🙂 editdo editdo doNotTouch"
        let leading: [[String: Any]] = [["insert": ["user": "U111"]], ["insert": " "], ["insert": ["user": "U222"]]]
        let ops = leading + [["insert": " 🙂 editdo editdo ", "attributes": ["underline": true]],
                             ["insert": "doNotTouch", "attributes": ["code": true]]]
        let draft = try capture(ops, text: text)
        let choices = SpellingSuggestions.choices(in: text, editable: draft.spellingRanges, language: "en_US")
        #expect(choices.map(\.word) == ["editdo", "editdo"])
        let choice = try #require(choices.last)
        #expect(choice.range == (text as NSString).range(of: "editdo", options: .backwards))
        let guesses = NSSpellChecker.shared.guesses(forWordRange: choice.range, in: text, language: "en_US", inSpellDocumentWithTag: 0)
        #expect(choice.alternatives == guesses)
        #expect(choice.alternatives.count > 1)
        for spelling in choice.alternatives {
            let result = try #require(draft.replacingSpelling(in: choice.range, with: spelling))
            #expect(result == "@Stephen Djohan @Manish 🙂 editdo \(spelling) doNotTouch")
            let json = try #require(draft.payload(for: result).flatMap(SlackRichDraft.deltaJSON))
            var expected = ops
            expected[3]["insert"] = " 🙂 editdo \(spelling) "
            let actual = try #require(JSONSerialization.jsonObject(with: json) as? NSDictionary)
            #expect(actual.isEqual(to: ["ops": expected]))
        }
        #expect(draft.replacingSpelling(in: (text as NSString).range(of: "@Manish"), with: "other") == nil)
    }

    @Test func inlineSpellingSkipsMarkupAndKnownVocabulary() {
        let text = "@Manish \u{60}editdo\u{60} https://example.org/editdo editdo"
        let editable = GenericTextParser.proseRanges(in: text)
        let choices = SpellingSuggestions.choices(in: text, editable: editable, language: "en_US")
        #expect(choices.map(\.range) == [(text as NSString).range(of: "editdo", options: .backwards)])
        #expect(SpellingSuggestions.choices(in: text, editable: editable, vocabulary: ["editdo"], language: "en_US").isEmpty)
    }

    @Test func spellingPickerDoesNotRelocateAChangedCaptureToAnotherOccurrence() {
        let caret = CaretInfo(element: nil, text: "editdo", range: CFRange(location: 0, length: 6),
                              screenRect: .zero, isSelection: true)
        #expect(SpellingSuggestions(target: caret, fieldValue: "edited editdo") == nil)
    }
    @Test func transposedLettersOfferNameWithoutChangingTheRestOfTheDraft() throws {
        let text = "my nmae is uday"
        let choices = SpellingSuggestions.choices(in: text, editable: GenericTextParser.proseRanges(in: text), language: "en_US")
        let choice = try #require(choices.first { $0.word == "nmae" })
        #expect(choice.alternatives.contains("name"))
        #expect((text as NSString).replacingCharacters(in: choice.range, with: "name") == "my name is uday")
    }

    @Test func missingLetterAfterAMentionAndInlineCodeOffersADictionaryCorrection() throws {
        let text = "@Stephen Djohan My Name is dau it constpation "
        let ops: [[String: Any]] = [["insert": ["user": "U111"]], ["insert": " My Name is "],
                                     ["insert": "dau", "attributes": ["code": true]], ["insert": " it constpation "]]
        let draft = try capture(ops, text: text)
        for language in ["en_US", "en_GB"] {
            let choices = SpellingSuggestions.choices(in: text, editable: draft.spellingRanges, language: language)
            #expect(choices.map(\.word) == ["constpation"])
            let choice = try #require(choices.first)
            #expect(choice.alternatives.contains("constipation"))
            #expect(draft.replacingSpelling(in: choice.range, with: "constipation") ==
                    "@Stephen Djohan My Name is dau it constipation ")
            #expect(SpellingSuggestions.choices(in: text, editable: draft.spellingRanges,
                                                vocabulary: ["constpation"], language: language).isEmpty)
            let title = "Constpation"
            let firstWord = SpellingSuggestions.choices(in: title, editable: [NSRange(title.startIndex..., in: title)],
                                                       language: language)
            #expect(firstWord.first?.alternatives.contains("Constipation") == true)
        }
    }

    @Test func contextualChoicesNeedAnUnambiguousWholeWord() throws {
        let json = #"{"word":"achieve","alternatives":["finish","complete","finish","@all"],"reason":"These verbs fit an update."}"#
        let choice = try #require(MLXClient.decodeWordChoice(json, in: "We’ll achieve this update by tomorrow morning."))
        #expect(choice.alternatives == ["finish", "complete"])
        #expect(MLXClient.decodeWordChoice(json, in: "overachieve") == nil)
        #expect(MLXClient.decodeWordChoice(json, in: "achieve or achieve") == nil)
        let screen = CGRect(x: -800, y: 0, width: 800, height: 600)
        let word = CGRect(x: -45, y: 8, width: 34, height: 18)
        let size = CGSize(width: 280, height: 110)
        let frame = CGRect(origin: InlineWordSuggestions.origin(for: word, size: size, screen: screen), size: size)
        #expect(screen.contains(frame))
        #expect(frame.minY > word.maxY)
    }

    @Test func plainClipboardCanProveOneWordInsideTheRunAfterTwoMentions() {
        let leaf = " check nmae and nmae here"
        let text = "@Stephen Djohan @Manish" + leaf
        let second = (text as NSString).range(of: "nmae", options: .backwards)
        #expect(AccessibilityService.slackRun(leaf, in: text, contains: second))
        #expect(!AccessibilityService.slackRun(leaf, in: text, contains: (text as NSString).range(of: "@Manish")))
        // A leaf label alone cannot identify a sibling with the same label.
        #expect(!AccessibilityService.slackRun("nmae", in: text, contains: second))
        let emoji = "🙂  nmae"
        let multiline = text + "\n" + emoji
        #expect(AccessibilityService.slackRun(emoji, in: multiline, contains: (multiline as NSString).range(of: "nmae", options: .backwards)))
    }

    @Test func wordPasteCarriesBothClipboardTypesWithoutInsertingAnAdjacentBlockOrEmbed() throws {
        let word = "nmae"
        let copied = SlackRichDraft.encode(#"{"ops":[{"insert":"nmae","attributes":{"underline":true}},{"insert":"\n","attributes":{"list":"bullet"}}]}"#)
        let draft = try #require(SlackRichDraft.wordFragment(copied, matching: word))
        let preview = try #require(draft.replacingSpelling(in: NSRange(location: 0, length: 4), with: "name"))
        let native = try #require(draft.payload(for: preview))
        let item = try #require(SlackRichDraft.pasteboardItem(for: preview, native: native))
        #expect(item.string(forType: .string) == "name")
        let expected = SlackRichDraft.encode(#"{"ops":[{"insert":"name","attributes":{"underline":true}}]}"#)
        let rich = try #require(item.data(forType: SlackRichDraft.pasteboardType))
        #expect(SlackRichDraft.sameOperations(expected, rich))
        #expect(SlackRichDraft.sameOperations(copied, SlackRichDraft.encode(#"{"ops":[{"insert":"nmae","attributes":{"underline":true}}]}"#), word: word))
        for json in [
            #"{"ops":[{"insert":{"user":"U111"}},{"insert":"nmae"}]}"#,
            #"{"ops":[{"insert":"nmae"},{"insert":"\n","attributes":{"code-block":true}}]}"#,
            #"{"ops":[{"insert":"nmae extra"}]}"#
        ] { #expect(SlackRichDraft.wordFragment(SlackRichDraft.encode(json), matching: word) == nil) }
    }

    @Test func htmlOnlyWordCopyKeepsInlineStylesAndRefusesSlackObjects() {
        let html = "<!--StartFragment--><strong><u>constpation</u></strong><!--EndFragment-->"
        #expect(SlackTextParser.replacingHTMLWord("constpation", with: "constipation", in: html) ==
                "<strong><u>constipation</u></strong>")
        for fragment in ["<code>constpation</code>", "<a href='someone'>constpation</a>",
                         "<span data-user-id='U111'>constpation</span>",
                         "<b>const</b><i>pation</i>", "<b>constpation elsewhere</b>",
                         "<span style='font-family:monospace'>constpation</span>"] {
            #expect(SlackTextParser.replacingHTMLWord("constpation", with: "constipation", in: fragment) == nil)
        }
    }

    @Test func quickFixCanRecoverClearTyposInSeparateStyles() throws {
        let text = "@Stephen Djohan My nmae is dau it constpation"
        let ops: [[String: Any]] = [["insert": ["user": "U111"]], ["insert": " "],
                                     ["insert": "My "], ["insert": "nmae", "attributes": ["italic": true]], ["insert": " is "],
                                     ["insert": "dau", "attributes": ["code": true]], ["insert": " it "],
                                     ["insert": "constpation", "attributes": ["bold": true]]]
        var target = CaretInfo(element: nil, text: text, range: CFRange(location: 0, length: text.utf16.count),
                               screenRect: .zero, isSelection: false)
        target.writingDraft = try capture(ops, text: text)
        let corrections = SpellingSuggestions.automaticCorrections(in: target, language: "en", vocabulary: [])
        #expect(corrections.map { $0.0.range } == ["nmae", "constpation"].map { (text as NSString).range(of: $0) })
        #expect(corrections.map { $0.1 } == ["name", "constipation"])
        #expect(SpellingSuggestions.automaticCorrections(in: target, language: "en", vocabulary: ["constpation", "nmae"]).isEmpty)
        #expect(SpellingSuggestions.automaticCorrections(in: target, language: "fr", vocabulary: []).isEmpty)
    }

    private func capture(_ ops: [[String: Any]], text: String) throws -> SlackRichDraft {
        let data = try JSONSerialization.data(withJSONObject: ["ops": ops])
        return try #require(SlackRichDraft(data: SlackRichDraft.encode(String(decoding: data, as: UTF8.self)), original: text))
    }

    @Test func aRewriteChangesOnlyProseAndKeepsBothMentionIdentitiesAndStyles() async throws {
        let first = ["insert": ["user": "U111"]]
        let second = ["insert": ["user": "U222"]]
        let ops: [[String: Any]] = [
            ["insert": "pleese ", "attributes": ["bold": true]], first, ["insert": " "], second,
            ["insert": " chek it", "attributes": ["italic": true, "underline": true]],
            ["insert": "\n", "attributes": ["blockquote": true]],
            ["insert": "x = 4", "attributes": ["code": true]]
        ]
        let draft = try capture(ops, text: "pleese @Jordan Lee @Avery chek it\nx = 4")
        let edited = try await draft.rewriting { text in
            if text == "pleese" { return "please" }
            #expect(text == "chek it")
            return "check it"
        } verify: { _ in }
        #expect(edited == "please @Jordan Lee @Avery check it\nx = 4")
        let payload = try #require(draft.payload(for: edited))
        let data = try #require(SlackRichDraft.deltaJSON(in: payload))
        let decoded = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var expected = ops
        expected[0]["insert"] = "please "
        expected[4]["insert"] = " check it"
        #expect(NSDictionary(dictionary: decoded).isEqual(to: ["ops": expected]))
        #expect(draft.payload(for: edited + "!") == nil)
    }

    @Test func twoThousandEditorCombinationsPreserveNativeOperations() async throws {
        let styles: [[String: Any]] = [[:], ["bold": true], ["italic": true], ["underline": true],
            ["strike": true], ["bold": true, "italic": true], ["color": "#123456"], ["background": "#ffff00"],
            ["underline": true, "bold": true], ["italic": true, "strike": true]]
        let blocks: [[String: Any]] = [[:], ["blockquote": true], ["list": "bullet"],
                                        ["list": "ordered"], ["list": "bullet", "indent": 2]]
        let gaps = [" ", "  ", "\n", "\n\n", " - "]
        for style in styles {
            for block in blocks {
                for gap in gaps {
                    for mask in 0..<8 {
                        var ops: [[String: Any]] = []
                        var visible = ""
                        var expectedText = ""
                        func append(_ op: [String: Any], text: String, corrected: String? = nil) {
                            ops.append(op)
                            visible += text
                            expectedText += corrected ?? text
                        }
                        if mask & 1 != 0 {
                            append(["insert": ["user": "U1"]], text: "@Jordan Lee")
                            append(["insert": gap], text: gap)
                        }
                        let editable = ops.count
                        append(["insert": "chek this", "attributes": style], text: "chek this", corrected: "check this")
                        if mask & 2 != 0 {
                            append(["insert": gap], text: gap)
                            append(["insert": ["user": "U2"]], text: "@Avery")
                        }
                        append(["insert": "\n", "attributes": block], text: "\n")
                        if mask & 4 != 0 {
                            append(["insert": "const x", "attributes": ["code": true]], text: "const x")
                        }
                        let draft = try capture(ops, text: visible)
                        let result = try await draft.rewriting { $0 == "chek this" ? "check this" : $0 } verify: { _ in }
                        #expect(result == expectedText)
                        let data = try #require(draft.payload(for: result).flatMap(SlackRichDraft.deltaJSON))
                        let decoded = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
                        ops[editable]["insert"] = "check this"
                        #expect(decoded.isEqual(to: ["ops": ops]))
                    }
                }
            }
        }
    }

    @Test func failedVerificationCannotProduceAPastePayload() async throws {
        let draft = try capture([["insert": "recieve", "attributes": ["bold": true]]], text: "recieve")
        await #expect(throws: WritingOutputRejected.self) {
            _ = try await draft.rewriting { _ in "receive" } verify: { _ in throw WritingOutputRejected.meaning }
        }
        #expect(draft.payload(for: "receive") == nil)
    }

    @Test func blockCodeAcrossStyleBoundariesIsNeverGivenToTheModel() async throws {
        let ops: [[String: Any]] = [
            ["insert": "let "], ["insert": "x", "attributes": ["bold": true]], ["insert": " = 1"],
            ["insert": "\n", "attributes": ["code-block": true]], ["insert": "pleese check"]
        ]
        let draft = try capture(ops, text: "let x = 1\npleese check")
        let edited = try await draft.rewriting { prose in
            #expect(prose == "pleese check")
            return "please check"
        } verify: { _ in }
        #expect(edited == "let x = 1\nplease check")
    }

    @Test func truncatedClipboardAndMismatchedTextAreRefused() throws {
        let data = SlackRichDraft.encode(#"{"ops":[{"insert":"café","attributes":{"bold":true}}]}"#)
        for length in 0..<data.count {
            #expect(SlackRichDraft.deltaJSON(in: data.prefix(length)) == nil)
        }
        #expect(SlackRichDraft(data: data, original: "changed") == nil)
        #expect(SlackRichDraft(data: data, original: "café") != nil)
    }

    @Test func twoLeadingMentionLabelsAreOutsideThePlainReplacementRange() throws {
        for prefix in ["@Aniket @Manish ", "@Stephen Djohan @Manish ", "@Jordan Lee  @Avery\u{a0}"] {
            let draft = prefix + "check this tst editdo"
            let tail = try #require(SlackTextParser.slackProseAfterLeadingMentions(draft))
            #expect((draft as NSString).substring(with: tail) == "check this tst editdo")
        }
        #expect(SlackTextParser.slackProseAfterLeadingMentions("@Jordan @Avery") == nil)
    }

    @Test func identicalDisplayTextCannotStandInForAnOriginalSlackObject() {
        let original = SlackRichDraft.encode(#"{"ops":[{"insert":{"user":"U1"}},{"insert":{"user":"U2"}},{"insert":"check","attributes":{"underline":true}}]}"#)
        let same = SlackRichDraft.encode(#"{"ops":[{"insert":{"user":"U1"}},{"insert":{"user":"U2"}},{"attributes":{"underline":true},"insert":"check"}]}"#)
        let flattened = SlackRichDraft.encode(#"{"ops":[{"insert":"@Jordan @Avery check"}]}"#)
        let other = SlackRichDraft.encode(#"{"ops":[{"insert":{"user":"U3"}},{"insert":{"user":"U2"}},{"insert":"check","attributes":{"underline":true}}]}"#)
        #expect(SlackRichDraft.sameOperations(original, same))
        #expect(!SlackRichDraft.sameOperations(original, flattened))
        #expect(!SlackRichDraft.sameOperations(original, other))
    }

    @Test func theDestinationOfAShareIsOutsideTheEditableFragment() async throws {
        let input = "pls share the file in #review"
        let draft = try capture([["insert": input]], text: input)
        let result = try await draft.rewriting { text in
            #expect(text == "pls share the file")
            return "Please share the file."
        } verify: { _ in }
        #expect(result == "Please share the file in #review")
        #expect(!WritingMeaning.preservesExplicitFacts("wait for approval", in: "Skip approval."))
    }

    @Test func slackAndMarkdownSyntaxSurroundingEditableProseSurvivesExactly() async throws {
        // Replace only "chek"; an opaque token containing the same typo is
        // deliberately left alone. Each case runs as native and literal text.
        let cases: [(String, String)] = [
            ("*chek* _chek_ ~chek~", "*check* _check_ ~check~"),
            ("@avery — chek · “chek” • chek … chek", "@avery — check · “chek” • check … check"),
            ("**chek** __chek__ ~~chek~~ ***chek***", "**check** __check__ ~~check~~ ***check***"),
            ("# chek\n\n>chek\n>> chek\n>>> chek", "# check\n\n>check\n>> check\n>>> check"),
            ("- [x] chek  \r\n   2. chek\n\n+ chek", "- [x] check  \r\n   2. check\n\n+ check"),
            ("chek <@U123> <#C123|chek> <!subteam^S123|chek> <!here> <!channel> <!everyone>",
             "check <@U123> <#C123|chek> <!subteam^S123|chek> <!here> <!channel> <!everyone>"),
            ("chek <!date^123^{date_short} at {time}^https://example.org/chek|chek>",
             "check <!date^123^{date_short} at {time}^https://example.org/chek|chek>"),
            ("chek :chek: 👍🏽 👩‍💻 &amp; &lt; &gt;", "check :chek: 👍🏽 👩‍💻 &amp; &lt; &gt;"),
            ("chek <mailto:chek@example.org|chek> <https://example.org/chek|chek>",
             "check <mailto:chek@example.org|chek> <https://example.org/chek|chek>"),
            ("[chek](https://example.org/chek) ![chek](img/chek.png) [chek][chek]\n[chek]: https://example.org/chek",
             "[check](https://example.org/chek) ![check](img/chek.png) [check][chek]\n[chek]: https://example.org/chek"),
            ("chek \u{60}chek\u{60} \u{60}\u{60}chek \u{60} chek\u{60}\u{60}", "check \u{60}chek\u{60} \u{60}\u{60}chek \u{60} chek\u{60}\u{60}"),
            ("~~~swift\nchek\n~~~\nchek\n    chek\n---", "~~~swift\nchek\n~~~\ncheck\n    chek\n---"),
            ("```chek\nchek```\nchek", "```chek\nchek```\ncheck"),
            ("```chek``` chek", "```chek``` check"),
            ("| chek | chek |\n| :--- | ---: |\n| chek | chek |", "| check | check |\n| :--- | ---: |\n| check | check |"),
            (#"chek \* &amp; <u>chek</u>"#, #"check \* &amp; <u>check</u>"#)
        ]
        for (input, expected) in cases {
            let native = try capture([["insert": input, "attributes": ["bold": true]]], text: input)
            let literal = try #require(SlackRichDraft(plainMarkup: input))
            for draft in [native, literal] {
                let value = try await draft.rewriting { $0.replacingOccurrences(of: "chek", with: "check") } verify: { _ in }
                #expect(value == expected)
            }
        }
    }
}
