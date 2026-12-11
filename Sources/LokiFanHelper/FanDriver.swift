import Foundation
import IOKit
import LokiFanKit

struct FanFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct FanState {
    let index: Int
    let manual: Bool
    let minimum: Int
    let maximum: Int
    let target: Int
}

protocol FanDriving {
    func fans() throws -> [FanState]
    func isManual(_ index: Int) throws -> Bool
    func target(_ index: Int) throws -> Int
    /// Returns true when this call changed the mode. An already-manual fan belongs to its prior controller.
    @discardableResult func setManual(_ enabled: Bool, fan: Int) throws -> Bool
    func setTarget(_ rpm: Int, fan: Int) throws
}

/// Restricted to the two physical fans and key formats reported by supported M5 Pro notebooks.
final class FanDriver: FanDriving {
    private let connection: io_connect_t

    init() throws {
        guard FanIPC.supportsHardware else { throw FanFailure("Fan control is unavailable on this Mac.") }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw FanFailure("The Mac’s fan controller is unavailable.") }
        defer { IOObjectRelease(service) }
        var handle: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &handle) == KERN_SUCCESS else {
            throw FanFailure("Could not open the Mac’s fan controller.")
        }
        connection = handle
    }

    deinit { IOServiceClose(connection) }

    func fans() throws -> [FanState] {
        guard let count = SMCReader.read("FNum", connection: connection),
              count.type == "ui8 ", count.bytes == [2] else { throw FanFailure("Unrecognized fan configuration.") }
        return try (0..<2).map { index in
            let minimum = try rpm("F\(index)Mn"), maximum = try rpm("F\(index)Mx")
            guard minimum > 0, maximum > minimum else { throw FanFailure("Fan speed limits are unavailable.") }
            return try FanState(index: index, manual: isManual(index), minimum: minimum, maximum: maximum,
                                target: target(index))
        }
    }

    private func rpm(_ key: String) throws -> Int {
        guard let reading = SMCReader.read(key, connection: connection),
              reading.type == "flt ", reading.bytes.count == 4 else { throw FanFailure("Could not read fan speed.") }
        let bits = reading.bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        let speed = Float(bitPattern: bits)
        guard speed.isFinite, (0...20_000).contains(speed) else { throw FanFailure("The fan speed reading is invalid.") }
        return Int(speed.rounded())
    }

    func isManual(_ index: Int) throws -> Bool {
        guard (0..<2).contains(index), let reading = SMCReader.read("F\(index)md", connection: connection),
              let manual = Self.manualMode(type: reading.type, bytes: reading.bytes) else {
            throw FanFailure("This fan’s control mode is unavailable.")
        }
        return manual
    }

    func target(_ index: Int) throws -> Int {
        guard (0..<2).contains(index) else { throw FanFailure("Unknown fan.") }
        return try rpm("F\(index)Tg")
    }

    static func manualMode(type: String, bytes: [UInt8]) -> Bool? {
        guard type == "ui8 " else { return nil }
        switch bytes {
        case [0], [3]: return false // Automatic or system-managed idle.
        case [1]: return true
        default: return nil
        }
    }

    @discardableResult func setManual(_ enabled: Bool, fan: Int) throws -> Bool {
        if try isManual(fan) == enabled { return false }
        try write(key: "F\(fan)md", bytes: [enabled ? 1 : 0])
        try verify { try self.isManual(fan) == enabled }
        return true
    }

    func setTarget(_ target: Int, fan: Int) throws {
        guard (0..<2).contains(fan), try isManual(fan) else { throw FanFailure("The fan is under system control.") }
        let minimum = try rpm("F\(fan)Mn"), maximum = try rpm("F\(fan)Mx")
        guard target >= minimum, target <= maximum, minimum > 0, maximum > minimum else {
            throw FanFailure("The requested speed exceeds the fan’s limits.")
        }
        let key = "F\(fan)Tg"
        var bits = Float(target).bitPattern.littleEndian
        try write(key: key, bytes: withUnsafeBytes(of: &bits, Array.init))
        try verify { abs(try self.rpm(key) - target) <= 1 }
    }

    private func write(key: String, bytes: [UInt8]) throws {
        // AppleSMC's write-bytes request uses the same 80-byte layout as SMCReader.
        var request = [UInt8](repeating: 0, count: 80)
        var code = key.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        withUnsafeBytes(of: &code) { request.replaceSubrange(0..<4, with: $0) }
        request[28] = UInt8(bytes.count)
        request[42] = 6
        request.replaceSubrange(48..<(48 + bytes.count), with: bytes)
        guard SMCReader.call(request, connection: connection) != nil else {
            throw FanFailure("The fan controller declined the change.")
        }
    }

    private func verify(_ matches: () throws -> Bool) throws {
        // Mode and target registers settle before the rotor reaches the requested speed.
        for attempt in 0...15 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.1) }
            if try matches() { return }
        }
        throw FanFailure("The Mac did not confirm the requested fan setting.")
    }
}
