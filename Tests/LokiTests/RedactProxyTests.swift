import Foundation
import Network
import os
import Testing
@testable import Loki

/// Stands in for the Anthropic API inside a proxy's URLSession. Every test
/// registers its own script under a unique host, so suites can run in parallel.
final class ScriptedUpstream: URLProtocol, @unchecked Sendable {
    struct Script: Sendable {
        var status = 200
        var headers = ["Content-Type": "application/json"]
        var chunks = ["{\"ok\":true}"]
        /// Pause before each chunk after the first.
        var gap: TimeInterval = 0
        /// Drop the connection before sending this chunk.
        var dropBefore: Int?
        /// Fail before any reply (host down).
        var failWith: URLError.Code?
        /// Keep what each request sent (off for soak runs, which measure memory).
        var records = true
    }

    struct Received: Sendable {
        let method: String
        let url: String
        let headers: [String: String]
        let body: Data
        func header(_ name: String) -> String? { headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value }
    }

    private struct Shared {
        var scripts: [String: Script] = [:]
        var received: [String: [Received]] = [:]
        var abandoned: [String: Int] = [:]
    }
    private static let shared = OSAllocatedUnfairLock(initialState: Shared())
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    static func register(_ script: Script) -> URL {
        let host = "\(UUID().uuidString.lowercased()).upstream.test"
        shared.withLock { $0.scripts[host] = script }
        return URL(string: "https://\(host)")!
    }
    static func received(_ upstream: URL) -> [Received] { shared.withLock { $0.received[upstream.host!] ?? [] } }
    /// Replies the proxy stopped reading before they finished.
    static func abandoned(_ upstream: URL) -> Int { shared.withLock { $0.abandoned[upstream.host!] ?? 0 } }
    static func forget(_ upstream: URL) {
        shared.withLock {
            $0.scripts[upstream.host!] = nil
            $0.received[upstream.host!] = nil
            $0.abandoned[upstream.host!] = nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".upstream.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        guard let script = Self.shared.withLock({ $0.scripts[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let received = Received(method: request.httpMethod ?? "", url: request.url?.absoluteString ?? "",
                                headers: request.allHTTPHeaderFields ?? [:], body: Self.body(of: request))
        if script.records { Self.shared.withLock { $0.received[host, default: []].append(received) } }
        if let code = script.failWith {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: script.status, httpVersion: "HTTP/1.1", headerFields: script.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        DispatchQueue.global().async { [self] in
            for (index, chunk) in script.chunks.enumerated() {
                if index > 0, script.gap > 0 { Thread.sleep(forTimeInterval: script.gap) }
                if stopped.withLock({ $0 }) {
                    Self.shared.withLock { $0.abandoned[host, default: 0] += 1 }
                    return
                }
                if index == script.dropBefore {
                    client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                    return
                }
                client?.urlProtocol(self, didLoad: Data(chunk.utf8))
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() { stopped.withLock { $0 = true } }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        var body = Data()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            body.append(buffer, count: count)
        }
        return body
    }
}

/// True for the first caller only: one resume per continuation.
final class Once: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    func claim() -> Bool { lock.withLock { taken in defer { taken = true }; return !taken } }
}

/// A real `RedactProxy` on a free loopback port in front of a scripted upstream.
struct ProxyHarness {
    let proxy: RedactProxy
    let port: UInt16
    let upstream: URL
    let vault: SecretVault
    let vaultDir: URL
    let caught: OSAllocatedUnfairLock<[[String: Int]]>

    static func make(_ script: ScriptedUpstream.Script = .init(), restore: Bool = true) async throws -> ProxyHarness {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-redact-proxy-\(UUID().uuidString)", isDirectory: true)
        let vault = SecretVault(directory: dir)
        let upstream = ScriptedUpstream.register(script)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedUpstream.self]
        let caught = OSAllocatedUnfairLock<[[String: Int]]>(initialState: [])
        let restoreValues: RedactProxy.Restore = { input, _ in SecretRedactor.restoreJSON(input, known: vault.known) }
        let restorer: RedactProxy.Restore? = restore ? restoreValues : nil
        let proxy = try RedactProxy(
            port: 0, upstream: upstream, configuration: config,
            redact: { SecretRedactor.redactJSON($0, known: vault.known, reference: vault.reference(for:type:)) },
            restore: restorer,
            onRequest: { result, _, _ in caught.withLock { $0.append(result) } })
        let port: UInt16 = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            proxy.start { result in if once.claim() { continuation.resume(with: result) } }
        }
        return ProxyHarness(proxy: proxy, port: port, upstream: upstream, vault: vault, vaultDir: dir, caught: caught)
    }

    func tearDown() {
        proxy.stop()
        ScriptedUpstream.forget(upstream)
        try? FileManager.default.removeItem(at: vaultDir)
    }

    var received: [ScriptedUpstream.Received] { ScriptedUpstream.received(upstream) }
    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }
}

/// Exact bytes over a plain TCP socket, for what URLSession won't send:
/// odd headers, absolute-form targets, slow and broken clients.
enum RawHTTP {
    struct Response {
        let status: Int
        let head: String
        let body: Data
        var text: String { String(decoding: body, as: UTF8.self) }
    }

    static func request(_ method: String = "POST", _ target: String = "/v1/messages", headers: [(String, String)] = [],
                        body: String = "") -> Data {
        var head = "\(method) \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        if !body.isEmpty || method == "POST" { head += "Content-Length: \(body.utf8.count)\r\n" }
        return Data((head + "\r\n" + body).utf8)
    }

    /// Sends `parts` (`gap` apart) and reads until the proxy closes or `timeout`.
    /// `onFirstByte` fires when the first reply byte lands.
    static func exchange(port: UInt16, _ parts: [Data], gap: TimeInterval = 0, timeout: TimeInterval = 10,
                         readLimit: Int = .max, onFirstByte: (@Sendable () -> Void)? = nil) async throws -> Data {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        try await connect(connection)
        let timer = DispatchWorkItem { [weak connection] in connection?.cancel() }   // weak: a pending timer mustn't hold the socket
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel(); connection.cancel() }
        for (index, part) in parts.enumerated() {
            if index > 0, gap > 0 { try await Task.sleep(for: .seconds(gap)) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: part, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        }
        var out = Data()
        while out.count < readLimit {
            let (data, done) = await withCheckedContinuation { (continuation: CheckedContinuation<(Data?, Bool), Never>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, complete, error in
                    continuation.resume(returning: (data, complete || error != nil))
                }
            }
            if let data, !data.isEmpty {
                if out.isEmpty { onFirstByte?() }
                out.append(data)
            }
            if done { break }
        }
        return out
    }

    static func connect(_ connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            let finish: @Sendable (Error?) -> Void = { error in
                guard once.claim() else { return }
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(nil)
                case .failed(let error), .waiting(let error): finish(error)
                case .cancelled: finish(NWError.posix(.ECANCELED))
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "raw-http"))
        }
    }

    static func parse(_ data: Data) -> Response? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<split.lowerBound], as: UTF8.self)
        let status = head.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
        return Response(status: status, head: head, body: Data(data[split.upperBound...]))
    }
}

/// The proxy end to end: what reaches the API, what comes back, and how it
/// behaves when clients or the API misbehave. Never touches port 8128.
struct RedactProxyTests {
    private func messages(_ text: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["system": "s", "messages": [["role": "user", "content": text]]])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - What reaches the API

    @Test func authAndAPIHeadersPassButHopByHopHeadersDoNot() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let raw = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request("POST", "/v1/messages?beta=true", headers: [
            ("Content-Type", "application/json"), ("x-api-key", "caller-key"), ("anthropic-version", "2023-06-01"),
            ("anthropic-beta", "tools-2024"), ("Proxy-Authorization", "Basic leak"), ("Connection", "keep-alive"),
            ("Keep-Alive", "timeout=5"), ("TE", "trailers"), ("Accept-Encoding", "gzip, br"),
        ], body: messages("hello"))])
        #expect(RawHTTP.parse(raw)?.status == 200)
        let sent = try #require(harness.received.first)
        #expect(sent.method == "POST")
        #expect(sent.url == harness.upstream.absoluteString + "/v1/messages?beta=true")
        #expect(sent.header("x-api-key") == "caller-key")
        #expect(sent.header("anthropic-version") == "2023-06-01")
        #expect(sent.header("anthropic-beta") == "tools-2024")
        #expect(sent.header("Proxy-Authorization") == nil, "proxy credentials never reach the API")
        #expect(sent.header("Keep-Alive") == nil && sent.header("TE") == nil)
        #expect(sent.header("Accept-Encoding") == "identity", "the reply must be readable to stream it")
    }

    @Test func theProxyNeverAddsCredentialsOfItsOwn() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        _ = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(headers: [("Content-Type", "application/json")], body: "{}")])
        let sent = try #require(harness.received.first)
        #expect(sent.header("x-api-key") == nil && sent.header("Authorization") == nil)
    }

    @Test func aCleanBodyIsForwardedByteForByte() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let body = "{ \"messages\" : [ {\"role\":\"user\",\"content\":\"plain text, nothing secret\"} ] ,\"x\":1.50 }"
        _ = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(headers: [("Content-Type", "application/json")], body: body)])
        #expect(harness.received.first?.body == Data(body.utf8), "untouched bytes keep prompt caching intact")
        #expect(harness.caught.withLock { $0 } == [[:]])
    }

    @Test func secretsInTheBodyAreSwappedBeforeTheAPISeesThem() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let all = RedactFixtures.corpus.map(\.line).joined(separator: "\n")
        _ = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(headers: [("Content-Type", "application/json")], body: messages(all))])
        let sent = String(decoding: try #require(harness.received.first).body, as: UTF8.self)
        for (_, secret) in RedactFixtures.corpus {
            let jsonEscaped = secret.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\"", with: "\\\"")
            #expect(!sent.contains(secret) && !sent.contains(jsonEscaped))
        }
        #expect(sent.contains("$(cat \(harness.vaultDir.path)/"))
        #expect(harness.vault.known.count == RedactFixtures.corpus.count)
    }

    /// A client changing its wire format must not silently send secrets past
    /// Redact. Return a visible error without contacting the upstream.
    @Test func bodiesLokiCannotReadAreRejectedBeforeTheyLeave() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let secretBody = messages("TOKEN=\(RedactFixtures.papi)")
        for headers in [[("Content-Type", "text/plain")], [("Content-Type", "application/json"), ("Content-Encoding", "gzip")]] {
            let raw = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(headers: headers, body: secretBody)])
            let reply = try #require(RawHTTP.parse(raw))
            #expect(reply.status == 415)
            #expect(reply.text.contains("couldn't check"))
        }
        #expect(harness.received.isEmpty)
    }

    @Test func malformedJSONIsRejectedInsteadOfMistakenForACleanBody() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let raw = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(headers: [("Content-Type", "application/json")],
                                                                                 body: "{\"token\":\"secret123")])
        #expect(RawHTTP.parse(raw)?.status == 400)
        #expect(harness.received.isEmpty)
    }

    @Test func aChunkedRequestSplitMidSecretIsReassembledThenRedacted() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let body = Data(messages("TOKEN=\(RedactFixtures.papi)").utf8)
        let mid = body.count / 2
        var wire = Data("POST /v1/messages HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        for part in [body[..<mid], body[mid...]] {
            wire += Data(String(part.count, radix: 16).utf8) + Data("\r\n".utf8) + part + Data("\r\n".utf8)
        }
        wire += Data("0\r\n\r\n".utf8)
        // Delivered in 7-byte pieces, as a slow client would.
        let pieces = stride(from: 0, to: wire.count, by: 7).map { wire[$0..<min($0 + 7, wire.count)] }.map { Data($0) }
        let raw = try await RawHTTP.exchange(port: harness.port, pieces, gap: 0.001)
        #expect(RawHTTP.parse(raw)?.status == 200)
        let sent = String(decoding: try #require(harness.received.first).body, as: UTF8.self)
        #expect(!sent.contains(RedactFixtures.papi) && sent.contains("TOKEN=$(cat "))
    }

    // MARK: - Refusals

    @Test func onlyAPIPathsAreForwardedSoItIsNoOpenProxy() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        for target in ["http://evil.test/steal", "evil.test:443", "*"] {
            let raw = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request("GET", target)])
            #expect(RawHTTP.parse(raw)?.status == 400, "\(target)")
        }
        #expect(harness.received.isEmpty)
        // Path tricks stay on the API host.
        _ = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request("GET", "//evil.test/x")])
        _ = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request("GET", "/@evil.test/x")])
        #expect(harness.received.allSatisfy { URL(string: $0.url)?.host == harness.upstream.host })
    }

    @Test(arguments: [
        "GARBAGE\r\n\r\n",
        "POST /v1/messages HTTP/1.1\r\nNoColonHere\r\n\r\n",
        "POST /v1/messages HTTP/1.1\r\nContent-Length: -4\r\n\r\n",
        "POST /v1/messages HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n",
        "POST /v1/messages HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n7fffffffffffffff\r\n",
        "POST /v1/messages HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n\(String(RedactProxy.maxRequestBytes + 1, radix: 16))\r\n",
        "POST /v1/messages HTTP/1.1\r\nContent-Length: \(Int.max)\r\n\r\n",
        "POST /v1/messages SPDY/3\r\n\r\n",
    ])
    func malformedRequestsGetA400AndNothingIsForwarded(_ wire: String) async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let raw = try await RawHTTP.exchange(port: harness.port, [Data(wire.utf8)])
        let reply = try #require(RawHTTP.parse(raw))
        #expect(reply.status == 400)
        #expect(reply.text.contains("\"type\":\"error\""), "Claude Code gets an API-shaped error it can show")
        #expect(harness.received.isEmpty)
    }

    @Test func anOversizedHeaderIsRefusedNotBuffered() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let head = Data(("POST /v1/messages HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: RedactProxy.maxHeadBytes + 10)).utf8)
        let raw = try await RawHTTP.exchange(port: harness.port, [head])
        #expect(RawHTTP.parse(raw)?.status == 400)
    }

    @Test func aCompleteOversizedHeaderIsAlsoRejected() {
        let head = Data(("POST /v1/messages HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: RedactProxy.maxHeadBytes) + "\r\n\r\n").utf8)
        guard case .invalid = RedactProxy.parse(head) else { Issue.record("an oversized complete header was accepted"); return }
    }

    // MARK: - What comes back

    @Test func apiErrorsComeBackWithTheirStatusAndBody() async throws {
        let error = #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
        let harness = try await ProxyHarness.make(.init(status: 529, chunks: [error]))
        defer { harness.tearDown() }
        let reply = try #require(RawHTTP.parse(try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{}")])))
        #expect(reply.status == 529)
        #expect(reply.text == error)
    }

    @Test func aRedirectIsReturnedNotFollowed() async throws {
        let harness = try await ProxyHarness.make(.init(status: 307, headers: ["Location": "https://elsewhere.test/v1/messages"], chunks: []))
        defer { harness.tearDown() }
        let reply = try #require(RawHTTP.parse(try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{}")])))
        #expect(reply.status == 307)
        #expect(reply.head.contains("Location: https://elsewhere.test/v1/messages"))
        #expect(harness.received.count == 1)
    }

    @Test func anUnreachableAPIGivesA502ExplainingWhy() async throws {
        let harness = try await ProxyHarness.make(.init(failWith: .cannotConnectToHost))
        defer { harness.tearDown() }
        let reply = try #require(RawHTTP.parse(try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{}")])))
        #expect(reply.status == 502)
        #expect(reply.text.contains("couldn't reach"))
    }

    @Test func responseHeadersDropFramingAndClose() {
        let head = String(decoding: RedactProxy.responseHead(status: 200, headers: [
            "Content-Type": "text/event-stream", "Content-Length": "99", "Content-Encoding": "gzip",
            "Transfer-Encoding": "chunked", "request-id": "req_1",
        ]), as: UTF8.self)
        #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(head.contains("Content-Type: text/event-stream\r\n") && head.contains("request-id: req_1\r\n"))
        #expect(!head.contains("Content-Length") && !head.contains("gzip") && !head.contains("chunked"))
        #expect(head.hasSuffix("Connection: close\r\n\r\n"))
        #expect(String(decoding: RedactProxy.responseHead(status: 404, headers: [:]), as: UTF8.self).hasPrefix("HTTP/1.1 404 Error"))
    }

    /// Each SSE event must reach Claude Code as it lands, not when the reply ends.
    @Test func eventsStreamThroughAsTheyArrive() async throws {
        let events = (0..<4).map { "event: content_block_delta\ndata: {\"type\":\"ping\",\"n\":\($0)}\n\n" }
        let harness = try await ProxyHarness.make(.init(headers: ["Content-Type": "text/event-stream"], chunks: events, gap: 0.4))
        defer { harness.tearDown() }
        let started = Date()
        let firstByte = OSAllocatedUnfairLock<Date?>(initialState: nil)
        let raw = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{}")],
                                             onFirstByte: { firstByte.withLock { $0 = Date() } })
        let total = Date().timeIntervalSince(started)
        let first = try #require(firstByte.withLock { $0 }).timeIntervalSince(started)
        #expect(total >= 1.2, "the upstream took 1.2 s to finish")
        #expect(first < 0.6, "the first event arrived after \(first) s; it must not wait for the end")
        #expect(RawHTTP.parse(raw)?.text == events.joined())
    }

    @Test func writeGetsTheRealValueBackWhileBashKeepsTheReference() async throws {
        // The reference is only known after the request, so the reply is scripted from it.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-redact-proxy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let reference = SecretVault(directory: dir).reference(for: RedactFixtures.papi, type: "TOKEN")
        func event(_ json: String) -> String { "event: x\ndata: \(json)\n\n" }
        let write = #"{"file_path":"/tmp/.env","content":"TOKEN=\#(reference)"}"#
        let bash = #"{"command":"curl -H \"x-api-key: \#(reference)\" https://api"}"#
        func deltas(_ index: Int, _ json: String) -> [String] {
            stride(from: 0, to: json.count, by: 9).map { start in
                let piece = String(json.dropFirst(start).prefix(9))
                let data = try! JSONSerialization.data(withJSONObject: ["type": "content_block_delta", "index": index,
                                                                        "delta": ["type": "input_json_delta", "partial_json": piece]],
                                                       options: .withoutEscapingSlashes)
                return event(String(decoding: data, as: UTF8.self))
            }
        }
        let chunks = [event(#"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","name":"Write","input":{}}}"#)]
            + deltas(0, write) + [event(#"{"type":"content_block_stop","index":0}"#)]
            + [event(#"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","name":"Bash","input":{}}}"#)]
            + deltas(1, bash) + [event(#"{"type":"content_block_stop","index":1}"#)]
        let upstream = ScriptedUpstream.register(.init(headers: ["Content-Type": "text/event-stream"], chunks: chunks))
        defer { ScriptedUpstream.forget(upstream) }
        let vault = SecretVault(directory: dir)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedUpstream.self]
        let proxy = try RedactProxy(port: 0, upstream: upstream, configuration: config,
                                    redact: { SecretRedactor.redactJSON($0, known: vault.known, reference: vault.reference(for:type:)) },
                                    restore: { input, _ in SecretRedactor.restoreJSON(input, known: vault.known) }, onRequest: { _, _, _ in })
        defer { proxy.stop() }
        let port: UInt16 = try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            proxy.start { result in if once.claim() { c.resume(with: result) } }
        }
        let reply = try #require(RawHTTP.parse(try await RawHTTP.exchange(port: port, [RawHTTP.request(body: "{}")])))

        var inputs: [Int: String] = [:]
        for line in reply.text.split(separator: "\n") where line.hasPrefix("data: ") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any],
                  let index = json["index"] as? Int, let delta = json["delta"] as? [String: Any],
                  let partial = delta["partial_json"] as? String else { continue }
            inputs[index, default: ""] += partial
        }
        let written = try #require(try JSONSerialization.jsonObject(with: Data((inputs[0] ?? "").utf8)) as? [String: String])
        #expect(written == ["file_path": "/tmp/.env", "content": "TOKEN=\(RedactFixtures.papi)"], "the file gets the real value")
        #expect(inputs[1] == bash, "the shell resolves the reference itself")
    }

    @Test func anAPIThatDropsMidStreamEndsTheReplyInsteadOfHanging() async throws {
        let harness = try await ProxyHarness.make(.init(headers: ["Content-Type": "text/event-stream"],
                                                        chunks: ["event: a\ndata: {}\n\n", "event: b\ndata: {}\n\n"],
                                                        gap: 0.3, dropBefore: 1))
        defer { harness.tearDown() }
        let started = Date()
        let reply = try #require(RawHTTP.parse(try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{}")], timeout: 8)))
        #expect(reply.status == 200)
        #expect(reply.text == "event: a\ndata: {}\n\n", "what arrived is delivered, then the connection closes")
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func aClientThatHangsUpStopsTheUpstreamAndTheProxyKeepsServing() async throws {
        let events = (0..<30).map { "event: e\ndata: {\"n\":\($0)}\n\n" }
        let harness = try await ProxyHarness.make(.init(headers: ["Content-Type": "text/event-stream"], chunks: events, gap: 0.1))
        defer { harness.tearDown() }
        _ = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{}")], readLimit: 1)   // read a byte, hang up
        try await Task.sleep(for: .seconds(1.5))
        #expect(ScriptedUpstream.abandoned(harness.upstream) == 1, "the API reply is cancelled, not drained for nobody")
        let next = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{}")], timeout: 10)
        #expect(RawHTTP.parse(next)?.status == 200)
    }

    // MARK: - Lifecycle and isolation

    @Test func afterStopThePortRefusesConnections() async throws {
        let harness = try await ProxyHarness.make()
        harness.tearDown()
        try await Task.sleep(for: .milliseconds(200))
        await #expect(throws: (any Error).self) {
            _ = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{}")], timeout: 2)
        }
    }

    @Test func aSecondProxyOnATakenPortReportsFailure() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let second = try RedactProxy(port: harness.port, upstream: harness.upstream,
                                     redact: { _ in nil }, onRequest: { _, _, _ in })
        defer { second.stop() }
        let result: Result<UInt16, Error> = await withCheckedContinuation { (continuation: CheckedContinuation<Result<UInt16, Error>, Never>) in
            let once = Once()
            second.start { result in if once.claim() { continuation.resume(returning: result) } }
        }
        guard case .failure = result else { Issue.record("two listeners on one port"); return }
    }

    @Test func itOnlyListensOnLoopbackIPv4() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        var addresses = ["::1"]
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let first = list {
            defer { freeifaddrs(list) }
            for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
                guard let address = pointer.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                let ip = String(cString: host)
                if ip != "127.0.0.1" { addresses.append(ip) }
            }
        }
        for address in addresses {
            let connection = NWConnection(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: harness.port)!, using: .tcp)
            let timer = DispatchWorkItem { connection.cancel() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: timer)
            await #expect(throws: (any Error).self, "reachable on \(address)") { try await RawHTTP.connect(connection) }
            timer.cancel()
            connection.cancel()
        }
    }
}
