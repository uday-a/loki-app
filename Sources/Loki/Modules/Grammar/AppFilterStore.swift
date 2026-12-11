import AppKit
import Foundation

public enum AppCategory: String, CaseIterable, Identifiable, Sendable, Codable {
    case messaging = "Messaging & Social"
    case browsers = "Web Browsers"
    case productivity = "Notes, Docs & Productivity"
    case developer = "Developer Tools & Terminals"
    case mediaAndAI = "AI, Media & Design"
    case utilities = "Utilities & System"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .messaging: return "Messaging and Social"
        case .browsers: return "Web Browsers"
        case .productivity: return "Notes, Docs, and Productivity"
        case .developer: return "Developer Tools and Terminals"
        case .mediaAndAI: return "AI, Media, and Design"
        case .utilities: return "Utilities and System"
        }
    }

    public var symbolName: String {
        switch self {
        case .messaging: return "bubble.left.and.bubble.right"
        case .browsers: return "globe"
        case .productivity: return "doc.text"
        case .developer: return "terminal"
        case .mediaAndAI: return "sparkles"
        case .utilities: return "wrench.and.screwdriver"
        }
    }
}

public struct InstalledAppInfo: Identifiable, Sendable, Codable {
    public let id: String // bundleIdentifier
    public let name: String
    public let bundleURL: URL
    public let category: AppCategory

    public init(id: String, name: String, bundleURL: URL, category: AppCategory = .utilities) {
        self.id = id
        self.name = name
        self.bundleURL = bundleURL
        self.category = category
    }
}

/// Discovers installed macOS applications, categorizes them into logical groups,
/// and tracks which apps have the floating Loki assistant disabled. All apps are
/// enabled by default.
@Observable
@MainActor
public final class AppFilterStore {
    public static let shared = AppFilterStore()

    public static let disabledBundleIdsKey = "disabledAppBundleIds"

    nonisolated public static let cacheFileURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Loki", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700
        ])
        return dir.appendingPathComponent("installed_apps_filter_cache.json")
    }()

    public private(set) var apps: [InstalledAppInfo] = []
    public private(set) var disabledBundleIds: Set<String> = []
    /// Default all categories collapsed on initial landing so the Writing page
    /// renders 6 lightweight category headers in <1ms instead of 100+ app rows.
    public var collapsedCategories: Set<AppCategory> = Set(AppCategory.allCases)
    public var searchQuery: String = ""
    public var isConfirmingDisableAll: Bool = false
    public private(set) var isScanning: Bool = false

    @ObservationIgnored private let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()
    @ObservationIgnored private var lastScanTime: Date?

    public var areAllCategoriesCollapsed: Bool {
        collapsedCategories.count >= AppCategory.allCases.count
    }

    public func toggleAllCategoriesCollapsed() {
        if areAllCategoriesCollapsed {
            collapsedCategories.removeAll()
        } else {
            collapsedCategories = Set(AppCategory.allCases)
        }
    }

    public func toggleCategoryCollapsed(_ category: AppCategory) {
        if collapsedCategories.contains(category) {
            collapsedCategories.remove(category)
        } else {
            collapsedCategories.insert(category)
        }
    }

    /// Returns a cached 28×28 icon for `app` so scrolling and view body updates
    /// never hit LaunchServices / disk repeatedly.
    public func icon(for app: InstalledAppInfo) -> NSImage {
        if let cached = iconCache.object(forKey: app.id as NSString) {
            return cached
        }
        let image = NSWorkspace.shared.icon(forFile: app.bundleURL.path)
        image.size = NSSize(width: 28, height: 28)
        iconCache.setObject(image, forKey: app.id as NSString)
        return image
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard, scanInstalledApps: Bool = true) {
        self.defaults = defaults
        if let saved = defaults.stringArray(forKey: Self.disabledBundleIdsKey) {
            self.disabledBundleIds = Set(saved)
        }
        loadCache()
        if scanInstalledApps {
            refreshInstalledApps()
        }
    }

    public func loadCache() {
        let url = Self.cacheFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        if let cached = try? decoder.decode([InstalledAppInfo].self, from: data), !cached.isEmpty {
            self.apps = cached
        }
    }

    public func saveCache() {
        let appsToSave = self.apps
        let fileURL = Self.cacheFileURL
        Task.detached(priority: .background) {
            guard let data = try? JSONEncoder().encode(appsToSave) else { return }
            do {
                try data.write(to: fileURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                var resourceValues = URLResourceValues()
                resourceValues.isExcludedFromBackup = true
                var mutableURL = fileURL
                try? mutableURL.setResourceValues(resourceValues)
            } catch {
                // Ignore background cache write failures
            }
        }
    }

    private func backgroundRefresh() async {
        let scanned = Self.scanInstalledAppsSync()
        await MainActor.run {
            let currentIds = self.apps.map(\.id)
            let scannedIds = scanned.map(\.id)
            if self.apps.isEmpty || currentIds != scannedIds {
                self.apps = scanned
                self.saveCache()
            }
            self.lastScanTime = Date()
            self.isScanning = false
        }
    }

    public var filteredApps: [InstalledAppInfo] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter { app in
            app.name.lowercased().contains(q)
                || app.id.lowercased().contains(q)
                || app.category.title.lowercased().contains(q)
        }
    }

    /// Groups `filteredApps` by `AppCategory` in canonical display order,
    /// omitting empty categories.
    public var groupedFilteredApps: [(category: AppCategory, apps: [InstalledAppInfo])] {
        let current = filteredApps
        return AppCategory.allCases.compactMap { cat in
            let matching = current.filter { $0.category == cat }
            return matching.isEmpty ? nil : (cat, matching)
        }
    }

    /// Every app is enabled by default unless its bundle identifier is in `disabledBundleIds`.
    public func isAppEnabled(bundleId: String?) -> Bool {
        guard let bundleId, !bundleId.isEmpty else { return true }
        return !disabledBundleIds.contains(bundleId)
    }

    public func setEnabled(_ enabled: Bool, for bundleId: String) {
        guard !bundleId.isEmpty else { return }
        if enabled {
            disabledBundleIds.remove(bundleId)
        } else {
            disabledBundleIds.insert(bundleId)
        }
        persistAndEnforce()
    }

    /// Group-level state: true when at least one app in `groupApps` is enabled.
    public func isGroupEnabled(_ groupApps: [InstalledAppInfo]) -> Bool {
        groupApps.contains { isAppEnabled(bundleId: $0.id) }
    }

    /// Enables or disables all apps in `groupApps` at once.
    public func setGroupEnabled(_ enabled: Bool, for groupApps: [InstalledAppInfo]) {
        for app in groupApps {
            if enabled {
                disabledBundleIds.remove(app.id)
            } else {
                disabledBundleIds.insert(app.id)
            }
        }
        persistAndEnforce()
    }

    public func enableAll() {
        disabledBundleIds.removeAll()
        defaults.removeObject(forKey: Self.disabledBundleIdsKey)
    }

    public func disableAll() {
        for app in apps {
            disabledBundleIds.insert(app.id)
        }
        persistAndEnforce()
    }

    private func persistAndEnforce() {
        defaults.set(Array(disabledBundleIds).sorted(), forKey: Self.disabledBundleIdsKey)
        if let activeBundleId = AccessibilityService.shared.resolveTargetApp()?.bundleIdentifier,
           !isAppEnabled(bundleId: activeBundleId) {
            SelectionAffordanceController.shared.hideAll(reason: "appDisabled")
        }
    }

    /// Classifies an application into a logical `AppCategory` using macOS
    /// capability metadata (`https://` browser handlers, `mailto:` mail handlers,
    /// `LSApplicationCategoryType`), plus bundle/name heuristics.
    nonisolated static func categorize(
        bundleId: String,
        name: String,
        lsCategory: String?,
        path: String,
        browserBundleIds: Set<String> = [],
        mailBundleIds: Set<String> = []
    ) -> AppCategory {
        let bid = bundleId.lowercased()
        let lowerName = name.lowercased()
        let cat = (lsCategory ?? "").lowercased()

        // 1. Explicit Web Browsers
        let browserKeywords = [
            "safari", "chrome", "brave", "firefox", "arc", "edge", "opera",
            "vivaldi", "orion", "zen-browser", "chromium", "duckduckgo",
            "waterfox", "librewolf"
        ]
        if browserKeywords.contains(where: { bid.contains($0) || lowerName.contains($0) }) {
            return .browsers
        }

        // 2. Messaging, Mail & Social (OS-registered mailto: handlers + social/chat category)
        let messagingKeywords = [
            "slack", "whatsapp", "telegram", "discord", "messages", "mobilesms",
            "mail", "thunderbird", "spark", "mimestream", "teams", "zoom",
            "signal", "skype", "wechat", "messenger", "facetime", "mattermost"
        ]
        if mailBundleIds.contains(bundleId)
            || messagingKeywords.contains(where: { bid.contains($0) || lowerName.contains($0) })
            || cat.contains("social-networking") {
            return .messaging
        }

        // 3. AI, Media & Design (checked before generic https:// Universal Link handlers so ChatGPT/Claude stay here)
        let mediaAIKeywords = [
            "claude", "chatgpt", "openai", "ollama", "lmstudio", "jan",
            "figma", "sketch", "photoshop", "illustrator", "affinity",
            "canva", "blender", "cosmos", "spotify", "music", "podcasts",
            "tv", "vlc", "iina", "quicktime", "photos", "books", "ibooks",
            "news", "stocks", "weather", "maps", "chess", "home"
        ]
        if mediaAIKeywords.contains(where: { bid.contains($0) || lowerName.contains($0) })
            || cat.contains("graphics-design") || cat.contains("video")
            || cat.contains("music") || cat.contains("photography")
            || cat.contains("entertainment") || cat.contains("news")
            || cat.contains("games") {
            return .mediaAndAI
        }

        // 4. Developer Tools & Terminals
        let devKeywords = [
            "vscode", "visual-studio", "cursor", "antigravity", "opencode",
            "warp", "pycharm", "webstorm", "intellij", "goland", "clion",
            "rider", "phpstorm", "rubymine", "datagrip", "jetbrains", "xcode",
            "terminal", "iterm", "alacritty", "kitty", "ghostty", "wezterm",
            "postman", "insomnia", "docker", "orbstack", "tableplus", "sequel",
            "github", "gitlab", "sourcetree", "fork", "tower", "zed", "sublime",
            "nova", "bbedit", "textmate", "android-studio", "codex"
        ]
        if devKeywords.contains(where: { bid.contains($0) || lowerName.contains($0) })
            || cat.contains("developer-tools") {
            return .developer
        }

        // 5. Notes, Docs & Productivity
        let productivityKeywords = [
            "notes", "notion", "obsidian", "bear", "craft", "logseq", "roam",
            "evernote", "onenote", "textedit", "pages", "word", "excel",
            "powerpoint", "keynote", "numbers", "libreoffice", "calendar",
            "ical", "reminders", "things", "todoist", "omnifocus", "fantastical",
            "cron", "linear", "clickup", "trello", "asana", "jira", "freeform",
            "goodnotes", "notability", "scrivener", "ulysses", "ia-writer"
        ]
        if productivityKeywords.contains(where: { bid.contains($0) || lowerName.contains($0) })
            || cat.contains("productivity") || cat.contains("business")
            || cat.contains("finance") || cat.contains("education")
            || cat.contains("reference") {
            return .productivity
        }

        // 6. Future unknown web browsers registered for https://
        if browserBundleIds.contains(bundleId) {
            return .browsers
        }

        return .utilities
    }

    /// Refreshes installed applications asynchronously on a background utility
    /// queue so opening the Writing or Dashboard page never blocks `@MainActor`.
    public func refreshInstalledApps(force: Bool = false) {
        guard !isScanning else { return }
        if !force, !apps.isEmpty, let last = lastScanTime, Date().timeIntervalSince(last) < 30 {
            return
        }
        isScanning = true
        Task.detached(priority: .utility) { [weak self] in
            await self?.backgroundRefresh()
        }
    }

    nonisolated public static func scanInstalledAppsSync() -> [InstalledAppInfo] {
        let fm = FileManager.default
        let myBundleId = Bundle.main.bundleIdentifier ?? "com.uday.loki"
        var discovered: [String: InstalledAppInfo] = [:]

        // Query macOS LaunchServices for all installed apps that register as
        // web browsers (https://) or email clients (mailto:) so future browsers
        // and mail apps are categorized automatically without hardcoded names.
        let browserBundleIds: Set<String> = Set(
            ( URL(string: "https://example.com").map { NSWorkspace.shared.urlsForApplications(toOpen: $0) } ?? [] )
                .compactMap { Bundle(url: $0)?.bundleIdentifier }
        )
        let mailBundleIds: Set<String> = Set(
            ( URL(string: "mailto:test@example.com").map { NSWorkspace.shared.urlsForApplications(toOpen: $0) } ?? [] )
                .compactMap { Bundle(url: $0)?.bundleIdentifier }
        )

        let directories: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]

        for dir in directories {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in urls where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url),
                      let bundleId = bundle.bundleIdentifier,
                      bundleId != myBundleId,
                      bundleId != "com.uday.Loki" else { continue }

                let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let lsCategory = bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
                let category = Self.categorize(
                    bundleId: bundleId,
                    name: displayName,
                    lsCategory: lsCategory,
                    path: url.path,
                    browserBundleIds: browserBundleIds,
                    mailBundleIds: mailBundleIds
                )

                if discovered[bundleId] == nil {
                    discovered[bundleId] = InstalledAppInfo(id: bundleId, name: displayName, bundleURL: url, category: category)
                }
            }
        }

        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            guard let bundleId = running.bundleIdentifier,
                  bundleId != myBundleId,
                  bundleId != "com.uday.Loki",
                  let url = running.bundleURL,
                  discovered[bundleId] == nil else { continue }
            let name = running.localizedName ?? url.deletingPathExtension().lastPathComponent
            let lsCategory = Bundle(url: url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
            let category = Self.categorize(
                bundleId: bundleId,
                name: name,
                lsCategory: lsCategory,
                path: url.path,
                browserBundleIds: browserBundleIds,
                mailBundleIds: mailBundleIds
            )
            discovered[bundleId] = InstalledAppInfo(id: bundleId, name: name, bundleURL: url, category: category)
        }

        return discovered.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}
