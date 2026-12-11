import Foundation
import LokiFanKit
import Security
import ServiceManagement

@MainActor protocol FanHelperInstalling {
    var isInstalled: Bool { get }
    var actionTitle: String { get }
    func prepare(release: @MainActor () async -> String?) async -> FanHelperInstallation.Setup
    func requestApproval() -> String?
}

@MainActor protocol FanDaemonRegistering {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() async throws
}

extension SMAppService: FanDaemonRegistering {}

/// Local builds use the system's signed-helper installer. Distributed builds register a bundled daemon.
@MainActor
struct FanHelperInstallation: FanHelperInstalling {
    private let bundle = Bundle.main
    private let daemon = SMAppService.daemon(plistName: FanIPC.name + ".plist")
    private static let receiptKey = "fanControl.registeredDaemonDigest"

    private var localHelper: URL? {
        guard bundle.object(forInfoDictionaryKey: "SMPrivilegedExecutables") != nil else { return nil }
        return bundle.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/" + FanIPC.helperID)
    }

    private var localApprovalPending: Bool {
        let plist = URL(fileURLWithPath: "/Library/LaunchDaemons").appendingPathComponent(FanIPC.name + ".plist")
        return SMAppService.statusForLegacyPlist(at: plist) == .requiresApproval
    }

    private let installedHelper = URL(fileURLWithPath: "/Library/PrivilegedHelperTools").appendingPathComponent(FanIPC.helperID)
    private var hasLocalHelper: Bool { FileManager.default.fileExists(atPath: installedHelper.path) }

    var actionTitle: String {
        guard localHelper != nil, !localApprovalPending else { return "Open System Settings" }
        return hasLocalHelper ? "Update fan helper…" : "Install fan helper…"
    }

    private static func codeDigest(_ url: URL) -> Data? {
        var code: SecStaticCode?
        var details: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details) == errSecSuccess else { return nil }
        return (details as NSDictionary?)?[kSecCodeInfoUnique] as? Data
    }

    var isInstalled: Bool {
        if let localHelper {
            return Self.prepareLocal(bundled: localHelper, installed: installedHelper, approvalPending: localApprovalPending) == .ready
        }
        return daemon.status == .enabled
    }

    enum Setup: Equatable {
        case ready
        case approval(String)
        case failure(String)
    }

    static func prepareLocal(bundled: URL, installed: URL, approvalPending: Bool) -> Setup {
        guard let digest = codeDigest(bundled) else { return .failure("Open the packaged Loki app to enable fan control.") }
        if approvalPending { return .approval("Allow Loki in Login Items & Extensions") }
        if digest == codeDigest(installed) { return .ready }
        return .approval(FileManager.default.fileExists(atPath: installed.path) ? "Update the fan helper" : "Install the fan helper")
    }

    func prepare(release: @MainActor () async -> String?) async -> Setup {
        guard FanIPC.supportsHardware else { return .failure("Fan adjustments are unavailable on this Mac.") }
        guard FanIPC.requirement(for: FanIPC.helperID) != nil else {
            return .failure("Fan control requires a signed copy of Loki.")
        }
        if let localHelper {
            return Self.prepareLocal(bundled: localHelper, installed: installedHelper, approvalPending: localApprovalPending)
        }
        let executable = bundle.bundleURL.appendingPathComponent("Contents/MacOS/LokiFanHelper")
        guard let digest = Self.codeDigest(executable) else { return .failure("Open the packaged Loki app to enable fan control.") }
        return await Self.prepareDaemon(daemon, digest: digest, defaults: .standard, release: release)
    }

    static func prepareDaemon(_ daemon: any FanDaemonRegistering, digest: Data, defaults: UserDefaults,
                              release: @MainActor () async -> String?) async -> Setup {
        do {
            try Task.checkCancellation()
            if daemon.status == .enabled, defaults.data(forKey: receiptKey) != digest {
                if let error = await release() { return .failure(error) }
                try Task.checkCancellation()
                try await daemon.unregister()
            }
            try Task.checkCancellation()
            if daemon.status == .notRegistered {
                try daemon.register()
                if daemon.status == .enabled || daemon.status == .requiresApproval {
                    defaults.set(digest, forKey: receiptKey)
                }
            }
        } catch {
            if daemon.status != .requiresApproval { return .failure("macOS couldn’t register the fan helper. \(error.localizedDescription)") }
        }
        switch daemon.status {
        case .enabled:
            return defaults.data(forKey: receiptKey) == digest
                ? .ready : .failure("macOS hasn’t finished updating the fan helper. Try again.")
        case .requiresApproval:
            return .approval("Allow Loki in Login Items & Extensions")
        default: return .failure("macOS couldn’t find the fan helper in this copy of Loki.")
        }
    }

    func requestApproval() -> String? {
        guard localHelper != nil, !localApprovalPending else { SMAppService.openSystemSettingsLoginItems(); return nil }
        var auth: AuthorizationRef?
        let status = kSMRightBlessPrivilegedHelper.withCString { name -> OSStatus in
            var right = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &right) { item in
                var rights = AuthorizationRights(count: 1, items: item)
                return AuthorizationCreate(&rights, nil, [.interactionAllowed, .extendRights, .preAuthorize], &auth)
            }
        }
        guard status == errAuthorizationSuccess, let auth else {
            return status == errAuthorizationCanceled ? "Fan helper installation was canceled." : "Administrator approval is required to install the fan helper."
        }
        defer { AuthorizationFree(auth, []) }
        var error: Unmanaged<CFError>?
        guard SMJobBless(kSMDomainSystemLaunchd, FanIPC.helperID as CFString, auth, &error) else {
            return error.map { ($0.takeRetainedValue() as Error).localizedDescription } ?? "macOS couldn’t install the fan helper."
        }
        if localApprovalPending {
            SMAppService.openSystemSettingsLoginItems()
            return nil
        }
        return isInstalled ? nil : "macOS hasn’t installed the matching fan helper yet."
    }
}
