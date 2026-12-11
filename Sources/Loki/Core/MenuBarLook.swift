import AppKit
import Observation
import SwiftUI

/// Declaration order is the reading order in the menu bar and its preview.
public enum MenuBarPillItem: String, CaseIterable, Identifiable, Sendable {
    case logo, statusDot, temperature, fanSpeed, cpu, memory, download, upload

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .logo: return "Loki icon"
        case .statusDot: return "Status dot"
        case .temperature: return "Temperature"
        case .fanSpeed: return "Fan speed"
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .download: return "Download"
        case .upload: return "Upload"
        }
    }

}

@Observable
@MainActor
public final class MenuBarLookStore {
    public static let shared = MenuBarLookStore()

    static let itemsKey = "menuBarPillItems"
    static let outlineKey = "menuBarPillShowsOutline"
    static let lookKey = "menuBarLook"
    static let metricKey = "menuBarMetric"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var onChange: (() -> Void)?

    public private(set) var items: Set<MenuBarPillItem>
    public var showsOutline: Bool {
        didSet {
            guard showsOutline != oldValue else { return }
            defaults.set(showsOutline, forKey: Self.outlineKey)
            onChange?()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsOutline = defaults.object(forKey: Self.outlineKey) as? Bool ?? true
        if let stored = defaults.object(forKey: Self.itemsKey) {
            let known = Set((stored as? [String] ?? []).compactMap(MenuBarPillItem.init(rawValue:)))
            items = known.isEmpty ? [.logo] : known
        } else {
            items = Self.migratedItems(defaults: defaults)
            persistItems()
        }
    }

    public func setItem(_ item: MenuBarPillItem, shown: Bool) {
        var next = items
        if shown { next.insert(item) } else { next.remove(item) }
        if next.isEmpty { next = [.logo] }
        guard next != items else { return }
        items = next
        persistItems()
        onChange?()
    }

    public func sampledItems(menuBarVisible: Bool) -> Set<MenuBarPillItem> {
        menuBarVisible ? items.subtracting([.logo]) : []
    }

    private func persistItems() {
        defaults.set(MenuBarPillItem.allCases.filter(items.contains).map(\.rawValue), forKey: Self.itemsKey)
    }

    /// The previous menu bar always included the logo alongside its one selected readout.
    private static func migratedItems(defaults: UserDefaults) -> Set<MenuBarPillItem> {
        switch defaults.string(forKey: lookKey) {
        case "trafficDot": return [.logo, .statusDot]
        case "compactMetric":
            switch defaults.string(forKey: metricKey) {
            case "network": return [.logo, .download, .upload]
            case "temperatureAndFans": return [.logo, .temperature, .fanSpeed]
            default: return [.logo, .cpu, .memory]
            }
        default: return [.logo]
        }
    }
}

struct MenuBarReadout {
    let items: Set<MenuBarPillItem>
    var level: Level? = nil
    var cpuPercent: Double? = nil
    var memoryPercent: Double? = nil
    var downBytesPerSecond: Double? = nil
    var upBytesPerSecond: Double? = nil
    var thermal: ThermalTelemetry? = nil

    /// The readout reuses the stats timer.
    static let refreshInterval: TimeInterval = 1.5
    static let figureSpace: Character = "\u{2007}"

    enum Level: Equatable, Sendable {
        case calm, busy, strained

        var title: String {
            switch self {
            case .calm: return "Calm"
            case .busy: return "Busy"
            case .strained: return "Strained"
            }
        }

        var color: NSColor {
            switch self {
            case .calm: return NSColor(srgbRed: 0.188, green: 0.776, blue: 0.486, alpha: 1)
            case .busy: return NSColor(srgbRed: 0.941, green: 0.663, blue: 0.231, alpha: 1)
            case .strained: return NSColor(srgbRed: 1.0, green: 0.373, blue: 0.341, alpha: 1)
            }
        }
    }

    static let busyCPUPercent = 70.0
    static let strainedCPUPercent = 90.0

    static func level(cpuPercent: Double?, pressure: MemoryPressureLevel) -> Level? {
        switch pressure {
        case .critical: return .strained
        case .warning: return .busy
        case .normal, .unavailable: break
        }
        guard let cpuPercent, cpuPercent.isFinite else { return pressure == .normal ? .calm : nil }
        if cpuPercent >= strainedCPUPercent { return .strained }
        if cpuPercent >= busyCPUPercent { return .busy }
        return .calm
    }

    static func percent(_ value: Double?) -> String {
        guard let value, value.isFinite else { return pad("–", to: 3) + "%" }
        return pad(String(Int(min(100, max(0, value)).rounded())), to: 3) + "%"
    }

    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond, bytesPerSecond.isFinite else { return pad("–", to: 4) + "K" }
        let kb = max(0, bytesPerSecond) / 1024
        let mb = kb / 1024
        let gb = mb / 1024
        let (number, unit): (String, String)
        if gb >= 1 {
            (number, unit) = (gb >= 10 ? String(Int(min(9999, gb.rounded()))) : String(format: "%.1f", gb), "G")
        } else if mb >= 1 {
            (number, unit) = (mb >= 10 ? String(Int(mb.rounded())) : String(format: "%.1f", mb), "M")
        } else {
            (number, unit) = (String(Int(kb.rounded())), "K")
        }
        if unit == "K", number.count > 3 { return pad("1.0", to: 4) + "M" }
        return pad(number, to: 4) + unit
    }

    private static func pad(_ text: String, to width: Int) -> String {
        String(repeating: figureSpace, count: max(0, width - text.count)) + text
    }

    private var degrees: Int? {
        guard let value = thermal?.socTemperatureCelsius, (10...120).contains(value) else { return nil }
        return Int(value.rounded())
    }

    private var rpm: Int? {
        guard let thermal else { return nil }
        let measured = thermal.fans.isEmpty ? thermal.fanRPMs : thermal.fans.map(\.currentRPM)
        return measured.filter { (0...20_000).contains($0) }.max()
    }

    private func figure(for item: MenuBarPillItem) -> String? {
        switch item {
        case .logo, .statusDot: return nil
        case .temperature: return Self.pad(degrees.map(String.init) ?? "–", to: 3) + "°C"
        case .fanSpeed: return Self.pad(rpm.map(String.init) ?? "–", to: 5) + " RPM"
        case .cpu: return "CPU " + Self.percent(cpuPercent)
        case .memory: return "MEM " + Self.percent(memoryPercent)
        case .download: return "↓" + Self.rate(downBytesPerSecond)
        case .upload: return "↑" + Self.rate(upBytesPerSecond)
        }
    }

    var title: String? {
        let figures = MenuBarPillItem.allCases.filter(items.contains).compactMap(figure(for:))
        return figures.isEmpty ? nil : figures.joined(separator: " · ")
    }

    var usesTwoRows: Bool {
        items.subtracting([.logo, .statusDot]).count >= 4
    }

    var accessibilityText: String {
        func spokenPercent(_ value: Double?) -> String {
            guard let value, value.isFinite else { return "reading…" }
            return "\(Int(min(100, max(0, value)).rounded()))%"
        }
        func spokenRate(_ value: Double?) -> String {
            guard let value, value.isFinite else { return "reading…" }
            return NetworkSnapshot.formatRate(max(0, value))
        }
        let missingThermal = thermal == nil ? "reading…" : "unavailable"
        let readings: [String] = MenuBarPillItem.allCases.filter(items.contains).compactMap { item in
            switch item {
            case .logo: return nil
            case .statusDot: return level?.title ?? "Reading…"
            case .temperature: return "Hottest chip sensor " + (degrees.map { "\($0) degrees Celsius" } ?? missingThermal)
            case .fanSpeed: return "Fastest fan " + (rpm.map { "\($0) RPM" } ?? missingThermal)
            case .cpu: return "CPU " + spokenPercent(cpuPercent)
            case .memory: return "Memory " + spokenPercent(memoryPercent)
            case .download: return "Download " + spokenRate(downBytesPerSecond)
            case .upload: return "Upload " + spokenRate(upBytesPerSecond)
            }
        }
        return (["Loki"] + readings).joined(separator: " · ")
    }

    /// Cooling, system load and network each get one column in the two-row readout.
    var figureColumns: [[String]] {
        let pairs: [[MenuBarPillItem]] = [[.temperature, .fanSpeed], [.cpu, .memory], [.download, .upload]]
        return pairs.map { $0.filter(items.contains).compactMap(figure(for:)) }.filter { !$0.isEmpty }
    }
}

struct MenuBarLookPreview: View {
    static let edgeInset: CGFloat = 1
    let readout: MenuBarReadout
    let showsOutline: Bool

    var body: some View {
        HStack(spacing: 3) {
            if readout.items.contains(.logo) {
                LokiMark(color: .primary)
                    .frame(width: 17.5, height: 17.5)
            }
            if readout.items.contains(.statusDot) {
                Circle()
                    .fill(readout.level.map { Color(nsColor: $0.color) } ?? .secondary)
                    .frame(width: 6, height: 6)
            }
            if readout.usesTwoRows {
                let columns = readout.figureColumns
                HStack(spacing: 5) {
                    ForEach(columns.indices, id: \.self) { index in
                        let column = columns[index]
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(column.indices, id: \.self) { row in
                                figure(column[row])
                                    .frame(height: 10)
                            }
                        }
                    }
                }
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
            } else if let title = readout.title {
                figure(title)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
        }
        .foregroundStyle(.primary)
        .lineLimit(1)
        .padding(.horizontal, 5)
        .frame(minWidth: 28, maxHeight: .infinity)
        .fixedSize(horizontal: true, vertical: false)
        .background {
            if showsOutline {
                Capsule().fill(.primary.opacity(0.04))
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.22)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(readout.accessibilityText)
    }

    private func figure(_ text: String) -> some View {
        let digits = text.replacingOccurrences(of: String(MenuBarReadout.figureSpace), with: "")
        return Text(verbatim: digits.replacingOccurrences(of: " · ", with: " · ")).fixedSize()
    }
}
