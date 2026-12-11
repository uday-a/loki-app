import Foundation
import ServiceManagement
import Testing
@testable import Loki

@MainActor private final class TestFanDaemon: FanDaemonRegistering {
    var status: SMAppService.Status = .notRegistered
    var statusAfterRegistration: SMAppService.Status = .enabled
    var registrations = 0
    var removals = 0
    var failRegistration = false
    var failRemoval = false
    var statusAfterRemoval: SMAppService.Status = .notRegistered

    func register() throws {
        registrations += 1
        if failRegistration { throw CocoaError(.fileWriteNoPermission) }
        status = statusAfterRegistration
    }

    func unregister() async throws {
        removals += 1
        if failRemoval { throw CocoaError(.fileWriteNoPermission) }
        status = statusAfterRemoval
    }
}

@MainActor struct FanRegistrationTests {
    private let domain = "LokiTests.FanRegistration." + UUID().uuidString
    private let daemon = TestFanDaemon()

    @Test func aNewInstallWaitsForApprovalAndReusesThatRegistration() async throws {
        let prefs = TestDefaults.make(domain)
        defer { prefs.removePersistentDomain(forName: TestDefaults.domain(domain)) }
        let digest = Data([1])
        daemon.statusAfterRegistration = .requiresApproval
        var releases = 0
        let release: @MainActor () async -> String? = { releases += 1; return nil }
        let pending = await FanHelperInstallation.prepareDaemon(daemon, digest: digest, defaults: prefs, release: release)
        guard case .approval = pending else { Issue.record("The user must approve a new daemon"); return }
        daemon.status = .enabled
        #expect(await FanHelperInstallation.prepareDaemon(daemon, digest: digest, defaults: prefs, release: release) == .ready)
        #expect(daemon.registrations == 1 && daemon.removals == 0 && releases == 0)
    }

    @Test func anUpgradeDuringPendingApprovalMustStillRegisterTheNewHelper() async throws {
        let prefs = TestDefaults.make(domain)
        defer { prefs.removePersistentDomain(forName: TestDefaults.domain(domain)) }
        var releases = 0
        let release: @MainActor () async -> String? = { releases += 1; return nil }
        daemon.statusAfterRegistration = .requiresApproval
        _ = await FanHelperInstallation.prepareDaemon(daemon, digest: Data([1]), defaults: prefs, release: release)
        _ = await FanHelperInstallation.prepareDaemon(daemon, digest: Data([2]), defaults: prefs, release: release)
        #expect(daemon.registrations == 1 && releases == 0)
        daemon.status = .enabled
        daemon.statusAfterRegistration = .enabled
        #expect(await FanHelperInstallation.prepareDaemon(daemon, digest: Data([2]), defaults: prefs, release: release) == .ready)
        #expect(daemon.registrations == 2 && daemon.removals == 1 && releases == 1)
    }

    @Test func aFailedHandoffPreservesTheOldRegistrationForRetry() async throws {
        let prefs = TestDefaults.make(domain)
        defer { prefs.removePersistentDomain(forName: TestDefaults.domain(domain)) }
        _ = await FanHelperInstallation.prepareDaemon(daemon, digest: Data([1]), defaults: prefs) { nil }
        let refused = await FanHelperInstallation.prepareDaemon(daemon, digest: Data([2]), defaults: prefs) { "Release pending" }
        #expect(refused == .failure("Release pending"))
        #expect(daemon.registrations == 1 && daemon.removals == 0)
        #expect(await FanHelperInstallation.prepareDaemon(daemon, digest: Data([2]), defaults: prefs) { nil } == .ready)
        #expect(daemon.registrations == 2 && daemon.removals == 1)
    }

    @Test func failedRegistrationAndMissingExecutableNeverBecomeReady() async throws {
        let prefs = TestDefaults.make(domain)
        defer { prefs.removePersistentDomain(forName: TestDefaults.domain(domain)) }
        daemon.failRegistration = true
        let denied = await FanHelperInstallation.prepareDaemon(daemon, digest: Data([1]), defaults: prefs) { nil }
        guard case .failure = denied else { Issue.record("Registration error was lost"); return }
        daemon.status = .notFound
        let missing = await FanHelperInstallation.prepareDaemon(daemon, digest: Data([1]), defaults: prefs) { nil }
        guard case .failure = missing else { Issue.record("Missing helper was accepted"); return }
        #expect(daemon.registrations == 1 && daemon.removals == 0)
    }

    enum LocalCopy: CaseIterable { case missing, unreadableSignature, previous, matching }

    @Test(arguments: LocalCopy.allCases, [false, true])
    func localInstallDistinguishesMissingChangedAndApprovedTools(_ copy: LocalCopy, _ pending: Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundled = URL(fileURLWithPath: "/usr/bin/true"), installed = dir.appendingPathComponent("installed")
        switch copy {
        case .missing: break
        case .unreadableSignature: try Data([1, 2, 3]).write(to: installed)
        case .previous: try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/false"), to: installed)
        case .matching: try FileManager.default.copyItem(at: bundled, to: installed)
        }
        let result = FanHelperInstallation.prepareLocal(bundled: bundled, installed: installed, approvalPending: pending)
        if pending { #expect(result == .approval("Allow Loki in Login Items & Extensions")) }
        else {
            switch copy {
            case .matching: #expect(result == .ready)
            case .missing: #expect(result == .approval("Install the fan helper"))
            default: #expect(result == .approval("Update the fan helper"))
            }
        }
        // Asking the user for administrator consent cannot repair a missing
        // bundled tool, even if an older installed copy is approved.
        let missing = dir.appendingPathComponent("missing-bundled-tool")
        guard case .failure = FanHelperInstallation.prepareLocal(bundled: missing, installed: installed, approvalPending: pending)
        else { Issue.record("Incomplete app bundle offered an installation or reported ready"); return }
    }

    // An enabled service may belong to an older build. Only a matching receipt
    // permits reuse. While consent is pending, leave the user's prompt alone.
    enum Receipt: CaseIterable { case missing, current, stale }

    @Test(arguments: [SMAppService.Status.notRegistered, .enabled, .requiresApproval, .notFound], Receipt.allCases)
    func registrationStateAndReceiptDetermineWhetherAnUpgradeIsNeeded(_ status: SMAppService.Status, _ receipt: Receipt) async {
        let prefs = TestDefaults.make(domain)
        defer { prefs.removePersistentDomain(forName: TestDefaults.domain(domain)) }
        let digest = Data([2])
        let key = "fanControl.registeredDaemonDigest"
        if receipt != .missing { prefs.set(receipt == .current ? digest : Data([1]), forKey: key) }
        daemon.status = status
        var releases = 0
        let result = await FanHelperInstallation.prepareDaemon(daemon, digest: digest, defaults: prefs) { releases += 1; return nil }
        let upgrade = status == .enabled && receipt != .current
        #expect(releases == (upgrade ? 1 : 0))
        #expect(daemon.removals == (upgrade ? 1 : 0))
        #expect(daemon.registrations == (upgrade || status == .notRegistered ? 1 : 0))
        switch status {
        case .notRegistered, .enabled:
            #expect(result == .ready && prefs.data(forKey: key) == digest)
        case .requiresApproval:
            guard case .approval = result else { Issue.record("Expected user approval"); return }
        default:
            guard case .failure = result else { Issue.record("Missing daemon reported ready"); return }
        }
    }

    @Test func canceledUpgradeNeverReleasesAnApprovedWorkingHelper() async {
        let prefs = TestDefaults.make(domain)
        defer { prefs.removePersistentDomain(forName: TestDefaults.domain(domain)) }
        daemon.status = .enabled
        var releases = 0
        let result = await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await FanHelperInstallation.prepareDaemon(daemon, digest: Data([2]), defaults: prefs) {
                releases += 1; return nil
            }
        }.value
        guard case .failure = result else { Issue.record("Canceled upgrade reported ready"); return }
        #expect(releases == 0 && daemon.removals == 0 && daemon.registrations == 0)
    }

    @Test func failedOrDelayedUnregistrationNeverAcknowledgesTheOlderHelperAsTheNewOne() async {
        let prefs = TestDefaults.make(domain)
        defer { prefs.removePersistentDomain(forName: TestDefaults.domain(domain)) }
        let old = Data([1]), new = Data([2])
        #expect(await FanHelperInstallation.prepareDaemon(daemon, digest: old, defaults: prefs) { nil } == .ready)
        daemon.failRemoval = true
        let denied = await FanHelperInstallation.prepareDaemon(daemon, digest: new, defaults: prefs) { nil }
        guard case .failure = denied else { Issue.record("Removal permission failure was lost"); return }
        daemon.failRemoval = false
        daemon.statusAfterRemoval = .enabled
        let delayed = await FanHelperInstallation.prepareDaemon(daemon, digest: new, defaults: prefs) { nil }
        guard case .failure = delayed else { Issue.record("Old registration acknowledged as upgraded"); return }
        #expect(prefs.data(forKey: "fanControl.registeredDaemonDigest") == old && daemon.registrations == 1)
        daemon.statusAfterRemoval = .notRegistered
        #expect(await FanHelperInstallation.prepareDaemon(daemon, digest: new, defaults: prefs) { nil } == .ready)
        #expect(daemon.registrations == 2)
    }

    @Test(arguments: [SMAppService.Status.notRegistered, .notFound])
    func incompleteRegistrationDoesNotLeaveAReceiptThatCouldApproveAnOlderHelper(_ after: SMAppService.Status) async {
        let prefs = TestDefaults.make(domain)
        defer { prefs.removePersistentDomain(forName: TestDefaults.domain(domain)) }
        daemon.statusAfterRegistration = after
        let digest = Data([2])
        let result = await FanHelperInstallation.prepareDaemon(daemon, digest: digest, defaults: prefs) { nil }
        guard case .failure = result else { Issue.record("Incomplete registration reported ready"); return }
        #expect(prefs.data(forKey: "fanControl.registeredDaemonDigest") == nil)
        // Another registration became visible before retrying.
        daemon.status = .enabled
        daemon.statusAfterRegistration = .enabled
        #expect(await FanHelperInstallation.prepareDaemon(daemon, digest: digest, defaults: prefs) { nil } == .ready)
        #expect(daemon.removals == 1 && daemon.registrations == 2)
    }
}

extension FanRegistrationTests {
    @Test func cancelingDuringFanHandoffLeavesTheInstalledHelperUsableOnRetry() async {
        let prefs = TestDefaults.make(domain)
        defer { prefs.removePersistentDomain(forName: TestDefaults.domain(domain)) }
        let old = Data([1]), next = Data([2])
        #expect(await FanHelperInstallation.prepareDaemon(daemon, digest: old, defaults: prefs) { nil } == .ready)
        let canceled = await Task { @MainActor in
            await FanHelperInstallation.prepareDaemon(daemon, digest: next, defaults: prefs) {
                withUnsafeCurrentTask { $0?.cancel() }
                return nil
            }
        }.value
        guard case .failure = canceled else { Issue.record("Canceled handoff reported success"); return }
        #expect(daemon.removals == 0 && daemon.registrations == 1)
        #expect(await FanHelperInstallation.prepareDaemon(daemon, digest: old, defaults: prefs) {
            Issue.record("The installed helper should already be ready"); return nil
        } == .ready)
        #expect(await FanHelperInstallation.prepareDaemon(daemon, digest: next, defaults: prefs) { nil } == .ready)
        #expect(daemon.removals == 1 && daemon.registrations == 2)
    }
}
