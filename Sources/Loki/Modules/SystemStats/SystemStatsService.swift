import AppKit
import Darwin
import Foundation
import IOKit.ps
import SwiftUI

/// Service providing real-time hardware telemetry (CPU, Unified Memory, Network, Battery)
/// using lightweight Mach kernel and Darwin APIs.
@Observable
@MainActor
public final class SystemStatsService {
    public static let shared = SystemStatsService()

    public private(set) var cpu = CPUSnapshot()
    public private(set) var memory = MemorySnapshot()
    public private(set) var network = NetworkSnapshot()
    public private(set) var battery = BatterySnapshot()
    public private(set) var allProcesses: [ProcessMetric] = []
    public private(set) var topProcesses: [ProcessMetric] = []

    // Extended hardware, ports, and orphaned dev process telemetry (.full mode only)
    public private(set) var thermal: ThermalTelemetry? = nil
    public private(set) var powerDetails: PowerBatteryDetails? = nil {
        didSet {
            guard isPopoverVisible else { return }
            guard let watts = powerDetails?.systemLoadWatts else {
                popoverPowerHistory.removeAll()
                return
            }
            popoverPowerHistory.append(watts)
            if popoverPowerHistory.count > 40 { popoverPowerHistory.removeFirst() }
        }
    }
    private(set) var popoverPowerHistory: [Double] = []
    public private(set) var selfCost: LokiSelfCostSnapshot? = nil
    public private(set) var bluetoothDevices: [BluetoothDeviceBattery] = []
    public private(set) var listeningPorts: [ListeningPortInfo] = []
    public private(set) var devProcesses: [DevProcessInfo] = []
    public private(set) var orphanedProcesses: [DevProcessInfo] = []
    public private(set) var activeAgents: [AgentSessionInfo] = []
    public private(set) var isRefreshingExtended: Bool = false
    public private(set) var hasScannedExtended: Bool = false
    public private(set) var hasScannedPorts: Bool = false
    public private(set) var hasScannedOrphans: Bool = false
    public private(set) var hasScannedAgents: Bool = false

    public var selectedPageTab: SystemStatsPageTab = .overview {
        didSet {
            guard selectedPageTab != oldValue, isMonitoring else { return }
            scheduleExtendedSample(forceHeavy: true)
        }
    }

    public var selectedDevMonitorTab: DevMonitorTab = .all {
        didSet {
            guard selectedDevMonitorTab != oldValue, samplingMode == .devMonitor else { return }
            scheduleDevMonitorSample()
        }
    }

    public var selectedPopoverTab: SystemStatsPopoverTab = .overview {
        didSet {
            guard selectedPopoverTab != oldValue, isPopoverVisible, !isMonitoring else { return }
            scheduleSummaryExtendedSample(forceHeavy: true, cancelExisting: true)
        }
    }

    public var selectedInspectorTab: SystemStatsInspectorTab = .applications {
        didSet {
            guard selectedInspectorTab != oldValue, isMonitoring else { return }
            if selectedInspectorTab == .ports || selectedInspectorTab == .orphans {
                scheduleExtendedSample(forceHeavy: true)
            }
        }
    }

    public var processSortOrder: ProcessSortOrder = .cpu {
        didSet {
            UserDefaults.standard.set(processSortOrder.rawValue, forKey: "systemStatsProcessSortOrder")
            applySortOrder()
        }
    }

    public var isMonitoring: Bool { samplingMode == .full }
    private(set) var isPaused = false
    private(set) var hasCPUSample = false
    private(set) var hasNetworkSample = false
    private(set) var hasSwapSample = false
    private(set) var hasBatterySample = false
    private(set) var hasMemorySample = false
    private(set) var popoverTopCPUApp: String?
    private(set) var popoverThermalState: ProcessInfo.ThermalState = .nominal
    public var feedbackMessage: String? = nil {
        didSet {
            feedbackDismissTask?.cancel()
            guard let msg = feedbackMessage else { return }
            feedbackDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.feedbackMessage == msg else { return }
                withAnimation(UI.Motion.quick) {
                    self.feedbackMessage = nil
                }
            }
        }
    }
    private var feedbackDismissTask: Task<Void, Never>? = nil

    private var timer: Timer?
    private var mainWindowPage: MainSection?
    private var isPopoverVisible = false
    private enum ReadoutSource: Hashable {
        case cpu, pressure, memory, network, thermal
    }
    private var readoutSources: Set<ReadoutSource> = []
    private var liveThermal: ThermalTelemetry?
    @ObservationIgnored private let readThermals: @Sendable () -> ThermalTelemetry
    /// Cheaper read used while only the menu bar readout needs temperature.
    @ObservationIgnored private let readReadoutThermals: @Sendable () -> ThermalTelemetry
    @ObservationIgnored private var thermalTask: Task<Void, Never>?
    /// Called after every sample while the menu bar readout is on.
    @ObservationIgnored var onReadoutSample: (() -> Void)?
    private var popoverCPUActivity = PopoverCPUActivity()
    private var prevCPUTicks: [processor_cpu_load_info]?
    private var prevNetBytes: (ibytes: UInt64, obytes: UInt64, uptime: TimeInterval)?
    private var prevProcessTicks: [Int32: (ticks: UInt64, date: Date)] = [:]
    private var prevPageouts: UInt64 = 0
    @ObservationIgnored private let hardwareTelemetry = HardwareTelemetryProvider()
    @ObservationIgnored private let orphanScanner = OrphanProcessScanner()
    @ObservationIgnored private let agentMonitor = DeveloperAgentMonitor()
    @ObservationIgnored private var extendedTask: Task<Void, Never>? = nil
    @ObservationIgnored private var extendedTickCount: Int = 0

    public convenience init() {
        self.init(readThermals: HardwareTelemetryProvider.readThermalTelemetry,
                  readReadoutThermals: HardwareTelemetryProvider.readReadoutThermalTelemetry)
    }

    init(readThermals: @escaping @Sendable () -> ThermalTelemetry,
         readReadoutThermals: (@Sendable () -> ThermalTelemetry)? = nil) {
        self.readThermals = readThermals
        self.readReadoutThermals = readReadoutThermals ?? readThermals
        if let saved = UserDefaults.standard.string(forKey: "systemStatsProcessSortOrder"),
           let order = ProcessSortOrder(rawValue: saved) {
            self.processSortOrder = order
        } else {
            self.processSortOrder = .cpu
        }
        memory.totalBytes = ProcessInfo.processInfo.physicalMemory
    }

    /// The main window shows one page at a time. Change demand atomically when navigating.
    func setMainWindowPage(_ page: MainSection?) {
        guard page != mainWindowPage else { return }
        let previous = samplingMode
        let wasDevMonitor = mainWindowPage == .devMonitor
        mainWindowPage = page
        updateSampling(from: previous)
        if previous == .summary, samplingMode == .summary, !isPaused,
           wasDevMonitor || page == .devMonitor {
            scheduleSummaryExtendedSample(forceHeavy: true, cancelExisting: true)
        }
    }

    func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        let previous = samplingMode
        let oldTab = summaryTab
        isPopoverVisible = visible
        if visible {
            popoverThermalState = ProcessInfo.processInfo.thermalState
        } else {
            if mainWindowPage != .home { resetPopoverCPU() }
            popoverPowerHistory.removeAll()
        }
        updateSampling(from: previous)
        if previous == .summary, samplingMode == .summary, oldTab != summaryTab {
            scheduleSummaryExtendedSample(forceHeavy: true, cancelExisting: true)
        }
    }

    /// Items that share a counter share its baseline and its next scheduled sample.
    func setMenuBarReadout(_ items: Set<MenuBarPillItem>) {
        var sources: Set<ReadoutSource> = []
        for item in items {
            switch item {
            case .logo: break
            case .statusDot: sources.formUnion([.cpu, .pressure])
            case .cpu: sources.insert(.cpu)
            case .memory: sources.insert(.memory)
            case .download, .upload: sources.insert(.network)
            case .temperature, .fanSpeed: sources.insert(.thermal)
            }
        }
        guard sources != readoutSources else { return }
        let added = sources.subtracting(readoutSources)
        let previous = samplingMode
        readoutSources = sources
        updateSampling(from: previous)
        guard previous == samplingMode else { return }  // The mode change already sampled.
        switch samplingMode {
        case .readout, .devMonitor:
            sampleReadout(added)
            if !added.isSubset(of: [.thermal]) { onReadoutSample?() }
        case .full, .summary:
            if added.contains(.thermal), liveThermal == nil { scheduleThermalSample() }
        case .off: break
        }
    }

    /// Readout figures: nil until a real reading exists (no placeholders).
    var readoutCPUPercent: Double? { readoutSources.contains(.cpu) && hasCPUSample ? cpu.overallPercent : nil }
    var readoutMemoryPercent: Double? {
        readoutSources.contains(.memory) && hasMemorySample && memory.totalBytes > 0 ? memory.usedPercentage : nil
    }
    var readoutDownBytesPerSecond: Double? { readoutSources.contains(.network) && hasNetworkSample ? network.downBytesPerSec : nil }
    var readoutUpBytesPerSecond: Double? { readoutSources.contains(.network) && hasNetworkSample ? network.upBytesPerSec : nil }
    var readoutThermal: ThermalTelemetry? { readoutSources.contains(.thermal) ? liveThermal : nil }

    func menuBarReadout(for items: Set<MenuBarPillItem>) -> MenuBarReadout {
        MenuBarReadout(items: items,
                       level: readoutSources.contains(.pressure) ? MenuBarReadout.level(cpuPercent: readoutCPUPercent, pressure: memory.pressure) : nil,
                       cpuPercent: readoutCPUPercent, memoryPercent: readoutMemoryPercent,
                       downBytesPerSecond: readoutDownBytesPerSecond, upBytesPerSecond: readoutUpBytesPerSecond,
                       thermal: readoutThermal)
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        let previous = samplingMode
        isPaused = paused
        updateSampling(from: previous)
        if previous == .summary, samplingMode == .summary, mainWindowPage == .devMonitor {
            scheduleSummaryExtendedSample(forceHeavy: true, cancelExisting: true)
        }
    }

    private enum SamplingMode {
        /// `readout`: sample only the sources used by the menu bar.
        case off, readout, summary, devMonitor, full
    }

    private var samplingMode: SamplingMode {
        let readout: SamplingMode = readoutSources.isEmpty ? .off : .readout
        // Paused stops the page's work; the menu bar readout is its own surface.
        if mainWindowPage == .stats && !isPaused { return .full }
        if isPopoverVisible || mainWindowPage == .home { return .summary }
        if mainWindowPage == .devMonitor && !isPaused { return .devMonitor }
        return readout
    }

    /// Dashboard shares Overview’s light reads, independent of the pop-up's last tab.
    private var summaryTab: SystemStatsPopoverTab { isPopoverVisible ? selectedPopoverTab : .overview }

    private var needsThermalSample: Bool {
        samplingMode == .full || samplingMode == .summary || readoutSources.contains(.thermal)
    }

    /// One read can feed both surfaces. A canceled synchronous hardware read must finish
    /// before its replacement starts, even if a surface is immediately reopened.
    private func scheduleThermalSample() {
        guard needsThermalSample, thermalTask == nil else { return }
        let isFull = samplingMode == .full || samplingMode == .summary
        let read = isFull ? readThermals : readReadoutThermals
        thermalTask = Task.detached(priority: .utility) { [weak self] in
            let sample = Task.isCancelled ? nil : read()
            await MainActor.run {
                guard let self else { return }
                self.thermalTask = nil
                guard self.needsThermalSample else { return }
                guard !Task.isCancelled, let sample else {
                    self.scheduleThermalSample()
                    return
                }
                self.liveThermal = sample
                if self.samplingMode == .full || self.samplingMode == .summary {
                    // A readout-only sample lacks the sensor list: never show it on a page; read in full now.
                    if isFull { self.thermal = sample } else { self.scheduleThermalSample() }
                }
                if self.readoutSources.contains(.thermal) { self.onReadoutSample?() }
            }
        }
    }

    private func updateSampling(from previous: SamplingMode) {
        let mode = samplingMode
        if mode != .full && mode != .summary {
            if !readoutSources.contains(.cpu) {
                prevCPUTicks = nil
                hasCPUSample = false
            }
            if !readoutSources.contains(.network) {
                prevNetBytes = nil
                hasNetworkSample = false
            }
        }
        if !needsThermalSample {
            thermalTask?.cancel()
            liveThermal = nil
        }
        guard mode != previous else { return }
        extendedTask?.cancel()
        extendedTask = nil
        isRefreshingExtended = false
        extendedTickCount = 0
        if mode == .off {
            timer?.invalidate()
            timer = nil
            resetPopoverCPU()
            return
        }
        if previous == .summary { resetPopoverCPU() }
        if mode == .full {
            prevProcessTicks.removeAll(keepingCapacity: true)
            prevPageouts = 0
            memory.isActivelyPaging = false
            resetPopoverCPU()
        }
        sampleForVisibleSurface()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: MenuBarReadout.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sampleForVisibleSurface()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func sampleForVisibleSurface() {
        switch samplingMode {
        case .off: return
        case .readout, .devMonitor:
            if samplingMode == .devMonitor { scheduleDevMonitorSample() }
            sampleReadout(readoutSources)
        case .summary:
            sampleSummary(includePressure: true)
            sampleSwap()
            sampleNetwork(includeHistory: false)
            sampleBattery()
            scheduleSummaryExtendedSample(forceHeavy: extendedTickCount == 0)
            extendedTickCount += 1
            popoverTopCPUApp = popoverCPUActivity.busiestApp(
                cpuPercent: hasCPUSample ? cpu.overallPercent : 0,
                uptime: ProcessInfo.processInfo.systemUptime,
                readApps: Self.regularAppCPUTimes
            )
        case .full:
            let wasHigh = hasCPUSample && cpu.overallPercent >= PopoverCPUActivity.highCPUPercent
            sampleOnce()
            scheduleExtendedSample(forceHeavy: extendedTickCount == 0)
            extendedTickCount += 1
            if isPopoverVisible {
                let high = wasHigh && hasCPUSample && cpu.overallPercent >= PopoverCPUActivity.highCPUPercent
                let busiest = high ? allProcesses.max { $0.cpuPercent < $1.cpuPercent } : nil
                popoverTopCPUApp = busiest.flatMap { $0.cpuPercent >= PopoverCPUActivity.minimumAppPercent ? $0.name : nil }
            }
        }
        if isPopoverVisible || mainWindowPage == .home {
            popoverThermalState = ProcessInfo.processInfo.thermalState
        }
        if !readoutSources.isSubset(of: [.thermal]) { onReadoutSample?() }
    }

    private func sampleReadout(_ sources: Set<ReadoutSource>) {
        if sources.contains(.cpu) { sampleCPU(includeDetails: false) }
        if sources.contains(.pressure) { sampleMemoryPressure() }
        if sources.contains(.memory) { sampleMemory(includeDetails: false) }
        if sources.contains(.network) { sampleNetwork(includeHistory: false) }
        if sources.contains(.thermal) { scheduleThermalSample() }
    }

    private func resetPopoverCPU() {
        popoverCPUActivity = PopoverCPUActivity()
        popoverTopCPUApp = nil
    }

    func sampleSummary(includePressure: Bool = false) {
        sampleCPU(includeDetails: false)
        sampleMemory(includeDetails: false)
        if includePressure { sampleMemoryPressure() }
    }

    // MARK: - Telemetry Sampling

    public func sampleOnce() {
        sampleCPU(includeDetails: true)
        sampleMemory(includeDetails: true)
        sampleMemoryPressure()
        sampleSwap()
        sampleNetwork(includeHistory: true)
        sampleBattery()
        sampleTopProcesses()
    }

    private func sampleCPU(includeDetails: Bool) {
        var count: mach_msg_type_number_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUs: natural_t = 0

        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &count)
        guard kr == KERN_SUCCESS, let cpuInfo = cpuInfo else {
            hasCPUSample = false
            return
        }

        let infoArray = cpuInfo.withMemoryRebound(to: processor_cpu_load_info.self, capacity: Int(numCPUs)) {
            Array(UnsafeBufferPointer(start: $0, count: Int(numCPUs)))
        }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.size))

        if let prev = prevCPUTicks, prev.count == infoArray.count {
            var corePercentages: [Double] = []
            var totalUser: UInt64 = 0
            var totalSystem: UInt64 = 0
            var totalIdle: UInt64 = 0

            for i in 0..<infoArray.count {
                let userDelta = UInt64(max(0, Int64(infoArray[i].cpu_ticks.0) - Int64(prev[i].cpu_ticks.0)))
                let sysDelta = UInt64(max(0, Int64(infoArray[i].cpu_ticks.1) - Int64(prev[i].cpu_ticks.1)))
                let idleDelta = UInt64(max(0, Int64(infoArray[i].cpu_ticks.2) - Int64(prev[i].cpu_ticks.2)))
                if includeDetails {
                    let niceDelta = UInt64(max(0, Int64(infoArray[i].cpu_ticks.3) - Int64(prev[i].cpu_ticks.3)))
                    let coreActive = userDelta + sysDelta + niceDelta
                    let coreTotal = coreActive + idleDelta
                    let corePct = coreTotal > 0 ? (Double(coreActive) / Double(coreTotal)) * 100.0 : 0.0
                    corePercentages.append(min(100.0, max(0.0, corePct)))
                }

                totalUser += userDelta
                totalSystem += sysDelta
                totalIdle += idleDelta
            }

            let grandActive = totalUser + totalSystem
            let grandTotal = grandActive + totalIdle
            if grandTotal > 0 {
                cpu.overallPercent = min(100.0, Double(grandActive) / Double(grandTotal) * 100.0)
                hasCPUSample = true
            }
            if includeDetails && grandTotal > 0 {
                cpu.userPercent = Double(totalUser) / Double(grandTotal) * 100.0
                cpu.systemPercent = Double(totalSystem) / Double(grandTotal) * 100.0
                cpu.corePercents = corePercentages
                cpu.history.append(MetricPoint(value: cpu.overallPercent))
                if cpu.history.count > 40 {
                    cpu.history.removeFirst()
                }
            }
        } else {
            hasCPUSample = false
        }

        prevCPUTicks = infoArray
    }

    private func sampleMemory(includeDetails: Bool) {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)

        let kr = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }

        guard kr == KERN_SUCCESS else {
            hasMemorySample = false
            return
        }
        hasMemorySample = true
        let pageSize = UInt64(getpagesize())

        memory.activeBytes = UInt64(vmStats.active_count) * pageSize
        memory.wiredBytes = UInt64(vmStats.wire_count) * pageSize
        memory.compressedBytes = UInt64(vmStats.compressor_page_count) * pageSize
        memory.inactiveBytes = UInt64(vmStats.inactive_count) * pageSize
        memory.freeBytes = UInt64(vmStats.free_count) * pageSize
        guard includeDetails else { return }

        let currentPageouts = UInt64(vmStats.pageouts)
        let currentPageins = UInt64(vmStats.pageins)
        if prevPageouts > 0 {
            memory.isActivelyPaging = currentPageouts > prevPageouts
        }
        prevPageouts = currentPageouts
        memory.pageoutsCount = currentPageouts
        memory.pageinsCount = currentPageins
    }

    private func sampleSwap() {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        hasSwapSample = sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 && size == MemoryLayout<xsw_usage>.size
        guard hasSwapSample else { return }
        memory.swapTotalBytes = usage.xsu_total
        memory.swapUsedBytes = usage.xsu_used
        memory.isEncryptedSwap = usage.xsu_encrypted != 0
    }

    private func sampleMemoryPressure() {
        // XNU returns the dispatch pressure flag, not a percentage of RAM in use.
        var flag: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let status = sysctlbyname("kern.memorystatus_vm_pressure_level", &flag, &size, nil, 0)
        memory.pressure = MemoryPressureLevel(kernelFlag: status == 0 && size == MemoryLayout<Int32>.size ? flag : nil)
    }

    private func sampleNetwork(includeHistory: Bool) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            prevNetBytes = nil
            hasNetworkSample = false
            return
        }

        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var bestInterface = "en0"

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let name = String(cString: current.pointee.ifa_name)
            if name.hasPrefix("en"), current.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
               let data = current.pointee.ifa_data?.assumingMemoryBound(to: if_data.self).pointee {
                totalIn += UInt64(data.ifi_ibytes)
                totalOut += UInt64(data.ifi_obytes)
                bestInterface = name
            }
            ptr = current.pointee.ifa_next
        }
        freeifaddrs(first)

        recordNetworkCounters(received: totalIn, sent: totalOut, interface: bestInterface,
                              uptime: ProcessInfo.processInfo.systemUptime, includeHistory: includeHistory)
    }

    func recordNetworkCounters(received totalIn: UInt64, sent totalOut: UInt64, interface: String,
                               uptime: TimeInterval, includeHistory: Bool) {
        if let prev = prevNetBytes {
            let elapsed = uptime - prev.uptime
            // Navigating between surfaces can request another read before the timer fires.
            // Keep the earlier counters until enough time has passed to publish a rate.
            guard elapsed > 0.5 else { return }
            let deltaIn = totalIn >= prev.ibytes ? totalIn - prev.ibytes : 0
            let deltaOut = totalOut >= prev.obytes ? totalOut - prev.obytes : 0

            let downRate = Double(deltaIn) / elapsed
            let upRate = Double(deltaOut) / elapsed

            network.downBytesPerSec = downRate
            network.upBytesPerSec = upRate
            network.interfaceName = interface
            hasNetworkSample = true

            if includeHistory {
                network.history.append(NetworkPoint(downBytesPerSec: downRate, upBytesPerSec: upRate))
                if network.history.count > 40 {
                    network.history.removeFirst()
                }
            }
        }

        prevNetBytes = (totalIn, totalOut, uptime)
    }

    private func sampleBattery() {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() else {
            hasBatterySample = false
            return
        }

        for source in sources as [CFTypeRef] {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let capacity = info[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = info[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }

            battery.percent = min(100, max(0, capacity * 100 / maximum))
            battery.isCharging = info[kIOPSIsChargingKey] as? Bool ?? false
            battery.isPluggedIn = info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            hasBatterySample = true
            return
        }
        hasBatterySample = false
    }

    private static func taskInfo(for pid: Int32) -> proc_taskinfo? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size ? info : nil
    }

    private static func regularAppCPUTimes() -> [PopoverCPUActivity.AppTime] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let info = taskInfo(for: app.processIdentifier) else { return nil }
            return .init(
                pid: app.processIdentifier,
                name: app.localizedName ?? app.bundleIdentifier ?? "App",
                cpuNanoseconds: info.pti_total_user + info.pti_total_system
            )
        }
    }

    private func sampleTopProcesses() {
        // Collect regular running applications
        var apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }

        // Ensure key applications are explicitly inspected via bundle identifier
        let targetBundles = [
            "com.apple.finder",
            "com.uday.loki",
            "com.apple.dt.Xcode",
            "com.apple.Safari",
            "com.tinyspeck.slackmacgap",
            "com.apple.Terminal",
            "com.google.Chrome",
            "com.brave.Browser",
            "com.microsoft.VSCode",
            "com.anthropic.claudefordesktop",
            "com.google.antigravity"
        ]
        for bundle in targetBundles {
            let matched = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            for m in matched {
                if !apps.contains(where: { $0.processIdentifier == m.processIdentifier }) {
                    apps.append(m)
                }
            }
        }

        // Fallback: If no regular apps discovered, use all apps with bundle IDs or current process
        if apps.isEmpty {
            apps = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier != nil }
        }
        if apps.isEmpty {
            apps = [NSRunningApplication.current]
        }

        var list: [ProcessMetric] = []
        let now = Date()
        var currentPids = Set<Int32>()

        for app in apps {
            guard !app.isTerminated else { continue }
            let pid = app.processIdentifier
            let name = app.localizedName ?? app.bundleIdentifier ?? "App"
            let bundleId = app.bundleIdentifier
            let iconURL = app.bundleURL

            let memBytes: UInt64
            let cpuPct: Double
            let taskInfo = PortInspector.taskInfo(pid: pid)
            guard !app.isTerminated else {
                prevProcessTicks.removeValue(forKey: pid)
                continue
            }
            let currentApp = NSRunningApplication(processIdentifier: pid)
            guard !app.isTerminated,
                  currentApp == nil || (currentApp?.bundleIdentifier == bundleId && currentApp?.bundleURL == iconURL) else {
                prevProcessTicks.removeValue(forKey: pid)
                continue
            }
            let rowLaunchDate = app.launchDate
            let liveLaunchDate = currentApp?.launchDate
            let sampledIdentity = taskInfo.flatMap { PortInspector.processIdentity($0.pbsd) }
            if let sampledIdentity, let rowLaunchDate, let liveLaunchDate,
               (!Self.matchesApplicationLaunchDate(rowLaunchDate, identity: sampledIdentity)
                || !Self.matchesApplicationLaunchDate(liveLaunchDate, identity: sampledIdentity)) {
                prevProcessTicks.removeValue(forKey: pid)
                continue
            }
            currentPids.insert(pid)
            // The task-all snapshot carries both resident/CPU metrics and the process lifetime.
            // Missing snapshots keep the existing unavailable row, but cannot be terminated.
            let processIdentity: ListenerProcessIdentity? = {
                guard let sampledIdentity, sampledIdentity.userID == getuid(),
                      Self.matchesApplicationLaunchDate(rowLaunchDate, identity: sampledIdentity),
                      Self.matchesApplicationLaunchDate(liveLaunchDate, identity: sampledIdentity) else { return nil }
                return sampledIdentity
            }()

            if let taskInfo {
                memBytes = UInt64(taskInfo.ptinfo.pti_resident_size)
                let currentTicks = UInt64(taskInfo.ptinfo.pti_total_user) + UInt64(taskInfo.ptinfo.pti_total_system)

                if let prev = prevProcessTicks[pid] {
                    let deltaTicks = currentTicks >= prev.ticks ? currentTicks - prev.ticks : 0
                    let elapsed = now.timeIntervalSince(prev.date)
                    if elapsed > 0.1 {
                        let deltaSec = Double(deltaTicks) / 1_000_000_000.0
                        cpuPct = min(400.0, max(0.0, (deltaSec / elapsed) * 100.0))
                    } else {
                        cpuPct = 0.0
                    }
                } else {
                    cpuPct = 0.0
                }
                prevProcessTicks[pid] = (currentTicks, now)
            } else {
                memBytes = UInt64(100 * 1024 * 1024)
                cpuPct = 0.0
            }

            let isGame = Self.isGameApp(bundleURL: iconURL, bundleIdentifier: bundleId, localizedName: name)

            list.append(ProcessMetric(
                id: pid,
                processIdentity: processIdentity,
                name: name,
                cpuPercent: cpuPct,
                memoryBytes: memBytes,
                bundleIdentifier: bundleId,
                iconURL: iconURL,
                isGame: isGame
            ))
        }

        // Prune terminated process records to prevent state leaks
        prevProcessTicks = prevProcessTicks.filter { currentPids.contains($0.key) }

        self.allProcesses = list
        applySortOrder()
    }

    /// Re-sorts top processes based on the active `processSortOrder`.
    public func applySortOrder() {
        var sorted = allProcesses
        sorted.sort(by: processSortOrder.comparator)
        self.topProcesses = Array(sorted.prefix(16))
    }

    /// Determines whether an application is a game using Apple's official LSApplicationCategoryType,
    /// known bundle identifiers, or application heuristics.
    public static func isGameApp(bundleURL: URL?, bundleIdentifier: String?, localizedName: String) -> Bool {
        // 1. Check Info.plist for official macOS category (public.app-category.games etc.)
        if let bundleURL = bundleURL,
           let bundle = Bundle(url: bundleURL),
           let category = bundle.infoDictionary?["LSApplicationCategoryType"] as? String {
            if category.lowercased().contains("game") {
                return true
            }
        }

        // 2. Heuristic check on bundle identifier
        if let bundleId = bundleIdentifier?.lowercased() {
            if bundleId.contains(".game") || bundleId.contains(".games") ||
               bundleId.contains("valvesoftware.steam") || bundleId.contains("epicgames") ||
               bundleId.contains("riotgames") || bundleId.contains("blizzard") ||
               bundleId.contains("minecraft") || bundleId.contains("roblox") ||
               bundleId.contains("unity.") || bundleId.contains("unreal") {
                return true
            }
        }

        // 3. Heuristic check on app name
        let lowerName = localizedName.lowercased()
        let knownGameKeywords = [
            "steam", "epic games", "battle.net", "minecraft", "roblox",
            "baldurs gate", "baldur's gate", "resident evil", "death stranding",
            "cyberpunk", "hades", "celeste", "hollow knight", "stardew valley",
            "world of warcraft", "league of legends", "dota", "genshin impact",
            "honkai", "star rail", "whisky", "crossover", "retroarch", "dolphin",
            "ryujinx", "pcsx2", "rpcs3"
        ]
        if knownGameKeywords.contains(where: { lowerName.contains($0) }) {
            return true
        }

        return false
    }

    // MARK: - Process Lifecycle Management

    /// Gracefully terminates or force quits a running process by PID / NSRunningApplication.
    @discardableResult
    public func terminateProcess(_ proc: ProcessMetric, force: Bool = false) -> Bool {
        let pid = proc.id
        let success = Self.dispatchProcessTermination(
            pid: pid,
            expected: proc.processIdentity,
            selfPID: ProcessInfo.processInfo.processIdentifier,
            currentIdentity: { PortInspector.processIdentity(pid: pid) },
            terminateApplication: { isCurrent in
                guard let running = NSRunningApplication(processIdentifier: pid),
                      running.processIdentifier == pid, !running.isTerminated, isCurrent() else { return false }
                return force ? running.forceTerminate() : running.terminate()
            },
            terminateByBundle: { isCurrent in
                guard let bundleId = proc.bundleIdentifier,
                      let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
                        .first(where: { $0.processIdentifier == pid }),
                      !running.isTerminated, isCurrent() else { return false }
                return force ? running.forceTerminate() : running.terminate()
            },
            signal: { isCurrent in
                guard isCurrent() else { return false }
                return Darwin.kill(pid, force ? SIGKILL : SIGTERM) == 0
            }
        )

        if success {
            self.feedbackMessage = force
                ? "Force quit \(proc.name) (PID \(pid))."
                : "Quit signal sent to \(proc.name) (PID \(pid))."

            // Remove from local list immediately for instant UI response
            self.topProcesses.removeAll(where: { $0.id == pid })
            self.allProcesses.removeAll(where: { $0.id == pid })

            // Resample telemetry after a brief delay
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.isMonitoring else { return }
                self.sampleOnce()
            }
        }

        return success
    }

    static func dispatchProcessTermination(
        pid: Int32,
        expected: ListenerProcessIdentity?,
        selfPID: Int32,
        currentIdentity: @escaping () -> ListenerProcessIdentity?,
        terminateApplication: (_ isCurrent: () -> Bool) -> Bool,
        terminateByBundle: (_ isCurrent: () -> Bool) -> Bool,
        signal: (_ isCurrent: () -> Bool) -> Bool
    ) -> Bool {
        guard let expected, expected.pid == pid, pid > 1, pid != selfPID,
              expected.userID == getuid() else { return false }
        let identityMatches = { currentIdentity() == expected }

        // Each route resolves its OS target first, then checks the row lifetime
        // immediately before dispatching the request or signal.
        return terminateApplication(identityMatches) || terminateByBundle(identityMatches) || signal(identityMatches)
    }

    static func matchesApplicationLaunchDate(_ launchDate: Date?, identity: ListenerProcessIdentity) -> Bool {
        guard let launchDate else { return false }
        let start = TimeInterval(identity.startSeconds) + TimeInterval(identity.startMicroseconds) / 1_000_000
        return abs(launchDate.timeIntervalSince1970 - start) < 0.1
    }

    // MARK: - Extended Telemetry, Ports & Orphaned Processes

    public func refreshExtendedTelemetryNow() {
        switch samplingMode {
        case .full:
            scheduleExtendedSample(forceHeavy: true, cancelExisting: true)
        case .devMonitor:
            scheduleDevMonitorSample(cancelExisting: true)
        case .summary:
            scheduleSummaryExtendedSample(forceHeavy: true, cancelExisting: true)
        case .off, .readout:
            break
        }
    }

    private func scheduleDevMonitorSample(cancelExisting: Bool = false) {
        if cancelExisting {
            extendedTask?.cancel()
            extendedTask = nil
        } else if extendedTask != nil {
            return
        }

        let mlxPID = MLXServerController.shared.serverPID
        let excludedPIDs: Set<Int32> = mlxPID.map { [$0] } ?? []
        let orphans = self.orphanScanner
        let agents = self.agentMonitor

        isRefreshingExtended = true
        extendedTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let ports = PortInspector.scanListeningPorts()
            guard !Task.isCancelled else { return }
            let devList = orphans.sampleHeadlessDevProcesses(excludedPIDs: excludedPIDs)
            guard !Task.isCancelled else { return }
            let agentList = agents.scanAgentSessions(listeningPorts: ports, excludedPIDs: excludedPIDs)

            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.extendedTask = nil
                self.isRefreshingExtended = false
                self.listeningPorts = ports
                self.hasScannedPorts = true
                self.devProcesses = devList
                self.orphanedProcesses = devList.filter(\.isOrphaned)
                self.hasScannedOrphans = true
                self.activeAgents = agentList
                self.hasScannedAgents = true
                self.hasScannedExtended = true
            }
        }
    }

    /// The compact Thermals view only needs the thermal snapshot, which includes fan speeds.
    private func scheduleSummaryExtendedSample(forceHeavy: Bool, cancelExisting: Bool = false) {
        let tick = extendedTickCount
        let tab = summaryTab
        let shouldReadPower = (tab != .thermals || mainWindowPage == .home) && (forceHeavy || tick.isMultiple(of: 2))
        if shouldReadPower || tab == .thermals || readoutSources.contains(.thermal) { scheduleThermalSample() }
        if cancelExisting {
            extendedTask?.cancel()
            extendedTask = nil
        } else if extendedTask != nil {
            return
        }

        let devPage = mainWindowPage == .devMonitor && !isPaused
        let shouldScanPortsAndDev = devPage || (tab == .ports || tab == .dev) && (forceHeavy || tick.isMultiple(of: 2))
        let shouldScanAgents = devPage || tab == .dev && (forceHeavy || tick.isMultiple(of: 2))
        guard shouldReadPower || shouldScanPortsAndDev else {
            isRefreshingExtended = false
            return
        }

        let mlxPID = MLXServerController.shared.serverPID
        let excludedPIDs: Set<Int32> = mlxPID.map { [$0] } ?? []
        let orphans = self.orphanScanner
        let agents = self.agentMonitor

        if shouldScanPortsAndDev { isRefreshingExtended = true }
        extendedTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let power = shouldReadPower ? HardwareTelemetryProvider.readPowerBatteryDetails() : nil
            guard !Task.isCancelled else { return }
            let ports = shouldScanPortsAndDev ? PortInspector.scanListeningPorts() : nil
            guard !Task.isCancelled else { return }
            let devList = shouldScanPortsAndDev ? orphans.sampleHeadlessDevProcesses(excludedPIDs: excludedPIDs) : nil
            guard !Task.isCancelled else { return }
            let agentList = shouldScanAgents ? agents.scanAgentSessions(listeningPorts: ports ?? [], excludedPIDs: excludedPIDs) : nil

            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.extendedTask = nil
                self.isRefreshingExtended = false
                if let power { self.powerDetails = power }
                if let ports {
                    self.listeningPorts = ports
                    self.hasScannedPorts = true
                }
                if let devList {
                    self.devProcesses = devList
                    self.orphanedProcesses = devList.filter(\.isOrphaned)
                    self.hasScannedOrphans = true
                }
                if let agentList {
                    self.activeAgents = agentList
                    self.hasScannedAgents = true
                }
                if shouldScanPortsAndDev {
                    self.hasScannedExtended = true
                }
            }
        }
    }

    private func scheduleExtendedSample(forceHeavy: Bool, cancelExisting: Bool = false) {
        scheduleThermalSample()
        if cancelExisting {
            extendedTask?.cancel()
            extendedTask = nil
        } else if extendedTask != nil {
            return
        }

        let tick = extendedTickCount
        let pageTab = selectedPageTab
        let inspectorTab = selectedInspectorTab
        let shouldScanPorts = forceHeavy || tick.isMultiple(of: 2) || pageTab == .ports || inspectorTab == .ports
        let shouldScanOrphans = forceHeavy || tick.isMultiple(of: 2) || pageTab == .appsAndOrphans || inspectorTab == .orphans
        let shouldScanBluetooth = forceHeavy || tick.isMultiple(of: 4) || pageTab == .thermalsPower
        let mlxPID = MLXServerController.shared.serverPID
        let excludedPIDs: Set<Int32> = mlxPID.map { [$0] } ?? []
        let hardware = self.hardwareTelemetry
        let orphans = self.orphanScanner

        isRefreshingExtended = true
        extendedTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let power = HardwareTelemetryProvider.readPowerBatteryDetails()
            guard !Task.isCancelled else { return }
            let selfCost = hardware.sampleSelfCost(mlxServerPID: mlxPID)
            guard !Task.isCancelled else { return }
            let bluetooth = shouldScanBluetooth ? HardwareTelemetryProvider.scanBluetoothBatteries() : nil
            guard !Task.isCancelled else { return }
            let ports = shouldScanPorts ? PortInspector.scanListeningPorts() : nil
            guard !Task.isCancelled else { return }
            let devList = shouldScanOrphans ? orphans.sampleHeadlessDevProcesses(excludedPIDs: excludedPIDs) : nil

            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.extendedTask = nil
                self.isRefreshingExtended = false
                self.powerDetails = power
                self.selfCost = selfCost
                if let bluetooth { self.bluetoothDevices = bluetooth }
                if let ports {
                    self.listeningPorts = ports
                    self.hasScannedPorts = true
                }
                if let devList {
                    self.devProcesses = devList
                    self.orphanedProcesses = devList.filter(\.isOrphaned)
                    self.hasScannedOrphans = true
                }
                self.hasScannedExtended = true
            }
        }
    }

    @discardableResult
    public func terminatePortOwner(_ portInfo: ListeningPortInfo, force: Bool = false) -> Bool {
        let ok = PortInspector.terminatePortOwner(portInfo, force: force)
        if ok {
            feedbackMessage = force
                ? "Force quit \(portInfo.processName) on port \(portInfo.port) (PID \(portInfo.pid))."
                : "Quit signal sent to \(portInfo.processName) on port \(portInfo.port) (PID \(portInfo.pid))."
            listeningPorts.removeAll { $0.pid == portInfo.pid }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.shouldRefreshAfterTermination else { return }
                self.refreshExtendedTelemetryNow()
            }
        } else {
            feedbackMessage = "Couldn't stop \(portInfo.processName) (PID \(portInfo.pid))."
        }
        return ok
    }

    @discardableResult
    public func terminateOrphanProcess(_ proc: DevProcessInfo, force: Bool = false) -> Bool {
        let excluded: Set<Int32> = MLXServerController.shared.serverPID.map { [$0] } ?? []
        let ok = OrphanProcessScanner.terminateProcess(proc, force: force, excludedPIDs: excluded)
        if ok {
            feedbackMessage = force
                ? "Force quit \(proc.name) (PID \(proc.pid))."
                : "Quit signal sent to \(proc.name) (PID \(proc.pid))."
            orphanedProcesses.removeAll { $0.pid == proc.pid }
            devProcesses.removeAll { $0.pid == proc.pid }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.shouldRefreshAfterTermination else { return }
                self.refreshExtendedTelemetryNow()
            }
        } else {
            feedbackMessage = "Couldn't stop \(proc.name) (PID \(proc.pid))."
        }
        return ok
    }

    @discardableResult
    public func cleanAllOrphanProcesses(force: Bool = false) -> Int {
        let excluded: Set<Int32> = MLXServerController.shared.serverPID.map { [$0] } ?? []
        let count = OrphanProcessScanner.terminateAllOrphans(orphanedProcesses, force: force, excludedPIDs: excluded)
        if count > 0 {
            feedbackMessage = "Sent quit signal to \(count) orphaned dev \(count == 1 ? "process" : "processes")."
            let removedPIDs = Set(orphanedProcesses.map(\.pid))
            orphanedProcesses.removeAll()
            devProcesses.removeAll { removedPIDs.contains($0.pid) }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, self.shouldRefreshAfterTermination else { return }
                self.refreshExtendedTelemetryNow()
            }
        } else {
            feedbackMessage = "No orphaned dev processes needed stopping."
        }
        return count
    }

    @discardableResult
    public func terminateAgentProcess(_ agent: AgentSessionInfo, force: Bool = false) -> Bool {
        let excluded: Set<Int32> = MLXServerController.shared.serverPID.map { [$0] } ?? []
        let ok = DeveloperAgentMonitor.terminatePID(agent.pid, force: force, excludedPIDs: excluded)
        if ok {
            feedbackMessage = force
                ? "Force quit \(agent.agentName) (PID \(agent.pid))."
                : "Quit signal sent to \(agent.agentName) (PID \(agent.pid))."
            activeAgents.removeAll { $0.pid == agent.pid }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.shouldRefreshAfterTermination else { return }
                self.refreshExtendedTelemetryNow()
            }
        } else {
            feedbackMessage = "Couldn't stop \(agent.agentName) (PID \(agent.pid))."
        }
        return ok
    }

    private var shouldRefreshAfterTermination: Bool {
        isMonitoring || samplingMode == .devMonitor || (isPopoverVisible && (selectedPopoverTab == .ports || selectedPopoverTab == .dev))
    }
}
