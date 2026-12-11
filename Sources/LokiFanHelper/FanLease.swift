import Foundation

struct FanClaim: Codable, Equatable {
    let confirmedRPM: Int?
}

protocol FanJournaling {
    func load() throws -> [Int: FanClaim]
    func save(_ claims: [Int: FanClaim]) throws
}

/// Per-boot intent survives daemon crashes; the directory is writable only by root.
/// Record a fan before switching its mode, and clear it only after verifying automatic mode.
struct FanJournal: FanJournaling {
    private let url: URL

    init(url: URL = URL(fileURLWithPath: "/private/var/run/com.uday.loki.fan-lease")) {
        self.url = url
    }

    func load() throws -> [Int: FanClaim] {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
        let claims = try JSONDecoder().decode([Int: FanClaim].self, from: data)
        guard claims.keys.allSatisfy({ (0..<2).contains($0) }),
              claims.values.compactMap(\.confirmedRPM).allSatisfy({ (1...20_000).contains($0) }) else {
            throw FanFailure("The cooling recovery record is invalid.")
        }
        return claims
    }

    func save(_ claims: [Int: FanClaim]) throws {
        try JSONEncoder().encode(claims).write(to: url, options: .atomic)
    }
}

/// Access is serialized by the daemon. A lease belongs to one authenticated connection.
final class FanLease {
    private let openDriver: () throws -> any FanDriving
    private let journal: any FanJournaling
    private(set) var recorded: [Int: FanClaim]
    private(set) var owner: UUID?
    private var expires: TimeInterval = 0
    // Acquisition can discover a foreign manual fan after its intent is on disk.
    // Even a failed journal clear must only retry the bookkeeping for that fan.
    private var neverAcquired: Set<Int> = []

    init(openDriver: @escaping () throws -> any FanDriving, journal: any FanJournaling) throws {
        self.openDriver = openDriver
        self.journal = journal
        recorded = try journal.load()
    }

    func isExpired(at time: TimeInterval) -> Bool { owner != nil && time >= expires }

    func apply(percent: Int, sender: UUID, now: TimeInterval) throws {
        guard (-1...100).contains(percent) else { throw FanFailure("Choose a speed between 0 and 100 percent.") }
        guard owner == nil || owner == sender else { throw FanFailure("Another Loki session is controlling the fans.") }
        if percent == -1 {
            try restore()
            let fans = try openDriver().fans()
            guard !fans.isEmpty, fans.allSatisfy({ !$0.manual }) else {
                throw FanFailure("Another app is controlling a fan. Return it to System mode first.")
            }
            return
        }
        if owner == nil, !recorded.isEmpty { try restore() }
        do {
            let driver = try openDriver()
            let fans = try driver.fans()
            guard !fans.isEmpty else { throw FanFailure("No controllable fans were found.") }
            // Check all fans before any change. Never acquire one already in manual mode.
            for fan in fans {
                try checkOwnership(previous: recorded[fan.index]?.confirmedRPM, manual: fan.manual, target: fan.target)
            }
            for fan in fans {
                let target = fan.minimum + Int((Double(fan.maximum - fan.minimum) * Double(percent) / 100).rounded())
                let previous = recorded[fan.index]
                if previous?.confirmedRPM == target { continue }
                // Until readback succeeds, either target may be in effect if the daemon dies.
                try record(FanClaim(confirmedRPM: nil), for: fan.index)
                // A previous fan's write/readback can take seconds. Recheck this fan after
                // the journal write and before touching its hardware.
                if let confirmed = previous?.confirmedRPM {
                    do {
                        try checkOwnership(previous: confirmed, manual: driver.isManual(fan.index), target: driver.target(fan.index))
                    } catch {
                        // We have not issued a write to this fan, so its earlier claim still describes it.
                        recorded[fan.index] = previous
                        try journal.save(recorded)
                        throw error
                    }
                } else if try !driver.setManual(true, fan: fan.index) {
                    neverAcquired.insert(fan.index)
                    throw FanFailure("Another app is controlling a fan. Return it to System mode first.")
                }
                try driver.setTarget(target, fan: fan.index)
                try record(FanClaim(confirmedRPM: target), for: fan.index)
            }
            owner = sender
            expires = now + 15
        } catch {
            let original = error
            do { try restore() }
            catch { throw FanFailure("\(original.localizedDescription) Retrying the return to system control.") }
            throw original
        }
    }

    private func checkOwnership(previous: Int?, manual: Bool, target: @autoclosure () throws -> Int) throws {
        if let previous {
            guard manual, abs(try target() - previous) <= 1 else {
                throw FanFailure("Another controller changed the fan settings.")
            }
        } else if manual {
            throw FanFailure("Another app is controlling a fan. Return it to System mode first.")
        }
    }

    func restore() throws {
        owner = nil
        expires = 0
        guard !recorded.isEmpty else { return }
        let driver = try openDriver()
        var failure: Error?
        for index in recorded.keys.sorted() {
            do {
                if neverAcquired.contains(index) {
                    try record(nil, for: index)
                    neverAcquired.remove(index)
                    continue
                }
                // A different confirmed target means another controller has taken ownership.
                if let previous = recorded[index]?.confirmedRPM, try driver.isManual(index),
                   abs(try driver.target(index) - previous) > 1 {
                    NSLog("Loki yielded fan %d to another controller", index + 1)
                } else {
                    try driver.setManual(false, fan: index)
                }
                try record(nil, for: index)
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    private func record(_ claim: FanClaim?, for index: Int) throws {
        var next = recorded
        next[index] = claim
        try journal.save(next)
        recorded = next
    }
}
