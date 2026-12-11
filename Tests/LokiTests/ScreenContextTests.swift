import Foundation
import Testing
@testable import Loki

struct ScreenContextTests {

    /// Hints must be the words a recognizer gets wrong — names, products,
    /// acronyms, identifiers — not everyday words it already knows, or the
    /// list is noise and the useful terms get crowded out.
    @Test func vocabulary_keepsNamesAndJargon_dropsCommonWords() {
        let words = ScreenContext.vocabulary(from: """
            The PAPI deploy for Portcast is blocked. Sarah said the eta-web-app build on v2 failed.
            Reply to Sarah about PAPI before Friday. iPhone users see it too, thanks.
            """)
        for expected in ["PAPI", "Portcast", "Sarah", "iPhone"] {
            #expect(words.contains(expected), "missing \(expected)")
        }
        for noise in ["The", "Reply", "Friday", "deploy", "blocked", "thanks", "v2"] {
            #expect(!words.contains(noise), "should skip \(noise)")
        }
        // Repeated terms rank first: they're what this screen is about.
        #expect(Array(words.prefix(2)).sorted() == ["PAPI", "Sarah"])
    }

    @Test func vocabulary_respectsLimit() {
        let text = (1...300).map { "Name\($0)" }.joined(separator: " ")
        #expect(ScreenContext.vocabulary(from: text, limit: 100).count == 100)
    }

    @Test func screenContextKeepsShortAndCompoundTechnicalTerms() throws {
        let context = ScreenContext(appName: "Editor", windowTitle: nil,
                                    text: "The PR is ready. CI/CD will deploy it after the MR is merged.")
        let terms = context.vocabulary
        #expect(terms.contains("PR"))
        #expect(terms.contains("CI/CD"))
        #expect(terms.contains("MR"))
        #expect(!terms.contains("is"))
        let prompt = try #require(context.promptBlock)
        #expect(prompt.split(separator: "\n").contains { $0.hasPrefix("Names and terms on screen:") && $0.contains("CI/CD") })
    }

    /// The clean-up prompt must stay small: a 2B model slows and drifts with a
    /// long context, so the block is capped however much text the page has.
    @Test func promptBlock_isBoundedAndNamesThePlace() throws {
        let context = ScreenContext(appName: "Slack", windowTitle: "#eng-release",
                                    text: String(repeating: "Portcast ships the ETA build. ", count: 200))
        let block = try #require(context.promptBlock)
        #expect(block.contains("App: Slack — #eng-release"))
        #expect(block.contains("Portcast"))
        #expect(block.count < 1200)
        #expect(ScreenContext(appName: nil, windowTitle: nil, text: "").promptBlock == nil)
    }

    /// Screen text goes in fenced and labelled as reference, so the model
    /// spells from it instead of answering it; without it, nothing changes.
    @Test func buildUserPrompt_fencesScreenContextOnlyWhenGiven() {
        let with = MLXClient.buildUserPrompt(text: "tell sarah the papi deploy is done", tone: .fixAndPolish,
                                             screenContext: "Names and terms on screen: Sarah, PAPI")
        #expect(with.contains("<<<Names and terms on screen: Sarah, PAPI>>>"))
        #expect(with.contains("Do not answer"))
        #expect(with.hasSuffix("\"\"\"tell sarah the papi deploy is done\"\"\""))

        let without = MLXClient.buildUserPrompt(text: "tell sarah the papi deploy is done", tone: .fixAndPolish)
        #expect(!without.contains("<<<"))
    }

    @Test func codeAndPathTerms_extractsSidebarFoldersAndSlashPaths() {
        let screen = """
        composables
        useAppBarSearch.ts
        layers/70-air/utils/airBookmarksQuery.util.ts
        air_visibility
        """
        let context = ScreenContext(appName: "Chrome", windowTitle: "MR !1378", text: screen)
        let block = context.promptBlock ?? ""
        #expect(block.contains("composables"))
        #expect(block.contains("utils"))
        #expect(block.contains("air_visibility"))
    }
}
