import AppKit
import Darwin
import Foundation
import SwiftUI

/// Service responsible for disk storage analysis, APFS volume metrics,
/// interactive Space Lens directory exploration, Large & Old Files radar,
/// and deep system / developer cache cleaning.
@Observable
@MainActor
public final class DiskAnalyzerService {
    public static let shared = DiskAnalyzerService(scanOnLaunch: false)

    // APFS Volume Metrics
    public private(set) var totalVolumeBytes: Int64 = 0
    public private(set) var freeVolumeBytes: Int64 = 0
    public private(set) var usedVolumeBytes: Int64 = 0

    // Sectors for APFS visual distribution
    public private(set) var sectors: [StorageSector] = []
    public private(set) var largestItems: [DiskNode] = []

    // Navigation Sidebar Item (CCleaner / CleanMyMac master navigation)
    public var selectedSidebarItem: DiskSidebarItem = .allClean {
        didSet {
            UserDefaults.standard.set(selectedSidebarItem.rawValue, forKey: "diskAnalyzerSidebarItem")
        }
    }

    // Navigation Subtab (backward compatibility)
    public var selectedSubtab: DiskSubtab {
        get {
            switch selectedSidebarItem {
            case .treemap, .spaceLens: return .spaceLens
            case .largeFiles: return .largeFiles
            case .storageOverview: return .overview
            default: return .deepClean
            }
        }
        set {
            switch newValue {
            case .spaceLens: selectedSidebarItem = .treemap
            case .largeFiles: selectedSidebarItem = .largeFiles
            case .deepClean: selectedSidebarItem = .allClean
            case .overview: selectedSidebarItem = .storageOverview
            }
        }
    }

    // Space Lens Directory Explorer
    public var currentDirectoryURL: URL
    public private(set) var currentDirectoryNodes: [DiskNode] = []
    public private(set) var sizingNodeIds: Set<String> = []
    public var spaceLensSortOrder: SpaceLensSortOrder = .sizeDescending
    public var spaceLensViewMode: SpaceLensViewMode = .split
    public private(set) var isScanning: Bool = false

    // Large & Old Files Radar
    public private(set) var largeFiles: [LargeFileItem] = []
    public var largeFileSizeFilter: LargeFileSizeFilter = .all
    public var largeFileKindFilter: LargeFileKind? = nil
    public var largeFileAgeFilter: LargeFileAgeFilter = .all
    public private(set) var isScanningLargeFiles: Bool = false

    // Deep Clean (Mole + CCleaner style)
    public private(set) var deepCleanItems: [DeepCleanItem] = []
    public var selectedDeepCleanGroup: DeepCleanGroup? = nil
    public private(set) var isScanningDeepClean: Bool = false

    // Developer Caches (backward compatibility)
    public private(set) var developerCaches: [DeveloperPurgeItem] = []

    // NVMe SSD SMART Health & External Drives (on-demand only)
    public private(set) var nvmeHealth: NVMeSMARTHealth? = nil
    public private(set) var externalVolumes: [ExternalVolumeInfo] = []
    public private(set) var isRefreshingHardwareStorage: Bool = false
    public private(set) var ejectingVolumeIds: Set<String> = []
    public private(set) var ejectBlockersByVolume: [String: VolumeEjectIssue] = [:]

    public struct VolumeEjectIssue: Sendable, Equatable {
        public let errorDescription: String
        public let blockers: [VolumeBlockerProcess]
        let mountIdentity: VolumeMountIdentity?
    }

    struct DeepCleanPurgeResult: Sendable, Equatable {
        let trashedCount: Int
        let trashedBytes: Int64
        let failedCount: Int
        let failedBytes: Int64
        let permanentlyDeletedCount: Int

        init(trashedCount: Int, trashedBytes: Int64, failedCount: Int = 0, failedBytes: Int64 = 0,
             permanentlyDeletedCount: Int = 0) {
            self.trashedCount = trashedCount
            self.trashedBytes = trashedBytes
            self.failedCount = failedCount
            self.failedBytes = failedBytes
            self.permanentlyDeletedCount = permanentlyDeletedCount
        }
    }

    struct DeepCleanSelectionSnapshot: Sendable {
        struct FileIdentity: Sendable, Equatable {
            let device: UInt64
            let inode: UInt64
            let birthTimeSeconds: Int64
            let birthTimeNanoseconds: Int64
            let mode: UInt16
            let generation: UInt64
        }

        struct TrashChild: Sendable, Equatable {
            let url: URL
            let identity: FileIdentity

            init(url: URL, identity: FileIdentity) {
                self.url = url
                self.identity = identity
            }
        }

        let items: [DeepCleanItem]
        let trashChildren: [TrashChild]?
        let trashRootIdentity: FileIdentity?

        init(items: [DeepCleanItem], trashChildren: [TrashChild]?, trashRootIdentity: FileIdentity? = nil) {
            self.items = items
            self.trashChildren = trashChildren
            self.trashRootIdentity = trashRootIdentity
        }
    }

    struct DeepCleanFileOperations: @unchecked Sendable {
        let fileExists: (URL) -> Bool
        let isDirectory: (URL) -> Bool
        let fileIdentity: (URL) -> DeepCleanSelectionSnapshot.FileIdentity?
        let removeItem: (URL) throws -> Void
        let trashItem: (URL) throws -> Void

        static var live: Self {
            let fm = FileManager.default
            return Self(
                fileExists: { DiskAnalyzerService.liveFileIdentity(at: $0) != nil },
                isDirectory: { url in
                    guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                          values.isDirectory == true else { return false }
                    return values.isSymbolicLink != true
                },
                fileIdentity: { DiskAnalyzerService.liveFileIdentity(at: $0) },
                removeItem: { try fm.removeItem(at: $0) },
                trashItem: { try fm.trashItem(at: $0, resultingItemURL: nil) }
            )
        }
    }

    nonisolated static func liveFileIdentity(at url: URL) -> DeepCleanSelectionSnapshot.FileIdentity? {
        var metadata = stat()
        let succeeded = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return lstat(path, &metadata) == 0
        }
        guard succeeded else { return nil }
        return .init(
            device: UInt64(metadata.st_dev),
            inode: UInt64(metadata.st_ino),
            birthTimeSeconds: Int64(metadata.st_birthtimespec.tv_sec),
            birthTimeNanoseconds: Int64(metadata.st_birthtimespec.tv_nsec),
            mode: UInt16(metadata.st_mode),
            generation: UInt64(metadata.st_gen)
        )
    }

    struct DeepCleanExecution {
        let result: DeepCleanPurgeResult
        let processedIDs: Set<UUID>
    }

    public var selectedSectorId: String? = nil
    public var selectedCategoryFilter: StorageCategory? = nil
    public var feedbackMessage: String? = nil {
        didSet {
            feedbackDismissTask?.cancel()
            guard let msg = feedbackMessage else { return }
            feedbackDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.feedbackMessage == msg else { return }
                withAnimation(UI.Motion.quick) {
                    self.feedbackMessage = nil
                }
            }
        }
    }

    private var scanTask: Task<Void, Never>? = nil
    private var sizingTask: Task<Void, Never>? = nil
    private var largeFilesTask: Task<Void, Never>? = nil
    private var deepCleanTask: Task<Void, Never>? = nil
    private var hardwareStorageTask: Task<Void, Never>? = nil
    private var feedbackDismissTask: Task<Void, Never>? = nil

    nonisolated public static let cacheFileURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Loki", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700
        ])
        return dir.appendingPathComponent("disk_analyzer_cache.json")
    }()

    public private(set) var directorySizeCache: [String: CachedDirSize] = [:]

    public struct CacheData: Codable {
        public let sectors: [StorageSector]
        public let totalVolumeBytes: Int64
        public let freeVolumeBytes: Int64
        public let usedVolumeBytes: Int64
        public let largeFiles: [LargeFileItem]
        public let deepCleanItems: [DeepCleanItem]
        public let homeNodes: [DiskNode]
        public let directorySizeCache: [String: CachedDirSize]

        public init(
            sectors: [StorageSector],
            totalVolumeBytes: Int64,
            freeVolumeBytes: Int64,
            usedVolumeBytes: Int64,
            largeFiles: [LargeFileItem],
            deepCleanItems: [DeepCleanItem],
            homeNodes: [DiskNode],
            directorySizeCache: [String: CachedDirSize]
        ) {
            self.sectors = sectors
            self.totalVolumeBytes = totalVolumeBytes
            self.freeVolumeBytes = freeVolumeBytes
            self.usedVolumeBytes = usedVolumeBytes
            self.largeFiles = largeFiles
            self.deepCleanItems = deepCleanItems
            self.homeNodes = homeNodes
            self.directorySizeCache = directorySizeCache
        }
    }

    public init(scanOnLaunch: Bool = true) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.currentDirectoryURL = home
        if let savedSidebar = UserDefaults.standard.string(forKey: "diskAnalyzerSidebarItem"),
           let item = DiskSidebarItem(rawValue: savedSidebar) {
            self.selectedSidebarItem = (item == .spaceLens) ? .treemap : item
        } else if let saved = UserDefaults.standard.string(forKey: "diskAnalyzerSubtab"),
                  let tab = DiskSubtab(rawValue: saved) {
            self.selectedSubtab = tab
        } else {
            self.selectedSidebarItem = .allClean
        }
        refreshVolumeStats()

        // Load persisted cache immediately (0ms frame-1 UI)
        loadCache()

        // Pre-populate sensible storage sector estimates if cache didn't have them
        if sectors.isEmpty && totalVolumeBytes > 0 {
            self.sectors = Self.estimateStorageSectors(total: totalVolumeBytes, free: freeVolumeBytes)
        }

        // Load initial directory nodes if cache didn't have homeNodes
        if currentDirectoryNodes.isEmpty {
            let initialHomeNodes = Self.scanDirectoryChildren(url: home, cachedSizes: self.directorySizeCache)
            self.currentDirectoryNodes = initialHomeNodes
        }

        if scanOnLaunch {
            refreshAnalysis()
        }
    }

    func prepareForDisplay() {
        guard scanTask == nil else { return }
        refreshAnalysis()
    }

    public func loadCache() {
        let url = Self.cacheFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        guard let cached = try? decoder.decode(CacheData.self, from: data) else { return }
        if !cached.sectors.isEmpty { self.sectors = cached.sectors }
        if cached.totalVolumeBytes > 0 { self.totalVolumeBytes = cached.totalVolumeBytes }
        if cached.freeVolumeBytes > 0 { self.freeVolumeBytes = cached.freeVolumeBytes }
        if cached.usedVolumeBytes > 0 { self.usedVolumeBytes = cached.usedVolumeBytes }
        if !cached.largeFiles.isEmpty { self.largeFiles = cached.largeFiles }
        if !cached.deepCleanItems.isEmpty {
            self.deepCleanItems = cached.deepCleanItems.map { item in
                guard item.group == .trash else { return item }
                var safeItem = item
                safeItem.isSelected = false
                return safeItem
            }
        }
        self.directorySizeCache = cached.directorySizeCache
        for node in cached.homeNodes where node.isDirectory && node.bytes > 0 {
            if self.directorySizeCache[node.id] == nil {
                self.directorySizeCache[node.id] = CachedDirSize(bytes: node.bytes, count: node.childCount)
            }
        }
        if currentDirectoryURL.path == FileManager.default.homeDirectoryForCurrentUser.path {
            self.currentDirectoryNodes = Self.scanDirectoryChildren(url: currentDirectoryURL, cachedSizes: self.directorySizeCache)
        }
        // Reconcile zeroed developer sector from cached deepCleanItems / directorySizeCache
        if let devIdx = self.sectors.firstIndex(where: { $0.category == .developer }),
           self.sectors[devIdx].bytes == 0 {
            let homePath = FileManager.default.homeDirectoryForCurrentUser.path
            let codeBytes = self.directorySizeCache[homePath + "/code"]?.bytes ?? 0
            let cleanDevBytes = self.deepCleanItems
                .filter { $0.group == .developer || $0.group == .packageManagers }
                .reduce(0) { $0 + $1.bytes }
            let reconciledDev = codeBytes + cleanDevBytes
            if reconciledDev > 0 && self.totalVolumeBytes > 0 {
                let totalD = Double(self.totalVolumeBytes)
                self.sectors[devIdx] = StorageSector(
                    category: .developer,
                    bytes: reconciledDev,
                    percentage: Double(reconciledDev) / totalD
                )
                if let sysIdx = self.sectors.firstIndex(where: { $0.category == .systemOther }) {
                    let newSys = max(0, self.sectors[sysIdx].bytes - reconciledDev)
                    self.sectors[sysIdx] = StorageSector(
                        category: .systemOther,
                        bytes: newSys,
                        percentage: Double(newSys) / totalD
                    )
                }
            }
        }
    }

    public func saveCache() {
        let cache = CacheData(
            sectors: self.sectors,
            totalVolumeBytes: self.totalVolumeBytes,
            freeVolumeBytes: self.freeVolumeBytes,
            usedVolumeBytes: self.usedVolumeBytes,
            largeFiles: self.largeFiles,
            deepCleanItems: self.deepCleanItems,
            homeNodes: currentDirectoryURL.path == FileManager.default.homeDirectoryForCurrentUser.path ? self.currentDirectoryNodes : [],
            directorySizeCache: self.directorySizeCache
        )
        let fileURL = Self.cacheFileURL
        Task.detached(priority: .background) {
            guard let data = try? JSONEncoder().encode(cache) else { return }
            do {
                try data.write(to: fileURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                var resourceValues = URLResourceValues()
                resourceValues.isExcludedFromBackup = true
                var mutableURL = fileURL
                try? mutableURL.setResourceValues(resourceValues)
            } catch {
                // Ignore background persistence errors
            }
        }
    }

    // MARK: - Sidebar Metrics

    public func bytes(for item: DiskSidebarItem) -> Int64 {
        switch item {
        case .allClean:
            return deepCleanItems.reduce(0) { $0 + $1.bytes }
        case .developerCaches:
            return deepCleanItems.filter { $0.group == .developer }.reduce(0) { $0 + $1.bytes }
        case .packageManagers:
            return deepCleanItems.filter { $0.group == .packageManagers }.reduce(0) { $0 + $1.bytes }
        case .systemLogs:
            return deepCleanItems.filter { $0.group == .systemAndCaches }.reduce(0) { $0 + $1.bytes }
        case .trash:
            return deepCleanItems.filter { $0.group == .trash }.reduce(0) { $0 + $1.bytes }
        case .largeFiles:
            return largeFiles.reduce(0) { $0 + $1.bytes }
        case .spaceLens, .treemap:
            return currentDirectoryTotalBytes
        case .storageOverview:
            return usedVolumeBytes
        }
    }

    public func itemsCount(for item: DiskSidebarItem) -> Int {
        switch item {
        case .allClean:
            return deepCleanItems.count
        case .developerCaches:
            return deepCleanItems.filter { $0.group == .developer }.count
        case .packageManagers:
            return deepCleanItems.filter { $0.group == .packageManagers }.count
        case .systemLogs:
            return deepCleanItems.filter { $0.group == .systemAndCaches }.count
        case .trash:
            return deepCleanItems.filter { $0.group == .trash }.count
        case .largeFiles:
            return largeFiles.count
        case .spaceLens, .treemap:
            return currentDirectoryTotalItems
        case .storageOverview:
            return sectors.count
        }
    }

    // MARK: - Space Lens Calculations

    public var currentDirectoryTotalBytes: Int64 {
        currentDirectoryNodes.reduce(0) { $0 + $1.bytes }
    }

    public var currentDirectoryTotalItems: Int {
        currentDirectoryNodes.count
    }

    public func applySpaceLensSorting() {
        switch spaceLensSortOrder {
        case .sizeDescending:
            currentDirectoryNodes.sort {
                if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        case .nameAscending:
            currentDirectoryNodes.sort {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        case .childCountDescending:
            currentDirectoryNodes.sort {
                if $0.childCount != $1.childCount { return $0.childCount > $1.childCount }
                return $0.bytes > $1.bytes
            }
        }
    }

    public func navigateTo(url: URL) {
        currentDirectoryURL = url
        let nodes = Self.scanDirectoryChildren(url: url, cachedSizes: self.directorySizeCache)
        self.currentDirectoryNodes = nodes
        applySpaceLensSorting()
        computeDirectorySizesAsynchronously(for: url, initialNodes: nodes)
    }

    public func navigateUp() {
        let parent = currentDirectoryURL.deletingLastPathComponent()
        if parent.path != currentDirectoryURL.path {
            navigateTo(url: parent)
        }
    }

    private func computeDirectorySizesAsynchronously(for url: URL, initialNodes: [DiskNode]) {
        sizingTask?.cancel()
        let cachedSnapshot = self.directorySizeCache
        let dirs = initialNodes.filter(\.isDirectory).sorted { a, b in
            let aCached = cachedSnapshot[a.id] != nil
            let bCached = cachedSnapshot[b.id] != nil
            if aCached != bCached { return !aCached && bCached }
            let aBytes = cachedSnapshot[a.id]?.bytes ?? 0
            let bBytes = cachedSnapshot[b.id]?.bytes ?? 0
            return aBytes < bBytes
        }
        guard !dirs.isEmpty else {
            sizingNodeIds.removeAll()
            return
        }
        sizingNodeIds = Set(dirs.filter { cachedSnapshot[$0.id] == nil }.map(\.id))

        sizingTask = Task.detached(priority: .utility) { [weak self] in
            await withTaskGroup(of: (String, Int64, Int)?.self) { group in
                var iterator = dirs.makeIterator()
                let maxConcurrent = 4

                func spawnNext() -> Bool {
                    guard let nextNode = iterator.next() else { return false }
                    group.addTask {
                        guard !Task.isCancelled else { return nil }
                        let (bytes, count) = AppCleanerService.calculateSize(of: nextNode.url)
                        guard !Task.isCancelled else { return nil }
                        return (nextNode.id, bytes, count)
                    }
                    return true
                }

                for _ in 0..<min(maxConcurrent, dirs.count) {
                    _ = spawnNext()
                }

                while let result = await group.next() {
                    guard !Task.isCancelled else { break }
                    if let (nodeId, bytes, count) = result {
                        await MainActor.run {
                            guard !Task.isCancelled, let self else { return }
                            self.sizingNodeIds.remove(nodeId)
                            self.directorySizeCache[nodeId] = CachedDirSize(bytes: bytes, count: count)
                            guard self.currentDirectoryURL == url else { return }
                            if let idx = self.currentDirectoryNodes.firstIndex(where: { $0.id == nodeId }) {
                                let old = self.currentDirectoryNodes[idx]
                                self.currentDirectoryNodes[idx] = DiskNode(
                                    url: old.url,
                                    name: old.name,
                                    bytes: bytes,
                                    isDirectory: true,
                                    category: old.category,
                                    childCount: count,
                                    relativePercentage: 0,
                                    lastModified: old.lastModified
                                )

                                let total = max(1, self.currentDirectoryNodes.reduce(0) { $0 + $1.bytes })
                                for i in self.currentDirectoryNodes.indices {
                                    self.currentDirectoryNodes[i].relativePercentage = Double(self.currentDirectoryNodes[i].bytes) / Double(total)
                                }

                                self.applySpaceLensSorting()
                                if url.path == FileManager.default.homeDirectoryForCurrentUser.path {
                                    self.largestItems = Array(self.currentDirectoryNodes.prefix(8))
                                }
                            }
                        }
                    }
                    _ = spawnNext()
                }
            }

            await MainActor.run {
                guard !Task.isCancelled else { return }
                self?.sizingNodeIds.removeAll()
                self?.saveCache()
            }
        }
    }

    /// Moves a single node to macOS Trash with safety checks.
    public func trashNode(_ node: DiskNode) async throws {
        let fm = FileManager.default
        guard !Self.isUnsafePath(node.url), fm.fileExists(atPath: node.url.path) else { return }
        do {
            try fm.trashItem(at: node.url, resultingItemURL: nil)
        } catch {
            // Callers ignore the throw; without this a refused move looked like nothing happened.
            self.feedbackMessage = error.localizedDescription
            throw error
        }

        currentDirectoryNodes.removeAll { $0.id == node.id }
        largeFiles.removeAll { $0.url == node.url }
        self.feedbackMessage = "Moved \(node.name) (\(node.formattedSize)) to Trash."
        refreshVolumeStats()
        saveCache()
    }

    // MARK: - Large & Old Files Radar

    public var filteredLargeFiles: [LargeFileItem] {
        largeFiles.filter { item in
            guard largeFileSizeFilter.matches(bytes: item.bytes) else { return false }
            if let kindFilter = largeFileKindFilter, item.kind != kindFilter { return false }
            guard largeFileAgeFilter.matches(date: item.dateModified) else { return false }
            return true
        }
    }

    public var selectedLargeFilesCount: Int {
        filteredLargeFiles.filter(\.isSelected).count
    }

    public var selectedLargeFilesBytes: Int64 {
        filteredLargeFiles.filter(\.isSelected).reduce(0) { $0 + $1.bytes }
    }

    public func toggleLargeFileSelection(id: UUID) {
        if let idx = largeFiles.firstIndex(where: { $0.id == id }) {
            largeFiles[idx].isSelected.toggle()
        }
    }

    public func selectAllLargeFiles(_ isSelected: Bool) {
        let visibleIds = Set(filteredLargeFiles.map(\.id))
        for idx in largeFiles.indices {
            if visibleIds.contains(largeFiles[idx].id) {
                largeFiles[idx].isSelected = isSelected
            }
        }
    }

    public func scanLargeFiles() {
        largeFilesTask?.cancel()
        isScanningLargeFiles = true

        largeFilesTask = Task.detached(priority: .utility) { [weak self] in
            let items = Self.scanLargeFilesOnDisk()
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self else { return }
                self.largeFiles = items
                self.isScanningLargeFiles = false
                self.saveCache()
            }
        }
    }

    struct LargeFileSelection {
        let item: LargeFileItem
        let identity: DeepCleanSelectionSnapshot.FileIdentity?
    }

    func snapshotSelectedLargeFiles() -> [LargeFileSelection] {
        filteredLargeFiles.filter(\.isSelected).map { item in
            LargeFileSelection(item: item, identity: Self.liveFileIdentity(at: item.url))
        }
    }

    func purgeLargeFiles(_ selection: [LargeFileSelection]) {
        guard !selection.isEmpty else { return }

        var count = 0
        var bytes: Int64 = 0
        var unavailable = 0
        var failed = 0
        var processed = Set<UUID>()
        let fm = FileManager.default

        for entry in selection {
            do {
                if try Self.moveConfirmedLargeFile(entry, move: { try fm.trashItem(at: $0, resultingItemURL: nil) }) {
                    count += 1
                    bytes += entry.item.bytes
                } else {
                    unavailable += 1
                }
                processed.insert(entry.item.id)
            } catch {
                failed += 1
            }
        }

        self.largeFiles.removeAll { item in
            processed.contains(item.id) || !fm.fileExists(atPath: item.url.path)
        }

        var messages: [String] = []
        if count > 0 {
            messages.append("Moved \(count) large \(count == 1 ? "file" : "files") (\(AppCleanerProtection.formatBytes(bytes))) to Trash.")
        }
        if unavailable > 0 {
            messages.append("Could not verify \(unavailable) selected \(unavailable == 1 ? "file" : "files"). Scan again to refresh the list.")
        }
        if failed > 0 { messages.append("\(failed) could not be moved.") }
        self.feedbackMessage = messages.joined(separator: " ")
        refreshVolumeStats()
        saveCache()
    }

    nonisolated static func moveConfirmedLargeFile(_ selection: LargeFileSelection, move: (URL) throws -> Void) throws -> Bool {
        let url = selection.item.url
        guard !isUnsafePath(url), let expected = selection.identity, liveFileIdentity(at: url) == expected else { return false }
        try move(url)
        return true
    }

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
        let result = try await purgeDeepClean(items: deepCleanItems.filter(\.isSelected))
        return (result.trashedCount, result.trashedBytes)
    }

    @discardableResult
    func purgeDeepClean(items: [DeepCleanItem]) async throws -> DeepCleanPurgeResult {
        let snapshot = await snapshotDeepCleanSelection(items)
        return try await purgeDeepClean(snapshot: snapshot, operations: .live)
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
    func purgeDeepClean(snapshot: DeepCleanSelectionSnapshot, operations: DeepCleanFileOperations) async throws -> DeepCleanPurgeResult {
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

    // MARK: - Developer Caches Backward Compatibility

    public var reclaimableDeveloperBytes: Int64 {
        developerCaches.filter(\.isSelected).reduce(0) { $0 + $1.bytes }
    }

    public var reclaimableDeveloperCount: Int {
        developerCaches.filter(\.isSelected).count
    }

    public func toggleDeveloperCacheSelection(id: UUID) {
        if let idx = developerCaches.firstIndex(where: { $0.id == id }) {
            developerCaches[idx].isSelected.toggle()
        }
    }

    public func selectAllDeveloperCaches(_ isSelected: Bool) {
        for idx in developerCaches.indices {
            developerCaches[idx].isSelected = isSelected
        }
    }

    @discardableResult
    public func purgeSelectedDeveloperCaches() async throws -> (trashedCount: Int, trashedBytes: Int64) {
        let toPurge = developerCaches.filter(\.isSelected)
        guard !toPurge.isEmpty else { return (0, 0) }

        var count = 0
        var bytes: Int64 = 0
        let fm = FileManager.default

        for item in toPurge {
            guard !Self.isUnsafePath(item.url), fm.fileExists(atPath: item.url.path) else { continue }
            do {
                try fm.trashItem(at: item.url, resultingItemURL: nil)
                count += 1
                bytes += item.bytes
            } catch {
                // Ignore
            }
        }

        self.developerCaches.removeAll { item in
            !fm.fileExists(atPath: item.url.path)
        }

        self.feedbackMessage = "Purged \(count) build caches (\(AppCleanerProtection.formatBytes(bytes))) to Trash."
        refreshVolumeStats()
        return (count, bytes)
    }

    // MARK: - Global Refresh & Volume Stats

    public func refreshVolumeStats() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let (total, free) = Self.readVolumeStatsWithStatfs(path: home.path)
        if total > 0 {
            self.totalVolumeBytes = total
            self.freeVolumeBytes = free
            self.usedVolumeBytes = max(0, total - free)
        }
    }

    public func refreshAnalysis() {
        let shouldSizeDirectory = scanTask == nil || currentDirectoryNodes.isEmpty
        scanTask?.cancel()
        isScanning = true

        refreshVolumeStats()
        if sectors.isEmpty && totalVolumeBytes > 0 {
            self.sectors = Self.estimateStorageSectors(total: totalVolumeBytes, free: freeVolumeBytes)
        }
        if currentDirectoryNodes.isEmpty {
            currentDirectoryNodes = Self.scanDirectoryChildren(url: currentDirectoryURL, cachedSizes: directorySizeCache)
        }
        if shouldSizeDirectory {
            computeDirectorySizesAsynchronously(for: currentDirectoryURL, initialNodes: currentDirectoryNodes)
        }

        let cachedSnapshot = self.directorySizeCache
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let (volumeTotal, volumeFree) = Self.readVolumeStatsWithStatfs(path: FileManager.default.homeDirectoryForCurrentUser.path)
            let (sectors, largest, devCaches) = await Self.performScan(cachedSizes: cachedSnapshot)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self else { return }
                self.totalVolumeBytes = volumeTotal
                self.freeVolumeBytes = volumeFree
                self.usedVolumeBytes = max(0, volumeTotal - volumeFree)
                self.sectors = sectors
                if self.largestItems.isEmpty {
                    self.largestItems = largest
                }
                self.developerCaches = devCaches
                self.isScanning = false
                self.saveCache()
            }
        }

        scanLargeFiles()
        scanDeepClean()
        refreshHardwareStorage()
    }

    // MARK: - SSD Health & External Drive Eject

    public func refreshHardwareStorage() {
        hardwareStorageTask?.cancel()
        isRefreshingHardwareStorage = true

        hardwareStorageTask = Task.detached(priority: .utility) { [weak self] in
            let smart = DiskHealthAndEjectService.readNVMeSMARTHealth()
            let volumes = DiskHealthAndEjectService.scanExternalVolumes()
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard !Task.isCancelled, let self else { return }
                self.nvmeHealth = smart
                self.externalVolumes = volumes
                let liveMounts = Dictionary(uniqueKeysWithValues: volumes.map { ($0.id, $0.mountIdentity) })
                self.ejectBlockersByVolume = self.ejectBlockersByVolume.filter { id, issue in
                    guard let capturedMount = issue.mountIdentity else { return false }
                    return liveMounts[id] == capturedMount
                }
                self.isRefreshingHardwareStorage = false
            }
        }
    }

    public func ejectVolume(_ volume: ExternalVolumeInfo) async {
        guard !ejectingVolumeIds.contains(volume.id) else { return }
        ejectingVolumeIds.insert(volume.id)
        ejectBlockersByVolume.removeValue(forKey: volume.id)

        let result = await DiskHealthAndEjectService.ejectVolume(volume)
        ejectingVolumeIds.remove(volume.id)

        switch result {
        case .ejected:
            ejectBlockersByVolume.removeValue(forKey: volume.id)
            feedbackMessage = "Ejected \(volume.name)."
            refreshHardwareStorage()
        case .blocked(let blockers, let errorDescription):
            ejectBlockersByVolume[volume.id] = VolumeEjectIssue(
                errorDescription: errorDescription,
                blockers: blockers,
                mountIdentity: volume.mountIdentity
            )
        case .failed(let errorDescription):
            ejectBlockersByVolume[volume.id] = VolumeEjectIssue(
                errorDescription: errorDescription,
                blockers: [],
                mountIdentity: volume.mountIdentity
            )
            feedbackMessage = "Couldn't eject \(volume.name): \(errorDescription)"
        }
    }

    public func dismissEjectIssue(for volumeID: String) {
        ejectBlockersByVolume.removeValue(forKey: volumeID)
    }

    public func terminateBlocker(_ blocker: VolumeBlockerProcess, for volume: ExternalVolumeInfo, force: Bool = false) {
        let result = DiskHealthAndEjectService.terminateBlocker(blocker, for: volume, force: force)
        switch result {
        case .refused:
            feedbackMessage = "\(blocker.name) no longer has the same file open on this volume. Refresh and try again."
            return
        case .failed:
            feedbackMessage = "Couldn't send a quit signal to \(blocker.name) (PID \(blocker.pid))."
            return
        case .sent:
            break
        }
        feedbackMessage = force
            ? "Force quit \(blocker.name) (PID \(blocker.pid))."
            : "Quit signal sent to \(blocker.name) (PID \(blocker.pid))."

        // Re-scan blockers briefly after signaling so the UI updates promptly.
        Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            let remaining = DiskHealthAndEjectService.findBlockingProcesses(for: volume)
            await MainActor.run {
                guard let self else { return }
                let liveMount = self.externalVolumes.first(where: { $0.id == volume.id })?.mountIdentity
                if let existing = self.ejectBlockersByVolume[volume.id],
                   existing.mountIdentity == volume.mountIdentity,
                   liveMount == volume.mountIdentity {
                    self.ejectBlockersByVolume[volume.id] = VolumeEjectIssue(
                        errorDescription: remaining.isEmpty
                            ? "Processes cleared. Choose Eject to try again."
                            : existing.errorDescription,
                        blockers: remaining,
                        mountIdentity: existing.mountIdentity
                    )
                }
            }
        }
    }

    // MARK: - Scanning Engine (Nonisolated)

    nonisolated public static func readVolumeStatsWithStatfs(path: String = "/") -> (total: Int64, free: Int64) {
        var stat = statfs()
        if statfs(path, &stat) == 0 {
            let blockSize = Int64(stat.f_bsize)
            let total = Int64(stat.f_blocks) * blockSize
            let free = Int64(stat.f_bavail) * blockSize
            if total > 0 {
                return (total, free)
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let values = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            let total = Int64(values.volumeTotalCapacity ?? 0)
            let free = Int64(values.volumeAvailableCapacityForImportantUsage ?? 0)
            return (total, free)
        }
        return (0, 0)
    }

    nonisolated public static func estimateStorageSectors(total: Int64, free: Int64) -> [StorageSector] {
        guard total > 0 else { return [] }
        let used = max(0, total - free)
        let totalD = Double(total)

        let appsBytes = Int64(Double(used) * 0.30)
        let systemBytes = Int64(Double(used) * 0.35)
        let devBytes = Int64(Double(used) * 0.15)
        let cachesBytes = Int64(Double(used) * 0.10)
        let mediaBytes = max(0, used - (appsBytes + systemBytes + devBytes + cachesBytes))

        return [
            StorageSector(category: .applications, bytes: appsBytes, percentage: Double(appsBytes) / totalD),
            StorageSector(category: .developer, bytes: devBytes, percentage: Double(devBytes) / totalD),
            StorageSector(category: .caches, bytes: cachesBytes, percentage: Double(cachesBytes) / totalD),
            StorageSector(category: .media, bytes: mediaBytes, percentage: Double(mediaBytes) / totalD),
            StorageSector(category: .systemOther, bytes: systemBytes, percentage: Double(systemBytes) / totalD),
            StorageSector(category: .freeSpace, bytes: free, percentage: Double(free) / totalD)
        ]
    }

    nonisolated public static func scanDirectoryChildren(url: URL, cachedSizes: [String: CachedDirSize] = [:]) -> [DiskNode] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey]
        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var nodes: [DiskNode] = []
        for item in contents {
            let values = try? item.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory ?? false
            let cached = cachedSizes[item.path] ?? cachedSizes[item.standardized.path] ?? cachedSizes[item.resolvingSymlinksInPath().path]
            let flatSize = isDir
                ? (cached?.bytes ?? 0)
                : Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? values?.fileSize ?? 0)
            let childCount = isDir
                ? (cached?.count ?? ((try? fm.contentsOfDirectory(atPath: item.path))?.filter { $0 != ".DS_Store" && $0 != ".localized" }.count ?? 0))
                : 1
            let modDate = values?.contentModificationDate

            let cat: StorageCategory
            let lower = item.lastPathComponent.lowercased()
            if lower.contains("developer") || lower.contains("xcode") || lower == "node_modules" || lower == "target" {
                cat = .developer
            } else if lower.contains("cache") || lower.contains("log") {
                cat = .caches
            } else if lower.contains("download") || lower.contains("movie") || lower.contains("music") || lower.contains("picture") {
                cat = .media
            } else if item.pathExtension == "app" {
                cat = .applications
            } else {
                cat = .documents
            }

            nodes.append(DiskNode(
                url: item,
                name: item.lastPathComponent,
                bytes: flatSize,
                isDirectory: isDir,
                category: cat,
                childCount: childCount,
                relativePercentage: 0,
                lastModified: modDate
            ))
        }

        let total = max(1, nodes.reduce(0) { $0 + $1.bytes })
        for i in nodes.indices {
            nodes[i].relativePercentage = Double(nodes[i].bytes) / Double(total)
        }

        return nodes.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    nonisolated private static func scanLargeFilesOnDisk() -> [LargeFileItem] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let searchRoots = [
            home.appendingPathComponent("Downloads", isDirectory: true),
            home.appendingPathComponent("Documents", isDirectory: true),
            home.appendingPathComponent("Desktop", isDirectory: true),
            home.appendingPathComponent("Movies", isDirectory: true),
            home.appendingPathComponent("Music", isDirectory: true),
            home.appendingPathComponent("Pictures", isDirectory: true),
            home.appendingPathComponent(".grok/downloads", isDirectory: true),
            home.appendingPathComponent(".local/bin", isDirectory: true)
        ]

        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey, .contentAccessDateKey, .isDirectoryKey, .isPackageKey]
        var found: [LargeFileItem] = []
        let minBytes: Int64 = 40 * 1024 * 1024 // 40 MB threshold

        for root in searchRoots {
            guard fm.fileExists(atPath: root.path),
                  let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                  ) else { continue }

            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: Set(keys)) else { continue }
                let isDir = values.isDirectory ?? false
                let isPkg = values.isPackage ?? false

                if !isDir || isPkg {
                    let size = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
                    if size >= minBytes {
                        let mod = values.contentModificationDate ?? Date()
                        let acc = values.contentAccessDate
                        found.append(LargeFileItem(
                            url: fileURL,
                            bytes: size,
                            dateModified: mod,
                            dateAccessed: acc,
                            kind: LargeFileKind.kind(for: fileURL)
                        ))
                    }
                }
                if found.count >= 200 { break }
            }
        }

        return found.sorted { $0.bytes > $1.bytes }
    }

    nonisolated private static func scanDeepCleanItemsOnDisk() -> [DeepCleanItem] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let library = home.appendingPathComponent("Library", isDirectory: true)
        var items: [DeepCleanItem] = []

        // 1. Xcode DerivedData
        let derivedData = library.appendingPathComponent("Developer/Xcode/DerivedData", isDirectory: true)
        if fm.fileExists(atPath: derivedData.path) {
            let (size, count) = AppCleanerService.calculateSize(of: derivedData)
            if size > 0 {
                items.append(DeepCleanItem(
                    name: "Xcode DerivedData",
                    group: .developer,
                    url: derivedData,
                    bytes: size,
                    itemCount: count,
                    explanation: "Intermediate build outputs, modules, and indexing cache. Safely regenerates on compile."
                ))
            }
        }

        // 2. Xcode Archives
        let archives = library.appendingPathComponent("Developer/Xcode/Archives", isDirectory: true)
        if fm.fileExists(atPath: archives.path) {
            let (size, count) = AppCleanerService.calculateSize(of: archives)
            if size > 0 {
                items.append(DeepCleanItem(
                    name: "Xcode Archives",
                    group: .developer,
                    url: archives,
                    bytes: size,
                    itemCount: count,
                    explanation: "Past application build release packages."
                ))
            }
        }

        // 3. CoreSimulator Caches
        let simCache = library.appendingPathComponent("Developer/CoreSimulator/Caches", isDirectory: true)
        if fm.fileExists(atPath: simCache.path) {
            let (size, count) = AppCleanerService.calculateSize(of: simCache)
            if size > 0 {
                items.append(DeepCleanItem(
                    name: "Simulator Runtime Caches",
                    group: .developer,
                    url: simCache,
                    bytes: size,
                    itemCount: count,
                    explanation: "iOS/watchOS simulator runtime and image caches."
                ))
            }
        }

        // 4. Project node_modules & target
        let codeRoots = [
            home.appendingPathComponent("code", isDirectory: true),
            home.appendingPathComponent("Projects", isDirectory: true),
            home.appendingPathComponent("Developer", isDirectory: true)
        ]
        for root in codeRoots {
            guard let projects = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for proj in projects.prefix(15) {
                let nm = proj.appendingPathComponent("node_modules", isDirectory: true)
                if fm.fileExists(atPath: nm.path) {
                    let (size, count) = AppCleanerService.calculateSize(of: nm)
                    if size > 10 * 1024 * 1024 {
                        items.append(DeepCleanItem(
                            name: "node_modules (\(proj.lastPathComponent))",
                            group: .developer,
                            url: nm,
                            bytes: size,
                            itemCount: count,
                            explanation: "JavaScript dependencies. Re-downloads with npm install."
                        ))
                    }
                }
                let target = proj.appendingPathComponent("target", isDirectory: true)
                if fm.fileExists(atPath: target.path) {
                    let (size, count) = AppCleanerService.calculateSize(of: target)
                    if size > 10 * 1024 * 1024 {
                        items.append(DeepCleanItem(
                            name: "target/ (\(proj.lastPathComponent))",
                            group: .developer,
                            url: target,
                            bytes: size,
                            itemCount: count,
                            explanation: "Rust build artifacts. Recompiles with cargo build."
                        ))
                    }
                }
            }
        }

        // 5. Package Managers: Homebrew Cache
        let brewCache = library.appendingPathComponent("Caches/Homebrew", isDirectory: true)
        if fm.fileExists(atPath: brewCache.path) {
            let (size, count) = AppCleanerService.calculateSize(of: brewCache)
            if size > 0 {
                items.append(DeepCleanItem(
                    name: "Homebrew Download Cache",
                    group: .packageManagers,
                    url: brewCache,
                    bytes: size,
                    itemCount: count,
                    explanation: "Downloaded bottle tarballs. Safe to clear; Homebrew re-downloads as needed."
                ))
            }
        }

        // 6. Package Managers: npm Cache
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        if fm.fileExists(atPath: npmCache.path) {
            let (size, count) = AppCleanerService.calculateSize(of: npmCache)
            if size > 0 {
                items.append(DeepCleanItem(
                    name: "npm Cache",
                    group: .packageManagers,
                    url: npmCache,
                    bytes: size,
                    itemCount: count,
                    explanation: "Cached npm package tarballs in ~/.npm."
                ))
            }
        }

        // 7. Package Managers: Yarn Cache
        let yarnCache = library.appendingPathComponent("Caches/Yarn", isDirectory: true)
        if fm.fileExists(atPath: yarnCache.path) {
            let (size, count) = AppCleanerService.calculateSize(of: yarnCache)
            if size > 0 {
                items.append(DeepCleanItem(
                    name: "Yarn Cache",
                    group: .packageManagers,
                    url: yarnCache,
                    bytes: size,
                    itemCount: count,
                    explanation: "Cached Yarn package tarballs."
                ))
            }
        }

        // 8. Package Managers: Cargo Cache
        let cargoCache = home.appendingPathComponent(".cargo/registry/cache", isDirectory: true)
        if fm.fileExists(atPath: cargoCache.path) {
            let (size, count) = AppCleanerService.calculateSize(of: cargoCache)
            if size > 0 {
                items.append(DeepCleanItem(
                    name: "Cargo Registry Cache",
                    group: .packageManagers,
                    url: cargoCache,
                    bytes: size,
                    itemCount: count,
                    explanation: "Downloaded crates.io crate archives in ~/.cargo."
                ))
            }
        }

        // 9. System Logs & Crash Reports
        let diagReports = library.appendingPathComponent("Logs/DiagnosticReports", isDirectory: true)
        if fm.fileExists(atPath: diagReports.path) {
            let (size, count) = AppCleanerService.calculateSize(of: diagReports)
            if size > 0 {
                items.append(DeepCleanItem(
                    name: "Crash Logs & Diagnostic Reports",
                    group: .systemAndCaches,
                    url: diagReports,
                    bytes: size,
                    itemCount: count,
                    explanation: "Historical application crash reports and system diagnostic logs."
                ))
            }
        }

        // 10. macOS Trash
        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        if fm.fileExists(atPath: trash.path) {
            let (size, count) = AppCleanerService.calculateSize(of: trash)
            if size > 0 {
                items.append(DeepCleanItem(
                    name: "macOS Trash",
                    group: .trash,
                    url: trash,
                    bytes: size,
                    itemCount: count,
                    explanation: "Files currently sitting in the Trash bin.",
                    isSelected: false
                ))
            }
        }

        return items.sorted { $0.bytes > $1.bytes }
    }

    nonisolated private static func performScan(cachedSizes: [String: CachedDirSize] = [:]) async -> (
        sectors: [StorageSector],
        largest: [DiskNode],
        developerCaches: [DeveloperPurgeItem]
    ) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let library = home.appendingPathComponent("Library", isDirectory: true)

        func sizeFor(_ url: URL) -> Int64 {
            if let cached = cachedSizes[url.path] ?? cachedSizes[url.standardized.path], cached.bytes > 0 {
                return cached.bytes
            }
            return AppCleanerService.calculateSize(of: url).bytes
        }

        var devCaches: [DeveloperPurgeItem] = []

        let derivedDataURL = library.appendingPathComponent("Developer/Xcode/DerivedData", isDirectory: true)
        if fm.fileExists(atPath: derivedDataURL.path) {
            let size = sizeFor(derivedDataURL)
            if size > 0 {
                devCaches.append(DeveloperPurgeItem(type: .derivedData, url: derivedDataURL, bytes: size))
            }
        }

        let archivesURL = library.appendingPathComponent("Developer/Xcode/Archives", isDirectory: true)
        if fm.fileExists(atPath: archivesURL.path) {
            let size = sizeFor(archivesURL)
            if size > 0 {
                devCaches.append(DeveloperPurgeItem(type: .xcodeArchives, url: archivesURL, bytes: size))
            }
        }

        let (volumeTotal, volumeFree) = readVolumeStatsWithStatfs(path: home.path)
        let volumeUsed = max(0, volumeTotal - volumeFree)

        let appDirs = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        var appsBytes: Int64 = 0
        for dir in appDirs {
            appsBytes += sizeFor(dir)
        }

        let devDirs = [
            library.appendingPathComponent("Developer", isDirectory: true),
            home.appendingPathComponent("code", isDirectory: true),
            home.appendingPathComponent(".npm", isDirectory: true),
            home.appendingPathComponent(".cargo", isDirectory: true)
        ]
        var measuredDevBytes: Int64 = 0
        for dir in devDirs where fm.fileExists(atPath: dir.path) {
            measuredDevBytes += sizeFor(dir)
        }
        let devBytes = max(devCaches.reduce(0) { $0 + $1.bytes }, measuredDevBytes)
        let cachesURL = library.appendingPathComponent("Caches", isDirectory: true)
        let cachesBytes = sizeFor(cachesURL)

        let downloadsURL = home.appendingPathComponent("Downloads", isDirectory: true)
        let downloadsBytes = sizeFor(downloadsURL)

        let otherBytes = max(0, volumeUsed - (appsBytes + devBytes + cachesBytes + downloadsBytes))

        var sectors: [StorageSector] = []
        let total = Double(max(1, volumeTotal))

        sectors.append(StorageSector(category: .applications, bytes: appsBytes, percentage: Double(appsBytes) / total))
        sectors.append(StorageSector(category: .developer, bytes: devBytes, percentage: Double(devBytes) / total))
        sectors.append(StorageSector(category: .caches, bytes: cachesBytes, percentage: Double(cachesBytes) / total))
        sectors.append(StorageSector(category: .media, bytes: downloadsBytes, percentage: Double(downloadsBytes) / total))
        sectors.append(StorageSector(category: .systemOther, bytes: otherBytes, percentage: Double(otherBytes) / total))
        sectors.append(StorageSector(category: .freeSpace, bytes: volumeFree, percentage: Double(volumeFree) / total))

        let homeNodes = scanDirectoryChildren(url: home, cachedSizes: cachedSizes)
        let largest = Array(homeNodes.prefix(8))

        return (sectors, largest, devCaches)
    }

    /// Pure safety check guarding against deleting system roots, whole home directories, or protected paths.
    nonisolated public static func isUnsafePath(_ url: URL) -> Bool {
        let path = url.standardized.path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardized.path

        if path == "/" || path == home || path == "/Users" {
            return true
        }

        let protectedSystemRoots = [
            "/System", "/usr", "/bin", "/sbin", "/private/var", "/private/etc", "/Applications"
        ]
        for root in protectedSystemRoots {
            if path == root || path.hasPrefix(root + "/") && !path.contains("/Applications/") {
                return true
            }
        }

        let userProtectedRoots = [
            home + "/Library",
            home + "/Desktop",
            home + "/Documents",
            home + "/Downloads",
            home + "/Movies",
            home + "/Music",
            home + "/Pictures"
        ]
        if userProtectedRoots.contains(path) {
            return true
        }

        return false
    }
}
