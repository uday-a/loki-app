import Foundation

/// System Information can report condition and maximum capacity even when the
/// live power source omits them. Read the power report once per visit.
struct PowerHealthReport: Sendable {
    var condition: String?
    var maximumPercent: Int?

    nonisolated static func read() -> Self {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPPowerDataType", "-json", "-timeout", "5"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return Self() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return Self() }
        return parse(data)
    }

    nonisolated static func parse(_ data: Data) -> Self {
        guard let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = report["SPPowerDataType"] as? [[String: Any]],
              let health = items.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else { return Self() }
        let capacity = health["sppower_battery_health_maximum_capacity"] as? String
        let percent = capacity.flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) }
        return Self(condition: health["sppower_battery_health"] as? String,
                    maximumPercent: percent.flatMap { (0...100).contains($0) ? $0 : nil })
    }
}
