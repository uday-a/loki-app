import Foundation
import Network
import os

/// Loopback HTTP proxy between Claude Code or Codex and their APIs (Redact page).
/// Reads one request per connection, redacts an uncompressed JSON body, forwards it
/// with every header (auth included) and streams the reply back as it arrives
/// (SSE-safe). It never adds credentials of its own, and listens on 127.0.0.1 only.
/// Codex's requests arrive under `codexPrefix` (its base URL ends in it) and go to
/// their own upstream.
final class RedactProxy: @unchecked Sendable {
    struct Request {
        var method: String
        var target: String
        var headers: [(name: String, value: String)]
        var body: Data

        func header(_ name: String) -> String? {
            headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    enum Parse {
        case incomplete
        case invalid
        case complete(Request)
    }

    typealias Redact = @Sendable (Data) -> (data: Data, caught: [String: Int])?
    typealias RequestObserver = @Sendable (_ caught: [String: Int], _ outgoingBody: Data, _ tool: String) -> Void
    /// A tool call's complete input → with real values back; nil = unchanged.
    typealias Restore = @Sendable (_ input: String, _ kind: SecretRedactor.ToolInput) -> String?

    /// Who sent a request, told by its path.
    /// The tool as people know it: Codex's originator separates the CLI from the ChatGPT app.
    static func toolName(_ client: Client, originator: String?) -> String {
        guard client == .codex, let originator, !originator.isEmpty else { return client.rawValue }
        if originator.hasPrefix("codex_cli") || originator.hasPrefix("codex_exec") { return "Codex CLI" }
        if originator.localizedCaseInsensitiveContains("desktop") { return "ChatGPT app" }
        return "Codex"
    }

    enum Client: String, Sendable {
        case claudeCode = "Claude Code"
        case codex = "Codex"
    }

    /// Codex's base URL is the proxy URL plus this; it appends `/responses`, `/models`.
    static let codexPrefix = "/codex"

    static let maxHeadBytes = 64 * 1024
    static let maxRequestBytes = 200 * 1024 * 1024

    /// Hop-by-hop headers (RFC 9110 §7.6.1) plus the ones URLSession owns.
    private static let dropRequestHeaders: Set<String> = [
        "host", "content-length", "connection", "keep-alive", "proxy-connection", "transfer-encoding",
        "te", "trailer", "upgrade", "proxy-authorization", "accept-encoding", "expect",
    ]
    /// URLSession already decoded the body and the reply is closed-delimited.
    private static let dropResponseHeaders: Set<String> = [
        "content-length", "content-encoding", "transfer-encoding", "connection", "keep-alive", "proxy-connection",
    ]

    private let listener: NWListener
    private let upstreamBase: String
    /// Codex is routed through Loki (its config points here).
    private let routesCodex: Bool
    /// Codex's own gateway (`openai_base_url`), read per request; nil = OpenAI.
    private let codexGateway: @Sendable () -> URL?
    private let session: URLSession
    private let redact: Redact
    private let restore: Restore?
    private let onRequest: RequestObserver
    private let queue = DispatchQueue(label: "com.uday.loki.redact-proxy")
    /// One line per request and its reply, never a body or a secret:
    /// `log stream --predicate 'subsystem == "com.uday.loki" && category == "redact"'`
    private let log = Logger(subsystem: "com.uday.loki", category: "redact")
    private let requestCount = OSAllocatedUnfairLock(initialState: 0)

    /// `port` 0 picks a free one (tests); `configuration` lets tests stub the upstream.
    init(port: UInt16, upstream: URL, routesCodex: Bool = false, codexGateway: @escaping @Sendable () -> URL? = { nil }, configuration: URLSessionConfiguration = .ephemeral,
         redact: @escaping Redact, restore: Restore? = nil, onRequest: @escaping RequestObserver) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        listener = try NWListener(using: parameters)
        upstreamBase = Self.base(upstream)
        self.routesCodex = routesCodex
        self.codexGateway = codexGateway
        configuration.timeoutIntervalForRequest = 600       // longest quiet gap mid-stream
        configuration.timeoutIntervalForResource = 3600
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        self.redact = redact
        self.restore = restore
        self.onRequest = onRequest
    }

    /// Reports the bound port once listening, or why it couldn't (port taken).
    func start(onReady: @escaping @Sendable (Result<UInt16, Error>) -> Void) {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let port = listener.port?.rawValue ?? 0
                let codex = !self.routesCodex ? "not routed" : self.codexGateway()?.host.map { "gateway \($0)" } ?? "OpenAI"
                log.notice("listening on 127.0.0.1:\(port) · upstream \(self.upstreamBase, privacy: .public) · Codex \(codex, privacy: .public)")
                onReady(.success(port))
            case .failed(let error), .waiting(let error):
                log.error("listener failed: \(error.localizedDescription, privacy: .public)")
                onReady(.failure(error))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: queue)
            Task { await self.serve(connection) }
        }
        listener.start(queue: queue)
    }

    func stop() {
        log.notice("stopped")
        listener.cancel()
        session.invalidateAndCancel()
    }

    // MARK: - Serving

    private func serve(_ connection: NWConnection) async {
        let id = requestCount.withLock { $0 += 1; return $0 }
        var buffer = Data()
        while true {
            switch Self.parse(buffer) {
            case .complete(let request):
                return await forward(request, id: id, to: connection)
            case .invalid:
                return await fail(connection, id: id, status: 400, message: "Loki couldn't read this request.")
            case .incomplete:
                guard buffer.count <= Self.maxRequestBytes, let chunk = await receive(connection) else {
                    if !buffer.isEmpty { log.error("#\(id) request cut off after \(buffer.count) bytes") }
                    return connection.cancel()
                }
                buffer.append(chunk)
            }
        }
    }

    private func forward(_ request: Request, id: Int, to connection: NWConnection) async {
        let started = Date()
        let (client, target) = Self.route(request.target)
        let base = client == .claudeCode ? upstreamBase : !routesCodex ? nil
            : Self.base(CodexSettings.upstream(gateway: codexGateway(), authorization: request.header("authorization")))
        guard target.hasPrefix("/"), let base, let url = URL(string: base + target) else {
            return await fail(connection, id: id, status: 400, message: client == .codex && !routesCodex
                              ? "Loki isn't routing Codex right now: turn Redact off and on, then restart Codex."
                              : "Loki only forwards API paths.")
        }
        let path = url.path   // no query string in the log
        var body = request.body
        var caught: [String: Int] = [:]
        let contentType = request.header("content-type")?.lowercased() ?? ""
        let encoding = request.header("content-encoding")?.lowercased() ?? ""
        if !body.isEmpty {
            let mediaType = contentType.components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces)
            guard (mediaType.isEmpty || mediaType == "application/json" || mediaType.hasSuffix("+json")),
                  encoding.isEmpty || encoding == "identity" else {
                return await fail(connection, id: id, status: 415,
                                  message: "Loki couldn't check this request. Send uncompressed JSON to keep secrets hidden.")
            }
            guard let redacted = redact(body) else {
                return await fail(connection, id: id, status: 400,
                                  message: "Loki couldn't check this request because its JSON wasn't readable. Nothing was sent.")
            }
            body = redacted.data
            caught = redacted.caught
        }
        let hidden = caught.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: ", ")
        let via = client == .codex ? "Codex (\(request.header("originator") ?? "?"))" : client.rawValue   // originator: codex_cli_rs, Codex Desktop, …
        log.notice("#\(id) \(via, privacy: .public) \(request.method, privacy: .public) \(path, privacy: .public) · \(request.body.count) B · \(hidden.isEmpty ? "nothing hidden" : "hid \(hidden)", privacy: .public) · \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        onRequest(caught, body, Self.toolName(client, originator: request.header("originator")))

        var upstream = URLRequest(url: url)
        upstream.httpMethod = request.method
        for header in request.headers where !Self.dropRequestHeaders.contains(header.name.lowercased()) {
            upstream.addValue(header.value, forHTTPHeaderField: header.name)
        }
        upstream.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if !body.isEmpty { upstream.httpBody = body }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: upstream, delegate: NoRedirects.shared)
        } catch {
            return await fail(connection, id: id, status: 502,
                              message: "Loki couldn't reach \(url.host ?? "the API"): \(error.localizedDescription)")
        }
        let headMs = Int(Date().timeIntervalSince(started) * 1000)
        guard let http = response as? HTTPURLResponse,
              await send(Self.responseHead(status: http.statusCode, headers: http.allHeaderFields), on: connection) else {
            log.error("#\(id) client gone before the reply head")
            bytes.task.cancel()
            return connection.cancel()
        }
        // Flush per line so each SSE event reaches the client as soon as it lands;
        // when putting values back into tool calls, per whole event instead.
        let isEventStream = Self.isEventStream(status: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type"),
                                               accept: request.header("accept"))
        var restorer: (any ReplyRestorer)? = isEventStream ? restore.map { restore in
            client == .codex ? ResponsesToolRestorer(restore: restore) as any ReplyRestorer : ToolInputRestorer { restore($0, .json) }
        } : nil
        var chunk = Data()
        var pendingEvent = Data()
        var sent = 0
        var outcome = "done"
        var errorBody = Data()   // an API error explains itself in its first few hundred bytes
        do {
            for try await byte in bytes {
                if http.statusCode >= 400, errorBody.count < 600 { errorBody.append(byte) }
                if restorer != nil {
                    pendingEvent.append(byte)
                    guard byte == 0x0A, pendingEvent.suffix(2) == Data("\n\n".utf8) || pendingEvent.suffix(4) == Data("\r\n\r\n".utf8)
                    else { continue }
                    chunk = Data(restorer!.process(String(decoding: pendingEvent, as: UTF8.self)).utf8)
                    pendingEvent.removeAll(keepingCapacity: true)
                    if chunk.isEmpty { continue }   // a tool call being held
                } else {
                    chunk.append(byte)
                    guard byte == 0x0A || chunk.count >= 16_384 else { continue }
                }
                guard await send(chunk, on: connection) else { outcome = "client closed early"; bytes.task.cancel(); break }
                sent += chunk.count
                chunk.removeAll(keepingCapacity: true)
            }
        } catch {   // upstream dropped mid-stream: closing the connection tells the client
            outcome = "upstream dropped: \(error.localizedDescription)"
        }
        chunk.append(pendingEvent)
        if !chunk.isEmpty, await send(chunk, on: connection) { sent += chunk.count }
        close(connection)
        let putBack = (restorer?.restored ?? 0) > 0 ? " · values put back in \(restorer!.restored) tool calls" : ""
        let reply = "#\(id) ← \(http.statusCode) · head \(headMs) ms · \(sent) B in \(Int(Date().timeIntervalSince(started) * 1000)) ms\(putBack) · \(outcome)"
        if http.statusCode >= 400 || outcome != "done" {
            log.error("\(reply, privacy: .public) · \(String(decoding: errorBody, as: UTF8.self), privacy: .public)")
        } else {
            log.notice("\(reply, privacy: .public)")
        }
    }

    private func fail(_ connection: NWConnection, id: Int, status: Int, message: String) async {
        log.error("#\(id) \(status) to the client: \(message, privacy: .public)")
        let body = (try? JSONSerialization.data(withJSONObject: [
            "type": "error", "error": ["type": "api_error", "message": message],
        ])) ?? Data()
        let head = "HTTP/1.1 \(status) Error\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        _ = await send(Data(head.utf8) + body, on: connection)
        close(connection)
    }

    private func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, error in
                continuation.resume(returning: error == nil && data?.isEmpty == false ? data : nil)
            }
        }
    }

    private func send(_ data: Data, on connection: NWConnection) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    private func close(_ connection: NWConnection) {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: - Routing (pure, tested)

    /// A base URL without its trailing slash, so `base + "/path"` joins cleanly.
    static func base(_ url: URL) -> String {
        url.absoluteString.hasSuffix("/") ? String(url.absoluteString.dropLast()) : url.absoluteString
    }

    /// A reply of events, whose tool calls get values back. ChatGPT's Codex endpoint
    /// streams events with no Content-Type at all (measured), so an unlabelled reply
    /// counts when the client asked for events.
    static func isEventStream(status: Int, contentType: String?, accept: String?) -> Bool {
        guard status == 200 else { return false }
        guard let contentType, !contentType.isEmpty else { return accept?.contains("event-stream") == true }
        return contentType.contains("event-stream")
    }

    /// `/codex/responses` → Codex, `/responses`; anything else is Claude Code's, as is.
    static func route(_ target: String) -> (client: Client, path: String) {
        guard target == codexPrefix || target.hasPrefix(codexPrefix + "/") else { return (.claudeCode, target) }
        let rest = target.dropFirst(codexPrefix.count)
        return (.codex, rest.isEmpty ? "/" : String(rest))
    }

    // MARK: - HTTP/1.1 framing (pure, tested)

    /// One request from the bytes read so far: Content-Length or chunked body.
    static func parse(_ buffer: Data) -> Parse {
        guard buffer.count <= maxRequestBytes + maxHeadBytes else { return .invalid }
        guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > maxHeadBytes ? .invalid : .incomplete
        }
        guard buffer.distance(from: buffer.startIndex, to: headEnd.lowerBound) <= maxHeadBytes else { return .invalid }
        var lines = String(decoding: buffer[buffer.startIndex..<headEnd.lowerBound], as: UTF8.self)
            .components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .invalid }
        var headers: [(name: String, value: String)] = []
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            headers.append((String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                            String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
        }
        var request = Request(method: String(requestLine[0]), target: String(requestLine[1]), headers: headers, body: Data())
        let rest = buffer[headEnd.upperBound...]
        if request.header("transfer-encoding")?.lowercased().contains("chunked") == true {
            do {
                guard let body = try dechunk(rest) else { return .incomplete }
                request.body = body
            } catch {
                return .invalid
            }
        } else if let length = request.header("content-length") {
            guard let count = Int(length), count >= 0, count <= maxRequestBytes else { return .invalid }
            guard rest.count >= count else { return .incomplete }
            request.body = Data(rest.prefix(count))
        }
        return .complete(request)
    }

    struct InvalidChunk: Error {}

    /// Chunked transfer coding → body. nil = more bytes needed; throws on garbage.
    static func dechunk(_ data: Data) throws -> Data? {
        let crlf = Data("\r\n".utf8)
        var body = Data()
        var index = data.startIndex
        while true {
            guard let lineEnd = data.range(of: crlf, in: index..<data.endIndex) else { return nil }
            let sizeField = String(decoding: data[index..<lineEnd.lowerBound], as: UTF8.self)
                .split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let size = Int(sizeField, radix: 16), size >= 0,
                  size <= maxRequestBytes - body.count else { throw InvalidChunk() }
            let start = lineEnd.upperBound
            if size == 0 {   // last chunk, then optional trailers and an empty line
                if data[start...].starts(with: crlf) { return body }
                return data.range(of: Data("\r\n\r\n".utf8), in: start..<data.endIndex) == nil ? nil : body
            }
            guard data.distance(from: start, to: data.endIndex) >= size + 2 else { return nil }
            let end = data.index(start, offsetBy: size)
            guard data[end..<data.index(end, offsetBy: 2)].elementsEqual(crlf) else { throw InvalidChunk() }
            body.append(data[start..<end])
            index = data.index(end, offsetBy: 2)
        }
    }

    /// Status line and upstream headers for a closed-delimited reply.
    static func responseHead(status: Int, headers: [AnyHashable: Any]) -> Data {
        var head = "HTTP/1.1 \(status) \(status < 400 ? "OK" : "Error")\r\n"
        for (name, value) in headers {
            let name = "\(name)"
            guard !dropResponseHeaders.contains(name.lowercased()) else { continue }
            head += "\(name): \(value)\r\n"
        }
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8)
    }
}

/// Rewrites a streamed reply one SSE event at a time, putting real values back
/// into tool calls. One per client, since their reply formats differ.
protocol ReplyRestorer {
    /// One SSE event in, what to send on out ("" while a tool call is held).
    mutating func process(_ event: String) -> String
    /// Tool calls that got a value back.
    var restored: Int { get }
}

/// Puts real values back into tool calls in a streamed reply, so Write and Edit
/// change the file with the real secret instead of the `$(cat …)` text. Holds each
/// tool call's input until it is complete (a reference can span deltas). Bash
/// keeps the reference: the shell reads the file itself, safe for any character.
struct ToolInputRestorer: ReplyRestorer {
    let restore: (String) -> String?
    private(set) var restored = 0
    private var held: [Int: String] = [:]   // content block index → input JSON so far

    init(restore: @escaping (String) -> String?) { self.restore = restore }

    /// One SSE event in, what to send on out ("" while a tool call is held).
    mutating func process(_ event: String) -> String {
        guard event.contains("content_block_start") || event.contains("input_json_delta") || event.contains("content_block_stop"),
              let line = event.split(separator: "\n").first(where: { $0.hasPrefix("data:") }),
              let json = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any],
              let index = json["index"] as? Int
        else { return event }
        switch json["type"] as? String {
        case "content_block_start":
            if let block = json["content_block"] as? [String: Any], block["type"] as? String == "tool_use",
               block["name"] as? String != "Bash" {
                held[index] = ""
            }
        case "content_block_delta":
            if held[index] != nil, let delta = json["delta"] as? [String: Any], delta["type"] as? String == "input_json_delta" {
                held[index]! += delta["partial_json"] as? String ?? ""
                return ""
            }
        case "content_block_stop":
            guard let input = held.removeValue(forKey: index), !input.isEmpty else { return event }
            var output = input
            if let withValues = restore(input) {
                output = withValues
                restored += 1
            }
            let delta: [String: Any] = ["type": "content_block_delta", "index": index,
                                        "delta": ["type": "input_json_delta", "partial_json": output]]
            guard let data = try? JSONSerialization.data(withJSONObject: delta, options: [.withoutEscapingSlashes]) else { return event }
            return "event: content_block_delta\ndata: \(String(decoding: data, as: UTF8.self))\n\n" + event
        default:
            break
        }
        return event
    }
}

/// The same for Codex, which takes each tool call whole from one
/// `response.output_item.done` event and ignores the argument deltas, so that one
/// event is rewritten and nothing is held. Tools a shell runs keep the reference,
/// except inside a patch (Codex applies those itself); `apply_patch` and the rest
/// get the value, so a file ends up holding the real secret.
struct ResponsesToolRestorer: ReplyRestorer {
    /// Tools whose input a shell runs, where `$(cat …)` resolves on its own: the shell
    /// tools, the unified exec session, and code mode's script (which runs its commands
    /// through `exec_command`).
    static let shellTools: Set<String> = ["shell", "shell_command", "local_shell", "exec_command", "write_stdin", "exec", "js"]

    let restore: (String, SecretRedactor.ToolInput) -> String?
    private(set) var restored = 0

    init(restore: @escaping (String, SecretRedactor.ToolInput) -> String?) { self.restore = restore }

    mutating func process(_ event: String) -> String {
        guard event.contains("response.output_item.done") else { return event }
        var lines = event.components(separatedBy: "\n")   // by UTF-16, so "\r\n" splits too
        guard let dataIndex = lines.firstIndex(where: { $0.hasPrefix("data:") }),
              var json = (try? JSONSerialization.jsonObject(with: Data(lines[dataIndex].dropFirst(5).utf8))) as? [String: Any],
              json["type"] as? String == "response.output_item.done",
              var item = json["item"] as? [String: Any],
              let name = item["name"] as? String
        else { return event }
        let shell = Self.shellTools.contains(name)
        let key: String
        let kind: SecretRedactor.ToolInput
        switch item["type"] as? String {
        case "function_call": (key, kind) = ("arguments", shell ? .shellJSON : .json)
        case "custom_tool_call": (key, kind) = ("input", shell ? .script : .text)
        default: return event
        }
        guard let input = item[key] as? String, let withValues = restore(input, kind) else { return event }
        item[key] = withValues
        json["item"] = item
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes]) else { return event }
        restored += 1
        lines[dataIndex] = "data: " + String(decoding: data, as: UTF8.self) + (lines[dataIndex].hasSuffix("\r") ? "\r" : "")
        return lines.joined(separator: "\n")
    }
}

/// A 3xx goes back to the client as-is; following it would turn a POST into a GET.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirects()

    // Completion-handler form: the async form crashes the Swift 6.4 compiler (SILGen thunk).
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
