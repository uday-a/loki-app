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

    public internal(set) var apps: [ScannedApp] = []
    public private(set) var appsRevision: UInt64 = 0
    public var selectedAppId: String? = nil
    public var checkedAppIds: Set<String> = []
    public private(set) var isScanning: Bool = false
    public internal(set) var isTrashing: Bool = false
    public internal(set) var trashingProgress: (current: Int, total: Int, currentAppName: String)? = nil
    public var searchQuery: String = ""
    public var filterMode: CleanerFilterMode = .all
    public var trashedFeedbackMessage: String? = nil {
        didSet {
            feedbackDismissTask = FeedbackMessage.clearLater(trashedFeedbackMessage, replacing: feedbackDismissTask) { [weak self] shown in
                if self?.trashedFeedbackMessage == shown { self?.trashedFeedbackMessage = nil }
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
            PrivateFile.write(data, to: fileURL)
        }
    }

    public func saveCache() {
        let currentApps = self.apps
        let fileURL = appCacheURL
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            guard let data = try? encoder.encode(currentApps) else { return }
            PrivateFile.write(data, to: fileURL)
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
