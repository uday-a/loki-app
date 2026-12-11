import Foundation
import LokiModelKit
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Writes whole reply lines; answers streaming on other threads share it.
final class Replies: Sendable {
    private let handle: FileHandle
    private let lock = NSLock()

    init(fileDescriptor: Int32) {
        handle = FileHandle(fileDescriptor: fileDescriptor)
    }

    func send(_ reply: ModelReply) {
        let line = ModelLine.encode(reply)
        lock.withLock { try? handle.write(contentsOf: line) }
    }
}

/// Holds the loaded model and runs requests. Answers go one at a time through
/// `ModelContainer.perform`, inside `withError`, so an MLX error is reported
/// as a failed answer instead of ending the process.
actor Engine {
    private let replies: Replies
    private var container: ModelContainer?
    private var running: [Int: Task<Void, Never>] = [:]

    /// Gemma 4's template thinks out loud unless told not to.
    private static let noThinking: [String: any Sendable] = ["enable_thinking": false]

    init(replies: Replies) {
        self.replies = replies
    }

    func handle(_ request: ModelRequest) async {
        switch request.op {
        case .load:
            guard let folder = request.folder else { return }
            do {
                container = try await Self.loadAndWarm(URL(fileURLWithPath: folder))
                replies.send(ModelReply(id: request.id, kind: .done))
            } catch {
                replies.send(ModelReply(id: request.id, kind: .failed, text: String(describing: error)))
            }
        case .generate:
            guard let container else {
                replies.send(ModelReply(id: request.id, kind: .failed, text: "The model isn't loaded"))
                return
            }
            let id = request.id, replies = replies
            running[id] = Task {
                await Self.generate(request, in: container, replies: replies)
                self.finished(id)
            }
        case .cancel:
            running[request.id]?.cancel()
        }
    }

    private func finished(_ id: Int) {
        running[id] = nil
    }

    /// Loads the weights, then generates one token from a rewrite-sized prompt, so the GPU
    /// kernels a rewrite uses are compiled before the first one (measured on a fresh
    /// install: first rewrite 1.3 s instead of 3.3 s with a one-word warm-up).
    private static func loadAndWarm(_ folder: URL) async throws -> ModelContainer {
        try await withError {
            let container = try await loadModelContainer(from: folder, using: #huggingFaceTokenizerLoader())
            let warm: [Chat.Message] = [.system(String(repeating: "Rewrite the text. Keep names and numbers. ", count: 40)),
                                        .user("Fix spelling and grammar: i has went home"), .assistant("I went home."), .user("Hi")]
            let input = try await container.prepare(input: UserInput(chat: warm, additionalContext: noThinking))
            for await _ in try await container.generate(input: input, parameters: GenerateParameters(maxTokens: 1, temperature: 0)) {}
            return container
        }
    }

    private static func generate(_ request: ModelRequest, in container: ModelContainer, replies: Replies) async {
        let id = request.id
        let turns = request.turns ?? []
        let parameters = GenerateParameters(maxTokens: request.maxTokens ?? 512,
                                            temperature: Float(request.temperature ?? 0.2))
        do {
            let complete = try await container.perform { context in
                try Task.checkCancellation()
                return try await withError {
                    let messages = turns.map { Chat.Message(role: Chat.Message.Role(rawValue: $0.role) ?? .user, content: $0.content) }
                    let input = try await context.processor.prepare(input: UserInput(chat: messages, additionalContext: noThinking))
                    var stopReason: GenerateStopReason?
                    for await event in try MLXLMCommon.generate(input: input, parameters: parameters, context: context) {
                        switch event {
                        case .chunk(let text): replies.send(ModelReply(id: id, kind: .chunk, text: text))
                        case .info(let info): stopReason = info.stopReason
                        default: break
                        }
                    }
                    try Task.checkCancellation()
                    return stopReason == .stop
                }
            }
            replies.send(ModelReply(id: id, kind: complete ? .done : .truncated))
        } catch {
            replies.send(ModelReply(id: id, kind: .failed, text: String(describing: error)))
        }
    }
}
