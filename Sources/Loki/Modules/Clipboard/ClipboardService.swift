import AppKit
import Foundation

/// One copy, as shown in the history popup: text, rich text, an image,
/// files or a colour. `text` is always set (it's what search and the list
/// show): the text itself, file names, "Image 1200 × 800", or a hex colour.
public struct ClipboardItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let firstCopiedAt: Date
    public var lastCopiedAt: Date
    public var copyCount: Int
    public var sourceBundleID: String?
    public var sourceAppName: String?
    /// Pinned items stay on top and are never trimmed by the limits.
    public var isPinned: Bool
    public var kind: ClipboardKind = .text
    /// Rich representations kept with the copy (RTF, HTML, PNG).
    public var flavors: [ClipboardFlavor] = []
    /// `.files`: the copied files' paths (the files themselves aren't copied).
    public var fileURLs: [String] = []

    /// Two copies are the same item when this matches.
    var dedupeKey: String {
        switch kind {
        case .text, .richText: return text
        case .image: return "image:" + (flavors.first?.blob ?? text)
        case .files: return "files:" + fileURLs.joined(separator: "\n")
        case .color: return "color:" + text
        }
    }

    public init(id: UUID = UUID(), text: String, copiedAt: Date, sourceBundleID: String? = nil,
                sourceAppName: String? = nil, isPinned: Bool = false) {
        self.id = id
        self.text = text
        self.firstCopiedAt = copiedAt
        self.lastCopiedAt = copiedAt
        self.copyCount = 1
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.isPinned = isPinned
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, firstCopiedAt, lastCopiedAt, copyCount, sourceBundleID, sourceAppName, isPinned
        case kind, flavors, fileURLs
    }

    /// Fields added later decode as their defaults, so an older history file
    /// still loads (a missing key must never discard the whole history).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        firstCopiedAt = try c.decode(Date.self, forKey: .firstCopiedAt)
        lastCopiedAt = try c.decode(Date.self, forKey: .lastCopiedAt)
        copyCount = try c.decodeIfPresent(Int.self, forKey: .copyCount) ?? 1
        sourceBundleID = try c.decodeIfPresent(String.self, forKey: .sourceBundleID)
        sourceAppName = try c.decodeIfPresent(String.self, forKey: .sourceAppName)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        kind = try c.decodeIfPresent(ClipboardKind.self, forKey: .kind) ?? .text
        flavors = try c.decodeIfPresent([ClipboardFlavor].self, forKey: .flavors) ?? []
        fileURLs = try c.decodeIfPresent([String].self, forKey: .fileURLs) ?? []
    }
}

/// The history's rules, kept pure so they're testable: newest first, a copy
/// of something already saved moves it back to the top, the oldest fall off
/// past the limits, and pins are exempt from the limits.
struct ClipboardHistory {
    /// Bigger copies (whole logs, dumps) aren't saved: pasting a truncated
    /// one would silently lose text, and they'd bloat the history file.
    static let maxCharacters = 200_000

    private(set) var items: [ClipboardItem] = []

    init(items: [ClipboardItem] = []) {
        self.items = items
    }

    /// Returns false when the text isn't worth saving (blank or too big).
    @discardableResult
    mutating func record(_ text: String, at date: Date, sourceBundleID: String?, sourceAppName: String?, limit: Int) -> Bool {
        record(ClipboardItem(text: text, copiedAt: date, sourceBundleID: sourceBundleID, sourceAppName: sourceAppName),
               limit: limit)
    }

    /// Saves a copy: a new item on top, or the matching one moved back to the
    /// top with its count bumped (rich formats a later copy brings are added).
    @discardableResult
    mutating func record(_ new: ClipboardItem, limit: Int) -> Bool {
        if new.kind == .text || new.kind == .richText {
            guard !new.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  new.text.utf16.count <= Self.maxCharacters else { return false }
        }
        if let index = items.firstIndex(where: { $0.dedupeKey == new.dedupeKey }) {
            var item = items.remove(at: index)
            item.lastCopiedAt = new.lastCopiedAt
            item.copyCount += 1
            item.sourceBundleID = new.sourceBundleID ?? item.sourceBundleID
            item.sourceAppName = new.sourceAppName ?? item.sourceAppName
            for flavor in new.flavors where !item.flavors.contains(where: { $0.type == flavor.type }) {
                item.flavors.append(flavor)
            }
            if item.kind == .text && new.kind == .richText { item.kind = .richText }
            items.insert(item, at: 0)
        } else {
            items.insert(new, at: 0)
        }
        trim(to: limit)
        return true
    }

    /// Every blob file some item still refers to.
    var referencedBlobs: Set<String> {
        Set(items.flatMap { $0.flavors.map(\.blob) })
    }

    /// Pasted or copied from the history: back on top, nothing else changes
    /// (it isn't a new copy, and its source app stays the one it came from).
    mutating func touch(_ id: UUID, at date: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: index)
        item.lastCopiedAt = date
        items.insert(item, at: 0)
    }

    /// Keeps the newest `limit` unpinned items (pins don't count).
    mutating func trim(to limit: Int) {
        var kept = 0
        items.removeAll { item in
            guard !item.isPinned else { return false }
            kept += 1
            return kept > max(1, limit)
        }
    }

    /// Drops unpinned items last copied before `cutoff`.
    mutating func trim(olderThan cutoff: Date) {
        items.removeAll { !$0.isPinned && $0.lastCopiedAt < cutoff }
    }

    mutating func togglePin(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isPinned.toggle()
    }

    mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    mutating func removeAll() {
        items.removeAll()
    }

    /// Pins first, then the rest; each group keeps its newest-first order.
    static func ordered(_ items: [ClipboardItem]) -> [ClipboardItem] {
        items.filter(\.isPinned) + items.filter { !$0.isPinned }
    }

    /// Every word of the query must appear (any order, ignoring case and
    /// accents); order is kept.
    static func filter(_ items: [ClipboardItem], query: String) -> [ClipboardItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            words.allSatisfy { item.text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

/// What the clipboard watcher is allowed to save.
enum ClipboardCapture {
    /// nspasteboard.org markers apps set on copies that must not be kept:
    /// passwords (concealed), one-off writes (transient) and copies the app
    /// made, not the user (auto-generated).
    static let skippedTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        // Vendor and legacy markers (Maccy's and Flycut's defaults).
        "com.agilebits.onepassword", "PasswordPboardType", "Pasteboard generator type",
        "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping", "net.antelle.keeweb",
    ]

    /// Copies made while one of these is in front are never saved.
    static let passwordManagers: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.agilebits.onepassword-osx",
        "com.bitwarden.desktop", "com.lastpass.LastPass", "com.dashlane.dashlane",
        "org.keepassxc.keepassxc", "com.apple.keychainaccess", "com.apple.Passwords",
        "in.sinew.Enpass-Desktop", "com.nordpass.macos.NordPass",
    ]

    /// Universal Clipboard: the copy came from another of your devices.
    static let remoteType = "com.apple.is-remote-clipboard"

    static func shouldCapture(types: [String], sourceBundleID: String?, ignoredApps: Set<String> = [],
                              saveRemote: Bool = true) -> Bool {
        if types.contains(where: skippedTypes.contains) { return false }
        if !saveRemote && types.contains(remoteType) { return false }
        if let sourceBundleID, passwordManagers.contains(sourceBundleID) || ignoredApps.contains(sourceBundleID) {
            return false
        }
        return true
    }
}

/// Clipboard module: watches what you copy (text, rich text, images, files,
/// colours), keeps it on disk at Application Support/Loki/clipboard.json
/// with rich flavours in Clipboard/ (owner-only, not backed up), and pastes
/// a chosen item back at the caret. Local only, like the rest of Loki.
@Observable
@MainActor
public final class ClipboardService {
    public static let shared: ClipboardService = {
        if MLXServerController.isRunningUnderTests { return ClipboardService() }
        guard let seal = FileSeal.keychain(account: "clipboard-key") else {
            // Never fall back to plain files: keep this session in memory.
            let service = ClipboardService(fileURL: nil)
            service.persistenceError = keyUnavailableMessage
            return service
        }
        return ClipboardService(seal: seal)
    }()

    private static let enabledKey = "clipboard.isEnabled"
    private static let limitKey = "clipboard.historyLimit"
    private static let keepDaysKey = "clipboard.keepDays"
    private static let pausedUntilKey = "clipboard.pausedUntil"
    private static let ignoredAppsKey = "clipboard.ignoredApps"
    private static let saveRemoteKey = "clipboard.saveRemote"
    static let limitChoices = [50, 100, 200, 500, 1000]
    /// 0 = forever.
    static let keepDayChoices = [1, 7, 30, 0]

    public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            isEnabled ? start() : stop()
            HotkeyManager.shared.reload()          // its shortcut follows the module
        }
    }

    /// How many unpinned items to keep (the oldest fall off).
    public var historyLimit: Int {
        didSet {
            defaults.set(historyLimit, forKey: Self.limitKey)
            history.trim(to: historyLimit)
            save()
        }
    }

    /// Unpinned items last copied more than this many days ago are dropped; 0 keeps them.
    public var keepDays: Int {
        didSet {
            defaults.set(keepDays, forKey: Self.keepDaysKey)
            trimByAge()
            save()
        }
    }

    /// Paused: copies aren't saved until this time (`.distantFuture` = until resumed).
    public private(set) var pausedUntil: Date? {
        didSet { defaults.set(pausedUntil?.timeIntervalSince1970, forKey: Self.pausedUntilKey) }
    }
    public var isPaused: Bool { pausedUntil.map { $0 > Date() } ?? false }
    /// The next copy only isn't saved (a one-off secret).
    public var skipsNextCopy = false

    /// Bundle IDs whose copies are never saved (besides the password managers).
    public private(set) var ignoredApps: [String] {
        didSet { defaults.set(ignoredApps, forKey: Self.ignoredAppsKey) }
    }
    /// Save copies that arrive from your other devices (Universal Clipboard).
    public var savesRemoteCopies: Bool {
        didSet { defaults.set(savesRemoteCopies, forKey: Self.saveRemoteKey) }
    }

    public var items: [ClipboardItem] { history.items }
    /// Pins first, then newest first: the order the popup and page show.
    public var orderedItems: [ClipboardItem] { ClipboardHistory.ordered(history.items) }
    /// Bound to the Clipboard page's "Clear history" confirmation.
    public var isConfirmingClear = false
    /// Item recently copied from the Recent list, for the 1.5 s checkmark morph.
    public var copiedItemId: UUID? = nil
    /// What Clear removed, until Undo or the next copy.
    public private(set) var clearedItems: [ClipboardItem]?
    /// Size of the history file, for the page.
    public private(set) var fileSize = 0
    public private(set) var persistenceError: String?
    public private(set) var persistenceWarning: String?
    public var persistenceMessage: String? { persistenceError ?? persistenceWarning }

    private var history: ClipboardHistory
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let seal: FileSeal?
    @ObservationIgnored let blobs: ClipboardBlobStore
    @ObservationIgnored private var indexStatus: IndexStatus
    @ObservationIgnored private let thumbnails: NSCache<NSString, NSImage> = {
        // Decoded copies can be full-size screenshots; keep only the recent ones.
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 32
        return cache
    }()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastChangeCount = NSPasteboard.general.changeCount
    /// The app in front, kept current on every switch, so a copy is credited
    /// to the app it was made in, not the one in front at the next tick.
    @ObservationIgnored private var frontApp = NSWorkspace.shared.frontmostApplication
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var lastAgeTrim = Date()

    /// `fileURL: nil` keeps history in memory only; tests may seed `initialItems`.
    init(
        defaults: UserDefaults = .standard,
        fileURL: URL? = ClipboardService.defaultFileURL,
        initialItems: [ClipboardItem] = [],
        seal: FileSeal? = nil
    ) {
        self.defaults = defaults
        self.fileURL = fileURL
        self.seal = seal
        let loadedIndex: IndexLoad
        if let fileURL {
            loadedIndex = Self.load(from: fileURL, seal: seal)
        } else {
            loadedIndex = IndexLoad(items: initialItems, status: .memoryOnly)
        }
        let canUseBlobStore = loadedIndex.status != .unreadable && loadedIndex.status != .invalid
        self.blobs = ClipboardBlobStore(directory: canUseBlobStore
            ? fileURL?.deletingLastPathComponent().appendingPathComponent("Clipboard", isDirectory: true)
            : nil, seal: seal)
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        let savedLimit = defaults.integer(forKey: Self.limitKey)
        self.historyLimit = savedLimit > 0 ? savedLimit : 500
        self.keepDays = defaults.object(forKey: Self.keepDaysKey) as? Int ?? 30
        let paused = defaults.double(forKey: Self.pausedUntilKey)
        self.pausedUntil = paused > 0 ? Date(timeIntervalSince1970: paused) : nil
        self.ignoredApps = defaults.stringArray(forKey: Self.ignoredAppsKey) ?? []
        self.savesRemoteCopies = defaults.object(forKey: Self.saveRemoteKey) as? Bool ?? true
        self.history = ClipboardHistory(items: loadedIndex.items)
        self.indexStatus = loadedIndex.status
        if loadedIndex.status == .unreadable || loadedIndex.status == .invalid {
            self.persistenceError = Self.unreadableIndexMessage
        }
        // Clean up after the last session: copies past the age limit and
        // files only Clear's Undo still held (Undo doesn't outlive a quit).
        // A lossy recovery stays transient until the user changes history.
        if loadedIndex.status != .lossy {
            if trimByAge() || loadedIndex.needsSealing {
                _ = save()
            } else if loadedIndex.status == .valid {
                blobs.collectGarbage(keeping: history.referencedBlobs)
            }
        }
        if seal != nil {
            DispatchQueue.global(qos: .utility).async { [blobs] in blobs.sealPlainFiles() }
        }
        scheduleResume()
        fileSize = (fileURL.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0) + blobs.totalSize()
    }

    static var defaultFileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Loki", isDirectory: true)
            .appendingPathComponent("clipboard.json")
    }

    // MARK: - Watching

    /// Called at launch; watches only while the module is on.
    public func start() {
        guard isEnabled, timer == nil else { return }
        lastChangeCount = NSPasteboard.general.changeCount      // what's already there isn't a new copy
        frontApp = NSWorkspace.shared.frontmostApplication
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // A copy made just before Loki borrows the clipboard would otherwise be
        // taken for the restore and never saved: record it first.
        AccessibilityService.shared.willBorrowPasteboard = { [weak self] in self?.poll() }
        // ⌘Tab right after copying (a password, say): check the clipboard
        // before the switch, while the app being left is still `frontApp`.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.poll()
                self?.frontApp = app
            }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        AccessibilityService.shared.willBorrowPasteboard = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }

    /// Check now (the popup calls this, so your latest copy is listed).
    public func pollNow() {
        if isEnabled { poll() }
    }

    private func poll() {
        let pasteboard = NSPasteboard.general
        let count = pasteboard.changeCount
        // The age limit holds even while paused or with nothing new copied.
        if Date().timeIntervalSince(lastAgeTrim) > 3600 {
            lastAgeTrim = Date()
            if trimByAge() { save() }
        }
        guard count != lastChangeCount else { return }
        // Loki is borrowing the clipboard (paste-and-restore, reading a
        // selection with ⌘C): look again once it has put yours back.
        guard !AccessibilityService.shared.isBorrowingPasteboard else { return }
        lastChangeCount = count
        // Loki putting your clipboard back after a rewrite isn't a new copy
        // (it would also bring back what the copy-time check skipped).
        guard count != AccessibilityService.shared.lastRestoreChangeCount else { return }
        guard !isPaused else { return }

        let types = pasteboard.types?.map(\.rawValue) ?? []
        let isRemote = types.contains(ClipboardCapture.remoteType)
        let front = frontApp ?? NSWorkspace.shared.frontmostApplication
        let source = isRemote ? nil
            : pasteboard.string(forType: NSPasteboard.PasteboardType("org.nspasteboard.source")) ?? front?.bundleIdentifier
        guard ClipboardCapture.shouldCapture(types: types, sourceBundleID: source, ignoredApps: Set(ignoredApps),
                                             saveRemote: savesRemoteCopies) else { return }
        let appName = isRemote ? "Other device" : (source == front?.bundleIdentifier ? front?.localizedName : nil)
        guard let item = ClipboardContent.read(pasteboard, types: types, isRemote: isRemote, store: blobs, date: Date(),
                                               sourceBundleID: source, sourceAppName: appName),
              pasteboard.changeCount == count else { return }      // changed while reading: the next tick takes it
        // "Skip the next copy" is spent only on a copy that would be saved
        // (not on a password manager clearing the clipboard, say).
        if skipsNextCopy {
            skipsNextCopy = false
            if indexStatus == .valid {
                blobs.collectGarbage(keeping: allReferencedBlobs)   // drop what reading it wrote
            }
            return
        }
        if history.record(item, limit: historyLimit) {
            clearedItems = nil                      // a new copy ends the chance to undo Clear
            trimByAge()
            save()
        }
    }

    // MARK: - Actions

    /// Pastes `item` at the caret of the app in front and leaves it on the
    /// clipboard; `plainText` drops its formatting. Without Accessibility
    /// it's only copied, ready for ⌘V.
    public func paste(_ item: ClipboardItem, plainText: Bool = false, into targetPID: pid_t? = nil) {
        guard copy(item, plainText: plainText) else { return }
        // Not pasted (no permission, or the app is no longer in front): say it is
        // on the clipboard instead of closing with nothing to show.
        let showCopied = {
            FeedbackPill.shared.show("Copied · press ⌘V to paste", symbol: "doc.on.doc.fill", tint: UI.clipboardAccent)
        }
        guard AccessibilityService.shared.checkAccessibilityPermissions(promptIfNeeded: false) else { return showCopied() }
        AccessibilityService.shared.pasteCurrentClipboard(into: targetPID) { posted in
            // When macOS refuses the key itself, that message is already up.
            if !posted, CGPreflightPostEventAccess() { showCopied() }
        }
    }

    /// `moveToTop: false` (the page's Copy button) keeps the list where it
    /// is, so the row under the pointer doesn't change.
    @discardableResult
    public func copy(_ item: ClipboardItem, plainText: Bool = false, moveToTop: Bool = true) -> Bool {
        guard ClipboardContent.write(item, plainText: plainText, to: .general, store: blobs) else {
            FeedbackPill.shared.show("Couldn’t copy this clipboard item", symbol: "exclamationmark.circle", tint: UI.clipboardAccent)
            return false
        }
        lastChangeCount = NSPasteboard.general.changeCount        // our own write isn't a new copy
        if moveToTop { reuse(item) }
        return true
    }

    /// The image's thumbnail (cached), for the popup and page.
    public func image(for item: ClipboardItem) -> NSImage? {
        guard item.kind == .image, let blob = item.flavors.first?.blob else { return nil }
        if let cached = thumbnails.object(forKey: blob as NSString) { return cached }
        guard let data = blobs.read(blob), let image = NSImage(data: data) else { return nil }
        thumbnails.setObject(image, forKey: blob as NSString)
        return image
    }

    /// Pasted from the history: back on top, and saved.
    private func reuse(_ item: ClipboardItem) {
        history.touch(item.id, at: Date())
        save()
    }

    public func togglePin(_ item: ClipboardItem) {
        let wasPinned = history.items.first { $0.id == item.id }?.isPinned == true
        history.togglePin(item.id)
        if wasPinned {
            trimByAge()
            history.trim(to: historyLimit)
        }
        save()
    }

    public func markCopied(_ item: ClipboardItem) {
        copiedItemId = item.id
        let id = item.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if self?.copiedItemId == id {
                self?.copiedItemId = nil
            }
        }
    }

    public func delete(_ item: ClipboardItem) {
        history.remove(item.id)
        save()
    }

    public func clear() {
        clearedItems = history.items
        history.removeAll()
        save()
    }

    public func undoClear() {
        guard let cleared = clearedItems else { return }
        history = ClipboardHistory(items: cleared)
        clearedItems = nil
        save()
    }

    /// `duration: nil` pauses until resumed.
    public func pause(for duration: TimeInterval?) {
        pausedUntil = duration.map { Date().addingTimeInterval($0) } ?? .distantFuture
        scheduleResume()
    }

    /// A timed pause ends by itself, so nothing keeps saying "Paused" after it.
    private func scheduleResume() {
        guard let until = pausedUntil, until != .distantFuture else { return }
        guard until > Date() else { pausedUntil = nil; return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow))
            if self?.pausedUntil == until { self?.pausedUntil = nil }
        }
    }

    public func resume() {
        pausedUntil = nil
    }

    public func ignoreApp(bundleID: String) {
        guard !ignoredApps.contains(bundleID) else { return }
        ignoredApps.append(bundleID)
    }

    public func unignoreApp(bundleID: String) {
        ignoredApps.removeAll { $0 == bundleID }
    }

    /// Returns true when it removed something.
    @discardableResult
    private func trimByAge() -> Bool {
        guard keepDays > 0 else { return false }
        let before = history.items.count
        history.trim(olderThan: Date().addingTimeInterval(-Double(keepDays) * 86_400))
        return history.items.count != before
    }

    /// Blobs to keep: the history's and, until Undo expires, Clear's.
    private var allReferencedBlobs: Set<String> {
        history.referencedBlobs.union(clearedItems.map { Set($0.flatMap { $0.flavors.map(\.blob) }) } ?? [])
    }

    // MARK: - Persistence

    private struct LossyItem: Decodable {
        let value: ClipboardItem?
        init(from decoder: Decoder) throws {
            self.value = try? ClipboardItem(from: decoder)
        }
    }

    private enum IndexStatus: Equatable {
        case memoryOnly, missing, valid, lossy, dirty, unreadable, invalid
    }

    private struct IndexLoad {
        let items: [ClipboardItem]
        let status: IndexStatus
        /// A readable plain file from before encryption: rewrite it sealed.
        var needsSealing = false
    }

    /// Decodes clipboard history items, skipping any single corrupted record
    /// rather than discarding the entire history and its blob files.
    internal static func decodeItems(from data: Data) -> [ClipboardItem] {
        decodeIndex(data).items
    }

    private static func decodeIndex(_ data: Data) -> IndexLoad {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let all = try? decoder.decode([ClipboardItem].self, from: data) {
            return IndexLoad(items: all, status: .valid)
        }
        guard let entries = try? decoder.decode([LossyItem].self, from: data) else {
            return IndexLoad(items: [], status: .invalid)
        }
        let items = entries.compactMap(\.value)
        let status: IndexStatus
        if items.isEmpty && !entries.isEmpty {
            status = .invalid
        } else {
            status = items.count == entries.count ? .valid : .lossy
        }
        return IndexLoad(items: items, status: status)
    }

    private static func load(from url: URL, seal: FileSeal?) -> IndexLoad {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let nsError = error as NSError
            let isMissing = nsError.domain == NSCocoaErrorDomain
                && [CocoaError.Code.fileNoSuchFile.rawValue, CocoaError.Code.fileReadNoSuchFile.rawValue]
                    .contains(nsError.code)
            return IndexLoad(items: [], status: isMissing ? .missing : .unreadable)
        }
        guard FileSeal.isSealed(data) else {
            var index = decodeIndex(data)
            index.needsSealing = seal != nil && index.status == .valid
            return index
        }
        // Sealed with a key we don't have: leave the file alone.
        guard let plain = seal?.open(data) else { return IndexLoad(items: [], status: .unreadable) }
        return decodeIndex(plain)
    }

    @discardableResult
    private func save() -> Bool {
        guard let fileURL else { return true }
        guard indexStatus != .unreadable, indexStatus != .invalid else {
            persistenceError = Self.unreadableIndexMessage
            persistenceWarning = nil
            return false
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do {
            let plain = try encoder.encode(history.items)
            guard let stored = seal.map({ $0.seal(plain) }) ?? plain else {
                markSaveFailure()
                return false
            }
            data = stored
        } catch {
            markSaveFailure()
            return false
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            markSaveFailure()
            return false
        }
        indexStatus = .valid
        persistenceError = nil
        // What you copy is private: readable by you only, and not copied into
        // Time Machine (so Clear really clears it).
        var protectionFailed = false
        do {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            protectionFailed = true
        }
        do {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var indexURL = fileURL
            try indexURL.setResourceValues(values)
        } catch {
            protectionFailed = true
        }
        persistenceWarning = protectionFailed ? Self.protectionFailureMessage : nil
        blobs.collectGarbage(keeping: allReferencedBlobs)
        fileSize = data.count + blobs.totalSize()
        return true
    }

    private func markSaveFailure() {
        if indexStatus != .unreadable && indexStatus != .invalid {
            indexStatus = .dirty
        }
        persistenceError = Self.saveFailureMessage
        persistenceWarning = nil
    }

    static let unreadableIndexMessage = "Clipboard history could not be read. Saved data and rich copies are preserved; new text copies stay in memory until Loki quits."
    static let keyUnavailableMessage = "Loki could not get its clipboard key from your Keychain. Saved history is untouched; new copies stay in memory until Loki quits."
    static let saveFailureMessage = "Clipboard changes could not be saved. Check that Loki can write to Application Support and that your disk has space."
    static let protectionFailureMessage = "Clipboard history was saved, but its privacy protections could not be applied. Check Loki's access in Application Support."
}
