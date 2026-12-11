@preconcurrency import ApplicationServices
import AppKit
import Foundation

/// What's on screen in the app being dictated into, read through
/// Accessibility when dictation starts. Used two ways, both on-device:
/// names/terms bias the speech recognizer, and a short summary helps the
/// optional AI clean-up spell things the way the page does.
struct ScreenContext: Sendable, Equatable {
    var appName: String?
    var windowTitle: String?
    /// Visible window text in reading order, capped at `maxTextLength`.
    var text: String

    static let maxTextLength = 4000

    /// Names, products, acronyms and jargon worth biasing recognition toward.
    var vocabulary: [String] {
        Self.vocabulary(from: [appName, windowTitle, text].compactMap { $0 }.joined(separator: "\n"))
    }

    /// A compact block for the rewrite/clean-up prompt (≈ 1 k chars at most).
    var promptBlock: String? {
        var lines: [String] = []
        let place = [appName, windowTitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        if !place.isEmpty { lines.append("App: \(place)") }
        let terms = (vocabulary + Self.codeAndPathTerms(from: text))
            .reduce(into: [String]()) { acc, item in
                if !acc.contains(item) { acc.append(item) }
            }
            .prefix(40)
        if !terms.isEmpty { lines.append("Names and terms on screen: \(terms.joined(separator: ", "))") }
        let recent = String(text.suffix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !recent.isEmpty { lines.append("Recent text on screen: \(recent)") }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: - Vocabulary (pure)

    private static let commonWords: Set<String> = [
        "The", "This", "That", "These", "Those", "There", "Then", "They", "Their", "What", "When", "Where",
        "Which", "Who", "Why", "How", "And", "But", "For", "Not", "You", "Your", "Our", "Its", "Has", "Have",
        "Was", "Were", "Are", "Can", "Will", "Would", "Should", "Could", "Just", "Also", "With", "From",
        "About", "All", "Any", "Some", "More", "New", "One", "Yes", "Today", "Yesterday", "Tomorrow",
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "Reply", "Replies",
        "Edit", "View", "File", "Window", "Help", "Search", "Home", "Back", "Close", "Open", "Save", "Cancel",
        "Send", "Message", "Thread", "Show", "Hide", "Done", "Settings", "Here", "Hello", "Thanks", "Please",
    ]

    /// Capitalised words, acronyms, camelCase and alphanumeric identifiers,
    /// ranked by how often they appear. Plain lowercase words are skipped: the
    /// recognizer already knows them, and hints should stay specific.
    nonisolated static func vocabulary(from text: String, limit: Int = 100) -> [String] {
        let pattern = #"(?<![\p{L}\p{N}])(?:[A-Z]{2,}(?:/[A-Z]{2,})+(?![\p{L}\p{N}])|[\p{L}\p{N}][\p{L}\p{N}'’.\-]*[\p{L}\p{N}])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var counts: [String: Int] = [:]
        var order: [String] = []
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: match.range)
            let shortAcronym = word.count == 2 && word.allSatisfy(\.isUppercase)
            guard (word.count >= 3 || shortAcronym), word.count <= 40,
                  isDistinctive(word), !commonWords.contains(word) else { continue }
            if counts[word] == nil { order.append(word) }
            counts[word, default: 0] += 1
        }
        // Stable: more frequent first, then first appearance.
        return order.enumerated()
            .sorted { (counts[$0.element]!, -$0.offset) > (counts[$1.element]!, -$1.offset) }
            .prefix(limit)
            .map(\.element)
    }

    private nonisolated static func isDistinctive(_ word: String) -> Bool {
        guard let first = word.first, !word.allSatisfy(\.isNumber) else { return false }
        if first.isUppercase { return true }                                  // Portcast, PAPI
        if word.dropFirst().contains(where: \.isUppercase) { return true }   // iPhone, camelCase
        return word.contains(where: \.isNumber)                              // gpt4, v2-api
    }

    /// Extracts lowercase file-tree labels, slash-path segments, and snake_case /
    /// kebab-case identifiers visible on screen (e.g. `composables`, `utils`,
    /// `air_visibility`) so the local LLM can recognize and spell-correct code paths.
    nonisolated static func codeAndPathTerms(from text: String, limit: Int = 25) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let ns = text as NSString

        // 1. Slash-delimited path segments and snake_case / file.ext tokens on screen
        let pathPattern = #"(?:[A-Za-z0-9_.-]+/)+[A-Za-z0-9_.-]+|\b[a-z][a-z0-9]*(?:_[a-z0-9]+)+\b"#
        if let regex = try? NSRegularExpression(pattern: pathPattern) {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let token = ns.substring(with: match.range)
                for part in token.split(separator: "/").map(String.init) where part.count >= 3 && part.count <= 40 {
                    if seen.insert(part).inserted {
                        result.append(part)
                        if result.count >= limit { return result }
                    }
                }
            }
        }

        // 2. Standalone single-token lines from sidebars / file trees (e.g. "composables", "utils")
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 4, trimmed.count <= 32,
                  !trimmed.contains(" "),
                  trimmed.allSatisfy({ $0.isLetter || $0 == "_" || $0 == "-" || $0 == "." }),
                  !commonWords.contains(trimmed.capitalized) else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
                if result.count >= limit { return result }
            }
        }
        return result
    }
}

/// Reads `ScreenContext` from another app. Runs off the main thread with a
/// node, depth and time budget so a huge or hung window can't stall dictation.
enum ScreenContextReader {
    private static let maxNodes = 2500
    private static let maxDepth = 55
    private static let timeBudget: TimeInterval = 0.16
    private static let textRoles: Set<String> = [
        kAXStaticTextRole as String, kAXTextAreaRole as String, kAXTextFieldRole as String,
        "AXHeading", "AXLink", kAXCellRole as String, kAXButtonRole as String,
        kAXRowRole as String, "AXOutlineRow", "AXTreeItem",
    ]

    /// Captures the active target app's screen context off the main thread.
    static func captureForTargetApp() async -> ScreenContext? {
        guard let pid = await MainActor.run(body: {
            AccessibilityService.shared.resolveTargetApp()?.processIdentifier
        }) else {
            return nil
        }
        return await Task.detached(priority: .userInitiated) {
            capture(pid: pid)
        }.value
    }

    nonisolated static func capture(pid: pid_t) -> ScreenContext? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)   // a hung app answers nothing, quickly
        guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else {
            return nil
        }
        let deadline = Date().addingTimeInterval(timeBudget)
        var text = ""
        var previous = ""
        var visited = 0
        // Depth-first, children in order, so text comes out in reading order.
        var stack: [(AXUIElement, Int)] = [(window, 0)]
        while let (node, depth) = stack.popLast(), visited < maxNodes, Date() < deadline {
            visited += 1
            if string(node, kAXSubroleAttribute) == kAXSecureTextFieldSubrole as String { continue }  // never read passwords
            if let role = string(node, kAXRoleAttribute), textRoles.contains(role),
               let value = string(node, kAXValueAttribute)
                   ?? string(node, kAXTitleAttribute)
                   ?? string(node, kAXDescriptionAttribute) {
                let excerpt = String(value.suffix(ScreenContext.maxTextLength))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !excerpt.isEmpty, previous != excerpt {
                    if !text.isEmpty { text.append("\n") }
                    text.append(excerpt)
                    // Keep the latest text reached within the existing scan
                    // budget, even if older content filled the buffer first.
                    text = String(text.suffix(ScreenContext.maxTextLength))
                    previous = excerpt
                }
            }
            guard depth < maxDepth else { continue }
            var children: AnyObject?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &children) == .success,
               let list = children as? [AXUIElement] {
                stack.append(contentsOf: list.reversed().map { ($0, depth + 1) })
            }
        }
        return ScreenContext(
            appName: NSRunningApplication(processIdentifier: pid)?.localizedName,
            windowTitle: string(window, kAXTitleAttribute),
            text: text
        )
    }

    private nonisolated static func element(_ el: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private nonisolated static func string(_ el: AXUIElement, _ attribute: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
