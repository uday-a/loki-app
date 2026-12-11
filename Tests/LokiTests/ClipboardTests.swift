import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import Loki

/// Clipboard history keeps what you copy and gives it back exactly, so these
/// pin the rules that decide what's saved, in what order, and what the
/// popup's keys do (the app below keeps focus, so a wrong key rule would
/// type into it or paste the wrong thing).
struct ClipboardTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: History

    @Test func history_newestFirstAndRecopyMovesToTop() {
        var history = ClipboardHistory()
        history.record("first", at: t0, sourceBundleID: nil, sourceAppName: nil, limit: 10)
        history.record("second", at: t0 + 1, sourceBundleID: nil, sourceAppName: nil, limit: 10)
        history.record("first", at: t0 + 2, sourceBundleID: "com.apple.Safari", sourceAppName: "Safari", limit: 10)
        #expect(history.items.map(\.text) == ["first", "second"])      // no duplicate, back on top
        #expect(history.items[0].copyCount == 2)
        #expect(history.items[0].lastCopiedAt == t0 + 2)
        #expect(history.items[0].firstCopiedAt == t0)
        #expect(history.items[0].sourceAppName == "Safari")
    }

    /// Pasting from history isn't a new copy: it goes back on top, keeps its
    /// source app and its count.
    @Test func history_touchMovesToTopWithoutRecrediting() {
        var history = ClipboardHistory()
        history.record("old", at: t0, sourceBundleID: "com.apple.Safari", sourceAppName: "Safari", limit: 10)
        history.record("new", at: t0 + 1, sourceBundleID: nil, sourceAppName: nil, limit: 10)
        let old = history.items[1]
        history.touch(old.id, at: t0 + 5)
        #expect(history.items.map(\.text) == ["old", "new"])
        #expect(history.items[0].copyCount == 1 && history.items[0].sourceAppName == "Safari")
        #expect(history.items[0].lastCopiedAt == t0 + 5)
    }

    @Test func history_dropsTheOldestPastTheLimit() {
        var history = ClipboardHistory()
        for i in 0..<5 { history.record("item \(i)", at: t0 + Double(i), sourceBundleID: nil, sourceAppName: nil, limit: 3) }
        #expect(history.items.map(\.text) == ["item 4", "item 3", "item 2"])
        history.trim(to: 1)
        #expect(history.items.map(\.text) == ["item 4"])
    }

    /// Blank copies aren't worth a row; huge ones would paste truncated or
    /// bloat the file, so neither is saved.
    @Test func history_skipsBlankAndHugeCopies() {
        var history = ClipboardHistory()
        let blank = history.record("   \n\t", at: t0, sourceBundleID: nil, sourceAppName: nil, limit: 10)
        let huge = history.record(String(repeating: "x", count: ClipboardHistory.maxCharacters + 1), at: t0,
                                  sourceBundleID: nil, sourceAppName: nil, limit: 10)
        #expect(!blank && !huge)
        #expect(history.items.isEmpty)
    }

    /// Search: every word must appear, in any order, ignoring case and
    /// accents; results stay newest first.
    @Test func search_matchesAllWordsInAnyOrder() {
        let items = ["Deploy the ETA build", "eta café notes", "unrelated"].enumerated().map {
            ClipboardItem(text: $0.element, copiedAt: t0 + Double($0.offset))
        }
        #expect(ClipboardHistory.filter(items, query: "").count == 3)
        #expect(ClipboardHistory.filter(items, query: "eta").map(\.text) == ["Deploy the ETA build", "eta café notes"])
        #expect(ClipboardHistory.filter(items, query: "build deploy").map(\.text) == ["Deploy the ETA build"])
        #expect(ClipboardHistory.filter(items, query: "CAFE").map(\.text) == ["eta café notes"])
        #expect(ClipboardHistory.filter(items, query: "eta missing").isEmpty)
    }

    /// A copy can arrive from another device while the popup is open. Keep
    /// the highlighted history item selected so Return cannot paste a
    /// different copy merely because the list gained a row above it.
    @MainActor
    @Test func popupSelection_tracksItemAcrossHistoryChangesAndSearch() {
        var items = [
            ClipboardItem(text: "first", copiedAt: t0),
            ClipboardItem(text: "middle match", copiedAt: t0 + 1),
            ClipboardItem(text: "last match", copiedAt: t0 + 2),
        ]
        let model = ClipboardPopupModel()
        model.source = { items }
        model.select(1, in: model.results)
        let middleID = items[1].id

        items.insert(ClipboardItem(text: "new copy", copiedAt: t0 + 3), at: 0)

        var results = model.results
        var selection = model.selection(in: results)
        #expect(selection == 2)
        #expect(selection.map { results[$0].id } == Optional(middleID),
                "Return must still resolve to the item the user highlighted")

        model.move(1)
        results = model.results
        selection = model.selection(in: results)
        #expect(selection.map { results[$0].text } == Optional("last match"),
                "Arrow navigation must continue from the stable selected item")

        model.query = "match"
        results = model.results
        selection = model.selection(in: results)
        #expect(selection == 0, "A new query intentionally selects its first matching result")
        #expect(selection.map { results[$0].id } == Optional(middleID))

        items.insert(ClipboardItem(text: "new match", copiedAt: t0 + 4), at: 0)
        results = model.results
        selection = model.selection(in: results)
        #expect(selection == 1)
        #expect(selection.map { results[$0].id } == Optional(middleID),
                "The first filtered result stays selected when a newer match arrives")

        // If trimming/eviction removes the selected copy, Return must not
        // silently paste another matching item that moved into its old slot.
        items.removeAll { $0.id == middleID }
        results = model.results
        #expect(model.selection(in: results) == nil)
    }

    // MARK: Capture

    /// Passwords and one-off writes (Loki's own paste-and-restore included)
    /// must never land in history.
    @Test func capture_skipsSecretsTransientCopiesAndPasswordManagers() {
        #expect(ClipboardCapture.shouldCapture(types: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Safari"))
        #expect(!ClipboardCapture.shouldCapture(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], sourceBundleID: nil))
        #expect(!ClipboardCapture.shouldCapture(types: ["public.utf8-plain-text", "org.nspasteboard.TransientType"], sourceBundleID: nil))
        #expect(!ClipboardCapture.shouldCapture(types: ["org.nspasteboard.AutoGeneratedType"], sourceBundleID: nil))
        #expect(!ClipboardCapture.shouldCapture(types: ["public.utf8-plain-text"], sourceBundleID: "com.1password.1password"))
        #expect(!ClipboardCapture.shouldCapture(types: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Passwords"))
        for vendor in ["PasswordPboardType", "net.antelle.keeweb", "de.petermaurer.TransientPasteboardType"] {
            #expect(!ClipboardCapture.shouldCapture(types: ["public.utf8-plain-text", vendor], sourceBundleID: nil))
        }
    }

    // MARK: Popup keys

    @Test func popupKeys_navigatePasteAndClose() {
        let none = CGEventFlags()
        #expect(ClipboardPopupController.keyAction(keyCode: 53, flags: none, characters: "\u{1B}") == .close)
        #expect(ClipboardPopupController.keyAction(keyCode: 36, flags: none, characters: "\r") == .paste)
        #expect(ClipboardPopupController.keyAction(keyCode: 76, flags: none, characters: "\u{3}") == .paste)
        #expect(ClipboardPopupController.keyAction(keyCode: 126, flags: none, characters: "") == .up)
        #expect(ClipboardPopupController.keyAction(keyCode: 125, flags: none, characters: "") == .down)
        #expect(ClipboardPopupController.keyAction(keyCode: 51, flags: none, characters: "\u{7F}") == .deleteBackward)
        #expect(ClipboardPopupController.keyAction(keyCode: 51, flags: .maskAlternate, characters: "") == .deleteItem)
    }

    /// ⌘1–9 paste that row; typing searches; any other ⌘/⌃ shortcut closes
    /// the popup and still reaches the app (⌘Tab must keep working).
    @Test func popupKeys_quickPasteTypingAndPassThrough() {
        #expect(ClipboardPopupController.keyAction(keyCode: 18, flags: .maskCommand, characters: "1") == .quickPaste(1))
        #expect(ClipboardPopupController.keyAction(keyCode: 25, flags: .maskCommand, characters: "9") == .quickPaste(9))
        #expect(ClipboardPopupController.keyAction(keyCode: 0, flags: CGEventFlags(), characters: "a") == .type("a"))
        #expect(ClipboardPopupController.keyAction(keyCode: 0, flags: .maskShift, characters: "A") == .type("A"))
        #expect(ClipboardPopupController.keyAction(keyCode: 48, flags: .maskCommand, characters: "\t") == .passThrough)
        #expect(ClipboardPopupController.keyAction(keyCode: 0, flags: .maskControl, characters: "\u{1}") == .passThrough)
        #expect(ClipboardPopupController.keyAction(keyCode: 45, flags: .maskControl, characters: "\u{E}") == .down)   // ⌃N
        #expect(ClipboardPopupController.keyAction(keyCode: 35, flags: .maskControl, characters: "\u{10}") == .up)    // ⌃P
        #expect(ClipboardPopupController.keyAction(keyCode: 48, flags: CGEventFlags(), characters: "\t") == .ignore)
    }

    /// Its own shortcut must be recognised by the key tap, or pressing it
    /// again would close the popup and immediately reopen it.
    @Test func popupKeys_recogniseOwnShortcutExactly() {
        let combo = ShortcutAction.clipboard.defaultCombo                     // ⌥V
        #expect(ClipboardPopupController.matches(combo, keyCode: 9, flags: .maskAlternate))
        #expect(!ClipboardPopupController.matches(combo, keyCode: 9, flags: .maskCommand))     // plain ⌘V
        #expect(!ClipboardPopupController.matches(combo, keyCode: 9, flags: [.maskCommand, .maskAlternate]))
        #expect(!ClipboardPopupController.matches(combo, keyCode: 8, flags: .maskAlternate))
    }

    @Test func shortcut_defaultDoesNotClashWithOtherDefaults() {
        let others = ShortcutAction.allCases.filter { $0 != .clipboard }.map(\.defaultCombo)
        #expect(!others.contains(ShortcutAction.clipboard.defaultCombo))
    }

    // MARK: Popup text

    @Test func popupText_oneLineAgeAndMeta() {
        #expect(ClipboardPopupView.oneLine("  line one\n\n  line two\t end ") == "line one line two end")
        #expect(ClipboardPopupView.age(t0, now: t0 + 30) == "now")
        #expect(ClipboardPopupView.age(t0, now: t0 + 5 * 60) == "5m")
        #expect(ClipboardPopupView.age(t0, now: t0 + 3 * 3600) == "3h")
        #expect(ClipboardPopupView.age(t0, now: t0 + 2 * 86_400) == "2d")
        var item = ClipboardItem(text: "x", copiedAt: t0, sourceAppName: "Safari")
        item.copyCount = 2
        #expect(ClipboardPopupView.meta(item, now: t0 + 3 * 3600) == "Safari · 3h · copied 2×")
    }

    // MARK: Pins, age, old files

    /// Pins are what you want to keep: limits (count and age) never drop
    /// them, and they're listed first.
    @Test func pins_areExemptFromLimitsAndListedFirst() {
        var history = ClipboardHistory()
        history.record("keep me", at: t0, sourceBundleID: nil, sourceAppName: nil, limit: 10)
        history.togglePin(history.items[0].id)
        for i in 0..<5 { history.record("item \(i)", at: t0 + 100 + Double(i), sourceBundleID: nil, sourceAppName: nil, limit: 2) }
        #expect(history.items.map(\.text).contains("keep me"))                       // count limit skipped it
        #expect(history.items.filter { !$0.isPinned }.count == 2)
        history.trim(olderThan: t0 + 1_000)
        #expect(history.items.map(\.text) == ["keep me"])                            // age limit skipped it too
        let ordered = ClipboardHistory.ordered([ClipboardItem(text: "new", copiedAt: t0 + 5),
                                                ClipboardItem(text: "pin", copiedAt: t0, isPinned: true)])
        #expect(ordered.map(\.text) == ["pin", "new"])
    }

    /// A history file written before pins existed must still load; a missing
    /// field must never throw away the whole history.
    @Test func items_decodeFilesWithoutNewerFields() throws {
        let json = #"[{"id":"7C5E7B9E-3D4F-4D5B-9C1E-2B7A2C0F1A11","text":"hello","firstCopiedAt":"2027-01-15T08:00:00Z","lastCopiedAt":"2027-01-15T08:00:00Z","copyCount":2}]"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = try decoder.decode([ClipboardItem].self, from: Data(json.utf8))
        #expect(items.count == 1 && items[0].text == "hello" && !items[0].isPinned && items[0].copyCount == 2)
    }

    @Test func capture_respectsIgnoredAppsAndOtherDevices() {
        let text = ["public.utf8-plain-text"]
        #expect(!ClipboardCapture.shouldCapture(types: text, sourceBundleID: "com.tinyspeck.slackmacgap",
                                                ignoredApps: ["com.tinyspeck.slackmacgap"]))
        let remote = text + [ClipboardCapture.remoteType]
        #expect(ClipboardCapture.shouldCapture(types: remote, sourceBundleID: nil, saveRemote: true))
        #expect(!ClipboardCapture.shouldCapture(types: remote, sourceBundleID: nil, saveRemote: false))
    }

    /// ⌥1–4 rewrite in a tone; ⌥ with other digits still types (⌥5 = ∞).
    @Test func popupKeys_toneRewrite() {
        #expect(ClipboardPopupController.keyAction(keyCode: 18, flags: .maskAlternate, characters: "¡") == .rewrite(1))
        #expect(ClipboardPopupController.keyAction(keyCode: 21, flags: .maskAlternate, characters: "¢") == .rewrite(4))
        #expect(ClipboardPopupController.keyAction(keyCode: 23, flags: .maskAlternate, characters: "∞") == .type("∞"))
        #expect(TonePreset.allCases.count >= 4)
    }

    /// ⌘V must press the key that types "v" in the layout in use; on the
    /// US/ABC layouts that's ANSI 9.
    @MainActor
    @Test func keyboardLayout_findsTheLetterKeys() {
        let v = KeyboardLayout.keyCode(for: "v", ansi: 9)
        #expect(v < 128)
        if let id = TISCopyCurrentKeyboardLayoutInputSource().flatMap({ TISGetInputSourceProperty($0.takeRetainedValue(), kTISPropertyInputSourceID) })
            .map({ Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }),
           ["com.apple.keylayout.US", "com.apple.keylayout.ABC"].contains(id) {
            #expect(v == 9 && KeyboardLayout.keyCode(for: "c", ansi: 8) == 8 && KeyboardLayout.keyCode(for: "a", ansi: 0) == 0)
        }
    }

    /// ⌘P/⌃P/⌃N follow the layout: on Dvorak the P key is key 15, and the
    /// ANSI P key (35) must not pin there.
    @Test func popupKeys_lettersFollowTheLayout() {
        let dvorak = ClipboardPopupController.LetterKeys(p: 15, n: 37)
        #expect(ClipboardPopupController.keyAction(keyCode: 15, flags: .maskCommand, characters: "p", letters: dvorak) == .togglePin)
        #expect(ClipboardPopupController.keyAction(keyCode: 35, flags: .maskCommand, characters: "l", letters: dvorak) == .passThrough)
        #expect(ClipboardPopupController.keyAction(keyCode: 37, flags: .maskControl, characters: "\u{E}", letters: dvorak) == .down)
    }

    /// VoiceOver hears what the eye sees: pinned, and what kind of copy.
    @Test func spokenLabel_saysPinAndKind() {
        var files = ClipboardItem(text: "a.pdf\nb.txt", copiedAt: t0, isPinned: true)
        files.kind = .files
        files.fileURLs = ["/a.pdf", "/b.txt"]
        #expect(ClipboardPopupView.spoken(files) == "Pinned, 2 files, a.pdf b.txt")
        #expect(ClipboardPopupView.spoken(ClipboardItem(text: "hi", copiedAt: t0)) == "hi")
    }

    @Test func popupKeys_copyOnlyAndPin() {
        #expect(ClipboardPopupController.keyAction(keyCode: 36, flags: .maskAlternate, characters: "\r") == .copyOnly)
        #expect(ClipboardPopupController.keyAction(keyCode: 35, flags: .maskCommand, characters: "p") == .togglePin)
        #expect(ClipboardPopupController.keyAction(keyCode: 35, flags: .maskControl, characters: "\u{10}") == .up)
    }

    /// Pausing stops saving until resumed (or the time runs out), and the
    /// defaults are 500 items for 30 days.
    @MainActor
    @Test func service_pauseAndDefaults() {
        let suite = "loki.clipboard.tests.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        let service = ClipboardService(defaults: defaults, fileURL: nil)
        #expect(!service.isPaused)
        service.pause(for: nil)
        #expect(service.isPaused && service.pausedUntil == .distantFuture)
        service.pause(for: -1)                                    // already over
        #expect(!service.isPaused)
        service.pause(for: 600)
        #expect(service.isPaused)
        service.resume()
        #expect(!service.isPaused)
        #expect(ClipboardService(defaults: defaults, fileURL: nil).historyLimit == 500)
        #expect(ClipboardService(defaults: defaults, fileURL: nil).keepDays == 30)
    }

    /// Pinning exempts an item from the count limit; unpinning restores it.
    @MainActor
    @Test func service_unpinReappliesCountLimitAndKeepsOtherPins() {
        let suite = "loki.clipboard.unpin-count.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        defaults.set(2, forKey: "clipboard.historyLimit")
        defaults.set(0, forKey: "clipboard.keepDays")

        let newest = ClipboardItem(text: "newest", copiedAt: t0)
        let next = ClipboardItem(text: "next", copiedAt: t0 - 1)
        let candidate = ClipboardItem(text: "candidate", copiedAt: t0 - 2)
        let protectedPin = ClipboardItem(text: "protected pin", copiedAt: t0 - 3, isPinned: true)
        let service = ClipboardService(
            defaults: defaults,
            fileURL: nil,
            initialItems: [newest, next, candidate, protectedPin]
        )

        service.togglePin(candidate)
        #expect(service.items.map(\.id).contains(candidate.id), "Pinning preserves an item beyond the unpinned count limit")
        #expect(service.items.map(\.id).contains(protectedPin.id), "Existing pins remain exempt")

        service.togglePin(candidate)
        #expect(service.items.map(\.id) == [newest.id, next.id, protectedPin.id])
    }

    /// An expired pinned copy is exempt while pinned, then removed as soon as
    /// unpinning makes it subject to the configured age limit.
    @MainActor
    @Test func service_unpinReappliesAgeLimit() {
        let suite = "loki.clipboard.unpin-age.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        defaults.set(50, forKey: "clipboard.historyLimit")
        defaults.set(30, forKey: "clipboard.keepDays")

        let recent = ClipboardItem(text: "recent", copiedAt: Date())
        let expiredPin = ClipboardItem(text: "expired pin", copiedAt: Date().addingTimeInterval(-31 * 86_400), isPinned: true)
        let service = ClipboardService(
            defaults: defaults,
            fileURL: nil,
            initialItems: [recent, expiredPin]
        )
        #expect(service.items.map(\.id).contains(expiredPin.id), "Pinned copies are exempt from age trimming")

        service.togglePin(expiredPin)
        #expect(service.items.map(\.id) == [recent.id])
    }

    /// One malformed record in `clipboard.json` must be skipped rather than
    /// wiping out all valid history items and garbage-collecting their blobs.
    @MainActor
    @Test func decodeItems_skipsCorruptedEntryAndKeepsValidItems() {
        let json = """
        [
          {"id":"7C5E7B9E-3D4F-4D5B-9C1E-2B7A2C0F1A11","text":"first valid","firstCopiedAt":"2027-01-15T08:00:00Z","lastCopiedAt":"2027-01-15T08:00:00Z","copyCount":1},
          {"id":"not-a-uuid","text":12345},
          {"id":"8C5E7B9E-3D4F-4D5B-9C1E-2B7A2C0F1A22","text":"second valid","firstCopiedAt":"2027-01-15T08:05:00Z","lastCopiedAt":"2027-01-15T08:05:00Z","copyCount":1}
        ]
        """
        let decoded = ClipboardService.decodeItems(from: Data(json.utf8))
        #expect(decoded.map(\.text) == ["first valid", "second valid"])
    }

    @MainActor
    @Test func serviceMissingIndexDoesNotCollectSyntheticBlobsAndUsesFixtureDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-clipboard-missing-index-\(UUID().uuidString)", isDirectory: true)
        let indexURL = root.appendingPathComponent("clipboard.json")
        let blobDirectory = root.appendingPathComponent("Clipboard", isDirectory: true)
        try FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let blob = blobDirectory.appendingPathComponent("orphan.rtf")
        try Data("synthetic rich text".utf8).write(to: blob)
        let suite = "loki.clipboard.missing-index.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }

        let service = ClipboardService(defaults: defaults, fileURL: indexURL)

        #expect(service.items.isEmpty)
        #expect(service.persistenceError == nil, "A missing file remains a normal writable first-launch state")
        #expect(service.blobs.directory == blobDirectory)
        #expect(FileManager.default.fileExists(atPath: blob.path), "A missing index is not enough evidence to delete blobs")
    }

    @MainActor
    @Test func serviceInvalidIndexPreservesIndexAndBlobsInsteadOfSavingEmptyHistory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-clipboard-invalid-index-\(UUID().uuidString)", isDirectory: true)
        let indexURL = root.appendingPathComponent("clipboard.json")
        let blobDirectory = root.appendingPathComponent("Clipboard", isDirectory: true)
        try FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let originalIndex = Data("not valid JSON".utf8)
        try originalIndex.write(to: indexURL)
        let blob = blobDirectory.appendingPathComponent("preserve.rtf")
        try Data("synthetic recoverable bytes".utf8).write(to: blob)
        let suite = "loki.clipboard.invalid-index.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }

        let service = ClipboardService(defaults: defaults, fileURL: indexURL)
        #expect(service.items.isEmpty)
        #expect(service.persistenceError != nil)
        #expect(service.blobs.directory == nil, "Unreadable history must not write rich blobs beside the protected data")
        #expect(FileManager.default.fileExists(atPath: blob.path))

        service.clear()

        #expect(try Data(contentsOf: indexURL) == originalIndex, "Routine mutations must not overwrite an unreadable index")
        #expect(FileManager.default.fileExists(atPath: blob.path))
    }

    @MainActor
    @Test func lossyIndexKeepsRecoveredRowsAndWaitsForSuccessfulRewriteBeforeGarbageCollection() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-clipboard-lossy-index-\(UUID().uuidString)", isDirectory: true)
        let indexURL = root.appendingPathComponent("clipboard.json")
        let blobDirectory = root.appendingPathComponent("Clipboard", isDirectory: true)
        try FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let referencedBlob = "referenced.rtf"
        var item = ClipboardItem(text: "recovered record", copiedAt: Date().addingTimeInterval(-31 * 86_400))
        item.kind = .richText
        item.flavors = [ClipboardFlavor(type: "public.rtf", blob: referencedBlob, size: 8)]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode([item])
        let body = String(decoding: encoded.dropFirst().dropLast(), as: UTF8.self)
        let originalLossyIndex = Data("[\(body),{\"id\":\"corrupt-record\"}]".utf8)
        try originalLossyIndex.write(to: indexURL)
        let referencedFile = blobDirectory.appendingPathComponent(referencedBlob)
        let orphanFile = blobDirectory.appendingPathComponent("orphan.rtf")
        try Data("valid bytes".utf8).write(to: referencedFile)
        try Data("orphan bytes".utf8).write(to: orphanFile)
        let suite = "loki.clipboard.lossy-index.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }

        let service = ClipboardService(defaults: defaults, fileURL: indexURL)
        #expect(service.items.map(\.id) == [item.id], "Valid rows survive lossy per-record recovery")
        #expect(try Data(contentsOf: indexURL) == originalLossyIndex, "Startup must not age-trim and rewrite a lossy index")
        #expect(FileManager.default.fileExists(atPath: referencedFile.path))
        #expect(FileManager.default.fileExists(atPath: orphanFile.path), "Do not collect until recovered index content is durable")

        service.togglePin(item)

        #expect(FileManager.default.fileExists(atPath: referencedFile.path))
        #expect(!FileManager.default.fileExists(atPath: orphanFile.path), "After atomic rewrite, GC can trust the recovered index")
        #expect(ClipboardService.decodeItems(from: try Data(contentsOf: indexURL)).map(\.id) == [item.id])
    }

    @MainActor
    @Test func allInvalidIndexRecordsAreNotTreatedAsARecoverableEmptyHistory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-clipboard-all-invalid-\(UUID().uuidString)", isDirectory: true)
        let indexURL = root.appendingPathComponent("clipboard.json")
        let blobDirectory = root.appendingPathComponent("Clipboard", isDirectory: true)
        try FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let originalIndex = Data("[{\"id\":\"broken-record\"}]".utf8)
        try originalIndex.write(to: indexURL)
        let blob = blobDirectory.appendingPathComponent("keep.rtf")
        try Data("preserve bytes".utf8).write(to: blob)
        let suite = "loki.clipboard.all-invalid.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }

        let service = ClipboardService(defaults: defaults, fileURL: indexURL)

        #expect(service.items.isEmpty)
        #expect(service.persistenceError != nil)
        #expect(service.blobs.directory == nil)
        #expect(try Data(contentsOf: indexURL) == originalIndex)
        #expect(FileManager.default.fileExists(atPath: blob.path))
    }

    @MainActor
    @Test func unreadableIndexUsesNoBlobDirectoryOrOverwrite() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-clipboard-unreadable-\(UUID().uuidString)", isDirectory: true)
        let indexURL = root.appendingPathComponent("clipboard.json", isDirectory: true)
        let blobDirectory = root.appendingPathComponent("Clipboard", isDirectory: true)
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let blob = blobDirectory.appendingPathComponent("keep.rtf")
        try Data("preserve bytes".utf8).write(to: blob)
        let suite = "loki.clipboard.unreadable.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }

        let service = ClipboardService(defaults: defaults, fileURL: indexURL)

        #expect(service.persistenceError != nil)
        #expect(service.blobs.directory == nil)
        service.clear()
        #expect(FileManager.default.fileExists(atPath: indexURL.path))
        #expect(FileManager.default.fileExists(atPath: blob.path))
    }

    @MainActor
    @Test func failedIndexWriteDoesNotCollectAStillDurableIndexBlob() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("loki-clipboard-failed-write-\(UUID().uuidString)", isDirectory: true)
        let indexURL = root.appendingPathComponent("clipboard.json")
        let blobDirectory = root.appendingPathComponent("Clipboard", isDirectory: true)
        try FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var item = ClipboardItem(text: "durable record", copiedAt: Date())
        item.kind = .richText
        item.flavors = [ClipboardFlavor(type: "public.rtf", blob: "durable.rtf", size: 8)]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let durableIndex = try encoder.encode([item])
        try durableIndex.write(to: indexURL)
        let blob = blobDirectory.appendingPathComponent("durable.rtf")
        try Data("durable bytes".utf8).write(to: blob)
        let backup = root.appendingPathComponent("durable-index-fixture.json")
        try durableIndex.write(to: backup)
        let suite = "loki.clipboard.failed-write.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }

        let service = ClipboardService(defaults: defaults, fileURL: indexURL)
        try FileManager.default.removeItem(at: indexURL)
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: false)

        service.delete(item)

        #expect(service.persistenceError != nil)
        #expect(try Data(contentsOf: backup) == durableIndex)
        #expect(FileManager.default.fileExists(atPath: blob.path), "A failed atomic write cannot make live memory authoritative for GC")
    }
}

