import Foundation
import FoundationModels

/// Pluggable backend contract for streaming text rewrites (Apple Intelligence,
/// local MLX server, or future OpenAI-compatible / Ollama endpoints).
public protocol RewriteProvider: Sendable {
    func isReachable() async -> Bool
    func streamRewrite(
        modelId: String,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int,
        temperature: Double,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws -> Bool
}

/// Built-in macOS Apple Intelligence (`FoundationModels`) provider running on
/// the Apple Neural Engine with zero server process overhead.
public struct AppleOnDeviceProvider: RewriteProvider {
    public init() {}

    public func isReachable() async -> Bool {
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        return false
    }

    /// Diffs cumulative FoundationModels snapshots on Unicode scalar boundaries
    /// so grapheme clusters split across snapshots (Hindi matras, ZWJ emoji,
    /// combining marks) never drop or duplicate characters.
    static func snapshotDelta(current: String, emitted: String) -> String? {
        let curSc = current.unicodeScalars
        let emSc = emitted.unicodeScalars
        if curSc.count > emSc.count, curSc.starts(with: emSc) {
            return String(curSc.dropFirst(emSc.count))
        } else if current != emitted {
            return current
        }
        return nil
    }

    public func streamRewrite(
        modelId: String,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int,
        temperature: Double,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws -> Bool {
        guard #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable else {
            return false
        }
        let session = LanguageModelSession(instructions: systemPrompt)
        let options = GenerationOptions(temperature: temperature)
        let stream = session.streamResponse(to: userPrompt, options: options)
        var emitted = ""
        for try await snapshot in stream {
            guard !Task.isCancelled else { break }
            let current = snapshot.content
            if let delta = Self.snapshotDelta(current: current, emitted: emitted) {
                emitted = current
                continuation.yield(delta)
            }
        }
        continuation.finish()
        return true
    }
}

/// OpenAI-compatible SSE provider for a server started by hand (quality eval only; Loki runs its model itself).
public struct MLXHTTPProvider: RewriteProvider {
    public let endpoint: URL
    private let session: URLSession

    private static let healthSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 1.0
        return URLSession(configuration: config)
    }()

    public init(endpoint: URL, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    public func isReachable() async -> Bool {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.path = "/v1/models"
        components?.query = nil
        components?.fragment = nil
        guard let healthURL = components?.url else { return false }
        var request = URLRequest(url: healthURL)
        request.timeoutInterval = 1.0
        do {
            let (_, response) = try await Self.healthSession.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    public func streamRewrite(
        modelId: String,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int,
        temperature: Double,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws -> Bool {
        try await streamRewrite(modelId: modelId, systemPrompt: systemPrompt, userPrompt: userPrompt, examples: [],
                                maxTokens: maxTokens, temperature: temperature, continuation: continuation)
    }

    /// `examples` are earlier user/assistant turns shown before the real request:
    /// a small model copies a worked example far better than it follows a rule.
    public func streamRewrite(
        modelId: String,
        systemPrompt: String,
        userPrompt: String,
        examples: [(user: String, reply: String)],
        maxTokens: Int,
        temperature: Double,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws -> Bool {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30.0

        let messages: [[String: String]]
        if modelId.lowercased().contains("gemma-2") {
            messages = [["role": "user", "content": "\(systemPrompt)\n\n\(userPrompt)"]]
        } else {
            messages = [["role": "system", "content": systemPrompt]]
                + examples.flatMap { [["role": "user", "content": $0.user], ["role": "assistant", "content": $0.reply]] }
                + [["role": "user", "content": userPrompt]]
        }

        let payload: [String: Any] = [
            "model": modelId,
            "messages": messages,
            "temperature": temperature,
            "max_tokens": maxTokens,
            "stream": true,
            "chat_template_kwargs": ["enable_thinking": false]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (bytes, response) = try await session.bytes(for: request)

        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(
                domain: "MLXClient",
                code: code,
                userInfo: [NSLocalizedDescriptionKey: "MLX server returned status \(code). Ensure mlx_lm server is running."]
            )
        }

        var sawDone = false
        for try await line in bytes.lines {
            guard !Task.isCancelled else { break }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "data: [DONE]" {
                sawDone = true
                break
            }
            if let content = MLXClient.parseSSEContent(line) {
                continuation.yield(content)
            }
            if MLXClient.isSSETruncated(line) {
                throw RewriteTruncated()
            }
        }

        try Task.checkCancellation()
        guard sawDone else { throw RewriteTruncated() }
        continuation.finish()
        return true
    }
}
