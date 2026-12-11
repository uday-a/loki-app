import AppKit
import Foundation
import LokiFanKit
import Testing
@testable import Loki

@MainActor private final class ScenarioInstaller: FanHelperInstalling {
    var isInstalled = true
    let actionTitle = "Install fan helper…"
    var result: FanHelperInstallation.Setup = .ready
    var pauseNextSetup = false
    var pausedSetup: CheckedContinuation<Void, Never>?
    var obsoleteReleaseResult: String?
    var obsoleteSetupFinished = false
    var prepares = 0
    var onApproval: () -> String? = { nil }

    func prepare(release: @MainActor () async -> String?) async -> FanHelperInstallation.Setup {
        prepares += 1
        if pauseNextSetup {
            pauseNextSetup = false
            await withCheckedContinuation { pausedSetup = $0 }
            obsoleteReleaseResult = await release()
            obsoleteSetupFinished = true
        }
        return result
    }

    func requestApproval() -> String? { onApproval() }
}

@MainActor private final class ScenarioFans: FanCommandSending {
    var connected = false
    var requests: [Int] = []
    var error: String?
    var holdNextReply = false
    var reply: CheckedContinuation<String?, Never>?

    func set(_ percent: Int) async -> String? {
        requests.append(percent)
        connected = true
        if holdNextReply {
            holdNextReply = false
            return await withCheckedContinuation { reply = $0 }
        }
        return error
    }

    func finish(_ error: String? = nil) {
        reply?.resume(returning: error)
        reply = nil
    }

    func close() {
        connected = false
        finish("Connection closed")
    }
}

@MainActor private final class ScenarioSamples {
    var temperature: Double? = 55
    var fans = [FanTelemetry(id: 0, currentRPM: 2_200, minRPM: 1_000, maxRPM: 5_000),
                FanTelemetry(id: 1, currentRPM: 3_400, minRPM: 1_000, maxRPM: 5_000)]
    var uptime: TimeInterval = 100
    var holdNextReading = false
    var reading: CheckedContinuation<Double?, Never>?
    var tick = 0
    var waits = 0

    func read() async -> ThermalTelemetry {
        let value: Double?
        if holdNextReading {
            holdNextReading = false
            value = await withCheckedContinuation { reading = $0 }
        } else { value = temperature }
        return ThermalTelemetry(level: .cool, thermalState: .nominal, socTemperatureCelsius: value,
                                fanRPMs: fans.map(\.currentRPM), fans: fans)
    }

    func wait() async throws {
        let beginning = tick
        waits += 1
        while beginning == tick { try await Task.sleep(for: .milliseconds(2)) }
    }
}

@MainActor private final class FanScenario {
    let installer = ScenarioInstaller()
    let fans = ScenarioFans()
    let samples = ScenarioSamples()
    let events = NotificationCenter()
    private let suite = "FanControlScenarioTests." + UUID().uuidString
    let defaults: UserDefaults
    lazy var service = makeService()
    static let key = "fanControl.settings"

    /// The scenarios were written for a 30 s glide (10% per 3 s sample); the app's default is 15 s.
    init(glide: Int = 30) {
        defaults = TestDefaults.make(suite)
        defaults.set(glide, forKey: "fanControl.glideSeconds")
    }

    func makeService() -> FanControlService {
        FanControlService(installation: installer, client: fans, defaults: defaults, notificationCenter: events,
                          readThermals: { [samples] in await samples.read() },
                          uptime: { [samples] in samples.uptime },
                          waitForSample: { [samples] in try await samples.wait() })
    }

    func stop() {
        service.endSession()
        installer.pausedSetup?.resume()
        installer.pausedSetup = nil
        samples.reading?.resume(returning: nil)
        samples.reading = nil
        installer.onApproval = { nil }
        defaults.removePersistentDomain(forName: TestDefaults.domain(suite))
    }

    /// Counts its own polls, not wall time. Other suites share the main actor and
    /// can hold it for over two seconds (PopupListComponentsTests renders and
    /// scans pixels there); a 2 s wall-clock deadline ran out while this test
    /// never got a turn, failing about one full run in three.
    func wait(_ condition: () -> Bool) async throws {
        var polls = 0
        while !condition() && polls < 1_000 {
            try await Task.sleep(for: .milliseconds(2))
            polls += 1
        }
        try #require(condition(), "The cooling controller did not reach the expected state")
    }

    func apply(_ mode: FanMode, _ settings: FanSettings) async throws {
        service.apply(mode, settings: settings)
        try await wait { !self.service.isApplying }
    }

    func sample(_ value: Double?, after seconds: TimeInterval = 3) async throws {
        let previous = samples.waits
        samples.temperature = value
        samples.uptime += seconds
        samples.tick += 1
        try await wait { self.samples.waits > previous || self.service.mode == .system || self.service.stateUnconfirmed }
    }
}

@MainActor struct FanControlScenarioTests {
    @Test(arguments: FanMode.allCases, FanMode.allCases)
    func everyModePairUsesOnlyTheNewModeAndItsAcknowledgedTarget(from: FanMode, to: FanMode) async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        var settings = FanSettings()
        settings.manualPercent = 42
        settings.threshold = 65
        settings.startTemperature = 60
        settings.fullTemperature = 80
        settings.startPercent = 20
        rig.samples.temperature = 70
        func target(_ mode: FanMode) -> Int {
            switch mode {
            case .system: -1
            case .manual: 42
            case .max, .autoMax: 100
            case .curve: 60
            }
        }
        try await rig.apply(from, settings)
        try await rig.apply(to, settings)
        #expect(rig.fans.requests == [target(from), target(to)])
        #expect(rig.service.mode == to && !rig.service.stateUnconfirmed && !rig.service.isApplying)
        #expect(rig.fans.connected == (to != .system))
    }

    @Test func theSelected55DegreeThresholdDrivesTheLiveHysteresisAndEveryModeCanReturnControl() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        var settings = FanSettings()
        settings.manualPercent = 37
        settings.threshold = 55
        settings.startTemperature = 50
        settings.startPercent = 20
        settings.fullTemperature = 90
        try await rig.apply(.manual, settings)
        try await rig.apply(.max, settings)
        rig.samples.temperature = 54.9
        try await rig.apply(.autoMax, settings)
        try await rig.sample(55)
        #expect(rig.service.statusText.contains("52"))
        try await rig.sample(52)
        try await rig.sample(51.9)
        #expect(rig.service.statusText.contains("55"))
        rig.samples.temperature = 70
        try await rig.apply(.curve, settings)
        try await rig.sample(91)
        try await rig.sample(49)
        try await rig.apply(.system, settings)
        #expect(rig.fans.requests == [37, 100, -1, 100, 100, -1, 60, 100, 90, -1])
        #expect(!rig.fans.connected && !rig.service.stateUnconfirmed)
        let nextLaunch = rig.makeService()
        #expect(nextLaunch.settings == settings && nextLaunch.mode == .system)
    }

    @Test func gradualCoolingStartsAtTheFasterNormalizedFanAndLimitsBothDirectionsByElapsedTime() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        var settings = FanSettings()
        settings.startTemperature = 50
        settings.startPercent = 20
        settings.fullTemperature = 90
        rig.samples.fans = [FanTelemetry(id: 0, currentRPM: 3_000, minRPM: 2_000, maxRPM: 7_000),
                            FanTelemetry(id: 1, currentRPM: 1_751, minRPM: 1_000, maxRPM: 3_000)]
        // The first fan is faster in RPM but only at 20%. The second is at 37.55%.
        rig.samples.temperature = 89.99 // The ideal target already rounds to 100%, below the full-speed threshold.
        try await rig.apply(.curve, settings)
        try await rig.sample(89.99, after: 1.5)
        try await rig.sample(89.99, after: 0)
        try await rig.sample(89.99, after: 3)
        try await rig.sample(89.99, after: 12) // A delayed sample cannot jump several steps.
        #expect(rig.fans.requests == [38, 43, 43, 53, 63])
        try await rig.sample(70) // The ideal target is 60%.
        try await rig.sample(50, after: 1.5)
        #expect(rig.fans.requests.suffix(2) == [60, 55])
        #expect(rig.service.statusText.contains("55%"))
        try await rig.sample(90, after: 0)
        try await rig.sample(100)
        try await rig.sample(50)
        #expect(rig.fans.requests.suffix(3) == [100, 100, 90])
        try await rig.apply(.system, settings)
        #expect(rig.fans.requests.last == -1 && !rig.fans.connected)
    }

    @Test func cooldownReleasesTheExistingLeaseAndNextEngagementReadsNewPhysicalSpeeds() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.samples.fans = []
        rig.samples.temperature = 40
        try await rig.apply(.curve, FanSettings())
        #expect(rig.fans.requests == [-1] && rig.service.mode == .curve)
        rig.samples.fans = [FanTelemetry(id: 0, currentRPM: 2_000, minRPM: 1_000, maxRPM: 5_000),
                            FanTelemetry(id: 1, currentRPM: 1_100, minRPM: 1_000, maxRPM: 5_000)]
        try await rig.sample(70)
        for _ in 0..<4 { try await rig.sample(40) }
        #expect(rig.fans.requests == [-1, 25, 15, 5, -1, -1])
        #expect(rig.service.statusText == "Waiting for the chip to reach 55 °C")
        rig.samples.fans = [FanTelemetry(id: 0, currentRPM: 1_000, minRPM: 1_000, maxRPM: 5_000),
                            FanTelemetry(id: 1, currentRPM: 4_600, minRPM: 1_000, maxRPM: 5_000)]
        try await rig.sample(58)
        #expect(rig.fans.requests.last == 90) // Do not drop the fan running at 90% on re-entry.
        try await rig.sample(58)
        #expect(rig.fans.requests.last == 80)
    }

    @Test func editingAnEngagedCurveKeepsItsAcknowledgedRampAndCanTaperAnInheritedOverride() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.samples.temperature = 80
        var settings = FanSettings()
        try await rig.apply(.curve, settings)
        try await rig.sample(80)
        #expect(rig.fans.requests == [60, 70])
        settings.fullTemperature = 90
        try await rig.apply(.curve, settings)
        #expect(rig.fans.requests.last == 70) // Reapplying an edit cannot jump back to the measured 60%.
        try await rig.apply(.max, settings)
        rig.samples.temperature = 40
        try await rig.apply(.curve, settings)
        try await rig.sample(40)
        #expect(rig.fans.requests.suffix(3) == [100, 60, 50])
        rig.events.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(!rig.fans.connected && rig.service.mode == .system)
        try await rig.apply(.curve, settings)
        #expect(rig.fans.requests.last == -1) // The old lease cannot restart cooldown on wake.
    }

    @Test func gradualCoolingHandsBackOnIncompleteFanTelemetryWhileAutoMaxUsesTemperatureAlone() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.samples.temperature = 75
        try await rig.apply(.curve, FanSettings())
        rig.samples.fans.removeLast()
        try await rig.sample(75)
        #expect(rig.fans.requests.suffix(2) == [60, -1])
        #expect(rig.service.mode == .system && !rig.fans.connected && rig.service.message?.contains("Fan speed") == true)
        rig.samples.fans = []
        rig.samples.temperature = 82
        try await rig.apply(.autoMax, FanSettings())
        try await rig.sample(76)
        #expect(rig.fans.requests.suffix(2) == [100, -1] && rig.service.mode == .autoMax)
        try await rig.apply(.max, FanSettings())
        #expect(rig.fans.requests.last == 100)
    }

    /// The user's settings: 16% at 55 °C, full at 70 °C. A chip hovering around 55 °C must keep
    /// Loki in control (no flapping to macOS) until it cools below 52 °C, then ease down and release.
    @Test func gradualCoolingHoldsTheStartingSpeedUntilThreeDegreesBelowTheStart() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        var settings = FanSettings()
        settings.startTemperature = 55
        settings.fullTemperature = 70
        settings.startPercent = 16
        rig.samples.temperature = 60
        try await rig.apply(.curve, settings) // Starts from the faster fan's measured 60%.
        try await rig.sample(60)
        try await rig.sample(60) // Eased down to the 60 °C target of 44%.
        for temperature in [54.9, 55, 53, 52] { try await rig.sample(temperature) }
        #expect(rig.fans.requests == [60, 50, 44, 34, 24, 16, 16])
        #expect(rig.service.statusText.contains("16%"))
        try await rig.sample(51.9)
        try await rig.sample(51.9)
        #expect(rig.fans.requests.suffix(2) == [6, -1]) // Eases down, then hands back.
        #expect(rig.service.statusText == "Waiting for the chip to reach 55 °C")
        try await rig.sample(54) // Released: the hold no longer applies until the start is reached again.
        #expect(rig.fans.requests.last == -1)
        try await rig.sample(55)
        #expect(rig.fans.requests.last == 60 && rig.fans.connected)
    }

    /// With a 0% start the hold band asks for minimum speed, which is still Loki's control: editing
    /// the curve there must keep holding instead of handing back.
    @Test func editingAGradualCurveInsideTheHoldBandKeepsHoldingAtZeroPercent() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        var settings = FanSettings()
        settings.startTemperature = 55
        settings.fullTemperature = 70
        settings.startPercent = 0
        rig.samples.temperature = 60
        try await rig.apply(.curve, settings)
        for _ in 0..<6 { try await rig.sample(53) }
        #expect(rig.fans.requests == [60, 50, 40, 30, 20, 10, 0])
        settings.fullTemperature = 75
        try await rig.apply(.curve, settings)
        try await rig.sample(53)
        #expect(rig.fans.requests.suffix(2) == [0, 0])
        #expect(rig.fans.connected && rig.service.mode == .curve)
    }

    /// Regression: Gradual's hold must not leak into Auto Max. Switching while the chip sits between
    /// Auto Max's release (52 °C) and its threshold (55 °C) must wait for 55 °C, not jump to full speed.
    @Test func switchingFromGradualToAutoMaxBelowTheThresholdWaitsForTheThreshold() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        var settings = FanSettings()
        settings.threshold = 55
        settings.startTemperature = 55
        settings.fullTemperature = 70
        settings.startPercent = 16
        rig.samples.temperature = 60
        try await rig.apply(.curve, settings)
        try await rig.sample(53)
        #expect(rig.fans.requests == [60, 50])
        try await rig.apply(.autoMax, settings)
        #expect(rig.fans.requests.last == -1)
        #expect(rig.service.mode == .autoMax && rig.service.statusText == "Waiting for the chip to reach 55 °C")
        try await rig.sample(54.9)
        try await rig.sample(55)
        try await rig.sample(52)
        try await rig.sample(51.9)
        #expect(rig.fans.requests == [60, 50, -1, -1, 100, 100, -1])
    }

    @Test(arguments: [Double?.none, .some(.nan), .some(.infinity), .some(-1), .some(121)])
    func losingATrustworthyChipTemperatureReleasesCoolingAndEndsTheRule(_ reading: Double?) async throws {
        for mode in [FanMode.autoMax, .curve] {
            let rig = FanScenario()
            defer { rig.stop() }
            rig.samples.temperature = 98
            try await rig.apply(mode, FanSettings())
            try await rig.sample(reading)
            #expect(rig.fans.requests == [100, -1])
            #expect(rig.service.mode == .system && !rig.fans.connected)
            #expect(!rig.service.stateUnconfirmed && rig.service.message?.contains("unavailable") == true)
        }
    }

    @Test func supersededInstallerCannotReleaseTheNewModesLease() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.installer.pauseNextSetup = true
        rig.service.apply(.max, settings: FanSettings())
        try await rig.wait { rig.installer.pausedSetup != nil }
        var settings = FanSettings()
        settings.manualPercent = 23
        try await rig.apply(.manual, settings)
        rig.installer.pausedSetup?.resume()
        rig.installer.pausedSetup = nil
        try await rig.wait { rig.installer.obsoleteSetupFinished }
        #expect(rig.installer.obsoleteReleaseResult != nil)
        #expect(rig.fans.requests == [23] && rig.service.mode == .manual)
    }

    @Test func rapidMaxManualSystemSequenceNeverSendsAQueuedObsoleteManualOverride() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.fans.holdNextReply = true
        rig.service.apply(.max, settings: FanSettings())
        try await rig.wait { rig.fans.reply != nil }
        var settings = FanSettings()
        settings.manualPercent = 19
        rig.service.apply(.manual, settings: settings)
        try await rig.wait { rig.installer.prepares == 2 }
        rig.service.apply(.system, settings: settings)
        rig.fans.finish("Old receipt")
        try await rig.wait { !rig.service.isApplying }
        #expect(rig.fans.requests == [100, -1] && !rig.fans.connected)
        #expect(rig.service.mode == .system && rig.service.message == nil && !rig.service.stateUnconfirmed)
        #expect(rig.service.settings != settings)
    }

    @Test func aLateSensorSampleCannotApplyAnAbandonedCoolingRule() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.samples.holdNextReading = true
        rig.service.apply(.curve, settings: FanSettings())
        try await rig.wait { rig.samples.reading != nil }
        try await rig.apply(.max, FanSettings())
        rig.samples.reading?.resume(returning: 20)
        rig.samples.reading = nil
        try await rig.sample(65)
        #expect(rig.service.mode == .max && rig.fans.requests == [100, 100])
    }

    @Test func disconnectBeforeFirstAcknowledgmentCannotClaimAnActiveOverrideOrSaveTheDraft() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.fans.holdNextReply = true
        var settings = FanSettings()
        settings.manualPercent = 17
        rig.service.apply(.manual, settings: settings)
        try await rig.wait { rig.fans.reply != nil }
        rig.fans.connected = false
        rig.fans.finish()
        try await rig.wait { !rig.service.isApplying }
        #expect(rig.service.mode == .system && rig.service.stateUnconfirmed && rig.service.settings != settings)
        #expect(rig.makeService().settings != settings && rig.fans.requests == [17])
    }

    @Test func aDisconnectedHeartbeatCannotQuietlyOpenANewCoolingLease() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        try await rig.apply(.max, FanSettings())
        rig.fans.connected = false
        try await rig.sample(63)
        #expect(rig.fans.requests == [100])
        #expect(rig.service.stateUnconfirmed && rig.service.message?.contains("disconnected") == true)
        try await rig.apply(.system, FanSettings())
        #expect(rig.fans.requests == [100, -1] && !rig.service.stateUnconfirmed)
    }

    @Test func failedAcknowledgmentsNeverSaveEditedSettingsOrClaimThatSystemControlWasRestored() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        var first = FanSettings()
        first.manualPercent = 31
        try await rig.apply(.manual, first)
        var second = first
        second.manualPercent = 78
        rig.fans.error = "Fan controller rejected the request"
        try await rig.apply(.manual, second)
        #expect(rig.service.settings == first && rig.makeService().settings == first)
        #expect(rig.service.message == rig.fans.error && rig.service.stateUnconfirmed)
        try await rig.apply(.system, second)
        #expect(rig.service.stateUnconfirmed && rig.service.message == rig.fans.error)
        rig.fans.error = nil
        try await rig.apply(.system, first)
        #expect(rig.service.mode == .system && !rig.service.stateUnconfirmed)
    }

    @Test(arguments: [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification])
    func inactiveSessionsReleaseTheConnectionAndIgnoreLateReplies(_ notification: Notification.Name) async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.fans.holdNextReply = true
        rig.service.apply(.max, settings: FanSettings())
        try await rig.wait { rig.fans.reply != nil }
        rig.events.post(name: notification, object: nil)
        #expect(rig.service.mode == .system && !rig.fans.connected && !rig.service.isApplying)
        #expect(rig.service.stateUnconfirmed && !rig.service.needsApproval)
        try await rig.apply(.system, FanSettings())
        #expect(!rig.service.stateUnconfirmed && rig.service.message == nil && rig.fans.requests == [100, -1])
    }

    /// Fan control replaces macOS cooling, so the mode the user chose must come back by itself after a
    /// relaunch, restart or wake. Quit and sleep release the fans but must not forget the choice;
    /// only choosing System does.
    @Test func theChosenModeComesBackAfterRelaunchAndWakeUntilSystemIsChosen() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.samples.temperature = 60
        try await rig.apply(.curve, FanSettings.user)
        rig.service.endSession()                                   // quit
        let relaunched = rig.makeService()
        defer { relaunched.endSession() }
        #expect(relaunched.mode == .system)                        // nothing is driven until restore runs
        relaunched.restoreChosenMode()
        try await rig.wait { relaunched.mode == .curve }
        #expect(relaunched.settings == FanSettings.user)

        rig.events.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(relaunched.mode == .system)
        rig.events.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await rig.wait { relaunched.mode == .curve }

        relaunched.apply(.system, settings: relaunched.settings)
        try await rig.wait { !relaunched.isApplying }
        let sent = rig.fans.requests.count
        let afterSystem = rig.makeService()
        afterSystem.restoreChosenMode()
        #expect(afterSystem.mode == .system && !afterSystem.isApplying && rig.fans.requests.count == sent)
    }

    /// The glide time is the user's trade between noise and response: a move across the whole range takes
    /// that long, so each 3 s sample may move 300 / glide percent. A change applies to the running curve,
    /// survives a relaunch, and never slows the jump to full speed at the full temperature.
    @Test func theGlideTimeSetsHowFastGradualCoolingMovesAndIsRemembered() async throws {
        let rig = FanScenario(glide: 15)
        defer { rig.stop() }
        rig.samples.fans = M5Fans.at(0, 0)
        rig.samples.temperature = 67.5                              // curve goal 86%
        try await rig.apply(.curve, FanSettings.user)
        try await rig.sample(67.5)
        try await rig.sample(67.5)
        #expect(rig.fans.requests == [0, 20, 40])
        rig.service.glideSeconds = 60
        try await rig.sample(67.5)
        #expect(rig.fans.requests.last == 45)
        try await rig.sample(70)
        #expect(rig.fans.requests.last == 100)

        rig.service.glideSeconds = 1                               // out of range: clamped, never instant
        #expect(rig.service.glideSeconds == 5)
        rig.service.glideSeconds = 20
        #expect(rig.makeService().glideSeconds == 20)
    }

    @Test func setupFailureReleasesPreviousCoolingAndADeniedApprovalSendsNoCommands() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        try await rig.apply(.max, FanSettings())
        rig.installer.result = .failure("Failed to enable background service")
        try await rig.apply(.manual, FanSettings())
        #expect(!rig.fans.connected && rig.service.stateUnconfirmed && !rig.service.needsApproval)
        #expect(rig.service.message == "Failed to enable background service")
        rig.installer.isInstalled = false
        rig.installer.result = .approval("Install the fan helper")
        rig.installer.onApproval = { "Installation canceled" }
        try await rig.apply(.manual, FanSettings())
        rig.service.showApprovalSettings()
        #expect(rig.service.message == "Installation canceled" && rig.fans.requests == [100])
        rig.installer.onApproval = {
            rig.service.endSession()
            rig.installer.isInstalled = true
            return nil
        }
        rig.service.showApprovalSettings()
        #expect(!rig.service.needsApproval && rig.service.mode == .system && rig.fans.requests == [100])
    }

    @Test(arguments: [45.0, 55.0, 70.0, 85.0])
    func restoringGradualAfterARebuildWaitsForApprovalThenUsesTheLiveTemperature(_ temperature: Double) async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.samples.temperature = temperature
        let settings = FanSettings()
        try await rig.apply(.curve, settings)
        rig.service.endSession()
        let priorCommands = rig.fans.requests.count
        let relaunched = rig.makeService()
        defer { relaunched.endSession() }
        rig.installer.isInstalled = false
        rig.installer.result = .approval("Update the fan helper")
        relaunched.restoreChosenMode()
        try await rig.wait { relaunched.needsApproval }
        rig.installer.onApproval = { "Administrator declined" }
        relaunched.showApprovalSettings()
        relaunched.restoreChosenMode()
        #expect(relaunched.needsApproval && relaunched.mode == .system && !rig.fans.connected)
        #expect(relaunched.message == "Administrator declined" && rig.fans.requests.count == priorCommands)
        rig.installer.isInstalled = true
        rig.installer.result = .ready
        relaunched.showApprovalSettings()
        try await rig.wait { relaunched.mode == .curve && !relaunched.isApplying }
        let expected = temperature < 55 ? -1 : (temperature >= 85 ? 100 : 60)
        #expect(Array(rig.fans.requests.dropFirst(priorCommands)) == [expected])
        #expect(!relaunched.needsApproval && !relaunched.stateUnconfirmed && relaunched.message == nil)
    }

    enum BadFanSample: CaseIterable {
        case missing, duplicate, extra, missingMinimum, missingMaximum, reversedLimits, excessiveMaximum, negativeRPM, excessiveRPM

        var readings: [FanTelemetry] {
            let normal = FanTelemetry(id: 0, currentRPM: 2000, minRPM: 1000, maxRPM: 5000)
            var id = 1, rpm = 2000, low: Int? = 1000, high: Int? = 5000
            switch self {
            case .missing: return [normal]
            case .duplicate: id = 0
            case .extra: return [normal, FanTelemetry(id: 1, currentRPM: rpm, minRPM: low, maxRPM: high),
                                 FanTelemetry(id: 2, currentRPM: rpm, minRPM: low, maxRPM: high)]
            case .missingMinimum: low = nil
            case .missingMaximum: high = nil
            case .reversedLimits: high = 999
            case .excessiveMaximum: high = 20_001
            case .negativeRPM: rpm = -1
            case .excessiveRPM: rpm = 20_001
            }
            return [normal, FanTelemetry(id: id, currentRPM: rpm, minRPM: low, maxRPM: high)]
        }
    }

    @Test(arguments: BadFanSample.allCases, [false, true])
    func invalidSpeedReadingsCannotStartOrRenewGradualCooling(_ bad: BadFanSample, alreadyDriving: Bool) async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.samples.temperature = 65
        if alreadyDriving { try await rig.apply(.curve, FanSettings()) }
        let before = rig.fans.requests.count
        rig.samples.fans = bad.readings
        if alreadyDriving { try await rig.sample(65) }
        else { try await rig.apply(.curve, FanSettings()) }
        #expect(Array(rig.fans.requests.dropFirst(before)) == [-1])
        #expect(rig.service.mode == .system && !rig.fans.connected && !rig.service.stateUnconfirmed)
        #expect(rig.service.message?.contains("Fan speed readings are unavailable") == true)
    }

    @Test func aMalformedDraftDuringSetupCannotActivateAnOlderRequest() async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.installer.pauseNextSetup = true
        rig.service.apply(.max, settings: FanSettings())
        try await rig.wait { rig.installer.pausedSetup != nil }
        var bad = FanSettings()
        bad.manualPercent = 101
        rig.service.apply(.manual, settings: bad)
        rig.installer.pausedSetup?.resume()
        rig.installer.pausedSetup = nil
        try await rig.wait { rig.installer.obsoleteSetupFinished && !rig.service.isApplying }
        #expect(rig.fans.requests.isEmpty && rig.service.mode == .system)
        #expect(rig.service.message?.contains("range") == true && !rig.service.stateUnconfirmed)
    }

    @Test func corruptedAndOutOfRangePreferencesStartInSystemWithDefaultSettings() throws {
        let rig = FanScenario()
        defer { rig.stop() }
        var invalid = FanSettings()
        invalid.fullTemperature = invalid.startTemperature
        for data in [Data("broken settings".utf8), try JSONEncoder().encode(invalid)] {
            rig.defaults.set(data, forKey: FanScenario.key)
            let fresh = rig.makeService()
            #expect(fresh.mode == .system && fresh.settings == FanSettings())
            #expect(rig.fans.requests.isEmpty && !fresh.needsApproval)
        }
    }
}

// MARK: - 100-scenario sweep · FAN-001…080 (ai_docs/fan-scenario-catalog.md)
// Expected values come from the catalog's rules, worked out by hand: a straight line between the
// start and full-speed temperatures, at most 10% per 3 s, 3 °C holds, and every failure handing
// cooling back to macOS. FAN-081…100 (the root helper) live in LokiFanHelperTests.

extension FanSettings {
    /// The user's settings: 16% at 55 °C, full speed at 70 °C, Auto Max at 55 °C, manual 50%.
    fileprivate static var user: FanSettings {
        var settings = FanSettings()
        settings.threshold = 55
        settings.startTemperature = 55
        settings.fullTemperature = 70
        settings.startPercent = 16
        settings.manualPercent = 50
        return settings
    }

    fileprivate func with(_ change: (inout FanSettings) -> Void) -> FanSettings {
        var copy = self
        change(&copy)
        return copy
    }
}

/// M5 Pro fan limits measured on this Mac: left 1350–5349 RPM, right 1350–5777 RPM.
private enum M5Fans {
    static func at(_ left: Int, _ right: Int) -> [FanTelemetry] {
        [FanTelemetry(id: 0, currentRPM: left, minRPM: 1_350, maxRPM: 5_349),
         FanTelemetry(id: 1, currentRPM: right, minRPM: 1_350, maxRPM: 5_777)]
    }
    static let idle = at(0, 0) // macOS has stopped the fans: counts as 0% of the range.
    static let full = at(5_349, 5_777)
}

struct FanPolicyCase: CustomTestStringConvertible, Sendable {
    let id: String
    var settings = FanSettings.user
    let mode: FanMode
    let celsius: Double?
    var driving = false
    let expected: Int?
    var testDescription: String { id }
}

enum FanStep: Sendable {
    case apply(FanMode, at: Double?, FanSettings? = nil)
    case sample(Double?, after: TimeInterval = 3)
    case fans([FanTelemetry])
    case event(Notification.Name)
    case helperFails(String)
}

struct FanControllerCase: CustomTestStringConvertible, Sendable {
    let id: String
    let title: String
    var settings = FanSettings.user
    var fans = M5Fans.idle
    let steps: [FanStep]
    let requests: [Int]
    let mode: FanMode
    var connected: Bool? = nil
    var unconfirmed: Bool? = false
    var status: String? = nil
    var message: String? = nil
    /// What the next launch reads back. Nil skips the check.
    var saved: FanSettings? = nil
    var testDescription: String { "\(id) \(title)" }
}

private func samples(_ temperatures: [Double]) -> [FanStep] { temperatures.map { .sample($0) } }

enum FanSweep {
    static let policy: [FanPolicyCase] = [
        .init(id: "FAN-001", mode: .curve, celsius: 54.9, expected: nil),
        .init(id: "FAN-002", mode: .curve, celsius: 55, expected: 16),
        .init(id: "FAN-003", mode: .curve, celsius: 56, expected: 22),
        .init(id: "FAN-004", mode: .curve, celsius: 57.5, expected: 30),
        .init(id: "FAN-005", mode: .curve, celsius: 60, expected: 44),
        .init(id: "FAN-006", mode: .curve, celsius: 62.5, expected: 58),
        .init(id: "FAN-007", mode: .curve, celsius: 65, expected: 72),
        .init(id: "FAN-008", mode: .curve, celsius: 67.5, expected: 86),
        .init(id: "FAN-009", mode: .curve, celsius: 70, expected: 100),
        .init(id: "FAN-010", mode: .curve, celsius: 85, expected: 100),
        .init(id: "FAN-011", mode: .curve, celsius: 53, driving: true, expected: 16),
        .init(id: "FAN-012", mode: .curve, celsius: 52, driving: true, expected: 16),
        .init(id: "FAN-013", mode: .curve, celsius: 51.9, driving: true, expected: nil),
        .init(id: "FAN-014", mode: .autoMax, celsius: 54.9, expected: nil),
        .init(id: "FAN-015", mode: .autoMax, celsius: 55, expected: 100),
        .init(id: "FAN-016", mode: .autoMax, celsius: 52, driving: true, expected: 100),
        .init(id: "FAN-017", mode: .autoMax, celsius: 51.9, driving: true, expected: nil),
        .init(id: "FAN-018", mode: .manual, celsius: nil, expected: 50),
        .init(id: "FAN-019", mode: .max, celsius: nil, expected: 100),
        .init(id: "FAN-020", mode: .system, celsius: 90, driving: true, expected: nil),
        .init(id: "FAN-021", settings: FanSettings(), mode: .curve, celsius: 70, expected: 63),
        .init(id: "FAN-022", settings: FanSettings.user.with { $0.fullTemperature = 55 }, mode: .curve, celsius: 90, expected: nil),
        .init(id: "FAN-023", mode: .curve, celsius: nil, driving: true, expected: nil),
        .init(id: "FAN-024", mode: .curve, celsius: 121, driving: true, expected: nil),
        .init(id: "FAN-025", mode: .autoMax, celsius: .nan, driving: true, expected: nil),
    ]

    static let waiting = "Waiting for the chip to reach 55 °C"
    static let boosting = "Full speed until the chip cools below 52 °C"

    static let controller: [FanControllerCase] = [
        .init(id: "FAN-026", title: "Gradual chosen on a cool chip waits", steps: [.apply(.curve, at: 45)],
              requests: [-1], mode: .curve, connected: true, status: waiting),
        .init(id: "FAN-027", title: "Warm-up follows the line in 10% steps",
              steps: [.apply(.curve, at: 45)] + samples([50, 55, 57, 60, 60, 60, 60]),
              requests: [-1, -1, 0, 10, 20, 30, 40, 44], mode: .curve, status: "Target · 44% of fan range"),
        .init(id: "FAN-028", title: "Hovering around 55 °C never hands back",
              steps: [.apply(.curve, at: 56)] + samples([54.5, 55.5, 53, 56, 52.5]),
              requests: [0, 10, 19, 16, 22, 16], mode: .curve, connected: true),
        .init(id: "FAN-029", title: "Cooling below 52 °C eases down then hands back",
              steps: [.apply(.curve, at: 60)] + samples([60, 60, 51, 51, 51]),
              requests: [0, 10, 20, 10, -1, -1], mode: .curve, status: waiting),
        .init(id: "FAN-030", title: "After release only 55 °C re-engages",
              steps: [.apply(.curve, at: 56)] + samples([51, 54, 54.9, 55]),
              requests: [0, -1, -1, -1, 0], mode: .curve),
        .init(id: "FAN-031", title: "Spike to full speed, then eases down",
              steps: [.apply(.curve, at: 60)] + samples([70, 69, 65]),
              requests: [0, 100, 94, 84], mode: .curve, status: "Easing down · target 84%"),
        .init(id: "FAN-032", title: "Chosen hot stays at full speed",
              steps: [.apply(.curve, at: 75)] + samples([80, 90]),
              requests: [100, 100, 100], mode: .curve, status: "Target · 100% of fan range"),
        .init(id: "FAN-033", title: "Full speed to a cold chip eases down over 30 s",
              steps: [.apply(.curve, at: 70)] + samples(Array(repeating: 40, count: 10)),
              requests: [100, 90, 80, 70, 60, 50, 40, 30, 20, 10, -1], mode: .curve, status: waiting),
        .init(id: "FAN-034", title: "A late sample cannot jump",
              steps: [.apply(.curve, at: 60), .sample(60, after: 12)], requests: [0, 10], mode: .curve),
        .init(id: "FAN-035", title: "Early samples move a partial step",
              steps: [.apply(.curve, at: 60), .sample(60, after: 1.5), .sample(60, after: 0)],
              requests: [0, 5, 5], mode: .curve),
        .init(id: "FAN-036", title: "Fans already at max are not dropped suddenly", fans: M5Fans.full,
              steps: [.apply(.curve, at: 60)] + samples([60, 60]), requests: [100, 90, 80], mode: .curve),
        .init(id: "FAN-037", title: "Starts from the faster fan", fans: M5Fans.at(5_349, 0),
              steps: [.apply(.curve, at: 60)], requests: [100], mode: .curve),
        .init(id: "FAN-038", title: "One fan missing hands back", fans: [M5Fans.idle[0]],
              steps: [.apply(.curve, at: 60)], requests: [-1], mode: .system, connected: false,
              message: "Fan speed readings are unavailable. Control returned to macOS."),
        .init(id: "FAN-039", title: "Full speed needs no fan readings", fans: [M5Fans.idle[0]],
              steps: [.apply(.curve, at: 70), .fans(M5Fans.idle), .sample(60)],
              requests: [100, 90], mode: .curve, connected: true),
        .init(id: "FAN-040", title: "Invalid fan limits hand back",
              fans: [FanTelemetry(id: 0, currentRPM: 0, minRPM: 0, maxRPM: 5_349), M5Fans.idle[1]],
              steps: [.apply(.curve, at: 60)], requests: [-1], mode: .system, connected: false),
        .init(id: "FAN-041", title: "Sensor lost mid-ramp hands back",
              steps: [.apply(.curve, at: 60), .sample(nil)], requests: [0, -1], mode: .system, connected: false,
              message: "Chip temperature is unavailable. Control returned to macOS."),
        .init(id: "FAN-042", title: "Auto Max sensor NaN hands back",
              steps: [.apply(.autoMax, at: 60), .sample(.nan)], requests: [100, -1], mode: .system, connected: false),
        .init(id: "FAN-043", title: "Impossible 130 °C reading hands back",
              steps: [.apply(.curve, at: 60), .sample(130)], requests: [0, -1], mode: .system, connected: false),
        .init(id: "FAN-044", title: "Auto Max full cycle at 55 °C",
              steps: [.apply(.autoMax, at: 50)] + samples([54.9, 55, 53, 52, 51.9, 54, 55]),
              requests: [-1, -1, 100, 100, 100, -1, -1, 100], mode: .autoMax, connected: true, status: boosting),
        .init(id: "FAN-045", title: "Auto Max hovering 52–56 °C never flaps",
              steps: [.apply(.autoMax, at: 56)] + samples([52.5, 54, 52, 53.5]),
              requests: [100, 100, 100, 100, 100], mode: .autoMax, status: boosting),
        .init(id: "FAN-046", title: "Gradual → Auto Max at 53 °C waits for 55 °C",
              steps: [.apply(.curve, at: 60), .sample(53), .apply(.autoMax, at: 53), .sample(55)],
              requests: [0, 10, -1, 100], mode: .autoMax, status: boosting),
        .init(id: "FAN-047", title: "Gradual → Auto Max at 60 °C goes full",
              steps: [.apply(.curve, at: 60), .apply(.autoMax, at: 60)], requests: [0, 100], mode: .autoMax),
        .init(id: "FAN-048", title: "Auto Max → Gradual at 53 °C eases down",
              steps: [.apply(.autoMax, at: 56), .fans(M5Fans.full), .apply(.curve, at: 53), .sample(53), .sample(53)],
              requests: [100, 100, 90, 80], mode: .curve, connected: true),
        .init(id: "FAN-049", title: "Max → Gradual on a cool chip eases down", fans: M5Fans.full,
              steps: [.apply(.max, at: 40), .apply(.curve, at: 40), .sample(40)],
              requests: [100, 100, 90], mode: .curve),
        .init(id: "FAN-050", title: "Manual 50% → Gradual continues from measured speed", fans: M5Fans.at(3_350, 3_564),
              steps: [.apply(.manual, at: 60), .apply(.curve, at: 60), .sample(60)],
              requests: [50, 51, 44], mode: .curve),
        .init(id: "FAN-051", title: "Gradual → System",
              steps: [.apply(.curve, at: 60), .apply(.system, at: 60)], requests: [0, -1], mode: .system,
              connected: false, status: "Cooling managed by macOS"),
        .init(id: "FAN-052", title: "Gradual waiting → Max",
              steps: [.apply(.curve, at: 50), .apply(.max, at: 50)], requests: [-1, 100], mode: .max,
              status: "Fans set to full speed"),
        .init(id: "FAN-053", title: "Gradual → Manual 50%",
              steps: [.apply(.curve, at: 60), .apply(.manual, at: 60)], requests: [0, 50], mode: .manual,
              status: "Fans set to 50% of their speed range"),
        .init(id: "FAN-054", title: "Editing full temperature keeps the ramp",
              steps: [.apply(.curve, at: 60), .sample(60), .apply(.curve, at: 60, FanSettings.user.with { $0.fullTemperature = 75 }),
                      .sample(60)],
              requests: [0, 10, 10, 20], mode: .curve, saved: FanSettings.user.with { $0.fullTemperature = 75 }),
        .init(id: "FAN-055", title: "Editing start above the chip holds 3 °C then releases",
              steps: [.apply(.curve, at: 60), .sample(60),
                      .apply(.curve, at: 60, FanSettings.user.with { $0.startTemperature = 62; $0.fullTemperature = 75 }),
                      .sample(60), .sample(58), .sample(58)],
              requests: [0, 10, 10, 16, 6, -1], mode: .curve, status: "Waiting for the chip to reach 62 °C"),
        .init(id: "FAN-056", title: "0% start holds minimum speed across an edit",
              settings: FanSettings.user.with { $0.startPercent = 0 },
              steps: [.apply(.curve, at: 60), .sample(53),
                      .apply(.curve, at: 53, FanSettings.user.with { $0.startPercent = 0; $0.fullTemperature = 75 }), .sample(53)],
              requests: [0, 0, 0, 0], mode: .curve, connected: true),
        .init(id: "FAN-057", title: "Sleep ends the session; after wake starts fresh",
              steps: [.apply(.curve, at: 60), .event(NSWorkspace.willSleepNotification), .apply(.curve, at: 60)],
              requests: [0, 0], mode: .curve, connected: true),
        .init(id: "FAN-058", title: "User switch during Auto Max hands back",
              steps: [.apply(.autoMax, at: 60), .event(NSWorkspace.sessionDidResignActiveNotification)],
              requests: [100], mode: .system, connected: false, unconfirmed: true),
        .init(id: "FAN-059", title: "Sleep while waiting hands back",
              steps: [.apply(.curve, at: 40), .event(NSWorkspace.willSleepNotification)],
              requests: [-1], mode: .system, connected: false, unconfirmed: nil),
        .init(id: "FAN-060", title: "Helper fails the first command",
              steps: [.helperFails("Helper unavailable"), .apply(.curve, at: 60)],
              requests: [0], mode: .system, connected: false, unconfirmed: true, status: "Fan state unconfirmed",
              message: "Helper unavailable", saved: FanSettings()),
        .init(id: "FAN-061", title: "Helper fails mid-session",
              steps: [.apply(.curve, at: 60), .helperFails("Helper unavailable"), .sample(60)],
              requests: [0, 10], mode: .curve, connected: false, unconfirmed: true, status: "Fan state unconfirmed"),
        .init(id: "FAN-062", title: "Full temperature equal to start is refused",
              steps: [.apply(.curve, at: 60, FanSettings.user.with { $0.fullTemperature = 55 })],
              requests: [], mode: .system, message: "Choose a full-speed temperature above the starting temperature."),
        .init(id: "FAN-063", title: "Manual 101% is refused",
              steps: [.apply(.manual, at: 60, FanSettings.user.with { $0.manualPercent = 101 })],
              requests: [], mode: .system, message: "Choose fan speeds and temperatures within the supported ranges."),
        .init(id: "FAN-064", title: "Invalid edit keeps the running curve",
              steps: [.apply(.curve, at: 60), .apply(.curve, at: 60, FanSettings.user.with { $0.fullTemperature = 50 }), .sample(60)],
              requests: [0, 10], mode: .curve, connected: true,
              message: "Choose a full-speed temperature above the starting temperature.", saved: .user),
        .init(id: "FAN-065", title: "Settings persist; the next launch starts in System",
              steps: [.apply(.curve, at: 60)], requests: [0], mode: .curve, saved: .user),
        .init(id: "FAN-066", title: "Auto Max at 105 °C waits at 100 °C",
              settings: FanSettings.user.with { $0.threshold = 105 },
              steps: [.apply(.autoMax, at: 100)], requests: [-1], mode: .autoMax,
              status: "Waiting for the chip to reach 105 °C"),
        .init(id: "FAN-067", title: "Auto Max at 15 °C goes full at 20 °C",
              settings: FanSettings.user.with { $0.threshold = 15 },
              steps: [.apply(.autoMax, at: 20)], requests: [100], mode: .autoMax),
        .init(id: "FAN-068", title: "Gradual chosen at 95 °C",
              steps: [.apply(.curve, at: 95), .sample(95)], requests: [100, 100], mode: .curve),
        .init(id: "FAN-069", title: "Slow warm-up tracks the line",
              steps: [.apply(.curve, at: 50)] + samples([51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62]),
              requests: [-1, -1, -1, -1, -1, 0, 10, 20, 30, 38, 44, 50, 55], mode: .curve,
              status: "Target · 55% of fan range"),
        .init(id: "FAN-070", title: "Slow cool-down tracks the line, holds, releases",
              steps: [.apply(.curve, at: 62)] + samples(Array(repeating: 62, count: 6)
                                                        + [61, 60, 59, 58, 57, 56, 55, 54, 53, 52, 51, 50]),
              requests: [0, 10, 20, 30, 40, 50, 55, 50, 44, 38, 33, 27, 22, 16, 16, 16, 16, 6, -1],
              mode: .curve, status: waiting),
        .init(id: "FAN-071", title: "Auto Max waiting, sensor lost",
              steps: [.apply(.autoMax, at: 50), .sample(nil)], requests: [-1, -1], mode: .system, connected: false,
              message: "Chip temperature is unavailable. Control returned to macOS."),
        .init(id: "FAN-072", title: "Max → System → Auto Max",
              steps: [.apply(.max, at: 60), .apply(.system, at: 60), .apply(.autoMax, at: 60)],
              requests: [100, -1, 100], mode: .autoMax, connected: true),
        .init(id: "FAN-073", title: "Manual → System",
              steps: [.apply(.manual, at: 60), .apply(.system, at: 60)], requests: [50, -1], mode: .system, connected: false),
        .init(id: "FAN-074", title: "Ramp crossing full temperature goes full",
              steps: [.apply(.curve, at: 60)] + samples([65, 70]), requests: [0, 10, 100], mode: .curve),
        .init(id: "FAN-075", title: "Fans reading above max are clamped", fans: M5Fans.at(5_400, 5_800),
              steps: [.apply(.curve, at: 60)], requests: [100], mode: .curve),
        .init(id: "FAN-076", title: "Auto Max boosting → System",
              steps: [.apply(.autoMax, at: 60), .apply(.system, at: 60)], requests: [100, -1], mode: .system, connected: false),
        .init(id: "FAN-077", title: "Manual 0% is minimum speed", settings: FanSettings.user.with { $0.manualPercent = 0 },
              steps: [.apply(.manual, at: nil)], requests: [0], mode: .manual),
        .init(id: "FAN-078", title: "Manual 100%", settings: FanSettings.user.with { $0.manualPercent = 100 },
              steps: [.apply(.manual, at: nil)], requests: [100], mode: .manual, status: "Fans set to full speed"),
        .init(id: "FAN-079", title: "Gradual chosen exactly at 70 °C goes full",
              steps: [.apply(.curve, at: 70)], requests: [100], mode: .curve),
        .init(id: "FAN-080", title: "Default curve warm-up at 60 °C", settings: FanSettings(),
              steps: [.apply(.curve, at: 60)] + samples([60, 60, 60, 60]),
              requests: [0, 10, 20, 30, 38], mode: .curve, status: "Target · 38% of fan range"),
    ]
}

@MainActor struct FanScenarioSweepTests {
    @Test func catalogHasEightyUniqueAppScenarios() {
        let ids = FanSweep.policy.map(\.id) + FanSweep.controller.map(\.id)
        #expect(ids.count == 80 && Set(ids).count == 80)
        #expect(ids == (1...80).map { String(format: "FAN-%03d", $0) })
    }

    @Test(arguments: FanSweep.policy)
    func speedFormula(_ scenario: FanPolicyCase) {
        let target = scenario.settings.coolingTarget(for: scenario.mode, celsius: scenario.celsius, driving: scenario.driving)
        #expect(target == scenario.expected, "\(scenario.id)")
    }

    @Test(arguments: FanSweep.controller)
    func controllerOverTime(_ scenario: FanControllerCase) async throws {
        let rig = FanScenario()
        defer { rig.stop() }
        rig.samples.fans = scenario.fans
        for step in scenario.steps {
            switch step {
            case let .apply(mode, temperature, settings):
                rig.samples.temperature = temperature
                try await rig.apply(mode, settings ?? scenario.settings)
            case let .sample(temperature, seconds):
                try await rig.sample(temperature, after: seconds)
            case let .fans(fans):
                rig.samples.fans = fans
            case let .event(name):
                rig.events.post(name: name, object: nil)
            case let .helperFails(error):
                rig.fans.error = error
            }
        }
        let service = rig.service
        #expect(rig.fans.requests == scenario.requests, "\(scenario.id) requests")
        #expect(service.mode == scenario.mode, "\(scenario.id) mode")
        if let connected = scenario.connected { #expect(rig.fans.connected == connected, "\(scenario.id) connection") }
        if let unconfirmed = scenario.unconfirmed { #expect(service.stateUnconfirmed == unconfirmed, "\(scenario.id) unconfirmed") }
        if let status = scenario.status { #expect(service.statusText == status, "\(scenario.id) status") }
        if let message = scenario.message { #expect(service.message == message, "\(scenario.id) message") }
        if let saved = scenario.saved {
            let nextLaunch = rig.makeService()
            #expect(nextLaunch.settings == saved && nextLaunch.mode == .system, "\(scenario.id) saved settings")
        }
    }
}
