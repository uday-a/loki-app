import AppKit
import Foundation
import SwiftUI

/// Logical category of disk space usage.
public enum StorageCategory: String, CaseIterable, Identifiable, Sendable, Codable {
    case developer = "Developer Artifacts"
    case applications = "Applications"
    case caches = "Caches & Logs"
    case documents = "Documents & Code"
    case media = "Media & Downloads"
    case systemOther = "System & Other"
    case freeSpace = "Free Space"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .developer: return "Developer files"
        case .applications: return "Applications"
        case .caches: return "Caches and logs"
        case .documents: return "Documents and code"
        case .media: return "Media and downloads"
        case .systemOther: return "System and other"
        case .freeSpace: return "Free space"
        }
    }

    public var symbolName: String {
        switch self {
        case .developer: return "hammer.fill"
        case .applications: return "app.badge.fill"
        case .caches: return "sparkles"
        case .documents: return "doc.text.fill"
        case .media: return "photo.stack.fill"
        case .systemOther: return "macwindow"
        case .freeSpace: return "circle.dashed"
        }
    }

    public var color: Color {
        switch self {
        case .developer: return Color(red: 0.659, green: 0.522, blue: 0.969) // Purple
        case .applications: return Color(red: 0.310, green: 0.557, blue: 0.969) // Blue
        case .caches: return Color(red: 0.950, green: 0.550, blue: 0.250) // Amber
        case .documents: return Color(red: 0.247, green: 0.773, blue: 0.604) // Emerald
        case .media: return Color(red: 0.925, green: 0.396, blue: 0.659) // Rose
        case .systemOther: return Color(red: 0.55, green: 0.55, blue: 0.60) // Gray
        case .freeSpace: return Color(red: 0.188, green: 0.776, blue: 0.486) // Green
        }
    }
}

/// A slice of storage for charts and metrics breakdown.
public struct StorageSector: Identifiable, Sendable, Codable {
    public let id: String
    public let category: StorageCategory
    public let bytes: Int64
    public let percentage: Double

    public init(category: StorageCategory, bytes: Int64, percentage: Double) {
        self.id = category.rawValue
        self.category = category
        self.bytes = bytes
        self.percentage = percentage
    }
}

/// Cached directory size metadata for instantaneous tree navigation.
public struct CachedDirSize: Codable, Sendable {
    public let bytes: Int64
    public let count: Int
    public let timestamp: Date

    public init(bytes: Int64, count: Int, timestamp: Date = Date()) {
        self.bytes = bytes
        self.count = count
        self.timestamp = timestamp
    }
}

/// A scanned directory or file node in the hierarchical storage tree.
public struct DiskNode: Identifiable, Sendable, Codable {
    public let id: String
    public let url: URL
    public let name: String
    public let bytes: Int64
    public let isDirectory: Bool
    public let category: StorageCategory
    public let childCount: Int
    public var relativePercentage: Double
    public var lastModified: Date?

    public init(
        url: URL,
        name: String? = nil,
        bytes: Int64,
        isDirectory: Bool,
        category: StorageCategory,
        childCount: Int = 0,
        relativePercentage: Double = 0,
        lastModified: Date? = nil
    ) {
        self.id = url.path
        self.url = url
        self.name = name ?? url.lastPathComponent
        self.bytes = bytes
        self.isDirectory = isDirectory
        self.category = category
        self.childCount = childCount
        self.relativePercentage = relativePercentage
        self.lastModified = lastModified
    }

    public var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if url.path.hasPrefix(home) {
            return "~" + url.path.dropFirst(home.count)
        }
        return url.path
    }

    public var formattedSize: String {
        AppCleanerProtection.formatBytes(bytes)
    }
}

/// Disk Analyzer subtab pages inspired by CleanMyMac, Mole, and CCleaner.
public enum DiskSubtab: String, CaseIterable, Identifiable, Sendable {
    case spaceLens = "Space Lens"
    case largeFiles = "Large and Old Files"
    case deepClean = "Deep Clean"
    case overview = "Storage Overview"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .spaceLens: return "viewfinder"
        case .largeFiles: return "doc.badge.gearshape"
        case .deepClean: return "sparkles"
        case .overview: return "internaldrive"
        }
    }
}

/// View layout modes for the directory Space Lens & Treemap visualizer.
public enum SpaceLensViewMode: String, CaseIterable, Identifiable, Sendable {
    case split = "Split"
    case list = "List"
    case treemap = "Treemap"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .split: return "rectangle.split.2x1"
        case .list: return "list.bullet"
        case .treemap: return "square.grid.3x3.topleft.filled"
        }
    }
}

/// Categories in the master cleaning sidebar, inspired by CCleaner for Mac and CleanMyMac.
public enum DiskSidebarItem: String, CaseIterable, Identifiable, Sendable {
    // Cleaner Categories (CCleaner / Mole)
    case allClean = "All Caches and Junk"
    case developerCaches = "Developer Caches"
    case packageManagers = "Package Managers"
    case systemLogs = "System and User Logs"
    case trash = "macOS Trash"

    // Visual Radars (CleanMyMac & DaisyDisk)
    case treemap = "Treemap"
    case spaceLens = "Space Lens"
    case largeFiles = "Large and Old Files"

    // Storage Overview
    case storageOverview = "Storage Distribution"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .allClean: return "sparkles"
        case .developerCaches: return "hammer.fill"
        case .packageManagers: return "shippingbox.fill"
        case .systemLogs: return "doc.text.fill"
        case .trash: return "trash.fill"
        case .treemap: return "square.grid.3x3.topleft.filled"
        case .spaceLens: return "viewfinder"
        case .largeFiles: return "doc.badge.gearshape"
        case .storageOverview: return "internaldrive"
        }
    }

    public var sectionTitle: String {
        switch self {
        case .allClean, .developerCaches, .packageManagers, .systemLogs, .trash:
            return "CLEANER"
        case .treemap, .spaceLens, .largeFiles:
            return "VISUAL RADAR"
        case .storageOverview:
            return "STORAGE"
        }
    }

    public static var cleanerItems: [DiskSidebarItem] {
        [.allClean, .developerCaches, .packageManagers, .systemLogs, .trash]
    }

    public static var radarItems: [DiskSidebarItem] {
        [.treemap, .largeFiles]
    }

    public static var storageItems: [DiskSidebarItem] {
        [.storageOverview]
    }
}

/// Sorting order in Space Lens directory explorer.
public enum SpaceLensSortOrder: String, CaseIterable, Identifiable, Sendable {
    case sizeDescending = "Size (Largest First)"
    case nameAscending = "Name (A–Z)"
    case childCountDescending = "Items (Most First)"

    public var id: String { rawValue }
}

/// Classification of large and old files.
public enum LargeFileKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case archive = "Archives"
    case diskImage = "Disk Images"
    case media = "Media & Video"
    case audio = "Audio"
    case document = "Documents"
    case other = "Other Files"

    public var id: String { rawValue }

    /// Sentence-case label for the UI; the raw value stays stable for Codable.
    public var title: String {
        switch self {
        case .diskImage: return "Disk images"
        case .media: return "Media and video"
        case .other: return "Other files"
        default: return rawValue
        }
    }

    public var symbolName: String {
        switch self {
        case .archive: return "archivebox.fill"
        case .diskImage: return "opticaldisc.fill"
        case .media: return "film.fill"
        case .audio: return "waveform"
        case .document: return "doc.text.fill"
        case .other: return "doc.fill"
        }
    }

    public static func kind(for url: URL) -> LargeFileKind {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar":
            return .archive
        case "dmg", "iso", "pkg":
            return .diskImage
        case "mov", "mp4", "mkv", "avi", "m4v", "webm", "flv":
            return .media
        case "wav", "flac", "mp3", "aac", "aif", "aiff", "m4a":
            return .audio
        case "pdf", "psd", "ai", "sketch", "fig", "key", "pages", "numbers", "doc", "docx", "xls", "xlsx", "ppt", "pptx":
            return .document
        default:
            return .other
        }
    }
}

/// Size tier filter for Large & Old Files radar.
public enum LargeFileSizeFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Over 50 MB"
    case over1GB = "Over 1 GB"
    case over500MB = "500 MB to 1 GB"
    case over100MB = "100 to 500 MB"

    public var id: String { rawValue }

    public func matches(bytes: Int64) -> Bool {
        switch self {
        case .all:
            return bytes >= 50 * 1024 * 1024
        case .over1GB:
            return bytes >= 1_073_741_824
        case .over500MB:
            return bytes >= 524_288_000 && bytes < 1_073_741_824
        case .over100MB:
            return bytes >= 104_857_600 && bytes < 524_288_000
        }
    }
}

/// Age filter for Large & Old Files radar.
public enum LargeFileAgeFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Any age"
    case overYear = "Over a year"
    case sixMonthsToYear = "6 to 12 months"
    case oneToSixMonths = "1 to 6 months"
    case recent = "Under a month"

    public var id: String { rawValue }

    public func matches(date: Date) -> Bool {
        let seconds = Date().timeIntervalSince(date)
        let day: TimeInterval = 86400
        switch self {
        case .all:
            return true
        case .overYear:
            return seconds >= 365 * day
        case .sixMonthsToYear:
            return seconds >= 180 * day && seconds < 365 * day
        case .oneToSixMonths:
            return seconds >= 30 * day && seconds < 180 * day
        case .recent:
            return seconds < 30 * day
        }
    }
}

/// A discovered large file on disk.
public struct LargeFileItem: Identifiable, Sendable, Codable {
    public let id: UUID
    public let url: URL
    public let name: String
    public let bytes: Int64
    public let dateModified: Date
    public let dateAccessed: Date?
    public let kind: LargeFileKind
    public var isSelected: Bool

    public init(
        id: UUID = UUID(),
        url: URL,
        name: String? = nil,
        bytes: Int64,
        dateModified: Date,
        dateAccessed: Date? = nil,
        kind: LargeFileKind? = nil,
        isSelected: Bool = false
    ) {
        self.id = id
        self.url = url
        self.name = name ?? url.lastPathComponent
        self.bytes = bytes
        self.dateModified = dateModified
        self.dateAccessed = dateAccessed
        self.kind = kind ?? LargeFileKind.kind(for: url)
        self.isSelected = isSelected
    }

    public var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if url.path.hasPrefix(home) {
            return "~" + url.path.dropFirst(home.count)
        }
        return url.path
    }

    public var sizeFormatted: String {
        AppCleanerProtection.formatBytes(bytes)
    }

    public var ageFormatted: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: dateModified, relativeTo: Date())
    }
}

/// Grouping of deep cleanable caches and junk files.
public enum DeepCleanGroup: String, CaseIterable, Identifiable, Sendable, Codable {
    case developer = "Developer Build Artifacts"
    case packageManagers = "Package Manager Caches"
    case systemAndCaches = "System and User Caches"
    case trash = "Trash Bins"

    public var id: String { rawValue }

    /// Sentence-case label for the UI; the raw value stays stable for Codable.
    public var title: String {
        switch self {
        case .developer: return "Developer build artifacts"
        case .packageManagers: return "Package manager caches"
        case .systemAndCaches: return "System and user caches"
        case .trash: return "Trash"
        }
    }

    public var symbolName: String {
        switch self {
        case .developer: return "hammer.fill"
        case .packageManagers: return "shippingbox.fill"
        case .systemAndCaches: return "sparkles"
        case .trash: return "trash.fill"
        }
    }

    public var description: String {
        switch self {
        case .developer: return "Temporary build outputs, DerivedData, and project caches that safely regenerate."
        case .packageManagers: return "Homebrew, npm, Yarn, Cargo, and pnpm downloaded package stores."
        case .systemAndCaches: return "User application caches, thumbnail stores, and diagnostic crash logs."
        case .trash: return "Files in macOS Trash waiting for final deletion."
        }
    }
}

/// A discovered deep clean item on disk.
public struct DeepCleanItem: Identifiable, Sendable, Codable {
    public let id: UUID
    public let name: String
    public let group: DeepCleanGroup
    public let url: URL
    public let bytes: Int64
    public let itemCount: Int
    public let explanation: String
    public var isSelected: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        group: DeepCleanGroup,
        url: URL,
        bytes: Int64,
        itemCount: Int = 1,
        explanation: String,
        isSelected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.url = url
        self.bytes = bytes
        self.itemCount = itemCount
        self.explanation = explanation
        self.isSelected = isSelected
    }

    public var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if url.path.hasPrefix(home) {
            return "~" + url.path.dropFirst(home.count)
        }
        return url.path
    }

    public var sizeFormatted: String {
        AppCleanerProtection.formatBytes(bytes)
    }
}

/// Type of developer build artifact that safely regenerates upon compile/build.
public enum DeveloperArtifactType: String, CaseIterable, Identifiable, Sendable {
    case derivedData = "Xcode DerivedData"
    case nodeModules = "node_modules"
    case rustTarget = "Rust target/ Builds"
    case pythonVenv = "Python .venv and Cache"
    case xcodeArchives = "Xcode Archives"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .derivedData: return "hammer"
        case .nodeModules: return "shippingbox"
        case .rustTarget: return "gearshape.2"
        case .pythonVenv: return "curlybraces"
        case .xcodeArchives: return "archivebox"
        }
    }

    public var description: String {
        switch self {
        case .derivedData: return "Temporary Xcode index, precompiled headers, and intermediate build objects."
        case .nodeModules: return "JavaScript/TypeScript dependencies (regenerates with npm or pnpm install)."
        case .rustTarget: return "Cargo intermediate compilation artifacts (regenerates with cargo build)."
        case .pythonVenv: return "Local virtual environment packages and bytecode caches."
        case .xcodeArchives: return "Archived past application release packages."
        }
    }
}

/// A discovered developer build cache item that can be safely purged.
public struct DeveloperPurgeItem: Identifiable, Sendable {
    public let id: UUID
    public let type: DeveloperArtifactType
    public let url: URL
    public let bytes: Int64
    public var isSelected: Bool

    public init(
        id: UUID = UUID(),
        type: DeveloperArtifactType,
        url: URL,
        bytes: Int64,
        isSelected: Bool = true
    ) {
        self.id = id
        self.type = type
        self.url = url
        self.bytes = bytes
        self.isSelected = isSelected
    }

    public var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if url.path.hasPrefix(home) {
            return "~" + url.path.dropFirst(home.count)
        }
        return url.path
    }
}
