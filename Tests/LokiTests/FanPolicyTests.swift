import LokiFanKit
import Testing
@testable import Loki

struct FanPolicyTests {
    @Test func systemNeverRequestsAnOverrideAndManualUsesTheChosenFractionOfEachFansRange() {
        var settings = FanSettings()
        settings.manualPercent = 37
        #expect(settings.target(for: .system, celsius: 90, wasBoosting: true) == nil)
        #expect(settings.target(for: .manual, celsius: nil, wasBoosting: false) == 37)
        #expect(settings.target(for: .max, celsius: nil, wasBoosting: false) == 100)
    }

    @Test(arguments: [55, 80])
    func autoMaxUsesTheChosenThresholdAndReleasesOnlyAfterCooling(threshold: Int) {
        var settings = FanSettings()
        settings.threshold = threshold
        let trigger = Double(threshold)
        #expect(settings.target(for: .autoMax, celsius: trigger - 0.1, wasBoosting: false) == nil)
        #expect(settings.target(for: .autoMax, celsius: trigger, wasBoosting: false) == 100)
        #expect(settings.target(for: .autoMax, celsius: trigger - 3, wasBoosting: true) == 100)
        #expect(settings.target(for: .autoMax, celsius: trigger - 3.1, wasBoosting: true) == nil)
    }

    @Test func curveHonorsBothEndpointsAndUsesFirmwareBelowTheStart() {
        var settings = FanSettings()
        settings.startTemperature = 50
        settings.fullTemperature = 90
        settings.startPercent = 20
        #expect(settings.target(for: .curve, celsius: 49, wasBoosting: false) == nil)
        #expect(settings.target(for: .curve, celsius: 50, wasBoosting: false) == 20)
        #expect(settings.target(for: .curve, celsius: 70, wasBoosting: false) == 60)
        #expect(settings.target(for: .curve, celsius: 90, wasBoosting: false) == 100)
        #expect(settings.target(for: .curve, celsius: 98, wasBoosting: false) == 100)
    }

    /// A chip hovering at the start temperature must not flap between Loki and macOS,
    /// but a curve that is not yet driving the fans must still wait for the start.
    @Test(arguments: [0, 16, 25])
    func curveHoldsTheStartingSpeedThreeDegreesBelowTheStartOnlyWhileDriving(startPercent: Int) {
        var settings = FanSettings()
        settings.startTemperature = 55
        settings.fullTemperature = 70
        settings.startPercent = startPercent
        #expect(settings.coolingTarget(for: .curve, celsius: 54.9, driving: false) == nil)
        #expect(settings.coolingTarget(for: .curve, celsius: 52, driving: false) == nil)
        #expect(settings.coolingTarget(for: .curve, celsius: 54.9, driving: true) == startPercent)
        #expect(settings.coolingTarget(for: .curve, celsius: 52, driving: true) == startPercent)
        #expect(settings.coolingTarget(for: .curve, celsius: 51.9, driving: true) == nil)
        // Above the start the hold changes nothing: the line is the same either way.
        #expect(settings.coolingTarget(for: .curve, celsius: 60, driving: true)
                == settings.coolingTarget(for: .curve, celsius: 60, driving: false))
    }

    @Test func badTemperatureOrCorruptPreferencesCannotDriveAControlRule() {
        var settings = FanSettings()
        for mode in [FanMode.autoMax, .curve] {
            for sample: Double? in [nil, .nan, .infinity, -20, 130] {
                #expect(settings.target(for: mode, celsius: sample, wasBoosting: true) == nil)
            }
        }
        settings.fullTemperature = settings.startTemperature
        #expect(!settings.isValid)
        #expect(settings.target(for: .curve, celsius: 85, wasBoosting: false) == nil)
        settings = FanSettings()
        settings.manualPercent = 101
        #expect(settings.target(for: .manual, celsius: 60, wasBoosting: false) == nil)
    }

    @Test(arguments: 15...105)
    func automaticCoolingRidesOutNoiseReleasesAndCanTriggerAgain(threshold: Int) {
        var settings = FanSettings()
        settings.threshold = threshold
        let trigger = Double(threshold)
        let release = trigger - 3
        let sequence: [(Double, Int?)] = [
            (trigger.nextDown, nil), (trigger, 100), (trigger.nextDown, 100),
            (release, 100), (release.nextUp, 100), (release.nextDown, nil),
            (release.nextUp, nil), (trigger.nextDown, nil), (trigger.nextUp, 100)
        ]
        var boosting = false
        for (temperature, expected) in sequence {
            let target = settings.target(for: .autoMax, celsius: temperature, wasBoosting: boosting)
            #expect(target == expected, "At \(temperature) °C, previous boost was \(boosting)")
            boosting = target == 100
        }
    }

    @Test(arguments: [0, 15, 37, 99, 100])
    func everySupportedCurveIntervalRisesToFullSpeedWithNearestWholePercentages(startPercent: Int) {
        var settings = FanSettings()
        settings.startPercent = startPercent
        for start in 15..<105 {
            settings.startTemperature = start
            for end in (start + 1)...105 {
                settings.fullTemperature = end
                let span = end - start
                for temperature in start...end {
                    // Integer arithmetic gives an independent reference for rounding, including exact halves.
                    let numerator = (temperature - start) * (100 - startPercent)
                    let expected = startPercent + (2 * numerator + span) / (2 * span)
                    let actual = settings.target(for: .curve, celsius: Double(temperature), wasBoosting: false)
                    if actual != expected {
                        Issue.record("Curve \(start)–\(end) °C starting at \(startPercent)%: expected \(expected)% at \(temperature) °C, got \(String(describing: actual))")
                        return
                    }
                }
            }
        }
    }

    @Test func fractionalCurveReadingsKeepBothSidesOfARoundingBoundaryDistinct() {
        var settings = FanSettings()
        settings.startPercent = 15
        settings.startTemperature = 50
        settings.fullTemperature = 60
        let midpoint = 57.0 // Exactly 74.5% of the fan's range.
        #expect(settings.target(for: .curve, celsius: midpoint.nextDown, wasBoosting: true) == 74)
        #expect(settings.target(for: .curve, celsius: midpoint, wasBoosting: false) == 75)
        #expect(settings.target(for: .curve, celsius: midpoint.nextUp, wasBoosting: true) == 75)
    }

    @Test func onlyTemperatureDependentModesReleaseOnUnusableSensorReadings() {
        let samples: [Double?] = [nil, .nan, .infinity, -.infinity, 10.0.nextDown, 120.0.nextUp]
        var settings = FanSettings()
        for percent in [0, 1, 50, 99, 100] {
            settings.manualPercent = percent
            for sample in samples {
                for previousBoost in [false, true] {
                    #expect(settings.target(for: .system, celsius: sample, wasBoosting: previousBoost) == nil)
                    #expect(settings.target(for: .manual, celsius: sample, wasBoosting: previousBoost) == percent)
                    #expect(settings.target(for: .max, celsius: sample, wasBoosting: previousBoost) == 100)
                    #expect(settings.target(for: .autoMax, celsius: sample, wasBoosting: previousBoost) == nil)
                    #expect(settings.target(for: .curve, celsius: sample, wasBoosting: previousBoost) == nil)
                }
            }
        }
        for mode in [FanMode.autoMax, .curve] {
            #expect(settings.target(for: mode, celsius: 10, wasBoosting: true) == nil)
            #expect(settings.target(for: mode, celsius: 120, wasBoosting: false) == 100)
        }
    }

    @Test func outOfRangeSavedInputsMakeEveryModeDeferToTheSystem() {
        let ranges: [(WritableKeyPath<FanSettings, Int>, ClosedRange<Int>)] = [
            (\.manualPercent, 0...100), (\.startPercent, 0...100), (\.threshold, 15...105),
            (\.startTemperature, 15...105), (\.fullTemperature, 15...105)
        ]
        for (key, range) in ranges {
            for invalid in [range.lowerBound - 1, range.upperBound + 1, .min, .max] {
                var settings = FanSettings()
                settings[keyPath: key] = invalid
                #expect(!settings.isValid)
                for mode in FanMode.allCases {
                    #expect(settings.target(for: mode, celsius: 110, wasBoosting: true) == nil)
                }
            }
        }
        for end in [54, 55] {
            var settings = FanSettings()
            settings.startTemperature = 55
            settings.fullTemperature = end
            #expect(!settings.isValid)
            #expect(settings.target(for: .curve, celsius: 55, wasBoosting: false) == nil)
        }
    }
}

@MainActor private final class TestFanInstallation: FanHelperInstalling {
    var isInstalled = false
    var actionTitle = "Install fan helper…"
    var installsOnApproval = true
    private(set) var approvals = 0

    func prepare(release: @MainActor () async -> String?) async -> FanHelperInstallation.Setup {
        isInstalled ? .ready : .approval("Install the fan helper")
    }

    func requestApproval() -> String? {
        approvals += 1
        isInstalled = installsOnApproval
        return nil
    }
}

@MainActor private final class RecordingFanClient: FanCommandSending {
    private(set) var connected = false
    private(set) var targets: [Int] = []
    func set(_ percent: Int) async -> String? {
        connected = true
        targets.append(percent)
        return nil
    }
    func close() { connected = false }
}

@MainActor struct FanSetupTests {
    private func waitForRequest(_ service: FanControlService) async throws {
        await waitUntil(polls: 1_000, every: .milliseconds(5)) { !service.isApplying }
        try #require(!service.isApplying)
    }

    @Test func installingTheHelperAppliesOnlyTheMostRecentlyChosenMode() async throws {
        let installation = TestFanInstallation(), client = RecordingFanClient()
        let service = FanControlService(installation: installation, client: client)
        defer { service.endSession() }
        service.apply(.max, settings: service.settings)
        try await waitForRequest(service)
        service.apply(.manual, settings: service.settings)
        try await waitForRequest(service)
        #expect(service.needsApproval && client.targets.isEmpty && installation.approvals == 0)

        service.showApprovalSettings()
        try await waitForRequest(service)
        #expect(service.mode == .manual && !service.needsApproval)
        #expect(client.targets == [service.settings.manualPercent] && installation.approvals == 1)
    }

    @Test func externalApprovalWaitsForTheUserToContinueTheRequestedMode() async throws {
        let installation = TestFanInstallation(), client = RecordingFanClient()
        installation.installsOnApproval = false
        let service = FanControlService(installation: installation, client: client)
        defer { service.endSession() }
        service.apply(.max, settings: service.settings)
        try await waitForRequest(service)
        service.showApprovalSettings()
        #expect(service.approvalActionTitle == "Use Max" && client.targets.isEmpty)
        installation.isInstalled = true
        service.showApprovalSettings()
        try await waitForRequest(service)
        #expect(service.mode == .max && client.targets == [100] && installation.approvals == 1)
    }

    @Test(arguments: [true, false])
    func choosingSystemOrEndingASessionCancelsAnUnapprovedFanChange(endSession: Bool) async throws {
        let installation = TestFanInstallation(), client = RecordingFanClient()
        let service = FanControlService(installation: installation, client: client)
        defer { service.endSession() }
        service.apply(.max, settings: service.settings)
        try await waitForRequest(service)
        try #require(service.needsApproval)
        if endSession { service.endSession() }
        else { service.apply(.system, settings: service.settings); try await waitForRequest(service) }
        service.showApprovalSettings()
        #expect(!service.needsApproval && service.mode == .system)
        #expect(installation.approvals == 0 && client.targets.isEmpty)
    }
}
