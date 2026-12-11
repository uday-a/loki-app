import Foundation
import Testing
@testable import Loki

struct PersonalizationProfileTests {
    private let profile = PersonalizationProfile(
        vocabulary: [" ExampleKit ", "EXAMPLEKIT", " ", "DemoUI"],
        writing: "Keep internal replies direct.",
        voice: "Keep the speaker's conversational phrasing."
    )

    @Test func proofreadingGetsTerminologyWithoutRestylingTheDraft() {
        let client = MLXClient()
        let correction = client.rewriteSystemPrompt(personalization: .writing, tone: .fixAndPolish, profile: profile)
        let rewrite = client.rewriteSystemPrompt(personalization: .writing, tone: .casual, profile: profile)

        #expect(correction.contains("ExampleKit, DemoUI"))
        #expect(!correction.contains("Keep internal replies direct."))
        #expect(rewrite.contains("Keep internal replies direct."))
        #expect(!rewrite.contains("Keep the speaker's conversational phrasing."))
    }

    @Test func voiceCleanupGetsItsOwnInstructionsAndLeavesUnrelatedRequestsAlone() {
        let client = MLXClient()
        let baseline = client.rewriteSystemPrompt(personalization: nil, tone: .casual, profile: profile)
        let voice = client.rewriteSystemPrompt(personalization: .voice, tone: .casual, profile: profile)
        let remote = MLXClient(endpoint: URL(string: "https://example.com/v1/chat/completions")!)

        #expect(voice.contains("ExampleKit, DemoUI"))
        #expect(voice.contains("Keep the speaker's conversational phrasing."))
        #expect(!voice.contains("Keep internal replies direct."))
        #expect(!baseline.contains("ExampleKit"))
        #expect(remote.rewriteSystemPrompt(personalization: .voice, tone: .casual, profile: profile) == baseline)
        #expect(client.rewriteSystemPrompt(personalization: .voice, tone: .casual, profile: nil) == baseline)
    }

    @Test func vocabularyWorksWithoutScreenContextAndKeepsScreenHints() {
        #expect(profile.recognitionVocabulary() == ["ExampleKit", "DemoUI"])
        #expect(profile.recognitionVocabulary(screenTerms: ["ExampleDB", "examplekit"]) ==
                ["ExampleKit", "DemoUI", "ExampleDB"])
        let manyScreenTerms = (1...100).map { "screen-term-\($0)" }
        let combined = profile.recognitionVocabulary(screenTerms: manyScreenTerms)
        #expect(combined.count == 100)
        #expect(combined.prefix(3) == ["ExampleKit", "DemoUI", "screen-term-1"])
    }

    @Test func correctlySpelledWorkTermsSurviveButMisspellingsStayEditable() {
        let profile = PersonalizationProfile(vocabulary: ["NORTHAPI", "NORTH-API", "ExampleDB", "ExampleDB Cloud", "prod"],
                                             writing: nil, voice: nil)
        let original = "Check NORTHAPI on ExampleDB Cloud before prod. I typed exampledb and NORTHAPIv2."
        let masked = ProtectedText.mask(original, literalTerms: profile.protectedTerms)

        #expect(masked.spans == ["NORTHAPI", "ExampleDB Cloud"])
        #expect(masked.text == "Check ⟦1⟧ on ⟦2⟧ before prod. I typed exampledb and NORTHAPIv2.")
        #expect(ProtectedText.unmask(masked.text, spans: masked.spans) == original)
    }

    @Test func confirmedPhrasingRequiresRelevantScreenContext() throws {
        let data = Data(#"""
        {"contextualReplacements":[{
            "heard":"The changes were murch. The build pea line runs tonight. Who checks it?",
            "replacement":"The changes were merged. The build pipeline runs tonight. Who checks it?",
            "contextTerms":["awaiting merge", " "],
            "preserveTerms":["pipeline", "tonight"]
        }]}
        """#.utf8)
        let profile = try JSONDecoder().decode(PersonalizationProfile.self, from: data)
        let draft = "The changes were murch. The build pea line runs tonight. Who checks it?"
        let context = ScreenContext(appName: "Editor", windowTitle: nil, text: "The release is AWAITING MERGE.")

        let correction = try #require(profile.confirmedCorrection(for: draft, screenContext: context.promptBlock))
        #expect(correction.replacement ==
                "The changes were merged. The build pipeline runs tonight. Who checks it?")
        #expect(correction.preserveTerms == ["pipeline", "tonight"])
        #expect(profile.confirmedCorrection(for: draft, screenContext: "The game is tonight.") == nil)
        #expect(profile.confirmedCorrection(for: draft, screenContext: nil) == nil)
        let longerDraft = "Example transcript: \(draft)"
        #expect(profile.confirmedCorrection(for: longerDraft, screenContext: context.promptBlock) == nil)
        let unrelatedDraft = "Put the pea line in the garden."
        #expect(profile.confirmedCorrection(for: unrelatedDraft, screenContext: context.promptBlock) == nil)
    }

    @Test func oversizedAndMalformedProfilesLeavePersonalizationOff() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"vocabulary":["ExampleKit"],"voice":"Keep my phrasing."}"#.utf8).write(to: file)
        #expect(PersonalizationProfile.load(from: file)?.recognitionVocabulary() == ["ExampleKit"])
        try Data("invalid JSON".utf8).write(to: file)
        #expect(PersonalizationProfile.load(from: file) == nil)
        let oversized = #"{"writing":""# + String(repeating: "a", count: 100_000) + #""}"#
        try Data(oversized.utf8).write(to: file)
        #expect(PersonalizationProfile.load(from: file) == nil)
    }
}
