import Darwin
import Foundation
import Testing
@testable import Loki

@MainActor
struct PromptRecoveryTests {
    private struct Library {
        let directory: URL
        var file: URL { directory.appendingPathComponent("prompts.json") }
        let domain: String
        let defaults: UserDefaults

        init() throws {
            let name = "loki.tests.prompt-recovery.\(UUID().uuidString)"
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
            domain = TestDefaults.domain(name)
            defaults = TestDefaults.make(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test(.enabled(if: geteuid() != 0), arguments: [false, true])
    func readDeniedAtLaunchPreservesTheLibraryAndRetryMergesTheDraft(previouslySeeded: Bool) throws {
        let library = try Library()
        defer { library.cleanUp() }
        let saved = SavedPrompt(title: "Release notes", content: "Describe the changes.", isPinned: true, usageCount: 8)
        let original = try JSONEncoder().encode([saved])
        try original.write(to: library.file)
        library.defaults.set(previouslySeeded, forKey: "prompts.seededStarters")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: library.file.path)
        try #require(access(library.file.path, R_OK) == -1 && errno == EACCES)

        let store = PromptStore(fileURL: library.file, defaults: library.defaults)
        #expect(store.persistenceMessage != nil)
        store.openNewPromptEditor()
        store.draftTitle = "Review"
        store.draftContent = "Check the release notes."
        #expect(!store.saveDraft())
        #expect(store.isEditorOpen && store.draftContent == "Check the release notes.")

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: library.file.path)
        #expect(try Data(contentsOf: library.file) == original)
        #expect(store.saveDraft())
        #expect(!store.isEditorOpen && store.persistenceError == nil)
        let reopened = PromptStore(fileURL: library.file, defaults: library.defaults)
        #expect(reopened.prompts.count == 2)
        #expect(reopened.prompts.contains(saved))
        #expect(reopened.prompts.filter { $0.title == "Review" && $0.content == "Check the release notes." }.count == 1)
    }

    @Test(arguments: ["", #"[{"title":"truncated""#, #"{"items":[]}"#, #"[{"title":42}, null]"#])
    func aLibraryWithNoRecoverableRecordsSurvivesRestoreAndSaveUntilRepaired(damaged: String) throws {
        let library = try Library()
        defer { library.cleanUp() }
        let damagedBytes = Data(damaged.utf8)
        try damagedBytes.write(to: library.file)

        let store = PromptStore(fileURL: library.file, defaults: library.defaults)
        #expect(store.persistenceMessage != nil)
        #expect(!store.restoreStarterPrompts())
        #expect(try Data(contentsOf: library.file) == damagedBytes)
        store.openNewPromptEditor()
        store.draftTitle = "Meeting notes"
        store.draftContent = "List the decisions."
        #expect(!store.saveDraft())
        #expect(store.isEditorOpen && store.draftContent == "List the decisions.")
        #expect(try Data(contentsOf: library.file) == damagedBytes)

        let restored = SavedPrompt(title: "Recovered", content: "Keep the original.", isPinned: true)
        try JSONEncoder().encode([restored]).write(to: library.file)
        #expect(store.saveDraft())
        let reopened = PromptStore(fileURL: library.file, defaults: library.defaults)
        #expect(reopened.prompts.count == 2)
        #expect(reopened.prompts.contains(restored))
        #expect(reopened.prompts.filter { $0.title == "Meeting notes" && $0.content == "List the decisions." }.count == 1)
    }

    @Test func anIntentionallyEmptyLibraryCanAcceptItsFirstPromptWithoutReseeding() throws {
        let library = try Library()
        defer { library.cleanUp() }
        try Data("[]".utf8).write(to: library.file)
        let store = PromptStore(fileURL: library.file, defaults: library.defaults)
        #expect(store.persistenceMessage == nil && store.prompts.isEmpty)
        let saved = try #require(store.add(title: "First", content: "Only this entry"))
        #expect(PromptStore(fileURL: library.file, defaults: library.defaults).prompts == [saved])
    }
}
