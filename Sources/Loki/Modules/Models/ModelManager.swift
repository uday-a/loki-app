import AppKit
import Foundation
import FoundationModels
import HuggingFace
import SwiftUI

@Observable
@MainActor
public final class ModelManager {
    public static let shared = ModelManager()

    public var availableModels: [ModelInfo] = ModelInfo.catalog
    public var activeModelId: String {
        didSet {
            UserDefaults.standard.set(activeModelId, forKey: "activeModelId")
        }
    }

    /// On: the model loads on first use and frees its memory after `idleTimeout`
    /// unused. Off: it loads at launch and stays loaded, so rewrites never wait.
    public var sleepsWhenUnused: Bool {
        didSet {
            UserDefaults.standard.set(sleepsWhenUnused, forKey: "sleepsWhenUnused")
            if sleepsWhenUnused != oldValue { MLXServerController.shared.syncWithDemand() }
        }
    }

    /// How long the model may sit unused before its memory is freed (Models page).
    public static let idleTimeoutChoices: [TimeInterval] = [30, 60, 120, 300, 600, 900]
    public var idleTimeout: TimeInterval {
        didSet {
            UserDefaults.standard.set(idleTimeout, forKey: "idleTimeout")
            if idleTimeout < oldValue { MLXServerController.shared.stopIfIdle() }   // a shorter wait may already be up
        }
    }

    /// "30 sec", "1 min" … "15 min".
    public nonisolated static func idleTimeoutTitle(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "\(Int(seconds)) sec" : "\(Int(seconds / 60)) min"
    }

    /// "30 seconds", "1 minute" … for sentences and VoiceOver.
    public nonisolated static func idleTimeoutSpoken(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(Int(seconds)) seconds" }
        let minutes = Int(seconds / 60)
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    public var downloadedModelIds: Set<String> = []
    public var downloadingModelIds: [String: Double] = [:] // modelId -> progress 0.0...1.0
    public var downloadStatusText: [String: String] = [:]
    public var confirmingDeleteModelId: String? = nil

    /// The running download per model; a cancelled or replaced one no longer matches.
    private var downloadIDs: [String: UUID] = [:]
    private var downloadTasks: [String: Task<Void, Never>] = [:]

    private init() {
        self.activeModelId = UserDefaults.standard.string(forKey: "activeModelId") ?? "mlx-community/gemma-4-e2b-it-4bit"
        self.sleepsWhenUnused = UserDefaults.standard.object(forKey: "sleepsWhenUnused") as? Bool ?? true
        let savedIdle = UserDefaults.standard.double(forKey: "idleTimeout")
        self.idleTimeout = Self.idleTimeoutChoices.contains(savedIdle) ? savedIdle : MLXServerController.idleTimeout
        refreshDownloadedModels()
    }

    public static var isAppleIntelligenceAvailable: Bool {
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        return false
    }

    /// Checks local HuggingFace cache to see which catalog models are already downloaded
    /// HuggingFace hub cache directory name for a repo ("org/name" is
    /// stored as "models--org--name"). Detection and deletion must agree
    /// on this name or a downloaded model looks missing / undeletable.
    nonisolated static func cacheDirectoryName(for hfRepo: String) -> String {
        "models--" + hfRepo.replacingOccurrences(of: "/", with: "--")
    }

    nonisolated static var hubCache: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub")
    }

    /// The complete downloaded folder of a catalog model (its id is its Hugging Face repo), or nil.
    nonisolated static func snapshotFolder(for modelId: String) -> URL? {
        completeSnapshot(at: hubCache.appendingPathComponent(cacheDirectoryName(for: modelId))
            .appendingPathComponent("snapshots"))
    }

    /// True only when at least one snapshot revision directory under
    /// `snapshotsURL` contains a configuration and its complete set of weight files.
    nonisolated static func isSnapshotComplete(at snapshotsURL: URL) -> Bool {
        completeSnapshot(at: snapshotsURL) != nil
    }

    private nonisolated static func completeSnapshot(at snapshotsURL: URL) -> URL? {
        let fm = FileManager.default
        guard let revs = try? fm.contentsOfDirectory(
            at: snapshotsURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for rev in revs {
            guard let files = try? fm.contentsOfDirectory(
                at: rev,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            let config = rev.appendingPathComponent("config.json")
            guard isNonemptyReadableFile(at: config),
                  let configData = try? Data(contentsOf: config),
                  (try? JSONSerialization.jsonObject(with: configData)) is [String: Any] else { continue }
            let weights = Set(files.filter {
                ["safetensors", "onnx"].contains($0.pathExtension) && isNonemptyReadableFile(at: $0)
            }.map(\.lastPathComponent))
            guard !weights.isEmpty, hasAllNumberedShards(weights) else { continue }
            if let index = files.first(where: { $0.lastPathComponent == "model.safetensors.index.json" }) {
                guard isNonemptyReadableFile(at: index), let data = try? Data(contentsOf: index),
                      let index = try? JSONDecoder().decode(WeightIndex.self, from: data),
                      !index.weight_map.isEmpty, Set(index.weight_map.values).isSubset(of: weights) else { continue }
            }
            return rev
        }
        return nil
    }

    private struct WeightIndex: Decodable {
        let weight_map: [String: String]
    }

    /// MLX can load numbered shards before their index arrives. Each numbered
    /// family must contain every distinct ordinal from 1 through its stated total.
    private nonisolated static func hasAllNumberedShards(_ weights: Set<String>) -> Bool {
        var families: [Substring: (count: Int, total: Int)] = [:]
        for name in weights {
            guard let match = name.wholeMatch(of: #/(.+)-([0-9]{5})-of-([0-9]{5})\.safetensors/#) else { continue }
            let (_, family, ordinal, declaredTotal) = match.output
            guard let number = Int(ordinal), let total = Int(declaredTotal), number > 0, number <= total else { return false }
            let previous = families[family] ?? (count: 0, total: total)
            guard previous.total == total else { return false }
            families[family] = (previous.count + 1, total)
        }
        return families.values.allSatisfy { $0.count == $0.total }
    }

    nonisolated static func isNonemptyReadableFile(at url: URL) -> Bool {
        let resolvedURL = url.resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value > 0,
              FileManager.default.isReadableFile(atPath: resolvedURL.path) else { return false }
        return true
    }

    public func refreshDownloadedModels() {
        var downloaded = Set<String>()
        if Self.isAppleIntelligenceAvailable {
            downloaded.insert(ModelInfo.appleIntelligenceId)
        }
        for model in availableModels where !model.isBuiltInAppleModel && Self.snapshotFolder(for: model.hfRepo) != nil {
            downloaded.insert(model.id)
        }

        self.downloadedModelIds = downloaded
        resolveActiveModelFallback()
    }

    /// Ensures `activeModelId` points to a downloaded catalog model, or falls
    /// back to built-in Apple Intelligence when no MLX model is active/downloaded.
    public func resolveActiveModelFallback() {
        if activeModelId == ModelInfo.appleIntelligenceId {
            MLXServerController.shared.stopOwnedServer()
            return
        }
        let validCatalogIds = Set(availableModels.map(\.id))
        if activeModelId.isEmpty
            || !validCatalogIds.contains(activeModelId)
            || !downloadedModelIds.contains(activeModelId) {
            activeModelId = ModelInfo.appleIntelligenceId
            MLXServerController.shared.stopOwnedServer()
        }
    }

    public func isDownloaded(_ model: ModelInfo) -> Bool {
        downloadedModelIds.contains(model.id)
    }

    public func isActive(_ model: ModelInfo) -> Bool {
        activeModelId == model.id
    }

    public func setActive(_ model: ModelInfo) {
        self.activeModelId = model.id
        MLXServerController.shared.restart(modelId: model.id)
    }

    /// Deactivates the current MLX model and falls back to on-board Apple Intelligence.
    public func deactivateToAppleOnBoard() {
        self.activeModelId = ModelInfo.appleIntelligenceId
        MLXServerController.shared.stopOwnedServer()
    }

    /// Downloads the model into the Hugging Face cache (`~/.cache/huggingface/hub`),
    /// where an earlier download, or one made by Python tools, is reused.
    public func downloadModel(_ model: ModelInfo) {
        guard downloadingModelIds[model.id] == nil, let repo = Repo.ID(rawValue: model.hfRepo) else { return }

        downloadingModelIds[model.id] = 0.05
        downloadStatusText[model.id] = "Starting download…"
        let id = UUID()
        downloadIDs[model.id] = id
        downloadTasks[model.id] = Task { [weak self] in
            var failed = false
            do {
                _ = try await HubClient.default.downloadSnapshot(of: repo) { [weak self] progress in
                    guard let self, self.downloadIDs[model.id] == id else { return }
                    let fraction = min(1, max(0.05, progress.fractionCompleted))
                    self.downloadingModelIds[model.id] = fraction
                    self.downloadStatusText[model.id] = "Downloading weights… \(Int(fraction * 100))%"
                }
            } catch {
                failed = true
            }
            guard let self, self.downloadIDs[model.id] == id else { return }   // cancelled
            self.downloadIDs.removeValue(forKey: model.id)
            self.downloadTasks.removeValue(forKey: model.id)
            self.downloadingModelIds.removeValue(forKey: model.id)
            self.refreshDownloadedModels()
            if !failed && self.downloadedModelIds.contains(model.id) {
                self.downloadStatusText.removeValue(forKey: model.id)
            } else {
                self.downloadStatusText[model.id] = "Failed: check your internet connection"
            }
        }
    }

    /// Cancels an in-progress model download
    public func cancelDownload(_ model: ModelInfo) {
        downloadIDs.removeValue(forKey: model.id)
        downloadTasks.removeValue(forKey: model.id)?.cancel()
        downloadingModelIds.removeValue(forKey: model.id)
        downloadStatusText.removeValue(forKey: model.id)
    }

    /// Deletes the cached model from disk
    public func deleteModel(_ model: ModelInfo) {
        confirmingDeleteModelId = nil
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let hfHub = home.appendingPathComponent(".cache/huggingface/hub")
        let modelDir = hfHub.appendingPathComponent(Self.cacheDirectoryName(for: model.hfRepo))

        try? fm.removeItem(at: modelDir)
        refreshDownloadedModels()

        // Fallback if deleted active model: fall back to built-in Apple Intelligence
        if activeModelId == model.id {
            activeModelId = ModelInfo.appleIntelligenceId
            MLXServerController.shared.stopOwnedServer()
        }
    }

    /// Opens the local HuggingFace cache folder in Finder
    public func openCacheDirectory() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let hfHub = home.appendingPathComponent(".cache/huggingface/hub")
        NSWorkspace.shared.open(hfHub)
    }
}
