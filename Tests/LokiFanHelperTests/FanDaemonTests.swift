import Foundation
import Testing
import os
@testable import LokiFanHelper

private struct FakeHelper {
    let fans: FakeFans
    let journal: MemoryJournal
    let state = OSAllocatedUnfairLock(initialState: FanHostState(uptime: 100, consoleUID: 501, thermalState: .nominal))
    let service: Service

    init(fans: FakeFans = FakeFans(), journal: MemoryJournal = MemoryJournal()) throws {
        self.fans = fans
        self.journal = journal
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        service = Service(lease: lease, hostState: { [state] in state.withLock { $0 } })
    }
}

struct FanDaemonTests {
    @Test func anIdleConnectionCannotStartCoolingAfterSleepingAndWaking() throws {
        let helper = try FakeHelper()
        defer { _ = helper.service.shutdown() }
        let waiting = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(-1, from: waiting) == nil)
        helper.service.powerChange(sleeping: true)
        #expect(helper.service.apply(50, from: waiting) != nil)
        helper.service.powerChange(sleeping: false)
        #expect(helper.service.apply(50, from: waiting) != nil)
        #expect(helper.fans.writes == 0)
        let fresh = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(50, from: fresh) == nil)
    }

    @Test(arguments: [ProcessInfo.ThermalState.serious, .critical], [-1, 50])
    func thermalPressureReleasesTheOwnerEvenWhenAnotherConnectionReportsFirst(_ pressure: ProcessInfo.ThermalState, request: Int) throws {
        let helper = try FakeHelper()
        defer { _ = helper.service.shutdown() }
        let owner = try #require(helper.service.openClient(uid: 501))
        let second = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(100, from: owner) == nil)
        helper.state.withLock { $0.thermalState = pressure }
        let error = helper.service.apply(request, from: second)
        #expect((error == nil) == (request == -1))
        #expect(helper.fans.manual == [false, false])
        #expect(helper.journal.indices.isEmpty)
    }

    @Test func watchdogHandsCoolingBackWhenPressureRisesWithoutARequest() throws {
        let helper = try FakeHelper()
        let owner = try #require(helper.service.openClient(uid: 501))
        helper.state.withLock { $0.thermalState = .fair }
        #expect(helper.service.apply(100, from: owner) == nil)
        helper.state.withLock { $0.thermalState = .serious }
        helper.service.checkLease()
        #expect(helper.fans.manual == [false, false])
        #expect(helper.journal.indices.isEmpty)
        #expect(helper.service.apply(100, from: owner) != nil)
    }

    @Test func aFailedShutdownReportsFailureAndRestartRestoresTheRemainingFan() throws {
        let fans = FakeFans(), journal = MemoryJournal()
        do {
            let helper = try FakeHelper(fans: fans, journal: journal)
            let owner = try #require(helper.service.openClient(uid: 501))
            #expect(helper.service.apply(100, from: owner) == nil)
            fans.rejectRestore = 1
            #expect(!helper.service.shutdown())
            #expect(journal.indices == [1])
        }
        let restarted = try FakeHelper(fans: fans, journal: journal)
        fans.rejectRestore = nil
        restarted.service.recover()
        #expect(fans.manual == [false, false])
        #expect(journal.indices.isEmpty)
        #expect(restarted.service.shutdown())
    }

    @Test func aLateDisconnectCannotReleaseANewerSessionAndASwitchedUserCannotRenew() throws {
        let helper = try FakeHelper()
        defer { _ = helper.service.shutdown() }
        let first = try #require(helper.service.openClient(uid: 501))
        let second = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(100, from: first) == nil)
        #expect(helper.service.apply(-1, from: second) != nil)
        helper.service.disconnect(first)
        #expect(helper.fans.manual == [false, false])
        #expect(helper.service.apply(50, from: second) == nil)
        helper.service.disconnect(first)
        #expect(helper.fans.manual == [true, true])
        helper.state.withLock { $0.consoleUID = 502 }
        helper.service.checkLease()
        #expect(helper.fans.manual == [false, false])
        #expect(helper.service.apply(100, from: second) != nil)
        #expect(helper.service.openClient(uid: 501) == nil)
    }

    @Test func expiryCannotBeRenewedByAQueuedRequestAtTheDeadline() throws {
        let helper = try FakeHelper()
        defer { _ = helper.service.shutdown() }
        let owner = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(100, from: owner) == nil)
        for invalid in [Int.min, -2, 101, Int.max] {
            helper.state.withLock { $0.uptime = 112 }
            #expect(helper.service.apply(invalid, from: owner) != nil)
        }
        helper.state.withLock { $0.uptime = 115 }
        #expect(helper.service.apply(100, from: owner) != nil)
        #expect(helper.fans.manual == [false, false])
        #expect(helper.journal.indices.isEmpty)
    }

    @Test func timerRestoresAnExpiredLeaseWithoutAnotherRequest() async throws {
        let helper = try FakeHelper()
        defer { _ = helper.service.shutdown() }
        let completed = OSAllocatedUnfairLock(initialState: false)
        helper.fans.afterModeWrite = { manual, index in
            if !manual && index == 1 { completed.withLock { $0 = true } }
        }
        let owner = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(100, from: owner) == nil)
        helper.state.withLock { $0.uptime = 120 }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while !completed.withLock({ $0 }) && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(completed.withLock { $0 })
        #expect(helper.service.apply(100, from: owner) != nil)
        #expect(helper.journal.indices.isEmpty)
    }

    @Test func failedSleepRestorationIsRetriedAndWakeDoesNotReapplyThePreviousSpeed() throws {
        let helper = try FakeHelper()
        defer { _ = helper.service.shutdown() }
        let owner = try #require(helper.service.openClient(uid: 501))
        #expect(helper.service.apply(100, from: owner) == nil)
        helper.fans.rejectRestore = 1
        helper.service.powerChange(sleeping: true)
        #expect(helper.journal.indices == [1])
        #expect(helper.fans.manual == [false, true])
        helper.fans.rejectRestore = nil
        helper.service.powerChange(sleeping: false)
        #expect(helper.fans.manual == [false, false])
        #expect(helper.journal.indices.isEmpty)
        #expect(helper.service.apply(100, from: owner) != nil)
    }
}
