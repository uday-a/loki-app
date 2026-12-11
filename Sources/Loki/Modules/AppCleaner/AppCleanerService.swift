import AppKit
import Darwin
import Foundation
import SwiftUI

/// Filter mode for the cleaner list.
public enum CleanerFilterMode: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case leftovers = "Leftovers"
    case installed = "Installed"

    public var id: String { rawValue }
}

/// Main actor service managing app discovery, residual scanning, size calculation,
/// and non-destructive trash routing.
enum AppCleanerDiskTrashError: Sendable {
    case failure(String)
    case staleItems([ResidualItem], failure: String?)
}

@Observable
@MainActor
public final class AppCleanerService {
    public static let shared = AppCleanerService(scanOnLaunch: false, watchFileSystem: false)

    nonisolated public static let cacheFileURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport.appendingPathComponent("Loki", isDirectory: true).appendingPathComponent("app_cleaner_cache.json")
    }()

    nonisolated public static let homebrewCacheFileURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport.appendingPathComponent("Loki", isDirectory: true).appendingPathComponent("homebrew_cache.json")
    }()

    private struct HomebrewCachePayload: Codable {
        let packages: [HomebrewPackageItem]
        let cacheBytes: Int64
    }

    public private(set) var apps: [ScannedApp] = []
    public private(set) var appsRevision: UInt64 = 0
    public var selectedAppId: String? = nil
    public var checkedAppIds: Set<String> = []
    public private(set) var isScanning: Bool = false
    public private(set) var isTrashing: Bool = false
    public private(set) var trashingProgress: (current: Int, total: Int, currentAppName: String)? = nil
    public var searchQuery: String = ""
    public var filterMode: CleanerFilterMode = .all
    public var trashedFeedbackMessage: String? = nil {
        didSet {
            feedbackDismissTask?.cancel()
            guard let msg = trashedFeedbackMessage else { return }
            feedbackDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.trashedFeedbackMessage == msg else { return }
                withAnimation(UI.Motion.quick) {
                    self.trashedFeedbackMessage = nil
                }
            }
        }
    }
    public var trashErrorMessage: String? = nil
    public var needsAppManagementPermission: Bool = false

    // Homebrew Formulae & Casks state
    public private(set) var homebrewPackages: [HomebrewPackageItem] = []
    public private(set) var homebrewCacheBytes: Int64 = 0
    public var selectedHomebrewId: String? = nil
    public private(set) var isScanningHomebrew: Bool = false
    public private(set) var isRunningBrewAction: Bool = false
    public private(set) var activeBrewActionText: String? = nil
    public var homebrewSearchQuery: String = ""
    public var homebrewFilter: HomebrewFilter = .all
    public var homebrewSortOrder: HomebrewSortOrder = .size

    private var scanTask: Task<Void, Never>? = nil
    private var lastScanFinished: Date?
    private var brewScanTask: Task<Void, Never>? = nil
    private var feedbackDismissTask: Task<Void, Never>? = nil
    private let homebrewWatcher = HomebrewDirectoryWatcher()
    private let appCacheURL: URL

    public init(scanOnLaunch: Bool = true, watchFileSystem: Bool = true, cacheURL: URL = AppCleanerService.cacheFileURL) {
        appCacheURL = cacheURL
        loadCache()
        if scanOnLaunch {
            refreshApps()
            refreshHomebrewPackages()
        }
        if watchFileSystem {
            startWatchingHomebrewDirectories()
        }
    }

    public var orphanedAppsCount: Int {
        apps.filter(\.isOrphaned).count
    }

    public var orphanedBytes: Int64 {
        apps.filter(\.isOrphaned).reduce(0) { $0 + $1.totalBytes }
    }

    public var installedAppsCount: Int {
        apps.filter { !$0.isOrphaned }.count
    }

    public var installedBytes: Int64 {
        apps.filter { !$0.isOrphaned }.reduce(0) { $0 + $1.totalBytes }
    }

    public var appleSiliconAppsCount: Int {
        apps.filter { !$0.isOrphaned && ($0.architecture == .appleSilicon || $0.architecture == .universal) }.count
    }

    public var intelAppsCount: Int {
        apps.filter { !$0.isOrphaned && $0.architecture == .intel }.count
    }

    public func openApp(_ app: ScannedApp) {
        guard let url = app.bundleURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    public func revealInFinder(_ app: ScannedApp) {
        if let url = app.bundleURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else if let firstRes = app.residuals.first {
            NSWorkspace.shared.activateFileViewerSelecting([firstRes.url])
        }
    }

    public var filteredApps: [ScannedApp] {
        let base: [ScannedApp]
        switch filterMode {
        case .all:
            base = apps
        case .leftovers:
            base = apps.filter(\.isOrphaned)
        case .installed:
            base = apps.filter { !$0.isOrphaned }
        }

        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { app in
            app.name.lowercased().contains(q)
                || app.id.lowercased().contains(q)
        }
    }

    public var totalReclaimableBytes: Int64 {
        apps.reduce(0) { $0 + $1.totalBytes }
    }

    /// Refresh all installed applications and scan their residual folders.
    public func refreshApps() {
        scanTask?.cancel()
        isScanning = true

        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let discovered = await Self.discoverAndScanApps()
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self else { return }
                self.apps = discovered
                self.appsRevision &+= 1
                if self.selectedAppId == nil || !discovered.contains(where: { $0.id == self.selectedAppId }) {
                    self.selectedAppId = discovered.first?.id
                }
                self.isScanning = false
                self.lastScanFinished = Date()
                self.saveCache()
            }
        }
    }

    /// Page visits and tab switches reuse a scan under a minute old; a full scan costs ~12 s of CPU.
    /// Uninstalls, Homebrew actions and the Refresh button still call `refreshApps()` directly.
    func refreshAppsIfStale(now: Date = Date()) {
        guard !isScanning else { return }
        if let lastScanFinished, now.timeIntervalSince(lastScanFinished) < 60 { return }
        refreshApps()
    }

    func prepareForDisplay() {
        refreshAppsIfStale()
        startWatchingHomebrewDirectories()
    }

    // MARK: - Disk Cache Persistence (Instant Frame-1 Launch & Stale-While-Revalidate)

    private struct LossyScannedApp: Decodable {
        let value: ScannedApp?
        init(from decoder: Decoder) throws {
            self.value = try? ScannedApp(from: decoder)
        }
    }

    internal static func decodeApps(from data: Data) -> [ScannedApp] {
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode([ScannedApp].self, from: data) {
            return decoded
        }
        return (try? decoder.decode([LossyScannedApp].self, from: data))?.compactMap(\.value) ?? []
    }

    public func loadCache() {
        if let data = try? Data(contentsOf: appCacheURL) {
            let cached = Self.decodeApps(from: data).filter { app in
                if app.isOrphaned {
                    return app.totalBytes > 0 && !app.residuals.allSatisfy { $0.category == .containers && Self.calculateSize(of: $0.url).bytes == 0 }
                }
                return true
            }
            if !cached.isEmpty {
                self.apps = cached
                self.appsRevision &+= 1
                if self.selectedAppId == nil {
                    self.selectedAppId = cached.first?.id
                }
            }
        }

        if let brewData = try? Data(contentsOf: Self.homebrewCacheFileURL),
           let payload = try? JSONDecoder().decode(HomebrewCachePayload.self, from: brewData) {
            self.homebrewPackages = payload.packages
            self.homebrewCacheBytes = payload.cacheBytes
            if self.selectedHomebrewId == nil {
                let primary = payload.packages.filter(\.isPrimary)
                self.selectedHomebrewId = primary.first?.id ?? payload.packages.first?.id
            }
        }
    }

    public func saveHomebrewCache() {
        let currentPackages = self.homebrewPackages
        let currentBytes = self.homebrewCacheBytes
        let fileURL = Self.homebrewCacheFileURL
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            let payload = HomebrewCachePayload(packages: currentPackages, cacheBytes: currentBytes)
            guard let data = try? encoder.encode(payload) else { return }
            let dir = fileURL.deletingLastPathComponent()
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? data.write(to: fileURL, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
    }

    public func saveCache() {
        let currentApps = self.apps
        let fileURL = appCacheURL
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            guard let data = try? encoder.encode(currentApps) else { return }
            let dir = fileURL.deletingLastPathComponent()
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? data.write(to: fileURL, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
    }

    /// Inspect a specific `.app` bundle dropped from Finder or chosen manually.
    public func inspectApp(at url: URL) {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let app = Self.scanApp(bundleURL: url) else { return }
            await MainActor.run {
                guard let self else { return }
                if let index = self.apps.firstIndex(where: { $0.id == app.id }) {
                    self.apps[index] = app
                } else {
                    self.apps.insert(app, at: 0)
                }
                self.selectedAppId = app.id
                self.saveCache()
            }
        }
    }

    /// Toggle selection of a specific residual item.
    public func toggleItemSelection(appId: String, itemId: UUID) {
        guard let appIdx = apps.firstIndex(where: { $0.id == appId }),
              let itemIdx = apps[appIdx].residuals.firstIndex(where: { $0.id == itemId }) else { return }
        apps[appIdx].residuals[itemIdx].isSelected.toggle()
    }

    /// Toggle selection of all residual items within a specific category for an application.
    public func toggleCategorySelection(appId: String, category: ResidualCategory, isSelected: Bool) {
        guard let appIdx = apps.firstIndex(where: { $0.id == appId }) else { return }
        for i in apps[appIdx].residuals.indices {
            if apps[appIdx].residuals[i].category == category {
                apps[appIdx].residuals[i].isSelected = isSelected
            }
        }
    }

    public var checkedApps: [ScannedApp] {
        apps.filter { checkedAppIds.contains($0.id) }
    }

    public var checkedBytes: Int64 {
        checkedApps.reduce(0) { $0 + $1.selectedBytes }
    }

    public var checkedCount: Int {
        checkedApps.count
    }

    public func toggleAppCheck(_ appId: String) {
        if checkedAppIds.contains(appId) {
            checkedAppIds.remove(appId)
        } else {
            checkedAppIds.insert(appId)
        }
    }

    public func checkAllFiltered() {
        for app in filteredApps {
            checkedAppIds.insert(app.id)
        }
    }

    public func uncheckAll() {
        checkedAppIds.removeAll()
    }

    /// Select or deselect all items for the given application.
    public func selectAll(appId: String, isSelected: Bool) {
        guard let appIdx = apps.firstIndex(where: { $0.id == appId }) else { return }
        for idx in apps[appIdx].residuals.indices {
            apps[appIdx].residuals[idx].isSelected = isSelected
        }
    }

    // MARK: - Safe Trashing & Uninstallation

    typealias DiskTrashResult = (trashedCount: Int, trashedBytes: Int64, remainingResiduals: [ResidualItem],
                                failedItems: [ResidualItem], error: AppCleanerDiskTrashError?)

    /// Side-effect boundaries let safety tests use synthetic apps without
    /// quitting a real process or moving any of the user's files.
    @ObservationIgnored var quitAppsForCleanup: @MainActor (String) async -> Bool = { await closeAppsForCleanup(bundleId: $0) }
    @ObservationIgnored var trashOnDisk: @Sendable (ScannedApp) -> DiskTrashResult = { trashItemsOnDisk(for: $0) }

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

    private static func closeAppsForCleanup(bundleId: String) async -> Bool {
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
            try? finderProc.run()
            finderProc.waitUntilExit()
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
        try? proc.run()
        proc.waitUntilExit()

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
    public func moveToTrash(appId: String, expectedApp: ScannedApp? = nil) async throws -> (trashedCount: Int, trashedBytes: Int64) {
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
    public func batchMoveToTrash(appIds: [String], expectedApps: [ScannedApp]? = nil) async throws -> (trashedCount: Int, trashedBytes: Int64) {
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
    public func cleanAllOrphanedLeftovers(expectedApps: [ScannedApp]? = nil) async throws -> (trashedCount: Int, trashedBytes: Int64) {
        let leftovers = expectedApps ?? apps.filter(\.isOrphaned)
        let targets = leftovers.filter(\.isOrphaned)
        return try await batchMoveToTrash(appIds: targets.map(\.id), expectedApps: targets)
    }

    /// Safely purges only temporary caches and WebKit data for the given application.
    /// Preserves user data, documents, logins, preferences, and the app binary.
    @discardableResult
    public func purgeCaches(for appId: String, expectedApp: ScannedApp? = nil) async throws -> (trashedCount: Int, trashedBytes: Int64) {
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
    public func resetAppState(for appId: String, expectedApp: ScannedApp? = nil) async throws -> (trashedCount: Int, trashedBytes: Int64) {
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
    public func uninstallApp(for appId: String, expectedApp: ScannedApp? = nil) async throws -> (trashedCount: Int, trashedBytes: Int64) {
        guard !isTrashing else {
            trashErrorMessage = "An app cleanup is already running."
            return (0, 0)
        }
        guard var app = expectedApp ?? apps.first(where: { $0.id == appId }), app.id == appId else { return (0, 0) }
        for i in app.residuals.indices {
            app.residuals[i].isSelected = true
        }
        return try await moveToTrash(appId: appId, expectedApp: app)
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

    // MARK: - Background Scanning

    nonisolated private static func discoverAndScanApps() async -> [ScannedApp] {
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

    // MARK: - Homebrew Formulae Discovery & Management

    public var primaryHomebrewPackages: [HomebrewPackageItem] {
        homebrewPackages.filter { $0.kind == .formula && $0.installedOnRequest }
    }

    public var homebrewCasksCount: Int {
        homebrewPackages.filter { $0.kind == .cask }.count
    }

    public var homebrewFormulaeCount: Int {
        primaryHomebrewPackages.count
    }

    public var homebrewDependenciesCount: Int {
        homebrewPackages.filter { $0.kind == .formula && !$0.installedOnRequest }.count
    }

    public var homebrewOrphanedDepsCount: Int {
        homebrewPackages.filter(\.isOrphanedDependency).count
    }

    public var homebrewTotalBytes: Int64 {
        homebrewPackages.filter { $0.kind == .formula }.reduce(0) { $0 + $1.bytes }
    }

    public var filteredHomebrewPackages: [HomebrewPackageItem] {
        let base = primaryHomebrewPackages
        let q = homebrewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [HomebrewPackageItem]
        if q.isEmpty {
            filtered = base
        } else {
            filtered = base.filter { pkg in
                pkg.name.lowercased().contains(q)
                    || pkg.version.lowercased().contains(q)
                    || (pkg.summary?.lowercased().contains(q) ?? false)
                    || pkg.binaries.contains { $0.lowercased().contains(q) }
                    || pkg.dependencies.contains { $0.name.lowercased().contains(q) }
            }
        }

        switch homebrewSortOrder {
        case .size:
            return filtered.sorted { $0.totalClosureBytes > $1.totalClosureBytes }
        case .dependencies:
            return filtered.sorted {
                if $0.dependencies.count != $1.dependencies.count {
                    return $0.dependencies.count > $1.dependencies.count
                }
                return $0.totalClosureBytes > $1.totalClosureBytes
            }
        case .name:
            return filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .recent:
            return filtered.sorted { ($0.installedDate ?? .distantPast) > ($1.installedDate ?? .distantPast) }
        }
    }

    public var selectedHomebrewPackage: HomebrewPackageItem? {
        let list = filteredHomebrewPackages
        if let id = selectedHomebrewId, let found = list.first(where: { $0.id == id }) {
            return found
        }
        return list.first
    }

    nonisolated public static var brewExecutableURL: URL? {
        let candidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public func refreshHomebrewPackages(force: Bool = false) {
        if !force && isScanningHomebrew { return }
        brewScanTask?.cancel()
        isScanningHomebrew = true
        HomebrewCaskIndex.invalidateCache()

        brewScanTask = Task.detached(priority: .utility) { [weak self] in
            let discovered = Self.discoverHomebrewPackages()
            let cacheURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)
            let cacheBytes = Self.calculateSize(of: cacheURL).bytes
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.homebrewPackages = discovered
                self.homebrewCacheBytes = cacheBytes
                let primaryList = discovered.filter(\.isPrimary)
                if self.selectedHomebrewId == nil || !discovered.contains(where: { $0.id == self.selectedHomebrewId }) {
                    self.selectedHomebrewId = primaryList.first?.id ?? discovered.first?.id
                }
                self.isScanningHomebrew = false
                self.saveHomebrewCache()
            }
        }
    }

    // MARK: - Homebrew Directory File System Watcher

    public func startWatchingHomebrewDirectories() {
        homebrewWatcher.start { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshHomebrewPackages(force: true)
            }
        }
    }

    public func stopWatchingHomebrewDirectories() {
        homebrewWatcher.stop()
    }
}

// MARK: - Homebrew Directory Watcher Support

final class HomebrewDirectoryWatcher: @unchecked Sendable {
    private var sources: [DispatchSourceFileSystemObject] = []
    private var debounceTask: Task<Void, Never>? = nil
    private let lock = NSLock()

    func start(onTrigger: @escaping @Sendable () -> Void) {
        stop()
        lock.lock()
        defer { lock.unlock() }

        let prefixes = ["/opt/homebrew", "/usr/local"]
        let subdirs = ["Cellar", "Caskroom"]
        for prefix in prefixes {
            for sub in subdirs {
                let path = "\(prefix)/\(sub)"
                guard FileManager.default.fileExists(atPath: path) else { continue }
                let fd = open(path, O_EVTONLY)
                guard fd >= 0 else { continue }
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .extend, .attrib, .rename, .delete],
                    queue: .global(qos: .utility)
                )
                source.setEventHandler { [weak self] in
                    self?.scheduleDebounce(onTrigger: onTrigger)
                }
                source.setCancelHandler {
                    close(fd)
                }
                source.resume()
                sources.append(source)
            }
        }
    }

    private func scheduleDebounce(onTrigger: @escaping @Sendable () -> Void) {
        lock.lock()
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            onTrigger()
        }
        lock.unlock()
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        debounceTask?.cancel()
        debounceTask = nil
        for source in sources {
            source.cancel()
        }
        sources.removeAll()
    }

    deinit {
        stop()
    }
}

extension AppCleanerService {

    private struct RuntimeDependencyStub: Decodable {
        let full_name: String?
        let version: String?
        let pkg_version: String?
        let declared_directly: Bool?
    }

    private struct InstallReceiptStub: Decodable {
        let installed_on_request: Bool?
        let time: Double?
        let arch: String?
        let runtime_dependencies: [RuntimeDependencyStub]?
    }

    /// Parses `desc`, `homepage`, and `license` from `/opt/homebrew/Cellar/<name>/<version>/.brew/<name>.rb`.
    nonisolated private static func parseFormulaRubyMetadata(in latestVersionDir: URL, formulaName: String) -> (summary: String?, homepage: String?, license: String?) {
        let brewDir = latestVersionDir.appendingPathComponent(".brew", isDirectory: true)
        let candidateURL = brewDir.appendingPathComponent("\(formulaName).rb")
        let rbURL: URL? = {
            if FileManager.default.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
            if let files = try? FileManager.default.contentsOfDirectory(at: brewDir, includingPropertiesForKeys: nil),
               let firstRb = files.first(where: { $0.pathExtension == "rb" }) {
                return firstRb
            }
            return nil
        }()
        guard let rbURL, let content = try? String(contentsOf: rbURL, encoding: .utf8) else {
            return (nil, nil, nil)
        }
        var summary: String? = nil
        var homepage: String? = nil
        var license: String? = nil
        for rawLine in content.split(separator: "\n", maxSplits: 40, omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if summary == nil, line.hasPrefix("desc \"") {
                summary = extractQuotedValue(from: line, prefix: "desc \"")
            } else if homepage == nil, line.hasPrefix("homepage \"") {
                homepage = extractQuotedValue(from: line, prefix: "homepage \"")
            } else if license == nil, line.hasPrefix("license \"") {
                license = extractQuotedValue(from: line, prefix: "license \"")
            }
            if summary != nil && homepage != nil && license != nil {
                break
            }
        }
        return (summary, homepage, license)
    }

    nonisolated private static func extractQuotedValue(from line: String, prefix: String) -> String? {
        guard line.hasPrefix(prefix) else { return nil }
        let rest = line.dropFirst(prefix.count)
        guard let endQuote = rest.firstIndex(of: "\"") else { return nil }
        let val = String(rest[..<endQuote]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }

    nonisolated private static func shortFormulaName(_ fullName: String) -> String {
        if let last = fullName.split(separator: "/").last {
            return String(last)
        }
        return fullName
    }

    /// Resolves a bundled `.app` or `.icns` icon inside a Homebrew formula's Cellar version directory when available.
    nonisolated private static func resolveFormulaIconURL(formulaName: String, latestVersionDir: URL) -> URL? {
        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(at: latestVersionDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            let appEntries = entries.filter { $0.pathExtension == "app" }
            if let preferred = appEntries.first(where: { $0.lastPathComponent.lowercased().contains("launcher") }) ?? appEntries.first {
                return preferred
            }
            if let icns = entries.first(where: { $0.pathExtension == "icns" }) {
                return icns
            }
        }
        let frameworksDir = latestVersionDir.appendingPathComponent("Frameworks", isDirectory: true)
        if let frameworks = try? fm.contentsOfDirectory(at: frameworksDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for fw in frameworks where fw.pathExtension == "framework" {
                let resourcesCandidates = [
                    fw.appendingPathComponent("Resources", isDirectory: true),
                    fw.appendingPathComponent("Versions/Current/Resources", isDirectory: true)
                ]
                for resDir in resourcesCandidates {
                    if let resEntries = try? fm.contentsOfDirectory(at: resDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
                       let appBundle = resEntries.first(where: { $0.pathExtension == "app" || $0.pathExtension == "icns" }) {
                        return appBundle
                    }
                }
            }
        }
        return nil
    }

    nonisolated public static func discoverHomebrewPackages() -> [HomebrewPackageItem] {
        let fm = FileManager.default
        let prefixes = ["/opt/homebrew", "/usr/local"]
        var items: [HomebrewPackageItem] = []
        var seenIds = Set<String>()
        var rawDepsByFormulaName: [String: [(depName: String, version: String, isDirect: Bool)]] = [:]

        for prefix in prefixes {
            // 1. Discover Casks in Caskroom
            let caskroomURL = URL(fileURLWithPath: "\(prefix)/Caskroom", isDirectory: true)
            if let caskDirs = try? fm.contentsOfDirectory(
                at: caskroomURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for caskDir in caskDirs {
                    let name = caskDir.lastPathComponent
                    let pkgId = "cask:\(name)"
                    guard !seenIds.contains(pkgId) else { continue }

                    let versionDirs = (try? fm.contentsOfDirectory(
                        at: caskDir,
                        includingPropertiesForKeys: [.contentModificationDateKey],
                        options: [.skipsHiddenFiles]
                    )) ?? []
                    guard let latestVersionDir = versionDirs.last else { continue }
                    let version = latestVersionDir.lastPathComponent

                    var linkedAppURL: URL? = nil
                    if let entries = try? fm.contentsOfDirectory(at: latestVersionDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        for entry in entries where entry.pathExtension == "app" {
                            let resolved = entry.resolvingSymlinksInPath()
                            if fm.fileExists(atPath: resolved.path) {
                                linkedAppURL = resolved
                                break
                            }
                            let fallbackApp = URL(fileURLWithPath: "/Applications").appendingPathComponent(entry.lastPathComponent)
                            if fm.fileExists(atPath: fallbackApp.path) {
                                linkedAppURL = fallbackApp
                                break
                            }
                        }
                    }

                    var totalBytes = calculateSize(of: caskDir).bytes
                    if let appURL = linkedAppURL, !appURL.path.hasPrefix(caskDir.path) {
                        totalBytes += calculateSize(of: appURL).bytes
                    }

                    let installedDate = (try? latestVersionDir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    seenIds.insert(pkgId)
                    items.append(HomebrewPackageItem(
                        id: pkgId,
                        name: name,
                        version: version,
                        kind: .cask,
                        pathURL: caskDir,
                        linkedAppURL: linkedAppURL,
                        bytes: totalBytes,
                        installedOnRequest: true,
                        installedDate: installedDate
                    ))
                }
            }

            // 2. Discover Formulae in Cellar
            let cellarURL = URL(fileURLWithPath: "\(prefix)/Cellar", isDirectory: true)
            if let formulaDirs = try? fm.contentsOfDirectory(
                at: cellarURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for formulaDir in formulaDirs {
                    let name = formulaDir.lastPathComponent
                    let pkgId = "formula:\(name)"
                    guard !seenIds.contains(pkgId) else { continue }

                    let versionDirs = (try? fm.contentsOfDirectory(
                        at: formulaDir,
                        includingPropertiesForKeys: [.contentModificationDateKey],
                        options: [.skipsHiddenFiles]
                    )) ?? []
                    guard let latestVersionDir = versionDirs.last else { continue }
                    let version = latestVersionDir.lastPathComponent

                    let receiptURL = latestVersionDir.appendingPathComponent("INSTALL_RECEIPT.json")
                    var onRequest = true
                    var receiptDate: Date? = nil
                    var receiptArch: String? = nil
                    var parsedDeps: [(depName: String, version: String, isDirect: Bool)] = []
                    if let data = try? Data(contentsOf: receiptURL),
                       let receipt = try? JSONDecoder().decode(InstallReceiptStub.self, from: data) {
                        onRequest = receipt.installed_on_request ?? true
                        receiptArch = receipt.arch
                        if let t = receipt.time, t > 0 {
                            receiptDate = Date(timeIntervalSince1970: t)
                        }
                        if let rawList = receipt.runtime_dependencies {
                            for raw in rawList {
                                guard let fullName = raw.full_name, !fullName.isEmpty else { continue }
                                let short = shortFormulaName(fullName)
                                let ver = raw.pkg_version ?? raw.version ?? ""
                                let direct = raw.declared_directly ?? false
                                parsedDeps.append((depName: short, version: ver, isDirect: direct))
                            }
                        }
                    }
                    if receiptDate == nil {
                        receiptDate = (try? latestVersionDir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    }

                    let rbMeta = parseFormulaRubyMetadata(in: latestVersionDir, formulaName: name)
                    let binDir = latestVersionDir.appendingPathComponent("bin", isDirectory: true)
                    let binNames: [String] = ((try? fm.contentsOfDirectory(at: binDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                        .map(\.lastPathComponent)
                        .sorted()

                    let totalBytes = calculateSize(of: formulaDir).bytes
                    let resolvedFormulaIconURL = resolveFormulaIconURL(formulaName: name, latestVersionDir: latestVersionDir)
                    seenIds.insert(pkgId)
                    rawDepsByFormulaName[name] = parsedDeps
                    items.append(HomebrewPackageItem(
                        id: pkgId,
                        name: name,
                        version: version,
                        kind: .formula,
                        pathURL: formulaDir,
                        linkedAppURL: resolvedFormulaIconURL,
                        bytes: totalBytes,
                        installedOnRequest: onRequest,
                        installedDate: receiptDate,
                        summary: rbMeta.summary,
                        homepage: rbMeta.homepage,
                        license: rbMeta.license,
                        binaries: binNames,
                        arch: receiptArch
                    ))
                }
            }
        }

        // 3. Build Primary ➔ Dependency Map
        let formulaIndex: [String: HomebrewPackageItem] = Dictionary(
            uniqueKeysWithValues: items.filter { $0.kind == .formula }.map { ($0.name, $0) }
        )

        // Track which primary packages depend on each dependency name
        var requiredByMap: [String: [String]] = [:]
        for pkg in items where pkg.isPrimary && pkg.kind == .formula {
            let deps = rawDepsByFormulaName[pkg.name] ?? []
            for dep in deps {
                requiredByMap[dep.depName, default: []].append(pkg.name)
            }
        }

        // Populate `dependencies` on primary packages and `requiredByPrimaryNames` on all packages
        for idx in items.indices {
            let pkg = items[idx]
            items[idx].requiredByPrimaryNames = (requiredByMap[pkg.name] ?? []).sorted()
            if pkg.kind == .formula, let rawDeps = rawDepsByFormulaName[pkg.name] {
                var links: [HomebrewDependencyLink] = []
                for raw in rawDeps {
                    let installedDep = formulaIndex[raw.depName]
                    let owners = (requiredByMap[raw.depName] ?? []).sorted()
                    links.append(HomebrewDependencyLink(
                        name: raw.depName,
                        version: installedDep?.version ?? raw.version,
                        isDirect: raw.isDirect,
                        bytes: installedDep?.bytes ?? 0,
                        pathURL: installedDep?.pathURL,
                        sharedByPrimaryNames: owners,
                        summary: installedDep?.summary
                    ))
                }
                links.sort { a, b in
                    if a.isDirect != b.isDirect {
                        return a.isDirect && !b.isDirect
                    }
                    return a.bytes > b.bytes
                }
                items[idx].dependencies = links
            }
        }

        return items.sorted { a, b in
            if a.isPrimary != b.isPrimary {
                return a.isPrimary && !b.isPrimary
            }
            if a.kind != b.kind {
                return a.kind == .cask
            }
            return a.totalClosureBytes > b.totalClosureBytes
        }
    }

    public func autoremoveUnusedDependencies() {
        runBrewCommand(
            arguments: ["autoremove"],
            statusLabel: "Removing unused Homebrew dependencies ('brew autoremove')…",
            successMessage: "Removed unused Homebrew dependencies"
        )
    }

    public func uninstallHomebrewPackage(_ pkg: HomebrewPackageItem) {
        let args = pkg.kind == .cask ? ["uninstall", "--cask", pkg.name] : ["uninstall", pkg.name]
        runBrewCommand(
            arguments: args,
            statusLabel: "Uninstalling \(pkg.name) via Homebrew…",
            successMessage: "Uninstalled Homebrew \(pkg.kind == .cask ? "cask" : "formula") \(pkg.name)"
        )
    }

    public func upgradeHomebrewPackage(_ pkg: HomebrewPackageItem) {
        let args = pkg.kind == .cask ? ["upgrade", "--cask", pkg.name] : ["upgrade", pkg.name]
        runBrewCommand(
            arguments: args,
            statusLabel: "Upgrading \(pkg.name) via Homebrew…",
            successMessage: "Upgraded \(pkg.name) via Homebrew"
        )
    }

    public func cleanupHomebrewCache() {
        runBrewCommand(
            arguments: ["cleanup"],
            statusLabel: "Cleaning outdated Homebrew downloads and old versions…",
            successMessage: "Cleaned outdated Homebrew downloads and old versions"
        )
    }

    public func upgradeAllHomebrewPackages() {
        runBrewCommand(
            arguments: ["upgrade"],
            statusLabel: "Upgrading outdated Homebrew casks and formulae…",
            successMessage: "Upgraded outdated Homebrew casks and formulae"
        )
    }

    private func runBrewCommand(arguments: [String], statusLabel: String, successMessage: String) {
        guard !isRunningBrewAction else { return }
        guard let brewURL = Self.brewExecutableURL else {
            trashErrorMessage = "Homebrew executable was not found in /opt/homebrew/bin/brew or /usr/local/bin/brew."
            return
        }

        trashErrorMessage = nil
        isRunningBrewAction = true
        activeBrewActionText = statusLabel

        Task.detached(priority: .userInitiated) { [weak self] in
            let process = Process()
            process.executableURL = brewURL
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
            env["NONINTERACTIVE"] = "1"
            process.environment = env

            let errPipe = Pipe()
            process.standardError = errPipe
            process.standardOutput = FileHandle.nullDevice

            var exitCode: Int32 = -1
            var stderrText = ""
            do {
                try process.run()
                (exitCode, stderrText) = Self.waitForExitAndCaptureStderr(process: process, pipe: errPipe)
            } catch {
                stderrText = error.localizedDescription
            }

            await MainActor.run {
                guard let self else { return }
                self.isRunningBrewAction = false
                self.activeBrewActionText = nil
                if exitCode == 0 {
                    self.trashedFeedbackMessage = successMessage
                    self.refreshHomebrewPackages()
                    self.refreshApps()
                } else {
                    let firstLine = stderrText.components(separatedBy: .newlines).first(where: { !$0.isEmpty }) ?? "Homebrew command exited with code \(exitCode)."
                    self.trashErrorMessage = firstLine
                }
            }
        }
    }

    /// Drains stderr while the child runs, retaining only a bounded prefix.
    nonisolated static func waitForExitAndCaptureStderr(process: Process, pipe: Pipe) -> (Int32, String) {
        let stderrHandle = pipe.fileHandleForReading
        var data = Data()
        let limit = 64 * 1024
        while true {
            let chunk: Data?
            do {
                chunk = try stderrHandle.read(upToCount: 4 * 1024)
            } catch {
                break
            }
            guard let chunk, !chunk.isEmpty else { break }
            if data.count < limit {
                data.append(chunk.prefix(limit - data.count))
            }
        }
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, text)
    }
}
