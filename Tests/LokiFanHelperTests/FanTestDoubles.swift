import Foundation
@testable import LokiFanHelper

final class MemoryJournal: FanJournaling {
    private var claims: [Int: FanClaim] = [:]
    var failNextSave = false
    var afterSave: (([Int: FanClaim]) -> Void)?
    var indices: Set<Int> { Set(claims.keys) }
    func load() throws -> [Int: FanClaim] { claims }
    func save(_ claims: [Int: FanClaim]) throws {
        if failNextSave {
            failNextSave = false
            throw FanFailure("Recovery record unavailable")
        }
        self.claims = claims
        afterSave?(claims)
    }
}

final class FakeFans: FanDriving {
    var manual = [false, false]
    var targets = [0, 0]
    var minimum = [1000, 1000]
    var maximum = [5000, 6000]
    var rejectTarget: Int?
    var rejectRestore: Int?
    var unreadableTarget: Int?
    var rejectSnapshot = false
    var writes = 0
    var afterTargetWrite: ((Int) -> Void)?
    var afterModeWrite: ((Bool, Int) -> Void)?
    var failReadbackAfterWrite: Int?
    func fans() throws -> [FanState] {
        if rejectSnapshot { throw FanFailure("Fan limits unavailable") }
        return (0..<2).map { FanState(index: $0, manual: manual[$0], minimum: minimum[$0], maximum: maximum[$0], target: targets[$0]) }
    }
    func isManual(_ index: Int) throws -> Bool { manual[index] }
    func target(_ index: Int) throws -> Int {
        if unreadableTarget == index { throw FanFailure("Target unavailable") }
        return targets[index]
    }
    func setManual(_ enabled: Bool, fan: Int) throws -> Bool {
        guard manual[fan] != enabled else { return false }
        if !enabled && rejectRestore == fan { throw FanFailure("Controller unavailable") }
        writes += 1
        manual[fan] = enabled
        afterModeWrite?(enabled, fan)
        return true
    }
    func setTarget(_ rpm: Int, fan: Int) throws {
        if rejectTarget == fan { throw FanFailure("Target rejected") }
        writes += 1
        targets[fan] = rpm
        afterTargetWrite?(fan)
        if failReadbackAfterWrite == fan { throw FanFailure("Target could not be verified") }
    }
}
