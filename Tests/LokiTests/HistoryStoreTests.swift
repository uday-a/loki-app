import Foundation
import Testing
@testable import Loki

// HistoryStore is @MainActor; tests use a throwaway file so the user's real
// history in Application Support is never touched.
@MainActor
struct HistoryStoreTests {

    private func tempFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-history-tests-\(UUID().uuidString)")
            .appendingPathComponent("history.json")
    }

    /// History exists so users can recover an original after converting it;
    /// a record must survive a store reload (i.e. an app relaunch) intact.
    @Test func add_persistsAcrossReload() {
        let url = tempFileURL()
        let store = HistoryStore(fileURL: url)

        store.add(
            originalText: "i has a apple",
            convertedText: "I have an apple.",
            tone: .fixAndPolish,
            appName: "TextEdit"
        )

        let reloaded = HistoryStore(fileURL: url)
        #expect(reloaded.records.count == 1)
        #expect(reloaded.records.first?.originalText == "i has a apple")
        #expect(reloaded.records.first?.convertedText == "I have an apple.")
        #expect(reloaded.records.first?.tone == "Fix & Polish")
        #expect(reloaded.records.first?.appName == "TextEdit")
    }

    /// Newest conversions are the ones users look for first, so records are
    /// stored newest-first and empty conversions are never recorded.
    @Test func add_newestFirstAndSkipsEmpty() {
        let store = HistoryStore(fileURL: tempFileURL())

        store.add(originalText: "one", convertedText: "One.", tone: .concise, appName: nil)
        store.add(originalText: "two", convertedText: "Two.", tone: .casual, appName: nil)
        store.add(originalText: "   ", convertedText: "Ignored.", tone: .casual, appName: nil)

        #expect(store.records.count == 2)
        #expect(store.records.first?.originalText == "two")
    }

    /// History is a convenience, not an archive: it caps at maxRecords so the
    /// file cannot grow without bound.
    @Test func add_capsAtMaxRecords() {
        let store = HistoryStore(fileURL: tempFileURL())

        for i in 0..<(HistoryStore.maxRecords + 25) {
            store.add(originalText: "text \(i)", convertedText: "Text \(i).", tone: .fixAndPolish, appName: nil)
        }

        #expect(store.records.count == HistoryStore.maxRecords)
        #expect(store.records.first?.originalText == "text \(HistoryStore.maxRecords + 24)")
    }

    /// Clearing must persist too, otherwise deleted history would resurrect
    /// on the next launch.
    @Test func clear_persistsAcrossReload() {
        let url = tempFileURL()
        let store = HistoryStore(fileURL: url)
        store.add(originalText: "gone soon", convertedText: "Gone soon.", tone: .professional, appName: nil)

        store.clear()

        #expect(HistoryStore(fileURL: url).records.isEmpty)
    }

    /// Destructive history actions must offer a 1-click Undo that restores
    /// the deleted records both in memory and on disk.
    @Test func undoDelete_restoresClearedAndRemovedRecords() {
        let url = tempFileURL()
        let store = HistoryStore(fileURL: url)
        store.add(originalText: "first", convertedText: "First.", tone: .fixAndPolish, appName: "Slack")
        store.add(originalText: "second", convertedText: "Second.", tone: .casual, appName: "Notes")

        store.clear()
        #expect(store.records.isEmpty)
        #expect(store.lastDeletedMessage == "Cleared 2 conversions")

        store.undoDelete()
        #expect(store.records.count == 2)
        #expect(store.lastDeletedSnapshot == nil)
        #expect(HistoryStore(fileURL: url).records.count == 2)
    }

    /// Clicking Undo after a new conversion has been recorded must restore the
    /// deleted conversion without wiping out the new conversion.
    @Test func undoDelete_preservesNewRecordsAddedSinceDelete() {
        let url = tempFileURL()
        let store = HistoryStore(fileURL: url)
        store.add(originalText: "older", convertedText: "Older.", tone: .fixAndPolish, appName: "Slack")
        guard let older = store.records.first else {
            Issue.record("expected older record")
            return
        }
        store.remove(older)
        #expect(store.records.isEmpty)

        store.add(originalText: "newer", convertedText: "Newer.", tone: .professional, appName: "Notes")
        #expect(store.records.count == 1)

        store.undoDelete()
        #expect(store.records.count == 2)
        #expect(store.records.map(\.originalText).contains("newer"))
        #expect(store.records.map(\.originalText).contains("older"))
    }

    /// History files must be saved with owner-only `0o600` permissions,
    /// excluded from backups, and recover valid entries if one entry is malformed.
    @Test func security_ownerOnlyPermissionsAndLossyRecovery() throws {
        let url = tempFileURL()
        let store = HistoryStore(fileURL: url)
        store.add(originalText: "secret draft", convertedText: "Secret draft.", tone: .professional, appName: "Mail")

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(perms == 0o600)

        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)

        let corruptedJSON = """
        [
          {"id":"7C5E7B9E-3D4F-4D5B-9C1E-2B7A2C0F1A11","date":"2026-10-24T10:00:00Z","originalText":"kept","convertedText":"Kept.","tone":"Casual"},
          {"id":"bad-uuid","originalText":123}
        ]
        """
        let recovered = HistoryStore.decodeRecords(from: Data(corruptedJSON.utf8))
        #expect(recovered.count == 1 && recovered.first?.originalText == "kept")
    }

    /// A failed disk write must remain visible while keeping the in-memory
    /// record available; otherwise the History footer falsely promises it was saved.
    @Test func failedWrite_keepsRecordAndSurfacesPersistenceError() throws {
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-history-blocker-\(UUID().uuidString)")
        try Data("not a directory".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }

        let store = HistoryStore(fileURL: blocker.appendingPathComponent("history.json"))
        store.add(originalText: "keep this rewrite", convertedText: "Keep this rewrite.", tone: .fixAndPolish, appName: nil)

        #expect(store.records.count == 1)
        #expect(store.records.first?.convertedText == "Keep this rewrite.")
        #expect(store.persistenceError == HistoryStore.saveFailureMessage)
    }

    /// Once storage is writable again, the next save writes every in-memory
    /// record and clears the warning instead of silently losing earlier work.
    @Test func failedWrite_recoversOnNextSave() throws {
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-history-blocker-\(UUID().uuidString)")
        try Data("not a directory".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }

        let url = blocker.appendingPathComponent("history.json")
        let store = HistoryStore(fileURL: url)
        store.add(originalText: "first draft", convertedText: "First draft.", tone: .fixAndPolish, appName: nil)
        #expect(store.persistenceError != nil)

        try FileManager.default.removeItem(at: blocker)
        store.add(originalText: "second draft", convertedText: "Second draft.", tone: .concise, appName: nil)

        #expect(store.persistenceError == nil)
        #expect(HistoryStore(fileURL: url).records.map(\.originalText) == ["second draft", "first draft"])
    }

    /// A failed clear changes the visible in-memory list only; the message must
    /// say that the disk copy was not cleared and keep Undo available.
    @Test func failedClear_keepsUndoAndDoesNotClaimDeletionWasSaved() throws {
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-history-blocker-\(UUID().uuidString)")
        try Data("not a directory".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }

        let store = HistoryStore(fileURL: blocker.appendingPathComponent("history.json"))
        store.add(originalText: "keep this", convertedText: "Keep this.", tone: .fixAndPolish, appName: nil)
        store.clear()

        #expect(store.records.isEmpty)
        #expect(store.lastDeletedSnapshot?.count == 1)
        #expect(store.lastDeletedMessage == "Cleared from this view only · could not save to disk")
        #expect(store.persistenceError == HistoryStore.saveFailureMessage)
    }
}
