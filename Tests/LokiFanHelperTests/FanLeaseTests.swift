import Foundation
import Testing
@testable import LokiFanHelper

struct FanLeaseTests {
    @Test func firmwareManagedIdleIsAvailableWithoutAcceptingUnknownModes() {
        #expect(FanDriver.manualMode(type: "ui8 ", bytes: [3]) == false)
        #expect(FanDriver.manualMode(type: "ui8 ", bytes: [0]) == false)
        #expect(FanDriver.manualMode(type: "ui8 ", bytes: [1]) == true)
        #expect(FanDriver.manualMode(type: "ui8 ", bytes: [2]) == nil)
        #expect(FanDriver.manualMode(type: "ui8 ", bytes: []) == nil)
        #expect(FanDriver.manualMode(type: "ui8 ", bytes: [0, 0]) == nil)
        #expect(FanDriver.manualMode(type: "flt ", bytes: [1]) == nil)
    }

    @Test func heartbeatsRenewOwnershipWithoutRewritingTheController() throws {
        let fans = FakeFans(), journal = MemoryJournal(), client = UUID()
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        try lease.apply(percent: 50, sender: client, now: 100)
        #expect(fans.targets == [3000, 3500])
        let writes = fans.writes
        try lease.apply(percent: 50, sender: client, now: 108)
        #expect(fans.writes == writes)
        #expect(!lease.isExpired(at: 115))
        #expect(lease.isExpired(at: 123))
        #expect(throws: FanFailure.self) { try lease.apply(percent: -1, sender: UUID(), now: 109) }
        try lease.restore()
        #expect(fans.manual == [false, false])
        #expect(journal.indices.isEmpty)
    }

    @Test func refusesAnExistingManualFanBeforeChangingEitherOne() throws {
        let fans = FakeFans(), journal = MemoryJournal()
        fans.manual[1] = true
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: UUID(), now: 0) }
        #expect(fans.writes == 0)
        #expect(journal.indices.isEmpty)
    }

    @Test func systemModeIsOnlyConfirmedWhenFirmwareOwnsEveryFan() throws {
        let fans = FakeFans(), journal = MemoryJournal(), client = UUID()
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        fans.manual[0] = true
        #expect(throws: FanFailure.self) { try lease.apply(percent: -1, sender: client, now: 0) }
        #expect(fans.writes == 0)
        fans.manual[0] = false
        try lease.apply(percent: -1, sender: client, now: 1)
        #expect(fans.writes == 0)
    }

    @Test func partialFailuresAreRolledBackAndUnconfirmedRestoresSurviveRestart() throws {
        let fans = FakeFans(), journal = MemoryJournal()
        fans.rejectTarget = 1
        fans.rejectRestore = 0
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: UUID(), now: 0) }
        #expect(lease.owner == nil)
        #expect(journal.indices == [0])
        #expect(fans.manual == [true, false])
        fans.rejectRestore = nil
        let restarted = try FanLease(openDriver: { fans }, journal: journal)
        try restarted.restore()
        #expect(journal.indices.isEmpty)
        #expect(fans.manual == [false, false])
    }

    @Test func yieldsToAnotherControllerOnExternalTargetChange() throws {
        let fans = FakeFans(), journal = MemoryJournal(), client = UUID()
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        try lease.apply(percent: 50, sender: client, now: 0)
        fans.targets[0] = 3500
        #expect(throws: FanFailure.self) { try lease.apply(percent: 50, sender: client, now: 3) }
        #expect(fans.manual == [true, false])
        #expect(journal.indices.isEmpty)
    }

    @Test func verifiesOwnershipSeparatelyForEachFanDuringRecovery() throws {
        let fans = FakeFans(), journal = MemoryJournal(), client = UUID()
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        try lease.apply(percent: 50, sender: client, now: 0)
        fans.unreadableTarget = 0
        #expect(throws: FanFailure.self) { try lease.restore() }
        #expect(journal.indices == [0])
        #expect(fans.manual == [true, false])
        fans.unreadableTarget = nil
        fans.targets[0] = 4200
        let restarted = try FanLease(openDriver: { fans }, journal: journal)
        try restarted.restore()
        #expect(fans.manual == [true, false])
        #expect(journal.indices.isEmpty)
    }

    @Test func refusesAFanClaimedWhileTheFirstFanWasBeingChanged() throws {
        let fans = FakeFans(), journal = MemoryJournal()
        fans.afterTargetWrite = { [unowned fans] index in
            if index == 0 {
                fans.manual[1] = true
                fans.targets[1] = 4100
            }
        }
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: UUID(), now: 0) }
        #expect(fans.targets[1] == 4100)
        #expect(fans.manual == [false, true])
        #expect(journal.indices.isEmpty)
    }

    @Test func yieldsAFanChangedWhileTheFirstFanWasUpdatingToANewSpeed() throws {
        let fans = FakeFans(), journal = MemoryJournal(), client = UUID()
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        try lease.apply(percent: 50, sender: client, now: 0)
        fans.afterTargetWrite = { [unowned fans] index in
            if index == 0 { fans.targets[1] = 4100 }
        }
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: client, now: 3) }
        #expect(fans.targets[1] == 4100)
        #expect(fans.manual == [false, true])
        #expect(journal.indices.isEmpty)
    }

    @Test func aForeignModeChangeDuringJournalCommitMustNotBeAdopted() throws {
        let fans = FakeFans(), journal = MemoryJournal()
        journal.afterSave = { claims in
            if claims[0] != nil && claims[0]?.confirmedRPM == nil {
                fans.manual[0] = true
                fans.targets[0] = 4200
            }
        }
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: UUID(), now: 0) }
        #expect(fans.targets[0] == 4200)
        #expect(fans.manual == [true, false])
        #expect(journal.indices.isEmpty)
    }

    @Test func journalCleanupFailureMustNotResetAFanThatLokiNeverAcquired() throws {
        let fans = FakeFans(), journal = MemoryJournal()
        journal.afterSave = { [unowned journal] claims in
            if claims[0] != nil {
                fans.manual[0] = true
                fans.targets[0] = 4200
                journal.failNextSave = true
            }
        }
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: UUID(), now: 0) }
        try lease.restore()
        #expect(fans.targets[0] == 4200)
        #expect(fans.manual == [true, false])
        #expect(fans.writes == 0)
        #expect(journal.indices.isEmpty)
    }

    @Test func anUnconfirmedSuccessfulWriteIsRolledBackOnBothFans() throws {
        let fans = FakeFans(), journal = MemoryJournal()
        fans.failReadbackAfterWrite = 1
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: UUID(), now: 0) }
        #expect(fans.targets == [5000, 6000])
        #expect(fans.manual == [false, false])
        #expect(journal.indices.isEmpty)
    }

    @Test func failedJournalWritesNeverLeaveUntrackedHardwareChanges() throws {
        let fans = FakeFans(), journal = MemoryJournal(), client = UUID()
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        journal.failNextSave = true
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: client, now: 0) }
        #expect(fans.writes == 0)
        fans.afterTargetWrite = { _ in journal.failNextSave = true }
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: client, now: 3) }
        #expect(fans.manual == [false, false])
        #expect(journal.indices.isEmpty)
    }

    @Test func lostTelemetryCannotStartOrRenewALease() throws {
        let fans = FakeFans(), journal = MemoryJournal(), client = UUID()
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        fans.rejectSnapshot = true
        #expect(throws: FanFailure.self) { try lease.apply(percent: 50, sender: client, now: 0) }
        #expect(fans.writes == 0)
        fans.rejectSnapshot = false
        try lease.apply(percent: 100, sender: client, now: 3)
        fans.rejectSnapshot = true
        #expect(throws: FanFailure.self) { try lease.apply(percent: 100, sender: client, now: 6) }
        #expect(fans.manual == [false, false])
        #expect(journal.indices.isEmpty)
    }

    @Test func aFailedJournalClearIsRetriedWithoutChangingAnAlreadyReleasedFan() throws {
        let fans = FakeFans(), journal = MemoryJournal()
        let lease = try FanLease(openDriver: { fans }, journal: journal)
        try lease.apply(percent: 50, sender: UUID(), now: 0)
        journal.failNextSave = true
        #expect(throws: FanFailure.self) { try lease.restore() }
        #expect(fans.manual == [false, false])
        #expect(journal.indices == [0])
        let writes = fans.writes
        try lease.restore()
        #expect(fans.writes == writes)
        #expect(journal.indices.isEmpty)
    }

    @Test func onDiskJournalPreservesUnconfirmedClaimsAcrossRestartAndRejectsInvalidClaims() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let journal = FanJournal(url: url)
        #expect(try journal.load().isEmpty)
        let expected = [0: FanClaim(confirmedRPM: nil), 1: FanClaim(confirmedRPM: 6000)]
        try journal.save(expected)
        #expect(try FanJournal(url: url).load() == expected)
        for bad in [[2: FanClaim(confirmedRPM: 5000)], [0: FanClaim(confirmedRPM: -1)]] {
            try journal.save(bad)
            #expect(throws: FanFailure.self) { try journal.load() }
        }
        try Data("{".utf8).write(to: url)
        #expect(throws: DecodingError.self) { try journal.load() }
        #expect(try Data(contentsOf: url) == Data("{".utf8))
    }
}
