import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Loki

@MainActor
struct SystemStatsTests {

    @Test func memoryPressure_levelsAndColors() {
        #expect(MemoryPressureLevel.normal.rawValue == "Normal")
        #expect(MemoryPressureLevel.warning.rawValue == "Warning")
        #expect(MemoryPressureLevel.critical.rawValue == "Critical")
    }

    @Test(arguments: [(Int32(1), MemoryPressureLevel.normal), (2, .warning), (4, .critical),
                      (0, .unavailable), (3, .unavailable), (8, .unavailable)])
    func memoryPressureUsesTheKernelStateIndependentlyOfRAMUsage(flag: Int32, expected: MemoryPressureLevel) {
        for usedBytes: UInt64 in [200, 950] {
            var snapshot = MemorySnapshot()
            snapshot.totalBytes = 1000
            snapshot.activeBytes = usedBytes
            snapshot.pressure = MemoryPressureLevel(kernelFlag: flag)
            #expect(snapshot.pressure == expected)
        }
        #expect(MemoryPressureLevel(kernelFlag: nil) == .unavailable)
        #expect(MemorySnapshot().pressure == .unavailable)
    }

    @Test func memorySnapshot_usedBytesAndPercentage() {
        var mem = MemorySnapshot()
        mem.totalBytes = 16_000_000_000
        mem.wiredBytes = 2_000_000_000
        mem.activeBytes = 4_000_000_000
        mem.compressedBytes = 2_000_000_000
        mem.freeBytes = 8_000_000_000

        #expect(mem.usedBytes == 8_000_000_000)
        #expect(mem.usedPercentage == 50.0)
    }

    @Test func service_samplingAndHistoryRetention() {
        let service = SystemStatsService.shared
        service.sampleOnce()

        #expect(service.memory.totalBytes > 0)
        #expect(service.battery.percent >= 0 && service.battery.percent <= 100)

        // History capacity should be bounded to 40 data points
        #expect(service.cpu.history.count <= 40)
        #expect(service.network.history.count <= 40)

        // Monitoring lifecycle
        service.setMainWindowPage(.stats)
        #expect(service.isMonitoring == true)
        service.setMainWindowPage(nil)
        #expect(service.isMonitoring == false)
    }

    @Test func service_sampleTopProcessesPopulated() {
        let service = SystemStatsService.shared
        service.sampleOnce()

        #expect(!service.topProcesses.isEmpty)
        if let proc = service.topProcesses.first {
            #expect(proc.id > 0)
            #expect(!proc.name.isEmpty)
        }
    }

    @Test func cpuTelemetryHistoryStaysBoundedDuringRepeatedSampling() async throws {
        let service = SystemStatsService()
        service.sampleOnce()
        #expect(service.cpu.history.isEmpty)
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(30))
            service.sampleOnce()
        }

        // A long monitoring session must not retain every past sample.
        #expect(service.cpu.history.count == 40)
    }

    @Test func visibleSystemStatsRenderWithLivePausedAndResumedHistory() async throws {
        let service = SystemStatsService()
        let frame = NSRect(x: 0, y: 0, width: 1140, height: 850)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: SystemStatsView(service: service).preferredColorScheme(.dark))
        hosting.frame = frame
        window.contentView = hosting
        let snapshotDirectory = ProcessInfo.processInfo.environment["LOKI_SYSTEM_STATS_SNAPSHOT_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        if let snapshotDirectory {
            try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        }
        func capture(_ state: String) throws {
            hosting.layoutSubtreeIfNeeded()
            let image = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: image)
            let png = try #require(image.representation(using: .png, properties: [:]))
            if let snapshotDirectory {
                try png.write(to: snapshotDirectory.appendingPathComponent("stats-\(state).png"))
            }
        }

        service.setMainWindowPage(.stats)
        defer {
            service.setMainWindowPage(nil)
            service.setPopoverVisible(false)
        }
        await waitUntil(polls: 300, every: .milliseconds(100)) {
            service.cpu.history.count >= 2 && service.network.history.count >= 2
        }
        let cpuStart = try #require(service.cpu.history.first)
        let networkStart = try #require(service.network.history.first)
        let cpuRunning = try #require(service.cpu.history.last)
        let networkRunning = try #require(service.network.history.last)
        #expect(cpuRunning.timestamp > cpuStart.timestamp)
        #expect(networkRunning.timestamp > networkStart.timestamp)
        try capture("monitoring")

        service.setPopoverVisible(true)
        service.setPaused(true)

        // The open popover can keep its readouts live without advancing the paused charts.
        try await Task.sleep(for: .seconds(1.8))
        #expect(service.cpu.history.last?.id == cpuRunning.id)
        #expect(service.network.history.last?.id == networkRunning.id)
        #expect(service.hasCPUSample)
        #expect(service.hasNetworkSample)
        try capture("paused")

        service.setPaused(false)
        await waitUntil(polls: 300, every: .milliseconds(100)) {
            service.cpu.history.last?.id != cpuRunning.id && service.network.history.last?.id != networkRunning.id
        }
        #expect(service.cpu.history.last?.id != cpuRunning.id)
        #expect(service.network.history.last?.id != networkRunning.id)
        try capture("resumed")
    }

    @Test func dashboardSharesLightSamplingWithoutFollowingAClosedPopoverIntoDevScans() async throws {
        let service = SystemStatsService()
        service.selectedPopoverTab = .dev
        service.setMainWindowPage(.home)
        defer { service.setMainWindowPage(nil); service.setPopoverVisible(false) }
        await waitUntil(polls: 300, every: .milliseconds(100)) { service.powerDetails != nil && service.hasNetworkSample }
        #expect(service.powerDetails != nil)
        #expect(service.hasNetworkSample)
        #expect(!service.hasScannedExtended)
        #expect(service.allProcesses.isEmpty)
        #expect(service.cpu.history.isEmpty)

        // Either surface can close first without losing the other surface’s network baseline.
        service.selectedPopoverTab = .overview
        service.setPopoverVisible(true)
        service.setMainWindowPage(nil)
        #expect(service.hasNetworkSample)
        service.setMainWindowPage(.home)
        service.setPopoverVisible(false)
        #expect(service.hasNetworkSample)

        service.setPaused(true)
        service.setMainWindowPage(.stats)
        #expect(!service.isMonitoring)
        #expect(!service.hasNetworkSample)
    }

    @Test func popoverSamplesSummaryAndLeavesFullHistoryAlone() async throws {
        let service = SystemStatsService()
        #expect(service.memory.usedBytes == 0)
        #expect(!service.hasSwapSample)
        #expect(service.allProcesses.isEmpty)

        service.setPopoverVisible(true)
        defer { service.setPopoverVisible(false) }
        #expect(service.memory.usedBytes > 0)
        #expect(service.hasSwapSample)
        #expect(!service.hasNetworkSample)
        await waitUntil(polls: 300, every: .milliseconds(100)) { service.hasNetworkSample }
        #expect(service.hasNetworkSample)
        #expect(service.cpu.corePercents.isEmpty)
        #expect(service.cpu.history.isEmpty)
        #expect(service.network.history.isEmpty)
        #expect(service.allProcesses.isEmpty)

        service.setPopoverVisible(false)
        service.setPopoverVisible(true)
        #expect(!service.hasNetworkSample)

        service.setMainWindowPage(.stats)
        #expect(service.isMonitoring)
        #expect(!service.allProcesses.isEmpty)
        service.setPaused(true)
        service.setMainWindowPage(nil)
        let lastFullSample = service.cpu.history.last?.id
        #expect(service.cpu.history.last?.id == lastFullSample)
        service.setMainWindowPage(.stats)
        #expect(!service.isMonitoring)
        #expect(service.isPaused)
        service.setMainWindowPage(nil)
    }

    @Test func popoverNamesTheBusiestAppOnlyDuringSustainedHighCPU() {
        var activity = PopoverCPUActivity()
        var appReads = 0

        func update(cpu: Double, at time: TimeInterval, editor: UInt64, browser: UInt64) -> String? {
            activity.busiestApp(cpuPercent: cpu, uptime: time) {
                appReads += 1
                return [
                    .init(pid: 10, name: "TextEdit", cpuNanoseconds: editor),
                    .init(pid: 11, name: "Safari", cpuNanoseconds: browser)
                ]
            }
        }

        #expect(update(cpu: 25, at: 1, editor: 0, browser: 0) == nil)
        #expect(appReads == 0)
        #expect(update(cpu: 80, at: 2, editor: 5_000_000_000, browser: 9_000_000_000) == nil)
        #expect(update(cpu: 82, at: 3, editor: 5_700_000_000, browser: 9_200_000_000) == "TextEdit")
        #expect(update(cpu: 40, at: 4, editor: 5_800_000_000, browser: 9_300_000_000) == nil)
        #expect(appReads == 2)
        #expect(update(cpu: 80, at: 5, editor: 6_000_000_000, browser: 10_000_000_000) == nil)
        #expect(update(cpu: 80, at: 6, editor: 6_010_000_000, browser: 10_020_000_000) == nil)
    }

    @Test func processSortOrder_comparatorsAndOrdering() {
        let lowCpuHighMem = ProcessMetric(
            id: 101,
            name: "Zeta App",
            cpuPercent: 1.5,
            memoryBytes: 4_000_000_000,
            isGame: false
        )
        let highCpuLowMem = ProcessMetric(
            id: 102,
            name: "Alpha App",
            cpuPercent: 45.0,
            memoryBytes: 500_000_000,
            isGame: false
        )
        let gameApp = ProcessMetric(
            id: 103,
            name: "Hades Game",
            cpuPercent: 10.0,
            memoryBytes: 1_200_000_000,
            isGame: true
        )

        // 1. Sort by CPU
        let cpuSorted = [lowCpuHighMem, highCpuLowMem, gameApp].sorted(by: ProcessSortOrder.cpu.comparator)
        #expect(cpuSorted.first?.id == 102) // high CPU first

        // 2. Sort by RAM / Memory
        let memSorted = [lowCpuHighMem, highCpuLowMem, gameApp].sorted(by: ProcessSortOrder.memory.comparator)
        #expect(memSorted.first?.id == 101) // highest RAM (4GB) first

        // 3. Sort by Name
        let nameSorted = [lowCpuHighMem, highCpuLowMem, gameApp].sorted(by: ProcessSortOrder.name.comparator)
        #expect(nameSorted.first?.id == 102) // Alpha App
        #expect(nameSorted.last?.id == 101) // Zeta App

        // 4. Sort by Game
        let gameSorted = [lowCpuHighMem, highCpuLowMem, gameApp].sorted(by: ProcessSortOrder.game.comparator)
        #expect(gameSorted.first?.id == 103) // Hades Game prioritized
    }

    @Test func gameDetection_heuristics() {
        // Known game bundles and names
        #expect(SystemStatsService.isGameApp(bundleURL: nil, bundleIdentifier: "com.valvesoftware.steam", localizedName: "Steam"))
        #expect(SystemStatsService.isGameApp(bundleURL: nil, bundleIdentifier: "com.epicgames.launcher", localizedName: "Epic Games Launcher"))
        #expect(SystemStatsService.isGameApp(bundleURL: nil, bundleIdentifier: "com.mojang.minecraft", localizedName: "Minecraft"))
        #expect(SystemStatsService.isGameApp(bundleURL: nil, bundleIdentifier: "com.supergiantgames.hades", localizedName: "Hades"))

        // Standard productivity/utility applications
        #expect(!SystemStatsService.isGameApp(bundleURL: nil, bundleIdentifier: "com.apple.Notes", localizedName: "Notes"))
        #expect(!SystemStatsService.isGameApp(bundleURL: nil, bundleIdentifier: "com.apple.finder", localizedName: "Finder"))
        #expect(!SystemStatsService.isGameApp(bundleURL: nil, bundleIdentifier: "com.google.Chrome", localizedName: "Google Chrome"))
    }

    @Test func service_sortOrderSwitching() {
        let service = SystemStatsService.shared
        service.processSortOrder = .cpu
        #expect(service.processSortOrder == .cpu)

        service.processSortOrder = .memory
        #expect(service.processSortOrder == .memory)

        service.processSortOrder = .name
        #expect(service.processSortOrder == .name)

        service.processSortOrder = .game
        #expect(service.processSortOrder == .game)
    }

    @Test func networkSnapshot_rateFormatting() {
        #expect(NetworkSnapshot.formatRate(500) == "500 B/s")
        #expect(NetworkSnapshot.formatRate(1024) == "1 KB/s")
        #expect(NetworkSnapshot.formatRate(50 * 1024) == "50 KB/s")
        #expect(NetworkSnapshot.formatRate(5 * 1024 * 1024) == "5.0 MB/s")
        #expect(NetworkSnapshot.formatRate(2 * 1024 * 1024 * 1024) == "2.0 GB/s")

        let point = NetworkPoint(downBytesPerSec: 2048, upBytesPerSec: 10 * 1024 * 1024)
        #expect(point.downFormatted == "2 KB/s")
        #expect(point.upFormatted == "10.0 MB/s")
    }

    @Test func memorySnapshot_pageMemoryAndSwap() {
        var mem = MemorySnapshot()
        #expect(!mem.isPagingToDisk)
        #expect(mem.swapFormatted == "0 B")

        mem.swapUsedBytes = 2_800_000_000
        mem.swapTotalBytes = 4_000_000_000
        mem.pageinsCount = 1_500_000
        mem.pageoutsCount = 450_000
        mem.isActivelyPaging = true

        #expect(mem.isPagingToDisk)
        #expect(mem.swapFormatted.contains("GB") || mem.swapFormatted.contains("2."))
        #expect(mem.swapTotalFormatted.contains("GB") || mem.swapTotalFormatted.contains("4."))
        #expect(mem.isActivelyPaging)
        #expect(mem.isEncryptedSwap)
    }

    @Test func service_terminateProcessSafeguards() {
        let service = SystemStatsService.shared

        // 1. Should never terminate itself
        let selfProc = ProcessMetric(
            id: ProcessInfo.processInfo.processIdentifier,
            name: "Loki",
            cpuPercent: 1.0,
            memoryBytes: 50_000_000
        )
        #expect(service.terminateProcess(selfProc, force: false) == false)
        #expect(service.terminateProcess(selfProc, force: true) == false)

        // 2. Should never terminate PID 0 or PID 1 (kernel/launchd)
        let kernelProc = ProcessMetric(id: 0, name: "kernel_task", cpuPercent: 0, memoryBytes: 0)
        #expect(service.terminateProcess(kernelProc, force: false) == false)
        let launchdProc = ProcessMetric(id: 1, name: "launchd", cpuPercent: 0, memoryBytes: 0)
        #expect(service.terminateProcess(launchdProc, force: false) == false)
    }

    @Test func appsTerminationRejectsAReusedPIDBeforeEveryDispatchPath() {
        let original = ListenerProcessIdentity(pid: 51_001, userID: getuid(), startSeconds: 100,
                                               startMicroseconds: 12)
        let replacement = ListenerProcessIdentity(pid: 51_001, userID: getuid(), startSeconds: 205,
                                                  startMicroseconds: 7)
        #expect(SystemStatsService.matchesApplicationLaunchDate(
            Date(timeIntervalSince1970: 100.030012), identity: original
        ))
        #expect(!SystemStatsService.matchesApplicationLaunchDate(
            Date(timeIntervalSince1970: 100.500012), identity: original
        ))
        #expect(!SystemStatsService.matchesApplicationLaunchDate(nil, identity: original))

        var calls: [String] = []
        func operation(_ name: String, succeeds: Bool) -> (_ isCurrent: () -> Bool) -> Bool {
            { isCurrent in
                guard isCurrent() else { return false }
                calls.append(name)
                return succeeds
            }
        }
        let rejected = SystemStatsService.dispatchProcessTermination(
            pid: original.pid, expected: original, selfPID: 90_000,
            currentIdentity: { replacement },
            terminateApplication: operation("app", succeeds: true),
            terminateByBundle: operation("bundle", succeeds: true),
            signal: operation("signal", succeeds: true)
        )
        #expect(!rejected)
        #expect(calls.isEmpty)

        calls = []
        var current = original
        let replacementBetweenBranches = SystemStatsService.dispatchProcessTermination(
            pid: original.pid, expected: original, selfPID: 90_000,
            currentIdentity: { current },
            terminateApplication: { isCurrent in
                guard isCurrent() else { return false }
                calls.append("app")
                current = replacement
                return false
            },
            terminateByBundle: operation("bundle", succeeds: false),
            signal: operation("signal", succeeds: true)
        )
        #expect(!replacementBetweenBranches)
        #expect(calls == ["app"])

        calls = []
        let stableFallback = SystemStatsService.dispatchProcessTermination(
            pid: original.pid, expected: original, selfPID: 90_000,
            currentIdentity: { original },
            terminateApplication: operation("app", succeeds: false),
            terminateByBundle: operation("bundle", succeeds: false),
            signal: operation("signal", succeeds: true)
        )
        #expect(stableFallback)
        #expect(calls == ["app", "bundle", "signal"])

        calls = []
        let missingIdentity = SystemStatsService.dispatchProcessTermination(
            pid: original.pid, expected: nil, selfPID: 90_000,
            currentIdentity: { original },
            terminateApplication: operation("app", succeeds: true),
            terminateByBundle: operation("bundle", succeeds: true),
            signal: operation("signal", succeeds: true)
        )
        #expect(!missingIdentity)
        #expect(calls.isEmpty)

        let callsBeforeForeignOwner = calls
        let otherOwner = ListenerProcessIdentity(pid: original.pid, userID: getuid() &+ 1,
                                                 startSeconds: original.startSeconds,
                                                 startMicroseconds: original.startMicroseconds)
        let rejectedOwner = SystemStatsService.dispatchProcessTermination(
            pid: original.pid, expected: otherOwner, selfPID: 90_000,
            currentIdentity: { otherOwner },
            terminateApplication: operation("foreign app", succeeds: true),
            terminateByBundle: operation("foreign bundle", succeeds: true),
            signal: operation("foreign signal", succeeds: true)
        )
        #expect(!rejectedOwner)
        #expect(calls == callsBeforeForeignOwner)
    }

    @Test func formatting_pillsAndUptimeUsePlainCopyAndNoEmDash() {
        let selfOnly = LokiSelfCostSnapshot(
            lokiPID: 100, lokiFootprintBytes: 80 * 1024 * 1024, lokiCPUPercent: 1.4,
            mlxServerPID: nil, mlxFootprintBytes: nil, mlxCPUPercent: nil
        )
        let pillWithoutModel = SystemStatsFormatting.selfFootprintPill(selfOnly)
        #expect(pillWithoutModel.contains("Loki ·"))
        #expect(!pillWithoutModel.contains("Model"))
        #expect(!pillWithoutModel.contains("—"))

        let withModel = LokiSelfCostSnapshot(
            lokiPID: 100, lokiFootprintBytes: 80 * 1024 * 1024, lokiCPUPercent: 1.4,
            mlxServerPID: 200, mlxFootprintBytes: 2 * 1024 * 1024 * 1024, mlxCPUPercent: 12.0
        )
        let pillWithModel = SystemStatsFormatting.selfFootprintPill(withModel)
        #expect(pillWithModel.contains("Model"))
        #expect(!pillWithModel.contains("—"))

        let warmWithTemp = ThermalTelemetry(
            level: .warm, thermalState: .fair, socTemperatureCelsius: 62.4, fanRPMs: [1800]
        )
        #expect(SystemStatsFormatting.thermalPill(warmWithTemp) == "Warm · 62 °C")

        let coolNoTemp = ThermalTelemetry(
            level: .cool, thermalState: .nominal, socTemperatureCelsius: nil, fanRPMs: []
        )
        #expect(SystemStatsFormatting.thermalPill(coolNoTemp) == "Cool")

        let power = PowerBatteryDetails(
            cycleCount: 140, healthPercent: 95, maxCapacityMah: 4800, designCapacityMah: 5050,
            condition: "Normal", timeRemainingMinutes: 125, isCharging: true, isPluggedIn: true,
            adapterWatts: 67, adapterVoltageMv: 20000, adapterAmperageMa: 3350,
            batteryPowerWatts: nil, systemPowerWatts: nil, temperatureCelsius: nil
        )
        var bat = BatterySnapshot()
        bat.percent = 84
        #expect(SystemStatsFormatting.batteryPill(details: power, fallback: bat, hasBattery: true) == "84% · 95% health · 67 W")
        #expect(SystemStatsFormatting.batteryPill(details: nil, fallback: bat, hasBattery: false) == nil)

        #expect(SystemStatsFormatting.formatUptime(45) == "45 s")
        #expect(SystemStatsFormatting.formatUptime(185) == "3 min")
        #expect(SystemStatsFormatting.formatUptime(3600 * 2 + 15 * 60) == "2h 15m")
        #expect(SystemStatsFormatting.formatMinutes(95) == "1h 35m")
    }

    @Test func extendedLifecycleGuardsAndHiddenDiscipline() {
        let service = SystemStatsService()
        #expect(!service.isMonitoring)
        #expect(!service.hasScannedExtended)
        #expect(service.listeningPorts.isEmpty)
        #expect(service.orphanedProcesses.isEmpty)

        // Port & orphan termination reject self PID and PID 1.
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let selfPort = ListeningPortInfo(
            id: "\(selfPID)-8080", port: 8080, pid: selfPID, processName: "Loki",
            bundleIdentifier: nil, iconURL: nil, bindAddress: "127.0.0.1", isExposedToLAN: false,
            workingDirectory: nil, parentProcessName: nil, frameworkHint: nil,
            urlString: "http://localhost:8080", uptimeSeconds: 10,
            processIdentity: ListenerProcessIdentity(pid: selfPID, userID: getuid(), startSeconds: 1,
                                                     startMicroseconds: 0)
        )
        #expect(service.terminatePortOwner(selfPort, force: false) == false)

        let initOrphan = DevProcessInfo(
            pid: 1, parentPID: 0, name: "launchd", runtime: "node", commandHint: "",
            cpuPercent: 0, physFootprintBytes: 0, uptimeSeconds: 10, workingDirectory: nil, isOrphaned: true
        )
        #expect(service.terminateOrphanProcess(initOrphan, force: false) == false)
    }

    @Test func pageAndPopoverTabsFollowCopyRulesAndSamplingDiscipline() async throws {
        // Design system §4: no "&" or em-dashes in tab titles.
        for tab in SystemStatsPageTab.allCases {
            #expect(!tab.title.contains("&"))
            #expect(!tab.title.contains("—"))
        }
        for tab in SystemStatsPopoverTab.allCases {
            #expect(!tab.title.contains("&"))
            #expect(!tab.title.contains("—"))
        }
        for tab in DevMonitorTab.allCases {
            #expect(!tab.title.contains("&"))
            #expect(!tab.title.contains("—"))
        }

        let service = SystemStatsService()
        #expect(service.selectedPageTab == .overview)
        #expect(service.selectedPopoverTab == .overview)
        #expect(service.selectedDevMonitorTab == .all)

        // Popover Overview never runs heavy port/orphan/bluetooth scans.
        service.setPopoverVisible(true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(!service.hasScannedExtended)
        #expect(!service.hasScannedPorts)
        #expect(!service.hasScannedOrphans)
        #expect(!service.hasScannedAgents)
        #expect(service.listeningPorts.isEmpty)
        #expect(service.allProcesses.isEmpty)

        // Switching to Popover Ports triggers extended scan only while visible.
        service.selectedPopoverTab = .ports
        await waitUntil(polls: 600, every: .milliseconds(50)) { service.hasScannedExtended }
        #expect(service.hasScannedExtended)
        #expect(service.hasScannedPorts)
        #expect(service.hasScannedOrphans)
        #expect(service.allProcesses.isEmpty)
        #expect(service.cpu.history.isEmpty)

        // Closing popover stops sampling immediately.
        service.setPopoverVisible(false)
        #expect(!service.isMonitoring)

        // Dev Monitor page runs only port/dev/agent scans (leaves CPU/network history empty).
        service.setMainWindowPage(.devMonitor)
        await waitUntil(polls: 600, every: .milliseconds(50)) { !service.isRefreshingExtended }
        #expect(service.cpu.history.isEmpty)
        #expect(service.network.history.isEmpty)
        service.setMainWindowPage(nil)
        #expect(!service.isMonitoring)
    }
}

extension SystemStatsTests {
    @Test func rapidSamplingAndResetCountersDoNotCreatePhantomNetworkTraffic() {
        let service = SystemStatsService()
        service.recordNetworkCounters(received: 5_000, sent: 4_000, interface: "en0", uptime: 10, includeHistory: true)
        #expect(!service.hasNetworkSample && service.network.history.isEmpty)
        service.recordNetworkCounters(received: 5_200, sent: 4_200, interface: "en0", uptime: 10.2, includeHistory: true)
        #expect(!service.hasNetworkSample && service.network.history.isEmpty)
        service.recordNetworkCounters(received: 5_600, sent: 4_200, interface: "en0", uptime: 12, includeHistory: true)
        #expect(service.network.downBytesPerSec == 300 && service.network.upBytesPerSec == 100)
        service.recordNetworkCounters(received: 10, sent: 4_600, interface: "en1", uptime: 14, includeHistory: false)
        #expect(service.network.downBytesPerSec == 0 && service.network.upBytesPerSec == 200)
        #expect(service.network.interfaceName == "en1" && service.network.history.count == 1)
        service.recordNetworkCounters(received: 110, sent: 4_620, interface: "en1", uptime: 15, includeHistory: true)
        #expect(service.network.history.last?.downBytesPerSec == 100)
        #expect(service.network.history.last?.upBytesPerSec == 20)
    }
}
