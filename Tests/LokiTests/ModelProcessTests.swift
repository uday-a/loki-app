import Foundation
import Testing
import LokiModelKit

/// Loki talks to the Gemma process in JSON lines over pipes. These run the real
/// `ModelProcess` against a stand-in shell script, so a protocol change or a
/// mishandled crash fails here instead of as a hung or garbled rewrite.
struct ModelProcessTests {
    /// Writes an executable shell script and returns its URL.
    private func script(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fake-model-\(UUID().uuidString).sh")
        try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    /// Answers load with done, and generate with two chunks then done (or
    /// truncated when the prompt says "long"), echoing each request's id.
    private let fakeModel = """
    while IFS= read -r line; do
      id=$(printf '%s' "$line" | sed -E 's/.*"id":([0-9]+).*/\\1/')
      case "$line" in
        *'"op":"load"'*) printf '{"id":%s,"kind":"done","text":""}\\n' "$id" ;;
        *long*) printf '{"id":%s,"kind":"chunk","text":"cut"}\\n{"id":%s,"kind":"truncated","text":""}\\n' "$id" "$id" ;;
        *'"op":"generate"'*) printf '{"id":%s,"kind":"chunk","text":"Fixed \\\\"line\\\\"\\\\n"}\\n{"id":%s,"kind":"chunk","text":"two"}\\n{"id":%s,"kind":"done","text":""}\\n' "$id" "$id" "$id" ;;
      esac
    done
    """

    /// The text must arrive exactly as sent, quotes and newlines included, or a
    /// rewrite would paste escaped JSON into the user's document.
    @Test func generate_streamsChunksInOrderAndUnescaped() async throws {
        let process = try ModelProcess(executable: try script(fakeModel)) { _ in }
        defer { process.stop() }
        try await process.load(folder: URL(fileURLWithPath: "/tmp/model"))
        var text = ""
        for try await chunk in await process.generate(turns: [.init(role: "user", content: "fix it")], maxTokens: 64, temperature: 0.2) {
            text += chunk
        }
        #expect(text == "Fixed \"line\"\ntwo")
    }

    /// A cut-off answer must surface as `Truncated`, so the half rewrite never
    /// replaces the user's text.
    @Test func generate_tokenBudgetRunOut_throwsTruncated() async throws {
        let process = try ModelProcess(executable: try script(fakeModel)) { _ in }
        defer { process.stop() }
        await #expect(throws: ModelProcess.Truncated.self) {
            for try await _ in await process.generate(turns: [.init(role: "user", content: "long")], maxTokens: 8, temperature: 0.2) {}
        }
    }

    /// A GPU crash ends only the model process: Loki must get the exit status
    /// (for the crash report) and every waiting request must fail at once
    /// (so Apple Intelligence can answer), never hang.
    @Test func crash_reportsSignalAndFailsWaitingRequests() async throws {
        let exited = AsyncStream<Int32>.makeStream()
        let process = try ModelProcess(executable: try script("read -r line\nkill -SEGV $$\n")) {
            exited.continuation.yield($0)
        }
        await #expect(throws: ModelProcess.Ended.self) {
            try await process.load(folder: URL(fileURLWithPath: "/tmp/model"))
        }
        var status: Int32?
        for await value in exited.stream { status = value; break }
        #expect(status == SIGSEGV)
        // A request after the crash fails straight away instead of writing to a dead pipe.
        await #expect(throws: ModelProcess.Ended.self) {
            for try await _ in await process.generate(turns: [], maxTokens: 1, temperature: 0) {}
        }
    }
}
