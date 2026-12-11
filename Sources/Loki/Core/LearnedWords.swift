import AppKit
import Foundation
import os

/// What Loki picks up as you work, so later rewrites and clean-ups fit you:
/// - Words: names and terms from text you accepted (a rewrite you applied, a
///   dictation you inserted). A word must look like a name or term, be unknown
///   to the macOS dictionary, turn up in `sightingsToLearn` separate texts, and
///   pass one check by the writing model.
/// - Mishearings: a phrase the speech model heard that clean-up turned into one
///   of your known terms, seen `sightingsToLearnHeard` times.
/// - Style: whether your own drafts (what you typed, not the rewrites) use
///   British or American spelling, counted as you go.
///   Counted in code: a note written by the model added sign-offs to rewrites
///   and, from Apple's model, invented habits (ai_docs/quality-eval-2026-11-27.md).
/// Only words, pairs and the note are stored, never your text.
@Observable
@MainActor
final class LearnedWords {
    static let shared = LearnedWords()
    static let sightingsToLearn = 3
    static let maxWords = 60
    static let maxCandidates = 400

    static let sightingsToLearnHeard = 2
    static let maxMishearings = 60

    struct Mishearing: Codable, Hashable, Sendable {
        var heard: String
        var meant: String
        var count: Int
    }

    struct Store: Codable {
        var words: [String] = []
        var candidates: [String: Int] = [:]
        /// The model said "not a term", or you removed it: never offered again.
        var rejected: [String] = []
        var mishearings: [Mishearing] = []
        var rejectedHeard: [String] = []
        var style = ""
        /// Telltale British and American spellings counted in what you typed.
        var britishHits = 0
        var americanHits = 0

        init() {}
        /// Every field is optional on disk, so a file from an earlier build still loads.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            words = try c.decodeIfPresent([String].self, forKey: .words) ?? []
            candidates = try c.decodeIfPresent([String: Int].self, forKey: .candidates) ?? [:]
            rejected = try c.decodeIfPresent([String].self, forKey: .rejected) ?? []
            mishearings = try c.decodeIfPresent([Mishearing].self, forKey: .mishearings) ?? []
            rejectedHeard = try c.decodeIfPresent([String].self, forKey: .rejectedHeard) ?? []
            style = try c.decodeIfPresent(String.self, forKey: .style) ?? ""
            britishHits = try c.decodeIfPresent(Int.self, forKey: .britishHits) ?? 0
            americanHits = try c.decodeIfPresent(Int.self, forKey: .americanHits) ?? 0
        }
    }

    struct Snapshot: Sendable {
        var words: [String] = []
        /// "heard → meant", ready for the clean-up prompt.
        var mishearings: [String] = []
        var style = ""
    }

    /// What prompts use, readable from any thread (prompts are built off the main actor).
    nonisolated static var snapshotNow: Snapshot { snapshot.withLock { $0 } }
    nonisolated static var current: [String] { snapshotNow.words }
    private nonisolated static let snapshot = OSAllocatedUnfairLock<Snapshot>(initialState: Snapshot())

    private(set) var store = Store() {
        didSet { publish() }
    }
    var words: [String] { store.words }
    var mishearings: [Mishearing] { store.mishearings.filter { $0.count >= Self.sightingsToLearnHeard } }
    var style: String { store.style }
    var isEmpty: Bool { words.isEmpty && mishearings.isEmpty && style.isEmpty }
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            publish()
        }
    }

    private static let enabledKey = "learning.words.enabled"
    private let fileURL: URL?
    /// Words being checked by the model right now, so one is never asked twice at once.
    private var checking = Set<String>()
    /// No saved file yet: `learnFromHistoryOnce` may seed from past rewrites.
    private var isNew = false
    private let isKnown: @MainActor (String) -> Bool
    private let vet: (String, String) async -> Bool?

    /// `fileURL: nil` keeps everything in memory. The shared instance stays empty
    /// under tests so they never read or write your real file.
    init(fileURL: URL? = LearnedWords.defaultURL, isKnown: @escaping @MainActor (String) -> Bool = LearnedWords.dictionaryKnows,
         vet: @escaping (String, String) async -> Bool? = { await MLXClient.shared.isNameOrTerm($0, in: $1) }) {
        self.fileURL = fileURL
        self.isKnown = isKnown
        self.vet = vet
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        if let fileURL, let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Store.self, from: data) {
            store = saved
        } else if let fileURL {
            isNew = !FileManager.default.fileExists(atPath: fileURL.path)
        }
        publish()
    }

    private func publish() {
        let now = isEnabled ? Snapshot(words: store.words, mishearings: mishearings.map { "\($0.heard) → \($0.meant)" }, style: store.style)
                            : Snapshot()
        Self.snapshot.withLock { $0 = now }
    }

    private var isLive: Bool { isEnabled && (fileURL != nil || !MLXServerController.isRunningUnderTests) }

    static var defaultURL: URL? {
        guard !MLXServerController.isRunningUnderTests else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "Loki/learned-words.json")
    }

    static func dictionaryKnows(_ word: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: "en_US", wrap: false,
                                            inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    /// Words in `text` shaped like a name or term: a capital after the first
    /// letter (ClickHouse, PAPI, P-ETA), a capital plus a digit (P0), or a
    /// capitalised word that does not start a sentence (Priya). Links, emails,
    /// paths and code are skipped. `isKnown` drops ordinary dictionary words.
    nonisolated static func candidates(in text: String, isKnown: (String) -> Bool) -> Set<String> {
        var found = Set<String>()
        var startsSentence = true
        for piece in text.split(whereSeparator: \.isWhitespace) {
            let opensSentence = startsSentence
            startsSentence = piece.last.map { ".!?:".contains($0) } ?? false
            var word = String(piece).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]{}\"'“”‘’…*_<>"))
            for ending in ["'s", "’s"] where word.hasSuffix(ending) { word.removeLast(2) }
            guard (2...40).contains(word.count), let first = word.first, first.isLetter || first.isNumber,
                  word.contains(where: \.isLetter), !word.contains(where: { "/@`\\=⟦⟧".contains($0) }) else { continue }
            let shaped = word.dropFirst().contains(where: \.isUppercase)
                || (first.isUppercase && word.contains(where: \.isNumber))
                || (first.isUppercase && !opensSentence)
            if shaped, !isKnown(word) { found.insert(word) }
        }
        return found
    }

    /// Call with text you accepted. Counts its candidate words; one that reaches
    /// `sightingsToLearn` is checked by the model and then learned or rejected.
    func observe(_ text: String) {
        guard isLive else { return }
        let settled = Set((store.words + store.rejected + (PersonalizationProfile.current?.vocabulary ?? [])).map { $0.lowercased() })
        var ready: [String] = []
        var next = store
        for word in Self.candidates(in: text, isKnown: isKnown) where !settled.contains(word.lowercased()) {
            let count = (next.candidates[word] ?? 0) + 1
            next.candidates[word] = count
            if count >= Self.sightingsToLearn, checking.insert(word).inserted { ready.append(word) }
        }
        if next.candidates.count > Self.maxCandidates {
            // Keep the most-seen; one-off words fall out first.
            next.candidates = Dictionary(uniqueKeysWithValues: next.candidates.sorted { $0.value > $1.value }.prefix(Self.maxCandidates / 2).map { ($0.key, $0.value) })
        }
        if next.candidates != store.candidates {
            store = next
            save()
        }
        guard !ready.isEmpty else { return }
        let context = String(text.prefix(400))
        Task { [vet] in
            for word in ready {
                // No answer (model unavailable): stays a candidate and is asked again next time it is seen.
                let isTerm = await vet(word, context)
                self.checking.remove(word)
                if let isTerm { self.settle(word, learned: isTerm) }
            }
        }
    }

    /// At launch: on the first run the rewrites already in History count as
    /// accepted text, and a missing style note is written from past drafts.
    func startUp(accepted: [String], drafts: [String]) {
        // First run, or a file from the build that saved the note without its counts.
        // (After "forget" both are empty, so old history is not counted back in.)
        let countsDrafts = isNew || (store.britishHits + store.americanHits == 0 && !store.style.isEmpty)
        if isNew {
            isNew = false
            accepted.forEach(observe)
            save()      // even with nothing found, so this never runs twice
        }
        if countsDrafts { drafts.forEach(observeDraft) }
    }

    // MARK: Mishearings

    /// Phrases in `heard` (the speech model's words) that `final` (after clean-up)
    /// replaced with one of `terms`. Case and punctuation alone are not a change.
    nonisolated static func mishearings(heard: String, final: String, terms: [String]) -> [(heard: String, meant: String)] {
        func tokens(_ text: String) -> [String] {
            text.split(whereSeparator: \.isWhitespace)
                .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]{}\"'“”‘’…")) }
                .filter { !$0.isEmpty }
        }
        let before = tokens(heard).map { $0.lowercased() }, after = tokens(final).map { $0.lowercased() }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        let spelling = Dictionary(terms.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var pairs: [(heard: String, meant: String)] = []
        var i = 0, j = 0
        while i < before.count || j < after.count {
            guard removed.contains(i) || inserted.contains(j) else { i += 1; j += 1; continue }
            var gone: [String] = [], came: [String] = []
            while i < before.count, removed.contains(i) { gone.append(before[i]); i += 1 }
            while j < after.count, inserted.contains(j) { came.append(after[j]); j += 1 }
            let said = gone.joined(separator: " "), meant = came.joined(separator: " ")
            if (1...3).contains(gone.count), (1...2).contains(came.count), said != meant, let term = spelling[meant] {
                pairs.append((said, term))
            }
        }
        return pairs
    }

    /// Call after a dictation was cleaned up. `terms` are the spellings clean-up knew (yours, learned, on screen).
    func observeDictation(heard: String, final: String, terms: [String]) {
        guard isLive else { return }
        var next = store
        for pair in Self.mishearings(heard: heard, final: final, terms: terms) where !next.rejectedHeard.contains(pair.heard) {
            if let k = next.mishearings.firstIndex(where: { $0.heard == pair.heard && $0.meant == pair.meant }) {
                next.mishearings[k].count += 1
            } else {
                next.mishearings.append(Mishearing(heard: pair.heard, meant: pair.meant, count: 1))
            }
        }
        if next.mishearings.count > Self.maxMishearings * 2 {
            next.mishearings = Array(next.mishearings.sorted { $0.count > $1.count }.prefix(Self.maxMishearings))
        }
        guard next.mishearings != store.mishearings else { return }
        store = next
        save()
    }

    func remove(_ mishearing: Mishearing) {
        var next = store
        next.mishearings.removeAll { $0.heard == mishearing.heard }
        next.rejectedHeard = Array((next.rejectedHeard + [mishearing.heard]).suffix(Self.maxCandidates))
        store = next
        save()
    }

    // MARK: Style

    /// Call with a draft you typed (not a dictation) and then rewrote.
    func observeDraft(_ text: String) {
        guard isLive else { return }
        let hits = Self.spellingHits(in: text)
        guard hits.british + hits.american > 0 else { return }
        var next = store
        next.britishHits += hits.british
        next.americanHits += hits.american
        next.style = Self.styleNote(british: next.britishHits, american: next.americanHits)
        store = next
        save()
    }

    private nonisolated static let british = try! NSRegularExpression(pattern: #"\b(?:organis|realis|recognis|prioritis|customis|summaris|apologis|minimis|optimis|finalis|utilis|standardis|authoris|analyse|analysed|analysing|colour|favour|behaviour|honour|neighbour|centre|cancelled|travelled|defence|whilst)"#)
    /// No "color" or "center": in a developer's drafts those are mostly code words.
    private nonisolated static let american = try! NSRegularExpression(pattern: #"\b(?:organiz|realiz|recogniz|prioritiz|customiz|summariz|apologiz|minimiz|optimiz|finaliz|utiliz|standardiz|authoriz|analyz|favor|behavior|honor|neighbor|canceled|traveled|defense)"#)

    nonisolated static func spellingHits(in text: String) -> (british: Int, american: Int) {
        let lower = text.lowercased()
        let range = NSRange(location: 0, length: (lower as NSString).length)
        return (british.numberOfMatches(in: lower, range: range), american.numberOfMatches(in: lower, range: range))
    }

    /// British or American spelling once five telltale words are counted and
    /// four in five agree. Empty when unclear.
    nonisolated static func styleNote(british: Int, american: Int) -> String {
        guard british + american >= 5 else { return "" }
        if Double(british) >= 0.8 * Double(british + american) {
            return "Writes British English. Keep British spelling (organise, colour, centre) and never change it to American."
        }
        if Double(american) >= 0.8 * Double(british + american) {
            return "Writes American English. Keep American spelling (organize, color, center) and never change it to British."
        }
        return ""
    }

    nonisolated static func styleNote(for drafts: [String]) -> String {
        let hits = spellingHits(in: drafts.joined(separator: "\n"))
        return styleNote(british: hits.british, american: hits.american)
    }

    /// Forgotten now; counting starts again from your next typed drafts.
    func forgetStyle() {
        var next = store
        next.style = ""
        next.britishHits = 0
        next.americanHits = 0
        store = next
        save()
    }

    private func settle(_ word: String, learned: Bool) {
        var next = store
        next.candidates[word] = nil
        if learned, !next.words.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
            next.words.append(word)
            if next.words.count > Self.maxWords { next.words.removeFirst(next.words.count - Self.maxWords) }
        } else if !learned {
            next.rejected = Array((next.rejected + [word]).suffix(Self.maxCandidates))
        }
        store = next
        save()
    }

    /// Removed by you: forgotten and never learned again.
    func remove(_ word: String) {
        var next = store
        next.words.removeAll { $0 == word }
        next.rejected = Array((next.rejected + [word]).suffix(Self.maxCandidates))
        store = next
        save()
    }

    func clear() {
        store = Store()
        save()
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(store) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        try? data.write(to: fileURL, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        var url = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
