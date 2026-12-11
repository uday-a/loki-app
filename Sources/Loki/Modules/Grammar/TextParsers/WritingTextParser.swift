import Foundation

struct WritingSelectionCopy {
    let text: String
    let html: String?
    let rtf: Data?
    let chromium: Data?

    static func matches(_ copied: String, selected: String) -> Bool {
        func normalizeNewlines(_ value: String) -> String {
            value.replacingOccurrences(of: "\r\n", with: "\n")
        }
        let plain = normalizeNewlines(copied)
        let selection = normalizeNewlines(selected)
        return plain == selection || (!selection.hasSuffix("\n") && plain == selection + "\n")
    }
}

enum WritingPaste {
    case plain
    case slack(original: NSDictionary, replacement: Data)
    case slackHTMLWord(String)
}

@MainActor
protocol WritingDraft: AnyObject {
    var original: String { get }
    var spellingRanges: [NSRange] { get }
    func replacingSpelling(in range: NSRange, with word: String) -> String?
    func rewrite(tone: TonePreset, language: String?, context: String?, client: MLXClient) async throws -> String
    func paste(for suggestion: String) -> WritingPaste?
}

extension WritingDraft {
    func rewrite(tone: TonePreset, language: String?, context: String?) async throws -> String {
        try await rewrite(tone: tone, language: language, context: context, client: .shared)
    }
}

enum ExtractedWritingContent {
    case prose(NSRange)
    case structured(any WritingDraft)
    case unsupported
}

@MainActor
protocol WritingTextParser {
    func extract(_ text: String, from copy: WritingSelectionCopy?) -> ExtractedWritingContent
}

enum WritingEditor {
    case generic, slack, teams

    init(bundleIdentifier: String?) {
        switch bundleIdentifier {
        case "com.tinyspeck.slackmacgap": self = .slack
        case "com.microsoft.teams", "com.microsoft.teams2": self = .teams
        default: self = .generic
        }
    }

    /// Shown when an edit was not made. Ordinary editors too: Loki refuses when the
    /// text moved or is styled, and a card that closes with nothing changed and
    /// nothing said looks like Apply did nothing (ISSUE-019).
    var refusedEditNotice: String {
        self == .generic ? "Edit not applied · the text changed or is formatted" : "Couldn’t verify the edit in \(name)"
    }

    var name: String {
        switch self {
        case .generic: "the editor"
        case .slack: "Slack"
        case .teams: "Teams"
        }
    }

    @MainActor func rewriteContext() async -> String? {
        // Nearby chat history belongs to other messages. Generate only from
        // the captured draft when a conversation editor owns the caret.
        guard self == .generic else { return nil }
        return await ScreenContextReader.captureForTargetApp()?.promptBlock
    }

    @MainActor var parser: any WritingTextParser {
        switch self {
        case .generic: GenericTextParser()
        case .slack: SlackTextParser()
        case .teams: TeamsTextParser()
        }
    }
}
