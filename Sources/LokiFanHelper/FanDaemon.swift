import Darwin
import Foundation
import IOKit.pwr_mgt
import LokiFanKit
import os
import SystemConfiguration

private let log = Logger(subsystem: FanIPC.helperID, category: "cooling")

private func consoleUser() -> uid_t? {
    var uid: uid_t = 0, gid: gid_t = 0
    guard SCDynamicStoreCopyConsoleUser(nil, &uid, &gid) != nil, uid > 0 else { return nil }
    return uid
}

struct FanHostState {
    var uptime: TimeInterval
    var consoleUID: uid_t?
    var thermalState: ProcessInfo.ThermalState

    static func current() -> Self {
        Self(uptime: ProcessInfo.processInfo.systemUptime, consoleUID: consoleUser(),
             thermalState: ProcessInfo.processInfo.thermalState)
    }

    var requiresSystemCooling: Bool { thermalState == .serious || thermalState == .critical }
}

final class Client: NSObject, FanControlIPC, @unchecked Sendable {
    let id = UUID()
    let uid: uid_t
    let sleepGeneration: UInt
    let service: Service
    weak var connection: NSXPCConnection?
    var retired = false // Guarded by the service lock.

    fileprivate init(uid: uid_t, sleepGeneration: UInt, connection: NSXPCConnection?, service: Service) {
        self.uid = uid
        self.sleepGeneration = sleepGeneration
        self.connection = connection
        self.service = service
    }

    func apply(_ percent: Int, withReply reply: @escaping (String?) -> Void) {
        reply(service.apply(percent, from: self))
    }
}

final class Service: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let lease: FanLease
    private let lock = NSLock()
    private var activeClient: Client?
    private var watchdog: DispatchSourceTimer?
    private var sleeping = false
    private var sleepGeneration: UInt = 0
    private let hostState: () -> FanHostState

    init(lease: FanLease, hostState: @escaping () -> FanHostState = FanHostState.current) {
        self.lease = lease
        self.hostState = hostState
    }

    func openClient(uid: uid_t, connection: NSXPCConnection? = nil) -> Client? {
        lock.withLock {
            guard !sleeping, hostState().consoleUID == uid else { return nil }
            return Client(uid: uid, sleepGeneration: sleepGeneration, connection: connection, service: self)
        }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let client = openClient(uid: connection.effectiveUserIdentifier, connection: connection) else { return false }
        connection.exportedInterface = NSXPCInterface(with: FanControlIPC.self)
        connection.exportedObject = client
        connection.invalidationHandler = { [weak self, client] in self?.disconnect(client) }
        connection.interruptionHandler = { [weak self, client] in self?.disconnect(client) }
        connection.resume()
        return true
    }

    func apply(_ percent: Int, from client: Client) -> String? {
        lock.withLock {
            let state = hostState()
            if lease.isExpired(at: state.uptime) { retireAndRestore() }
            guard !client.retired, client.sleepGeneration == sleepGeneration,
                  state.consoleUID == client.uid else { return "This cooling session has ended." }
            if sleeping || state.requiresSystemCooling {
                // The owner can release normally and receive its acknowledgement. Any other
                // request that observes pressure must also retire the outstanding lease.
                if let activeClient, activeClient !== client || percent != -1 { retireAndRestore() }
                if percent != -1 { return "System cooling is required while the Mac is sleeping or under thermal pressure." }
            }
            defer { updateWatchdog() }
            do {
                try lease.apply(percent: percent, sender: client.id, now: state.uptime)
                activeClient = lease.owner == nil ? nil : client
                return nil
            } catch {
                if lease.owner == nil { activeClient = nil }
                return error.localizedDescription
            }
        }
    }

    func disconnect(_ client: Client) {
        lock.withLock {
            client.retired = true
            if activeClient === client { retireAndRestore() }
        }
    }

    func powerChange(sleeping: Bool) {
        lock.withLock {
            // A temperature rule can hold an idle connection with no lease. Discard any
            // pre-sleep command from that connection even if it arrives after wake.
            if sleeping && !self.sleeping { sleepGeneration &+= 1 }
            self.sleeping = sleeping
            retireAndRestore()
        }
    }

    func shutdown() -> Bool {
        lock.withLock {
            sleeping = true
            retireAndRestore()
            return lease.recorded.isEmpty
        }
    }

    // Restore the previous daemon's lease before accepting clients. Recovery errors remain journaled.
    func recover() { lock.withLock { retireAndRestore() } }

    private func retireAndRestore() {
        activeClient?.retired = true
        activeClient?.connection?.invalidate()
        activeClient = nil
        do { try lease.restore() }
        catch { log.error("System cooling restoration pending: \(error.localizedDescription, privacy: .public)") }
        updateWatchdog()
    }

    private func updateWatchdog() {
        guard !lease.recorded.isEmpty else { watchdog?.cancel(); watchdog = nil; return }
        guard watchdog == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(150))
        timer.setEventHandler { [weak self] in self?.checkLease() }
        watchdog = timer
        timer.resume()
    }

    func checkLease() {
        lock.withLock {
            guard !lease.recorded.isEmpty else { return }
            let state = hostState()
            if activeClient == nil || activeClient?.uid != state.consoleUID || sleeping
                || state.requiresSystemCooling || lease.isExpired(at: state.uptime) {
                retireAndRestore()
            }
        }
    }
}

// A root launch daemon has no GUI session. Register directly for the system's sleep acknowledgement.
private final class PowerEvents: @unchecked Sendable {
    private let service: Service
    private var root: io_connect_t = 0
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0

    init(_ service: Service) throws {
        self.service = service
        root = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &port, { pointer, _, message, argument in
            guard let pointer else { return }
            let events = Unmanaged<PowerEvents>.fromOpaque(pointer).takeUnretainedValue()
            // IOKit/IOMessage.h uses function-like C macros that the Swift importer omits.
            switch message {
            case 0xe0000280: // kIOMessageSystemWillSleep
                events.service.powerChange(sleeping: true)
                IOAllowPowerChange(events.root, Int(bitPattern: argument))
            case 0xe0000270: // kIOMessageCanSystemSleep
                IOAllowPowerChange(events.root, Int(bitPattern: argument))
            case 0xe0000300: // kIOMessageSystemHasPoweredOn
                events.service.powerChange(sleeping: false)
            default: break
            }
        }, &notifier)
        guard root != 0, let port else { throw FanFailure("Could not register for Mac sleep events.") }
        IONotificationPortSetDispatchQueue(port, DispatchQueue.global(qos: .userInitiated))
    }

    deinit {
        if notifier != 0 { IODeregisterForSystemPower(&notifier) }
        if root != 0 { IOServiceClose(root) }
        if let port { IONotificationPortDestroy(port) }
    }
}

@main
struct FanDaemon {
    static func main() {
        guard geteuid() == 0, FanIPC.supportsHardware else { return }
        do {
            let lease = try FanLease(openDriver: { try FanDriver() }, journal: FanJournal())
            let service = Service(lease: lease)
            service.recover()
            guard let requirement = FanIPC.requirement(for: FanIPC.appID) else {
                throw FanFailure("The fan helper needs a signed Loki build.")
            }
            let powerEvents = try PowerEvents(service)
            let listener = NSXPCListener(machServiceName: FanIPC.name)
            listener.setConnectionCodeSigningRequirement(requirement)
            listener.delegate = service
            signal(SIGTERM, SIG_IGN)
            let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global(qos: .userInitiated))
            termination.setEventHandler { exit(service.shutdown() ? EXIT_SUCCESS : EXIT_FAILURE) }
            termination.resume()
            listener.resume()
            withExtendedLifetime((listener, service, powerEvents, termination)) { dispatchMain() }
        } catch {
            log.error("Cooling helper stopped: \(error.localizedDescription, privacy: .public)")
            exit(EXIT_FAILURE)
        }
    }
}
