import Foundation

/// Loki ↔ model process: one JSON object per line. Loki writes requests to the
/// process's stdin; the process answers on stdout.
public struct ModelRequest: Codable, Sendable, Equatable {
    public enum Op: String, Codable, Sendable { case load, generate, cancel }

    public struct Turn: Codable, Sendable, Equatable {
        public var role: String
        public var content: String
        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public var op: Op
    public var id: Int
    public var folder: String?
    public var turns: [Turn]?
    public var maxTokens: Int?
    public var temperature: Double?

    public init(op: Op, id: Int, folder: String? = nil, turns: [Turn]? = nil,
                maxTokens: Int? = nil, temperature: Double? = nil) {
        self.op = op
        self.id = id
        self.folder = folder
        self.turns = turns
        self.maxTokens = maxTokens
        self.temperature = temperature
    }
}

public struct ModelReply: Codable, Sendable, Equatable {
    /// `chunk` streams text; `done`, `truncated` (the token budget ran out first)
    /// and `failed` end request `id`.
    public enum Kind: String, Codable, Sendable { case chunk, done, truncated, failed }

    public var id: Int
    public var kind: Kind
    public var text: String

    public init(id: Int, kind: Kind, text: String = "") {
        self.id = id
        self.kind = kind
        self.text = text
    }
}

public enum ModelLine {
    /// One protocol line. JSON escapes newlines inside strings, so a line is one message.
    public static func encode(_ value: some Encodable) -> Data {
        ((try? JSONEncoder().encode(value)) ?? Data()) + Data([0x0A])
    }
}

/// The model process, seen from Loki. It loads the model on `load`, answers
/// `generate`, and ends on `stop()`. It also ends by itself when Loki's end of
/// its stdin closes, so it never outlives Loki.
public actor ModelProcess {
    /// The process ended (crashed, ran out of memory, or was stopped) before answering.
    public struct Ended: LocalizedError {
        public var errorDescription: String? { "The on-device model stopped · try again in a moment." }
    }

    public struct Failed: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The answer reached its token budget before its end.
    public struct Truncated: Error {}

    public nonisolated let pid: Int32
    private let input: FileHandle
    private var waiting: [Int: AsyncThrowingStream<String, Error>.Continuation] = [:]
    private var nextID = 1
    private var ended = false

    /// Starts `executable`. `onExit` runs, on any thread, when the process ends.
    public init(executable: URL, onExit: @escaping @Sendable (Int32) -> Void) throws {
        let process = Process()
        process.executableURL = executable
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.terminationHandler = { onExit($0.terminationStatus) }
        // A write after the process died must fail, not end Loki with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        pid = process.processIdentifier
        input = stdin.fileHandleForWriting
        let output = stdout.fileHandleForReading
        Task { [weak self] in
            do {
                for try await line in output.bytes.lines { await self?.deliver(line) }
            } catch {}
            await self?.endAll()     // end of output: the process is gone
        }
    }

    /// Loads and warms up the model in `folder`; returns when it's ready.
    public func load(folder: URL) async throws {
        for try await _ in open(ModelRequest(op: .load, id: 0, folder: folder.path)) {}
    }

    /// Streams one answer. Cancelling the consuming task cancels it in the process.
    public func generate(turns: [ModelRequest.Turn], maxTokens: Int,
                         temperature: Double) -> AsyncThrowingStream<String, Error> {
        defer { nextID += 1 }
        return open(ModelRequest(op: .generate, id: nextID, turns: turns, maxTokens: maxTokens, temperature: temperature))
    }

    /// Ends the process now, even mid-answer; its memory goes back to macOS.
    public nonisolated func stop() {
        kill(pid, SIGTERM)
    }

    private func open(_ request: ModelRequest) -> AsyncThrowingStream<String, Error> {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        guard !ended else {
            continuation.finish(throwing: Ended())
            return stream
        }
        let id = request.id
        waiting[id] = continuation
        continuation.onTermination = { [weak self] termination in
            if case .cancelled = termination { Task { await self?.cancel(id) } }
        }
        send(request)
        return stream
    }

    private func cancel(_ id: Int) {
        guard waiting.removeValue(forKey: id) != nil else { return }
        send(ModelRequest(op: .cancel, id: id))
    }

    private func send(_ request: ModelRequest) {
        do {
            try input.write(contentsOf: ModelLine.encode(request))
        } catch {
            endAll()
        }
    }

    private func deliver(_ line: String) {
        guard let reply = try? JSONDecoder().decode(ModelReply.self, from: Data(line.utf8)),
              let continuation = waiting[reply.id] else { return }
        switch reply.kind {
        case .chunk:
            continuation.yield(reply.text)
            return
        case .done: continuation.finish()
        case .truncated: continuation.finish(throwing: Truncated())
        case .failed: continuation.finish(throwing: Failed(message: reply.text))
        }
        waiting[reply.id] = nil
    }

    private func endAll() {
        ended = true
        let open = waiting.values
        waiting = [:]
        for continuation in open { continuation.finish(throwing: Ended()) }
    }
}
