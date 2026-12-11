import AppKit
import Darwin
import Foundation
import SwiftUI

/// Logical category of leftover files associated with an installed app.
public enum ResidualCategory: String, CaseIterable, Identifiable, Sendable, Codable {
    case application = "Application"
    case applicationSupport = "Application Support"
    case caches = "Caches"
    case preferences = "Preferences"
    case containers = "Sandbox Containers"
    case groupContainers = "Group Containers"
    case savedState = "Saved State"
    case webKit = "WebKit & Network Data"
    case logs = "Logs & Diagnostics"
    case launchAgents = "Launch Agents"

    public var id: String { rawValue }

    public var isResettable: Bool {
        self == .caches || self == .preferences || self == .savedState
    }

    public var symbolName: String {
        switch self {
        case .application: return "app.badge"
        case .applicationSupport: return "folder.fill"
        case .caches: return "sparkles"
        case .preferences: return "gearshape"
        case .containers: return "shippingbox"
        case .groupContainers: return "square.stack.3d.down.right"
        case .savedState: return "clock.arrow.circlepath"
        case .webKit: return "globe"
        case .logs: return "doc.text"
        case .launchAgents: return "bolt"
        }
    }
}

/// A single discovered residue file or directory on disk.
public struct ResidualItem: Identifiable, Sendable, Codable {
    public let id: UUID
    public let url: URL
    public let category: ResidualCategory
    public let bytes: Int64
    public let itemCount: Int
    public let fileDevice: UInt64?
    public let fileInode: UInt64?
    public var isSelected: Bool

    public init(
        id: UUID = UUID(),
        url: URL,
        category: ResidualCategory,
        bytes: Int64,
        itemCount: Int = 1,
        fileDevice: UInt64? = nil,
        fileInode: UInt64? = nil,
        isSelected: Bool = true
    ) {
        self.id = id
        self.url = url
        self.category = category
        self.bytes = bytes
        self.itemCount = itemCount
        if let fileDevice, let fileInode {
            self.fileDevice = fileDevice
            self.fileInode = fileInode
        } else {
            var info = stat()
            if lstat(url.path, &info) == 0 {
                self.fileDevice = UInt64(info.st_dev)
                self.fileInode = UInt64(info.st_ino)
            } else {
                self.fileDevice = nil
                self.fileInode = nil
            }
        }
        self.isSelected = isSelected
    }

    public func stillRefersToScannedFile() -> Bool {
        guard let fileDevice, let fileInode else { return false }
        var info = stat()
        return lstat(url.path, &info) == 0
            && UInt64(info.st_dev) == fileDevice
            && UInt64(info.st_ino) == fileInode
    }

    public var displayName: String {
        url.lastPathComponent
    }

    public var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if url.path.hasPrefix(home) {
            return "~" + url.path.dropFirst(home.count)
        }
        return url.path
    }
}

/// Origin or state of the application being cleaned.
public enum AppKind: String, Sendable, CaseIterable, Codable {
    case installed = "Installed"
    case orphaned = "Leftover Debris"
}

/// Origin or distribution channel of the application.
public enum AppProvenance: String, Sendable, CaseIterable {
    case appStore = "App Store"
    case homebrew = "Homebrew"
    case direct = "Direct Download"
    case system = "Apple System"

    public var symbolName: String {
        switch self {
        case .appStore: return "apple.logo"
        case .homebrew: return "shippingbox.fill"
        case .direct: return "arrow.down.circle"
        case .system: return "apple.terminal"
        }
    }

    public var badgeColor: Color {
        switch self {
        case .appStore: return Color(red: 0.310, green: 0.557, blue: 0.969)
        case .homebrew: return Color(red: 0.941, green: 0.663, blue: 0.231)
        case .direct: return Color(red: 0.659, green: 0.522, blue: 0.969)
        case .system: return Color.gray
        }
    }
}

/// Binary architecture of the application.
public enum AppArchitecture: String, Sendable, CaseIterable {
    case appleSilicon = "Apple Silicon"
    case universal = "Universal"
    case intel = "Intel (Rosetta)"
    case unknown = "Debris"

    public var badgeColor: Color {
        switch self {
        case .appleSilicon: return Color(red: 0.310, green: 0.557, blue: 0.969)
        case .universal: return Color(red: 0.659, green: 0.522, blue: 0.969)
        case .intel: return Color(red: 0.941, green: 0.663, blue: 0.231)
        case .unknown: return Color.gray
        }
    }

    public var rank: Int {
        switch self {
        case .appleSilicon: return 0
        case .universal: return 1
        case .intel: return 2
        case .unknown: return 3
        }
    }
}

/// Sort criteria for the installed applications list.
public enum AppSortOrder: String, CaseIterable, Identifiable, Sendable {
    case size = "Size"
    case name = "Name"
    case architecture = "Architecture"
    case recent = "Recent"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .size: return "arrow.down.circle"
        case .name: return "textformat.abc"
        case .architecture: return "cpu"
        case .recent: return "clock"
        }
    }
}

/// An installed or dropped application, or orphaned leftover debris from a deleted app.
public struct ScannedApp: Identifiable, Sendable, Codable {
    public let id: String // bundleIdentifier or identifier
    public let name: String
    public let version: String
    public let bundleURL: URL?
    public let kind: AppKind
    public var residuals: [ResidualItem]

    public init(
        id: String,
        name: String,
        version: String,
        bundleURL: URL?,
        kind: AppKind = .installed,
        residuals: [ResidualItem] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.bundleURL = bundleURL
        self.kind = kind
        self.residuals = residuals
    }

    public var isOrphaned: Bool {
        kind == .orphaned
    }

    public var architecture: AppArchitecture {
        guard let bundleURL else { return .unknown }
        guard let bundle = Bundle(url: bundleURL),
              let archs = bundle.executableArchitectures?.map({ $0.intValue }) else {
            return .appleSilicon
        }
        let hasArm64 = archs.contains(NSBundleExecutableArchitectureARM64)
        let hasX86 = archs.contains(NSBundleExecutableArchitectureX86_64)
        if hasArm64 && hasX86 { return .universal }
        if hasArm64 { return .appleSilicon }
        if hasX86 { return .intel }
        return .appleSilicon
    }

    public var provenance: AppProvenance {
        guard let bundleURL else { return .direct }
        let path = bundleURL.path
        if path.hasPrefix("/System/") || path.hasPrefix("/System/Applications") {
            return .system
        }
        let receiptURL = bundleURL.appendingPathComponent("Contents/_MASReceipt")
        if FileManager.default.fileExists(atPath: receiptURL.path) {
            return .appStore
        }
        let resolved = bundleURL.resolvingSymlinksInPath().path
        if resolved.contains("/Caskroom/") || resolved.contains("/Cellar/") || resolved.contains("homebrew")
            || HomebrewCaskIndex.isCaskManagedApp(bundleURL: bundleURL) {
            return .homebrew
        }
        return .direct
    }

    public var lastModifiedDate: Date? {
        guard let bundleURL else { return nil }
        let fm = FileManager.default
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        if let attrs = try? fm.attributesOfItem(atPath: plistURL.path),
           let date = (attrs[.modificationDate] as? Date) ?? (attrs[.creationDate] as? Date),
           date.timeIntervalSince1970 > 946684800 { // Year 2000 cutoff to skip tar/zip 1980 timestamps
            return date
        }
        let attrs = try? fm.attributesOfItem(atPath: bundleURL.path)
        return (attrs?[.modificationDate] as? Date) ?? (attrs?[.creationDate] as? Date)
    }

    public var lastModifiedFormatted: String {
        guard let date = lastModifiedDate else { return "Unknown" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    public var launchAgentItem: ResidualItem? {
        residuals.first(where: { $0.category == .launchAgents })
    }

    public var hasLaunchAgent: Bool {
        launchAgentItem != nil
    }

    public var appBinaryBytes: Int64 {
        residuals.first(where: { $0.category == .application })?.bytes ?? 0
    }

    public var dataAndCacheBytes: Int64 {
        residuals.filter { $0.category != .application }.reduce(0) { $0 + $1.bytes }
    }

    public var resetStateBytes: Int64 {
        residuals.filter { $0.category.isResettable }.reduce(0) { $0 + $1.bytes }
    }

    public var cachesBytes: Int64 {
        residuals.filter { $0.category == .caches || $0.category == .webKit }.reduce(0) { $0 + $1.bytes }
    }

    public var userSupportBytes: Int64 {
        residuals.filter { $0.category == .applicationSupport || $0.category == .containers || $0.category == .groupContainers }.reduce(0) { $0 + $1.bytes }
    }

    public var preferencesAndLogsBytes: Int64 {
        residuals.filter { $0.category == .preferences || $0.category == .logs || $0.category == .savedState || $0.category == .launchAgents }.reduce(0) { $0 + $1.bytes }
    }

    public var hasCaches: Bool {
        cachesBytes > 0
    }

    public var isRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { running in
            guard let bid = running.bundleIdentifier?.lowercased() else { return false }
            return bid == id.lowercased()
        }
    }

    public var runningPID: pid_t? {
        NSWorkspace.shared.runningApplications.first { running in
            guard let bid = running.bundleIdentifier?.lowercased() else { return false }
            return bid == id.lowercased()
        }?.processIdentifier
    }

    public var totalBytes: Int64 {
        residuals.reduce(0) { $0 + $1.bytes }
    }

    public var selectedBytes: Int64 {
        residuals.filter(\.isSelected).reduce(0) { $0 + $1.bytes }
    }

    public var selectedCount: Int {
        residuals.filter(\.isSelected).count
    }

    public var totalCount: Int {
        residuals.count
    }
}

/// Pure protection rules, safety checks, and standard path resolvers.
/// Ensures zero deletion of system components, MDM sensors, or user credentials.
public enum AppCleanerProtection: Sendable {
    /// Disallowed bundle identifier prefixes and identities.
    public static let protectedBundlePrefixes: [String] = [
        "com.apple.",
        "group.com.apple.",
        "com.crowdstrike.",
        "com.sentinelone.",
        "com.jamf.",
        "com.kandji.",
        "loki.",
        "com.uday.",
        "org.swift.",
        "com.apple.dt.",
        "org.llvm.",
        "org.nodejs.",
        "org.python.",
        "org.rust-lang.",
        "io.homebrew.",
        "com.docker."
    ]

    public static let protectedExactBundleIds: Set<String> = [
        "com.uday.loki",
        "com.uday.gemmawriter",
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.systempreferences",
        "com.apple.systemsettings",
        "crashreporter",
        "diagnosticreports",
        "addressbook",
        "clouddocs",
        "fileprovider",
        "facetime",
        "music",
        "swift",
        "swiftpm",
        "swiftpm-testing-helper",
        "org.swift.swiftpm",
        "git",
        "brew",
        "homebrew",
        "cargo",
        "rustup",
        "node",
        "python",
        "python3",
        "ruby",
        "docker",
        "ollama",
        "mlx"
    ]

    /// System root directories that must never be modified or trashed.
    public static let protectedRootPrefixes: [String] = [
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/private/var",
        "/private/etc",
        "/Library/Preferences/SystemConfiguration",
        "/Library/Apple",
        "/Library/KernelExtensions"
    ]

    /// Specific sensitive files or folders protected from accidental trashing.
    public static let protectedPathSubstrings: [String] = [
        ".ssh",
        ".aws",
        ".git",
        ".gnupg",
        "1Password",
        "Bitwarden",
        "Docker",
        "OrbStack",
        "CrashReporter",
        "DiagnosticReports",
        "AddressBook",
        "CallHistory",
        "CloudDocs",
        "FileProvider",
        "DifferentialPrivacy",
        "IntelligenceFlow",
        "networkserviceproxy",
        "locationaccessstored",
        "homeenergyd",
        "default.store",
        "com.apple.Settings.cache",
        "com.apple.controlcenter",
        "com.apple.e5rt.e5bundlecache",
        "org.swift.swiftpm",
        "swiftpm-testing-helper",
        "/Xcode",
        "Homebrew"
    ]

    /// Common words protected only as a whole path component (`~/Library/Developer`),
    /// so a third-party folder like `Obsidian/Knowledge Vault cache` stays cleanable.
    public static let protectedPathComponents: Set<String> = [
        "Knowledge",
        "Developer"
    ]

    /// Returns true if the application bundle ID is a protected system or security tool.
    public static func isProtectedBundleId(_ bundleId: String) -> Bool {
        let lower = bundleId.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if protectedExactBundleIds.contains(lower) {
            return true
        }
        if lower.contains(".apple.") || lower.hasPrefix("com.apple.") || lower.hasPrefix("group.com.apple.") {
            return true
        }
        if lower.contains("crashreporter") || lower.contains("diagnosticreports") {
            return true
        }
        if lower.hasPrefix("loki.") || lower.hasPrefix("com.uday.") {
            return true
        }
        for prefix in protectedBundlePrefixes {
            if lower.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    /// Returns true if a given file URL points to a protected system path or credential directory.
    public static func isProtectedPath(_ url: URL) -> Bool {
        let path = (try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? url.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        // Disallow root or home directory root itself
        if path == "/" || path == home {
            return true
        }

        // Standard user library roots (never trash the entire folder)
        let protectedTopLevels: Set<String> = [
            home + "/Desktop",
            home + "/Documents",
            home + "/Downloads",
            home + "/Library",
            home + "/Library/Application Support",
            home + "/Library/Caches",
            home + "/Library/Preferences",
            home + "/Library/Containers",
            home + "/Library/Group Containers",
            home + "/Library/Saved Application State",
            home + "/Library/WebKit",
            home + "/Library/Logs",
            home + "/Library/LaunchAgents"
        ]
        if protectedTopLevels.contains(path) {
            return true
        }

        // Disallow system prefixes
        for prefix in protectedRootPrefixes {
            if path.hasPrefix(prefix) {
                return true
            }
        }

        // Disallow protected path substrings (credentials, settings bug, vision cache)
        for sub in protectedPathSubstrings {
            if path.contains(sub) {
                return true
            }
        }
        if path.split(separator: "/").contains(where: { protectedPathComponents.contains(String($0)) }) {
            return true
        }

        return false
    }

    /// Checks whether a LaunchAgent plist points to an executable or script that no longer exists on disk.
    public static func isBrokenLaunchAgent(at url: URL) -> Bool {
        guard url.pathExtension == "plist",
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return false
        }
        // Program selects the executable. Its argv[0] can be an arbitrary display name.
        if plist["BundleProgram"] != nil { return false }
        let args = plist["ProgramArguments"] as? [String]
        guard let program = plist["Program"] as? String ?? args?.first,
              !program.isEmpty, !program.utf8.contains(0) else { return false }
        func missing(_ path: String) -> Bool {
            access(path, F_OK) == -1 && (errno == ENOENT || errno == ENOTDIR)
        }
        if program.hasPrefix("/") { return missing(program) }
        // A relative path with components can depend on the job's working directory.
        guard !program.contains("/") else { return false }
        return _PATH_STDPATH.split(separator: ":").allSatisfy { missing(String($0) + "/" + program) }
    }

    /// Resolves standard candidate residual locations for a given bundle ID and app name.
    public static func candidateLocations(
        forBundleId bundleId: String,
        name: String,
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        includeCompanions: Bool = true
    ) -> [(url: URL, category: ResidualCategory)] {
        guard !bundleId.isEmpty else { return [] }
        var candidates: [(URL, ResidualCategory)] = []
        let fm = FileManager.default

        let library = homeDir.appendingPathComponent("Library", isDirectory: true)

        // 1. Application Support
        candidates.append((library.appendingPathComponent("Application Support/\(bundleId)", isDirectory: true), .applicationSupport))
        if !name.isEmpty && name != bundleId {
            candidates.append((library.appendingPathComponent("Application Support/\(name)", isDirectory: true), .applicationSupport))
        }

        // 2. Caches
        candidates.append((library.appendingPathComponent("Caches/\(bundleId)", isDirectory: true), .caches))
        if !name.isEmpty && name != bundleId {
            candidates.append((library.appendingPathComponent("Caches/\(name)", isDirectory: true), .caches))
        }

        // 3. Preferences
        candidates.append((library.appendingPathComponent("Preferences/\(bundleId).plist", isDirectory: false), .preferences))

        // 4. Containers (Sandbox)
        candidates.append((library.appendingPathComponent("Containers/\(bundleId)", isDirectory: true), .containers))

        // 5. Group Containers (shared app groups matching the bundle id)
        candidates.append((library.appendingPathComponent("Group Containers/\(bundleId)", isDirectory: true), .groupContainers))
        candidates.append((library.appendingPathComponent("Group Containers/group.\(bundleId)", isDirectory: true), .groupContainers))
        if !name.isEmpty && name != bundleId {
            candidates.append((library.appendingPathComponent("Group Containers/\(name)", isDirectory: true), .groupContainers))
        }

        // 6. Saved Application State
        candidates.append((library.appendingPathComponent("Saved Application State/\(bundleId).savedState", isDirectory: true), .savedState))
        if !name.isEmpty && name != bundleId {
            candidates.append((library.appendingPathComponent("Saved Application State/\(name).savedState", isDirectory: true), .savedState))
        }

        // 7. WebKit & HTTP Storages
        candidates.append((library.appendingPathComponent("WebKit/\(bundleId)", isDirectory: true), .webKit))
        candidates.append((library.appendingPathComponent("HTTPStorages/\(bundleId)", isDirectory: true), .webKit))

        // 8. Logs
        candidates.append((library.appendingPathComponent("Logs/\(bundleId)", isDirectory: true), .logs))
        if !name.isEmpty && name != bundleId {
            candidates.append((library.appendingPathComponent("Logs/\(name)", isDirectory: true), .logs))
        }

        // 9. Launch Agents
        candidates.append((library.appendingPathComponent("LaunchAgents/\(bundleId).plist", isDirectory: false), .launchAgents))

        // 10. Companion files and helper daemons matching bundleId.* or <TeamID>.<bundleId>
        if includeCompanions {
            let companionDirs: [(String, ResidualCategory, Bool)] = [
                ("LaunchAgents", .launchAgents, true),
                ("Preferences", .preferences, true),
                ("Caches", .caches, false),
                ("HTTPStorages", .webKit, false),
                ("WebKit", .webKit, false),
                ("Application Support", .applicationSupport, false),
                ("Containers", .containers, false),
                ("Group Containers", .groupContainers, false),
                ("Saved Application State", .savedState, false)
            ]

            let lowerBundleId = bundleId.lowercased()
            let prefix = lowerBundleId + "."
            let suffix = "." + lowerBundleId
            for (subDir, category, isPlist) in companionDirs {
                let dirURL = library.appendingPathComponent(subDir, isDirectory: true)
                guard let contents = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) else { continue }
                for itemURL in contents {
                    let filename = itemURL.lastPathComponent.lowercased()
                    if isPlist {
                        if filename.hasPrefix(prefix) && filename.hasSuffix(".plist") {
                            candidates.append((itemURL, category))
                        }
                    } else if category == .groupContainers {
                        if filename.hasPrefix(prefix) || filename.hasSuffix(suffix) || filename.contains("." + lowerBundleId + ".") {
                            candidates.append((itemURL, category))
                        }
                    } else {
                        if filename.hasPrefix(prefix) {
                            candidates.append((itemURL, category))
                        }
                    }
                }
            }
        }

        return candidates
    }

    /// Formats an orphaned reverse-DNS bundle ID or folder name into a friendly display name.
    public static func displayName(forIdentifier id: String) -> String {
        let parts = id.split(separator: ".")
        guard !parts.isEmpty else { return id }

        var candidate = String(parts.last!)
        let genericTerms: Set<String> = ["app", "application", "client", "desktop", "helper", "macos", "osx", "service", "daemon"]
        if parts.count >= 2 && genericTerms.contains(candidate.lowercased()) {
            candidate = String(parts[parts.count - 2])
        }
        return candidate
    }

    /// Formats a byte count into a clean, human-readable string (e.g. 14.2 MB, 1.4 GB).
    public static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: bytes)
    }

    /// Gracefully unloads a LaunchAgent property list from macOS launchd so background daemons terminate.
    public static func unloadLaunchAgent(at url: URL) {
        guard url.pathExtension == "plist" else { return }
        let uid = getuid()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(uid)", url.path]
        try? process.run()
        process.waitUntilExit()

        let fallback = Process()
        fallback.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        fallback.arguments = ["unload", url.path]
        try? fallback.run()
        fallback.waitUntilExit()
    }
}

// MARK: - Homebrew Formulae & Casks Models

/// Kind of Homebrew package installed on disk.
public enum HomebrewPackageKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case cask = "Cask"
    case formula = "Formula"

    public var id: String { rawValue }
}

/// Filter pill options for the Homebrew & Casks tab.
public enum HomebrewFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All Primary"
    case casks = "Casks (GUI)"
    case formulae = "Formulae (CLI)"
    case dependencies = "Orphaned Deps"

    public var id: String { rawValue }
}

/// Sort order for Homebrew formulae.
public enum HomebrewSortOrder: String, CaseIterable, Identifiable, Sendable {
    case size = "Total Size"
    case dependencies = "Most Dependencies"
    case name = "Name"
    case recent = "Recently Installed"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .size: return "internaldrive"
        case .dependencies: return "point.3.connected.trianglepath.dotted"
        case .name: return "textformat.abc"
        case .recent: return "clock"
        }
    }
}

/// A resolved runtime dependency belonging to a primary Homebrew package.
public struct HomebrewDependencyLink: Identifiable, Sendable, Codable, Equatable {
    public var id: String { name }
    public let name: String
    public let version: String
    public let isDirect: Bool
    public let bytes: Int64
    public let pathURL: URL?
    public let sharedByPrimaryNames: [String]
    public let summary: String?

    public init(
        name: String,
        version: String,
        isDirect: Bool,
        bytes: Int64,
        pathURL: URL? = nil,
        sharedByPrimaryNames: [String] = [],
        summary: String? = nil
    ) {
        self.name = name
        self.version = version
        self.isDirect = isDirect
        self.bytes = bytes
        self.pathURL = pathURL
        self.sharedByPrimaryNames = sharedByPrimaryNames
        self.summary = summary
    }

    public var isUniqueToOwner: Bool {
        sharedByPrimaryNames.count <= 1
    }
}

/// A discovered Homebrew Cask or Formula installed in Caskroom or Cellar.
public struct HomebrewPackageItem: Identifiable, Sendable, Codable, Equatable {
    public let id: String
    public let name: String
    public let version: String
    public let kind: HomebrewPackageKind
    public let pathURL: URL
    public let linkedAppURL: URL?
    public let bytes: Int64
    public let installedOnRequest: Bool
    public let installedDate: Date?
    public var dependencies: [HomebrewDependencyLink]
    public var requiredByPrimaryNames: [String]
    public var summary: String?
    public var homepage: String?
    public var license: String?
    public var binaries: [String]
    public var arch: String?

    public init(
        id: String,
        name: String,
        version: String,
        kind: HomebrewPackageKind,
        pathURL: URL,
        linkedAppURL: URL? = nil,
        bytes: Int64,
        installedOnRequest: Bool = true,
        installedDate: Date? = nil,
        dependencies: [HomebrewDependencyLink] = [],
        requiredByPrimaryNames: [String] = [],
        summary: String? = nil,
        homepage: String? = nil,
        license: String? = nil,
        binaries: [String] = [],
        arch: String? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.kind = kind
        self.pathURL = pathURL
        self.linkedAppURL = linkedAppURL
        self.bytes = bytes
        self.installedOnRequest = installedOnRequest
        self.installedDate = installedDate
        self.dependencies = dependencies
        self.requiredByPrimaryNames = requiredByPrimaryNames
        self.summary = summary
        self.homepage = homepage
        self.license = license
        self.binaries = binaries
        self.arch = arch
    }

    public var isPrimary: Bool {
        kind == .cask || installedOnRequest
    }

    public var isOrphanedDependency: Bool {
        !isPrimary && requiredByPrimaryNames.isEmpty
    }

    public var directDependencies: [HomebrewDependencyLink] {
        dependencies.filter(\.isDirect)
    }

    public var transitiveDependencies: [HomebrewDependencyLink] {
        dependencies.filter { !$0.isDirect }
    }

    public var dependenciesTotalBytes: Int64 {
        dependencies.reduce(0) { $0 + $1.bytes }
    }

    public var uniqueDependenciesBytes: Int64 {
        dependencies.filter(\.isUniqueToOwner).reduce(0) { $0 + $1.bytes }
    }

    public var sharedDependenciesBytes: Int64 {
        dependencies.filter { !$0.isUniqueToOwner }.reduce(0) { $0 + $1.bytes }
    }

    public var totalClosureBytes: Int64 {
        bytes + dependenciesTotalBytes
    }

    public var badgeLabel: String {
        switch kind {
        case .cask:
            return "Cask"
        case .formula:
            return installedOnRequest ? "Formula" : "Dependency"
        }
    }

    public var displayAppName: String? {
        guard kind == .cask, let linkedAppURL else { return nil }
        return linkedAppURL.deletingPathExtension().lastPathComponent
    }
}

/// Fast index of `.app` bundle names/paths managed by Homebrew Caskroom.
public enum HomebrewCaskIndex {
    private final class Storage: @unchecked Sendable {
        static let shared = Storage()
        private let lock = NSLock()
        private var cachedPaths: Set<String>?

        func isManaged(_ bundleURL: URL) -> Bool {
            lock.lock()
            if cachedPaths == nil {
                cachedPaths = Self.scanCaskroomAppPaths()
            }
            let set = cachedPaths ?? []
            lock.unlock()
            return set.contains(bundleURL.path.lowercased()) || set.contains(bundleURL.lastPathComponent.lowercased())
        }

        func invalidate() {
            lock.lock()
            cachedPaths = nil
            lock.unlock()
        }

        private static func scanCaskroomAppPaths() -> Set<String> {
            let fm = FileManager.default
            let roots = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]
            var result = Set<String>()
            for root in roots {
                let rootURL = URL(fileURLWithPath: root, isDirectory: true)
                guard let caskDirs = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for caskDir in caskDirs {
                    guard let versionDirs = try? fm.contentsOfDirectory(at: caskDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                    for versionDir in versionDirs {
                        guard let entries = try? fm.contentsOfDirectory(at: versionDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                        for entry in entries where entry.pathExtension == "app" {
                            result.insert(entry.lastPathComponent.lowercased())
                            let resolved = entry.resolvingSymlinksInPath().path.lowercased()
                            result.insert(resolved)
                        }
                    }
                }
            }
            return result
        }
    }

    public static func isCaskManagedApp(bundleURL: URL) -> Bool {
        Storage.shared.isManaged(bundleURL)
    }

    public static func invalidateCache() {
        Storage.shared.invalidate()
    }
}
