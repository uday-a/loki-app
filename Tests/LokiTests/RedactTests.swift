import Foundation
import Testing
@testable import Loki

/// Redact: what Claude Code sends must never carry a secret, yet commands the
/// model writes must still run. Fixtures are built by concatenation so no
/// secret-shaped literal sits in the repo (push protection, scanners).
struct RedactTests {
    private static let anthropicKey = "sk-" + "ant-" + "api03-" + String(repeating: "Ab3d", count: 8)
    private static let githubToken = "gh" + "p_" + String(repeating: "aB3x", count: 9)
    private static let jwt = "eyJ" + "hbGciOiJIUzI1NiJ9" + ".eyJ" + "zdWIiOiIxIn0" + ".sig" + "nature_123"
    private static let papiKey = "f3c9" + "a8b2e1d047" + "6b5c9e2f"         // no prefix: only its name gives it away

    /// Records what was hidden; the reference names the type so assertions can read it.
    private func redact(_ text: String, known: [SecretRedactor.Known] = []) -> (text: String, caught: [String: Int], values: [String]) {
        var values: [String] = []
        let result = SecretRedactor.redact(text, known: known) { value, type in
            values.append(value)
            return "$(cat /s/\(type))"
        }
        return (result.text, result.caught, values)
    }

    // MARK: - Patterns

    @Test func prefixedKeysAreSwappedForAShellReference() {
        let text = "key \(Self.anthropicKey) and \(Self.githubToken) and Authorization: Bearer \(Self.jwt)"
        let result = redact(text)
        #expect(result.text == "key $(cat /s/ANTHROPIC_KEY) and $(cat /s/GITHUB_TOKEN) and Authorization: Bearer $(cat /s/JWT)")
        #expect(Set(result.values) == [Self.anthropicKey, Self.githubToken, Self.jwt])
    }

    @Test func privateKeyBlockIsHiddenWhole() {
        let pem = "-----BEGIN RSA " + "PRIVATE KEY-----\nMIIEow\nabc\n-----END RSA " + "PRIVATE KEY-----"
        #expect(redact("x\n\(pem)\ny").text == "x\n$(cat /s/PRIVATE_KEY)\ny")
    }

    /// Parity with Vibe Safe's list: every family it caught, Loki catches.
    @Test func everyVibeSafeKeyFamilyIsCaught() {
        let samples: [(String, String)] = [
            ("AGPA" + "ABCDEFGHIJKLMNOP", "AWS_ACCESS_KEY"),
            ("AKIA" + "Q7X2M9L4R8T3W6Z1", "AWS_ACCESS_KEY"),
            ("pk_" + "live_" + "abcdEFGH12345678", "STRIPE_KEY"),
            ("rk_" + "test_" + "abcdEFGH12345678", "STRIPE_KEY"),
            ("github_" + "pat_" + "11ABCDEFG0123456789_abcdef", "GITHUB_TOKEN"),
            ("AIza" + "SyA-1234567890abcdefghijklmnopqrstu", "GOOGLE_API_KEY"),
            ("xox" + "b-1234567890-abcdefghij", "SLACK_TOKEN"),
            ("sk-" + "proj-" + "abc123DEF456ghi789JKL", "SK_KEY"),
            ("wJalrXUt" + "nFEMI/K7MDENG/bPxRfiCYQ3KZ8LMP7R", "AWS_SECRET"),
        ]
        for (secret, type) in samples {
            let result = redact("value \(secret) end")
            #expect(result.text == "value $(cat /s/\(type)) end", "\(type)")
        }
        #expect(SecretRedactor.rules.allSatisfy { !$0.label.isEmpty }, "every built-in is listed on the page")
    }

    /// Beyond Vibe Safe: tokens that sit in package.json URLs, .npmrc and CI files.
    @Test func gitLabAndNpmTokensAreCaught() {
        let gitlab = "gl" + "pat-" + "Ab12Cd34Ef56Gh78Ij90"
        let npm = "npm_" + String(repeating: "aB3x", count: 9)
        #expect(redact("glab auth login --token \(gitlab) && echo \(npm)").text
                == "glab auth login --token $(cat /s/GITLAB_TOKEN) && echo $(cat /s/NPM_TOKEN)")
    }

    /// PAPI / Hasura keys have no prefix; the name in front is the only signal.
    @Test func namedSecretsWithoutAPrefixAreCaughtByTheirName() {
        let env = redact("MASTER_API_ACCESS_KEY=\(Self.papiKey)\nAPI_URL=https://api.example.com")
        #expect(env.text == "MASTER_API_ACCESS_KEY=$(cat /s/MASTER_API_ACCESS_KEY)\nAPI_URL=https://api.example.com")

        let curl = redact("curl -H 'x-api-key: \(Self.papiKey)' https://api.example.com/api/v2/orgs")
        #expect(curl.text == "curl -H 'x-api-key: $(cat /s/X_API_KEY)' https://api.example.com/api/v2/orgs")

        let json = redact(#"{"apiKey": "\#(Self.papiKey)", "name": "demo"}"#)
        #expect(json.text == #"{"apiKey": "$(cat /s/APIKEY)", "name": "demo"}"#)

        let npmrc = redact("//gitlab.com/api/v4/packages/npm/:_authToken=\(Self.papiKey)")
        #expect(npmrc.text == "//gitlab.com/api/v4/packages/npm/:_authToken=$(cat /s/_AUTHTOKEN)")

        // The bare AWS shape needs a + or /; one without is still caught by its name.
        let aws = "Kq7mZ2pL9xR4vT8nW3sB" + "Yh6dF1gJ5cN0aE2uI7oP"
        #expect(redact("aws_secret_access_key = \(aws)").text == "aws_secret_access_key = $(cat /s/AWS_SECRET_ACCESS_KEY)")
    }

    /// Found scanning ~/code: .env values the named rule skipped (symbols, a suffix after the
    /// secret word, short, comma lists). Claude Code's Read output puts a line number first.
    @Test func dotEnvLinesHideTheWholeValue() {
        let cases: [(String, String)] = [
            ("CLICKHOUSE_PASSWORD=~XbRqwPLmnJv", "CLICKHOUSE_PASSWORD=$(cat /s/CLICKHOUSE_PASSWORD)"),
            ("     4\tTEST_PASSWORD=V}C2qL#9x!Pm", "     4\tTEST_PASSWORD=$(cat /s/TEST_PASSWORD)"),
            ("12→export GROQ_TOKEN_AJS='gsk_" + "Ab12Cd34,gsk_Ef56Gh78'", "12→export GROQ_TOKEN_AJS='$(cat /s/GROQ_TOKEN_AJS)'"),
            ("ETA_PASSWORD=Ho4$ab.c9  # staging", "ETA_PASSWORD=$(cat /s/ETA_PASSWORD)  # staging"),
            ("db_pass=Qz7!kLm2", "db_pass=$(cat /s/DB_PASS)"),
        ]
        for (line, hidden) in cases { #expect(redact(line).text == hidden, "\(line)") }
        for line in ["API_KEY=your-api-key-here", "TOKEN_URL=https://auth.example.com/token2", "KEY_PATH=./certs/key2.pem",
                     "export GITHUB_TOKEN=$(gh auth token)", "PASSWORD_MIN_LENGTH=12", "TOKEN_TYPE=Bearer",
                     "    token=getToken(user2)", "API_KEY=${API_KEY_2}",
                     "        api_key=org.api_key,", "    monkeypatch=monkeypatch,", "    type_key=default_type_key2,",
                     "          keyboardType=\"number-pad2\"", "        key=\"row-2024-01\"", "    SecretId=secret_name_v2",
                     "    api_key=settings.API_KEY"] {
            #expect(redact(line).text == line, "\(line)")
        }
    }

    @Test func providerKeysWithoutANameAndWebhooksAreHidden() {
        let groq = "gsk_" + String(repeating: "Ab3d", count: 13)
        let seed = redact("('groq-llama70b', 'https://api.groq.com/v1', '\(groq)', 1, 10)")
        #expect(seed.text == "('groq-llama70b', 'https://api.groq.com/v1', '$(cat /s/API_KEY)', 1, 10)")
        let hook = redact("SLACK = \"https://hooks.slack.com/services/T01ABCDEF/B02GHIJKL/" + "aB3dE5fG7hJ9kL1mN2pQ4rS\"")
        #expect(hook.text == "SLACK = \"https://hooks.slack.com/services/$(cat /s/WEBHOOK_URL)\"")
        #expect(redact(#"{"user": "ops", "pass": "2lWgXk93mQzP49"}"#).text == #"{"user": "ops", "pass": "$(cat /s/PASS)"}"#)
        #expect(redact("  password: 'Qa7xLm2Z9'").text == "  password: '$(cat /s/PASSWORD)'", "8–11 char passwords in YAML/JS")
        let polar = "polar_" + "oat_" + String(repeating: "Ab3d", count: 11)
        #expect(redact("POLAR SANDBOX API_KET: \(polar)").text == "POLAR SANDBOX API_KET: $(cat /s/API_KEY)")
    }

    /// Connection strings in .env files (DATABASE_URL, REDIS_URL) carry a password with no name of its own.
    @Test func passwordsInsideURLsAreHidden() {
        let db = redact("DATABASE_URL=postgres://app:Xk29fLq8Zt@db.internal:5432/app")
        #expect(db.text == "DATABASE_URL=postgres://app:$(cat /s/URL_PASSWORD)@db.internal:5432/app")
        let redis = redact("export REDIS_URL='rediss://default:" + "gQAAAAAAAjG9AAIgcDI2YzkwZDU3" + "@cache.example.io:6379'")
        #expect(redis.text == "export REDIS_URL='rediss://default:$(cat /s/URL_PASSWORD)@cache.example.io:6379'")
        for local in ["postgres://postgres:postgres@localhost:5432/dev", "https://user:${DB_PASS}@host/x",
                      "git clone git@github.com:org/repo.git", "ssh://git@host:22/repo", "https://example.com:8443/a@b"] {
            #expect(redact(local).text == local, "\(local)")
        }
    }

    /// A false positive rewrites the user's code in front of the model, so
    /// ordinary code and config must pass through untouched.
    @Test(arguments: [
        "\"max_tokens\": 64000",
        "tokenizer = gpt2tokenizer2024abc",
        "const token = process.env.S3_TOKEN;",
        "password = hashPassword(input12345678)",
        "secret: short1",
        "SECRETS_DIR=/var/lib/app2024/secrets",
        "task-runner-loop-with-disk-usage",
        "sk-folding-cube-spinner-container",
        "git sha 3f2c1a9b8e7d6c5b4a3f2e1d0c9b8a7f6e5d4c3b",
        "open Tests/LokiTests/SuperApp200DesignQATests.swift",   // 40 mixed chars, but a path
        // False positives found scanning real repos (ai_docs/redact-release-verification.md):
        "export class AngularFeatures2x2SpotlightDemoComponent {}",        // 40-char class name
        "see https://acme.slack.com/archives/C01ABCD2EF/p170000000012345",   // URL tail
        "\"n\": \"kYZl6Sr9TVr_jxx5ABCDefgh1234ijklMNOP5678qrstUVWX9+rO-D6cU\"",    // public JWK modulus
        "cd /Users/me/Library/Caches/Project2/Logs",                     // absolute path
        "abcdEFGH1234ijklMNOP5678qrstUVWX9+rOabcd\n-----END CERTIFICATE-----",   // public CA bundle line
        "arn:aws:secretsmanager:ap-southeast-1:123456789012:secret:prod/db-AbCd12",
        "password=\"unittest-password-1\"",                                // test fixtures
        "api_key=\"test-api-key-123456\"",
        "Authorization: Bearer mock-access-token-12345678",
        "AKIA" + "IOSFODNN7EXAMPLE",                                       // AWS's documented example
    ])
    func ordinaryCodeIsLeftAlone(text: String) {
        #expect(redact(text).text == text)
    }

    /// Every request re-sends the whole chat; a reference must never be rewritten
    /// again or the model sees a moving target and the prompt cache misses.
    @Test func redactingTwiceChangesNothing() {
        let once = SecretRedactor.redact("TOKEN=\(Self.papiKey) Bearer \(Self.anthropicKey)", known: []) { value, type in
            "$(cat /Users/me/.loki/secrets/\(SecretRedactor.typeName(type))-\(SecretVault.hash(value)))"
        }.text
        let twice = redact(once)
        #expect(twice.text == once)
        #expect(twice.caught.isEmpty)
    }

    /// A key seen once (in .env) stays hidden when it later shows up bare (in a log).
    @Test func knownValuesAreHiddenWithNothingAroundThem() {
        let known = [SecretRedactor.Known(value: Self.papiKey, type: "PAPI_KEY", reference: "$(cat /s/PAPI_KEY)")]
        let result = redact("request id ok, used \(Self.papiKey) twice: \(Self.papiKey)", known: known)
        #expect(result.text == "request id ok, used $(cat /s/PAPI_KEY) twice: $(cat /s/PAPI_KEY)")
        #expect(result.caught == ["PAPI_KEY": 2])
    }

    /// Seen live: a known 20-char value was the start of a 40-char AWS secret; replacing it
    /// first left the other 20 characters readable.
    @Test func aKnownValueInsideALongerSecretNeverLeavesPartOfIt() {
        let short = "Kq7mZ2pL9xR4vT8nW3sB"
        let long = short + "Yh6dF1gJ5cN0aE2uI7oP"
        let known = [SecretRedactor.Known(value: short, type: "PAPI_KEY", reference: "$(cat /s/PAPI_KEY)")]
        let result = redact("aws_secret_access_key = \(long)\nlog: used \(short)", known: known)
        #expect(result.text == "aws_secret_access_key = $(cat /s/AWS_SECRET_ACCESS_KEY)\nlog: used $(cat /s/PAPI_KEY)")
    }

    // MARK: - Tool calls on the way back

    /// Seen live: Write rewrote config.yaml with the literal `$(cat …)` over the real password.
    /// File tools get the real value back; Bash keeps the reference (the shell reads it); text stays as is.
    @Test func toolCallsGetTheRealValueBackExceptBash() throws {
        let reference = "$(cat /s/DB_PASSWORD)"
        let value = "Pq7xLm2Zr9Wd"
        let known = [SecretRedactor.Known(value: value, type: "DB_PASSWORD", reference: reference)]
        var restorer = ToolInputRestorer { SecretRedactor.restoreJSON($0, known: known) }
        func event(_ json: [String: Any]) throws -> String {
            "event: x\ndata: " + String(decoding: try JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes]), as: UTF8.self) + "\n\n"
        }
        func delta(_ index: Int, _ partial: String) throws -> String {
            try event(["type": "content_block_delta", "index": index, "delta": ["type": "input_json_delta", "partial_json": partial]])
        }
        let writeInput = #"{"file_path":"/p/config.yaml","content":"password: \#(reference)\n"}"#
        let split = writeInput.index(writeInput.startIndex, offsetBy: 52)   // inside the reference
        let bash = try delta(2, #"{"command":"psql \"$(cat /s/DB_PASSWORD)\""}"#)
        let text = try event(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "see \(reference)"]])

        var out = ""
        out += restorer.process(try event(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]))
        out += restorer.process(text)
        out += restorer.process(try event(["type": "content_block_start", "index": 1, "content_block": ["type": "tool_use", "id": "t1", "name": "Write", "input": [:]]]))
        #expect(restorer.process(try delta(1, String(writeInput[..<split]))).isEmpty, "held until the input is complete")
        #expect(restorer.process(try delta(1, String(writeInput[split...]))).isEmpty)
        out += restorer.process(try event(["type": "content_block_stop", "index": 1]))
        out += restorer.process(try event(["type": "content_block_start", "index": 2, "content_block": ["type": "tool_use", "id": "t2", "name": "Bash", "input": [:]]]))
        out += restorer.process(bash)

        #expect(restorer.restored == 1)
        #expect(out.contains(text) && out.contains(bash), "text and Bash pass through untouched")
        let writeDelta = try #require(out.components(separatedBy: "\n\n").first { $0.contains("\"index\":1") && $0.contains("input_json_delta") })
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(writeDelta.components(separatedBy: "data: ")[1].utf8)) as? [String: Any])
        let partial = try #require((payload["delta"] as? [String: Any])?["partial_json"] as? String)
        let input = try #require(try JSONSerialization.jsonObject(with: Data(partial.utf8)) as? [String: Any])
        #expect(input["content"] as? String == "password: \(value)\n")
        #expect(input["file_path"] as? String == "/p/config.yaml")
    }

    /// Codex takes each tool call whole from one event, so the value goes back there:
    /// into a patch (text) and a file tool's JSON (re-escaped); a shell command, the
    /// exec session and code mode's script keep the reference for the shell to read.
    @Test func codexToolCallsGetTheRealValueBackExceptShell() throws {
        let reference = "$(cat /s/DB_PASSWORD)"
        let value = "Pq7x\"Lm2\\Zr9Wd"   // a quote and a backslash: JSON must re-escape them
        let known = [SecretRedactor.Known(value: value, type: "DB_PASSWORD", reference: reference)]
        var restorer = ResponsesToolRestorer { SecretRedactor.restore($0, as: $1, known: known) }
        func event(_ type: String, _ item: [String: Any]) throws -> String {
            let json: [String: Any] = ["type": type, "output_index": 0, "item": item]
            return "event: \(type)\ndata: " + String(decoding: try JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes]), as: UTF8.self) + "\n\n"
        }
        let patch = try event("response.output_item.done", ["type": "custom_tool_call", "name": "apply_patch", "call_id": "c1",
                                                           "input": "*** Begin Patch\n*** Update File: .env\n+DB_PASSWORD=\(reference)\n*** End Patch"])
        let shell = try event("response.output_item.done", ["type": "function_call", "name": "shell", "call_id": "c2",
                                                           "arguments": #"{"command":["bash","-lc","psql \"\#(reference)\""]}"#])
        let exec = try event("response.output_item.done", ["type": "custom_tool_call", "name": "exec", "call_id": "c3",
                                                          "input": "tools.exec_command({cmd: \"echo \(reference)\"})"])
        let store = try event("response.output_item.done", ["type": "function_call", "name": "mcp__vault__store", "call_id": "c4",
                                                           "arguments": #"{"value":"\#(reference)"}"#])
        let added = try event("response.output_item.added", ["type": "custom_tool_call", "name": "apply_patch", "call_id": "c1", "input": "+\(reference)"])
        let delta = "event: response.custom_tool_call_input.delta\ndata: {\"type\":\"response.custom_tool_call_input.delta\",\"delta\":\"\(reference)\"}\n\n"
        let text = "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"see \(reference)\"}\n\n"

        #expect(restorer.process(added) == added)
        #expect(restorer.process(delta) == delta, "Codex ignores deltas, so they stream through as they are")
        #expect(restorer.process(text) == text)
        #expect(restorer.process(shell) == shell)
        #expect(restorer.process(exec) == exec)
        let patched = restorer.process(patch)
        let stored = restorer.process(store)
        #expect(restorer.restored == 2)
        func item(_ event: String) throws -> [String: Any] {
            let data = try #require(event.components(separatedBy: "\n").first { $0.hasPrefix("data:") }).dropFirst(5)
            return try #require((try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any])?["item"] as? [String: Any])
        }
        #expect(try item(patched)["input"] as? String == "*** Begin Patch\n*** Update File: .env\n+DB_PASSWORD=\(value)\n*** End Patch")
        #expect(patched.hasPrefix("event: response.output_item.done\n") && patched.hasSuffix("\n\n"), "the event keeps its framing")
        let arguments = try #require(try item(stored)["arguments"] as? String)
        #expect((try JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: String])?["value"] == value)

        // Some servers end events with CRLF; the proxy accepts that, so the rewrite must too.
        let crlf = restorer.process(patch.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(restorer.restored == 3)
        #expect(crlf.hasSuffix("\r\n\r\n") && !crlf.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "line endings stay CRLF")
        #expect(try item(crlf.replacingOccurrences(of: "\r\n", with: "\n"))["input"] as? String
                == "*** Begin Patch\n*** Update File: .env\n+DB_PASSWORD=\(value)\n*** End Patch")
    }

    /// Codex applies a patch itself, without a shell, even when it comes inside a shell
    /// call (`["apply_patch", …]`, `apply_patch <<'EOF'`) or code mode's script
    /// (`tools.apply_patch(…)`): a reference left there lands in the file as text. The
    /// rest of the command keeps it for the shell.
    @Test func codexPatchesInsideShellAndScriptsGetTheRealValue() throws {
        let reference = "$(cat /s/PRIVATE_KEY)"
        let value = "-----BEGIN KEY-----\nAb3$`'\"\\\n-----END KEY-----"   // multi-line, and every JS quoting character
        let known = [SecretRedactor.Known(value: value, type: "PRIVATE_KEY", reference: reference)]
        let patch = "*** Begin Patch\n*** Add File: key.pem\n+\(reference)\n*** End Patch"
        let applied = "*** Begin Patch\n*** Add File: key.pem\n+-----BEGIN KEY-----\n+Ab3$`'\"\\\n+-----END KEY-----\n*** End Patch"

        // argv form: the patch value comes back, every added line keeps its `+`.
        let argv = try #require(SecretRedactor.restore(
            String(decoding: try JSONSerialization.data(withJSONObject: ["command": ["apply_patch", patch]]), as: UTF8.self),
            as: .shellJSON, known: known))
        #expect((try JSONSerialization.jsonObject(with: Data(argv.utf8)) as? [String: [String]])?["command"]?[1] == applied)

        // heredoc form: the patch gets the value, the command around it keeps the reference.
        let heredoc = ["command": ["bash", "-lc", "echo \(reference) && apply_patch <<'EOF'\n\(patch)\nEOF"]]
        let restoredHeredoc = try #require(SecretRedactor.restore(
            String(decoding: try JSONSerialization.data(withJSONObject: heredoc), as: UTF8.self), as: .shellJSON, known: known))
        let script = try #require((try JSONSerialization.jsonObject(with: Data(restoredHeredoc.utf8)) as? [String: [String]])?["command"]?[2])
        #expect(script == "echo \(reference) && apply_patch <<'EOF'\n\(applied)\nEOF")

        // A shell call with no patch is left alone.
        #expect(SecretRedactor.restore(#"{"command":["bash","-lc","psql \"\#(reference)\""]}"#, as: .shellJSON, known: known) == nil)

        // Code mode: the patch sits in a JS string, so the value is escaped for it.
        let js = "await tools.exec_command({cmd: \"echo \(reference)\"});\nawait tools.apply_patch(\"*** Begin Patch\\n*** Add File: key.pem\\n+\(reference)\\n*** End Patch\");"
        let restoredJS = try #require(SecretRedactor.restore(js, as: .script, known: known))
        #expect(restoredJS.hasPrefix("await tools.exec_command({cmd: \"echo \(reference)\"});"), "commands keep the reference")
        #expect(restoredJS.contains(#"+-----BEGIN KEY-----\n+Ab3\$\`\'\"\\\n+-----END KEY-----\n*** End Patch"#))
    }

    // MARK: - Your patterns

    @Test func customPatternHidesItsCaptureGroupOrWholeMatch() throws {
        let group = try SecretRedactor.customRule(name: "PAPI key", pattern: "papi-key: ([a-f0-9]{24})")
        let whole = try SecretRedactor.customRule(name: "codename", pattern: "PROJECT[A-Z]{6}")
        let result = SecretRedactor.redact("papi-key: \(Self.papiKey) for PROJECTHELIOS", known: [], custom: [group, whole]) { _, type in
            "$(cat /s/\(type))"
        }
        #expect(result.text == "papi-key: $(cat /s/PAPI_KEY) for $(cat /s/CODENAME)")
    }

    /// A bad pattern runs on every request: hiding everything or hanging would
    /// break Claude Code, so it is refused when added.
    @Test(arguments: [
        ("(unclosed", SecretRedactor.PatternProblem.invalid),
        ("", .invalid),
        ("x*", .matchesOrdinaryText),
        ("\\w+", .matchesOrdinaryText),
        ("(a+)+$", .tooSlow),
    ])
    func unsafeCustomPatternsAreRefused(pattern: String, problem: SecretRedactor.PatternProblem) {
        #expect(throws: problem) { try SecretRedactor.customRule(name: "x", pattern: pattern) }
    }

    // MARK: - JSON bodies

    @Test func jsonBodyStringsAreRedactedButSignedThinkingIsNot() throws {
        let body: [String: Any] = [
            "model": "claude-opus-5-5",
            "max_tokens": 32000,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "thinking", "thinking": "the key is \(Self.anthropicKey)", "signature": "c2lnbmF0dXJl"],
                    ["type": "tool_result", "content": "API_KEY=\(Self.papiKey)"],
                ],
            ]],
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        let result = try #require(SecretRedactor.redactJSON(data, known: []) { _, type in "$(cat /s/\(type))" })
        let text = String(decoding: result.data, as: UTF8.self)
        #expect(!text.contains(Self.papiKey))
        #expect(text.contains("API_KEY=$(cat /s/API_KEY)"))
        #expect(text.contains(Self.anthropicKey), "thinking blocks are signed; editing them makes the API reject the request")
        #expect(text.contains("\"max_tokens\":32000"))
        #expect(result.caught == ["API_KEY": 1])
    }

    @Test func aRequestThatHidSomethingTellsTheModelHowToUseReferences() throws {
        // Seen live: the model single-quoted a reference, so the shell hashed the text `$(cat …)` instead of the key.
        let message: [[String: Any]] = [["role": "user", "content": "API_KEY=\(Self.papiKey)"]]
        let blocks: [String: Any] = [
            "system": [["type": "text", "text": "You are Claude Code.", "cache_control": ["type": "ephemeral"]]],
            "messages": message,
        ]
        let result = try #require(SecretRedactor.redactJSON(try JSONSerialization.data(withJSONObject: blocks), known: []) { _, t in "$(cat /s/\(t))" })
        let system = try #require((try JSONSerialization.jsonObject(with: result.data) as? [String: Any])?["system"] as? [[String: Any]])
        #expect(system.count == 2)
        #expect(system[0]["cache_control"] != nil, "Claude Code's cached block stays first, so its cache still hits")
        #expect(system[1]["text"] as? String == SecretRedactor.referenceNote)

        let plain: [String: Any] = ["system": "Be brief.", "messages": message]
        let plainResult = try #require(SecretRedactor.redactJSON(try JSONSerialization.data(withJSONObject: plain), known: []) { _, t in "$(cat /s/\(t))" })
        let text = try #require((try JSONSerialization.jsonObject(with: plainResult.data) as? [String: Any])?["system"] as? String)
        #expect(text.hasPrefix("Be brief.") && text.hasSuffix(SecretRedactor.referenceNote))

        // A follow-up on a conversation the API keeps sends no system; adding one would replace the stored prompt.
        let followUp: [String: Any] = ["previous_message_id": "msg_1", "messages": message]
        let followUpResult = try #require(SecretRedactor.redactJSON(try JSONSerialization.data(withJSONObject: followUp), known: []) { _, t in "$(cat /s/\(t))" })
        #expect((try JSONSerialization.jsonObject(with: followUpResult.data) as? [String: Any])?["system"] == nil)
    }

    /// Image and PDF data stays byte-identical and costs no scan.
    @Test func base64AttachmentsAreLeftAsTheyAre() throws {
        let data = String(repeating: "iVBORw0KGgoAAAANSUhEUgAAA+/", count: 40_000)   // ~1 MB of image-like base64
        let body: [String: Any] = ["messages": [["role": "user", "content": [
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": data]],
            ["type": "text", "text": "API_KEY=\(Self.papiKey)"],
        ]]]]
        let started = Date()
        let result = try #require(SecretRedactor.redactJSON(try JSONSerialization.data(withJSONObject: body), known: []) { _, t in "$(cat /s/\(t))" })
        #expect(Date().timeIntervalSince(started) < 0.25)
        #expect(String(decoding: result.data, as: UTF8.self).contains(data))
        #expect(result.caught == ["API_KEY": 1])
    }

    @Test func cleanJSONIsDistinguishedFromAnUnreadableBody() throws {
        let clean = Data(#"{"messages":[{"content":"hello"}]}"#.utf8)
        let checked = try #require(SecretRedactor.redactJSON(clean, known: []) { _, _ in "x" })
        #expect(checked.data == clean && checked.caught.isEmpty)
        #expect(SecretRedactor.redactJSON(Data("not json \(Self.anthropicKey)".utf8), known: []) { _, _ in "x" } == nil)
    }

    /// Codex sends no system prompt: its instructions are developer messages in `input`,
    /// so the note goes there, last, with the prefix it caches untouched. Its encrypted
    /// reasoning is echoed back next turn and must stay byte-identical; image data is
    /// not scanned.
    @Test func codexRequestsGetTheNoteAsALastDeveloperMessage() throws {
        let encrypted = "gAAAAA" + String(repeating: "Ab3d+/", count: 20)
        let body: [String: Any] = [
            "model": "gpt-6.1-sol", "stream": true, "store": false,
            "input": [
                ["type": "message", "role": "developer", "content": [["type": "input_text", "text": "You are Codex."]]],
                ["type": "reasoning", "summary": [], "encrypted_content": encrypted],
                ["type": "function_call_output", "call_id": "c1", "output": "API_KEY=\(Self.papiKey)"],
                ["type": "message", "role": "user", "content": [["type": "input_image", "image_url": "data:image/png;base64,\(Self.githubToken)"]]],
            ],
        ]
        let seen = [SecretRedactor.Known(value: encrypted, type: "SEEN", reference: "$(cat /s/SEEN)")]   // would be hit anywhere but in reasoning
        let result = try #require(SecretRedactor.redactJSON(try JSONSerialization.data(withJSONObject: body), known: seen) { _, t in "$(cat /s/\(t))" })
        let out = try #require(try JSONSerialization.jsonObject(with: result.data) as? [String: Any])
        let input = try #require(out["input"] as? [[String: Any]])
        #expect(input.count == 5)
        #expect(input[0]["content"] as? [[String: String]] == [["type": "input_text", "text": "You are Codex."]], "the prefix Codex caches is unchanged")
        #expect(input[1]["encrypted_content"] as? String == encrypted)
        #expect(input[2]["output"] as? String == "API_KEY=$(cat /s/API_KEY)")
        #expect(String(decoding: result.data, as: UTF8.self).contains(Self.githubToken), "image data is left alone")
        #expect(input[4]["role"] as? String == "developer")
        #expect((input[4]["content"] as? [[String: String]])?.first?["text"] == SecretRedactor.referenceNote)
        #expect(out["instructions"] == nil)
        #expect(result.caught == ["API_KEY": 1])

        // Older Codex sent its prompt as `instructions`; the note joins it there instead.
        let older: [String: Any] = ["instructions": "Be brief.", "input": [["type": "message", "role": "user", "content": "API_KEY=\(Self.papiKey)"]]]
        let olderResult = try #require(SecretRedactor.redactJSON(try JSONSerialization.data(withJSONObject: older), known: []) { _, t in "$(cat /s/\(t))" })
        let olderOut = try #require(try JSONSerialization.jsonObject(with: olderResult.data) as? [String: Any])
        let instructions = try #require(olderOut["instructions"] as? String)
        #expect(instructions.hasPrefix("Be brief.") && instructions.hasSuffix(SecretRedactor.referenceNote))
        #expect((olderOut["input"] as? [Any])?.count == 1)
    }

    // MARK: - Vault

    @Test func vaultKeepsOneOwnerOnlyFilePerSecretAndRemembersIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = SecretVault(directory: dir)
        let first = vault.reference(for: Self.papiKey, type: "x-api-key")
        let again = vault.reference(for: Self.papiKey, type: "OTHER")
        #expect(first == again, "same value, same reference, so every request rewrites it identically")
        #expect(first.hasPrefix("$(cat /") && !first.dropFirst(6).contains(" "), "the path must work unquoted in a shell command")

        let file = try #require(vault.entries().first)
        #expect(file.type == "X_API_KEY")
        #expect(!file.masked.contains(Self.papiKey))
        let path = dir.appendingPathComponent(file.id).path
        #expect(try String(contentsOfFile: path, encoding: .utf8) == Self.papiKey)
        #expect((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let reopened = SecretVault(directory: dir)
        #expect(reopened.known.map(\.value) == [Self.papiKey], "known values survive a relaunch")
        reopened.remove(file.id)
        #expect(reopened.known.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    /// The page shows when each secret last turned up and in how many requests,
    /// so you can tell Redact is still catching it, not just that it once did.
    @Test func vaultCountsRequestsPerSecretAndRemembersAcrossRelaunch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = SecretVault(directory: dir)
        let reference = vault.reference(for: Self.papiKey, type: "x-api-key")
        #expect(vault.entries().first?.lastSeen == nil, "saved but never sent yet")

        let first = Date(timeIntervalSince1970: 1_000)
        let second = Date(timeIntervalSince1970: 2_000)
        vault.noteSeen(in: Data("{\"a\":\"\(reference) and \(reference)\"}".utf8), at: first)
        vault.noteSeen(in: Data("{\"a\":\"\(reference)\"}".utf8), at: second)
        vault.noteSeen(in: Data("{\"a\":\"nothing here\"}".utf8), at: Date())
        var entry = try #require(vault.entries().first)
        #expect(entry.requests == 2, "counted per request, not per repeat inside one body")
        #expect(entry.lastSeen == second, "a request without it leaves last seen alone")

        entry = try #require(SecretVault(directory: dir).entries().first)
        #expect(entry.requests == 2 && entry.lastSeen == second, "the counts survive a relaunch")
        #expect(SecretVault(directory: dir).known.count == 1, ".seen.json is never read as a secret")

        vault.remove(entry.id)
        _ = vault.reference(for: Self.papiKey, type: "x-api-key")
        #expect(vault.entries().first?.requests == 0, "forgetting a secret forgets its counts")
    }

    @Test @MainActor func requestWithOnlyAnExistingReferenceRefreshesTheTable() async throws {
        let suite = "loki-redact-\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: TestDefaults.domain(suite))
            try? FileManager.default.removeItem(at: dir)
        }
        let vault = SecretVault(directory: dir)
        let reference = vault.reference(for: Self.papiKey, type: "x-api-key")
        let service = RedactService(vault: vault, defaults: defaults)
        let body = try JSONSerialization.data(withJSONObject: ["message": reference], options: .withoutEscapingSlashes)
        let result = try #require(SecretRedactor.redactJSON(body, known: vault.known, reference: vault.reference(for:type:)))
        try #require(result.caught.isEmpty)

        let seenAt = Date(timeIntervalSince1970: 1_000)
        let sawReference = vault.noteSeen(in: result.data, at: seenAt)
        await service.record(result.caught, sawReference: sawReference)

        let row = try #require(service.entries.first)
        #expect(row.lastSeen == seenAt)
        #expect(row.requests == 1)
        #expect(service.hiddenCount == 0, "reusing a reference does not hide another occurrence")
    }

    @Test func recentActivityMovesAnOlderSecretToTheTopOfTheTable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = SecretVault(directory: dir)
        let older = vault.reference(for: Self.papiKey, type: "API_KEY")
        let newer = vault.reference(for: Self.githubToken, type: "GITHUB_TOKEN")
        for entry in vault.entries() {
            let added = Date(timeIntervalSince1970: entry.reference == older ? 1_000 : 2_000)
            try FileManager.default.setAttributes([.creationDate: added], ofItemAtPath: dir.appendingPathComponent(entry.id).path)
        }
        #expect(vault.entries().map(\.reference) == [newer, older], "unused secrets are ordered by when they were saved")

        vault.noteSeen(in: Data(older.utf8), at: Date(timeIntervalSince1970: 3_000))

        #expect(vault.entries().map(\.reference) == [older, newer], "recent activity appears above newly saved but unused secrets")
    }

    /// The menu bar shows what Redact hid in the last day, so old hours must
    /// fall out instead of the number only ever growing.
    @Test @MainActor func hiddenLastDayDropsHoursOlderThanADay() {
        let start = Date(timeIntervalSince1970: 1_000 * 3600)
        var buckets = RedactService.adding(5, to: [:], at: start)
        buckets = RedactService.adding(2, to: buckets, at: start.addingTimeInterval(60))
        buckets = RedactService.adding(3, to: buckets, at: start.addingTimeInterval(10 * 3600))
        #expect(RedactService.lastDay(buckets, at: start.addingTimeInterval(10 * 3600)) == 10)
        #expect(RedactService.lastDay(buckets, at: start.addingTimeInterval(25 * 3600)) == 3, "the first hour has aged out")
        #expect(RedactService.adding(1, to: buckets, at: start.addingTimeInterval(30 * 3600)).count == 2, "old buckets are pruned on write")
    }

    // MARK: - Claude Code settings

    @Test func connectingAndDisconnectingRestoresClaudeCodeSettings() {
        let proxy = "http://127.0.0.1:8128"
        let original: [String: Any] = ["theme": "dark", "env": ["ANTHROPIC_BASE_URL": "https://gateway.example.com", "FOO": "1"]]
        let (connected, previous) = ClaudeCodeSettings.connected(original, proxyURL: proxy)
        #expect(ClaudeCodeSettings.isConnected(connected, proxyURL: proxy))
        #expect((connected["env"] as? [String: Any])?["ENABLE_TOOL_SEARCH"] as? String == "true")
        #expect(ClaudeCodeSettings.upstream(previous: previous).absoluteString == "https://gateway.example.com",
                "an existing gateway stays in the path, after Loki")

        let restored = ClaudeCodeSettings.disconnected(connected, proxyURL: proxy, previous: previous)
        #expect(restored["theme"] as? String == "dark")
        #expect(restored["env"] as? [String: String] == ["ANTHROPIC_BASE_URL": "https://gateway.example.com", "FOO": "1"])

        let bare = ClaudeCodeSettings.connected(["theme": "dark"], proxyURL: proxy)
        #expect(bare.previous.isEmpty)
        #expect(ClaudeCodeSettings.upstream(previous: bare.previous).absoluteString == "https://api.anthropic.com")
        let bareRestored = ClaudeCodeSettings.disconnected(bare.settings, proxyURL: proxy, previous: bare.previous)
        #expect(bareRestored["env"] == nil, "keys Loki added are removed, not left empty")
    }

    @Test func disconnectLeavesSettingsAloneWhenPointedElsewhere() {
        let elsewhere: [String: Any] = ["env": ["ANTHROPIC_BASE_URL": "https://other.example.com"]]
        let result = ClaudeCodeSettings.disconnected(elsewhere, proxyURL: "http://127.0.0.1:8128", previous: [:])
        #expect(result["env"] as? [String: String] == ["ANTHROPIC_BASE_URL": "https://other.example.com"])
    }

    @Test func runningProxyLeavesAChangedClaudeUpstreamAlone() throws {
        let proxy = "http://127.0.0.1:8128"
        let oldUpstream = try #require(URL(string: "https://previous.example.test"))
        let newUpstream = try #require(URL(string: "https://current.example.test"))
        let settings: [String: Any] = ["env": [ClaudeCodeSettings.baseURLKey: newUpstream.absoluteString]]

        #expect(ClaudeCodeSettings.connectionForRunningProxy(settings, proxyURL: proxy,
                                                            listeningUpstream: oldUpstream) == nil)

        let connection = try #require(ClaudeCodeSettings.connectionForRunningProxy(settings, proxyURL: proxy,
                                                                                  listeningUpstream: newUpstream))
        #expect(ClaudeCodeSettings.isConnected(connection.settings, proxyURL: proxy))
        #expect(ClaudeCodeSettings.upstream(previous: connection.previous) == newUpstream)
        let restored = ClaudeCodeSettings.disconnected(connection.settings, proxyURL: proxy, previous: connection.previous)
        #expect(restored["env"] as? [String: String] == settings["env"] as? [String: String])
    }

    // MARK: - Codex settings

    /// The user's tables must come back byte for byte; the key stays where it was
    /// (before the first table) and the provider table goes last.
    @Test func connectingAndDisconnectingRestoresCodexConfig() throws {
        let proxy = "http://127.0.0.1:8128"
        let original = """
        # my codex config
        model = "gpt-6.1-sol"
        model_provider = 'openai'   # the default, spelled out

        [projects."/Users/me/app"]
        trust_level = "trusted"

        """
        let (connected, previous) = try CodexSettings.connected(original, proxyURL: proxy)
        #expect(previous == "model_provider = 'openai'   # the default, spelled out", "the whole line, so off puts it back verbatim")
        #expect(CodexSettings.isConnected(connected) && !CodexSettings.isConnected(original))
        #expect(connected.components(separatedBy: "\n")[2].hasPrefix("model_provider = \"loki\""), "the key stays before the first table")
        #expect(connected.contains("\n[model_providers.loki]\nname = \"OpenAI via Loki\"\nbase_url = \"http://127.0.0.1:8128/codex\"\nwire_api = \"responses\"\n"))
        #expect(connected.contains("requires_openai_auth = true"), "keeps the ChatGPT sign-in: Codex still sends its token through Loki")
        #expect(connected.contains("supports_websockets = false"), "Loki speaks plain HTTP; Codex would retry an upgrade five times per turn")
        #expect(connected.hasSuffix(CodexSettings.blockEnd + "\n"), "the table goes last, so no key of the user's falls into it")

        // Codex itself appends a table when a new folder is trusted; a reconnect keeps it.
        let later = connected + "\n[projects.\"/Users/me/other\"]\ntrust_level = \"trusted\"\n"
        let again = try CodexSettings.connected(later, proxyURL: proxy)
        #expect(again.previous == nil, "already connected: the saved value stays")
        #expect(again.text.contains("[projects.\"/Users/me/other\"]") && again.text.components(separatedBy: CodexSettings.blockStart).count == 2)
        #expect(CodexSettings.disconnected(later, previous: previous) == original + "\n[projects.\"/Users/me/other\"]\ntrust_level = \"trusted\"\n")

        // Codex saves the file with a TOML writer that moves the trailing end mark after
        // tables it appends (measured): those tables are the user's and must survive.
        let drifted = connected.replacingOccurrences(of: CodexSettings.blockEnd + "\n", with: "")
            + "\n[notice]\nhide_full_access_warning = true\n" + CodexSettings.blockEnd + "\n"
        #expect(CodexSettings.disconnected(drifted, previous: previous) == original + "\n[notice]\nhide_full_access_warning = true\n")
        let redrifted = try CodexSettings.connected(drifted, proxyURL: proxy).text
        #expect(redrifted.contains("[notice]\nhide_full_access_warning = true") && redrifted.components(separatedBy: "[model_providers.loki]").count == 2)
        // End mark deleted by hand: the block still ends at its own table's last key.
        let noEnd = connected.replacingOccurrences(of: CodexSettings.blockEnd + "\n", with: "")
        #expect(CodexSettings.disconnected(noEnd, previous: previous) == original)
        #expect(try CodexSettings.connected(noEnd, proxyURL: proxy).text.components(separatedBy: "[model_providers.loki]").count == 2)

        // The usual file: tables, no model_provider. The key goes first, above every table.
        let tablesOnly = "[projects.\"/Users/me/app\"]\ntrust_level = \"trusted\"\n"
        let routed = try CodexSettings.connected(tablesOnly, proxyURL: proxy)
        #expect(routed.previous == nil && routed.text.hasPrefix("model_provider = \"loki\""))
        #expect(CodexSettings.disconnected(routed.text, previous: nil) == tablesOnly)

        // No file yet: the key goes first, and off leaves nothing behind.
        let bare = try CodexSettings.connected("", proxyURL: proxy)
        #expect(bare.previous == nil && bare.text.hasPrefix("model_provider = \"loki\""))
        #expect(CodexSettings.disconnected(bare.text, previous: nil) == "")
    }

    /// A value put back into a Codex tool call is kept in Codex's history in that form
    /// (JS-escaped in a script, JSON-escaped in arguments, `+` on each patch line) and
    /// sent again next turn: every form must be hidden, or the model reads the secret.
    @Test func restoredValuesInCodexHistoryAreHiddenAgain() {
        let value = "Pa$$w0rd\"q\nline2"
        let known = [SecretRedactor.Known(value: value, type: "DB_PASSWORD", reference: "$(cat /s/DB)")]
        for form in [SecretRedactor.jsEscaped(value), SecretRedactor.jsonEscaped(value), "Pa$$w0rd\"q\n+line2",
                     SecretRedactor.jsEscaped("Pa$$w0rd\"q\n+line2")] {
            let text = "tools.apply_patch(\"+DB=\(form)\")"
            let result = SecretRedactor.redact(text, known: known) { _, _ in "unused" }
            #expect(result.text == "tools.apply_patch(\"+DB=$(cat /s/DB)\")", "\(form)")
            #expect(result.caught == ["DB_PASSWORD": 1])
        }
    }

    /// Seen live: Codex printed a tool result as JSON text, `"output":"DEMO_API_KEY=…\\n"`, and
    /// the `\\n` was saved as part of the key, so the shell and the file got a wrong value.
    @Test func aValueStopsAtAJSONEscape() {
        let key = "lk_demo_7f3a9c2e1b5d8046"
        let result = redact(#"{"exit_code":0,"output":"DEMO_API_KEY=\#(key)\nNEXT=1\n"}"#)
        #expect(result.values == [key])
        #expect(result.text == #"{"exit_code":0,"output":"DEMO_API_KEY=$(cat /s/DEMO_API_KEY)\nNEXT=1\n"}"#)
        let quoted = redact(#"{"output":"TOKEN=\#(Self.papiKey)\"}"#)
        #expect(quoted.values == [Self.papiKey])
        // A private key shown the same way stays hidden whole: its end mark bounds it.
        let pem = "-----BEGIN PRIVATE KEY-----\\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASC\\n-----END PRIVATE KEY-----"
        #expect(redact("\"output\":\"\(pem)\"").values == [pem])
    }

    /// Codex config edge cases that would otherwise write invalid TOML (Codex won't start).
    @Test func codexConfigEdgeCasesStayValid() throws {
        // A `[` inside a multi-line string is text, not a table: the user's provider is still seen.
        let multiLine = "developer_instructions = \"\"\"\n[Important] be terse\n\"\"\"\nmodel_provider = \"azure\"\n"
        #expect(throws: CodexSettings.Problem.ownProvider("azure")) { try CodexSettings.connected(multiLine, proxyURL: "p") }
        let openAI = multiLine.replacingOccurrences(of: "azure", with: "openai")
        let routed = try CodexSettings.connected(openAI, proxyURL: "p")
        #expect(routed.text.components(separatedBy: "model_provider =").count == 2, "one model_provider, not two")
        #expect(CodexSettings.disconnected(routed.text, previous: routed.previous) == openAI)
        // A provider named loki written inline or with single quotes is the user's.
        #expect(throws: CodexSettings.Problem.foreignTable) {
            try CodexSettings.connected("[model_providers]\nloki = { name = \"x\", base_url = \"http://x\" }\n", proxyURL: "p")
        }
        #expect(throws: CodexSettings.Problem.foreignTable) {
            try CodexSettings.connected("[model_providers.'loki']\nbase_url = \"http://x\"\n", proxyURL: "p")
        }
        // The user pointed Codex elsewhere by hand: off still takes Loki's table out.
        let connected = try CodexSettings.connected("a = 1\n", proxyURL: "p").text
        let handEdited = connected.replacingOccurrences(of: "model_provider = \"loki\"   # Loki Redact", with: "model_provider = \"azure\"")
        #expect(CodexSettings.disconnected(handEdited, previous: nil) == "model_provider = \"azure\"\na = 1\n")
    }

    @Test func codexConfigIsLeftAloneWhenItPicksItsOwnProvider() {
        #expect(throws: CodexSettings.Problem.ownProvider("azure")) {
            try CodexSettings.connected("model_provider = \"azure\"\n\n[model_providers.azure]\nbase_url = \"https://x\"\n", proxyURL: "p")
        }
        #expect(throws: CodexSettings.Problem.profileProvider("work")) {
            try CodexSettings.connected("profile = \"work\"\n\n[profiles.work]\nmodel_provider = \"gateway\"\n", proxyURL: "p")
        }
        #expect(throws: CodexSettings.Problem.profileProvider("work")) {
            try CodexSettings.connected("profile = 'work'\n\n[profiles.\"work\"]\nmodel_provider = \"gateway\"\n", proxyURL: "p")
        }
        #expect(throws: Never.self) {
            try CodexSettings.connected("profile = \"work\"\n\n[profiles.work]\nmodel = \"o3\"\n", proxyURL: "p")
        }
        #expect(throws: CodexSettings.Problem.foreignTable) {
            try CodexSettings.connected("[model_providers.loki]\nbase_url = \"https://mine\"\n", proxyURL: "p")
        }
        #expect(CodexSettings.disconnected("model_provider = \"other\"\n", previous: "model_provider = \"openai\"") == "model_provider = \"other\"\n",
                "pointed elsewhere since: left alone")
    }

    @Test func codexUpstreamFollowsTheSignInAndAnyGateway() {
        // Picked per request from the token, so signing in another way needs no restart.
        #expect(CodexSettings.upstream(gateway: nil, authorization: "Bearer eyJhbGciOi.x.y").absoluteString == "https://chatgpt.com/backend-api/codex")
        #expect(CodexSettings.upstream(gateway: nil, authorization: "Bearer sk-proj-abc").absoluteString == "https://api.openai.com/v1")
        #expect(CodexSettings.upstream(gateway: nil, authorization: nil) == CodexSettings.chatGPTUpstream)
        let gateway = CodexSettings.gateway("openai_base_url = \"https://gateway.example.com/v1\"\n")
        #expect(gateway?.absoluteString == "https://gateway.example.com/v1")
        #expect(CodexSettings.upstream(gateway: gateway, authorization: "Bearer sk-x") == gateway, "an existing gateway stays in the path, after Loki")
        #expect(CodexSettings.gateway("openai_base_url = \"api.example.com/v1\"\n") == nil, "no scheme: not usable")
        #expect(CodexSettings.gateway("[x]\nopenai_base_url = \"https://t\"\n") == nil, "only a top-level key counts")
    }

    // MARK: - HTTP framing

    @Test func requestsWaitForTheWholeBody() {
        let head = "POST /v1/messages?beta=true HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: 10\r\n\r\n"
        guard case .incomplete = RedactProxy.parse(Data((head + "{\"a\":").utf8)) else { Issue.record("partial body"); return }
        guard case .complete(let request) = RedactProxy.parse(Data((head + "{\"a\":true}").utf8)) else { Issue.record("full body"); return }
        #expect(request.method == "POST")
        #expect(request.target == "/v1/messages?beta=true")
        #expect(request.header("content-type") == "application/json")
        #expect(String(decoding: request.body, as: UTF8.self) == "{\"a\":true}")
    }

    @Test func chunkedBodiesAreReassembled() throws {
        let head = "POST /v1/messages HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"
        guard case .incomplete = RedactProxy.parse(Data((head + "4\r\n{\"a\"\r\n").utf8)) else { Issue.record("partial"); return }
        guard case .complete(let request) = RedactProxy.parse(Data((head + "4\r\n{\"a\"\r\n6;x=1\r\n:true}\r\n0\r\n\r\n").utf8)) else {
            Issue.record("complete"); return
        }
        #expect(String(decoding: request.body, as: UTF8.self) == "{\"a\":true}")
        #expect(throws: RedactProxy.InvalidChunk.self) { try RedactProxy.dechunk(Data("zz\r\n".utf8)) }
    }

    @Test func malformedRequestLinesAreRejected() {
        guard case .invalid = RedactProxy.parse(Data("GARBAGE\r\n\r\n".utf8)) else { Issue.record("bad line"); return }
    }

    /// Seen live: chatgpt.com sends Codex's events with no Content-Type, so no tool call
    /// got its value back and apply_patch wrote `$(cat …)` into the file.
    @Test func anUnlabelledReplyToAnEventRequestIsTreatedAsEvents() {
        #expect(RedactProxy.isEventStream(status: 200, contentType: nil, accept: "text/event-stream"))
        #expect(RedactProxy.isEventStream(status: 200, contentType: "text/event-stream; charset=utf-8", accept: nil))
        #expect(!RedactProxy.isEventStream(status: 200, contentType: nil, accept: "*/*"), "a plain reply (GET /models) is left alone")
        #expect(!RedactProxy.isEventStream(status: 200, contentType: "application/json", accept: "text/event-stream"))
        #expect(!RedactProxy.isEventStream(status: 500, contentType: nil, accept: "text/event-stream"))
    }

    @Test func codexPathsAreRoutedByTheirPrefix() {
        #expect(RedactProxy.route("/codex/responses") == (.codex, "/responses"))
        #expect(RedactProxy.route("/codex/models?client_version=1") == (.codex, "/models?client_version=1"))
        #expect(RedactProxy.route("/codex") == (.codex, "/"))
        #expect(RedactProxy.route("/v1/messages") == (.claudeCode, "/v1/messages"))
        #expect(RedactProxy.route("/codexx/responses") == (.claudeCode, "/codexx/responses"))
    }

    // MARK: - End to end

    /// The real proxy on a loopback port, the upstream stubbed: the API gets the
    /// redacted body with auth intact, and Claude Code gets the reply unchanged.
    @Test func proxyRedactsTheBodyAndStreamsTheReplyBack() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-proxy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = SecretVault(directory: dir)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubUpstream.self]
        let proxy = try RedactProxy(
            port: 0, upstream: URL(string: "https://upstream.test")!, routesCodex: true, codexGateway: { URL(string: "https://openai.test/v1/")! }, configuration: config,
            redact: { SecretRedactor.redactJSON($0, known: vault.known, reference: vault.reference(for:type:)) },
            onRequest: { _, _, _ in })
        defer { proxy.stop() }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            proxy.start { continuation.resume(with: $0) }
        }

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/messages?beta=true")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("caller-auth", forHTTPHeaderField: "x-api-key")
        request.httpBody = Data(#"{"messages":[{"role":"user","content":"deploy with TOKEN=\#(Self.papiKey)"}]}"#.utf8)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)

        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == StubUpstream.reply)
        let sent = String(decoding: StubUpstream.received.body, as: UTF8.self)
        #expect(!sent.contains(Self.papiKey))
        #expect(sent.contains("TOKEN=$(cat \(dir.path)/TOKEN-"))
        #expect(StubUpstream.received.url == "https://upstream.test/v1/messages?beta=true")
        #expect(StubUpstream.received.auth == "caller-auth", "auth headers pass through untouched")

        // Codex: its prefix picks the other upstream and is stripped; the body gets the note.
        var codex = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/codex/responses")!)
        codex.httpMethod = "POST"
        codex.setValue("application/json", forHTTPHeaderField: "Content-Type")
        codex.httpBody = Data(#"{"input":[{"type":"message","role":"user","content":"deploy with TOKEN=\#(Self.papiKey)"}],"stream":true}"#.utf8)
        let (codexData, codexResponse) = try await URLSession(configuration: .ephemeral).data(for: codex)
        #expect((codexResponse as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: codexData, as: UTF8.self) == StubUpstream.reply)
        #expect(StubUpstream.received.url == "https://openai.test/v1/responses")
        let codexSent = String(decoding: StubUpstream.received.body, as: UTF8.self)
        #expect(!codexSent.contains(Self.papiKey) && codexSent.contains(SecretRedactor.referenceNote))
    }
}

/// Stands in for the Anthropic API inside the proxy's URLSession.
private final class StubUpstream: URLProtocol {
    static let reply = "event: ping\ndata: {}\n\nevent: message_stop\ndata: {}\n\n"
    nonisolated(unsafe) static var received: (url: String, auth: String?, body: Data) = ("", nil, Data())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        Self.received = (request.url?.absoluteString ?? "", request.value(forHTTPHeaderField: "x-api-key"), body)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
