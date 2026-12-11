@preconcurrency import ApplicationServices
import AppKit
import Foundation
import SwiftUI
import Observation

/// A saved, reusable prompt or skill template stored on-device.
/// Unlike Clipboard History (which rolls over automatically as you copy),
/// saved prompts remain fixed until you edit, rephrase, or delete them.
public struct SavedPrompt: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var category: String
    public var content: String
    public var isPinned: Bool
    public var updatedAt: Date
    public var usageCount: Int
    /// Short code that expands to `content` when typed before ⌥Tab ("irl"); "" for none.
    public var keyword: String

    public init(
        id: UUID = UUID(),
        title: String,
        category: String = "General",
        content: String,
        isPinned: Bool = false,
        updatedAt: Date = Date(),
        usageCount: Int = 0,
        keyword: String = ""
    ) {
        self.keyword = keyword
        self.id = id
        self.title = title
        self.category = category
        self.content = content
        self.isPinned = isPinned
        self.updatedAt = updatedAt
        self.usageCount = usageCount
    }

    private enum CodingKeys: String, CodingKey { case id, title, category, content, isPinned, updatedAt, usageCount, keyword }

    // Snippets saved before short codes existed have no "keyword": decode them, don't drop them.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        category = try c.decode(String.self, forKey: .category)
        content = try c.decode(String.self, forKey: .content)
        isPinned = try c.decode(Bool.self, forKey: .isPinned)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        usageCount = try c.decode(Int.self, forKey: .usageCount)
        keyword = try c.decodeIfPresent(String.self, forKey: .keyword) ?? ""
    }

    /// Short codes are one word, compared case-insensitively.
    public static func cleanKeyword(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().filter { !$0.isWhitespace }
    }

    public static let categories: [String] = ["Coding", "Writing", "Review", "Analysis", "General"]

    public static func icon(for category: String) -> String {
        switch category.lowercased() {
        case "coding", "code": return "chevron.left.forwardslash.chevron.right"
        case "writing", "draft": return "pencil.line"
        case "review": return "eye.fill"
        case "analysis": return "chart.xyaxis.line"
        case "pinned": return "pin.fill"
        case "all": return "square.grid.2x2"
        default: return "text.bubble.fill"
        }
    }

    /// Curated starter prompts seeded on first launch.
    public static let starterPrompts: [SavedPrompt] = [
        SavedPrompt(
            title: "Code Review · Bugs & Edge Cases",
            category: "Review",
            content: "Review this change for correctness, race conditions, security flaws, and unhandled edge cases. Skip style nitpicks and report only actionable issues with file, line, problem, and fix.",
            isPinned: true
        ),
        SavedPrompt(
            title: "Draft MR / PR Description",
            category: "Coding",
            content: "Write a concise pull request description covering: (1) What changed and why, (2) Key implementation decisions, and (3) How it was verified.",
            isPinned: true
        ),
        SavedPrompt(
            title: "Root-Cause Debugging Plan",
            category: "Coding",
            content: "Trace the root cause of this bug before proposing any fix: list the observed symptom, the exact code path involved, the broken invariant, and the minimal surgical fix.",
            isPinned: false
        ),
        SavedPrompt(
            title: "Executive Summary · Bullet Points",
            category: "Analysis",
            content: "Summarize the following into 3 to 5 high-signal bullet points highlighting decisions, blockers, owners, and next steps.",
            isPinned: false
        ),
        SavedPrompt(
            title: "Explain Complex Code Simply",
            category: "Coding",
            content: "Explain how this code works step by step, focusing on data flow, state transitions, and why it is structured this way.",
            isPinned: false
        ),
        SavedPrompt(
            title: "Polite Follow-Up Message",
            category: "Writing",
            content: "Write a brief, friendly follow-up message checking on the status of this request and asking if anything is needed from my side to unblock it.",
            isPinned: false
        )
    ]
}

/// Manages the user's saved prompts library (`Application Support/Loki/prompts.json`)
/// with `0o600` owner-only permissions, backup exclusion, lossy recovery, search,
/// and on-device LLM rephrasing.
@Observable
@MainActor
public final class PromptStore {
    public static let shared = PromptStore()

    private static let enabledKey = "prompts.enabled"
    private static let seededKey = "prompts.seededStarters"

    private let defaults: UserDefaults
    private var needsLibraryReload = false
    public let fileURL: URL

    public var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            HotkeyManager.shared.reload()
        }
    }

    public private(set) var prompts: [SavedPrompt] = []
    public private(set) var persistenceError: String?
    public private(set) var persistenceWarning: String?
    public var persistenceMessage: String? { persistenceError ?? persistenceWarning }

    // MARK: - View & Editor State (stored on @Observable model; no @State in views)

    public var searchQuery: String = ""
    public var selectedCategory: String = "All"

    public var isEditorOpen: Bool = false
    public var editingPromptID: UUID? = nil
    public var draftTitle: String = ""
    public var draftCategory: String = "Coding"
    public var draftContent: String = ""
    public var draftPinned: Bool = false
    public var draftKeyword: String = ""

    public var isRephrasingDraft: Bool = false
    public var draftRephraseTone: TonePreset = .fixAndPolish
    public var draftErrorMessage: String? = nil

    public var rephrasingPromptID: UUID? = nil
    public var copiedPromptID: UUID? = nil

    private struct LossyEntry<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            self.value = try? container.decode(T.self)
        }
    }

    public init(fileURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true

        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            let dir = base.appendingPathComponent("Loki", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            self.fileURL = dir.appendingPathComponent("prompts.json")
        }

        load()
    }

    // MARK: - Filtered View Queries

    public static let filterCategories: [String] = ["All", "Pinned"] + SavedPrompt.categories

    public var filteredPrompts: [SavedPrompt] {
        Self.filter(prompts, query: searchQuery, category: selectedCategory)
    }

    public nonisolated static func filter(
        _ items: [SavedPrompt],
        query: String,
        category: String = "All"
    ) -> [SavedPrompt] {
        // Same rule as clipboard search: every word, any order, accents ignored.
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return items
            .filter { item in
                if category == "Pinned" && !item.isPinned { return false }
                if category != "All" && category != "Pinned" && item.category != category {
                    return false
                }
                let haystack = [item.title, item.content, item.category].joined(separator: "\n")
                return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
            .sorted { a, b in
                if a.isPinned != b.isPinned { return a.isPinned && !b.isPinned }
                return a.updatedAt > b.updatedAt
            }
    }

    // MARK: - CRUD Operations

    @discardableResult
    public func add(
        title: String,
        category: String = "General",
        content: String,
        isPinned: Bool = false,
        keyword: String = ""
    ) -> SavedPrompt? {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanContent.isEmpty, prepareToEdit() else { return nil }
        let resolvedTitle = cleanTitle.isEmpty ? Self.inferredTitle(from: cleanContent) : cleanTitle
        let prompt = SavedPrompt(
            title: resolvedTitle,
            category: category.isEmpty ? "General" : category,
            content: cleanContent,
            isPinned: isPinned,
            updatedAt: Date(),
            keyword: SavedPrompt.cleanKeyword(keyword)
        )
        var candidate = prompts
        candidate.append(prompt)
        return commit(candidate) ? prompt : nil
    }

    @discardableResult
    public func update(
        id: UUID,
        title: String,
        category: String,
        content: String,
        isPinned: Bool? = nil,
        keyword: String? = nil
    ) -> Bool {
        guard prepareToEdit() else { return false }
        guard let idx = prompts.firstIndex(where: { $0.id == id }) else {
            draftErrorMessage = "This snippet is no longer available. Your draft is still open."
            return false
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanContent.isEmpty else { return false }
        var candidate = prompts
        candidate[idx].title = cleanTitle.isEmpty ? Self.inferredTitle(from: cleanContent) : cleanTitle
        candidate[idx].category = category.isEmpty ? "General" : category
        candidate[idx].content = cleanContent
        if let isPinned {
            candidate[idx].isPinned = isPinned
        }
        if let keyword {
            candidate[idx].keyword = SavedPrompt.cleanKeyword(keyword)
        }
        candidate[idx].updatedAt = Date()
        return commit(candidate)
    }

    @discardableResult
    public func delete(id: UUID) -> Bool {
        guard prepareToEdit() else { return false }
        guard prompts.contains(where: { $0.id == id }) else {
            persistenceError = Self.missingPromptMessage
            return false
        }
        let candidate = prompts.filter { $0.id != id }
        guard commit(candidate) else { return false }
        if editingPromptID == id {
            cancelEditor()
        }
        return true
    }

    @discardableResult
    public func togglePin(id: UUID) -> Bool {
        guard prepareToEdit() else { return false }
        guard let idx = prompts.firstIndex(where: { $0.id == id }) else {
            persistenceError = Self.missingPromptMessage
            return false
        }
        var candidate = prompts
        candidate[idx].isPinned.toggle()
        return commit(candidate)
    }

    @discardableResult
    public func restoreStarterPrompts() -> Bool {
        guard prepareToEdit() else { return false }
        let existingTitles = Set(prompts.map { $0.title.lowercased() })
        var candidate = prompts
        for starter in SavedPrompt.starterPrompts where !existingTitles.contains(starter.title.lowercased()) {
            candidate.append(starter)
        }
        return commit(candidate)
    }

    public nonisolated static func inferredTitle(from content: String) -> String {
        let firstLine = content
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Saved Snippet"
        if firstLine.count <= 42 { return firstLine }
        return String(firstLine.prefix(40)) + "…"
    }

    // MARK: - Editor Lifecycle

    public func openNewPromptEditor() {
        editingPromptID = nil
        draftTitle = ""
        draftCategory = (selectedCategory != "All" && selectedCategory != "Pinned") ? selectedCategory : "Coding"
        draftContent = ""
        draftPinned = false
        draftKeyword = ""
        draftErrorMessage = nil
        isEditorOpen = true
    }

    public func openEditEditor(for prompt: SavedPrompt) {
        editingPromptID = prompt.id
        draftTitle = prompt.title
        draftCategory = prompt.category
        draftContent = prompt.content
        draftPinned = prompt.isPinned
        draftKeyword = prompt.keyword
        draftErrorMessage = nil
        isEditorOpen = true
    }

    public func cancelEditor() {
        isEditorOpen = false
        editingPromptID = nil
        draftTitle = ""
        draftContent = ""
        draftErrorMessage = nil
        isRephrasingDraft = false
    }

    @discardableResult
    public func saveDraft() -> Bool {
        draftErrorMessage = nil
        let cleanContent = draftContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanContent.isEmpty else { return false }
        let keyword = SavedPrompt.cleanKeyword(draftKeyword)
        if !keyword.isEmpty, let other = prompts.first(where: { $0.keyword == keyword && $0.id != editingPromptID }) {
            draftErrorMessage = "“\(keyword)” already expands “\(other.title)”. Pick another short code."
            return false
        }
        let saved: Bool
        if let id = editingPromptID {
            saved = update(id: id, title: draftTitle, category: draftCategory, content: cleanContent, isPinned: draftPinned, keyword: keyword)
        } else {
            saved = add(title: draftTitle, category: draftCategory, content: cleanContent, isPinned: draftPinned, keyword: keyword) != nil
        }
        guard saved else {
            if draftErrorMessage == nil {
                draftErrorMessage = persistenceError ?? Self.saveFailureMessage
            }
            return false
        }
        draftErrorMessage = nil
        cancelEditor()
        return true
    }

    // MARK: - On-Device AI Rephrasing

    /// Rephrases the current draft content in the editor using the local model.
    public func rephraseDraft(tone: TonePreset) {
        let source = draftContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source.count >= 3, !isRephrasingDraft else { return }
        draftRephraseTone = tone
        isRephrasingDraft = true
        draftErrorMessage = nil

        Task { @MainActor in
            defer { self.isRephrasingDraft = false }
            do {
                let raw = try await MLXClient.shared.rephrase(
                    text: source,
                    tone: tone,
                    language: LanguagePreferences.shared.writingCode
                )
                let cleaned = SuggestionsViewModel.sanitizedGeneratedText(raw)
                if !cleaned.isEmpty {
                    self.draftContent = cleaned
                }
            } catch {
                self.draftErrorMessage = error.localizedDescription
            }
        }
    }

    /// Rephrases an existing saved prompt in place using the local model.
    public func rephraseSavedPrompt(id: UUID, tone: TonePreset = .fixAndPolish) {
        guard let idx = prompts.firstIndex(where: { $0.id == id }), rephrasingPromptID == nil else { return }
        let source = prompts[idx].content
        rephrasingPromptID = id

        Task { @MainActor in
            defer { self.rephrasingPromptID = nil }
            do {
                let raw = try await MLXClient.shared.rephrase(
                    text: source,
                    tone: tone,
                    language: LanguagePreferences.shared.writingCode
                )
                let cleaned = SuggestionsViewModel.sanitizedGeneratedText(raw)
                if !cleaned.isEmpty, let currentIdx = self.prompts.firstIndex(where: { $0.id == id }) {
                    var candidate = self.prompts
                    candidate[currentIdx].content = cleaned
                    candidate[currentIdx].updatedAt = Date()
                    if !self.commit(candidate) { NSSound.beep() }
                }
            } catch {
                NSSound.beep()
            }
        }
    }

    // MARK: - Copy & Paste Actions

    public func copyToClipboard(_ prompt: SavedPrompt, textOverride: String? = nil) {
        let text = textOverride ?? prompt.content
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedPromptID = prompt.id
        recordUsage(id: prompt.id)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            if self?.copiedPromptID == prompt.id {
                self?.copiedPromptID = nil
            }
        }
    }

    /// The snippet whose short code is `keyword`, if any.
    public func snippet(forKeyword keyword: String) -> SavedPrompt? {
        let key = SavedPrompt.cleanKeyword(keyword)
        return key.isEmpty ? nil : prompts.first { $0.keyword == key }
    }

    /// Range of the short code just before `caret` (UTF-16): the run of
    /// non-space characters that ends at the caret, or nil when there is none.
    public nonisolated static func keywordRange(before caret: Int, in text: String) -> NSRange? {
        let ns = text as NSString
        guard caret > 0, caret <= ns.length else { return nil }
        var start = caret
        while start > 0, let scalar = UnicodeScalar(ns.character(at: start - 1)),
              !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            start -= 1
        }
        return start < caret ? NSRange(location: start, length: caret - start) : nil
    }

    /// ⌥Tab: replace the short code before the caret with its snippet.
    public func expandAtCaret() {
        let ax = AccessibilityService.shared
        guard isEnabled, let app = ax.resolveTargetApp(), let element = ax.focusedEditableElement(in: app),
              let text = ax.stringValue(of: element) else { return }
        guard let caret = ax.caretLocation(of: element, in: text),
              let codeRange = Self.keywordRange(before: caret, in: text) else { return }
        let code = (text as NSString).substring(with: codeRange)
        guard let snippet = snippet(forKeyword: code) else {
            FeedbackPill.shared.show("No snippet for “\(code)”", symbol: "text.badge.xmark", tint: UI.promptsAccent)
            return
        }
        guard ax.selectRangeInElement(CFRange(location: codeRange.location, length: codeRange.length),
                                      in: element, fullText: text) else { return }
        // Paste only over the short code: an app that has not applied the
        // selection yet would get the snippet next to it instead.
        pasteAtCaret(snippet, targetPID: app.processIdentifier) {
            var selected: AnyObject?
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
                  let shown = selected as? String else { return true }   // unreadable selection: as before
            return shown == code
        }
    }

    /// Counts a use only when the paste was sent; otherwise the snippet is copied and says so.
    public func pasteAtCaret(_ prompt: SavedPrompt, textOverride: String? = nil, targetPID: pid_t? = nil,
                             isStillAllowed: @escaping @MainActor () -> Bool = { true }) {
        let text = textOverride ?? prompt.content
        AccessibilityService.shared.pasteViaClipboard(text: text, targetPID: targetPID,
                                                      isStillAllowed: isStillAllowed) { [weak self] outcome in
            guard let self else { return }
            if outcome == .posted { return self.recordUsage(id: prompt.id) }
            self.copyToClipboard(prompt, textOverride: textOverride)
            // When macOS refuses the key itself, that message is already up.
            if CGPreflightPostEventAccess() {
                FeedbackPill.shared.show("Copied snippet · press ⌘V to paste", symbol: "doc.on.doc.fill", tint: UI.promptsAccent)
            }
        }
    }

    private func recordUsage(id: UUID) {
        guard let idx = prompts.firstIndex(where: { $0.id == id }) else { return }
        var candidate = prompts
        candidate[idx].usageCount += 1
        _ = commit(candidate)
    }

    // MARK: - Persistence (0o600 + backup exclusion + lossy decode)

    private func sortedPrompts(_ items: [SavedPrompt]) -> [SavedPrompt] {
        items.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned && !b.isPinned }
            return a.updatedAt > b.updatedAt
        }
    }

    private func prepareToEdit() -> Bool {
        if needsLibraryReload { load() }
        return !needsLibraryReload
    }

    private func load() {
        do {
            let data = try Data(contentsOf: fileURL)
            let rows = try JSONDecoder().decode([LossyEntry<SavedPrompt>].self, from: data)
            let recovered = rows.compactMap(\.value)
            guard rows.isEmpty || !recovered.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            prompts = sortedPrompts(recovered)
            needsLibraryReload = false
            persistenceError = nil
            return
        } catch {
            let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
            // ENOTDIR also proves there is no library here (a parent could not be created).
            let missingParent = cause?.domain == NSPOSIXErrorDomain && cause?.code == Int(ENOTDIR)
            if (error as? CocoaError)?.code != .fileReadNoSuchFile && !missingParent {
                needsLibraryReload = true
                persistenceError = "Loki couldn’t read your snippets. Check access to the library or restore a readable copy, then try again."
                return
            }
        }
        needsLibraryReload = false
        persistenceError = nil
        if !defaults.bool(forKey: Self.seededKey) {
            if !commit(SavedPrompt.starterPrompts) {
                prompts = sortedPrompts(SavedPrompt.starterPrompts)
            }
        }
    }

    @discardableResult
    private func commit(_ items: [SavedPrompt]) -> Bool {
        let candidate = sortedPrompts(items)
        do {
            let data = try JSONEncoder().encode(candidate)
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            persistenceError = Self.saveFailureMessage
            persistenceWarning = nil
            return false
        }

        // The prompt content is committed once the atomic write succeeds.
        prompts = candidate
        defaults.set(true, forKey: Self.seededKey)
        persistenceError = nil
        var protectionFailed = false
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            protectionFailed = true
        }
        do {
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            var url = fileURL
            try url.setResourceValues(resourceValues)
        } catch {
            protectionFailed = true
        }
        persistenceWarning = protectionFailed ? Self.protectionFailureMessage : nil
        return true
    }

    static let saveFailureMessage = "Snippet changes could not be saved. Check that Loki can write to Application Support and that your disk has space."
    static let protectionFailureMessage = "Snippets were saved, but their privacy protections could not be applied. Check Loki's access in Application Support."
    static let missingPromptMessage = "This snippet is no longer available. Refresh the library and try again."
}
