import Foundation
import Testing
@testable import Loki

struct CodexSettingsTests {
    private let proxyURL = "http://127.0.0.1:8128"

    /// Quoting a TOML key changes its spelling, not its identity. Missing an
    /// existing provider would both bypass its gateway and write a duplicate key.
    @Test(arguments: [
        "\"model_provider\" = \"azure\"\n",
        "'model_provider' = 'azure'\n",
        "\"model_provider\" = \"az\\u0075re\"\n",
    ])
    func quotedProviderKeysStillProtectTheUsersGateway(_ original: String) {
        #expect(throws: CodexSettings.Problem.ownProvider("azure")) {
            try CodexSettings.connected(original, proxyURL: proxyURL)
        }
    }

    /// Off must restore the user's exact key/value syntax, including escapes.
    @Test(arguments: [
        "\"model_provider\" = \"openai\" # explicit default\n",
        "'model_provider' = 'openai'\n",
        "model_provider = \"open\\u0061i\"\n",
    ])
    func connectingRecognizesAndRestoresEverySpellingOfTheDefault(_ original: String) throws {
        let connected = try CodexSettings.connected(original, proxyURL: proxyURL)
        #expect(connected.previous == String(original.dropLast()))
        #expect(CodexSettings.isConnected(connected.text))
        #expect(CodexSettings.disconnected(connected.text, previous: connected.previous) == original)
    }

    /// Triple quotes in comments or an ordinary string must never hide the
    /// provider below them and lead to invalid TOML with two model_provider keys.
    @Test(arguments: [
        "# Instructions use \"\"\" delimiters\n",
        "# Instructions use ''' delimiters\n",
        "developer_instructions = 'Use \"\"\" as delimiters.'\n",
        "developer_instructions = \"Use ''' as delimiters.\"\n",
    ])
    func quotedTextOutsideMultilineStringsDoesNotHideTheProvider(_ prefix: String) throws {
        let original = prefix + "model_provider = 'openai'\n"
        let connected = try CodexSettings.connected(original, proxyURL: proxyURL)
        #expect(connected.previous == "model_provider = 'openai'")
        #expect(CodexSettings.disconnected(connected.text, previous: connected.previous) == original)
    }

    /// A profile wins over the root provider. All valid quoted table headers
    /// must be detected, otherwise the UI claims coverage while Codex bypasses it.
    @Test(arguments: [
        "[profiles.'work']",
        "['profiles'.'work']",
        "[\"profiles\".\"work\"]",
    ])
    func quotedActiveProfilesCannotBypassRedact(_ header: String) {
        let original = "profile = 'work'\n\n" + header + "\nmodel_provider = 'azure'\n"
        #expect(throws: CodexSettings.Problem.profileProvider("work")) {
            try CodexSettings.connected(original, proxyURL: proxyURL)
        }
    }

    /// Text that merely looks like a provider inside a real multiline string
    /// is not configuration, and must be preserved through the on/off cycle.
    @Test func multilineInstructionsKeepTheirApparentTablesAndKeys() throws {
        let original = "developer_instructions = \"\"\"\n[profiles.work]\nmodel_provider = 'azure'\n\"\"\"\nmodel_provider = 'openai'\n"
        let connected = try CodexSettings.connected(original, proxyURL: proxyURL)
        #expect(connected.previous == "model_provider = 'openai'")
        #expect(CodexSettings.disconnected(connected.text, previous: connected.previous) == original)
    }

    /// A table belonging to the user must never be replaced just because its
    /// path uses quoted TOML segments.
    @Test(arguments: ["['model_providers'.'loki']", "[\"model_providers\".\"loki\"]"])
    func quotedForeignLokiProvidersAreLeftAlone(_ header: String) {
        let original = header + "\nbase_url = 'https://gateway.example.test/v1'\n"
        #expect(throws: CodexSettings.Problem.foreignTable) {
            try CodexSettings.connected(original, proxyURL: proxyURL)
        }
    }

    /// Editors may change newline style while Redact is connected. Off must
    /// still remove only the managed table, and reconnect must remain possible.
    @Test func changingToCRLFDoesNotLeaveAnOrphanedProvider() throws {
        let original = "model_provider = 'openai'\n\n[projects.'fixture']\ntrust_level = 'trusted'\n"
        let connected = try CodexSettings.connected(original, proxyURL: proxyURL)
        let edited = connected.text.replacingOccurrences(of: "\n", with: "\r\n")
        let restored = CodexSettings.disconnected(edited, previous: connected.previous)
        #expect(restored == original.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(!restored.contains("[model_providers.loki]"))
        #expect(throws: Never.self) { try CodexSettings.connected(restored, proxyURL: proxyURL) }
    }
}
