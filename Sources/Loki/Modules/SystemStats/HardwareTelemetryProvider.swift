import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import LokiFanKit

public enum ThermalLevel: String, Sendable, CaseIterable {
    case cool, warm, hot, throttling

    public nonisolated var title: String {
        switch self {
        case .cool: return "Cool"
        case .warm: return "Warm"
        case .hot: return "Hot"
        case .throttling: return "Throttling"
        }
    }

    public nonisolated init(thermalState: ProcessInfo.ThermalState) {
        switch thermalState {
        case .nominal: self = .cool
        case .fair: self = .warm
        case .serious: self = .hot
        case .critical: self = .throttling
        @unknown default: self = .throttling
        }
    }
}

public nonisolated enum ThermalSensorCategory: String, Sendable, CaseIterable {
    case soc, storage, battery, enclosure, other

    public nonisolated var title: String {
        switch self {
        case .soc: return "Chip"
        case .storage: return "Storage"
        case .battery: return "Battery"
        case .enclosure: return "Case and cooling"
        case .other: return "Unknown location"
        }
    }
}

public nonisolated struct ThermalSensorReading: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let category: ThermalSensorCategory
    public let celsius: Double

    public nonisolated init(id: String? = nil, name: String, category: ThermalSensorCategory, celsius: Double) {
        self.id = id ?? name
        self.name = name
        self.category = category
        self.celsius = celsius
    }

    var isCalibrationReference: Bool {
        name.lowercased().split { !$0.isLetter }.contains("tcal")
    }

    func displayName(position: Int) -> String {
        if id != name { return name } // Named SMC readings keep their four-character key as the ID.
        if isCalibrationReference { return "Calibration reference" }
        let lower = name.lowercased()
        if lower.contains("gas gauge") { return "Battery charge sensor" }
        if lower.contains("trackpad") { return lower.contains("actuator") ? "Trackpad actuator" : "Trackpad" }
        if lower.contains("charger") && lower.contains("proximity") { return "Near the charger" }
        if lower.contains("airflow") {
            for side in ["left", "right", "top", "bottom"] where lower.contains(side) { return "Airflow · \(side.capitalized)" }
        }
        let number = lower.split(whereSeparator: { !$0.isNumber }).last.map(String.init) ?? String(position)
        for kind in ["Performance core", "Efficiency core", "Super core"] where lower.contains(kind.lowercased()) {
            return lower.contains(where: \.isNumber) ? "\(kind) \(number)" : kind
        }
        switch part {
        case .chip: return "Chip sensor \(number)"
        case .processor: return "Processor sensor \(number)"
        case .graphics: return "GPU region \(number)"
        case .neuralEngine: return "Neural Engine sensor \(number)"
        case .storage: return "Storage sensor \(number)"
        case .battery: return "Battery sensor \(number)"
        case .enclosure: return "Case sensor \(number)"
        case .unknown: return "Unidentified sensor \(position)"
        }
    }

    enum Part: String, CaseIterable {
        case processor = "Processor"
        case graphics = "Graphics"
        case neuralEngine = "Neural Engine"
        case storage = "Internal storage"
        case battery = "Battery"
        case enclosure = "Case and cooling"
        case chip = "Chip"
        case unknown = "Unknown location"

        var symbol: String {
            switch self {
            case .chip, .processor: "cpu"
            case .graphics: "square.3.layers.3d"
            case .neuralEngine: "brain"
            case .storage: "internaldrive"
            case .battery: "battery.100"
            case .enclosure: "cube"
            case .unknown: "thermometer.medium"
            }
        }
    }

    /// A numbered die sensor identifies a chip reading, not a specific CPU or GPU core.
    var part: Part {
        switch category {
        case .soc:
            let words = name.lowercased().split { !$0.isLetter }
            if words.contains("gpu") { return .graphics }
            if words.contains("cpu") || words.contains("core") || words.contains("cluster") { return .processor }
            if words.contains("ane") { return .neuralEngine }
            return .chip
        case .storage: return .storage
        case .battery: return .battery
        case .enclosure: return .enclosure
        case .other: return .unknown
        }
    }
}

public nonisolated struct FanTelemetry: Identifiable, Sendable, Equatable {
    public let id: Int
    public let currentRPM: Int
    public let minRPM: Int?
    public let maxRPM: Int?
    public let targetRPM: Int?

    public nonisolated init(id: Int, currentRPM: Int, minRPM: Int? = nil, maxRPM: Int? = nil, targetRPM: Int? = nil) {
        self.id = id
        self.currentRPM = currentRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
    }
}

public struct ThermalTelemetry: Sendable, Equatable {
    public let level: ThermalLevel
    public let thermalState: ProcessInfo.ThermalState
    public let socTemperatureCelsius: Double?
    public let fanRPMs: [Int]
    public let sensors: [ThermalSensorReading]
    public let fans: [FanTelemetry]
    /// Processor speed cap reported by macOS, when it reports one (Intel Macs). Nil on Apple silicon.
    public var cpuSpeedLimitPercent: Int?

    public nonisolated init(level: ThermalLevel, thermalState: ProcessInfo.ThermalState,
                            socTemperatureCelsius: Double?, fanRPMs: [Int],
                            sensors: [ThermalSensorReading] = [], fans: [FanTelemetry] = []) {
        self.level = level
        self.thermalState = thermalState
        self.socTemperatureCelsius = socTemperatureCelsius
        self.fanRPMs = fanRPMs
        self.sensors = sensors
        self.fans = fans
    }

    public nonisolated var primaryFanRPM: Int? { fans.first?.currentRPM ?? fanRPMs.first }
    public nonisolated var hasSensorData: Bool {
        socTemperatureCelsius != nil || !sensors.isEmpty || !fanRPMs.isEmpty || !fans.isEmpty
    }

    public nonisolated var fastestFanRPM: Int? { (fans.map(\.currentRPM) + fanRPMs).max() }
    public nonisolated var hottestSensor: ThermalSensorReading? {
        sensors.filter { !$0.isCalibrationReference }.max { $0.celsius < $1.celsius }
    }

    public nonisolated var socAverageCelsius: Double? {
        let readings = sensors.filter { $0.category == .soc && !$0.isCalibrationReference }
        guard !readings.isEmpty else { return nil }
        return readings.reduce(0.0) { $0 + $1.celsius } / Double(readings.count)
    }

    public nonisolated var storageTemperatureCelsius: Double? {
        sensors.filter { $0.category == .storage }.map(\.celsius).max()
    }

    public nonisolated var batterySensorCelsius: Double? {
        sensors.filter { $0.category == .battery }.map(\.celsius).max()
    }
}

public struct PowerBatteryDetails: Sendable, Equatable {
    public let cycleCount: Int?
    public let healthPercent: Int?
    public let maxCapacityMah: Int?
    public let designCapacityMah: Int?
    public let condition: String?
    public let timeRemainingMinutes: Int?
    public let isCharging: Bool
    public let isPluggedIn: Bool
    public let adapterWatts: Int?
    public let adapterVoltageMv: Int?
    public let adapterAmperageMa: Int?
    public let batteryPowerWatts: Double?
    public let systemPowerWatts: Double?
    public var temperatureCelsius: Double?
    public var hasBattery = false
    public var chargePercent: Int?
    public var isFullyCharged = false
    public var onBatteryPower: Bool?
    public var ratedCycles: Int?
    public var remainingCapacityMah: Int?
    public var batteryVoltageMv: Int?
    public var batteryCurrentMa: Int?
    public var systemLoadWatts: Double?
    public var adapterInputWatts: Double?
    public var adapterName: String?
}

public struct LokiSelfCostSnapshot: Sendable, Equatable {
    public let lokiPID: Int32
    public let lokiFootprintBytes: UInt64
    public let lokiCPUPercent: Double
    public let mlxServerPID: Int32?
    public let mlxFootprintBytes: UInt64?
    public let mlxCPUPercent: Double?
}

public struct BluetoothDeviceBattery: Identifiable, Sendable, Hashable {
    public enum DeviceKind: String, Sendable, Hashable, CaseIterable {
        case airpods, headphones, keyboard, mouse, trackpad, other

        public nonisolated var symbolName: String {
            switch self {
            case .airpods: return "airpods"
            case .headphones: return "headphones"
            case .keyboard: return "keyboard"
            case .mouse: return "computermouse"
            case .trackpad: return "trackpad"
            case .other: return "battery.100percent"
            }
        }
    }

    public let id: String
    public let name: String
    public let percent: Int
    public let kind: DeviceKind
    public let isCharging: Bool?
}

/// Synchronous, on-demand reads suitable for Task.detached. No timers or subprocesses.
public final class HardwareTelemetryProvider: @unchecked Sendable {
    private let lock = NSLock()
    // Accessed only while lock is held, including the sampling interval's kernel reads.
    private nonisolated(unsafe) var previousCPU: [Int32: CPUSample] = [:]

    private struct CPUSample: Sendable {
        let nanoseconds: UInt64
        let uptime: TimeInterval
        let startSeconds: UInt64
        let startMicroseconds: UInt64
    }

    public nonisolated init() {}

    public nonisolated static func readThermalTelemetry() -> ThermalTelemetry {
        let state = ProcessInfo.processInfo.thermalState
        let controller = readControllerTelemetry()
        let sensors = readThermalSensors() + controller.temperatures
        let die = sensors.filter { $0.category == .soc && !$0.isCalibrationReference }
        let fans = controller.fans
        var telemetry = ThermalTelemetry(
            level: ThermalLevel(thermalState: state),
            thermalState: state,
            socTemperatureCelsius: die.map(\.celsius).max(),
            fanRPMs: fans.map(\.currentRPM),
            sensors: sensors,
            fans: fans
        )
        telemetry.cpuSpeedLimitPercent = readCPUSpeedLimitPercent()
        return telemetry
    }

    private nonisolated static func readCPUSpeedLimitPercent() -> Int? {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyCPUPowerStatus(&status) == kIOReturnSuccess,
              let values = status?.takeRetainedValue() as? [String: Any] else { return nil }
        return integer(values[kIOPMCPUPowerLimitProcessorSpeedKey]).flatMap { (1...100).contains($0) ? $0 : nil }
    }

    /// Menu bar readout only: fans and the hottest chip from the SMC (under 1 ms), skipping the
    /// HID sensor scan (~11 ms CPU per read). On M5 Pro the SMC die probes held the hottest chip
    /// reading in every sample measured, idle and under full CPU load. Chips without SMC die
    /// probes get the full read.
    public nonisolated static func readReadoutThermalTelemetry() -> ThermalTelemetry {
        let controller = readControllerTelemetry()
        let die = controller.temperatures.filter { $0.category == .soc && !$0.isCalibrationReference }
        guard !die.isEmpty else { return readThermalTelemetry() }
        let state = ProcessInfo.processInfo.thermalState
        return ThermalTelemetry(
            level: ThermalLevel(thermalState: state),
            thermalState: state,
            socTemperatureCelsius: die.map(\.celsius).max(),
            fanRPMs: controller.fans.map(\.currentRPM),
            sensors: controller.temperatures,
            fans: controller.fans
        )
    }

    // MARK: - Thermal sensors

    public nonisolated static func categorizeThermalSensor(name: String) -> ThermalSensorCategory {
        let name = name.lowercased()
        if ["nand", "ssd", "nvme", "drive", "disk"].contains(where: name.contains) { return .storage }
        if ["battery", "gas gauge"].contains(where: name.contains) { return .battery }
        if ["palm rest", "enclosure", "airflow", "ambient", "chassis", "skin", "fin stack", "heatpipe", "heatsink", "trackpad", "charger proximity"]
            .contains(where: name.contains) { return .enclosure }
        let words = name.split { !$0.isLetter }
        if ["performance core", "efficiency core", "super core"].contains(where: name.contains) { return .soc }
        if words.contains(where: { ["tdie", "tcal", "pacc", "eacc", "soc", "cpu", "gpu", "ane"].contains($0) }) { return .soc }
        return .other
    }

    public nonisolated static func normalizeThermalSensors(_ rawReadings: [(name: String, celsius: Double)]) -> [ThermalSensorReading] {
        var grouped: [String: (sum: Double, count: Int)] = [:]
        for reading in rawReadings {
            let name = reading.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, reading.celsius.isFinite, (10.0...120.0).contains(reading.celsius) else { continue }
            let previous = grouped[name] ?? (sum: 0, count: 0)
            grouped[name] = (sum: previous.sum + reading.celsius, count: previous.count + 1)
        }
        let categories = ThermalSensorCategory.allCases
        return grouped.map { name, values in
            ThermalSensorReading(name: name, category: categorizeThermalSensor(name: name),
                                 celsius: values.sum / Double(values.count))
        }.sorted {
            if $0.category != $1.category {
                return categories.firstIndex(of: $0.category)! < categories.firstIndex(of: $1.category)!
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private nonisolated static func readThermalSensors(matching category: ThermalSensorCategory? = nil) -> [ThermalSensorReading] {
        #if arch(arm64)
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL) else {
            return []
        }
        defer { dlclose(library) }

        // These event APIs are not all in the public SDK. Resolve every symbol before calling any.
        typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias SetMatching = @convention(c) (CFTypeRef, CFDictionary) -> Int32
        typealias CopyServices = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
        typealias CopyProperty = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
        typealias CopyEvent = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
        typealias GetFloat = @convention(c) (CFTypeRef, Int32) -> Double
        let createSymbol = dlsym(library, "IOHIDEventSystemClientCreate")
            ?? dlsym(library, "IOHIDEventSystemClientCreateSimpleClient")
        guard let createSymbol,
              let matchingSymbol = dlsym(library, "IOHIDEventSystemClientSetMatching"),
              let servicesSymbol = dlsym(library, "IOHIDEventSystemClientCopyServices"),
              let propertySymbol = dlsym(library, "IOHIDServiceClientCopyProperty"),
              let eventSymbol = dlsym(library, "IOHIDServiceClientCopyEvent"),
              let floatSymbol = dlsym(library, "IOHIDEventGetFloatValue") else { return [] }
        let create = unsafeBitCast(createSymbol, to: Create.self)
        let setMatching = unsafeBitCast(matchingSymbol, to: SetMatching.self)
        let copyServices = unsafeBitCast(servicesSymbol, to: CopyServices.self)
        let copyProperty = unsafeBitCast(propertySymbol, to: CopyProperty.self)
        let copyEvent = unsafeBitCast(eventSymbol, to: CopyEvent.self)
        let getFloat = unsafeBitCast(floatSymbol, to: GetFloat.self)

        guard let client = create(nil)?.takeRetainedValue() else { return [] }
        _ = setMatching(client, ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary)
        guard let services = copyServices(client)?.takeRetainedValue() else { return [] }
        var readings: [(name: String, celsius: Double)] = []
        for service in services as [AnyObject] {
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String else { continue }
            if let category, categorizeThermalSensor(name: name) != category { continue }
            guard let event = copyEvent(service, 15, 0, 0)?.takeRetainedValue() else { continue }
            let temperature = getFloat(event, 15 << 16)
            if temperature.isFinite, (10.0...120.0).contains(temperature) {
                readings.append((name: name, celsius: temperature))
            }
        }
        return normalizeThermalSensors(readings)
        #else
        return []
        #endif
    }

    public nonisolated static func parseSMCRPM(type: String, bytes: [UInt8]) -> Int? {
        let rpm: Double
        switch (type, bytes.count) {
        case ("fpe2", 2):
            rpm = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4.0
        case ("flt ", 4):
            let bits = bytes.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
            rpm = Double(Float(bitPattern: bits))
        case ("ui16", 2):
            rpm = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        default: return nil
        }
        guard rpm.isFinite, (0.0...20_000.0).contains(rpm) else { return nil }
        return Int(rpm.rounded())
    }

    private struct TemperatureProbe: Sendable {
        let key: String
        let title: String
        let category: ThermalSensorCategory
    }

    private nonisolated static let temperatureProbes: [TemperatureProbe] = {
        #if arch(arm64)
        var probes = [TemperatureProbe(key: "TaLP", title: "Airflow · Left", category: .enclosure),
                      TemperatureProbe(key: "TaRF", title: "Airflow · Right", category: .enclosure),
                      TemperatureProbe(key: "TaTP", title: "Near the top of the case", category: .enclosure)]
        var brand = [CChar](repeating: 0, count: 128)
        var size = brand.count
        guard sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0) == 0,
              String(decoding: brand.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) == "Apple M5 Pro" else { return probes }

        // M5 Pro load measurements in dkorunic/iSMC (src/temp.txt): one probe per Super core;
        // Performance probes identify two clusters. The same keys mean different things on other chips.
        let groups = [
            ("Performance cluster", ["Tm00", "Tm1M"]),
            ("Super core", ["Tp00", "Tp0C", "Tp0O", "Tp0X", "Tp0g", "Tp0p"]),
            ("GPU region", ["Tg08", "Tg0C", "Tg0O", "Tg0R"])
        ]
        for (label, keys) in groups {
            probes += keys.enumerated().map { index, key in
                TemperatureProbe(key: key, title: "\(label) \(index + 1)", category: .soc)
            }
        }
        return probes
        #else
        return []
        #endif
    }()

    private nonisolated static func readControllerTelemetry() -> (fans: [FanTelemetry], temperatures: [ThermalSensorReading]) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return ([], []) }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return ([], []) }
        defer { IOServiceClose(connection) }

        let temperatures = temperatureProbes.compactMap { probe -> ThermalSensorReading? in
            guard let value = SMCReader.read(probe.key, connection: connection),
                  value.type == "flt ", value.bytes.count == 4 else { return nil }
            let bits = value.bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            let celsius = Double(Float(bitPattern: UInt32(littleEndian: bits)))
            guard (10.0...120.0).contains(celsius) else { return nil }
            return ThermalSensorReading(id: probe.key, name: probe.title, category: probe.category, celsius: celsius)
        }
        return (readFans(connection: connection), temperatures)
    }

    private nonisolated static func readFans(connection: io_connect_t) -> [FanTelemetry] {
        guard let countValue = SMCReader.read("FNum", connection: connection),
              countValue.type == "ui8 ", countValue.bytes.count == 1 else { return [] }
        let count = Int(countValue.bytes[0])
        return (0..<min(count, 8)).compactMap { index in
            guard let value = SMCReader.read("F\(index)Ac", connection: connection),
                  let current = parseSMCRPM(type: value.type, bytes: value.bytes) else { return nil }
            let minimum = SMCReader.read("F\(index)Mn", connection: connection).flatMap { parseSMCRPM(type: $0.type, bytes: $0.bytes) }
            let maximum = SMCReader.read("F\(index)Mx", connection: connection).flatMap { parseSMCRPM(type: $0.type, bytes: $0.bytes) }
            let target = SMCReader.read("F\(index)Tg", connection: connection).flatMap { parseSMCRPM(type: $0.type, bytes: $0.bytes) }
            return FanTelemetry(id: index, currentRPM: current, minRPM: minimum, maxRPM: maximum, targetRPM: target)
        }
    }

    // MARK: - Battery and power

    public nonisolated static func readPowerBatteryDetails(includeBatterySensor: Bool = false) -> PowerBatteryDetails {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        var smartBattery: [String: Any] = [:]
        if service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            smartBattery = registryProperties(service) ?? [:]
        }
        var powerSource: [String: Any]?
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                      boolean(description[kIOPSIsPresentKey]) != false else { continue }
                powerSource = description
                break
            }
        }
        if let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            let registryAdapter = smartBattery["AdapterDetails"] as? [String: Any] ?? [:]
            smartBattery["AdapterDetails"] = registryAdapter.merging(adapter) { _, reported in reported }
        }
        var details = parseBatteryProperties(smartBattery: smartBattery, powerSource: powerSource)
        if includeBatterySensor, details.hasBattery, details.temperatureCelsius == nil {
            details.temperatureCelsius = readThermalSensors(matching: .battery).map(\.celsius).max()
        }
        return details
    }

    public nonisolated static func calculateBatteryHealthPercent(maxCapacityMah: Int?, designCapacityMah: Int?) -> Int? {
        guard let maximum = maxCapacityMah, let design = designCapacityMah, maximum > 0, design > 0 else { return nil }
        let percent = Double(maximum) / Double(design) * 100.0
        return Int(min(100.0, max(0.0, percent)).rounded())
    }

    public nonisolated static func parseBatteryProperties(smartBattery: [String: Any], powerSource: [String: Any]?) -> PowerBatteryDetails {
        let battery = smartBattery["BatteryData"] as? [String: Any] ?? [:]
        let power = smartBattery["PowerTelemetryData"] as? [String: Any] ?? [:]
        let adapter = smartBattery["AdapterDetails"] as? [String: Any] ?? [:]
        let source = powerSource ?? [:]
        let maximum = firstInteger([
            battery["NominalChargeCapacity"], smartBattery["NominalChargeCapacity"],
            smartBattery["AppleRawMaxCapacity"], smartBattery["FullChargeCapacity"],
        ], minimum: 1) ?? firstInteger([smartBattery["MaxCapacity"]], minimum: 201)
        let design = firstInteger([battery["DesignCapacity"], smartBattery["DesignCapacity"]], minimum: 1)
        let charging = boolean(source[kIOPSIsChargingKey]) ?? boolean(smartBattery["IsCharging"]) ?? false
        let connected = boolean(smartBattery["ExternalConnected"])
        let onBattery: Bool?
        switch source[kIOPSPowerSourceStateKey] as? String {
        case kIOPSBatteryPowerValue: onBattery = true
        case kIOPSACPowerValue: onBattery = false
        default: onBattery = connected.map { !$0 }
        }
        let fullyCharged = boolean(source[kIOPSIsChargedKey]) ?? boolean(smartBattery["FullyCharged"]) ?? false
        let times: [Any?] = charging
            ? [source[kIOPSTimeToFullChargeKey], smartBattery["AvgTimeToFull"], smartBattery["TimeRemaining"]]
            : (onBattery == false ? [] : [source[kIOPSTimeToEmptyKey], smartBattery["TimeRemaining"], smartBattery["AvgTimeToEmpty"]])
        let time = times.compactMap { integer($0) }.first { $0 >= 0 && $0 != 65_535 }
        let condition = [source[kIOPSBatteryHealthConditionKey], source[kIOPSBatteryHealthKey],
                         smartBattery[kIOPSBatteryHealthConditionKey], smartBattery[kIOPSBatteryHealthKey]]
            .compactMap { textValue($0) }.first
        let rawTemperature = integer(battery["Temperature"]) ?? integer(smartBattery["Temperature"])
        let temperature = rawTemperature.flatMap { (500...9500).contains($0) ? Double($0) / 100.0 : nil }
        let voltage = firstInteger([smartBattery["Voltage"]], minimum: 1)
        let currentMa = signedReading(smartBattery["InstantAmperage"] ?? smartBattery["Amperage"]).flatMap(Int.init(exactly:))
        let batteryWatts: Double?
        if let measured = signedReading(power["BatteryPower"]) {
            batteryWatts = Double(measured) / 1000
        } else if let voltage, let currentMa {
            batteryWatts = Double(voltage) * Double(currentMa) / 1_000_000
        } else {
            batteryWatts = nil
        }
        let systemLoad = firstInteger([power["SystemLoad"]], minimum: 1).map { Double($0) / 1000 }
        let adapterInput = firstInteger([power["SystemPowerIn"]], minimum: 0).map { Double($0) / 1000 }
        let current = integer(source[kIOPSCurrentCapacityKey])
        let full = integer(source[kIOPSMaxCapacityKey])
        let percent: Int?
        if let current, let full, full > 0, (0...full).contains(current) {
            percent = Int((Double(current) / Double(full) * 100).rounded())
        } else if integer(smartBattery["MaxCapacity"]) == 100,
                  let current = integer(smartBattery["CurrentCapacity"]), (0...100).contains(current) {
            percent = current
        } else {
            percent = nil
        }

        return PowerBatteryDetails(
            cycleCount: firstInteger([smartBattery["CycleCount"], battery["CycleCount"]], minimum: 0),
            healthPercent: calculateBatteryHealthPercent(maxCapacityMah: maximum, designCapacityMah: design),
            maxCapacityMah: maximum,
            designCapacityMah: design,
            condition: condition,
            timeRemainingMinutes: time,
            isCharging: charging,
            isPluggedIn: connected ?? (onBattery == false || charging),
            adapterWatts: firstInteger([adapter["Watts"]], minimum: 1),
            adapterVoltageMv: firstInteger([adapter["AdapterVoltage"], adapter["Voltage"]], minimum: 1),
            adapterAmperageMa: firstInteger([adapter["Current"], adapter["Amperage"]], minimum: 1),
            batteryPowerWatts: batteryWatts,
            systemPowerWatts: systemLoad ?? adapterInput.flatMap { $0 > 0 ? $0 : nil },
            temperatureCelsius: temperature,
            hasBattery: powerSource != nil || (boolean(smartBattery["BatteryInstalled"]) ?? (design != nil)),
            chargePercent: percent,
            isFullyCharged: fullyCharged,
            onBatteryPower: onBattery,
            // Some releases put a generic 300 in the power-source description.
            // Only display a rating supplied by the battery hardware.
            ratedCycles: firstInteger([smartBattery["DesignCycleCount9C"], battery["DesignCycleCount"], smartBattery["DesignCycleCount"]], minimum: 1),
            remainingCapacityMah: firstInteger([battery["AppleRawCurrentCapacity"], smartBattery["AppleRawCurrentCapacity"], battery["RemainingCapacity"]], minimum: 0),
            batteryVoltageMv: voltage,
            batteryCurrentMa: currentMa,
            systemLoadWatts: systemLoad,
            adapterInputWatts: adapterInput,
            adapterName: textValue(adapter["Name"])
        )
    }

    // MARK: - App and local engine cost

    /// CPU percentages use 100% per core. The first successful read establishes a zero-delta baseline.
    public nonisolated func sampleSelfCost(mlxServerPID: Int32? = nil) -> LokiSelfCostSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let pid = getpid()
        let uptime = ProcessInfo.processInfo.systemUptime
        var ownTask = proc_taskinfo()
        let ownSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let ownReadable = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ownTask, ownSize) == ownSize
        let ownCPU = ownReadable ? cpuPercent(pid: pid, task: ownTask, uptime: uptime, startSeconds: 0, startMicroseconds: 0) : nil
        var retainedPIDs: Set<Int32> = [pid]
        var engineFootprint: UInt64?
        var engineCPU: Double?
        let liveEngine = mlxServerPID.flatMap { $0 > 0 && $0 != pid && kill($0, 0) == 0 ? $0 : nil }

        if let root = liveEngine, let processes = Self.processTree(root: root) {
            var footprint: UInt64 = 0
            var cpu: Double = 0
            var hasAllFootprints = true
            for (childPID, info) in processes {
                retainedPIDs.insert(childPID)
                if let bytes = Self.physicalFootprint(pid: childPID) {
                    let sum = footprint.addingReportingOverflow(bytes)
                    footprint = sum.partialValue
                    if sum.overflow { hasAllFootprints = false }
                } else {
                    hasAllFootprints = false
                }
                cpu += cpuPercent(
                    pid: childPID, task: info.ptinfo, uptime: uptime,
                    startSeconds: info.pbsd.pbi_start_tvsec, startMicroseconds: info.pbsd.pbi_start_tvusec
                ) ?? 0
            }
            // A partial sum would misleadingly hide the model's cost when a child is inaccessible.
            engineFootprint = hasAllFootprints ? footprint : nil
            engineCPU = cpu
        }
        previousCPU = previousCPU.filter { retainedPIDs.contains($0.key) }
        return LokiSelfCostSnapshot(
            lokiPID: pid,
            lokiFootprintBytes: Self.ownPhysicalFootprint() ?? Self.physicalFootprint(pid: pid) ?? 0,
            lokiCPUPercent: ownCPU ?? 0,
            mlxServerPID: liveEngine,
            mlxFootprintBytes: engineFootprint,
            mlxCPUPercent: engineCPU
        )
    }

    private nonisolated func cpuPercent(pid: Int32, task: proc_taskinfo, uptime: TimeInterval,
                                       startSeconds: UInt64, startMicroseconds: UInt64) -> Double? {
        let sum = task.pti_total_user.addingReportingOverflow(task.pti_total_system)
        guard !sum.overflow else {
            previousCPU.removeValue(forKey: pid)
            return nil
        }
        let previous = previousCPU.updateValue(
            CPUSample(nanoseconds: sum.partialValue, uptime: uptime, startSeconds: startSeconds, startMicroseconds: startMicroseconds),
            forKey: pid
        )
        guard let previous, previous.startSeconds == startSeconds, previous.startMicroseconds == startMicroseconds,
              sum.partialValue >= previous.nanoseconds, uptime > previous.uptime else { return 0 }
        return Double(sum.partialValue - previous.nanoseconds) / 1_000_000_000.0 / (uptime - previous.uptime) * 100.0
    }

    private nonisolated static func ownPhysicalFootprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprintEnd = MemoryLayout<task_vm_info_data_t>.offset(of: \.phys_footprint).map { $0 + MemoryLayout<UInt64>.size }
        guard result == KERN_SUCCESS, let footprintEnd, Int(count) * MemoryLayout<integer_t>.size >= footprintEnd else { return nil }
        return UInt64(info.phys_footprint)
    }

    private nonisolated static func physicalFootprint(pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    private nonisolated static func processTree(root: Int32) -> [Int32: proc_taskallinfo]? {
        guard let rootInfo = processInfo(pid: root) else { return nil }
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0, estimate < 1_000_000 else { return nil }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 256)
        let byteCount = Int32(pids.count * MemoryLayout<Int32>.stride)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, byteCount) }
        // A full buffer could omit a child. Try again at the next sample instead of publishing a partial tree.
        guard count > 0, Int(count) < pids.count else { return nil }
        var infos: [Int32: proc_taskallinfo] = [root: rootInfo]
        var children: [Int32: [Int32]] = [:]
        for pid in pids.prefix(Int(count)) where pid > 0 && pid != root {
            guard let info = processInfo(pid: pid), let parent = Int32(exactly: info.pbsd.pbi_ppid) else { continue }
            infos[pid] = info
            children[parent, default: []].append(pid)
        }
        var tree: [Int32: proc_taskallinfo] = [:]
        var pending = [root]
        while let pid = pending.popLast() {
            guard tree[pid] == nil, let info = infos[pid] else { continue }
            tree[pid] = info
            pending.append(contentsOf: children[pid] ?? [])
        }
        guard let verifiedRoot = processInfo(pid: root),
              verifiedRoot.pbsd.pbi_start_tvsec == rootInfo.pbsd.pbi_start_tvsec,
              verifiedRoot.pbsd.pbi_start_tvusec == rootInfo.pbsd.pbi_start_tvusec else { return nil }
        return tree
    }

    private nonisolated static func processInfo(pid: Int32) -> proc_taskallinfo? {
        var info = proc_taskallinfo()
        let size = Int32(MemoryLayout<proc_taskallinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size ? info : nil
    }

    // MARK: - Bluetooth accessories

    public nonisolated static func scanBluetoothBatteries() -> [BluetoothDeviceBattery] {
        let classes = ["AppleDeviceManagementHIDEventService", "AppleHSBluetoothDevice", "AppleBluetoothHIDKeyboard", "BNBMouseDevice"]
        var devices: [BluetoothDeviceBattery] = []
        var seen: Set<String> = []
        for className in classes {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
                defer { IOObjectRelease(entry) }
                guard let properties = registryProperties(entry),
                      let transport = textValue(properties["Transport"]),
                      ["bluetooth", "bluetoothlowenergy", "bluetoothle"].contains(transport.lowercased().filter { $0.isLetter }),
                      let name = textValue(properties["Product"]),
                      let percent = integer(properties["BatteryPercent"]) else { continue }
                var identifiers: [String] = []
                if let serial = textValue(properties["SerialNumber"]) { identifiers.append("serial:\(serial.lowercased())") }
                if let address = textValue(properties["DeviceAddress"]) {
                    identifiers.append("address:\(address.lowercased().filter { $0.isHexDigit })")
                }
                var registryID: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(entry, &registryID) == KERN_SUCCESS {
                    identifiers.append("registry:\(registryID)")
                }
                guard let id = identifiers.first else { continue }
                let duplicate = identifiers.contains { seen.contains($0) }
                seen.formUnion(identifiers)
                guard !duplicate else { continue }
                devices.append(BluetoothDeviceBattery(
                    id: id, name: name, percent: min(100, max(0, percent)),
                    kind: classifyDeviceKind(productName: name, primaryUsagePage: integer(properties["PrimaryUsagePage"]),
                                             primaryUsage: integer(properties["PrimaryUsage"])),
                    isCharging: boolean(properties["BatteryCharging"]) ?? boolean(properties["IsCharging"])
                ))
            }
        }
        return devices.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public nonisolated static func classifyDeviceKind(productName: String, primaryUsagePage: Int?, primaryUsage: Int?) -> BluetoothDeviceBattery.DeviceKind {
        let name = productName.lowercased()
        if name.contains("airpods") { return .airpods }
        if name.contains("trackpad") || name.contains("touchpad") || (primaryUsagePage == 0x0D && primaryUsage == 0x05) { return .trackpad }
        if name.contains("keyboard") || (primaryUsagePage == 0x01 && primaryUsage == 0x06) { return .keyboard }
        if name.contains("mouse") || (primaryUsagePage == 0x01 && primaryUsage == 0x02) { return .mouse }
        if ["headphone", "headset", "earbud", "earphone", "beats"].contains(where: name.contains) { return .headphones }
        return .other
    }

    // MARK: - Property decoding

    private nonisolated static func registryProperties(_ entry: io_registry_entry_t) -> [String: Any]? {
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return properties?.takeRetainedValue() as? [String: Any]
    }

    private nonisolated static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return Int(exactly: number.doubleValue)
        }
        if let text = value as? String { return Int(text) }
        return nil
    }

    private nonisolated static func firstInteger(_ values: [Any?], minimum: Int) -> Int? {
        values.compactMap { integer($0) }.first { $0 >= minimum }
    }

    private nonisolated static func signedReading(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
            // IORegistry may wrap a negative signed 64-bit reading in an unsigned CFNumber.
            return Int64(bitPattern: number.uint64Value)
        }
        if let text = value as? String {
            return Int64(text) ?? UInt64(text).map { Int64(bitPattern: $0) }
        }
        return nil
    }

    private nonisolated static func boolean(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber {
            guard number == 0 || number == 1 else { return nil }
            return number.boolValue
        }
        if let text = value as? String {
            switch text.lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }

    private nonisolated static func textValue(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
