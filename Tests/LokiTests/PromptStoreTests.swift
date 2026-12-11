import CoreGraphics
import Foundation
import Testing
@testable import Loki

@MainActor
struct PromptStoreTests {
    private func makeTempStore() -> (PromptStore, URL, UserDefaults) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-prompts-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("prompts.json")
        let defaults = TestDefaults.make("loki.tests.prompts.\(UUID().uuidString)")
        return (PromptStore(fileURL: url, defaults: defaults), url, defaults)
    }

    @Test func undamagedPromptsSurviveACorruptNeighborAndSubsequentSave() throws {
        let (_, url, defaults) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = SavedPrompt(title: "Pinned", content: "Original", isPinned: true)
        let second = SavedPrompt(title: "Other", content: "Keep this too")
        let encoded = try JSONEncoder().encode([second, first])
        var rows = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        rows.insert(["title": 42], at: 1)
        try JSONSerialization.data(withJSONObject: rows).write(to: url)
        let reopened = PromptStore(fileURL: url, defaults: defaults)
        #expect(reopened.prompts == [first, second])
        #expect(reopened.add(title: "New", category: "General", content: "New prompt") != nil)
        let saved = PromptStore(fileURL: url, defaults: defaults)
        #expect(saved.prompts.count == 3)
        #expect(saved.prompts.contains(first) && saved.prompts.contains(second))
    }

    @Test func seedsStarterPromptsOnFirstLaunchAndPersistsOwnerOnlyPermissions() throws {
        let (store, url, _) = makeTempStore()
        #expect(store.prompts.count == SavedPrompt.starterPrompts.count)
        #expect(FileManager.default.fileExists(atPath: url.path))

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value
        #expect(perms == 0o600)
    }

    @Test func addUpdatePinDeleteAndFilterPrompts() {
        let (store, url, defaults) = makeTempStore()
        let added = store.add(
            title: "GitLab MR Review",
            category: "Review",
            content: "Check composables and utils for edge cases.",
            isPinned: true
        )
        #expect(added != nil)
        #expect(store.prompts.first?.title == "GitLab MR Review")
        #expect(store.prompts.first?.isPinned == true)

        if let id = added?.id {
            store.update(id: id, title: "Updated MR Review", category: "Coding", content: "Updated content")
            #expect(store.prompts.first(where: { $0.id == id })?.title == "Updated MR Review")
            #expect(store.prompts.first(where: { $0.id == id })?.category == "Coding")

            // Reload from disk
            let reloaded = PromptStore(fileURL: url, defaults: defaults)
            #expect(reloaded.prompts.contains(where: { $0.id == id && $0.title == "Updated MR Review" }))

            store.delete(id: id)
            #expect(!store.prompts.contains(where: { $0.id == id }))
        }
    }

    @Test func failedNewPromptSaveKeepsDraftAndDoesNotAddUnsavedPrompt() throws {
        let (store, url, _) = makeTempStore()
        let originalIDs = Set(store.prompts.map(\.id))
        let parent = url.deletingLastPathComponent()
        try FileManager.default.removeItem(at: parent)
        try Data("not a directory".utf8).write(to: parent)
        defer { try? FileManager.default.removeItem(at: parent) }

        store.openNewPromptEditor()
        store.draftTitle = "Disposable failed save"
        store.draftCategory = "Review"
        store.draftContent = "Keep this draft available for retry."
        store.draftPinned = true
        store.draftErrorMessage = "An earlier rephrase failed."

        #expect(!store.saveDraft())
        #expect(store.isEditorOpen)
        #expect(store.editingPromptID == nil)
        #expect(store.draftTitle == "Disposable failed save")
        #expect(store.draftCategory == "Review")
        #expect(store.draftContent == "Keep this draft available for retry.")
        #expect(store.draftPinned)
        #expect(Set(store.prompts.map(\.id)) == originalIDs)
        #expect(store.persistenceError != nil)
        #expect(store.persistenceWarning == nil)

        try FileManager.default.removeItem(at: parent)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        #expect(store.saveDraft())
        #expect(!store.isEditorOpen)
        #expect(store.prompts.filter { $0.title == "Disposable failed save" }.count == 1)
        let reloaded = PromptStore(fileURL: url, defaults: TestDefaults.make("loki.tests.prompts.retry.\(UUID().uuidString)"))
        #expect(reloaded.prompts.filter { $0.title == "Disposable failed save" }.count == 1)
    }

    @Test func failedEditSaveKeepsOriginalPromptAndEditingIdentity() throws {
        let (store, url, _) = makeTempStore()
        let original = try #require(store.prompts.first)
        let originalContent = original.content
        let parent = url.deletingLastPathComponent()
        try FileManager.default.removeItem(at: parent)
        try Data("not a directory".utf8).write(to: parent)
        defer { try? FileManager.default.removeItem(at: parent) }

        store.openEditEditor(for: original)
        store.draftTitle = "Changed but unsaved"
        store.draftContent = "Replacement draft that must survive."

        #expect(!store.saveDraft())
        #expect(store.isEditorOpen)
        #expect(store.editingPromptID == original.id)
        #expect(store.draftContent == "Replacement draft that must survive.")
        #expect(store.prompts.first(where: { $0.id == original.id })?.content == originalContent)
        #expect(store.persistenceError != nil)
    }

    @Test func failedPinDeleteAndRestoreDoNotMutateVisiblePrompts() throws {
        let (store, url, _) = makeTempStore()
        let original = store.prompts
        let id = try #require(original.first?.id)
        let parent = url.deletingLastPathComponent()
        try FileManager.default.removeItem(at: parent)
        try Data("not a directory".utf8).write(to: parent)
        defer { try? FileManager.default.removeItem(at: parent) }

        #expect(!store.togglePin(id: id))
        #expect(!store.delete(id: id))
        #expect(!store.restoreStarterPrompts())
        #expect(store.prompts == original)
        #expect(store.persistenceError != nil)
    }

    @Test func laterCommitMarksLibrarySeededAfterInitialSeedWriteFailure() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-prompts-seed-retry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let blocker = dir.appendingPathComponent("blocked")
        try Data("not a directory".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = TestDefaults.make("loki.tests.prompts.seed-retry.\(UUID().uuidString)")
        let store = PromptStore(fileURL: blocker.appendingPathComponent("prompts.json"), defaults: defaults)

        #expect(store.prompts.count == SavedPrompt.starterPrompts.count)
        #expect(!defaults.bool(forKey: "prompts.seededStarters"))
        try FileManager.default.removeItem(at: blocker)
        #expect(store.add(title: "Retry seed", content: "A later successful commit.") != nil)
        #expect(defaults.bool(forKey: "prompts.seededStarters"))
    }

    @Test func popupKeyActionRoutesSearchNavigationAndShortcuts() {
        #expect(PromptsPopupController.keyAction(keyCode: 53, flags: [], characters: "") == .close)
        #expect(PromptsPopupController.keyAction(keyCode: 36, flags: [], characters: "\r") == .paste)
        #expect(PromptsPopupController.keyAction(keyCode: 36, flags: .maskAlternate, characters: "\r") == .copyOnly)
        #expect(PromptsPopupController.keyAction(keyCode: 126, flags: [], characters: "") == .up)
        #expect(PromptsPopupController.keyAction(keyCode: 125, flags: [], characters: "") == .down)
        #expect(PromptsPopupController.keyAction(keyCode: 35, flags: .maskCommand, characters: "p") == .togglePin)
        #expect(PromptsPopupController.keyAction(keyCode: 18, flags: .maskCommand, characters: "1") == .quickPaste(1))
        #expect(PromptsPopupController.keyAction(keyCode: 18, flags: .maskAlternate, characters: "1") == .rewrite(1))
        #expect(PromptsPopupController.keyAction(keyCode: 0, flags: [], characters: "a") == .type("a"))

        let pinned = SavedPrompt(title: "PR Summary", category: "Coding", content: "Summarize this diff.", isPinned: true)
        #expect(PromptsPopupView.spoken(pinned) == "Pinned, PR Summary, Coding, Summarize this diff.")
        let unpinned = SavedPrompt(title: "Fix Tone", category: "Writing", content: "Rewrite clearly.", isPinned: false)
        #expect(PromptsPopupView.spoken(unpinned) == "Fix Tone, Writing, Rewrite clearly.")

        // ActionFeedbackStore single-active confirmation invariant across modules
        let feedback = ActionFeedbackStore.shared
        feedback.requestConfirm("prompt.1.delete")
        #expect(feedback.isConfirming("prompt.1.delete"))
        feedback.requestConfirm("clip.2.delete")
        #expect(!feedback.isConfirming("prompt.1.delete"))
        #expect(feedback.isConfirming("clip.2.delete"))
        feedback.cancelConfirm("clip.2.delete")
        #expect(feedback.confirmingKey == nil)
    }

    /// The popup's delayed handoff must never redirect prompt text to an app
    /// that became frontmost after the user chose the prompt.
    @Test func popupPasteFallsBackToCopyWhenOriginalTargetLosesFocus() {
        let intendedApp: pid_t = 1101
        let newlyFocusedApp: pid_t = 2202

        #expect(PromptsPopupController.pasteTargetPID(
            copyOnly: false,
            targetPID: intendedApp,
            frontmostPID: intendedApp
        ) == intendedApp)
        #expect(PromptsPopupController.pasteTargetPID(
            copyOnly: false,
            targetPID: intendedApp,
            frontmostPID: newlyFocusedApp
        ) == nil)
        #expect(PromptsPopupController.pasteTargetPID(
            copyOnly: true,
            targetPID: intendedApp,
            frontmostPID: intendedApp
        ) == nil)
        #expect(PromptsPopupController.pasteTargetPID(
            copyOnly: false,
            targetPID: nil,
            frontmostPID: intendedApp
        ) == nil)
    }

    /// ISSUE-025: prompts search matches like clipboard search (any word
    /// order, accents ignored), so people find a prompt the way they remember it.
    @Test func filter_matchesWordsInAnyOrderIgnoringAccents() {
        let items = [
            SavedPrompt(title: "Unit test writer", category: "Coding", content: "Write tests."),
            SavedPrompt(title: "Résumé polish", category: "Writing", content: "Tighten it."),
        ]
        #expect(PromptStore.filter(items, query: "tests unit").map(\.title) == ["Unit test writer"])
        #expect(PromptStore.filter(items, query: "resume").map(\.title) == ["Résumé polish"])
        #expect(PromptStore.filter(items, query: "unit polish").isEmpty)
    }
}
