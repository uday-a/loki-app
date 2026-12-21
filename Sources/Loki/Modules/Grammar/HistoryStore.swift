import Foundation
import SwiftUI

public struct ConversionRecord: Codable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let originalText: String
    public let convertedText: String
    public let tone: String
    public let appName: String?

    public init(id: UUID = UUID(), date: Date = Date(), originalText: String, convertedText: String, tone: String, appName: String?) {
        self.id = id
        self.date = date
        self.originalText = originalText
        self.convertedText = convertedText
        self.tone = tone
        self.appName = appName
    }
}

/// Persists applied conversions (original -> changed) as JSON in
/// ~/Library/Application Support/Loki/history.json, newest first.
@Observable
@MainActor
public final class HistoryStore {
    public static let shared = HistoryStore()

    public static let maxRecords = 200

    public private(set) var records: [ConversionRecord] = []
    public private(set) var persistenceError: String?
    public private(set) var persistenceWarning: String?
    public var persistenceMessage: String? { persistenceError ?? persistenceWarning }
    public var searchQuery: String = ""
    public var copiedRecordId: UUID? = nil
    public var isConfirmingClear: Bool = false
    public private(set) var lastDeletedSnapshot: [ConversionRecord]? = nil
    public private(set) var lastDeletedMessage: String? = nil {
        didSet {
            undoDismissTask?.cancel()
            guard let msg = lastDeletedMessage else { return }
            undoDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.lastDeletedMessage == msg else { return }
                withAnimation(UI.Motion.quick) {
                    self.dismissUndoBanner()
                }
            }
        }
    }
    private var undoDismissTask: Task<Void, Never>? = nil

    public var filteredRecords: [ConversionRecord] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return records }
        return records.filter { rec in
            rec.originalText.lowercased().contains(q)
                || rec.convertedText.lowercased().contains(q)
                || rec.tone.lowercased().contains(q)
                || (rec.appName?.lowercased().contains(q) ?? false)
        }
    }

    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let directory = appSupport.appendingPathComponent("Loki", isDirectory: true)
            self.fileURL = directory.appendingPathComponent("history.json")

            let fm = FileManager.default
            if !fm.fileExists(atPath: self.fileURL.path) {
                for legacyDir in ["GamaBot", "GemmaWriter"] {
                    let legacyFile = appSupport
                        .appendingPathComponent(legacyDir, isDirectory: true)
                        .appendingPathComponent("history.json")
                    if fm.fileExists(atPath: legacyFile.path) {
                        PrivateFile.makeDirectory(directory)
                        do { try fm.moveItem(at: legacyFile, to: self.fileURL) } catch { PrivateFile.failed("bring over old", legacyFile, error) }
                        break
                    }
                }
            }
        }
        load()
    }

    /// `dictated`: the original is the speech model's words, not something you typed.
    public func add(originalText: String, convertedText: String, tone: TonePreset, appName: String?, dictated: Bool = false) {
        let trimmedOriginal = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedConverted = convertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOriginal.isEmpty, !trimmedConverted.isEmpty else { return }

        records.insert(
            ConversionRecord(originalText: originalText, convertedText: convertedText, tone: tone.rawValue, appName: appName),
            at: 0
        )
        if records.count > Self.maxRecords {
            records.removeLast(records.count - Self.maxRecords)
        }
        save()
        LearnedWords.shared.observe(convertedText)      // text you accepted
        guard !dictated else { return }                 // a dictation is logged where it finishes
        ActivityLog.record(.init(kind: "rewrite", app: appName, tone: tone.rawValue, model: ModelManager.shared.activeModelId,
                                 before: originalText, after: convertedText))
        LearnedWords.shared.observeDraft(originalText)  // what you typed shows how you spell
    }

    public func remove(_ record: ConversionRecord) {
        lastDeletedSnapshot = records
        records.removeAll { $0.id == record.id }
        save()
        lastDeletedMessage = persistenceError == nil
            ? "Conversion deleted"
            : "Removed from this view only · could not save to disk"
    }

    public func remove(atOffsets offsets: IndexSet) {
        guard !offsets.isEmpty else { return }
        lastDeletedSnapshot = records
        let count = offsets.count
        records.remove(atOffsets: offsets)
        save()
        lastDeletedMessage = persistenceError == nil
            ? (count == 1 ? "Conversion deleted" : "Deleted \(count) conversions")
            : "Removed from this view only · could not save to disk"
    }

    public func clear() {
        guard !records.isEmpty else { return }
        let count = records.count
        lastDeletedSnapshot = records
        records.removeAll()
        save()
        lastDeletedMessage = persistenceError == nil
            ? (count == 1 ? "Cleared 1 conversion" : "Cleared \(count) conversions")
            : "Cleared from this view only · could not save to disk"
    }

    public func undoDelete() {
        guard let snapshot = lastDeletedSnapshot else { return }
        let existingIds = Set(records.map(\.id))
        let missing = snapshot.filter { !existingIds.contains($0.id) }
        var merged = records + missing
        merged.sort { $0.date > $1.date }
        if merged.count > Self.maxRecords {
            merged.removeLast(merged.count - Self.maxRecords)
        }
        records = merged
        lastDeletedSnapshot = nil
        lastDeletedMessage = nil
        save()
    }

    public func dismissUndoBanner() {
        lastDeletedSnapshot = nil
        lastDeletedMessage = nil
    }

    public func copyRecord(_ record: ConversionRecord) {
        copiedRecordId = record.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if self?.copiedRecordId == record.id {
                self?.copiedRecordId = nil
            }
        }
    }

    private struct LossyRecord: Decodable {
        let value: ConversionRecord?
        init(from decoder: Decoder) throws {
            self.value = try? ConversionRecord(from: decoder)
        }
    }

    internal static func decodeRecords(from data: Data) -> [ConversionRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([ConversionRecord].self, from: data) {
            return decoded
        }
        return (try? decoder.decode([LossyRecord].self, from: data))?.compactMap(\.value) ?? []
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        records = Self.decodeRecords(from: data)
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        var contentWasWritten = false
        do {
            let data = try encoder.encode(records)
            let fm = FileManager.default
            let dir = fileURL.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: fileURL, options: [.atomic])
            contentWasWritten = true
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            persistenceError = nil
            persistenceWarning = nil
        } catch {
            if contentWasWritten {
                persistenceError = nil
                persistenceWarning = Self.protectionFailureMessage
            } else {
                persistenceError = Self.saveFailureMessage
                persistenceWarning = nil
            }
        }
    }

    static let saveFailureMessage = "History changes could not be saved. Check that Loki can write to Application Support and that your disk has space."
    static let protectionFailureMessage = "History was saved, but its privacy protections could not be applied. Check Loki's access in Application Support."
}
