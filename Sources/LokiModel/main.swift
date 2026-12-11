import Foundation
import LokiModelKit

// Loki's model process: Gemma on the GPU (MLX). Loki starts it when the model is
// needed and ends it once the model has been unused for a while, so all of the
// model's memory (weights, compiled GPU kernels, allocator caches) goes back to
// macOS, and a GPU failure ends this process instead of Loki.
//
// It reads one JSON request per line on stdin and answers on stdout
// (LokiModelKit). It ends when stdin closes, so it never outlives Loki.

// Replies use the real stdout; anything a library prints goes to stderr instead.
let replies = Replies(fileDescriptor: dup(STDOUT_FILENO))
dup2(STDERR_FILENO, STDOUT_FILENO)

let engine = Engine(replies: replies)
for try await line in FileHandle.standardInput.bytes.lines {
    guard let request = try? JSONDecoder().decode(ModelRequest.self, from: Data(line.utf8)) else { continue }
    await engine.handle(request)
}
exit(0)
