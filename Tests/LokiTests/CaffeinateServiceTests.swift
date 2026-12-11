import Foundation
import Testing
@testable import Loki

@MainActor
struct CaffeinateServiceTests {
    @Test func lidSleepAuthorizationChecksTheRootOwnedUnreadableRuleMetadata() {
        #expect(LidSleepController.isAuthorized(
            isRegularFile: true, ownerUID: 0, groupGID: 0, permissions: 0o440
        ))
        #expect(!LidSleepController.isAuthorized(
            isRegularFile: false, ownerUID: 0, groupGID: 0, permissions: 0o440
        ))
        #expect(!LidSleepController.isAuthorized(
            isRegularFile: true, ownerUID: 501, groupGID: 0, permissions: 0o440
        ))
        #expect(!LidSleepController.isAuthorized(
            isRegularFile: true, ownerUID: 0, groupGID: 20, permissions: 0o440
        ))
        #expect(!LidSleepController.isAuthorized(
            isRegularFile: true, ownerUID: 0, groupGID: 0, permissions: 0o640
        ))
    }

    private func fresh() -> (CaffeinateService, UserDefaults, String) {
        let suiteName = "loki.caffeinate.tests.\(UUID().uuidString)"
        let defaults = TestDefaults.make(suiteName)
        return (CaffeinateService(defaults: defaults), defaults, suiteName)
    }

    /// Out of the box it holds idle sleep and the display only: Apple advises
    /// against keeping disks spinning and calls `-s` unsupported, so those
    /// would cost battery for nothing.
    @Test func caffeinate_defaultsHoldIdleAndDisplayOnly() {
        let (service, defaults, suite) = fresh()
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        #expect(service.preventDisplaySleep && !service.preventDiskIdle && !service.preventSystemSleep)
        #expect(Set(service.selectedAssertionTypes) == [KeepAwakePolicy.idle, KeepAwakePolicy.display])
        #expect(!service.isActive)
    }

    /// The switch starts a session with the default length, a preset starts
    /// it with that length, off clears it; the default survives a relaunch.
    @Test func caffeinate_sessionsStartStopAndPersistTheDefault() {
        let (service, defaults, suite) = fresh()
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        defer { service.setActive(false) }

        service.setActive(true)
        #expect(service.isActive && service.session?.end == .whenTurnedOff)

        service.selectPreset(30 * 60, activateImmediately: true)
        #expect(service.isActive && service.isPresetSelected(30 * 60))
        #expect(service.remainingSeconds > 29 * 60 && service.expiryDate != nil)

        let reloaded = CaffeinateService(defaults: defaults)
        #expect(reloaded.timerEnabled && reloaded.timerDuration == 30 * 60)

        service.setActive(false)
        #expect(!service.isActive && service.session == nil && service.remainingSeconds == 0)
    }

    /// Changing a setting mid-session must not restart the countdown (SES-06):
    /// otherwise toggling "Keep display on" would quietly add time.
    @Test func caffeinate_settingsChangeKeepsTheEnd() {
        let (service, defaults, suite) = fresh()
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        defer { service.setActive(false) }

        service.selectPreset(30 * 60, activateImmediately: true)
        let end = service.expiryDate
        service.preventDisplaySleep = false
        service.timerDuration = 2 * 3600
        #expect(service.isActive && service.expiryDate == end)
    }

    /// Keep Awake left on until turned off is still on after Loki or the Mac
    /// restarts: quitting releases the assertions but keeps the session.
    @Test func caffeinate_resumesUntimedKeepAwakeAfterRelaunch() {
        let (first, defaults, suite) = fresh()
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        first.selectPreset(nil)
        first.setActive(true)
        first.releaseAssertions()                     // what quitting does

        let relaunched = CaffeinateService(defaults: defaults)
        defer { relaunched.setActive(false) }
        #expect(!relaunched.isActive)                 // nothing held until launch restores it
        relaunched.restoreAfterLaunch()
        #expect(relaunched.isActive)
    }

    /// After a restart only what would still be running comes back: a timed
    /// session whose end is ahead keeps its end; one that expired while Loki
    /// was closed, and an explicit off, stay off; the old "on" flag migrates.
    @Test func caffeinate_restoresOnlyWhatWouldStillBeRunning() throws {
        let (timed, defaults, suite) = fresh()
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }

        timed.selectPreset(30 * 60, activateImmediately: true)
        let end = timed.expiryDate
        timed.releaseAssertions()
        let afterTimed = CaffeinateService(defaults: defaults)
        afterTimed.restoreAfterLaunch()
        #expect(afterTimed.isActive && afterTimed.expiryDate == end)
        afterTimed.setActive(false)
        timed.setActive(false)

        let expired = KeepAwakeSession(startedAt: Date(timeIntervalSinceNow: -7200),
                                       end: .at(Date(timeIntervalSinceNow: -60), showsClock: false))
        defaults.set(try JSONEncoder().encode(expired), forKey: "caffeinate.session")
        let afterExpired = CaffeinateService(defaults: defaults)
        afterExpired.restoreAfterLaunch()
        #expect(!afterExpired.isActive)
        #expect(defaults.data(forKey: "caffeinate.session") == nil, "an expired session is cleared, not kept for later")

        let switchedOff = CaffeinateService(defaults: defaults)
        switchedOff.setActive(true)
        switchedOff.setActive(false)
        let afterOff = CaffeinateService(defaults: defaults)
        afterOff.restoreAfterLaunch()
        #expect(!afterOff.isActive)

        defaults.set(true, forKey: "caffeinate.resumeOnLaunch")
        let legacy = CaffeinateService(defaults: defaults)
        defer { legacy.setActive(false) }
        legacy.restoreAfterLaunch()
        #expect(legacy.isActive && legacy.session?.end == .whenTurnedOff)
        #expect(defaults.object(forKey: "caffeinate.resumeOnLaunch") == nil)
    }

    /// A holding rule keeps the Mac awake, but off must win: the rule is
    /// skipped until it clears, instead of turning straight back on.
    @Test func caffeinate_offSkipsAHoldingRule() {
        let (service, defaults, suite) = fresh()
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        service.stopOnLowPowerMode = false            // this Mac's power state mustn't veto the rule
        service.batteryFloor = 0
        let finder = KeepAwakeRule.appRunning(bundleID: "com.apple.finder", name: "Finder")   // always running
        service.addRule(finder)
        defer { service.removeRule(finder) }
        #expect(service.isActive && service.holder == .rule(finder))

        service.setActive(false)
        #expect(!service.isActive && service.skipped.contains(finder))
        #expect(service.tileText == "Off · skipping Finder")

        service.setActive(true)                       // on again: a session, the skip is gone
        #expect(service.isActive && service.skipped.isEmpty)
        service.setActive(false)

        service.removeRule(finder)
        service.rulesEnabled = false
        service.addRule(finder)
        #expect(!service.isActive, "one switch pauses every rule")
    }

    /// A session waiting on an app ends when it quits and says so; an app
    /// that isn't running can't be waited on, so nothing starts.
    @Test func caffeinate_appSessionNeedsARunningApp() {
        let (service, defaults, suite) = fresh()
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        defer { service.setActive(false) }
        service.start(.whenAppQuits(bundleID: "com.example.not-installed", name: "Nope"))
        #expect(!service.isActive)
        service.start(.whenAppQuits(bundleID: "com.apple.finder", name: "com.apple.finder"))
        #expect(service.isActive && service.tileText == "While Finder runs", "the real app name, not the bundle ID")
    }

    /// A link that launches Loki arrives before the launch restore: "off"
    /// must end the saved session, not be undone by the restore after it.
    @Test func caffeinate_launchLinkActsOnTheRestoredSession() {
        let (first, defaults, suite) = fresh()
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        first.setActive(true)
        first.releaseAssertions()                     // quit with it on

        let launched = CaffeinateService(defaults: defaults)
        launched.handle(.off)                         // loki://keep-awake/off, before didFinishLaunching
        launched.restoreAfterLaunch()
        #expect(!launched.isActive && defaults.data(forKey: "caffeinate.session") == nil)

        first.setActive(true)
        first.releaseAssertions()
        let toggled = CaffeinateService(defaults: defaults)
        toggled.handle(.toggle)                       // toggles the restored session: off
        toggled.restoreAfterLaunch()
        #expect(!toggled.isActive)
    }

    @Test func caffeinate_formatsDurations() {
        #expect(CaffeinateService.formatCompact(90) == "1:30")
        #expect(CaffeinateService.formatCompact(3660) == "1h 01m", "an hour must not read like a minute (ISSUE-011)")
        #expect(CaffeinateService.formatFull(3661) == "1:01:01")
    }

    /// Closed-lid mode persists across reloads and legacy `com.uday.GemmaWriter`
    /// defaults migrate once into the new `com.uday.loki` domain without clobbering
    /// already-set values.
    @Test func caffeinate_persistsLidClosedAndMigratesLegacyDefaults() {
        let (service, defaults, suite) = fresh()
        defer { defaults.removePersistentDomain(forName: TestDefaults.domain(suite)) }
        #expect(!service.preventLidCloseSleep)
        service.preventLidCloseSleep = true
        let reloaded = CaffeinateService(defaults: defaults)
        #expect(reloaded.preventLidCloseSleep)

        let legacySuite = "loki.legacy.\(UUID().uuidString)"
        let targetSuite = "loki.target.\(UUID().uuidString)"
        let legacy = TestDefaults.make(legacySuite)
        let target = TestDefaults.make(targetSuite)
        defer {
            legacy.removePersistentDomain(forName: TestDefaults.domain(legacySuite))
            target.removePersistentDomain(forName: TestDefaults.domain(targetSuite))
        }
        legacy.set(true, forKey: "caffeinate.preventLidCloseSleep")
        legacy.set(20, forKey: "caffeinate.batteryFloor")
        target.set(5, forKey: "caffeinate.batteryFloor") // existing target value wins
        AppDelegate.migrateLegacyDefaultsIfNeeded(target: target, legacySuiteName: TestDefaults.domain(legacySuite))
        #expect(target.bool(forKey: "caffeinate.preventLidCloseSleep"))
        #expect(target.integer(forKey: "caffeinate.batteryFloor") == 5)
    }
}
