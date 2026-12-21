import AppKit
import Darwin
import Foundation
import SwiftUI

extension DiskAnalyzerService {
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

    nonisolated static func scanLargeFilesOnDisk() -> [LargeFileItem] {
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

    nonisolated static func scanDeepCleanItemsOnDisk() -> [DeepCleanItem] {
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

    nonisolated static func performScan(cachedSizes: [String: CachedDirSize] = [:]) async -> (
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
