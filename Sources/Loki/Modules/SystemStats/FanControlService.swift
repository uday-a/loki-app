import AppKit
import Foundation
import LokiFanKit
import Observation

extension FanMode {
    var coolingName: String {
        switch self {
        case .manual: "Fixed speed"
        case .curve: "Gradual cooling"
        default: title
        }
    }
}

extension FanSettings {
    /// `target` plus Gradual's hold: once Loki drives the fans, the starting speed holds 3 °C below the
    /// start so a chip hovering there does not flap between Loki and macOS. This lives in the app, not
    /// LokiFanKit: the root helper is built from the kit, and any kit change needs an admin-approved update.
    func coolingTarget(for mode: FanMode, celsius: Double?, driving: Bool) -> Int? {
        let target = target(for: mode, celsius: celsius, wasBoosting: driving)
        guard target == nil, mode == .curve, driving, isValid, let celsius, Self.isUsableTemperature(celsius),
              celsius >= Double(startTemperature - 3) else { return target }
        return startPercent
    }
}

/// The helper drives both M5 Pro fans at a shared percentage of their individual ranges.
private struct FanCurveRamp {
    private var percent: Double?
    private var previousTime: TimeInterval = 0

    /// `glide` is the time a change across the whole speed range takes; smaller changes take their share of it.
    mutating func step(toward goal: Int?, atFullTemperature: Bool, ownsOverride: Bool, fans: [FanTelemetry], now: TimeInterval,
                       glide: Int) -> (target: Int?, missingSpeed: Bool) {
        guard goal != nil || percent != nil || ownsOverride else { return (nil, false) }
        if atFullTemperature {
            percent = 100
            previousTime = now
            return (100, false)
        }
        guard let baseline = Self.fastestMeasuredPercent(fans) else { return (nil, true) }
        let current = percent ?? Double(baseline)
        // A delayed heartbeat must not make a large jump. Keep fractional progress across early samples.
        let elapsed = percent == nil ? 0 : min(3, max(0, now - previousTime))
        let step = elapsed * 100 / Double(glide)
        let destination = Double(goal ?? 0)
        let next = min(current + step, max(current - step, destination))
        previousTime = now
        if goal == nil && next == 0 {
            percent = nil
            return (nil, false)
        }
        percent = next
        return (Int(next.rounded()), false)
    }

    private static func fastestMeasuredPercent(_ fans: [FanTelemetry]) -> Int? {
        guard fans.count == 2, Set(fans.map(\.id)) == [0, 1] else { return nil }
        var fastest = 0
        for fan in fans {
            guard let minimum = fan.minRPM, let maximum = fan.maxRPM, minimum > 0, maximum > minimum,
                  maximum <= 20_000, (0...20_000).contains(fan.currentRPM) else { return nil }
            let rpm = min(maximum, max(minimum, fan.currentRPM))
            // Round up on entry so neither fan is asked to slow down when Loki takes control.
            let measured = Int(ceil(Double(rpm - minimum) * 100 / Double(maximum - minimum)))
            fastest = max(fastest, measured)
        }
        return fastest
    }
}

@Observable @MainActor
final class FanControlService {
    static let shared = FanControlService()
    static let supportsHardware = FanIPC.supportsHardware

    private(set) var mode: FanMode = .system
    private(set) var settings = FanSettings()
    static let glideRange = 5...60
    /// Seconds Auto Gradual takes to cross the whole speed range. Kept in the app, not in `FanSettings`:
    /// that type is built into the root helper, and changing it needs an admin-approved helper update.
    var glideSeconds = 15 {
        didSet {
            let valid = min(Self.glideRange.upperBound, max(Self.glideRange.lowerBound, glideSeconds))
            if valid != glideSeconds { glideSeconds = valid } else { defaults.set(valid, forKey: Self.glideKey) }
        }
    }
    private(set) var isApplying = false
    private var approvalRequest: (mode: FanMode, settings: FanSettings)?
    var needsApproval: Bool { approvalRequest != nil }
    private(set) var approvalActionTitle = ""
    private(set) var stateUnconfirmed = false
    private(set) var message: String?
    private(set) var statusText = "Monitoring fan speeds"

    @ObservationIgnored private let client: any FanCommandSending
    @ObservationIgnored private let installation: any FanHelperInstalling
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let readThermals: @MainActor () async -> ThermalTelemetry
    @ObservationIgnored private let uptime: @MainActor () -> TimeInterval
    @ObservationIgnored private let waitForSample: @MainActor () async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pendingCommand: Task<String?, Never>?
    // Nil while macOS owns cooling. A different active mode has no previous curve to continue.
    private enum Override { case fixed, curve(FanCurveRamp) }
    @ObservationIgnored private var acknowledgedOverride: Override?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    private static let settingsKey = "fanControl.settings"
    private static let modeKey = "fanControl.mode"
    private static let glideKey = "fanControl.glideSeconds"

    init(installation: any FanHelperInstalling = FanHelperInstallation(), client: any FanCommandSending = FanHelperClient(),
         defaults: UserDefaults = .standard, notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
         readThermals: @escaping @MainActor () async -> ThermalTelemetry = {
             await Task.detached(priority: .utility) { HardwareTelemetryProvider.readThermalTelemetry() }.value
         },
         uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         waitForSample: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(3)) }) {
        self.installation = installation
        self.client = client
        self.defaults = defaults
        self.notificationCenter = notificationCenter
        self.readThermals = readThermals
        self.uptime = uptime
        self.waitForSample = waitForSample
        if let data = defaults.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode(FanSettings.self, from: data), saved.isValid { settings = saved }
        let glide = defaults.integer(forKey: Self.glideKey)
        if Self.glideRange.contains(glide) { glideSeconds = glide }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endSession() }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreChosenMode() }
            })
        }
    }

    /// The mode you last chose comes back after a relaunch, a restart, a wake or a return to your session.
    /// Quit, sleep and errors hand the fans to macOS but keep the choice; only choosing System clears it.
    func restoreChosenMode() {
        guard mode == .system, !isApplying, !needsApproval,
              let saved = defaults.string(forKey: Self.modeKey).flatMap(FanMode.init(rawValue:)), saved != .system else { return }
        apply(saved, settings: settings)
    }

    isolated deinit {
        for observer in observers { notificationCenter.removeObserver(observer) }
    }

    func showApprovalSettings() {
        guard let request = approvalRequest else { return }
        let revision = generation
        if !installation.isInstalled {
            let error = installation.requestApproval()
            // The authorization dialog can give the main run loop time to change sessions.
            guard revision == generation else { return }
            if let error {
                message = error
                return
            }
            if !installation.isInstalled {
                approvalActionTitle = "Use \(request.mode.coolingName)"
                message = "Allow Loki in Login Items & Extensions, then choose \(approvalActionTitle)."
                return
            }
        }
        apply(request.mode, settings: request.settings)
    }

    func apply(_ requested: FanMode, settings proposed: FanSettings) {
        approvalRequest = nil
        if requested != .system && !proposed.isValid {
            if isApplying { endSession() }
            message = proposed.fullTemperature <= proposed.startTemperature
                ? "Choose a full-speed temperature above the starting temperature."
                : "Choose fan speeds and temperatures within the supported ranges."
            return
        }

        defaults.set(requested.rawValue, forKey: Self.modeKey)
        task?.cancel()
        generation += 1
        let revision = generation
        isApplying = true
        message = nil
        task = Task { [weak self] in
            guard let self, revision == generation, !Task.isCancelled else { return }
            if requested != .system {
                let setup = await installation.prepare {
                    let error = await self.send(-1, revision: revision)
                    if error == nil && revision == self.generation { self.acknowledgedOverride = nil }
                    return error
                }
                guard revision == generation else { return }
                switch setup {
                case .ready: break
                case .approval(let detail):
                    releasePreviousModeDuringSetup()
                    approvalRequest = (requested, proposed)
                    approvalActionTitle = installation.actionTitle
                    isApplying = false
                    message = "\(detail) to use \(requested.coolingName)."
                    return
                case .failure(let detail):
                    releasePreviousModeDuringSetup()
                    isApplying = false
                    message = detail
                    return
                }
            }
            await run(requested, proposed, revision)
        }
    }

    /// Let an issued hardware command settle before sending the next one. A newer intent can
    /// replace a queued command, but cannot retract one the helper has already received.
    private func send(_ percent: Int, revision: Int) async -> String? {
        let previous = pendingCommand
        let command = Task { @MainActor () -> String? in
            _ = await previous?.value
            guard revision == generation else { return "The cooling request has ended." }
            return await client.set(percent)
        }
        pendingCommand = command
        let result = await command.value
        if pendingCommand == command { pendingCommand = nil }
        return result
    }

    private func releasePreviousModeDuringSetup() {
        acknowledgedOverride = nil
        guard client.connected || mode != .system else { return }
        // The old mode's heartbeat was canceled when a new mode was chosen.
        client.close()
        mode = .system
        stateUnconfirmed = true
        statusText = "System control requested"
    }

    private func run(_ requested: FanMode, _ proposed: FanSettings, _ revision: Int) async {
        var boosted = false
        var acknowledged = false
        var ramp = FanCurveRamp()
        if case let .curve(previous) = acknowledgedOverride, client.connected, requested == .curve { ramp = previous; boosted = true }
        repeat {
            guard revision == generation, !Task.isCancelled else { return }
            let usesTemperature = requested == .autoMax || requested == .curve
            let thermal = usesTemperature ? await readThermals() : nil
            guard revision == generation, !Task.isCancelled else { return }
            let temperature = thermal?.socTemperatureCelsius
            let goal = proposed.coolingTarget(for: requested, celsius: temperature, driving: boosted)
            var target = goal
            var unavailable: String?
            if usesTemperature && !FanSettings.isUsableTemperature(temperature) {
                unavailable = "Chip temperature is unavailable."
            } else if requested == .curve, let thermal, let temperature {
                let step = ramp.step(toward: goal, atFullTemperature: temperature >= Double(proposed.fullTemperature),
                                     ownsOverride: acknowledgedOverride != nil && client.connected, fans: thermal.fans, now: uptime(),
                                     glide: glideSeconds)
                target = step.target
                if step.missingSpeed { unavailable = "Fan speed readings are unavailable." }
            }
            // A System request is a real release, including when retrying a failed acknowledgement.
            if requested == .system && !installation.isInstalled && !client.connected {
                isApplying = false
                if mode != .system || stateUnconfirmed {
                    reportLostControl("The fan helper is unavailable and couldn’t confirm system control.")
                } else {
                    statusText = "Monitoring fan speeds"
                }
                return
            }
            guard !acknowledged || client.connected else {
                reportLostControl("The fan helper disconnected. Apply a mode to start a new session.")
                return
            }
            let error = await send(target ?? -1, revision: revision)
            guard revision == generation, !Task.isCancelled else { return }
            isApplying = false
            if let error {
                reportLostControl(error)
                return
            }
            acknowledged = true
            stateUnconfirmed = false
            if requested == .system || unavailable != nil {
                acknowledgedOverride = nil
                client.close()
                mode = .system
                statusText = "Cooling managed by macOS"
                if let unavailable { message = "\(unavailable) Control returned to macOS." }
                return
            }
            guard client.connected else {
                reportLostControl("The fan helper disconnected. Apply a mode to start a new session.")
                return
            }
            mode = requested
            if target == nil { acknowledgedOverride = nil }
            else { acknowledgedOverride = requested == .curve ? .curve(ramp) : .fixed }
            if settings != proposed {
                settings = proposed
                if let data = try? JSONEncoder().encode(proposed) { defaults.set(data, forKey: Self.settingsKey) }
            }
            boosted = requested == .curve ? target != nil : target == 100
            if requested == .autoMax && boosted {
                statusText = "Full speed until the chip cools below \(proposed.threshold - 3) °C"
            } else if requested == .curve, let target {
                if let goal, target < goal { statusText = "Ramping up · target \(target)%" }
                else if target > (goal ?? 0) { statusText = "Easing down · target \(target)%" }
                else { statusText = "Target · \(target)% of fan range" }
            } else if let target {
                statusText = target == 100 ? "Fans set to full speed" : "Fans set to \(target)% of their speed range"
            } else {
                let threshold = requested == .autoMax ? proposed.threshold : proposed.startTemperature
                statusText = "Waiting for the chip to reach \(threshold) °C"
            }
            do { try await waitForSample() } catch { return }
        } while !Task.isCancelled
    }

    private func reportLostControl(_ reason: String) {
        acknowledgedOverride = nil
        client.close()
        isApplying = false
        stateUnconfirmed = true
        statusText = "Fan state unconfirmed"
        message = reason
    }

    func endSession() {
        acknowledgedOverride = nil
        guard task != nil || client.connected else { return }
        task?.cancel()
        task = nil
        generation += 1
        if mode != .system || client.connected || pendingCommand != nil { stateUnconfirmed = true }
        // Losing the owning connection also releases the fans if the app exits before its next tick.
        client.close()
        mode = .system
        isApplying = false
        approvalRequest = nil
        message = nil
        statusText = stateUnconfirmed ? "System control requested" : "Fan session ended"
    }
}

@MainActor protocol FanCommandSending {
    var connected: Bool { get }
    func set(_ percent: Int) async -> String?
    func close()
}

@MainActor final class FanHelperClient: FanCommandSending {
    private var connection: NSXPCConnection?
    private var connectionID = UUID()
    private var pending: [UUID: CheckedContinuation<String?, Never>] = [:]
    var connected: Bool { connection != nil }

    func set(_ percent: Int) async -> String? {
        if connection == nil {
            guard let requirement = FanIPC.requirement(for: FanIPC.helperID) else { return "Loki couldn’t verify the fan helper’s signature." }
            let link = NSXPCConnection(machServiceName: FanIPC.name, options: .privileged)
            let session = UUID()
            connectionID = session
            link.remoteObjectInterface = NSXPCInterface(with: FanControlIPC.self)
            link.setCodeSigningRequirement(requirement)
            let stopped: @Sendable () -> Void = { [weak self] in
                Task { @MainActor in
                    if self?.connectionID == session { self?.close() }
                }
            }
            link.invalidationHandler = stopped
            link.interruptionHandler = stopped
            connection = link
            link.resume()
        }
        guard let connection else { return "The fan helper is unavailable." }
        let id = UUID()
        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            let finish: @Sendable (String?) -> Void = { [weak self] message in
                Task { @MainActor in self?.pending.removeValue(forKey: id)?.resume(returning: message) }
            }
            // @Sendable: XPC calls this on its own queue. Without it the closure is
            // main-actor isolated and Swift traps (crash seen in build 83).
            guard let remote = connection.remoteObjectProxyWithErrorHandler({ @Sendable _ in
                finish("Couldn’t reach the fan helper. Check Loki’s background permission.")
            }) as? FanControlIPC else { finish("The fan helper is unavailable."); return }
            remote.apply(percent, withReply: finish)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                if self?.pending[id] != nil { self?.close() }
            }
        }
    }

    func close() {
        connectionID = UUID()
        connection?.invalidate()
        connection = nil
        let waiting = pending
        pending.removeAll()
        for reply in waiting.values { reply.resume(returning: "The fan helper disconnected before confirming the change.") }
    }
}
