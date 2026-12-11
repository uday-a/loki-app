import Foundation
import Testing
import os
@testable import LokiFanHelper

// 100-scenario sweep · FAN-081…100 (ai_docs/fan-scenario-catalog.md): the root helper that
// writes the fans, on this Mac's measured limits (left 1350–5349 RPM, right 1350–5777 RPM).

private func m5Fans() -> FakeFans {
    let fans = FakeFans()
    fans.minimum = [1_350, 1_350]
    fans.maximum = [5_349, 5_777]
    return fans
}

private struct M5Helper {
    let fans = m5Fans()
    let journal = MemoryJournal()
    let state = OSAllocatedUnfairLock(initialState: FanHostState(uptime: 100, consoleUID: 501, thermalState: .nominal))
    let service: Service

    init() throws {
        let lease = try FanLease(openDriver: { [fans] in fans }, journal: journal)
        service = Service(lease: lease, hostState: { [state] in state.withLock { $0 } })
    }

    var isSystemControlled: Bool { fans.manual == [false, false] && journal.indices.isEmpty }
}

struct FanHelperScenarioSweepTests {
    @Test(arguments: [(81, 16, [1_990, 2_058]), (82, 44, [3_110, 3_298]), (83, 72, [4_229, 4_537]),
                      (84, 100, [5_349, 5_777]), (85, 0, [1_350, 1_350]), (86, 50, [3_350, 3_564])])
    func percentBecomesTheSameShareOfEachFansRange(id: Int, percent: Int, rpm: [Int]) throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(percent, from: loki) == nil, "FAN-0\(id)")
        #expect(helper.fans.targets == rpm, "FAN-0\(id)")
        // 0% is minimum speed under Loki's control, never a stopped fan.
        #expect(helper.fans.manual == [true, true], "FAN-0\(id)")
    }

    @Test func fan087HandingBackLeavesBothFansAutomaticWithNoRecoveryRecord() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(44, from: loki) == nil)
        #expect(helper.service.apply(-1, from: loki) == nil)
        #expect(helper.isSystemControlled)
    }

    @Test func fan088SameSpeedHeartbeatsDoNotRewriteTheHardware() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(44, from: loki) == nil)
        let writes = helper.fans.writes
        for second in [103, 106, 109] {
            helper.state.withLock { $0.uptime = TimeInterval(second) }
            #expect(helper.service.apply(44, from: loki) == nil)
        }
        #expect(helper.fans.writes == writes)
    }

    @Test func fan089EachRampStepWritesOnlyTheNewTargets() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(10, from: loki) == nil)
        #expect(helper.fans.targets == [1_750, 1_793] && helper.fans.writes == 4) // two mode + two target writes
        #expect(helper.service.apply(20, from: loki) == nil)
        #expect(helper.fans.targets == [2_150, 2_235] && helper.fans.writes == 6)
        #expect(helper.service.apply(30, from: loki) == nil)
        #expect(helper.fans.targets == [2_550, 2_678] && helper.fans.writes == 8)
    }

    @Test(arguments: [(90, 101), (91, -2)])
    func outOfRangeSpeedsAreRefusedWithoutTouchingTheFans(id: Int, percent: Int) throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(percent, from: loki) != nil, "FAN-0\(id)")
        #expect(helper.fans.writes == 0 && helper.isSystemControlled, "FAN-0\(id)")
    }

    @Test func fan092AFanAnotherAppControlsIsNeverTaken() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        helper.fans.manual[1] = true
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(50, from: loki) != nil)
        #expect(helper.fans.writes == 0 && helper.journal.indices.isEmpty)
    }

    @Test func fan093WithoutAHeartbeatFor15SecondsTheWatchdogHandsBack() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(44, from: loki) == nil)
        helper.state.withLock { $0.uptime = 114.9 }
        helper.service.checkLease()
        #expect(helper.fans.manual == [true, true]) // Still inside the 15 s lease.
        helper.state.withLock { $0.uptime = 115 }
        helper.service.checkLease()
        #expect(helper.isSystemControlled)
    }

    @Test func fan094ThermalPressureHandsBackAndRefusesNewSpeeds() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(16, from: loki) == nil)
        helper.state.withLock { $0.thermalState = .serious }
        helper.service.checkLease()
        #expect(helper.isSystemControlled)
        #expect(helper.service.apply(50, from: loki) != nil)
        #expect(helper.isSystemControlled)
    }

    @Test func fan095SleepHandsBackAndOnlyAFreshConnectionCanDriveAfterWake() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(44, from: loki) == nil)
        helper.service.powerChange(sleeping: true)
        #expect(helper.isSystemControlled)
        #expect(helper.service.openClient(uid: 501) == nil) // No new sessions while asleep.
        helper.service.powerChange(sleeping: false)
        #expect(helper.service.apply(44, from: loki) != nil)
        let fresh = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(44, from: fresh) == nil)
        #expect(helper.fans.targets == [3_110, 3_298])
    }

    @Test func fan096SwitchingUsersHandsBack() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(72, from: loki) == nil)
        helper.state.withLock { $0.consoleUID = 502 }
        helper.service.checkLease()
        #expect(helper.isSystemControlled)
        #expect(helper.service.apply(72, from: loki) != nil)
    }

    @Test func fan097ASecondConnectionCannotTakeOverTheFans() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let owner = try #require(helper.service.openClient(uid: 501))
        let second = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(44, from: owner) == nil)
        #expect(helper.service.apply(100, from: second) != nil)
        #expect(helper.service.apply(-1, from: second) != nil)
        #expect(helper.fans.targets == [3_110, 3_298] && helper.fans.manual == [true, true])
    }

    @Test func fan098AfterAHelperCrashTheRelaunchRestoresAutomaticControl() throws {
        let fans = m5Fans(), journal = MemoryJournal()
        let crashed = try FanLease(openDriver: { fans }, journal: journal)
        try crashed.apply(percent: 72, sender: UUID(), now: 100) // The daemon dies here: no restore.
        #expect(fans.manual == [true, true] && journal.indices == [0, 1])
        let relaunched = Service(lease: try FanLease(openDriver: { fans }, journal: journal),
                                 hostState: { FanHostState(uptime: 5, consoleUID: 501, thermalState: .nominal) })
        relaunched.recover()
        #expect(fans.manual == [false, false] && journal.indices.isEmpty)
        #expect(relaunched.shutdown())
    }

    @Test func fan099LokiDisconnectingHandsBack() throws {
        let helper = try M5Helper()
        defer { _ = helper.service.shutdown() }
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(100, from: loki) == nil)
        helper.service.disconnect(loki)
        #expect(helper.isSystemControlled)
        #expect(helper.service.apply(100, from: loki) != nil)
    }

    @Test func fan100ShutdownWhileDrivingHandsBackAndReportsClean() throws {
        let helper = try M5Helper()
        let loki = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(50, from: loki) == nil)
        #expect(helper.service.shutdown())
        #expect(helper.isSystemControlled)
    }
}
