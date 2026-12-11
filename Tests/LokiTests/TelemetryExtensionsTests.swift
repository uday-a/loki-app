import Foundation
import Testing
@testable import Loki

@MainActor
struct TelemetryExtensionsTests {

    @Test(arguments: [
        ("0.0.0.0", "0.0.0.0", true, 5),
        ("::", "::", true, 4),
        ("192.168.1.25", "192.168.1.25", true, 3),
        ("::ffff:0.0.0.0", "0.0.0.0", true, 5),
        ("::ffff:127.0.0.1", "127.0.0.1", false, 2),
        ("127.0.0.1", "127.0.0.1", false, 2),
        ("127.0.0.2", "127.0.0.2", false, 2),
        ("::1", "::1", false, 1),
        ("localhost", "localhost", false, 0),
        ("", "", false, 0),
        ("fe80::1%en0", "fe80::1%en0", true, 3),
        (" [FE80::1%en0] \n", "fe80::1%en0", true, 3)
    ])
    func portExposureDistinguishesLANListenersFromLocalOnlyBinds(
        raw: String, normalized: String, exposed: Bool, priority: Int
    ) {
        #expect(PortInspector.normalizeBindAddress(raw) == normalized)
        #expect(PortInspector.isExposedToLAN(bindAddress: raw) == exposed)
        #expect(PortInspector.exposurePriority(bindAddress: raw) == priority)
    }

    @Test(arguments: [
        "0.0.0.0", "::", "::ffff:0.0.0.0", "::ffff:127.0.0.1",
        "127.0.0.1", "127.0.0.2", "::1", "localhost", ""
    ])
    func wildcardAndLoopbackURLsUseAReachableLocalhost(address: String) {
        #expect(PortInspector.makeURLString(bindAddress: address, port: 8080) == "http://localhost:8080")
        #expect(PortInspector.makeURLString(bindAddress: address, port: 443) == "https://localhost:443")
        #expect(PortInspector.makeURLString(bindAddress: address, port: 8443) == "https://localhost:8443")
    }

    @Test func LANURLsPreserveTheHostAndEscapeTheIPv6Scope() {
        #expect(PortInspector.makeURLString(bindAddress: "192.168.1.25", port: 3000) == "http://192.168.1.25:3000")
        #expect(PortInspector.makeURLString(bindAddress: "192.168.1.25", port: 8443) == "https://192.168.1.25:8443")
        #expect(PortInspector.makeURLString(bindAddress: "fe80::1%en0", port: 8080) == "http://[fe80::1%25en0]:8080")
        #expect(PortInspector.makeURLString(bindAddress: "[fe80::1%en0]", port: 8080) == "http://[fe80::1%25en0]:8080")
    }

    @Test(arguments: [
        ("next-server", "next-server (v15)", "Next.js"),
        ("node", "node /project/node_modules/next/dist/bin/next dev", "Next.js"),
        ("node", "node /project/node_modules/vite/bin/vite.js", "Vite"),
        ("python3", "python3 -m mlx_lm server", "MLX"),
        ("postgres", "postgres -D /usr/local/var/postgres", "Postgres"),
        ("python3", "python3 -m uvicorn app:app", "Uvicorn"),
        ("python3", "python3 -m fastapi dev app.py", "FastAPI"),
        ("python3", "python3 manage.py runserver", "Django"),
        ("ruby", "ruby /project/bin/rails server", "Rails"),
        ("node", "node server.js", "Node"),
        ("python3.12", "python3.12 -m http.server", "Python"),
        ("go", "go run main.go", "Go"),
        ("server", "/private/tmp/go-build123/exe/server", "Go"),
        ("cargo", "cargo run", "Rust"),
        ("rustc", "rustc server.rs", "Rust")
    ])
    func frameworkHintsPreferSpecificFrameworksOverTheirInterpreter(
        processName: String, commandLine: String, expected: String
    ) {
        #expect(PortInspector.inferFrameworkHint(
            processName: processName, commandLine: commandLine, port: 8080
        ) == expected)
    }

    @Test func frameworkHintsRequireProcessEvidenceRatherThanAConventionalPort() {
        for port: UInt16 in [3000, 5173, 5432, 8080] {
            #expect(PortInspector.inferFrameworkHint(processName: "unknown", commandLine: nil, port: port) == nil)
        }
        #expect(PortInspector.inferFrameworkHint(
            processName: "notnode", commandLine: "preview vitepress nextdoor", port: 3000
        ) == nil)
    }

    @Test(arguments: [
        ("Terminal", "com.apple.Terminal", "Terminal"),
        ("iTerm2", "com.googlecode.iterm2", "iTerm2"),
        ("Ghostty", "com.mitchellh.ghostty", "Ghostty"),
        ("Cursor", "com.todesktop.230313mzl4w4u92", "Cursor"),
        ("Code", "com.microsoft.VSCode", "VS Code"),
        ("Claude", "com.anthropic.claudefordesktop", "Claude"),
        ("Codex", "com.openai.codex", "Codex"),
        ("Antigravity", "com.google.antigravity", "Antigravity")
    ])
    func launchersCanBeIdentifiedByNameOrBundleIndependently(
        processName: String, bundleIdentifier: String, expected: String
    ) {
        #expect(PortInspector.matchLauncherName(processName: processName, bundleIdentifier: nil) == expected)
        #expect(PortInspector.matchLauncherName(processName: "unrecognized helper", bundleIdentifier: bundleIdentifier) == expected)
        #expect(PortInspector.matchLauncherName(processName: processName.uppercased(), bundleIdentifier: nil) == expected)
    }

    @Test func launcherMatchingDoesNotMistakeOrdinaryProcessesForEditors() {
        for name in ["node", "python3", "claude-helper-unknown", "my-codex-server"] {
            #expect(PortInspector.matchLauncherName(processName: name, bundleIdentifier: "org.example.tool") == nil)
        }
        #expect(PortInspector.matchLauncherName(processName: "Cursor Helper (Plugin)", bundleIdentifier: nil) == "Cursor")
        #expect(PortInspector.matchLauncherName(processName: "Visual Studio Code", bundleIdentifier: nil) == "VS Code")
        #expect(PortInspector.matchLauncherName(processName: "Antigravity Helper", bundleIdentifier: nil) == "Antigravity")
    }

    @Test func portTerminationNeverTargetsTheKernelInitOrTheTestRunner() {
        for pid: Int32 in [-42, -1, 0, 1, getpid()] {
            #expect(!PortInspector.isSafeToTerminate(pid: pid))
        }
        // The pure guard may accept ordinary PIDs; no signal is sent to this fixture.
        #expect(PortInspector.isSafeToTerminate(pid: 42, selfPID: 99))
        #expect(!PortInspector.isSafeToTerminate(pid: 99, selfPID: 99))
    }

    @Test func portTerminationRequiresTheOriginalProcessAndPort() {
        let expected = ListenerProcessIdentity(pid: 42, userID: getuid(), startSeconds: 1_700_000_000,
                                               startMicroseconds: 125_000)
        #expect(PortInspector.matchesCurrentListener(
            expected: expected, expectedPort: 8080, expectedAddress: "127.0.0.1", current: expected,
            listeningAddresses: [8080: ["127.0.0.1"]], selfPID: 99
        ))

        let recycledPID = ListenerProcessIdentity(pid: 42, userID: getuid(), startSeconds: 1_700_000_001,
                                                  startMicroseconds: 125_000)
        #expect(!PortInspector.matchesCurrentListener(
            expected: expected, expectedPort: 8080, expectedAddress: "127.0.0.1", current: recycledPID,
            listeningAddresses: [8080: ["127.0.0.1"]], selfPID: 99
        ))
        #expect(!PortInspector.matchesCurrentListener(
            expected: expected, expectedPort: 8080, expectedAddress: "127.0.0.1", current: expected,
            listeningAddresses: [9000: ["127.0.0.1"]], selfPID: 99
        ))
        #expect(!PortInspector.matchesCurrentListener(
            expected: expected, expectedPort: 8080, expectedAddress: "127.0.0.1", current: expected,
            listeningAddresses: [8080: ["::1"]], selfPID: 99
        ))
        #expect(!PortInspector.matchesCurrentListener(
            expected: expected, expectedPort: 8080, expectedAddress: "127.0.0.1", current: nil,
            listeningAddresses: [8080: ["127.0.0.1"]], selfPID: 99
        ))
    }

    @Test func listeningPortScanWorksOffTheMainActorAndProducesStableRows() async {
        let ports = await Task.detached { PortInspector.scanListeningPorts() }.value
        // A host with no visible listeners is valid; discovered rows must still be usable.
        #expect(Set(ports.map(\.id)).count == ports.count)
        for port in ports {
            #expect(port.port > 0)
            #expect(port.pid > 0)
            #expect(!port.id.isEmpty)
            #expect(!port.processName.isEmpty)
            #expect(port.urlString == PortInspector.makeURLString(bindAddress: port.bindAddress, port: port.port))
        }
        for (previous, next) in zip(ports, ports.dropFirst()) {
            #expect(previous.port < next.port || (previous.port == next.port && previous.pid < next.pid))
        }
    }

    @Test(arguments: [
        ("/System/Library/CoreServices/helper", true),
        ("/usr/libexec/node", true),
        ("/sbin/launchd", true),
        ("/usr/sbin/python3", true),
        ("/opt/homebrew/bin/node", false),
        ("/usr/local/bin/python3", false),
        ("/Systematic/node", false),
        ("/usr/libexec-tools/node", false)
    ])
    func daemonPathsProtectSystemDirectoriesWithoutBlockingDeveloperInstalls(path: String, expected: Bool) {
        #expect(OrphanProcessScanner.isSystemDaemonPath(path) == expected)
    }

    @Test func anUnknownExecutablePathIsNotAssumedToBeASystemDaemon() {
        #expect(!OrphanProcessScanner.isSystemDaemonPath(nil))
    }

    @Test(arguments: [
        ("node", "node"), ("vite", "vite"), ("next-server", "next-server"),
        ("tsc", "tsc"), ("esbuild", "esbuild"), ("tsx", "tsx"), ("bun", "bun"),
        ("python", "python"), ("python3", "python3"), ("python3.12", "python3"),
        ("cargo", "cargo"), ("rustc", "rustc"), ("uvicorn", "uvicorn"),
        ("ruby", "ruby"), ("rails", "rails")
    ])
    func developerRuntimesAreRecognizedFromEachProcessIdentitySource(name: String, expected: String) {
        #expect(OrphanProcessScanner.matchDevRuntime(processName: name, executablePath: nil, commandArgs: []) == expected)
        #expect(OrphanProcessScanner.matchDevRuntime(
            processName: "worker", executablePath: "/opt/homebrew/bin/\(name)", commandArgs: []
        ) == expected)
        #expect(OrphanProcessScanner.matchDevRuntime(
            processName: "worker", executablePath: nil, commandArgs: ["/usr/local/bin/\(name)"]
        ) == expected)
    }

    @Test(arguments: [
        ("node", ["node", "/project/node_modules/vite/bin/vite.js"], "vite"),
        ("node", ["node", "/project/node_modules/next/dist/next-server"], "next-server"),
        ("python3", ["python3", "-m", "uvicorn", "app:app"], "uvicorn"),
        ("ruby", ["ruby", "/project/bin/rails", "server"], "rails"),
        ("node", ["node", "--require", "setup.js", "/project/node_modules/vite/bin/vite.js"], "vite")
    ])
    func wrapperCommandsKeepTheSpecificDeveloperToolName(name: String, arguments: [String], expected: String) {
        #expect(OrphanProcessScanner.matchDevRuntime(
            processName: name, executablePath: "/opt/homebrew/bin/\(name)", commandArgs: arguments
        ) == expected)
    }

    @Test func ordinaryCommandsAndIncidentalRuntimeWordsDoNotBecomeDeveloperProcesses() {
        for name in ["Finder", "sleep", "launchd", "notnode", "pythonista", "cargo-helper"] {
            #expect(OrphanProcessScanner.matchDevRuntime(
                processName: name, executablePath: "/usr/local/bin/\(name)", commandArgs: [name, "node", "vite"]
            ) == nil)
        }
        // Inline code and option values are not executable framework targets.
        #expect(OrphanProcessScanner.matchDevRuntime(
            processName: "node", executablePath: nil, commandArgs: ["node", "-e", "vite"]
        ) == "node")
        #expect(OrphanProcessScanner.matchDevRuntime(
            processName: "python3", executablePath: nil, commandArgs: ["python3", "-c", "uvicorn"]
        ) == "python3")
    }

    @Test(arguments: [(Int32(1), true), (500, false)])
    func onlyLaunchdParentageMarksAnEligibleDeveloperProcessAsOrphaned(parentPID: Int32, orphaned: Bool) {
        let result = OrphanProcessScanner.isOrphanedDevProcess(
            pid: 4242, parentPID: parentPID, uid: 501, currentUID: 501,
            executablePath: "/opt/homebrew/bin/node", processName: "node", commandArgs: ["node", "server.js"],
            excludedPIDs: [], selfPID: 9000
        )
        #expect(result.isDev)
        #expect(result.isOrphaned == orphaned)
        #expect(result.runtime == "node")
    }

    @Test func orphanClassificationExcludesProtectedProcessesBeforeConsideringTheirRuntime() {
        let cases: [(pid: Int32, uid: UInt32, path: String, excluded: Set<Int32>)] = [
            (-1, 501, "/opt/homebrew/bin/node", []),
            (0, 501, "/opt/homebrew/bin/node", []),
            (1, 501, "/opt/homebrew/bin/node", []),
            (9000, 501, "/opt/homebrew/bin/node", []),
            (8128, 501, "/opt/homebrew/bin/python3", [8128]),
            (4242, 502, "/opt/homebrew/bin/node", []),
            (4242, 501, "/System/Library/node", []),
            (4242, 501, "/usr/libexec/node", []),
            (4242, 501, "/sbin/node", []),
            (4242, 501, "/usr/sbin/node", [])
        ]
        for fixture in cases {
            // 8128 stands in for Loki's excluded MLX server PID.
            let result = OrphanProcessScanner.isOrphanedDevProcess(
                pid: fixture.pid, parentPID: 1, uid: fixture.uid, currentUID: 501,
                executablePath: fixture.path, processName: "node", commandArgs: ["node"],
                excludedPIDs: fixture.excluded, selfPID: 9000
            )
            #expect(!result.isDev)
            #expect(!result.isOrphaned)
            #expect(result.runtime == nil)
        }
    }

    @Test func launchdParentageAloneDoesNotMakeAnOrdinaryProcessADeveloperOrphan() {
        let result = OrphanProcessScanner.isOrphanedDevProcess(
            pid: 4242, parentPID: 1, uid: 501, currentUID: 501,
            executablePath: "/usr/local/bin/sleep", processName: "sleep", commandArgs: ["sleep", "60"],
            excludedPIDs: [], selfPID: 9000
        )
        #expect(!result.isDev)
        #expect(!result.isOrphaned)
        #expect(result.runtime == nil)
    }

    @Test func orphanTerminationRejectsProtectedAndExplicitlyExcludedPIDs() {
        // An excluded synthetic PID exercises the public guard without targeting a live process.
        let excludedPID = Int32.max
        for pid: Int32 in [0, 1, getpid(), excludedPID] {
            let excluded: Set<Int32> = [excludedPID]
            #expect(!OrphanProcessScanner.isSafeToTerminate(pid: pid, excludedPIDs: excluded))
            for force in [false, true] {
                let process = DevProcessInfo(
                    pid: pid, parentPID: 1, name: "node", runtime: "node", commandHint: "node",
                    cpuPercent: 0, physFootprintBytes: 0, uptimeSeconds: 0, workingDirectory: nil,
                    isOrphaned: true
                )
                #expect(!OrphanProcessScanner.terminateProcess(process, force: force, excludedPIDs: excluded))
            }
        }
    }

    @Test func orphanDispatchRequiresTheSelectedProcessLifetimeAndCurrentOrphanParentage() {
        let selected = ListenerProcessIdentity(pid: 4242, userID: getuid(), startSeconds: 100, startMicroseconds: 10)
        let replacement = ListenerProcessIdentity(pid: 4242, userID: getuid(), startSeconds: 100, startMicroseconds: 11)
        #expect(OrphanProcessScanner.matchesSelectedProcess(
            pid: 4242, expected: selected, current: selected, currentParentPID: 1, selectedAsOrphan: true
        ))
        #expect(!OrphanProcessScanner.matchesSelectedProcess(
            pid: 4242, expected: selected, current: replacement, currentParentPID: 1, selectedAsOrphan: true
        ), "a reused PID must not redirect the selected row's signal")
        #expect(!OrphanProcessScanner.matchesSelectedProcess(
            pid: 4242, expected: selected, current: selected, currentParentPID: 500, selectedAsOrphan: true
        ), "an orphan action must still target a launchd child at dispatch")
        #expect(OrphanProcessScanner.matchesSelectedProcess(
            pid: 4242, expected: selected, current: selected, currentParentPID: 500, selectedAsOrphan: false
        ), "the general dev-runtime list may terminate a selected non-orphan runtime")
        #expect(!OrphanProcessScanner.matchesSelectedProcess(
            pid: 4242, expected: nil, current: selected, currentParentPID: 1, selectedAsOrphan: true
        ), "preview rows without a captured lifetime cannot dispatch a signal")
    }

    @Test func bulkOrphanTerminationSkipsNonOrphansAndProtectedPIDs() {
        func process(pid: Int32, orphaned: Bool) -> DevProcessInfo {
            DevProcessInfo(
                pid: pid, parentPID: orphaned ? 1 : 500, name: "node", runtime: "node",
                commandHint: "node · server.js", cpuPercent: 0, physFootprintBytes: 1024,
                uptimeSeconds: 60, workingDirectory: nil, isOrphaned: orphaned
            )
        }
        let nonOrphans = [process(pid: Int32.max, orphaned: false)]
        let protected = [0, 1, getpid(), Int32.max].map { process(pid: $0, orphaned: true) }
        for force in [false, true] {
            #expect(OrphanProcessScanner.terminateAllOrphans([], force: force) == 0)
            #expect(OrphanProcessScanner.terminateAllOrphans(nonOrphans, force: force) == 0)
            #expect(OrphanProcessScanner.terminateAllOrphans(protected, force: force, excludedPIDs: [Int32.max]) == 0)
            #expect(OrphanProcessScanner.terminateAllOrphans(nonOrphans + protected, force: force, excludedPIDs: [Int32.max]) == 0)
        }
    }

    @Test(arguments: [
        (ProcessInfo.ThermalState.nominal, ThermalLevel.cool, "Cool"),
        (.fair, .warm, "Warm"), (.serious, .hot, "Hot"), (.critical, .throttling, "Throttling")
    ])
    func thermalLabelsCommunicateIncreasingPressure(state: ProcessInfo.ThermalState, expected: ThermalLevel, title: String) {
        let level = ThermalLevel(thermalState: state)
        #expect(level == expected)
        #expect(level.title == title)
    }

    @Test func appleSiliconPercentageCapacityDoesNotMasqueradeAsMilliampHours() {
        let details = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: [
            "MaxCapacity": 100,
            "DesignCapacity": 8579,
            "BatteryData": ["NominalChargeCapacity": 7890]
        ], powerSource: nil)
        #expect(details.healthPercent == 92)
        #expect(details.maxCapacityMah == 7890)
        #expect(details.designCapacityMah == 8579)
        #expect(HardwareTelemetryProvider.calculateBatteryHealthPercent(maxCapacityMah: 7890, designCapacityMah: 8579) == 92)

        let percentageOnly = HardwareTelemetryProvider.parseBatteryProperties(
            smartBattery: ["MaxCapacity": 100, "DesignCapacity": 8579], powerSource: nil
        )
        #expect(percentageOnly.maxCapacityMah == nil)
        #expect(percentageOnly.healthPercent == nil)
    }

    @Test(arguments: ["AppleRawMaxCapacity", "FullChargeCapacity", "MaxCapacity"])
    func batteryCapacityFallsBackToActualMilliampHourReadings(key: String) {
        let details = HardwareTelemetryProvider.parseBatteryProperties(
            smartBattery: [key: 4500, "DesignCapacity": 5000], powerSource: nil
        )
        #expect(details.maxCapacityMah == 4500)
        #expect(details.designCapacityMah == 5000)
        #expect(details.healthPercent == 90)
    }

    @Test func batteryCapacityFallbacksPreferMeasuredChargeAndRejectPercentageSizedValues() {
        let details = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: [
            "AppleRawMaxCapacity": 4500, "FullChargeCapacity": 4000, "MaxCapacity": 3500,
            "DesignCapacity": 5000
        ], powerSource: nil)
        #expect(details.maxCapacityMah == 4500)
        for capacity in [0, 100, 200, 201] {
            let parsed = HardwareTelemetryProvider.parseBatteryProperties(
                smartBattery: ["MaxCapacity": capacity, "DesignCapacity": 5000], powerSource: nil
            )
            #expect(parsed.maxCapacityMah == (capacity > 200 ? capacity : nil))
        }
    }

    @Test func batteryHealthRequiresPositiveCapacitiesAndNeverExceedsOneHundredPercent() {
        let invalid: [(Int?, Int?)] = [(4500, nil), (4500, 0), (4500, -1), (nil, 5000), (0, 5000), (-1, 5000)]
        for (maximum, design) in invalid {
            #expect(HardwareTelemetryProvider.calculateBatteryHealthPercent(maxCapacityMah: maximum, designCapacityMah: design) == nil)
        }
        #expect(HardwareTelemetryProvider.calculateBatteryHealthPercent(maxCapacityMah: 5500, designCapacityMah: 5000) == 100)
        #expect(HardwareTelemetryProvider.parseBatteryProperties(
            smartBattery: ["FullChargeCapacity": 4500, "DesignCapacity": 0], powerSource: nil
        ).healthPercent == nil)
        #expect(HardwareTelemetryProvider.parseBatteryProperties(
            smartBattery: ["FullChargeCapacity": 4500], powerSource: nil
        ).healthPercent == nil)
    }

    @Test func batteryPowerPreservesSignedDischargeAndConvertsMilliwattsToWatts() throws {
        let details = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: [
            "PowerTelemetryData": ["BatteryPower": UInt64(bitPattern: -8419), "SystemLoad": UInt64(8419)],
            "AdapterDetails": ["Watts": 67, "AdapterVoltage": 20_000, "Current": 3350],
            "BatteryData": ["Temperature": 3189, "CycleCount": 123],
            "IsCharging": true, "ExternalConnected": true
        ], powerSource: nil)
        #expect(abs(try #require(details.batteryPowerWatts) - (-8.419)) < 0.000_001)
        #expect(abs(try #require(details.systemPowerWatts) - 8.419) < 0.000_001)
        #expect(details.adapterWatts == 67)
        #expect(details.adapterVoltageMv == 20_000)
        #expect(details.adapterAmperageMa == 3350)
        #expect(details.temperatureCelsius == 31.89)
        #expect(details.cycleCount == 123)
        #expect(details.isCharging)
        #expect(details.isPluggedIn)
    }

    @Test func systemInputPowerIsUsedWhenSystemLoadIsUnavailable() throws {
        let details = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: [
            "PowerTelemetryData": ["SystemPowerIn": 8419, "BatteryPower": 8419]
        ], powerSource: nil)
        #expect(abs(try #require(details.systemPowerWatts) - 8.419) < 0.000_001)
        #expect(abs(try #require(details.batteryPowerWatts) - 8.419) < 0.000_001)
    }

    @Test func batteryTimeSentinelsAreUnknownRatherThanMultiDayEstimates() {
        for charging in [false, true] {
            let details = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: [
                "TimeRemaining": 65_535, "AvgTimeToEmpty": 65_535, "IsCharging": charging
            ], powerSource: ["Time to Empty": 65_535, "Time to Full Charge": 65_535])
            #expect(details.timeRemainingMinutes == nil)
        }
        let fallback = HardwareTelemetryProvider.parseBatteryProperties(
            smartBattery: ["TimeRemaining": 65_535, "AvgTimeToEmpty": 90], powerSource: nil
        )
        #expect(fallback.timeRemainingMinutes == 90)
        let emptyBattery = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: ["TimeRemaining": 0], powerSource: nil)
        #expect(emptyBattery.timeRemainingMinutes == 0)
    }

    @Test(arguments: ["BatteryHealthCondition", "BatteryHealth"])
    func batteryConditionPreservesReportedHealthWithoutInventingAStatus(key: String) {
        let registry = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: [key: "Service Recommended"], powerSource: nil)
        #expect(registry.condition == "Service Recommended")
        let source = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: [:], powerSource: [key: "Good"])
        #expect(source.condition == "Good")
        let blank = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: [key: " \n "], powerSource: nil)
        #expect(blank.condition == nil)
    }

    @Test func missingBatteryPropertiesRemainUnknownInsteadOfBecomingFakeZeroReadings() {
        let details = HardwareTelemetryProvider.parseBatteryProperties(smartBattery: [:], powerSource: nil)
        #expect(details.cycleCount == nil)
        #expect(details.healthPercent == nil)
        #expect(details.maxCapacityMah == nil)
        #expect(details.designCapacityMah == nil)
        #expect(details.condition == nil)
        #expect(details.timeRemainingMinutes == nil)
        #expect(details.adapterWatts == nil)
        #expect(details.adapterVoltageMv == nil)
        #expect(details.adapterAmperageMa == nil)
        #expect(details.batteryPowerWatts == nil)
        #expect(details.systemPowerWatts == nil)
        #expect(details.temperatureCelsius == nil)
        #expect(!details.isCharging)
        #expect(!details.isPluggedIn)
    }

    @Test(arguments: [
        ("Emma's AirPods Pro", BluetoothDeviceBattery.DeviceKind.airpods, "airpods"),
        ("Beats Studio", .headphones, "headphones"),
        ("Wireless Headphones", .headphones, "headphones"),
        ("Magic Keyboard", .keyboard, "keyboard"),
        ("Magic Mouse", .mouse, "computermouse"),
        ("Magic Trackpad", .trackpad, "trackpad"),
        ("Unknown Device", .other, "battery.100percent")
    ])
    func bluetoothNamesChooseRecognizableDeviceKindsAndSymbols(
        name: String, expected: BluetoothDeviceBattery.DeviceKind, symbol: String
    ) {
        let kind = HardwareTelemetryProvider.classifyDeviceKind(productName: name, primaryUsagePage: nil, primaryUsage: nil)
        #expect(kind == expected)
        #expect(kind.symbolName == symbol)
    }

    @Test(arguments: [
        (0x01, 0x06, BluetoothDeviceBattery.DeviceKind.keyboard),
        (0x01, 0x02, .mouse), (0x0D, 0x05, .trackpad), (0x02, 0x06, .other)
    ])
    func bluetoothHIDUsageClassifiesDevicesWhoseNamesGiveNoClue(page: Int, usage: Int, expected: BluetoothDeviceBattery.DeviceKind) {
        #expect(HardwareTelemetryProvider.classifyDeviceKind(
            productName: "Wireless Device", primaryUsagePage: page, primaryUsage: usage
        ) == expected)
    }

    @Test(arguments: [
        ("PMU tdie12", ThermalSensorReading.Part.chip), ("CPU Core 1", .processor),
        ("GPU 0", .graphics), ("ANE 1", .neuralEngine), ("NAND CH0 temp", .storage),
        ("gas gauge battery", .battery), ("Palm Rest", .enclosure),
        ("PMU tdev3", .unknown), ("Panel 2", .unknown)
    ])
    func sensorNamesExposeOnlyThePartIdentifiedByTheHardware(name: String, expected: ThermalSensorReading.Part) throws {
        let sensor = try #require(HardwareTelemetryProvider.normalizeThermalSensors([(name, 40)]).first)
        #expect(sensor.part == expected)
        #expect(sensor.name == name)
    }

    @Test(arguments: [
        ("PMU tdie12", "Chip sensor 12"), ("PMU tdev3", "Unidentified sensor 1"),
        ("GPU MTR Temp Sensor4", "GPU region 4"), ("Super Core 3", "Super core 3"),
        ("gas gauge battery", "Battery charge sensor"), ("PMU tcal", "Calibration reference")
    ])
    func individualReadingsHavePlainNames(name: String, label: String) throws {
        let reading = try #require(HardwareTelemetryProvider.normalizeThermalSensors([(name, 39)]).first)
        #expect(reading.displayName(position: 1) == label)
        #expect(reading.id == name)
    }

    @Test func aCalibrationReferenceIsNeverDisplayedAsALiveChipAverage() {
        let readings = HardwareTelemetryProvider.normalizeThermalSensors([("PMU tdie1", 39), ("PMU tcal", 52)])
        func average(_ sensors: [ThermalSensorReading]) -> Double? {
            ThermalTelemetry(level: .cool, thermalState: .nominal, socTemperatureCelsius: nil,
                             fanRPMs: [], sensors: sensors).socAverageCelsius
        }
        #expect(average(readings) == 39)
        #expect(average(readings.filter(\.isCalibrationReference)) == nil)
    }

    @Test func thermalTelemetryCanBeReadOffTheMainActorWithoutRequiringSensors() async {
        let thermal = await Task.detached { HardwareTelemetryProvider.readThermalTelemetry() }.value
        #expect(thermal.level == ThermalLevel(thermalState: thermal.thermalState))
        #expect(thermal.primaryFanRPM == thermal.fanRPMs.first)
        #expect(thermal.hasSensorData == (thermal.socTemperatureCelsius != nil || !thermal.fanRPMs.isEmpty))
        #expect(thermal.fanRPMs.allSatisfy { $0 >= 0 })
        if let temperature = thermal.socTemperatureCelsius {
            #expect(temperature.isFinite)
        }
    }

    @Test func powerTelemetryCanBeReadOffTheMainActorWithoutRequiringABattery() async {
        let details = await Task.detached { HardwareTelemetryProvider.readPowerBatteryDetails() }.value
        if let health = details.healthPercent { #expect((0...100).contains(health)) }
        if let cycles = details.cycleCount { #expect(cycles >= 0) }
        if let capacity = details.maxCapacityMah { #expect(capacity > 0) }
        if let design = details.designCapacityMah { #expect(design > 0) }
        if let time = details.timeRemainingMinutes { #expect(time >= 0 && time != 65_535) }
        if let watts = details.batteryPowerWatts { #expect(watts.isFinite) }
        if let watts = details.systemPowerWatts { #expect(watts.isFinite && watts > 0) }
        if let temperature = details.temperatureCelsius { #expect(temperature.isFinite) }
    }

    @Test func selfCostSamplingKeepsAppAndAbsentModelCostsSeparateOffTheMainActor() async {
        let samples = await Task.detached {
            let provider = HardwareTelemetryProvider()
            return [provider.sampleSelfCost(), provider.sampleSelfCost()]
        }.value
        for sample in samples {
            #expect(sample.lokiPID == getpid())
            #expect(sample.lokiFootprintBytes > 0)
            #expect(sample.lokiCPUPercent.isFinite && sample.lokiCPUPercent >= 0)
            #expect(sample.mlxServerPID == nil)
            #expect(sample.mlxFootprintBytes == nil)
            #expect(sample.mlxCPUPercent == nil)
        }
        #expect(samples.first?.lokiCPUPercent == 0)
    }

    @Test func bluetoothScanWorksOffTheMainActorWithoutRequiringConnectedDevices() async {
        let devices = await Task.detached { HardwareTelemetryProvider.scanBluetoothBatteries() }.value
        #expect(Set(devices.map(\.id)).count == devices.count)
        for device in devices {
            #expect(!device.id.isEmpty)
            #expect(!device.name.isEmpty)
            #expect((0...100).contains(device.percent))
            #expect(!device.kind.symbolName.isEmpty)
        }
    }

    @Test(arguments: [0, 1, 255, 511])
    func truncatedSMARTLogsDoNotFabricateDiskHealth(byteCount: Int) {
        let health = DiskHealthAndEjectService.parseNVMeSMARTBytes(Data(repeating: 0, count: byteCount))
        #expect(health == .unavailable)
        #expect(!health.isAvailable)
        #expect(health.wearPercentUsed == nil)
        #expect(health.totalBytesWritten == nil)
        #expect(health.totalBytesRead == nil)
        #expect(health.powerOnHours == nil)
        #expect(health.unsafeShutdowns == nil)
        #expect(health.mediaErrors == nil)
        #expect(health.temperatureCelsius == nil)
    }

    @Test func SMARTLogDecodesLittleEndianCountersAndConvertsDataUnitsToBytes() {
        var log = Data(repeating: 0, count: 512)
        log[1] = 0x36 // 310 K, little endian.
        log[2] = 0x01
        log[5] = 4
        writeLittleEndian(200, into: &log, at: 32)
        writeLittleEndian(500, into: &log, at: 48)
        writeLittleEndian(1234, into: &log, at: 128)
        writeLittleEndian(7, into: &log, at: 144)
        writeLittleEndian(0, into: &log, at: 160)

        let health = DiskHealthAndEjectService.parseNVMeSMARTBytes(log)
        #expect(health.isAvailable)
        #expect(health.temperatureCelsius == 37)
        #expect(health.wearPercentUsed == 4)
        #expect(health.totalBytesRead == 102_400_000)
        #expect(health.totalBytesWritten == 256_000_000)
        #expect(health.powerOnHours == 1234)
        #expect(health.unsafeShutdowns == 7)
        #expect(health.mediaErrors == 0)
    }

    @Test func SMARTWearZeroAndHighValuesRemainRealReadings() {
        var zeroLog = Data(repeating: 0, count: 512)
        zeroLog[5] = 0
        let zero = DiskHealthAndEjectService.parseNVMeSMARTBytes(zeroLog)
        #expect(zero.isAvailable)
        #expect(zero.wearPercentUsed == 0)

        var highLog = Data(repeating: 0, count: 512)
        highLog[5] = 255
        let high = DiskHealthAndEjectService.parseNVMeSMARTBytes(highLog)
        #expect(high.isAvailable)
        #expect(high.wearPercentUsed == 255)
    }

    @Test func anInvalidSMARTTemperatureDoesNotDiscardOtherwiseReadableHealth() {
        let health = DiskHealthAndEjectService.parseNVMeSMARTBytes(Data(repeating: 0, count: 512))
        #expect(health.isAvailable)
        #expect(health.temperatureCelsius == nil)
        #expect(health.totalBytesRead == 0)
        #expect(health.totalBytesWritten == 0)
        #expect(health.mediaErrors == 0)
    }

    @Test(arguments: [32, 48])
    func SMARTDataUnitsThatExceedUInt64RemainUnknownInsteadOfWrapping(offset: Int) {
        var log = Data(repeating: 0, count: 512)
        writeLittleEndian(1, into: &log, at: offset)
        log[offset + 8] = 1 // Nonzero upper 64 bits of the 128-bit NVMe counter.
        let oversized = DiskHealthAndEjectService.parseNVMeSMARTBytes(log)
        #expect(oversized.isAvailable)
        #expect((offset == 32 ? oversized.totalBytesRead : oversized.totalBytesWritten) == nil)
        #expect((offset == 32 ? oversized.totalBytesWritten : oversized.totalBytesRead) == 0)

        log[offset + 8] = 0
        writeLittleEndian(UInt64.max, into: &log, at: offset)
        let scaledOverflow = DiskHealthAndEjectService.parseNVMeSMARTBytes(log)
        #expect((offset == 32 ? scaledOverflow.totalBytesRead : scaledOverflow.totalBytesWritten) == nil)
    }

    @Test func systemVolumesAndDevicePathsCannotBecomeEjectTargetsEvenWithExternalFlags() {
        for path in ["/", "/System/Volumes", "/System/Volumes/Data", "/System/Volumes/Preboot", "/dev/disk1"] {
            #expect(!DiskHealthAndEjectService.shouldIncludeVolume(
                path: path, isInternal: false, isEjectable: true, isRemovable: true, isLocal: true
            ))
        }
    }

    @Test func externalEjectableRemovableAndLocalImageVolumesAreEligible() {
        let cases: [(path: String, internalDisk: Bool?, ejectable: Bool, removable: Bool, local: Bool)] = [
            ("/Volumes/External", false, false, false, false),
            ("/Volumes/Ejectable", true, true, false, false),
            ("/Volumes/Removable", true, false, true, false),
            ("/Volumes/Installer", true, false, false, true),
            ("/Volumes/Installer", nil, false, false, true)
        ]
        for fixture in cases {
            #expect(DiskHealthAndEjectService.shouldIncludeVolume(
                path: fixture.path, isInternal: fixture.internalDisk,
                isEjectable: fixture.ejectable, isRemovable: fixture.removable, isLocal: fixture.local
            ))
        }
    }

    @Test func networkSharesAndOrdinaryInternalDirectoriesAreNotEjectTargets() {
        for internalDisk: Bool? in [true, nil] {
            #expect(!DiskHealthAndEjectService.shouldIncludeVolume(
                path: "/Volumes/NetworkShare", isInternal: internalDisk, isEjectable: false, isRemovable: false, isLocal: false
            ))
        }
        #expect(!DiskHealthAndEjectService.shouldIncludeVolume(
            path: "/Users", isInternal: true, isEjectable: false, isRemovable: false, isLocal: true
        ))
    }

    @Test func SMARTReadWorksOffTheMainActorAndAllowsUnsupportedHardware() async {
        let health = await Task.detached { DiskHealthAndEjectService.readNVMeSMARTHealth() }.value
        if health.isAvailable {
            if let used = health.wearPercentUsed { #expect((0...255).contains(used)) }
            if let hours = health.powerOnHours { #expect(hours >= 0) }
            if let shutdowns = health.unsafeShutdowns { #expect(shutdowns >= 0) }
            if let errors = health.mediaErrors { #expect(errors >= 0) }
        } else {
            #expect(health == .unavailable)
        }
    }

    @Test func externalVolumeScanWorksOffTheMainActorAndNeverOffersSystemMounts() async {
        let volumes = await Task.detached { DiskHealthAndEjectService.scanExternalVolumes() }.value
        #expect(Set(volumes.map(\.id)).count == volumes.count)
        for volume in volumes {
            #expect(volume.url.path != "/")
            #expect(volume.url.path != "/System/Volumes")
            #expect(!volume.url.path.hasPrefix("/System/Volumes/"))
            #expect(!volume.url.path.hasPrefix("/dev/"))
            #expect(volume.totalBytes >= 0)
            #expect(volume.freeBytes >= 0)
        }
    }

    private func writeLittleEndian(_ value: UInt64, into data: inout Data, at offset: Int) {
        for byte in 0..<8 {
            data[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8))
        }
    }
}

extension TelemetryExtensionsTests {
    @Test(arguments: [false, true], [false, true])
    func listenerRowsWithPartialProcessVisibilityCannotAuthorizeTermination(readAtScan: Bool, readNow: Bool) {
        let identity = ListenerProcessIdentity(pid: 42, userID: getuid(), startSeconds: 100, startMicroseconds: 999)
        let allowed = PortInspector.matchesCurrentListener(expected: readAtScan ? identity : nil, expectedPort: 8080,
                                                          expectedAddress: "::ffff:127.0.0.1", current: readNow ? identity : nil,
                                                          listeningAddresses: [8080: ["127.0.0.1"]], selfPID: 100)
        #expect(allowed == (readAtScan && readNow))
    }
}

extension TelemetryExtensionsTests {
    @Test(arguments: [("fpe2", [0x13, 0x4A], 1235), ("ui16", [0x04, 0xD2], 1234),
                      ("flt ", [0x00, 0x40, 0x9A, 0x44], 1234), ("flt ", [0, 0, 0, 0], 0),
                      ("ui16", [0x4E, 0x20], 20_000), ("ui16", [0x4E, 0x21], nil),
                      ("flt ", [0, 0, 0xC0, 0x7F], nil), ("flt ", [0, 0, 0x80, 0x7F], nil),
                      ("flt ", [0, 0, 0x80, 0xBF], nil), ("flt ", [0, 0, 0], nil),
                      ("ui16", [4], nil), ("fpe2", [0, 0, 0], nil), ("????", [4, 210], nil)] as [(String, [UInt8], Int?)])
    func fanSpeedDecoderDistinguishesStoppedFansFromMissingOrInvalidReadings(type: String, bytes: [UInt8], expected: Int?) {
        #expect(HardwareTelemetryProvider.parseSMCRPM(type: type, bytes: bytes) == expected)
    }
}
