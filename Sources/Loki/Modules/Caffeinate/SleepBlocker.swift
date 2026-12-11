import AppKit
import IOKit.pwr_mgt

struct SleepBlocker: Hashable, Identifiable {
    enum Kind: String, Hashable, CaseIterable {
        case idle = "Idle system sleep"
        case display = "Display sleep"
        case system = "System sleep"

        var effect: String {
            switch self {
            case .idle: "Prevents automatic sleep when the Mac is idle."
            case .display: "Keeps the screen on when idle, which also keeps the Mac awake."
            case .system: "Asks macOS to postpone system sleep."
            }
        }

        private static let legacyIdle = kIOPMAssertionTypeNoIdleSleep as String
        private static let legacyDisplay = kIOPMAssertionTypeNoDisplaySleep as String

        init?(assertionType: String) {
            switch assertionType {
            case KeepAwakePolicy.idle, Self.legacyIdle: self = .idle
            case KeepAwakePolicy.display, Self.legacyDisplay: self = .display
            case KeepAwakePolicy.system: self = .system
            default: return nil
            }
        }
    }

    let pid: pid_t
    let owner: String
    let kind: Kind
    let reason: String?
    let isLoki: Bool

    var id: Self { self }

    private var displayName: String {
        if isLoki { return "Loki (Keep Awake)" }
        switch owner {
        case "powerd": return "macOS power management"
        case "runningboardd": return "macOS app management"
        case "bluetoothd": return "macOS Bluetooth"
        case "coreaudiod": return "macOS audio"
        default: return owner
        }
    }

    var activity: String? {
        guard let reason else { return nil }
        if owner == "powerd", reason.caseInsensitiveCompare("Powerd - Prevent sleep while display is on") == .orderedSame {
            return "This request is active while the display is on."
        }
        if kind == .display, reason.caseInsensitiveCompare("Video Wake Lock") == .orderedSame {
            return "The app asked to keep the screen on for video playback."
        }
        // macOS app management names its requests with internal strings
        // ("…Shared Background Assertion 0 for net.whatsapp.WhatsApp(FinishTask)").
        // Say it plainly; the raw string stays under "Technical details from macOS".
        if owner == "runningboardd" {
            return reason.localizedCaseInsensitiveContains("FinishTask") || reason.localizedCaseInsensitiveContains("Background")
                ? "An app is finishing a task in the background." : nil
        }
        if reason.caseInsensitiveCompare("electron") == .orderedSame
            || reason.caseInsensitiveCompare(owner) == .orderedSame
            || Kind(assertionType: reason) != nil { return nil }
        return "“\(reason)”"
    }

    static func displayOwners(for kind: Kind, in blockers: [Self]) -> [String] {
        var names: Set<String> = []
        return blockers.filter { $0.kind == kind }.compactMap { blocker in
            let name = blocker.displayName
            return names.insert(name).inserted ? name : nil
        }
    }

    struct Owner: Identifiable {
        let id: String
        let name: String
        let icon: NSImage?
        let fallbackSymbol: String
        var requests: [SleepBlocker]
    }

    @MainActor
    static func readOwners() -> [Owner]? {
        guard let requests = read() else { return nil }
        var owners: [String: Owner] = [:]
        for (pid, group) in Dictionary(grouping: requests, by: \.pid).sorted(by: { $0.key < $1.key }) {
            guard let first = group.first else { continue }
            let app = NSRunningApplication(processIdentifier: pid)
            let bundle = app?.bundleURL.flatMap { $0.pathExtension == "app" ? $0 : nil }
            let id = bundle?.path ?? "pid-\(pid)"
            if owners[id] == nil {
                let name = first.isLoki || bundle == nil ? first.displayName : app?.localizedName ?? first.displayName
                let symbol = switch first.owner {
                case "powerd": "powerplug"
                case "coreaudiod": "speaker.wave.2"
                case "runningboardd", "bluetoothd": "gearshape.2"
                default: "terminal"
                }
                let icon = bundle.map { app?.icon ?? NSWorkspace.shared.icon(forFile: $0.path) }
                owners[id] = Owner(id: id, name: name, icon: icon,
                                   fallbackSymbol: symbol, requests: [])
            }
            owners[id]?.requests.append(contentsOf: group)
        }
        return owners.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    @MainActor
    static func read() -> [Self]? {
        var result: Unmanaged<CFDictionary>?
        let status = IOPMCopyAssertionsByProcess(&result)
        guard status == kIOReturnSuccess, let result,
              let assertions = result.takeRetainedValue() as? [pid_t: [Any]] else { return nil }
        return decode(assertions, ownPID: ProcessInfo.processInfo.processIdentifier) { pid in
            NSRunningApplication(processIdentifier: pid)?.localizedName
        }
    }

    static func decode(_ assertions: [pid_t: [Any]], ownPID: pid_t,
                       processName: (pid_t) -> String?) -> [Self] {
        var blockers: Set<Self> = []
        for (pid, entries) in assertions {
            for entry in entries {
                guard let assertion = entry as? [String: Any],
                      assertion[kIOPMAssertionLevelKey as String] as? Int == kIOPMAssertionLevelOn,
                      let type = assertion[kIOPMAssertionTypeKey as String] as? String,
                      let kind = Kind(assertionType: type) else { continue }

                let isLoki = pid == ownPID
                let owner = isLoki ? "Loki" : value("Process Name", in: assertion) ?? processName(pid) ?? "PID \(pid)"
                let reason = value(kIOPMAssertionHumanReadableReasonKey as String, in: assertion)
                    ?? value(kIOPMAssertionNameKey as String, in: assertion)
                blockers.insert(Self(pid: pid, owner: owner, kind: kind, reason: reason, isLoki: isLoki))
            }
        }
        return blockers.sorted {
            ($0.owner, $0.pid, $0.kind.rawValue, $0.reason ?? "") < ($1.owner, $1.pid, $1.kind.rawValue, $1.reason ?? "")
        }
    }

    private static func value(_ key: String, in assertion: [String: Any]) -> String? {
        guard let text = assertion[key] as? String else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
