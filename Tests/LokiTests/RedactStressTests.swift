import Darwin
import Foundation
import os
import Testing
@testable import Loki

/// Redact sits in front of every Claude Code request, so it must stay fast on
/// any text and hold up under load. Budgets are ~10× the measured time, so a
/// slow machine or parallel tests don't flake them, but a quadratic pattern
/// (minutes at 200 k characters before the fix) fails at once.
struct RedactStressTests {
    private static func seconds(_ work: () -> Void) -> Double {
        let duration = ContinuousClock().measure(work)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// CPU time of this thread only: being descheduled by parallel tests or a
    /// build doesn't count, so it can't pass for super-linear growth.
    private static func cpuSeconds(_ work: () -> Void) -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
    }

    private static func redactAll(_ text: String) -> [String: Int] {
        SecretRedactor.redact(text, known: []) { _, type in "$(cat /s/\(type))" }.caught
    }

    /// Inputs that made a built-in pattern quadratic before (found by fuzzing),
    /// plus the shapes real requests are full of.
    static let adversarial: [(name: String, unit: String)] = [
        ("dotted run", "a."), ("eyJ run", "eyJ"), ("sk- run", "sk-"), ("token run", "token"),
        ("api_key run", "api_key_"), ("=pass run", "=pass"), ("+token= run", "+token="),
        ("token=glpat- run", "token=glpat-"), ("aB1+ run", "aB1+"), ("xoxb- run", "xoxb-"),
        ("PEM BEGIN without END", "-----BEGIN PRIVATE KEY-----\nabc\n"), ("KEY run", "KEY"),
        ("base64-ish", "Zq8/Lm3+Rt"), ("hex", "3f9a1c2b4d"), ("words", "the value of "), ("newlines", "x=1\n"),
        ("every line a named-rule candidate", "api_key: short\n"),
    ]

    @Test(arguments: adversarial)
    func everyBuiltInPatternStaysLinear(_ input: (name: String, unit: String)) {
        let small = String(repeating: input.unit, count: 25_000 / input.unit.count)
        let large = String(repeating: input.unit, count: 100_000 / input.unit.count)
        // Fastest of five interleaved rounds of CPU time, so other tests running in
        // parallel (or a busy machine) don't look like quadratic growth.
        var tSmall = Double.infinity, tLarge = Double.infinity
        for _ in 0..<5 {
            tSmall = min(tSmall, Self.cpuSeconds { _ = Self.redactAll(small) })
            tLarge = min(tLarge, Self.cpuSeconds { _ = Self.redactAll(large) })
        }
        #expect(tLarge < 1.5, "\(input.name): \(tLarge) s for 100 k characters")
        // 4× the text: linear ≈ 4×, quadratic ≈ 16×. Tiny times are noise, so floor at 5 ms.
        #expect(tLarge / max(tSmall, 0.005) < 10, "\(input.name): \(tSmall) s → \(tLarge) s")
    }

    /// A long Claude Code session: prose, code, tool results, a base64 image,
    /// and 24 secrets spread through about a megabyte.
    @Test func aOneMegabyteConversationIsRedactedCompletelyAndQuickly() throws {
        let secrets = Array(RedactFixtures.corpus.filter { $0.secret != RedactFixtures.pem }.prefix(16)) + RedactFixtures.corpus.suffix(1)
        var messages: [[String: Any]] = []
        let prose = String(repeating: "We refactored the parser so tokens stream faster; see notes in README.md. ", count: 40)
        let code = String(repeating: "func handle(_ request: Request) -> Response { let total = items.count + 1; return .ok }\n", count: 30)
        let minified = (0..<400).map { "a\($0).b.c(d,e)" }.joined(separator: ";")
        let image = Data((0..<60_000).map { UInt8($0 % 251) }).base64EncodedString()
        for turn in 0..<80 {
            let secret = secrets[turn % secrets.count]
            messages.append(["role": "user", "content": [["type": "text", "text": prose + "\n" + secret.line]]])
            messages.append(["role": "assistant", "content": [["type": "tool_use", "id": "t\(turn)", "name": "Read", "input": ["file_path": "/x.swift"]]]])
            messages.append(["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "t\(turn)", "content": [["type": "text", "text": code + minified]]],
                ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": turn == 0 ? image : "AAAA"]],
            ]])
        }
        let body = try JSONSerialization.data(withJSONObject: ["system": "You are Claude Code.", "messages": messages])
        #expect(body.count > 900_000)
        var result: (data: Data, caught: [String: Int])?
        let elapsed = Self.seconds { result = SecretRedactor.redactJSON(body, known: []) { _, type in "$(cat /s/\(type))" } }
        let out = String(decoding: try #require(result).data, as: UTF8.self)
        for secret in secrets { #expect(!out.contains(secret.secret)) }
        #expect(result?.caught.values.reduce(0, +) ?? 0 >= 80)
        #expect(out.contains(image), "base64 attachments are skipped, not scanned")
        // Measured ≈ 0.4 s per MB (0.8 s before the named-secret rule went per line).
        #expect(elapsed < 10, "\(elapsed) s for \(body.count) bytes")
    }

    @Test func hundredsOfKnownValuesStillRedactQuickly() {
        let known = (0..<300).map { SecretRedactor.Known(value: "known-\($0)-" + RedactFixtures.papi, type: "K\($0)", reference: "$(cat /s/K\($0))") }
        let text = (0..<3_000).map { "line \($0) " + ($0 % 10 == 0 ? known[$0 % 300].value : "nothing here at all") }.joined(separator: "\n")
        var out = ""
        let elapsed = Self.seconds { out = SecretRedactor.redact(text, known: known) { _, type in type }.text }
        #expect(!known.contains { out.contains($0.value) })
        #expect(elapsed < 3, "\(elapsed) s")
    }

    // MARK: - Vault under contention

    @Test func theVaultHandsOutOneReferencePerValueUnderHeavyConcurrency() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-redact-stress-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = SecretVault(directory: dir)
        let references = OSAllocatedUnfairLock(initialState: [String: Set<String>]())
        DispatchQueue.concurrentPerform(iterations: 2_000) { i in
            let value = "value-\(i % 250)-" + RedactFixtures.papi       // each value requested 8 times, from many threads
            let reference = vault.reference(for: value, type: "T")
            references.withLock { $0[value, default: []].insert(reference) }
        }
        let map = references.withLock { $0 }
        #expect(map.count == 250)
        #expect(map.values.allSatisfy { $0.count == 1 }, "a value never gets two references")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 250)
        for (value, refs) in map {
            let path = String(refs.first!.dropFirst(6).dropLast())
            #expect(try String(contentsOfFile: path, encoding: .utf8) == value)
        }
    }

    // MARK: - Proxy under load

    @Test func fortyEightParallelRequestsEachKeepTheirOwnSecret() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let secrets = (0..<48).map { "Z\($0)x" + RedactFixtures.papi }
        let statuses = try await withThrowingTaskGroup(of: Int.self) { group in
            for secret in secrets {
                group.addTask {
                    let body = "{\"system\":\"s\",\"messages\":[{\"role\":\"user\",\"content\":\"x-api-key: \(secret)\"}]}"
                    let raw = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(headers: [("Content-Type", "application/json")], body: body)], timeout: 20)
                    return RawHTTP.parse(raw)?.status ?? 0
                }
            }
            return try await group.reduce(into: [Int]()) { $0.append($1) }
        }
        #expect(statuses.count == 48 && statuses.allSatisfy { $0 == 200 })
        let bodies = harness.received.map { String(decoding: $0.body, as: UTF8.self) }
        #expect(bodies.count == 48)
        for secret in secrets { #expect(!bodies.contains { $0.contains(secret) }) }
        // Each request carries its own secret's reference, and only that one.
        let known = harness.vault.known
        for secret in secrets {
            let reference = try #require(known.first { $0.value == secret }).reference
            #expect(bodies.filter { $0.contains(reference) }.count == 1, "no request got another request's reference")
        }
        #expect(harness.vault.known.count == 48)
    }

    @Test func threeHundredSequentialRequestsLeakNoSockets() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        func openFiles() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
        // Warm up URLSession and the listener first.
        for _ in 0..<5 { _ = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{}")]) }
        let before = openFiles()
        var failures = 0
        for _ in 0..<300 {
            let raw = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(body: "{\"messages\":[]}")], timeout: 10)
            if RawHTTP.parse(raw)?.status != 200 { failures += 1 }
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(failures == 0)
        #expect(openFiles() - before < 40, "open files went from \(before) to \(openFiles()); other tests run in parallel, so some drift is allowed")
    }

    @Test func aSixteenMegabyteRequestIsForwardedAndRedacted() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        let filler = String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ", count: 290_000)
        let body = try JSONSerialization.data(withJSONObject: ["system": "s", "messages": [
            ["role": "user", "content": filler],
            ["role": "user", "content": "and finally TOKEN=\(RedactFixtures.papi)"],
        ]])
        #expect(body.count > 16_000_000)
        let started = Date()
        let raw = try await RawHTTP.exchange(port: harness.port, [RawHTTP.request(headers: [("Content-Type", "application/json")],
                                                                                   body: String(decoding: body, as: UTF8.self))], timeout: 60)
        let elapsed = Date().timeIntervalSince(started)
        #expect(RawHTTP.parse(raw)?.status == 200)
        let sent = try #require(harness.received.first).body
        #expect(sent.count > 16_000_000)
        #expect(sent.range(of: Data(RedactFixtures.papi.utf8)) == nil, "a secret at the very end is still caught")
        // Measured ≈ 16 s: redaction runs at about 1 MB/s.
        #expect(elapsed < 45, "\(elapsed) s")
    }
}

/// Long-running checks, opt-in: `LOKI_STRESS=1 swift test … --filter RedactSoakTests`.
/// Run alone: they measure the whole test process's CPU and memory.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LOKI_STRESS"] == "1"), .serialized)
struct RedactSoakTests {
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    private static func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }

    /// Bytes malloc holds for live objects (RSS also counts pages it merely kept).
    private static func liveMB() -> Double {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Double(stats.size_in_use) / 1_048_576
    }

    @Test func anIdleProxyUsesNoCPU() async throws {
        let harness = try await ProxyHarness.make()
        defer { harness.tearDown() }
        try await Task.sleep(for: .seconds(1))
        let before = Self.cpuSeconds()
        try await Task.sleep(for: .seconds(5))
        let used = Self.cpuSeconds() - before
        print("idle: \(Int(used * 1000)) ms CPU over 5 s")
        #expect(used < 0.05, "an idle listener must not poll: \(used) s CPU in 5 s")
    }

    /// Five rounds of 400 requests, 16 at a time. A leak in the proxy would add
    /// its own growth every round. Note: the same client against a bare
    /// NWListener echo server (no proxy) also grows ~3 MB per 400 connections
    /// (Network.framework), so this bounds growth rather than expecting zero.
    @Test func twoThousandRequestsAtSixteenWideKeepLatencyAndMemoryFlat() async throws {
        let harness = try await ProxyHarness.make(.init(headers: ["Content-Type": "text/event-stream"],
                                                        chunks: (0..<20).map { "event: e\ndata: {\"n\":\($0)}\n\n" }, records: false))
        defer { harness.tearDown() }
        let body = "{\"system\":\"s\",\"messages\":[{\"role\":\"user\",\"content\":\"" + String(repeating: "context ", count: 4_000) + " TOKEN=\(RedactFixtures.papi)\"}]}"
        let request = RawHTTP.request(headers: [("Content-Type", "application/json")], body: body)
        var memory = [Self.residentMB()]
        var live = [Self.liveMB()]
        var latencies: [Double] = []
        let rounds = Int(ProcessInfo.processInfo.environment["LOKI_SOAK_ROUNDS"] ?? "") ?? 5   // longer runs: LOKI_SOAK_ROUNDS=20
        for _ in 0..<rounds {
            let round = try await withThrowingTaskGroup(of: [Double].self) { group in
                for _ in 0..<16 {
                    group.addTask {
                        var times: [Double] = []
                        for _ in 0..<25 {
                            let started = Date()
                            let raw = try await RawHTTP.exchange(port: harness.port, [request], timeout: 30)
                            // A failed request records -1; one #expect per request would itself grow memory.
                            times.append(RawHTTP.parse(raw)?.status == 200 ? Date().timeIntervalSince(started) : -1)
                        }
                        return times
                    }
                }
                return try await group.reduce(into: [Double]()) { $0 += $1 }
            }
            latencies += round
            memory.append(Self.residentMB())
            live.append(Self.liveMB())
        }
        #expect(!latencies.contains(-1), "\(latencies.filter { $0 < 0 }.count) requests failed")
        latencies.sort()
        let p50 = latencies[latencies.count / 2], p99 = latencies[latencies.count * 99 / 100]
        print("soak: \(latencies.count) requests · p50 \(Int(p50 * 1000)) ms · p99 \(Int(p99 * 1000)) ms · RSS by round \(memory.map { Int($0) }) MB · live \(live.map { Int($0) }) MB")
        #expect(latencies.count == rounds * 400)
        #expect(p99 < 2)
        let lastRounds = memory[memory.count - 1] - memory[memory.count - 3]
        #expect(lastRounds < 20, "memory still growing after warm-up: \(memory.map { Int($0) }) MB")
        #expect(harness.vault.known.count == 1, "the same secret maps to one file however often it's sent")
    }
}
