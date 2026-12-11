import Foundation
import Testing
@testable import Loki

/// Fixture secrets, built by concatenation so no secret-shaped literal sits in
/// the repo (push protection, scanners). One per rule family.
enum RedactFixtures {
    static let anthropic = "sk-" + "ant-" + "api03-" + String(repeating: "Ab3d", count: 8)
    static let openAI = "sk-" + "proj-" + String(repeating: "Xy7z", count: 6)
    static let awsID = "AKIA" + "Z7Q2" + "M4XK" + "P9WD" + "L3TB"
    static let awsSecret = String(repeating: "aB3/", count: 10)
    static let github = "gh" + "p_" + String(repeating: "aB3x", count: 9)
    static let google = "AIza" + "Sy" + String(repeating: "Ab3_", count: 8) + "x"
    static let slack = "xox" + "b-" + "1234567890-" + "AbCdEfGh"
    static let gitlab = "gl" + "pat-" + String(repeating: "Ab3d", count: 5)
    static let npm = "npm" + "_" + String(repeating: "Ab3d", count: 9)
    static let stripe = "sk" + "_live_" + String(repeating: "Ab3d", count: 4)
    static let jwt = "eyJ" + "hbGciOiJIUzI1NiJ9" + ".eyJ" + "zdWIiOiIxIn0" + ".sig" + "nature_123"
    static let bearerValue = String(repeating: "Ab3d.Ef5g", count: 3)
    static let urlPassword = "S3cr3t" + "Pass99"
    static let webhookPath = "T000/B000/" + String(repeating: "Ab3d", count: 6)
    static let envPassword = "p@ss" + "W0rd!xyz"
    static let papi = "f3c9" + "a8b2e1d047" + "6b5c9e2f"
    static let groq = "gsk" + "_" + String(repeating: "Ab3d", count: 10)
    static let pem = "-----BEGIN " + "PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASC\nAbCdEf0123456789\n-----END " + "PRIVATE KEY-----"

    /// One line per family, each the way it shows up in real files and commands.
    static let corpus: [(line: String, secret: String)] = [
        ("ANTHROPIC_API_KEY=\(anthropic)", anthropic),
        ("client = OpenAI(api_key=\"\(openAI)\")", openAI),
        ("aws_access_key_id = \(awsID)", awsID),
        ("secret: \(awsSecret)", awsSecret),
        ("git clone https://\(github)@github.com/org/repo", github),
        ("const maps = '\(google)'", google),
        ("SLACK_BOT=\(slack)", slack),
        ("export GITLAB=\(gitlab)", gitlab),
        ("//registry.npmjs.org/:_authToken=\(npm)", npm),
        ("stripe.api_key = '\(stripe)'", stripe),
        ("Authorization: Bearer \(bearerValue)", bearerValue),
        ("DATABASE_URL=postgres://admin:\(urlPassword)@db.internal:5432/app", urlPassword),
        ("curl -X POST https://hooks.slack.com/services/\(webhookPath)", webhookPath),
        ("DB_PASSWORD=\(envPassword)", envPassword),
        ("x-api-key: \(papi)", papi),
        ("INSERT INTO keys VALUES ('\(groq)');", groq),
        ("token = \(jwt)", jwt),
        (pem, pem),
    ]
}

/// Everything the redactor, vault, settings transforms and tool-call restorer
/// promise, at the edges: every family, Unicode, JSON shapes, ordinary code
/// left alone, shell references that really resolve, and concurrency.
struct RedactEdgeTests {
    private func redact(_ text: String, known: [SecretRedactor.Known] = [], custom: [SecretRedactor.Rule] = [])
        -> (text: String, caught: [String: Int]) {
        SecretRedactor.redact(text, known: known, custom: custom) { _, type in "$(cat /s/\(type))" }
    }

    private func tempDir(_ name: String = "vault") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("loki-redact-\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - Every family, one request

    @Test(arguments: RedactFixtures.corpus)
    func everyFamilyIsHiddenAndTheLineStillReads(_ entry: (line: String, secret: String)) {
        let result = redact(entry.line)
        #expect(!result.text.contains(entry.secret), "the secret never leaves the machine")
        #expect(result.text.contains("$(cat /s/"), "a shell reference takes its place")
        #expect(result.caught.values.reduce(0, +) >= 1)
    }

    @Test func aWholeFileOfSecretsIsCaughtOnceEachAndIsStableOnASecondPass() {
        let file = RedactFixtures.corpus.map(\.line).joined(separator: "\n")
        let once = redact(file)
        for (_, secret) in RedactFixtures.corpus { #expect(!once.text.contains(secret)) }
        let twice = redact(once.text)
        #expect(twice.text == once.text, "references are never matched again")
        #expect(twice.caught.isEmpty)
    }

    @Test func repeatedSecretsAreCountedEachTime() {
        let text = "TOKEN=\(RedactFixtures.papi)\nretry with TOKEN=\(RedactFixtures.papi)\n"
        let result = redact(text)
        #expect(result.caught == ["TOKEN": 2])
        #expect(result.text.components(separatedBy: "$(cat /s/TOKEN)").count == 3)
    }

    // MARK: - Unicode

    @Test func unicodeAroundASecretIsKeptExactly() {
        let text = "密钥 🔑 TOKEN=\(RedactFixtures.papi) ✅ é\u{301}"
        #expect(redact(text).text == "密钥 🔑 TOKEN=$(cat /s/TOKEN) ✅ é\u{301}")
        let known = SecretRedactor.Known(value: "pässwört-🔒-2024", type: "MINE", reference: "$(cat /s/MINE)")
        #expect(redact("login with pässwört-🔒-2024 now", known: [known]).text == "login with $(cat /s/MINE) now")
    }

    // MARK: - Ordinary text is left alone

    /// Code, IDs and docs that look a little like secrets. Hiding any of them
    /// would break what Claude Code is editing.
    @Test(arguments: [
        "let token = process.env.S3_TOKEN",
        "const hashed = hashPassword(pw1)",
        "commit 3f9a1c2b4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f90",
        "id: 550e8400-e29b-41d4-a716-446655440000",
        "color: #1a2b3c; version: 1.2.3-beta.4",
        "arn:aws:secretsmanager:us-east-1:123456789012:secret:prod/db-AbCdEf",
        "<TextInput keyboardType=\"numeric\" secureTextEntry />",
        "    api_key=org.api_key,",
        "see https://example.com/docs/path?page=2#token",
        "import { SkFoldingCube } from 'sk-folding-cube'",
        "password: ${DB_PASSWORD}",
        "TOKEN=$GITHUB_TOKEN",
        "SECRET_KEY_PATH=~/.ssh/id_rsa",
        "final class URLSessionConfigurationDelegateHandlerFactoryImpl {}",
        "<img src=\"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==\">",
        "API_KEY=your_api_key_here",
        "token: mock-token-123456",
        "AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
        "The quick brown fox jumps over the lazy dog, then naps for 20 minutes.",
    ])
    func ordinaryCodeAndPlaceholdersAreNotTouched(_ line: String) {
        let result = redact(line)
        #expect(result.text == line)
        #expect(result.caught.isEmpty)
    }

    // MARK: - Line shortcut

    /// Every capture range of every match, whole-text scan vs lines-only scan.
    private func lineScanFindsTheSame(_ text: String) throws -> Bool {
        let rule = try #require(SecretRedactor.rules.first { $0.lineFilter != nil })
        func ranges(_ matches: [NSTextCheckingResult]) -> [NSRange] {
            matches.flatMap { m in (0..<m.numberOfRanges).map { m.range(at: $0) } }
        }
        let ns = text as NSString
        let whole = rule.regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return ranges(whole) == ranges(SecretRedactor.lineMatches(rule.regex, filter: rule.lineFilter!, in: ns))
    }

    /// The named-secret rule only scans lines with a name and `:`/`=`. A secret
    /// the whole-text scan would catch but the shortcut skips leaks, so the two
    /// must agree at every line edge: first and last line, every kind of line
    /// break, a lookbehind or `$` right at the break, case-folded names.
    @Test(arguments: [
        "TOKEN=\(RedactFixtures.papi)",
        "first\nTOKEN=\(RedactFixtures.papi)\nlast",
        "a=\nTOKEN=\(RedactFixtures.papi)",                                   // `=` before the break isn't a value char of this line
        "url:\n_authToken=\(RedactFixtures.papi)",                            // `(?<=:)` can't see across the break
        "x\r\nTOKEN=\(RedactFixtures.papi)\r\nAPI_KEY: \(RedactFixtures.papi)\r",
        "x\u{2028}TOKEN=\(RedactFixtures.papi)\u{85}secret=\(RedactFixtures.papi)\u{2029}",
        "\"api_key\"\t:\t\"\(RedactFixtures.papi)\", \"password\": \"\(RedactFixtures.papi)\"",
        "API_\u{212A}EY=\(RedactFixtures.papi)",                              // Kelvin sign folds to k
        "TOKEN=\(RedactFixtures.papi)\nTOKEN=\(RedactFixtures.papi)\n\nTOKEN=x\n",
        "pass=" + String(repeating: "a", count: 600) + "1\nTOKEN=\(RedactFixtures.papi)",   // look-ahead limit at the line end
        "tokens stream faster; see notes\nlet total = items.count + 1",
    ])
    func theNamedRuleFindsTheSameOnLinesAsOnTheWholeText(_ text: String) throws {
        #expect(try lineScanFindsTheSame(text))
    }

    /// Random mixes of names, separators, quotes, every kind of whitespace and
    /// case-folding letters; seeded so a failure reproduces.
    @Test func theNamedRuleFindsTheSameOnLinesForRandomText() throws {
        struct SplitMix: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        let pieces = ["api_key", "API-KEY", "token", "secret", "pass", "password", "PASSWD", "pwd", "private_key", "\u{212A}", "\u{17F}ecret", "paß",
                      "=", ":", " = ", ": ", "\t", " ", "\"", "'", "`", "\n", "\r\n", "\r", "\u{2028}", "\u{85}", "\u{A0}", "\u{0B}", "\u{0C}",
                      RedactFixtures.papi, "abc123XYZ789", "Zq8/Lm3+Rt", "$X", "{", "(", ".", ",", ";", "&", "-", "_", "x", "9", "@", "+", "é"]
        var random = SplitMix(state: 2026)
        for _ in 0..<3_000 {
            let text = (0..<Int.random(in: 1...40, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            #expect(try lineScanFindsTheSame(text), "\(text.debugDescription)")
        }
    }

    @Test func placeholderSkipIsForShortValuesAndBuiltInsOnly() {
        #expect(SecretRedactor.isPlaceholder("mock-token-123"))
        #expect(SecretRedactor.isPlaceholder("your_key"))
        let long = "example" + String(repeating: "Ab3d", count: 15)       // 67 chars: a real key can contain "example"
        #expect(!SecretRedactor.isPlaceholder(long))
        // Your own pattern hides even a placeholder-looking value.
        let mine = try! SecretRedactor.customRule(name: "Mine", pattern: "MINE-[a-z0-9-]{8,}")
        #expect(redact("MINE-mock-12345678", custom: [mine]).text == "$(cat /s/MINE)")
    }

    @Test func typeNamesAreFileSafe() {
        #expect(SecretRedactor.typeName("x-api-key") == "X_API_KEY")
        #expect(SecretRedactor.typeName("") == "SECRET")
        #expect(SecretRedactor.typeName("a/b c$d") == "A_B_C_D")
        #expect(SecretRedactor.typeName(String(repeating: "k", count: 60)).count == 40)
    }

    // MARK: - Known values

    @Test func knownValuesWithRegexCharactersAreReplacedLiterally() {
        let value = "p@ss.w0rd+(x)*[y]$"
        let known = SecretRedactor.Known(value: value, type: "MINE", reference: "$(cat /s/MINE)")
        let result = redact("a=\(value); b=\(value)", known: [known])
        #expect(result.text == "a=$(cat /s/MINE); b=$(cat /s/MINE)")
        #expect(result.caught["MINE"] == 2)
        #expect(redact("p@ssXw0rd+(x)", known: [known]).caught.isEmpty, "no regex meaning: . is a dot")
    }

    // MARK: - JSON bodies

    @Test func jsonKeysNumbersAndStructureSurviveOnlyStringValuesChange() throws {
        let body: [String: Any] = [
            "model": "claude", "max_tokens": 1024, "stream": true, "metadata": NSNull(),
            "system": "You are helpful.",
            "messages": [["role": "user", "content": [
                ["type": "text", "text": "use TOKEN=\(RedactFixtures.papi)"],
                ["type": "tool_result", "content": [["type": "text", "text": "DB_PASSWORD=\(RedactFixtures.envPassword)"]]],
            ]]],
            "TOKEN=\(RedactFixtures.papi)": "a key that looks like a secret is a key, not a value",
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        let result = try #require(SecretRedactor.redactJSON(data, known: []) { _, type in "$(cat /s/\(type))" })
        let out = try #require(try JSONSerialization.jsonObject(with: result.data) as? [String: Any])
        #expect(out["max_tokens"] as? Int == 1024)
        #expect(out["stream"] as? Bool == true)
        #expect(out["metadata"] is NSNull)
        #expect(out.keys.contains("TOKEN=\(RedactFixtures.papi)"), "object keys are never rewritten")
        let text = String(decoding: result.data, as: UTF8.self)
        #expect(!text.contains(RedactFixtures.envPassword))
        #expect(text.components(separatedBy: RedactFixtures.papi).count == 2, "only the key keeps it")
        #expect(result.caught == ["TOKEN": 1, "DB_PASSWORD": 1])
        #expect((out["system"] as? String)?.hasSuffix(SecretRedactor.referenceNote) == true)
    }

    @Test func aTopLevelStringBodyIsHandledAndGarbageIsLeftAlone() throws {
        let fragment = try JSONSerialization.data(withJSONObject: "TOKEN=\(RedactFixtures.papi)", options: .fragmentsAllowed)
        let result = try #require(SecretRedactor.redactJSON(fragment, known: []) { _, _ in "$(cat /s/X)" })
        #expect(String(decoding: result.data, as: UTF8.self) == "\"TOKEN=$(cat /s/X)\"")
        #expect(SecretRedactor.redactJSON(Data("{\"a\":".utf8), known: []) { _, _ in "" } == nil)
        #expect(SecretRedactor.redactJSON(Data([0xFF, 0xFE, 0x00]), known: []) { _, _ in "" } == nil)
    }

    @Test func theReferenceNoteIsAddedOncePerRequestWhateverTheSystemShape() throws {
        func system(_ body: [String: Any]) throws -> Any? {
            let data = try JSONSerialization.data(withJSONObject: body)
            let out = try #require(SecretRedactor.redactJSON(data, known: []) { _, _ in "$(cat /s/X)" })
            return (try JSONSerialization.jsonObject(with: out.data) as? [String: Any])?["system"]
        }
        let message = [["role": "user", "content": "TOKEN=\(RedactFixtures.papi)"]]
        let blocks = try #require(try system(["system": [["type": "text", "text": "base"]], "messages": message]) as? [[String: Any]])
        #expect(blocks.count == 2 && blocks[0]["text"] as? String == "base", "cached system blocks keep their prefix")
        #expect(blocks[1]["text"] as? String == SecretRedactor.referenceNote)
        #expect(try system(["messages": message]) == nil, "no system prompt: nothing added")
    }

    // MARK: - Restoring tool calls

    @Test func restoreIsTheExactInverseForEveryFamily() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = SecretVault(directory: dir)
        for (line, secret) in RedactFixtures.corpus {
            let input = try JSONSerialization.data(withJSONObject: ["file_path": "/tmp/.env", "content": line])
            let redacted = try #require(SecretRedactor.redactJSON(input, known: vault.known, reference: vault.reference(for:type:)))
            let sent = String(decoding: redacted.data, as: UTF8.self)
            #expect(!sent.contains(secret))
            let back = try #require(SecretRedactor.restoreJSON(sent, known: vault.known))
            let object = try #require(try JSONSerialization.jsonObject(with: Data(back.utf8)) as? [String: String])
            #expect(object["content"] == line, "Write/Edit put the real value back byte for byte")
        }
        #expect(SecretRedactor.restoreJSON("{\"command\":\"ls\"}", known: vault.known) == nil, "nothing to restore: unchanged")
        #expect(SecretRedactor.restoreJSON("{\"x\":\"$(cat /nowhere/X-1)\"}", known: vault.known) == nil,
                "an unknown reference stays as written")
    }

    @Test func streamedToolCallsAreHeldPerIndexAndBashStreamsThrough() throws {
        let reference = "$(cat /s/TOKEN)"
        var restorer = ToolInputRestorer { input in
            input.contains(reference) ? input.replacingOccurrences(of: reference, with: "REAL") : nil
        }
        func event(_ json: String) -> String { "event: x\ndata: \(json)\n\n" }
        let writeStart = event(#"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","name":"Write","input":{}}}"#)
        let bashStart = event(#"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","name":"Bash","input":{}}}"#)
        let text = event(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hi"}}"#)
        #expect(restorer.process(writeStart) == writeStart)
        #expect(restorer.process(bashStart) == bashStart)
        // Interleaved deltas: Write is held, Bash and text stream straight through.
        #expect(restorer.process(event(#"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"content\":\"$(cat /s/"}}"#)) == "")
        let bashDelta = event(#"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"command\":\"echo $(cat /s/TOKEN)\"}"}}"#)
        #expect(restorer.process(bashDelta) == bashDelta, "the shell reads the file itself")
        #expect(restorer.process(text) == text)
        #expect(restorer.process(event(#"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"TOKEN)\"}"}}"#)) == "")
        let stop = event(#"{"type":"content_block_stop","index":1}"#)
        let flushed = restorer.process(stop)
        #expect(flushed.hasSuffix(stop), "the stop event still follows")
        #expect(flushed.contains(#""partial_json":"{\"content\":\"REAL\"}""#))
        #expect(restorer.restored == 1)
        // An event that isn't JSON passes untouched.
        #expect(restorer.process("event: ping\ndata: not json\n\n") == "event: ping\ndata: not json\n\n")
    }

    @Test func aHeldToolCallWithNothingToRestoreIsReleasedUnchanged() {
        var restorer = ToolInputRestorer { _ in nil }
        _ = restorer.process("data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"tool_use\",\"name\":\"Edit\"}}\n\n")
        _ = restorer.process("data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"a\\\":1}\"}}\n\n")
        let out = restorer.process("data: {\"type\":\"content_block_stop\",\"index\":0}\n\n")
        #expect(out.contains(#""partial_json":"{\"a\":1}""#))
        #expect(restorer.restored == 0)
    }

    // MARK: - Custom patterns

    @Test func customPatternsAreVettedBeforeTheyCanRun() {
        #expect(throws: SecretRedactor.PatternProblem.invalid) { try SecretRedactor.customRule(name: "x", pattern: "") }
        #expect(throws: SecretRedactor.PatternProblem.invalid) { try SecretRedactor.customRule(name: "x", pattern: "(unclosed") }
        #expect(throws: SecretRedactor.PatternProblem.invalid) { try SecretRedactor.customRule(name: "x", pattern: String(repeating: "a", count: 301)) }
        #expect(throws: SecretRedactor.PatternProblem.matchesOrdinaryText) { try SecretRedactor.customRule(name: "x", pattern: "\\w+") }
        #expect(throws: SecretRedactor.PatternProblem.tooSlow) { try SecretRedactor.customRule(name: "x", pattern: "(a+)+b") }
        let rule = try? SecretRedactor.customRule(name: "papi key", pattern: "PAPI-Key: (\\w{12,})")
        #expect(rule?.type == "PAPI_KEY" && rule?.valueGroup == 1)
    }

    // MARK: - Vault

    @Test func theVaultFolderOnlyAppearsWithTheFirstSecretAndIsPrivate() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = SecretVault(directory: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.path), "people who never use Redact get no folder")
        _ = vault.known
        _ = vault.entries()
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        _ = vault.reference(for: RedactFixtures.papi, type: "TOKEN")
        let perms = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber
        #expect(perms?.intValue == 0o700)
        #expect(try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    /// The promise behind every reference: a shell command written with it gets
    /// the exact value, whatever characters it holds.
    @Test(arguments: ["simple-value-123", "with spaces and \"quotes\" and 'single'", "dollars $HOME `ticks` \\ back",
                      "glob * ? [x] and ; | &", "ünïcødé ✓ 密码"])
    func referencesResolveToTheExactValueInAShell(_ value: String) throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reference = SecretVault(directory: dir).reference(for: value, type: "MINE")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf %s \"\(reference)\""]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(output == value)
    }

    @Test func aRelaunchSkipsDotfilesEmptyAndUnreadableFiles() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("ignored".utf8).write(to: dir.appendingPathComponent(".DS_Store"))
        try Data().write(to: dir.appendingPathComponent("EMPTY-000000000000"))
        try Data([0xFF, 0xFE, 0xFD]).write(to: dir.appendingPathComponent("BINARY-000000000000"))
        try Data(RedactFixtures.papi.utf8).write(to: dir.appendingPathComponent("X_API_KEY-abcdefabcdef"))
        let vault = SecretVault(directory: dir)
        #expect(vault.known.map(\.value) == [RedactFixtures.papi])
        #expect(vault.known.first?.type == "X_API_KEY")
    }

    @Test func masksNeverShowMoreThanSixCharacters() {
        #expect(SecretVault.mask(RedactFixtures.anthropic) == "sk-a…3d")
        #expect(SecretVault.mask("short") == "••••")
        #expect(!SecretVault.mask("line1\nline2-secret").contains("\n"))
        #expect(SecretVault.hash("a") == SecretVault.hash("a") && SecretVault.hash("a") != SecretVault.hash("b"))
        #expect(SecretVault.hash("a").count == 12)
    }

    @Test func removeAllDeletesEveryFileButKeepsTheVaultUsable() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = SecretVault(directory: dir)
        for i in 0..<5 { _ = vault.reference(for: "value-\(i)-\(RedactFixtures.papi)", type: "T\(i)") }
        #expect(vault.entries().count == 5)
        vault.removeAll()
        #expect(vault.known.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        let again = vault.reference(for: RedactFixtures.papi, type: "TOKEN")
        #expect(FileManager.default.fileExists(atPath: String(again.dropFirst(6).dropLast())))
    }

    // MARK: - Claude Code settings

    @Test func connectingTwiceKeepsTheFirstPreviousValues() {
        let proxy = "http://127.0.0.1:8128"
        let original: [String: Any] = ["env": ["ANTHROPIC_BASE_URL": "https://gw.example.com", "ENABLE_TOOL_SEARCH": "false"]]
        let first = ClaudeCodeSettings.connected(original, proxyURL: proxy)
        #expect(first.previous == ["ANTHROPIC_BASE_URL": "https://gw.example.com", "ENABLE_TOOL_SEARCH": "false"])
        let second = ClaudeCodeSettings.connected(first.settings, proxyURL: proxy)
        #expect(second.previous["ANTHROPIC_BASE_URL"] == nil, "the proxy's own URL is never saved as the way back")
        let restored = ClaudeCodeSettings.disconnected(first.settings, proxyURL: proxy, previous: first.previous)
        #expect(restored["env"] as? [String: String] == ["ANTHROPIC_BASE_URL": "https://gw.example.com", "ENABLE_TOOL_SEARCH": "false"])
    }

    @Test(arguments: ["", "not a url", "gateway.example.com"])
    func aBrokenPreviousBaseURLFallsBackToAnthropic(_ previous: String) {
        #expect(ClaudeCodeSettings.upstream(previous: ["ANTHROPIC_BASE_URL": previous]).absoluteString == "https://api.anthropic.com")
    }

    @Test func connectThenDisconnectIsANoOpOnManySettingsShapes() {
        let proxy = "http://127.0.0.1:8128"
        let shapes: [[String: Any]] = [
            [:], ["theme": "dark"], ["env": [:]], ["env": ["FOO": "1"]],
            ["env": ["ANTHROPIC_BASE_URL": "https://gw.example.com"], "permissions": ["allow": ["Bash(ls)"]]],
            ["env": ["ENABLE_TOOL_SEARCH": "auto", "BAR": "2"], "hooks": ["Stop": []]],
        ]
        for shape in shapes {
            let connected = ClaudeCodeSettings.connected(shape, proxyURL: proxy)
            let back = ClaudeCodeSettings.disconnected(connected.settings, proxyURL: proxy, previous: connected.previous)
            let expected = (shape["env"] as? [String: Any])?.isEmpty == true ? shape.filter { $0.key != "env" } : shape
            #expect(NSDictionary(dictionary: back).isEqual(to: expected), "\(shape)")
        }
    }

    /// ISSUE-027: README placeholders after a provider prefix aren't secrets;
    /// a real-looking key with the same prefix still is.
    @Test func providerPrefixedPlaceholdersAreLeftAlone() {
        #expect(SecretRedactor.isPlaceholder("sk-your-key-here"))
        #expect(SecretRedactor.isPlaceholder("pk_your_publishable_key"))
        #expect(!SecretRedactor.isPlaceholder("sk_test_" + "4eC39HqLyjWDarjtT1zdp7dc"))
    }
}
