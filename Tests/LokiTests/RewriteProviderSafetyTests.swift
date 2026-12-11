import Foundation
import Testing
@testable import Loki

struct RewriteProviderSafetyTests {

    /// Worked examples fix what rules alone didn't (dropped trailing words,
    /// "don't" → "do not"), but they are English corrections: other tones,
    /// other languages and "try again" must not be pulled toward them.
    @Test func fixExamples_onlyForFirstEnglishCorrection() {
        let english = "we dont have the env var yet so i will add it"
        let shots = MLXClient.fixExamples(for: english, tone: .fixAndPolish, avoidPrevious: [], language: nil)
        let unfinished = MLXClient.buildUserPrompt(text: "hi team,\nwe dont have the ⟦1⟧ yet so i will add it and", tone: .fixAndPolish)
        #expect(shots.contains { $0.user == unfinished && $0.reply == "Hi team,\nWe don't have the ⟦1⟧ yet, so I will add it and" })
        #expect(shots.contains { $0.user.contains("josn") && $0.reply.contains("only exports the signed audit report JSON") })
        #expect(MLXClient.fixExamples(for: english, tone: .professional, avoidPrevious: [], language: nil).isEmpty)
        #expect(MLXClient.fixExamples(for: english, tone: .fixAndPolish, avoidPrevious: ["x"], language: nil).isEmpty)
        #expect(MLXClient.fixExamples(for: english, tone: .fixAndPolish, avoidPrevious: [], language: "es").isEmpty)
        #expect(MLXClient.fixExamples(for: "no tenemos la variable todavía, la voy a agregar mañana", tone: .fixAndPolish,
                                      avoidPrevious: [], language: nil).isEmpty)
    }
    /// An HTTP response can end cleanly while its SSE answer is incomplete.
    /// EOF alone must not make a partial answer eligible to replace a selection.
    @Test(arguments: [false, true])
    func aRewriteNeedsItsCompletionMarker(_ complete: Bool) async throws {
        let delta = "data: {\"choices\":[{\"delta\":{\"content\":\"Partial.\"}}]}\n\n"
        let upstream = ScriptedUpstream.register(.init(headers: ["Content-Type": "text/event-stream"],
                                                      chunks: [delta + (complete ? "data: [DONE]\n\n" : "")]))
        defer { ScriptedUpstream.forget(upstream) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedUpstream.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let provider = MLXHTTPProvider(endpoint: upstream, session: session)
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let producer = Task {
            do {
                _ = try await provider.streamRewrite(modelId: "fixture", systemPrompt: "", userPrompt: "", maxTokens: 10,
                                                       temperature: 0, continuation: continuation)
            } catch {
                continuation.finish(throwing: error)
            }
        }
        var text = ""
        var truncated = false
        do {
            for try await token in stream { text += token }
        } catch {
            truncated = error is RewriteTruncated
        }
        await producer.value
        #expect(text == "Partial.")
        #expect(truncated == !complete)
    }
}
