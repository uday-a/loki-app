import AppKit
import Foundation
import os
import Testing
@testable import Loki

/// The menu bar item sits beside the clock all day: if its width changes as
/// figures move, every icon to its left jitters; if it samples while showing
/// only the icon, it costs battery for nothing.
@MainActor
struct MenuBarLookTests {
    private func freshDefaults() -> UserDefaults {
        let suite = "MenuBarLookTests.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suite)
        defaults.removePersistentDomain(forName: TestDefaults.domain(suite))
        return defaults
    }

    @Test func defaultsToLogoOnlySoNothingSamplesUntilAsked() {
        let store = MenuBarLookStore(defaults: freshDefaults())
        #expect(store.items == [.logo])
        #expect(store.sampledItems(menuBarVisible: true).isEmpty)
    }

    @Test func selectedItemsPersistAcrossLaunches() {
        let defaults = freshDefaults()
        let store = MenuBarLookStore(defaults: defaults)
        var changes = 0
        store.onChange = { changes += 1 }
        store.setItem(.download, shown: true)
        store.setItem(.upload, shown: true)
        store.setItem(.upload, shown: true)          // no change, no redraw
        #expect(changes == 2)

        let relaunched = MenuBarLookStore(defaults: defaults)
        #expect(relaunched.items == [.logo, .download, .upload])
    }

    @Test func samplesOnlyWhatTheVisibleItemShows() {
        let store = MenuBarLookStore(defaults: freshDefaults())
        #expect(store.sampledItems(menuBarVisible: true).isEmpty)
        store.setItem(.statusDot, shown: true)
        #expect(store.sampledItems(menuBarVisible: false).isEmpty)
        #expect(store.sampledItems(menuBarVisible: true) == [.statusDot])
        store.setItem(.statusDot, shown: false)
        store.setItem(.download, shown: true)
        store.setItem(.upload, shown: true)
        #expect(store.sampledItems(menuBarVisible: false).isEmpty)
        #expect(store.sampledItems(menuBarVisible: true) == [.download, .upload])
    }

    @Test func percentFiguresKeepOneWidth() {
        let values: [Double?] = [nil, 0, 7.4, 42, 99.6, 100, 180, -3]
        let widths = Set(values.map { MenuBarReadout.percent($0).count })
        #expect(widths == [4])
        #expect(MenuBarReadout.percent(7.4) == "\u{2007}\u{2007}7%")
        #expect(MenuBarReadout.percent(100) == "100%")
        #expect(MenuBarReadout.percent(180) == "100%")
        #expect(MenuBarReadout.percent(nil).contains("–"))
    }

    @Test func rateFiguresKeepOneWidthAcrossUnits() {
        let values: [Double?] = [nil, 0, 512, 12 * 1024, 999.6 * 1024, 1.4 * 1024 * 1024,
                                 87 * 1024 * 1024, 2.5 * 1024 * 1024 * 1024, .infinity]
        let widths = Set(values.map { MenuBarReadout.rate($0).count })
        #expect(widths == [5])
        #expect(MenuBarReadout.rate(1.4 * 1024 * 1024).hasSuffix("1.4M"))
        #expect(MenuBarReadout.rate(999.6 * 1024).hasSuffix("1.0M"))   // never "1000K"
    }

    @Test func titleMatchesSelectedItems() {
        #expect(MenuBarReadout(items: [.logo]).title == nil)
        #expect(MenuBarReadout(items: [.statusDot]).title == nil)
        let cpu = MenuBarReadout(items: [.cpu, .memory], cpuPercent: 12, memoryPercent: 48).title
        #expect(cpu == "CPU \u{2007}12% · MEM \u{2007}48%")
        let net = MenuBarReadout(items: [.download, .upload], downBytesPerSecond: 2048, upBytesPerSecond: 0).title
        #expect(net?.hasPrefix("↓") == true && net?.contains("↑") == true)
        #expect(cpu?.contains("—") == false && net?.contains("—") == false)
    }

    @Test func dotFavoursMemoryPressureOverABusyCPU() {
        #expect(MenuBarReadout.level(cpuPercent: 5, pressure: .normal) == .calm)
        #expect(MenuBarReadout.level(cpuPercent: 75, pressure: .normal) == .busy)
        #expect(MenuBarReadout.level(cpuPercent: 95, pressure: .normal) == .strained)
        // A squeezed memory is the real problem, even on an idle CPU.
        #expect(MenuBarReadout.level(cpuPercent: 3, pressure: .warning) == .busy)
        #expect(MenuBarReadout.level(cpuPercent: 3, pressure: .critical) == .strained)
        // No reading yet: no colour claims anything.
        #expect(MenuBarReadout.level(cpuPercent: nil, pressure: .unavailable) == nil)
    }

    @Test func spokenTextNamesFiguresInWords() {
        let readout = MenuBarReadout(items: [.cpu, .memory], level: .calm, cpuPercent: 12, memoryPercent: 48)
        #expect(readout.accessibilityText == "Loki · CPU 12% · Memory 48%")
        let dot = MenuBarReadout(items: [.statusDot], level: .busy, cpuPercent: 80, memoryPercent: 50)
        #expect(dot.accessibilityText.contains("Busy"))
    }

    @Test func coolingReadoutShowsActualFastestFanAndDistinguishesStoppedFromMissing() {
        func sample(_ degrees: Double?, _ rpms: [Int], fans: [FanTelemetry] = []) -> ThermalTelemetry {
            ThermalTelemetry(level: .cool, thermalState: .nominal, socTemperatureCelsius: degrees, fanRPMs: rpms, fans: fans)
        }
        func text(_ sample: ThermalTelemetry?) -> String? {
            MenuBarReadout(items: [.temperature, .fanSpeed], thermal: sample).title
        }
        let running = sample(54.6, [], fans: [FanTelemetry(id: 0, currentRPM: 1350, targetRPM: 5349),
                                             FanTelemetry(id: 1, currentRPM: 1460, targetRPM: 5777)])
        let title = text(running)
        #expect(title?.replacingOccurrences(of: "\u{2007}", with: "") == "55°C · 1460 RPM")
        #expect(text(sample(52, [0]))?.hasSuffix("0 RPM") == true)
        #expect(text(sample(52, []))?.hasSuffix("– RPM") == true)
        #expect(text(nil)?.count == text(sample(120, [20_000]))?.count)
        let spoken = MenuBarReadout(items: [.temperature, .fanSpeed], thermal: running).accessibilityText
        #expect(spoken == "Loki · Hottest chip sensor 55 degrees Celsius · Fastest fan 1460 RPM")
    }

    @Test func coolingFiguresWorkWithAllWindowsClosedWithoutPollingOtherMetrics() async throws {
        let snapshot = ThermalTelemetry(level: .cool, thermalState: .nominal, socTemperatureCelsius: 53, fanRPMs: [1200])
        let service = SystemStatsService(readThermals: { snapshot })
        var delivered = false
        service.onReadoutSample = { if service.readoutThermal == snapshot { delivered = true } }
        defer { service.onReadoutSample = nil; service.setMenuBarReadout([]) }
        service.setMenuBarReadout([.temperature, .fanSpeed])
        await waitUntil { delivered }
        #expect(delivered)
        #expect(!service.hasCPUSample && !service.hasNetworkSample && !service.hasBatterySample)
        #expect(service.powerDetails == nil && !service.hasScannedExtended && service.allProcesses.isEmpty)
        service.setMenuBarReadout([])
        #expect(service.readoutThermal == nil)
    }

    /// The menu bar needs only the hottest chip and fans, so it uses the cheap reader; a page that
    /// lists every sensor must never be fed that partial sample.
    @Test func readoutUsesTheCheapReaderButPagesGetTheFullSensorList() async throws {
        let cheap = ThermalTelemetry(level: .cool, thermalState: .nominal, socTemperatureCelsius: 51, fanRPMs: [1300])
        let full = ThermalTelemetry(level: .cool, thermalState: .nominal, socTemperatureCelsius: 52, fanRPMs: [1300],
                                    sensors: [ThermalSensorReading(name: "PMU tdie1", category: .soc, celsius: 52)])
        let fullReads = OSAllocatedUnfairLock(initialState: 0)
        let service = SystemStatsService(readThermals: { fullReads.withLock { $0 += 1 }; return full },
                                         readReadoutThermals: { cheap })
        defer { service.setMainWindowPage(nil); service.setMenuBarReadout([]) }
        var delivered = false
        service.onReadoutSample = { if service.readoutThermal == cheap { delivered = true } }
        service.setMenuBarReadout([.temperature, .fanSpeed])
        await waitUntil { delivered }
        #expect(delivered)
        #expect(fullReads.withLock { $0 } == 0, "Readout-only sampling must not run the full sensor scan")
        #expect(service.thermal == nil)

        service.onReadoutSample = nil
        service.setMainWindowPage(.stats)
        await waitUntil { service.thermal != nil }
        #expect(service.thermal == full, "System Stats must show the full read, never the readout sample")
    }

    @Test func reEnablingCoolingFiguresIgnoresTheSampleStartedBeforeTheyWereHidden() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let unblock = DispatchSemaphore(value: 0)
        let service = SystemStatsService(readThermals: {
            let first = reads.withLock { count in
                count += 1
                return count == 1
            }
            if first { _ = unblock.wait(timeout: .now() + 30) }   // released by the test; the timeout only stops a hang
            return ThermalTelemetry(level: .cool, thermalState: .nominal, socTemperatureCelsius: first ? 70 : 45, fanRPMs: [0])
        })
        var shown: [Double] = []
        service.onReadoutSample = {
            if let degrees = service.readoutThermal?.socTemperatureCelsius { shown.append(degrees) }
        }
        defer { unblock.signal(); service.onReadoutSample = nil; service.setMenuBarReadout([]) }
        service.setMenuBarReadout([.temperature, .fanSpeed])
        await waitUntil { reads.withLock { $0 } > 0 }
        try #require(reads.withLock { $0 } > 0)
        service.setMenuBarReadout([])
        service.setMenuBarReadout([.temperature, .fanSpeed])
        unblock.signal()
        await waitUntil { !shown.isEmpty }
        #expect(shown.first == 45)
        #expect(!shown.contains(70))
    }

    @Test func readoutSamplingStopsWhenSwitchedBackToIcon() async throws {
        let service = SystemStatsService()
        var samples = 0
        service.onReadoutSample = { samples += 1 }
        service.setMenuBarReadout([.cpu, .memory])
        #expect(samples == 1)                       // first read straight away
        #expect(service.readoutMemoryPercent != nil)
        #expect(service.cpu.history.isEmpty)        // readout never fills the page's charts
        #expect(service.allProcesses.isEmpty)

        service.setMenuBarReadout([])
        let stopped = samples
        try await Task.sleep(for: .seconds(MenuBarReadout.refreshInterval + 0.4))
        #expect(samples == stopped)                 // icon only: no timer left behind
    }
}
