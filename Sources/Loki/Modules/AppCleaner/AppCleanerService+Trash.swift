import AppKit
import Darwin
import Foundation
import SwiftUI

extension AppCleanerService {
    static func quitForCleanup(requestTermination: () -> Bool, hasTerminated: () -> Bool,
                               wait: () async -> Void = { try? await Task.sleep(for: .milliseconds(100)) },
                               attempts: Int = 50) async -> Bool {
        if hasTerminated() { return true }
        guard !Task.isCancelled, requestTermination() else { return false }
        for _ in 0..<attempts {
            guard !Task.isCancelled else { return false }
            if hasTerminated() { return true }
            await wait()
        }
        return hasTerminated()
    }

    static func closeAppsForCleanup(bundleId: String) async -> Bool {
        let id = bundleId.lowercased()
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        var quietUntil = clock.now

        while clock.now < deadline, !Task.isCancelled {
            let running = NSWorkspace.shared.runningApplications.first {
                guard !$0.isTerminated, let bid = $0.bundleIdentifier?.lowercased() else { return false }
                return bid == id || bid.hasPrefix("\(id).")
            }
            if let running {
                guard await quitForCleanup(requestTermination: { running.terminate() },
                                            hasTerminated: { running.isTerminated }) else { return false }
                // An updater can replace and relaunch the app shortly after it exits.
                quietUntil = clock.now + .seconds(3)
            } else {
                if clock.now >= quietUntil { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        return false
    }

    @discardableResult
    func trashItems(for app: ScannedApp) async -> (trashedCount: Int, trashedBytes: Int64, remainingResiduals: [ResidualItem]) {
        guard app.residuals.contains(where: \.isSelected) else { return (0, 0, app.residuals) }
        self.needsAppManagementPermission = false
        let changedItems: @Sendable () -> [ResidualItem] = {
            app.residuals.filter {
                $0.isSelected && FileManager.default.fileExists(atPath: $0.url.path) && !$0.stillRefersToScannedFile()
            }
        }
        let changedBeforeQuit = await Task.detached(priority: .utility, operation: changedItems).value
        if !changedBeforeQuit.isEmpty {
            trashErrorMessage = "A selected file changed since the scan. Refresh App Manager and review the item before trying again."
            return (0, 0, app.residuals)
        }
        guard await quitAppsForCleanup(app.id), !Task.isCancelled else {
            trashErrorMessage = "Quit \(app.name) and try again. No files were moved."
            return (0, 0, app.residuals)
        }

        // Finder, administrator prompts, launchctl, and directory walks may
        // block. Waiting for this worker leaves the main actor responsive.
        let work = trashOnDisk
        let result = await Task.detached(priority: .userInitiated) { () -> DiskTrashResult in
            let changedAfterQuit = changedItems()
            guard changedAfterQuit.isEmpty else {
                return (0, 0, app.residuals, [], .staleItems(changedAfterQuit, failure: nil))
            }
            return work(app)
        }.value
        if !result.failedItems.isEmpty {
            let hasAppBundle = result.failedItems.contains { $0.category == .application || $0.url.pathExtension == "app" }
            if hasAppBundle {
                self.needsAppManagementPermission = true
                let appTitle = result.failedItems.first(where: { $0.category == .application })?.displayName ?? app.name
                if case let .failure(errText) = result.error, errText.lowercased().contains("user canceled") {
                    self.trashErrorMessage = "Uninstalling \(appTitle) was cancelled because administrator authentication was declined."
                } else {
                    self.trashErrorMessage = "macOS blocked moving \(appTitle) to Trash. Allow Loki under System Settings › Privacy & Security › App Management, then try again."
                }
            } else {
                self.trashErrorMessage = "macOS blocked moving \(result.failedItems[0].displayName) to Trash (protected by macOS Sandbox / Full Disk Access)."
            }
        }
        if case let .staleItems(staleItems, _) = result.error, !staleItems.isEmpty {
            let otherFailure = result.failedItems.isEmpty ? "" : " Other selected items may also need permission to move."
            self.trashErrorMessage = "A selected file changed since the scan. Refresh App Manager and review the item before trying again.\(otherFailure)"
        }
        return (result.trashedCount, result.trashedBytes, result.remainingResiduals)
    }

    nonisolated static func trashItemsOnDisk(for app: ScannedApp,
                                             moveItem: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> DiskTrashResult {
        let itemsToTrash = app.residuals.filter(\.isSelected)
        var trashedCount = 0
        var trashedBytes: Int64 = 0
        var remainingResiduals = app.residuals.filter { !$0.isSelected }
        var needsPrivilegedTrash: [ResidualItem] = []
        var failedItems: [ResidualItem] = []
        var errorText: String?
        var staleItems: [ResidualItem] = []
        let fm = FileManager.default

        for item in itemsToTrash {
            if AppCleanerProtection.isProtectedPath(item.url) {
                remainingResiduals.append(item)
                continue
            }
            // The app or another cleanup may have removed the item since the scan.
            guard fm.fileExists(atPath: item.url.path) else { continue }
            guard item.stillRefersToScannedFile() else {
                remainingResiduals.append(item)
                staleItems.append(item)
                continue
            }

            // Unload LaunchAgent daemon before moving plist to trash
            if item.category == .launchAgents {
                AppCleanerProtection.unloadLaunchAgent(at: item.url)
            }

            do {
                try moveItem(item.url)
                trashedCount += 1
                trashedBytes += item.bytes
            } catch {
                // Fallback 1: macOS containermanagerd blocks unlinking outer ~/Library/Containers/<id> skeletons.
                // Clean real non-symlink user files inside <container>/Data/ instead.
                if item.category == .containers || item.url.path.contains("/Library/Containers/") {
                    guard item.stillRefersToScannedFile() else {
                        remainingResiduals.append(item)
                        staleItems.append(item)
                        continue
                    }
                    _ = Self.cleanSandboxContainerData(at: item.url)
                    let remainingSize = Self.calculateSize(of: item.url).bytes
                    if remainingSize == 0 {
                        trashedCount += 1
                        trashedBytes += item.bytes
                        continue
                    }
                }

                // Fallback 2: Root-owned / App Store .app bundles (e.g. /Applications/HP.app owned by root:wheel)
                needsPrivilegedTrash.append(item)
            }
        }

        if !needsPrivilegedTrash.isEmpty {
            let privilegedResult = Self.moveItemsToTrashWithAdminPrivileges(needsPrivilegedTrash)
            errorText = privilegedResult.errorText
            for item in privilegedResult.staleItems {
                if fm.fileExists(atPath: item.url.path) { remainingResiduals.append(item) }
                staleItems.append(item)
            }
            for item in needsPrivilegedTrash {
                if privilegedResult.staleItems.contains(where: { $0.id == item.id }) { continue }
                if !fm.fileExists(atPath: item.url.path) {
                    trashedCount += 1
                    trashedBytes += item.bytes
                } else {
                    remainingResiduals.append(item)
                    failedItems.append(item)
                }
            }
        }

        let diskError: AppCleanerDiskTrashError?
        if !staleItems.isEmpty {
            diskError = .staleItems(staleItems, failure: errorText)
        } else {
            diskError = errorText.map(AppCleanerDiskTrashError.failure)
        }
        return (trashedCount, trashedBytes, remainingResiduals, failedItems, diskError)
    }

    /// Cleans real (non-symlink) user data inside a `~/Library/Containers/<id>/Data` folder
    /// when `containermanagerd` blocks removing the outer container directory itself.
    nonisolated private static func cleanSandboxContainerData(at containerURL: URL) -> Int {
        let fm = FileManager.default
        let dataURL = containerURL.appendingPathComponent("Data", isDirectory: true)
        guard fm.fileExists(atPath: dataURL.path) else { return 0 }

        var cleaned = 0
        let skipNames: Set<String> = [
            ".com.apple.containermanagerd.metadata.plist",
            ".CFUserTextEncoding",
            ".DS_Store",
            ".localized",
            "Keychains"
        ]

        func cleanChildren(in dir: URL) {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
                options: []
            ) else { return }

            for child in items {
                let name = child.lastPathComponent
                if skipNames.contains(name) { continue }
                let vals = try? child.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                if vals?.isSymbolicLink == true { continue }

                if vals?.isDirectory == true {
                    let (bytes, _) = calculateSize(of: child)
                    if bytes == 0 { continue }
                }

                if (try? fm.trashItem(at: child, resultingItemURL: nil)) != nil {
                    cleaned += 1
                } else if vals?.isDirectory == true {
                    cleanChildren(in: child)
                }
            }
        }

        cleanChildren(in: dataURL)
        return cleaned
    }

    /// Moves root-owned items (such as Mac App Store apps in `/Applications` owned by `root:wheel`)
    /// into the current user's `~/.Trash` using Finder or native macOS Administrator authentication.
    nonisolated private static func moveItemsToTrashWithAdminPrivileges(_ items: [ResidualItem]) -> (errorText: String?, staleItems: [ResidualItem]) {
        let fm = FileManager.default
        let trashDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
        let uid = getuid()
        let gid = getgid()

        // First try Finder AppleEvent (works without shell elevation if Finder has permission)
        var staleItems: [ResidualItem] = []
        for item in items {
            guard item.stillRefersToScannedFile() else {
                staleItems.append(item)
                continue
            }
            let escapedPath = item.url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            let finderProc = Process()
            finderProc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            finderProc.arguments = ["-e", "tell application \"Finder\" to delete (POSIX file \"\(escapedPath)\" as alias)"]
            finderProc.runToExit()
        }

        let existing = items.filter { fm.fileExists(atPath: $0.url.path) }
        let remaining = existing.filter { $0.stillRefersToScannedFile() }
        let changed = existing.filter { !$0.stillRefersToScannedFile() }
        staleItems.append(contentsOf: changed.filter { changedItem in
            !staleItems.contains(where: { $0.id == changedItem.id })
        })
        guard !remaining.isEmpty else { return (nil, staleItems) }

        // Build shell commands to move remaining root-owned items into ~/.Trash and chown to current user
        var commands: [String] = []
        let stamp = Int(Date().timeIntervalSince1970)
        for item in remaining {
            guard !AppCleanerProtection.isProtectedPath(item.url) else { continue }
            let src = item.url.path.replacingOccurrences(of: "'", with: "'\\''")
            var destURL = trashDir.appendingPathComponent(item.url.lastPathComponent)
            if fm.fileExists(atPath: destURL.path) {
                let base = destURL.deletingPathExtension().lastPathComponent
                let ext = destURL.pathExtension
                let newName = ext.isEmpty ? "\(base)-\(stamp)" : "\(base)-\(stamp).\(ext)"
                destURL = trashDir.appendingPathComponent(newName)
            }
            let dst = destURL.path.replacingOccurrences(of: "'", with: "'\\''")
            guard let device = item.fileDevice, let inode = item.fileInode else {
                staleItems.append(item)
                continue
            }
            let expectedIdentity = "\(device):\(inode)"
            commands.append("if [ \"$(/usr/bin/stat -f '%d:%i' '\(src)' 2>/dev/null)\" = '\(expectedIdentity)' ]; then /bin/mv -f '\(src)' '\(dst)' && /usr/sbin/chown -R \(uid):\(gid) '\(dst)'; else echo 'LOKI_STALE_ITEM:\(item.id.uuidString)' >&2; exit 23; fi")
        }

        guard !commands.isEmpty else { return (nil, staleItems) }
        let fullShell = commands.joined(separator: " && ")
        let appleScriptEscaped = fullShell
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let proc = Process()
        let errPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", "do shell script \"\(appleScriptEscaped)\" with administrator privileges"]
        proc.standardError = errPipe
        guard proc.runToExit() else { return ("macOS couldn’t ask for an administrator password.", staleItems) }

        if proc.terminationStatus != 0 {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errorText = String(data: data, encoding: .utf8)
            let changedAfterAuthorization = items.filter { errorText?.contains("LOKI_STALE_ITEM:\($0.id.uuidString)") == true }
            staleItems.append(contentsOf: changedAfterAuthorization.filter { changed in
                !staleItems.contains(where: { $0.id == changed.id })
            })
            return (changedAfterAuthorization.isEmpty ? errorText : nil, staleItems)
        }
        return (nil, staleItems)
    }

    private func beginTrashing() -> Bool {
        guard !isTrashing else {
            trashErrorMessage = "An app cleanup is already running."
            return false
        }
        isTrashing = true
        trashedFeedbackMessage = nil
        trashErrorMessage = nil
        return true
    }

    /// A scan can finish while disk work is in flight. Resolve the app again and
    /// keep newly discovered paths rather than applying a stale array index.
    private func updateResiduals(_ remaining: [ResidualItem], after app: ScannedApp) -> Int? {
        guard let index = apps.firstIndex(where: { $0.id == app.id }) else { return nil }
        let sameScannedIdentity: (ResidualItem, ResidualItem) -> Bool = { lhs, rhs in
            lhs.url == rhs.url && lhs.fileDevice == rhs.fileDevice && lhs.fileInode == rhs.fileInode
        }
        let newlyFound = apps[index].residuals.filter { current in
            !app.residuals.contains(where: { sameScannedIdentity($0, current) })
        }
        let replacementPaths = Set(newlyFound
            .filter { current in app.residuals.contains(where: { $0.url == current.url }) }
            .map(\.url))
        apps[index].residuals = remaining.filter { !replacementPaths.contains($0.url) } + newlyFound
        return index
    }

    /// Moves selected residual items to macOS Trash.
    /// This is 100% reversible via Finder's Trash. Never calls removeItem.
    @discardableResult
    public func moveToTrash(appId: String, expectedApp: ScannedApp? = nil) async -> (trashedCount: Int, trashedBytes: Int64) {
        guard let app = expectedApp ?? apps.first(where: { $0.id == appId }), app.id == appId else {
            return (0, 0)
        }
        guard beginTrashing() else { return (0, 0) }
        defer { isTrashing = false }

        let (trashedCount, trashedBytes, remainingResiduals) = await trashItems(for: app)
        let fm = FileManager.default

        let appBundleWasTrashed = app.residuals.contains { $0.category == .application && $0.isSelected }
        let isBundleMissing = app.bundleURL.map { !fm.fileExists(atPath: $0.path) } ?? true

        if let index = updateResiduals(remainingResiduals, after: app),
           ((appBundleWasTrashed && isBundleMissing) || app.isOrphaned), apps[index].residuals.isEmpty {
            self.apps.remove(at: index)
            self.selectedAppId = self.apps.first?.id
        }

        self.checkedAppIds.remove(appId)
        if trashedCount > 0 {
            self.trashedFeedbackMessage = "Moved \(trashedCount) items (\(AppCleanerProtection.formatBytes(trashedBytes))) to Trash."
        }
        self.saveCache()
        return (trashedCount, trashedBytes)
    }

    /// Moves all selected items for the given applications to macOS Trash.
    @discardableResult
    public func batchMoveToTrash(appIds: [String], expectedApps: [ScannedApp]? = nil) async -> (trashedCount: Int, trashedBytes: Int64) {
        let targetApps = expectedApps ?? appIds.compactMap { id in apps.first(where: { $0.id == id }) }
        guard !targetApps.isEmpty, beginTrashing() else { return (0, 0) }
        defer {
            isTrashing = false
            trashingProgress = nil
        }

        var totalTrashedCount = 0
        var totalTrashedBytes: Int64 = 0
        let targetSet = Set(targetApps.map(\.id))
        let fm = FileManager.default

        for (idx, app) in targetApps.enumerated() {
            trashingProgress = (current: idx + 1, total: appIds.count, currentAppName: app.name)

            let (count, bytes, remainingResiduals) = await trashItems(for: app)
            _ = updateResiduals(remainingResiduals, after: app)
            totalTrashedCount += count
            totalTrashedBytes += bytes

            // Yield to main actor to keep UI responsive
            await Task.yield()
        }

        // Re-evaluate remaining apps
        self.apps.removeAll { app in
            guard targetSet.contains(app.id) else { return false }
            let isBundleMissing = app.bundleURL.map { !fm.fileExists(atPath: $0.path) } ?? true
            let hasRemaining = !app.residuals.isEmpty
            return (isBundleMissing && !hasRemaining) || (app.isOrphaned && !hasRemaining)
        }

        self.checkedAppIds.subtract(targetSet)

        if selectedAppId.map({ targetSet.contains($0) }) ?? false {
            selectedAppId = apps.first?.id
        }

        if totalTrashedCount > 0 {
            self.trashedFeedbackMessage = "Moved \(totalTrashedCount) items (\(AppCleanerProtection.formatBytes(totalTrashedBytes))) across \(targetApps.count) apps to Trash."
        }
        self.saveCache()
        return (totalTrashedCount, totalTrashedBytes)
    }

    /// Moves all orphaned leftover debris from previously deleted applications to macOS Trash.
    @discardableResult
    public func cleanAllOrphanedLeftovers(expectedApps: [ScannedApp]? = nil) async -> (trashedCount: Int, trashedBytes: Int64) {
        let leftovers = expectedApps ?? apps.filter(\.isOrphaned)
        let targets = leftovers.filter(\.isOrphaned)
        return await batchMoveToTrash(appIds: targets.map(\.id), expectedApps: targets)
    }

    /// Safely purges only temporary caches and WebKit data for the given application.
    /// Preserves user data, documents, logins, preferences, and the app binary.
    @discardableResult
    public func purgeCaches(for appId: String, expectedApp: ScannedApp? = nil) async -> (trashedCount: Int, trashedBytes: Int64) {
        guard var app = expectedApp ?? apps.first(where: { $0.id == appId }), app.id == appId else { return (0, 0) }
        guard beginTrashing() else { return (0, 0) }
        defer { isTrashing = false }
        for i in app.residuals.indices {
            let cat = app.residuals[i].category
            app.residuals[i].isSelected = (cat == .caches || cat == .webKit)
        }
        let (count, bytes, remaining) = await trashItems(for: app)
        _ = updateResiduals(remaining, after: app)
        if count > 0 {
            self.trashedFeedbackMessage = "Purged \(AppCleanerProtection.formatBytes(bytes)) of temporary caches for \(app.name)."
        }
        self.saveCache()
        return (count, bytes)
    }

    /// Resets application state by moving caches, saved state, and preferences to Trash.
    /// Preserves the application binary, Application Support, WebKit, and containers.
    @discardableResult
    public func resetAppState(for appId: String, expectedApp: ScannedApp? = nil) async -> (trashedCount: Int, trashedBytes: Int64) {
        guard var app = expectedApp ?? apps.first(where: { $0.id == appId }), app.id == appId else { return (0, 0) }
        guard beginTrashing() else { return (0, 0) }
        defer { isTrashing = false }
        for i in app.residuals.indices {
            let cat = app.residuals[i].category
            app.residuals[i].isSelected = cat.isResettable
        }
        let (count, bytes, remaining) = await trashItems(for: app)
        _ = updateResiduals(remaining, after: app)
        if count > 0 {
            self.trashedFeedbackMessage = "Reset configuration for \(app.name). Moved \(AppCleanerProtection.formatBytes(bytes)) to Trash."
        }
        self.saveCache()
        return (count, bytes)
    }

    /// Quit before taking the snapshot the user will confirm. An app update
    /// during shutdown may leave a different bundle and different files to review.
    func prepareUninstall(for app: ScannedApp) async -> ScannedApp? {
        guard let bundleURL = app.bundleURL, beginTrashing() else { return nil }
        defer { isTrashing = false }
        needsAppManagementPermission = false

        guard await quitAppsForCleanup(app.id), !Task.isCancelled else {
            trashErrorMessage = "Quit \(app.name) and try again. No files were moved."
            return nil
        }

        let scanned = await Task.detached(priority: .userInitiated) {
            Self.scanApp(bundleURL: bundleURL)
        }.value
        guard !Task.isCancelled else { return nil }
        guard var current = scanned, current.id == app.id,
              current.residuals.contains(where: { $0.category == .application }),
              let index = apps.firstIndex(where: { $0.id == app.id && $0.bundleURL == bundleURL }) else {
            trashErrorMessage = "\(app.name) changed or is no longer there. Scan again before uninstalling."
            return nil
        }

        let selected = apps[index].residuals.filter(\.isSelected)
        for itemIndex in current.residuals.indices {
            let item = current.residuals[itemIndex]
            current.residuals[itemIndex].isSelected = selected.contains {
                $0.url == item.url && $0.fileDevice == item.fileDevice && $0.fileInode == item.fileInode
            }
        }
        apps[index] = current
        return current
    }

    /// Completely uninstalls the application by moving the .app bundle and all associated data to Trash.
    @discardableResult
    public func uninstallApp(for appId: String, expectedApp: ScannedApp? = nil) async -> (trashedCount: Int, trashedBytes: Int64) {
        guard !isTrashing else {
            trashErrorMessage = "An app cleanup is already running."
            return (0, 0)
        }
        guard var app = expectedApp ?? apps.first(where: { $0.id == appId }), app.id == appId else { return (0, 0) }
        for i in app.residuals.indices {
            app.residuals[i].isSelected = true
        }
        return await moveToTrash(appId: appId, expectedApp: app)
    }

    /// Gracefully terminates or force quits the running application.
    @discardableResult
    public func terminateApp(for appId: String, force: Bool = false) -> Bool {
        guard let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier?.lowercased() == appId.lowercased()
        }) else {
            return false
        }
        let appName = running.localizedName ?? "Application"
        let success = force ? running.forceTerminate() : running.terminate()
        if success {
            self.trashedFeedbackMessage = force
                ? "Force quit \(appName)."
                : "Quit signal sent to \(appName)."
        }
        return success
    }

    /// Fetches live resident RAM and CPU load for the running application via Darwin kernel APIs.
    public func liveProcessTelemetry(for app: ScannedApp) -> (ramBytes: UInt64, cpuPercent: Double)? {
        guard let pid = app.runningPID else { return nil }

        var taskInfo = proc_taskinfo()
        let ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, Int32(MemoryLayout<proc_taskinfo>.size))
        guard ret == Int32(MemoryLayout<proc_taskinfo>.size) else { return nil }

        let mem = UInt64(taskInfo.pti_resident_size)
        let cpu = SystemStatsService.shared.allProcesses.first(where: { $0.id == pid })?.cpuPercent
            ?? SystemStatsService.shared.topProcesses.first(where: { $0.id == pid })?.cpuPercent
            ?? 0.0
        return (mem, cpu)
    }
}
