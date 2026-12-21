import AppKit
import Darwin
import Foundation
import SwiftUI

extension AppCleanerService {
    // MARK: - Background Scanning

    nonisolated static func discoverAndScanApps() async -> [ScannedApp] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        let candidateDirs: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/Library/Apple/System/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true)
        ]

        var discoveredURLs: [URL] = []
        var installedBundleIds = Set<String>()
        var installedNames = Set<String>()

        let subBundleDirs = ["Contents/PlugIns", "Contents/Library/LoginItems", "Contents/XPCServices"]

        for dir in candidateDirs {
            guard let contents = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in contents where url.pathExtension == "app" {
                discoveredURLs.append(url)
                let name = url.deletingPathExtension().lastPathComponent.lowercased()
                installedNames.insert(name)
                if let b = Bundle(url: url) {
                    if let bid = b.bundleIdentifier {
                        let lowerBid = bid.lowercased()
                        installedBundleIds.insert(lowerBid)
                        let bidParts = lowerBid.split(separator: ".")
                        if bidParts.count >= 3 {
                            installedNames.insert(String(bidParts[1]))
                        }
                    }
                    if let disp = b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String {
                        installedNames.insert(disp.lowercased())
                    }
                    if let bname = b.object(forInfoDictionaryKey: "CFBundleName") as? String {
                        installedNames.insert(bname.lowercased())
                    }
                }
                // Register embedded PlugIns (.appex), LoginItems (.app), and XPCServices (.xpc)
                for subRel in subBundleDirs {
                    let subDir = url.appendingPathComponent(subRel, isDirectory: true)
                    guard let subEntries = try? fm.contentsOfDirectory(at: subDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                    for subURL in subEntries {
                        if let sb = Bundle(url: subURL), let sbid = sb.bundleIdentifier {
                            installedBundleIds.insert(sbid.lowercased())
                        }
                    }
                }
            }
        }

        // Add running regular apps
        let runningApps = await MainActor.run {
            NSWorkspace.shared.runningApplications
        }
        for running in runningApps where running.activationPolicy == .regular {
            if let url = running.bundleURL, !discoveredURLs.contains(url) {
                discoveredURLs.append(url)
            }
            if let bid = running.bundleIdentifier { installedBundleIds.insert(bid.lowercased()) }
            if let n = running.localizedName { installedNames.insert(n.lowercased()) }
        }

        var scanned: [ScannedApp] = []
        for url in discoveredURLs {
            if let app = scanApp(bundleURL: url) {
                scanned.append(app)
            }
        }

        // Also scan orphaned leftovers from previously deleted applications
        let orphaned = discoverOrphanedLeftovers(
            installedBundleIds: installedBundleIds,
            installedNames: installedNames
        )
        scanned.append(contentsOf: orphaned)

        return scanned.sorted { $0.totalBytes > $1.totalBytes }
    }

    /// Scans standard user Library folders for orphaned leftovers of previously deleted apps.
    nonisolated private static func discoverOrphanedLeftovers(
        installedBundleIds: Set<String>,
        installedNames: Set<String>
    ) -> [ScannedApp] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let library = home.appendingPathComponent("Library", isDirectory: true)

        let targetFolders: [(URL, ResidualCategory)] = [
            (library.appendingPathComponent("Application Support", isDirectory: true), .applicationSupport),
            (library.appendingPathComponent("Caches", isDirectory: true), .caches),
            (library.appendingPathComponent("Containers", isDirectory: true), .containers),
            (library.appendingPathComponent("Group Containers", isDirectory: true), .groupContainers),
            (library.appendingPathComponent("WebKit", isDirectory: true), .webKit),
            (library.appendingPathComponent("HTTPStorages", isDirectory: true), .webKit),
            (library.appendingPathComponent("LaunchAgents", isDirectory: true), .launchAgents),
            (library.appendingPathComponent("Logs", isDirectory: true), .logs),
            (library.appendingPathComponent("Preferences", isDirectory: true), .preferences),
            (library.appendingPathComponent("Saved Application State", isDirectory: true), .savedState)
        ]

        let disallowedExtensions: Set<String> = [
            "store", "store-wal", "store-shm", "db", "sqlite", "sqlite-wal", "sqlite-shm",
            "log", "txt", "json", "dat", "lock", "data", "ds_store"
        ]

        var clusters: [String: [ResidualItem]] = [:]

        for (folder, category) in targetFolders {
            guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for entry in entries {
                var name = entry.lastPathComponent
                if name.hasPrefix(".") { continue }
                if disallowedExtensions.contains(entry.pathExtension.lowercased()) { continue }

                if name.hasSuffix(".plist") { name = String(name.dropLast(6)) }
                if name.hasSuffix(".savedState") { name = String(name.dropLast(11)) }

                let lower = name.lowercased()
                if AppCleanerProtection.isProtectedBundleId(lower) || AppCleanerProtection.isProtectedPath(entry) {
                    continue
                }

                // Skip TCC-protected sandbox containers that cannot be read or modified without Full Disk Access
                if category == .containers {
                    let dataLibPath = entry.appendingPathComponent("Data/Library", isDirectory: true).path
                    if fm.fileExists(atPath: dataLibPath) && !fm.isReadableFile(atPath: dataLibPath) {
                        continue
                    }
                }

                let isBrokenAgent = (category == .launchAgents && AppCleanerProtection.isBrokenLaunchAgent(at: entry))

                // Normalize name without group. prefix or 10-char Team ID prefix
                var lookupName = lower
                if lookupName.hasPrefix("group.") {
                    lookupName = String(lookupName.dropFirst(6))
                } else if let dotIdx = lookupName.firstIndex(of: "."), lookupName.distance(from: lookupName.startIndex, to: dotIdx) == 10 {
                    lookupName = String(lookupName[lookupName.index(after: dotIdx)...])
                }

                // If it doesn't contain a dot and is not a broken launch agent, it's not a reverse-DNS app bundle
                if !lookupName.contains(".") && !isBrokenAgent {
                    continue
                }

                // Skip if this matches an installed app or any extension/helper of an installed app
                if !isBrokenAgent {
                    if installedBundleIds.contains(lookupName) || installedNames.contains(lookupName) {
                        continue
                    }
                    if installedBundleIds.contains(where: { lookupName.hasPrefix($0 + ".") || $0.hasPrefix(lookupName + ".") }) {
                        continue
                    }
                }

                // Verify with macOS LaunchServices
                if !isBrokenAgent && NSWorkspace.shared.urlForApplication(withBundleIdentifier: lookupName) != nil {
                    continue
                }

                // If reverse-DNS format, ensure parent vendor or product component isn't an installed app
                if !isBrokenAgent && lookupName.contains(".") {
                    let parts = lookupName.split(separator: ".")
                    if parts.count >= 3 {
                        let parentId = "\(parts[0]).\(parts[1]).\(parts[2])"
                        if installedBundleIds.contains(parentId) || NSWorkspace.shared.urlForApplication(withBundleIdentifier: parentId) != nil {
                            continue
                        }
                    }
                    if parts.contains(where: { installedNames.contains(String($0)) }) {
                        continue
                    }
                }

                let (size, count) = calculateSize(of: entry)
                // Skip empty 0-byte folders or empty sandbox container skeletons
                guard size > 0 || isBrokenAgent else { continue }

                let residual = ResidualItem(
                    url: entry,
                    category: category,
                    bytes: size,
                    itemCount: count,
                    isSelected: true
                )

                // Cluster by app bundle identifier or vendor
                let clusterKey: String
                let parts = lookupName.split(separator: ".")
                if parts.count >= 3 && ["com", "org", "net", "io", "app", "xyz", "ai", "co", "me"].contains(parts[0]) {
                    clusterKey = "\(parts[0]).\(parts[1]).\(parts[2])"
                } else if parts.count == 2 && ["com", "org", "net", "io", "app", "xyz", "ai", "co", "me"].contains(parts[0]) {
                    clusterKey = "\(parts[0]).\(parts[1])"
                } else {
                    clusterKey = lookupName
                }

                clusters[clusterKey, default: []].append(residual)
            }
        }

        var orphanedApps: [ScannedApp] = []
        for (clusterId, items) in clusters {
            let totalBytes = items.reduce(0) { $0 + $1.bytes }
            // Only include clusters with data or launch agents
            guard totalBytes > 0 || items.contains(where: { $0.category == .launchAgents }) else { continue }

            let displayName = AppCleanerProtection.displayName(forIdentifier: clusterId)
            orphanedApps.append(ScannedApp(
                id: clusterId,
                name: displayName,
                version: "Deleted",
                bundleURL: nil,
                kind: .orphaned,
                residuals: items
            ))
        }

        return orphanedApps
    }

    /// Scans a single `.app` bundle and checks standard residue locations.
    nonisolated public static func scanApp(bundleURL: URL) -> ScannedApp? {
        // `Bundle(url:)` can keep serving the old Info.plist after an update
        // replaces the app at the same path.
        guard let info = CFBundleCopyInfoDictionaryForURL(bundleURL as CFURL) as? [String: Any],
              let bundleId = info["CFBundleIdentifier"] as? String,
              !bundleId.isEmpty else { return nil }

        // Skip protected apps
        guard !AppCleanerProtection.isProtectedBundleId(bundleId) else { return nil }

        let localized = Bundle(url: bundleURL)?.localizedInfoDictionary
        let displayName = (localized?["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleDisplayName"] as? String)
            ?? (localized?["CFBundleName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? bundleURL.deletingPathExtension().lastPathComponent
        let version = (info["CFBundleShortVersionString"] as? String)
            ?? (info["CFBundleVersion"] as? String)
            ?? "1.0"

        let fm = FileManager.default
        var residuals: [ResidualItem] = []

        // 1. The .app bundle itself
        if fm.fileExists(atPath: bundleURL.path) && !AppCleanerProtection.isProtectedPath(bundleURL) {
            let (appSize, count) = calculateSize(of: bundleURL)
            residuals.append(ResidualItem(
                url: bundleURL,
                category: .application,
                bytes: appSize,
                itemCount: count,
                isSelected: false
            ))
        }

        // 2. Candidate residual locations
        let candidates = AppCleanerProtection.candidateLocations(forBundleId: bundleId, name: displayName)
        var seenPaths: Set<String> = [bundleURL.path]

        for (url, category) in candidates {
            let path = url.path
            guard !seenPaths.contains(path) else { continue }
            seenPaths.insert(path)

            guard fm.fileExists(atPath: path),
                  !AppCleanerProtection.isProtectedPath(url) else { continue }

            let (size, count) = calculateSize(of: url)
            // Skip 0-byte empty sandbox container skeletons
            if (category == .containers || category == .groupContainers) && size == 0 {
                continue
            }
            residuals.append(ResidualItem(
                url: url,
                category: category,
                bytes: size,
                itemCount: count,
                isSelected: false
            ))
        }

        return ScannedApp(
            id: bundleId,
            name: displayName,
            version: version,
            bundleURL: bundleURL,
            residuals: residuals
        )
    }

    /// Computes the disk usage and file count of a file or directory recursively using fast POSIX `fts`.
    nonisolated public static func calculateSize(of url: URL) -> (bytes: Int64, count: Int) {
        let path = url.path
        var st = stat()
        guard lstat(path, &st) == 0 else { return (0, 0) }

        if (st.st_mode & S_IFMT) != S_IFDIR {
            let blocksBytes = Int64(st.st_blocks) * 512
            let sizeBytes = Int64(st.st_size)
            return (blocksBytes > 0 ? blocksBytes : sizeBytes, 1)
        }

        var totalBytes: Int64 = 0
        var fileCount = 0

        let cPath = strdup(path)
        defer { free(cPath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [cPath, nil]

        guard let fts = paths.withUnsafeMutableBufferPointer({ buf in
            fts_open(buf.baseAddress, FTS_PHYSICAL | FTS_NOCHDIR, nil)
        }) else {
            return (0, 0)
        }
        defer { fts_close(fts) }

        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            if info == FTS_F {
                let nameLen = Int(ent.pointee.fts_namelen)
                let pathLen = Int(ent.pointee.fts_pathlen)
                if let ftsPath = ent.pointee.fts_path, pathLen >= nameLen {
                    let namePtr = ftsPath.advanced(by: pathLen - nameLen)
                    if (nameLen == 9 && strncmp(namePtr, ".DS_Store", 9) == 0) ||
                       (nameLen == 10 && strncmp(namePtr, ".localized", 10) == 0) ||
                       (nameLen == 19 && strncmp(namePtr, ".CFUserTextEncoding", 19) == 0) ||
                       (nameLen == 43 && strncmp(namePtr, ".com.apple.containermanagerd.metadata.plist", 43) == 0) {
                        continue
                    }
                }
                if let statp = ent.pointee.fts_statp {
                    let blocksBytes = Int64(statp.pointee.st_blocks) * 512
                    let sizeBytes = Int64(statp.pointee.st_size)
                    totalBytes += blocksBytes > 0 ? blocksBytes : sizeBytes
                    fileCount += 1
                }
            }
        }

        return (totalBytes, fileCount)
    }
}
