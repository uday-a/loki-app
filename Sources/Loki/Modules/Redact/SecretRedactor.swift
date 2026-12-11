import Foundation
import os

/// Finds secrets in what Claude Code sends and swaps each for a reference the
/// shell can resolve (`$(cat ~/.loki/secrets/NAME-hash)`). Pure statics, no I/O:
/// `SecretVault` supplies `known` values and writes the files behind `reference`.
enum SecretRedactor {
    private static let log = Logger(subsystem: "com.uday.loki", category: "redact")

    struct Rule: Sendable {
        /// Fixed type name; nil = the matched key name (capture group 1).
        let type: String?
        /// What it catches, in plain words (Redact page).
        let label: String
        let regex: NSRegularExpression
        /// Capture group holding the secret itself (0 = whole match).
        let valueGroup: Int
        /// Your own patterns run under a time budget; built-ins are vetted.
        var isCustom = false
        /// Words every match contains, for a rule whose matches never cross a line:
        /// it then runs only on the lines holding one (`lineMatches`).
        var lineFilter: NSRegularExpression?
    }

    /// Specific → generic, each run on the text the earlier rules already rewrote,
    /// so a reference (`$(cat …)`) is never matched again.
    static let rules: [Rule] = {
        func rule(_ type: String?, _ label: String, _ pattern: String, group: Int = 0,
                  _ options: NSRegularExpression.Options = [], lines words: String? = nil) -> Rule {
            Rule(type: type, label: label, regex: try! NSRegularExpression(pattern: pattern, options: options),   // constants; covered by tests
                 valueGroup: group,
                 lineFilter: words.map { try! NSRegularExpression(pattern: $0, options: options) })
        }
        let names = "api[_-]?key|access[_-]?key|secret[_-]?key|private[_-]?key|secret|token|password|passwd|pwd|pass"
        // Built-ins have no time budget (a skipped rule could leak a secret), so
        // each must stay linear: no unbounded scan restarted from every position of
        // a long run (`a.a.a…`, `eyJeyJ…`, `tokentoken…` took minutes at 200 k chars).
        // `RedactStressTests` holds every rule to that on adversarial input.
        return [
            // A key body never holds another BEGIN: one scan per block, not per BEGIN.
            rule("PRIVATE_KEY", "Private keys · PEM blocks",
                 "-----BEGIN[A-Z ]{0,24}PRIVATE KEY-----(?:(?!-----BEGIN)[\\s\\S])*?-----END[A-Z ]{0,24}PRIVATE KEY-----"),
            rule("ANTHROPIC_KEY", "Anthropic · sk-ant-…", "(?<![A-Za-z0-9_-])sk-ant-[A-Za-z0-9_-]{20,}"),
            // The digit lookahead keeps kebab-case names (sk-folding-cube…) out.
            rule("SK_KEY", "OpenAI and other sk- keys",
                 "(?<![A-Za-z0-9_-])sk-(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9][A-Za-z0-9_-]{18,}"),
            rule("AWS_ACCESS_KEY", "AWS access key IDs · AKIA…, ASIA…",
                 "(?<![A-Z0-9])(?:AKIA|ASIA|AGPA|AIDA|AROA|AIPA|ANPA|ANVA)[0-9A-Z]{16}(?![A-Z0-9])"),
            rule("GITHUB_TOKEN", "GitHub · ghp_…, github_pat_…",
                 "(?<![A-Za-z0-9_])(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})"),
            rule("GOOGLE_API_KEY", "Google · AIza…", "(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}"),
            rule("SLACK_TOKEN", "Slack · xoxb-…, xoxp-…", "(?<![A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{10,}"),
            rule("GITLAB_TOKEN", "GitLab · glpat-…, gldt-…", "(?<![A-Za-z0-9_-])gl(?:pat|dt|ptt|rt)-[A-Za-z0-9_-]{20,}"),
            rule("NPM_TOKEN", "npm · npm_…", "(?<![A-Za-z0-9_])npm_[A-Za-z0-9]{36}(?![A-Za-z0-9])"),
            rule("STRIPE_KEY", "Stripe · sk_live_…, rk_…, pk_…", "(?<![A-Za-z0-9_])(?:sk|pk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"),
            // Starts at a token boundary: an `eyJ` inside a longer run isn't a JWT.
            rule("JWT", "JWTs · eyJ….eyJ…", "(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]+\\.eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+"),
            rule("BEARER_TOKEN", "Bearer tokens", "\\bBearer\\s+([A-Za-z0-9._~+/-]{20,}=*)", group: 1, [.caseInsensitive]),
            rule("URL_PASSWORD", "Passwords in URLs · postgres://user:…@host",
                 "\\b[A-Za-z][A-Za-z0-9+.-]{0,31}://[^\\s/@:'\"<>]*:(?![$<{*])(?=[^\\s/@'\"<>]*[0-9]|[^\\s/@'\"<>]{16})([^\\s/@'\"<>]{6,})@",
                 group: 1),
            // Anyone holding one can post to the channel.
            rule("WEBHOOK_URL", "Slack and Discord webhooks",
                 "(?:hooks\\.slack\\.com/(?:services|workflows|triggers)/|discord(?:app)?\\.com/api/webhooks/)([A-Za-z0-9/_-]{20,})", group: 1),
            // A .env line (`NAME=value`, no spaces around `=`, optionally after a Read
            // line number): the whole value, symbols included, 8+ chars, whatever follows
            // the secret word in the name (`GROQ_TOKEN_AJS`, `…_PASSWORD_PREPROD`). Not a
            // `$VAR`/`$(…)`, path, URL (credentials are caught above), `call(…)` or a
            // value ending in `,` (a keyword argument on its own line: `api_key=org.api_key,`).
            // Names are UPPER_SNAKE, or lower_snake with an unquoted value holding a digit:
            // camelCase is code (JSX `keyboardType="…"`, boto `SecretId=…`).
            rule(nil, ".env lines · NAME_TOKEN=…, DB_PASSWORD=…",
                 #"(?m)^[ \t]*(?:\d+[\t→][ \t]*)?(?:export[ \t]+)?"#
                 + #"([A-Z0-9_]{0,48}(?:KEY|SECRET|TOKEN|PASSW(?:OR)?D|PWD|PASS)[A-Z0-9_]{0,48}|[a-z0-9_]{0,48}(?:key|secret|token|passw(?:or)?d|pwd|pass)[a-z0-9_]{0,48}(?==[^"'\s]*[0-9]))="#
                 + #"(["']?)(?![$<{*/]|~/|\.{1,2}/|https?://|[A-Za-z_][A-Za-z0-9_.]*\()(?=[^\s"']*[A-Za-z])(?=[^\s"']*[^A-Za-z\s"'])"#
                 + #"([^\s"']{8,})(?<!,)\2[ \t]*(?:#.*)?$"#,
                 group: 3),
            // `NAME=value`, `"apiKey": "value"`, `x-api-key: value`: secrets with no
            // known prefix (PAPI, Hasura). The name must END in a secret word, the value
            // needs a letter and a digit, 8+ chars, and no `.`/`(` so code like
            // `token = process.env.S3_TOKEN` or `hashPassword(pw1)` is left alone.
            // Right after `:` only `name=` counts (.npmrc `//host/:_authToken=…`):
            // `…:secret:prod/db` is an ARN naming a secret, not one.
            // A name never starts right after a value character (`=`, `+`, `@`, …), so a
            // long `a=pass=pass…` run isn't rescanned from every `=`; the look-aheads stop at 512.
            // Tried at every word start it was most of the redaction time, so it runs only
            // on lines where a name's last word is followed by `:`/`=` (every match has one).
            rule(nil, "Named secrets · API_KEY=…, x-api-key: …",
                 "(?:(?<![A-Za-z0-9_:=+@!%|\\\\*~^$-])|(?<=:)(?=[A-Za-z0-9_-]*?(?:\(names))[\"']?[ \\t]*=))([A-Za-z0-9_-]*?(?:\(names)))"
                 + "([\"']?[ \\t]*[:=][ \\t]*[\"']?)"
                 + "(?![$\\[<{*])(?=[^\\s\"'`,;:()<>\\[\\]{}&.]{0,512}[0-9])(?=[^\\s\"'`,;:()<>\\[\\]{}&.]{0,512}[A-Za-z])"
                 + "([^\\s\"'`,;:()<>\\[\\]{}&.]{8,})(?=$|[\\s\"'`,;)\\]}&])",
                 group: 3, [.caseInsensitive], lines: "(?:key|secret|token|passw(?:or)?d|pwd|pass)[\"']?[ \\t]*[:=]"),
            // After the named rules so a key with a name keeps it (`GROQ_API_KEY`); this
            // catches the bare ones (SQL seeds, lists, docs).
            rule("API_KEY", "More providers · gsk_, hf_, xai-, nvapi-, whsec_, …",
                 "(?<![A-Za-z0-9_-])(?:gsk_[A-Za-z0-9]{40,}|csk-[a-z0-9]{40,}|nvapi-[A-Za-z0-9_-]{40,}|xai-[A-Za-z0-9]{40,}"
                 + "|hf_[A-Za-z0-9]{30,}|pplx-[A-Za-z0-9]{40,}|r8_[A-Za-z0-9]{30,}|tvly-[A-Za-z0-9-]{20,}|whsec_[A-Za-z0-9+/=]{20,}"
                 + "|sb_secret_[A-Za-z0-9_-]{20,}|SG\\.[A-Za-z0-9_-]{16,}\\.[A-Za-z0-9_-]{16,}|shp(?:at|ca|pa|ss)_[a-fA-F0-9]{32}"
                 + "|dop_v1_[a-f0-9]{64}|lin_api_[A-Za-z0-9]{30,}|figd_[A-Za-z0-9_-]{30,}|glsa_[A-Za-z0-9_]{30,}"
                 + "|sntrys_[A-Za-z0-9+/=_-]{30,}|ntn_[A-Za-z0-9]{30,}|pypi-AgE[A-Za-z0-9_-]{50,}|polar_[a-z]{2,4}_[A-Za-z0-9]{30,})"),
            // Broadest, so last: a bare AWS secret has no prefix, only its shape:
            // exactly 40 base64 chars with lower, upper, digit and a `+` or `/`
            // (class names and git SHAs have neither). Not the tail of a URL, dotted
            // name or `_`/`-` run, not a `/path`, not padded base64 (`…=`) or a PEM line.
            // Named keys (`aws_secret_access_key = …`) are caught by the rule above.
            rule("AWS_SECRET", "AWS secret keys · 40 mixed characters",
                 "(?<![A-Za-z0-9+/._:@-])(?!/)(?=[A-Za-z0-9+/]*[a-z])(?=[A-Za-z0-9+/]*[A-Z])(?=[A-Za-z0-9+/]*[0-9])(?=[A-Za-z0-9+/]*[+/])"
                 + "[A-Za-z0-9+/]{40}(?![A-Za-z0-9+/._=-]|\\r?\\n-----END)"),
        ]
    }()

    /// A value already caught once: hidden wherever it shows up again, even
    /// with nothing around it that looks like a secret.
    struct Known: Sendable {
        let value: String
        let type: String
        let reference: String
        /// The value as it can come back in a later request: as put back into a Codex
        /// tool call (JS-escaped in a script, JSON-escaped in arguments, a multi-line
        /// value with each patch line's `+`), which Codex keeps in its history and
        /// sends again. Longest first; the plain value is one of them.
        let forms: [String]

        init(value: String, type: String, reference: String) {
            self.value = value
            self.type = type
            self.reference = reference
            var lines = [value]
            if value.contains("\n") { lines += ["+", "-", " "].map { value.replacingOccurrences(of: "\n", with: "\n" + $0) } }
            var forms = Set(lines)
            for line in lines { forms.insert(SecretRedactor.jsEscaped(line)); forms.insert(SecretRedactor.jsonEscaped(line)) }
            self.forms = forms.sorted { $0.count > $1.count }
        }
    }

    /// Replaces every secret in `text`: `rules`, then `custom`, then `known` values
    /// (longest first). Known values go last so one that happens to be part of a
    /// longer secret can't swap out half of it and leave the rest readable.
    static func redact(
        _ text: String,
        known: [Known],
        custom: [Rule] = [],
        reference: (_ value: String, _ type: String) -> String
    ) -> (text: String, caught: [String: Int]) {
        var out = text
        var caught: [String: Int] = [:]
        for rule in rules + custom {
            let ns = out as NSString
            let matches: [NSTextCheckingResult]
            if rule.isCustom {
                let bounded = boundedMatches(rule.regex, in: out, budget: customBudget)
                if bounded.timedOut {
                    log.error("pattern \(rule.type ?? "", privacy: .public) ran out of time on \(ns.length) characters; kept \(bounded.matches.count) matches")
                }
                matches = bounded.matches
            } else if let filter = rule.lineFilter {
                matches = lineMatches(rule.regex, filter: filter, in: ns)
            } else {
                matches = rule.regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            }
            guard !matches.isEmpty else { continue }
            let edited = NSMutableString(string: out)
            for match in matches.reversed() {      // back to front: earlier ranges stay valid
                var range = match.range(at: rule.valueGroup)
                guard range.location != NSNotFound, range.length > 0 else { continue }
                if !rule.isCustom, rule.type != "PRIVATE_KEY" { range = endingAtEscape(range, in: ns) }
                let value = ns.substring(with: range)
                if !rule.isCustom, isPlaceholder(value) { continue }
                let type = rule.type ?? typeName(ns.substring(with: match.range(at: 1)))
                edited.replaceCharacters(in: range, with: reference(value, type))
                caught[type, default: 0] += 1
            }
            out = edited as String
        }
        for secret in known {
            for form in secret.forms where out.contains(form) {
                caught[secret.type, default: 0] += out.components(separatedBy: form).count - 1
                out = out.replacingOccurrences(of: form, with: secret.reference)
            }
        }
        return (out, caught)
    }

    /// Redacts every string value of a JSON request body; keys, numbers and
    /// thinking blocks (signed by the API, rejected if edited) stay as they are.
    /// Clean JSON keeps its original bytes. nil means it couldn't be checked.
    static func redactJSON(
        _ data: Data,
        known: [Known],
        custom: [Rule] = [],
        reference: (_ value: String, _ type: String) -> String
    ) -> (data: Data, caught: [String: Int])? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        var caught: [String: Int] = [:]
        let redacted = walk(object) { string in
            let result = redact(string, known: known, custom: custom, reference: reference)
            for (type, count) in result.caught { caught[type, default: 0] += count }
            return result.text
        }
        guard !caught.isEmpty else { return (data, caught) }
        guard let out = try? JSONSerialization.data(withJSONObject: addingReferenceNote(redacted), options: [.fragmentsAllowed, .withoutEscapingSlashes])
        else { return nil }
        return (out, caught)
    }

    /// How a tool call's input is written, which decides where values go back.
    enum ToolInput: Sendable {
        /// A JSON document: Claude's tool calls, Codex's function calls.
        case json
        /// Free text: Codex's apply_patch.
        case text
        /// A Codex shell call's JSON: a shell reads its references, so only patches
        /// inside it (`["apply_patch", …]`, `apply_patch <<'EOF'`) get values, since
        /// Codex applies those itself without a shell.
        case shellJSON
        /// Codex code mode's JavaScript: the same, and values are JS-escaped since the
        /// patch sits in a string literal.
        case script
    }

    /// The reverse, for a tool call's input on its way back: each reference becomes
    /// its value again, so file edits put the real secret in the file.
    /// nil = no reference in it (send it on unchanged).
    static func restore(_ input: String, as kind: ToolInput, known: [Known]) -> String? {
        guard input.contains("$(cat "), !known.isEmpty else { return nil }
        switch kind {
        case .text:
            let out = restoreString(input, known: known, patchesOnly: false, escapeJS: false)
            return out == input ? nil : out
        case .script:
            let out = restoreString(input, known: known, patchesOnly: true, escapeJS: true)
            return out == input ? nil : out
        case .json, .shellJSON:
            guard let object = try? JSONSerialization.jsonObject(with: Data(input.utf8), options: [.fragmentsAllowed]) else { return nil }
            var changed = false
            let restored = walk(object) { string in
                let out = restoreString(string, known: known, patchesOnly: kind == .shellJSON, escapeJS: false)
                if out != string { changed = true }
                return out
            }
            guard changed, let data = try? JSONSerialization.data(withJSONObject: restored, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
    }

    static func restoreJSON(_ json: String, known: [Known]) -> String? { restore(json, as: .json, known: known) }

    /// A patch's text, in a decoded string or inside a JS string literal (then cut
    /// short at the literal's end only by `*** End Patch`).
    private static let patchSpan = try! NSRegularExpression(pattern: #"\*\*\* Begin Patch[\s\S]*?(?:\*\*\* End Patch|\z)"#)   // constant; covered by tests

    private static func restoreString(_ text: String, known: [Known], patchesOnly: Bool, escapeJS: Bool) -> String {
        let ns = text as NSString
        let edited = NSMutableString(string: text)
        for span in patchSpan.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            edited.replaceCharacters(in: span.range, with: restoreInPatch(ns.substring(with: span.range), known: known, escapeJS: escapeJS))
        }
        var out = edited as String
        if !patchesOnly {
            for secret in known where out.contains(secret.reference) {
                out = out.replacingOccurrences(of: secret.reference, with: secret.value)
            }
        }
        return out
    }

    /// Inside a patch, a value spanning lines (a PEM key) repeats its line's `+`/`-`/` `
    /// on each line it adds, or the hunk no longer parses.
    private static func restoreInPatch(_ patch: String, known: [Known], escapeJS: Bool) -> String {
        var out = patch
        for secret in known where out.contains(secret.reference) {
            let text = NSMutableString(string: out)
            var ranges: [NSRange] = []
            var from = 0
            while true {
                let found = text.range(of: secret.reference, range: NSRange(location: from, length: text.length - from))
                if found.location == NSNotFound { break }
                ranges.append(found)
                from = found.location + found.length
            }
            for range in ranges.reversed() {
                let before = text.substring(to: range.location)
                let breaks = [before.range(of: "\n", options: .backwards)?.upperBound,
                              escapeJS ? before.range(of: "\\n", options: .backwards)?.upperBound : nil]
                let lineStart = breaks.compactMap { $0 }.max() ?? before.startIndex
                let marker = before[lineStart...].first.map(String.init).flatMap { ["+", "-", " "].contains($0) ? $0 : nil } ?? ""
                let value = secret.value.replacingOccurrences(of: "\n", with: "\n" + marker)
                text.replaceCharacters(in: range, with: escapeJS ? jsEscaped(value) : value)
            }
            out = text as String
        }
        return out
    }

    /// As inside a JSON string (no quotes around it).
    static func jsonEscaped(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes]) else { return text }
        return String(String(decoding: data, as: UTF8.self).dropFirst(2).dropLast(2))
    }

    /// Safe inside any JS string literal: '…', "…" or `…`.
    static func jsEscaped(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "'": out += "\\'"
            case "`": out += "\\`"
            case "$": out += "\\$"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\u{2028}": out += "\\u2028"
            case "\u{2029}": out += "\\u2029"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Told to the model whenever a request hid something. File edits get the real
    /// value back from Loki; in shell commands a single-quoted reference reaches the
    /// command as literal text, not the secret.
    static let referenceNote = "Some values in this conversation were swapped for references like $(cat ~/.loki/secrets/NAME-hash) "
        + "to keep secrets out of the chat. Write a reference exactly where its value belongs: in file edits the real value is "
        + "put back, and in shell commands use it unquoted or inside double quotes so the shell reads it; never put it in "
        + "single quotes, and never print or echo what it holds."

    /// Appends `referenceNote` to the request's system prompt: a Messages request's
    /// `system`, or for Codex (`input` items, no system) a developer message at the
    /// end. Last either way, so the prefix the client caches stays as it was.
    private static func addingReferenceNote(_ value: Any) -> Any {
        guard var request = value as? [String: Any] else { return value }
        if request["messages"] != nil {
            switch request["system"] {
            case let blocks as [Any]: request["system"] = blocks + [["type": "text", "text": referenceNote]]
            case let text as String: request["system"] = text + "\n\n" + referenceNote
            default: return value   // no system: a follow-up on a conversation the API keeps, whose prompt stays as stored
            }
            return request
        }
        if let input = request["input"] as? [Any] {
            if let instructions = request["instructions"] as? String {
                request["instructions"] = instructions + "\n\n" + referenceNote
            } else {
                request["input"] = input + [["type": "message", "role": "developer",
                                             "content": [["type": "input_text", "text": referenceNote]]]]
            }
            return request
        }
        return value
    }

    private static func walk(_ value: Any, _ edit: (String) -> String) -> Any {
        switch value {
        case let string as String:
            return edit(string)
        case let array as [Any]:
            return array.map { walk($0, edit) }
        case let object as [String: Any]:
            // Signed thinking and Codex's encrypted reasoning must stay byte-identical;
            // base64 image/PDF data holds no readable text and would cost every request
            // a scan of megabytes.
            if let type = object["type"] as? String,
               ["thinking", "redacted_thinking", "base64", "reasoning", "input_image"].contains(type) { return object }
            return object.mapValues { walk($0, edit) }
        default:
            return value
        }
    }

    /// Text shown as a JSON string (Codex prints a tool's result that way: `"output":
    /// "API_KEY=abc123\\n"`) carries line breaks and quotes as `\\n`, `\\"`. A value never
    /// runs on into one, or the saved secret would end in it and commands get it wrong.
    private static let jsonEscape = try! NSRegularExpression(pattern: #"\\(?:[nrt"]|$)"#)   // constant; covered by tests

    private static func endingAtEscape(_ range: NSRange, in text: NSString) -> NSRange {
        guard let escape = jsonEscape.firstMatch(in: text as String, range: range), escape.range.location > range.location else { return range }
        return NSRange(location: range.location, length: escape.range.location - range.location)
    }

    /// Test and docs values (`mock-token-123`, AWS's `…EXAMPLE` keys): harmless to
    /// send, and hiding them gets in the way of editing tests. Short values only, so
    /// a long random key (PEM, JWT) never skips by chance. Built-in rules only.
    private static let placeholder = try! NSRegularExpression(   // constant; covered by tests
        pattern: "^(?:test|your|xxx)|^(?:[a-z]{1,8}[-_]){1,2}(?:your|xxx)|mock|fake|dummy|sample|example|placeholder|changeme|unittest", options: [.caseInsensitive])

    static func isPlaceholder(_ value: String) -> Bool {
        value.count <= 64 && placeholder.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length)) != nil
    }

    /// `x-api-key` → `X_API_KEY`: a name safe for a file and readable by the model.
    static func typeName(_ key: String) -> String {
        let name = String(key.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(40))
        return name.isEmpty ? "SECRET" : name
    }

    // MARK: - Your own patterns

    enum PatternProblem: Error, Equatable {
        case invalid, matchesOrdinaryText, tooSlow

        var message: String {
            switch self {
            case .invalid: "That isn't a valid pattern (1 to 300 characters)."
            case .matchesOrdinaryText: "That pattern also matches ordinary text, so it would hide far too much."
            case .tooSlow: "That pattern takes too long on long text, so it could stall Claude Code."
            }
        }
    }

    /// Longest a custom pattern may spend on one string while redacting.
    static let customBudget: TimeInterval = 0.2

    /// Text no secret pattern should ever touch.
    private static let ordinaryText = [
        "The quick brown fox jumps over the lazy dog, then naps for 20 minutes.",
        "let total = items.count + 1 // see README.md",
    ]

    /// Compiles and vets a pattern you add. A capture group hides only that group
    /// (`PAPI-Key: (\w+)`); otherwise the whole match is hidden.
    static func customRule(name: String, pattern: String) throws(PatternProblem) -> Rule {
        guard (1...300).contains(pattern.count), let regex = try? NSRegularExpression(pattern: pattern) else { throw .invalid }
        let rule = Rule(type: typeName(name.isEmpty ? "CUSTOM" : name), label: pattern, regex: regex,
                        valueGroup: regex.numberOfCaptureGroups > 0 ? 1 : 0, isCustom: true)
        for text in [""] + ordinaryText where regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
            throw .matchesOrdinaryText
        }
        // Catastrophic backtracking shows up on long repetitive input.
        for probe in [String(repeating: "a", count: 20_000) + "!", String(repeating: "aA1-_ /", count: 4_000) + "\u{0}"] {
            if boundedMatches(regex, in: probe, budget: 0.1).timedOut { throw .tooSlow }
        }
        return rule
    }

    /// Matches found before `budget` ran out (`.reportProgress` lets a runaway
    /// regex be stopped mid-scan instead of hanging the request).
    static func boundedMatches(_ regex: NSRegularExpression, in text: String, budget: TimeInterval)
        -> (matches: [NSTextCheckingResult], timedOut: Bool) {
        let deadline = Date().addingTimeInterval(budget)
        var matches: [NSTextCheckingResult] = []
        var timedOut = false
        regex.enumerateMatches(in: text, options: .reportProgress, range: NSRange(location: 0, length: (text as NSString).length)) { match, _, stop in
            if let match { matches.append(match) }
            if Date() > deadline { timedOut = true; stop.pointee = true }
        }
        return (matches, timedOut)
    }

    /// What `regex` finds in the whole text, scanning only the lines `filter` hits.
    /// Same matches, as long as no match spans a line break: a range's opaque bounds
    /// read like the line break beside it (lookbehind sees nothing, `$` matches).
    static func lineMatches(_ regex: NSRegularExpression, filter: NSRegularExpression, in text: NSString)
        -> [NSTextCheckingResult] {
        var matches: [NSTextCheckingResult] = []
        var scannedTo = 0
        filter.enumerateMatches(in: text as String, range: NSRange(location: 0, length: text.length)) { hit, _, _ in
            guard let hit, hit.range.location >= scannedTo else { return }
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: hit.range.location, length: 0))
            matches += regex.matches(in: text as String, range: NSRange(location: start, length: contentsEnd - start))
            scannedTo = end
        }
        return matches
    }
}
