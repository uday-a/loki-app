import AppKit
import Darwin
import Foundation
import SwiftUI

extension DiskAnalyzerService {
    // MARK: - Deep Clean (Mole + CCleaner)

    public var reclaimableDeepCleanBytes: Int64 {
        deepCleanItems.filter(\.isSelected).reduce(0) { $0 + $1.bytes }
    }

    public var reclaimableDeepCleanCount: Int {
        deepCleanItems.filter(\.isSelected).count
    }

    public func toggleDeepCleanSelection(id: UUID) {
        if let idx = deepCleanItems.firstIndex(where: { $0.id == id }) {
            deepCleanItems[idx].isSelected.toggle()
        }
    }

    public func selectAllDeepClean(_ isSelected: Bool, in group: DeepCleanGroup? = nil) {
        for idx in deepCleanItems.indices {
            if group == nil || deepCleanItems[idx].group == group {
                deepCleanItems[idx].isSelected = isSelected
            }
        }
    }

    public func selectAllDeepClean(_ isSelected: Bool, ids: Set<UUID>) {
        for idx in deepCleanItems.indices where ids.contains(deepCleanItems[idx].id) {
            deepCleanItems[idx].isSelected = isSelected
        }
    }

    public func deepCleanSelectionSummary(for ids: Set<UUID>) -> (count: Int, bytes: Int64) {
        let selected = deepCleanItems.filter { ids.contains($0.id) && $0.isSelected }
        return (selected.count, selected.reduce(0) { $0 + $1.bytes })
    }

    public static func deepCleanItems(_ items: [DeepCleanItem], for category: DiskSidebarItem) -> [DeepCleanItem] {
        switch category {
        case .allClean:
            return items
        case .developerCaches:
            return items.filter { $0.group == .developer }
        case .packageManagers:
            return items.filter { $0.group == .packageManagers }
        case .systemLogs:
            return items.filter { $0.group == .systemAndCaches }
        case .trash:
            return items.filter { $0.group == .trash }
        default:
            return items
        }
    }

    public func scanDeepClean() {
        deepCleanTask?.cancel()
        isScanningDeepClean = true

        deepCleanTask = Task.detached(priority: .utility) { [weak self] in
            let items = Self.scanDeepCleanItemsOnDisk()
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self else { return }
                self.deepCleanItems = items
                // Also update developerCaches backward compatibility
                self.developerCaches = items.filter { $0.group == .developer }.map { item in
                    let type: DeveloperArtifactType = item.name.contains("node_modules") ? .nodeModules :
                        item.name.contains("target") ? .rustTarget :
                        item.name.contains("DerivedData") ? .derivedData : .xcodeArchives
                    return DeveloperPurgeItem(type: type, url: item.url, bytes: item.bytes, isSelected: item.isSelected)
                }
                self.isScanningDeepClean = false
                self.saveCache()
            }
        }
    }

    /// Moves selected deep clean caches to macOS Trash.
    @discardableResult
    public func purgeSelectedDeepClean() async throws -> (trashedCount: Int, trashedBytes: Int64) {
        let result = await purgeDeepClean(items: deepCleanItems.filter(\.isSelected))
        return (result.trashedCount, result.trashedBytes)
    }

    @discardableResult
    func purgeDeepClean(items: [DeepCleanItem]) async -> DeepCleanPurgeResult {
        let snapshot = await snapshotDeepCleanSelection(items)
        return await purgeDeepClean(snapshot: snapshot, operations: .live)
    }

    func snapshotDeepCleanSelection(_ items: [DeepCleanItem]) async -> DeepCleanSelectionSnapshot {
        let trash = items.first { $0.group == .trash }
        guard let trash else { return DeepCleanSelectionSnapshot(items: items, trashChildren: nil) }
        let trashURL = trash.url
        let children = await Task.detached(priority: .utility) {
            let expectedTrash = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".Trash", isDirectory: true)
                .standardizedFileURL
            guard trashURL.standardizedFileURL == expectedTrash,
                  let rootValues = try? trashURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  rootValues.isDirectory == true,
                  rootValues.isSymbolicLink != true,
                  let urls = try? FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: [.fileResourceIdentifierKey]) else {
                return (children: [DeepCleanSelectionSnapshot.TrashChild]?(nil), rootIdentity: DeepCleanSelectionSnapshot.FileIdentity?(nil))
            }
            var snapshots: [DeepCleanSelectionSnapshot.TrashChild] = []
            for url in urls {
                guard url.deletingLastPathComponent().standardizedFileURL == expectedTrash else {
                    return (children: [DeepCleanSelectionSnapshot.TrashChild]?(nil), rootIdentity: DeepCleanSelectionSnapshot.FileIdentity?(nil))
                }
                guard let childIdentity = Self.liveFileIdentity(at: url) else {
                    return (children: [DeepCleanSelectionSnapshot.TrashChild]?(nil), rootIdentity: DeepCleanSelectionSnapshot.FileIdentity?(nil))
                }
                snapshots.append(.init(url: url, identity: childIdentity))
            }
            guard let rootIdentity = Self.liveFileIdentity(at: trashURL) else {
                return (children: [DeepCleanSelectionSnapshot.TrashChild]?(nil), rootIdentity: DeepCleanSelectionSnapshot.FileIdentity?(nil))
            }
            return (children: snapshots, rootIdentity: rootIdentity)
        }.value
        return DeepCleanSelectionSnapshot(items: items, trashChildren: children.children,
                                          trashRootIdentity: children.rootIdentity)
    }

    @discardableResult
    func purgeDeepClean(snapshot: DeepCleanSelectionSnapshot, operations: DeepCleanFileOperations) async -> DeepCleanPurgeResult {
        let items = snapshot.items
        guard !items.isEmpty else { return DeepCleanPurgeResult(trashedCount: 0, trashedBytes: 0) }

        let expectedTrash = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash", isDirectory: true)
            .standardizedFileURL
        let execution = await Task.detached(priority: .utility) {
            Self.executeDeepClean(snapshot: snapshot, expectedTrashURL: expectedTrash, operations: operations)
        }.value

        self.deepCleanItems.removeAll { execution.processedIDs.contains($0.id) }
        let includesTrash = items.contains(where: { $0.group == .trash })
        let cacheCount = execution.result.trashedCount
        if execution.result.failedCount > 0 {
            var clauses: [String] = []
            if cacheCount > 0 {
                clauses.append("Moved \(cacheCount) cache item\(cacheCount == 1 ? "" : "s") (\(AppCleanerProtection.formatBytes(execution.result.trashedBytes))) to Trash")
            }
            if execution.result.permanentlyDeletedCount > 0 {
                clauses.append("Permanently deleted \(execution.result.permanentlyDeletedCount) Trash entr\(execution.result.permanentlyDeletedCount == 1 ? "y" : "ies")")
            }
            clauses.append("\(execution.result.failedCount) selected item\(execution.result.failedCount == 1 ? "" : "s") could not be processed")
            self.feedbackMessage = clauses.joined(separator: "; ") + "."
        } else if includesTrash {
            if cacheCount > 0 {
                self.feedbackMessage = "Permanently deleted \(execution.result.permanentlyDeletedCount) Trash entr\(execution.result.permanentlyDeletedCount == 1 ? "y" : "ies") and moved \(cacheCount) cache item\(cacheCount == 1 ? "" : "s") (\(AppCleanerProtection.formatBytes(execution.result.trashedBytes))) to Trash."
            } else {
                self.feedbackMessage = "Permanently deleted \(execution.result.permanentlyDeletedCount) Trash entr\(execution.result.permanentlyDeletedCount == 1 ? "y" : "ies")."
            }
        } else {
            self.feedbackMessage = "Moved \(execution.result.trashedCount) cache item\(execution.result.trashedCount == 1 ? "" : "s") (\(AppCleanerProtection.formatBytes(execution.result.trashedBytes))) to Trash."
        }
        refreshVolumeStats()
        saveCache()
        return execution.result
    }

    nonisolated static func executeDeepClean(
        snapshot: DeepCleanSelectionSnapshot,
        expectedTrashURL: URL,
        operations: DeepCleanFileOperations
    ) -> DeepCleanExecution {
        let items = snapshot.items
        var processedIDs = Set<UUID>()
        var trashedCount = 0
        var trashedBytes: Int64 = 0
        var failedCount = 0
        var failedBytes: Int64 = 0
        var permanentlyDeletedCount = 0

        // Emptying the existing Trash must happen before moving newly cleaned items there.
        let orderedItems = items.sorted { lhs, rhs in
            (lhs.group == .trash ? 0 : 1) < (rhs.group == .trash ? 0 : 1)
        }
        for item in orderedItems {
            guard !Self.isUnsafePath(item.url), operations.fileExists(item.url) else {
                failedCount += 1
                failedBytes += item.bytes
                continue
            }

            if item.group == .trash {
                guard item.url.standardizedFileURL == expectedTrashURL,
                      operations.isDirectory(item.url),
                      let snapshotChildren = snapshot.trashChildren,
                      let snapshotRootIdentity = snapshot.trashRootIdentity,
                      operations.fileIdentity(item.url) == snapshotRootIdentity else {
                    failedCount += 1
                    failedBytes += item.bytes
                    continue
                }

                let contents = snapshotChildren
                var emptied = true
                for child in contents {
                    guard child.url.deletingLastPathComponent().standardizedFileURL == expectedTrashURL,
                          operations.fileExists(child.url),
                          operations.fileIdentity(child.url) == child.identity else {
                        emptied = false
                        continue
                    }
                    do {
                        try operations.removeItem(child.url)
                        if operations.fileExists(child.url) {
                            emptied = false
                        } else {
                            permanentlyDeletedCount += 1
                        }
                    } catch {
                        emptied = false
                    }
                }
                guard emptied else {
                    failedCount += 1
                    failedBytes += item.bytes
                    continue
                }
                processedIDs.insert(item.id)
            } else {
                do {
                    try operations.trashItem(item.url)
                    guard !operations.fileExists(item.url) else {
                        failedCount += 1
                        failedBytes += item.bytes
                        continue
                    }
                    processedIDs.insert(item.id)
                    trashedCount += 1
                    trashedBytes += item.bytes
                } catch {
                    failedCount += 1
                    failedBytes += item.bytes
                }
            }
        }

        return DeepCleanExecution(
            result: DeepCleanPurgeResult(trashedCount: trashedCount, trashedBytes: trashedBytes,
                                         failedCount: failedCount, failedBytes: failedBytes,
                                         permanentlyDeletedCount: permanentlyDeletedCount),
            processedIDs: processedIDs
        )
    }
}
