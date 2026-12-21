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
    public internal(set) var deepCleanItems: [DeepCleanItem] = []
    public var selectedDeepCleanGroup: DeepCleanGroup? = nil
    public internal(set) var isScanningDeepClean: Bool = false

    // Developer Caches (backward compatibility)
    public internal(set) var developerCaches: [DeveloperPurgeItem] = []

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
            feedbackDismissTask = FeedbackMessage.clearLater(feedbackMessage, replacing: feedbackDismissTask) { [weak self] shown in
                if self?.feedbackMessage == shown { self?.feedbackMessage = nil }
            }
        }
    }

    private var scanTask: Task<Void, Never>? = nil
    private var sizingTask: Task<Void, Never>? = nil
    private var largeFilesTask: Task<Void, Never>? = nil
    var deepCleanTask: Task<Void, Never>? = nil
    private var hardwareStorageTask: Task<Void, Never>? = nil
    private var feedbackDismissTask: Task<Void, Never>? = nil

    nonisolated public static let cacheFileURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Loki", isDirectory: true)
        PrivateFile.makeDirectory(dir)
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
            PrivateFile.write(data, to: fileURL)       // a cache: a failed write is logged, the scan runs again next time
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

}
