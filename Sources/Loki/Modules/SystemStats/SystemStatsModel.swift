import AppKit
import Foundation
import SwiftUI

/// A single timestamped metric data point for historical area/line charts.
public struct MetricPoint: Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let value: Double // 0.0 - 100.0 or rate

    public init(id: UUID = UUID(), timestamp: Date = Date(), value: Double) {
        self.id = id
        self.timestamp = timestamp
        self.value = value
    }
}

/// A dual-channel network data point (download & upload).
public struct NetworkPoint: Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let downBytesPerSec: Double
    public let upBytesPerSec: Double

    public init(id: UUID = UUID(), timestamp: Date = Date(), downBytesPerSec: Double, upBytesPerSec: Double) {
        self.id = id
        self.timestamp = timestamp
        self.downBytesPerSec = downBytesPerSec
        self.upBytesPerSec = upBytesPerSec
    }

    public var downFormatted: String {
        NetworkSnapshot.formatRate(downBytesPerSec)
    }

    public var upFormatted: String {
        NetworkSnapshot.formatRate(upBytesPerSec)
    }
}

/// System memory pressure as reported by macOS.
public enum MemoryPressureLevel: String, Sendable {
    case normal = "Normal"
    case warning = "Warning"
    case critical = "Critical"
    case unavailable = "Unavailable"

    init(kernelFlag: Int32?) {
        switch kernelFlag {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unavailable
        }
    }

    public var color: Color {
        switch self {
        case .normal: return Color(red: 0.188, green: 0.776, blue: 0.486) // Loki Green
        case .warning: return Color(red: 0.941, green: 0.663, blue: 0.231) // Amber
        case .critical: return Color(red: 1.0, green: 0.373, blue: 0.341) // Red
        case .unavailable: return UI.textSecondary
        }
    }
}

/// Live snapshot of CPU performance metrics.
public struct CPUSnapshot: Sendable {
    public var overallPercent: Double = 0
    public var userPercent: Double = 0
    public var systemPercent: Double = 0
    public var corePercents: [Double] = []
    public var history: [MetricPoint] = []

    public init() {}
}

struct PopoverCPUActivity {
    struct AppTime {
        let pid: Int32
        let name: String
        let cpuNanoseconds: UInt64
    }

    static let highCPUPercent = 70.0
    static let minimumAppPercent = 10.0

    private var previous: (uptime: TimeInterval, times: [Int32: UInt64])?

    mutating func busiestApp(cpuPercent: Double, uptime: TimeInterval, readApps: () -> [AppTime]) -> String? {
        guard cpuPercent >= Self.highCPUPercent else {
            previous = nil
            return nil
        }

        let interval = uptime - (previous?.uptime ?? uptime)
        var times: [Int32: UInt64] = [:]
        var busiest: (name: String, percent: Double)?
        for app in readApps() {
            times[app.pid] = app.cpuNanoseconds
            guard interval > 0, let prior = previous?.times[app.pid], app.cpuNanoseconds >= prior else { continue }
            let percent = Double(app.cpuNanoseconds - prior) / interval / 10_000_000
            if percent >= Self.minimumAppPercent && percent > (busiest?.percent ?? 0) {
                busiest = (app.name, percent)
            }
        }
        previous = (uptime, times)
        return busiest?.name
    }
}

/// Live snapshot of Unified Memory performance metrics.
public struct MemorySnapshot: Sendable {
    public var totalBytes: UInt64 = 0
    public var wiredBytes: UInt64 = 0
    public var activeBytes: UInt64 = 0
    public var compressedBytes: UInt64 = 0
    public var inactiveBytes: UInt64 = 0
    public var freeBytes: UInt64 = 0
    public var pressure: MemoryPressureLevel = .unavailable

    // Disk Paging & Virtual Memory Swap Telemetry
    public var swapUsedBytes: UInt64 = 0
    public var swapTotalBytes: UInt64 = 0
    public var pageinsCount: UInt64 = 0
    public var pageoutsCount: UInt64 = 0
    public var isActivelyPaging: Bool = false
    public var isEncryptedSwap: Bool = true

    public init() {}

    public var isPagingToDisk: Bool {
        swapUsedBytes > 0
    }

    public var swapFormatted: String {
        guard swapUsedBytes > 0 else { return "0 B" }
        return SystemStatsFormatting.formatBytes(swapUsedBytes)
    }

    public var swapTotalFormatted: String {
        guard swapTotalBytes > 0 else { return "0 B" }
        return SystemStatsFormatting.formatBytes(swapTotalBytes)
    }

    public var usedBytes: UInt64 {
        wiredBytes + activeBytes + compressedBytes
    }

    public var usedPercentage: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(usedBytes) / Double(totalBytes) * 100.0
    }

    public var usedFormatted: String {
        SystemStatsFormatting.formatBytes(usedBytes)
    }

    public var totalFormatted: String {
        SystemStatsFormatting.formatBytes(totalBytes)
    }
}

/// Live snapshot of network bandwidth throughput.
public struct NetworkSnapshot: Sendable {
    public var downBytesPerSec: Double = 0
    public var upBytesPerSec: Double = 0
    public var interfaceName: String = "en0"
    public var history: [NetworkPoint] = []

    public init() {}

    public var downFormatted: String {
        Self.formatRate(downBytesPerSec)
    }

    public var upFormatted: String {
        Self.formatRate(upBytesPerSec)
    }

    public static func formatRate(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1024 * 1024 * 1024 {
            return String(format: "%.1f GB/s", bytesPerSec / (1024 * 1024 * 1024))
        } else if bytesPerSec >= 1024 * 1024 {
            return String(format: "%.1f MB/s", bytesPerSec / (1024 * 1024))
        } else if bytesPerSec >= 1024 {
            return String(format: "%.0f KB/s", bytesPerSec / 1024)
        } else {
            return String(format: "%.0f B/s", bytesPerSec)
        }
    }
}

/// Live snapshot of battery and power status.
public struct BatterySnapshot: Sendable {
    public var percent: Int = 100
    public var isCharging: Bool = false
    public var isPluggedIn: Bool = true

    public init() {}
}

/// Sort options for active processes in System Stats.
public enum ProcessSortOrder: String, CaseIterable, Identifiable, Sendable {
    case cpu = "CPU"
    case memory = "RAM"
    case name = "Name"
    case game = "Games"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cpu: return "CPU %"
        case .memory: return "RAM"
        case .name: return "Name"
        case .game: return "Games"
        }
    }

    public var symbolName: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .name: return "textformat.abc"
        case .game: return "gamecontroller"
        }
    }

    public var tooltip: String {
        switch self {
        case .cpu: return "Sort by highest CPU utilization"
        case .memory: return "Sort by highest RAM consumption"
        case .name: return "Sort alphabetically by application name (A–Z)"
        case .game: return "Sort games and gaming applications first"
        }
    }

    /// Pure comparator function for sorting process metrics.
    public func comparator(_ a: ProcessMetric, _ b: ProcessMetric) -> Bool {
        switch self {
        case .cpu:
            if abs(a.cpuPercent - b.cpuPercent) > 0.05 {
                return a.cpuPercent > b.cpuPercent
            }
            return a.memoryBytes > b.memoryBytes
        case .memory:
            if a.memoryBytes != b.memoryBytes {
                return a.memoryBytes > b.memoryBytes
            }
            return a.cpuPercent > b.cpuPercent
        case .name:
            let cmp = a.name.localizedCaseInsensitiveCompare(b.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return a.cpuPercent > b.cpuPercent
        case .game:
            if a.isGame != b.isGame {
                return a.isGame && !b.isGame
            }
            if abs(a.cpuPercent - b.cpuPercent) > 0.05 {
                return a.cpuPercent > b.cpuPercent
            }
            return a.memoryBytes > b.memoryBytes
        }
    }
}

/// Top resource-consuming process.
public struct ProcessMetric: Identifiable, Sendable {
    public let id: Int32 // PID
    public let processIdentity: ListenerProcessIdentity?
    public let name: String
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let bundleIdentifier: String?
    public let iconURL: URL?
    public let isGame: Bool

    public init(
        id: Int32,
        processIdentity: ListenerProcessIdentity? = nil,
        name: String,
        cpuPercent: Double,
        memoryBytes: UInt64,
        bundleIdentifier: String? = nil,
        iconURL: URL? = nil,
        isGame: Bool = false
    ) {
        self.id = id
        self.processIdentity = processIdentity
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.bundleIdentifier = bundleIdentifier
        self.iconURL = iconURL
        self.isGame = isGame
    }
}

/// Top horizontal tabs in the System Stats page.
public enum SystemStatsPageTab: String, CaseIterable, Identifiable, Sendable {
    case overview
    case thermalsPower
    case ports
    case appsAndOrphans

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: return "Overview"
        case .thermalsPower: return "Thermals and power"
        case .ports: return "Ports"
        case .appsAndOrphans: return "Apps and orphans"
        }
    }

    public var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .thermalsPower: return "thermometer.medium"
        case .ports: return "network"
        case .appsAndOrphans: return "terminal"
        }
    }
}

/// Top horizontal tabs in the menu bar popover.
public enum SystemStatsPopoverTab: String, CaseIterable, Identifiable, Sendable {
    case overview
    case power
    case thermals
    case ports
    case dev

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: return "Overview"
        case .power: return "Power"
        case .thermals: return "Thermals"
        case .ports: return "Ports"
        case .dev: return "Dev Monitor"
        }
    }

    public var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .power: return "bolt"
        case .thermals: return "thermometer.medium"
        case .ports: return "network"
        case .dev: return "terminal"
        }
    }
}

/// Horizontal tabs on the dedicated Dev Monitor page.
public enum DevMonitorTab: String, CaseIterable, Identifiable, Sendable {
    case all
    case agents
    case ports
    case processes
    case orphans

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .agents: return "AI Agents"
        case .ports: return "Ports"
        case .processes: return "Dev Processes"
        case .orphans: return "Orphans"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .agents: return "brain.head.profile"
        case .ports: return "network"
        case .processes: return "terminal"
        case .orphans: return "exclamationmark.triangle"
        }
    }
}

/// Bottom inspector tab in System Stats.
public enum SystemStatsInspectorTab: String, CaseIterable, Identifiable, Sendable {
    case applications
    case ports
    case orphans

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .applications: return "Applications"
        case .ports: return "Listening ports"
        case .orphans: return "Orphaned processes"
        }
    }

    public var symbolName: String {
        switch self {
        case .applications: return "app.badge"
        case .ports: return "network"
        case .orphans: return "terminal"
        }
    }
}

/// Pure formatting helpers for System Stats pills and detail rows.
public enum SystemStatsFormatting: Sendable {
    public nonisolated static func formatBytes(_ bytes: UInt64) -> String {
        // Match macOS memory capacity labels, which use binary units.
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter.string(fromByteCount: Int64(clamping: bytes))
    }

    public nonisolated static func formatUptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        if hours < 24 {
            return remMinutes > 0 ? "\(hours)h \(remMinutes)m" : "\(hours) hr"
        }
        let days = hours / 24
        let remHours = hours % 24
        return remHours > 0 ? "\(days)d \(remHours)h" : "\(days) d"
    }

    public nonisolated static func formatMinutes(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        if clamped < 60 { return "\(clamped) min" }
        let h = clamped / 60
        let m = clamped % 60
        return m > 0 ? "\(h)h \(String(format: "%02d", m))m" : "\(h) hr"
    }

    public nonisolated static func selfFootprintPill(_ snapshot: LokiSelfCostSnapshot?) -> String {
        guard let snapshot else { return "Loki · Reading memory…" }
        var parts = ["Loki", formatBytes(snapshot.lokiFootprintBytes), String(format: "%.1f%%", snapshot.lokiCPUPercent)]
        if snapshot.mlxServerPID != nil, let modelBytes = snapshot.mlxFootprintBytes {
            parts.append("Model \(formatBytes(modelBytes))")
        }
        return parts.joined(separator: " · ")
    }

    public nonisolated static func thermalPill(_ telemetry: ThermalTelemetry?) -> String {
        guard let telemetry else { return "Thermal" }
        if let temp = telemetry.socTemperatureCelsius {
            return "\(telemetry.level.title) · \(Int(temp.rounded())) °C"
        }
        return telemetry.level.title
    }

    public nonisolated static func batteryPill(details: PowerBatteryDetails?, fallback: BatterySnapshot, hasBattery: Bool) -> String? {
        if hasBattery {
            var parts = ["\(fallback.percent)%"]
            if let health = details?.healthPercent {
                parts.append("\(health)% health")
            }
            if let watts = details?.adapterWatts, details?.isPluggedIn == true {
                parts.append("\(watts) W")
            }
            return parts.joined(separator: " · ")
        }
        if let watts = details?.systemPowerWatts {
            return String(format: "AC · %.0f W", watts)
        }
        if let watts = details?.adapterWatts {
            return "AC · \(watts) W"
        }
        return nil
    }

    public nonisolated static func portSummary(_ info: ListeningPortInfo) -> String {
        var parts: [String] = []
        if let framework = info.frameworkHint { parts.append(framework) }
        if let launcher = info.parentProcessName { parts.append(launcher) }
        parts.append(info.bindAddress)
        return parts.joined(separator: " · ")
    }
}
