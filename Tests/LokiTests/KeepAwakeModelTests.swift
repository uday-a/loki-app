import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Testing
@testable import Loki

/// Keep Awake decides whether a Mac sleeps: a wrong rule either drains the
/// battery overnight or lets the Mac sleep in the middle of a long job.
/// These pin the decisions (ai_docs/keep-awake-research.md §4.11).
struct KeepAwakeModelTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let xcode = KeepAwakeRule.appRunning(bundleID: "com.apple.dt.Xcode", name: "Xcode")
    private func clock(_ date: Date) -> String { "5:30 PM" }

    private func session(_ end: KeepAwakeEnd, started: Date? = nil) -> KeepAwakeSession {
        KeepAwakeSession(startedAt: started ?? t0, end: end)
    }

    // MARK: Plan

    @Test(arguments: [false, true], [Int?.none, 0, 10, 95])
    func thermalStopBeatsEveryPowerSourceAndBothManualOverrides(onAC: Bool, battery: Int?) {
        var active = session(.whenTurnedOff)
        active.startedInLowPowerMode = true
        active.startedBelowFloor = true
        var signals = KeepAwakeSignals()
        signals.thermalSerious = true
        signals.externalDisplays = 1
        signals.workingAgents = ["Local task"]
        signals.lowPowerMode = true
        signals.onPowerAdapter = onAC
        signals.batteryPercent = battery
        let settings = KeepAwakeFunnel.Settings(rules: [.agentsWorking, .externalDisplay], rulesEnabled: true,
                                               floor: 10, stopOnLowPowerMode: true)
        let state = KeepAwakeFunnel.step(.init(session: active), settings, signals: signals, now: t0)
        #expect(state.lastStop == .thermal)
        #expect(state.session == nil && state.holder == nil)
        let plan = KeepAwakePolicy.plan(holder: state.holder, signals: signals, keepDisplayOn: true, disk: true,
                                        acSystem: true, allowLidClosed: true, now: t0)
        #expect(plan.types.isEmpty && !plan.disableLidSleep)
    }

    /// Idle sleep is always held; the display only while asked and unlocked;
    /// another user's session is never kept awake.
    @Test func plan_holdsIdleAlwaysAndDisplayOnlyWhenWantedAndUnlocked() {
        let holder = KeepAwakeHolder.session(session(.whenTurnedOff))
        var signals = KeepAwakeSignals()
        func types(_ keepDisplayOn: Bool, disk: Bool = false, ac: Bool = false) -> [String] {
            KeepAwakePolicy.plan(holder: holder, signals: signals, keepDisplayOn: keepDisplayOn, disk: disk, acSystem: ac, now: t0).types
        }
        #expect(types(true) == [KeepAwakePolicy.idle, KeepAwakePolicy.display])
        #expect(types(false) == [KeepAwakePolicy.idle])
        #expect(types(true, disk: true, ac: true).count == 4)
        signals.screenLocked = true
        #expect(types(true) == [KeepAwakePolicy.idle])                    // a locked Mac doesn't light its screen
        signals.screenLocked = false
        signals.userSessionActive = false
        #expect(types(true).isEmpty)                                        // another user is in front
        #expect(KeepAwakePolicy.plan(holder: nil, signals: KeepAwakeSignals(), keepDisplayOn: true, disk: true,
                                     acSystem: true, now: t0).types.isEmpty)
    }

    /// The assertion's own timeout ends a timed session a minute late even if
    /// Loki hangs; untimed holds have none.
    @Test func plan_timeoutIsABackstopForTimedSessions() {
        let timed = KeepAwakePolicy.plan(holder: .session(session(.at(t0 + 600, showsClock: false))), signals: KeepAwakeSignals(),
                                         keepDisplayOn: true, disk: false, acSystem: false, now: t0)
        #expect(timed.timeout(now: t0) == 660)
        let untimed = KeepAwakePolicy.plan(holder: .rule(.externalDisplay), signals: KeepAwakeSignals(),
                                           keepDisplayOn: true, disk: false, acSystem: false, now: t0)
        #expect(untimed.timeout(now: t0) == 0)
    }

    /// `pmset -g assertions` says why Loki holds the Mac awake.
    @Test func assertionNames_sayWhy() {
        #expect(KeepAwakeText.assertionName(.session(session(.whenTurnedOff))) == "Loki Keep Awake: until turned off")
        #expect(KeepAwakeText.assertionName(.session(session(.at(t0 + 7200, showsClock: false)))) == "Loki Keep Awake: 2 hr")
        #expect(KeepAwakeText.assertionName(.session(session(.at(t0 + 60, showsClock: true))), clock: clock)
                == "Loki Keep Awake: until 5:30 PM")
        // The system clock writes "5:30 PM" with a narrow no-break space, which pmset shows as "�".
        #expect(KeepAwakeText.assertionName(.session(session(.at(t0 + 60, showsClock: true))), clock: { _ in "5:30\u{202F}PM" })
                == "Loki Keep Awake: until 5:30 PM")
        #expect(KeepAwakeText.assertionName(.rule(xcode)) == "Loki Keep Awake: Xcode is running")
        #expect(KeepAwakeText.assertionName(.rule(.powerAdapter)) == "Loki Keep Awake: on power adapter")
        let long = KeepAwakeRule.appRunning(bundleID: "x", name: String(repeating: "A", count: 300))
        #expect(KeepAwakeText.assertionName(.rule(long)).count == 128)
    }

    // MARK: Session end and restore

    @Test func sessions_endOnTimeOrWhenTheirAppQuits() {
        var signals = KeepAwakeSignals()
        signals.runningBundleIDs = ["com.apple.dt.Xcode"]
        #expect(KeepAwakePolicy.outcome(session(.at(t0 + 10, showsClock: false)), signals: signals, now: t0) == .running)
        #expect(KeepAwakePolicy.outcome(session(.at(t0 + 10, showsClock: false)), signals: signals, now: t0 + 10) == .timeUp)
        let app = session(.whenAppQuits(bundleID: "com.apple.dt.Xcode", name: "Xcode"))
        #expect(KeepAwakePolicy.outcome(app, signals: signals, now: t0) == .running)
        signals.runningBundleIDs = []
        #expect(KeepAwakePolicy.outcome(app, signals: signals, now: t0) == .appQuit("Xcode"))
    }

    /// A 2 hr session that Loki crashed in after 10 min carries on; one
    /// whose end passed while Loki was closed stays off.
    @Test func restore_onlyWhatWouldStillBeRunning() {
        #expect(KeepAwakePolicy.shouldRestore(session(.whenTurnedOff), now: t0, runningBundleIDs: []))
        #expect(KeepAwakePolicy.shouldRestore(session(.at(t0 + 60, showsClock: false)), now: t0, runningBundleIDs: []))
        #expect(!KeepAwakePolicy.shouldRestore(session(.at(t0 - 1, showsClock: false)), now: t0, runningBundleIDs: []))
        let app = session(.whenAppQuits(bundleID: "a", name: "A"))
        #expect(KeepAwakePolicy.shouldRestore(app, now: t0, runningBundleIDs: ["a"]))
        #expect(!KeepAwakePolicy.shouldRestore(app, now: t0, runningBundleIDs: []))
    }

    @Test func until_aPastTimeMeansTomorrow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let tenPM = calendar.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 22))!
        let nine = try #require(KeepAwakePolicy.untilDate(hour: 9, minute: 0, now: tenPM, calendar: calendar))
        #expect(calendar.component(.day, from: nine) == 16 && calendar.component(.hour, from: nine) == 9)
        let later = try #require(KeepAwakePolicy.untilDate(hour: 23, minute: 30, now: tenPM, calendar: calendar))
        #expect(calendar.component(.day, from: later) == 15)
        #expect(KeepAwakePolicy.untilDate(hour: 24, minute: 0, now: tenPM, calendar: calendar) == nil)
    }

    /// The cup drains over the session's own span, so it's right after a relaunch.
    @Test func cup_levelAndStream() {
        let timed = KeepAwakeHolder.session(session(.at(t0 + 100, showsClock: false)))
        #expect(KeepAwakePolicy.cupLevel(timed, now: t0 + 25) == 0.75)
        #expect(KeepAwakePolicy.cupLevel(.session(session(.whenTurnedOff)), now: t0) == 1)
        #expect(KeepAwakePolicy.cupLevel(nil, now: t0) == 0)
        #expect(KeepAwakePolicy.isTopped(.rule(.externalDisplay)))
        #expect(KeepAwakePolicy.isTopped(.session(session(.whenAppQuits(bundleID: "a", name: "A")))))
        #expect(!KeepAwakePolicy.isTopped(timed))
    }

    // MARK: Safety

    /// The floor stops a session on battery at or below it, never on power,
    /// never one you started below it; Low Power Mode stops only a session
    /// that was running when it switched on, and only on battery; a desktop
    /// never stops.
    @Test func safety_batteryFloorAndLowPowerMode() {
        var signals = KeepAwakeSignals()
        signals.onPowerAdapter = false
        signals.batteryPercent = 10
        let normal = session(.whenTurnedOff)
        #expect(KeepAwakeSafety.stop(session: normal, signals: signals, floor: 10, stopOnLowPowerMode: true) == .battery(10))
        #expect(KeepAwakeSafety.stop(session: normal, signals: signals, floor: 0, stopOnLowPowerMode: true) == nil)
        var below = normal
        below.startedBelowFloor = true
        #expect(KeepAwakeSafety.stop(session: below, signals: signals, floor: 10, stopOnLowPowerMode: true) == nil)
        signals.onPowerAdapter = true
        #expect(KeepAwakeSafety.stop(session: normal, signals: signals, floor: 10, stopOnLowPowerMode: true) == nil)
        signals.lowPowerMode = true
        #expect(KeepAwakeSafety.stop(session: normal, signals: signals, floor: 10, stopOnLowPowerMode: true) == nil,
                "Low Power Mode on the power adapter drains nothing")
        signals.onPowerAdapter = false
        signals.batteryPercent = 80
        #expect(KeepAwakeSafety.stop(session: normal, signals: signals, floor: 10, stopOnLowPowerMode: true) == .lowPowerMode)
        var startedInLPM = normal
        startedInLPM.startedInLowPowerMode = true
        #expect(KeepAwakeSafety.stop(session: startedInLPM, signals: signals, floor: 10, stopOnLowPowerMode: true) == nil)
        var desktop = KeepAwakeSignals()
        desktop.onPowerAdapter = false
        desktop.batteryPercent = nil
        #expect(KeepAwakeSafety.stop(session: normal, signals: desktop, floor: 10, stopOnLowPowerMode: false) == nil)
    }

    // MARK: Rules

    @Test func rules_holdOnTheirSignalAndCombineWithOr() {
        var signals = KeepAwakeSignals()
        signals.runningBundleIDs = ["com.apple.dt.Xcode"]
        signals.frontmostBundleID = "com.apple.Safari"
        signals.batteryPercent = 80
        let front = KeepAwakeRule.appInFront(bundleID: "com.apple.Safari", name: "Safari")
        let rules = [KeepAwakeRule.externalDisplay, front, xcode]
        #expect(KeepAwakeRules.holding(rules, signals: signals, vetoed: false) == [front, xcode])
        #expect(KeepAwakeRules.holding(rules, signals: signals, vetoed: true).isEmpty)       // low battery / Low Power Mode
        signals.externalDisplays = 1
        #expect(KeepAwakeRules.holding(rules, signals: signals, vetoed: false).first == .externalDisplay)
        #expect(KeepAwakeRules.holds(.powerAdapter, signals: signals))
        signals.onPowerAdapter = false
        #expect(!KeepAwakeRules.holds(.powerAdapter, signals: signals))
    }

    /// Turning Keep Awake off wins over a holding rule until that rule clears;
    /// when it comes back, it holds again.
    @Test func rules_skipUntilTheyClear() {
        var step = KeepAwakeRules.resolve(holding: [xcode], skipped: [xcode])
        #expect(step.rule == nil && step.skipped == [xcode])                  // still skipped while Xcode runs
        step = KeepAwakeRules.resolve(holding: [], skipped: step.skipped)
        #expect(step.skipped.isEmpty)                                         // Xcode quit: the skip is spent
        step = KeepAwakeRules.resolve(holding: [xcode], skipped: step.skipped)
        #expect(step.rule == xcode)                                           // reopened: it holds again
        step = KeepAwakeRules.resolve(holding: [.externalDisplay, xcode], skipped: [xcode])
        #expect(step.rule == .externalDisplay)                                // another rule still holds
    }

    // MARK: Funnel (one apply() pass)

    private func signals(lowPower: Bool = false, battery: Int? = 80, onAdapter: Bool = true, displays: Int = 0) -> KeepAwakeSignals {
        var s = KeepAwakeSignals()
        s.lowPowerMode = lowPower
        s.batteryPercent = battery
        s.onPowerAdapter = onAdapter
        s.externalDisplays = displays
        return s
    }

    private let rulesOn = KeepAwakeFunnel.Settings(rules: [.externalDisplay], rulesEnabled: true, floor: 10, stopOnLowPowerMode: true)

    /// A low battery or Low Power Mode stop used to end the session for good: plug
    /// in, or restart later, and Keep Awake stayed off with no reason shown. It
    /// now waits and comes back by itself; heat still ends it.
    @Test func funnel_batteryStopPausesAndPowerBringsTheSessionBack() {
        let running = KeepAwakeFunnel.State(session: session(.whenTurnedOff))
        let low = KeepAwakeFunnel.step(running, rulesOn, signals: signals(battery: 10, onAdapter: false), now: t0)
        #expect(low.session == nil && low.holder == nil && low.lastStop == .battery(10))
        #expect(low.paused == session(.whenTurnedOff))
        // Still low on battery: it keeps waiting.
        let waiting = KeepAwakeFunnel.step(low, rulesOn, signals: signals(battery: 9, onAdapter: false), now: t0)
        #expect(waiting.session == nil && waiting.paused != nil)
        let charging = KeepAwakeFunnel.step(waiting, rulesOn, signals: signals(battery: 9, onAdapter: true), now: t0)
        #expect(charging.session == session(.whenTurnedOff) && charging.paused == nil && charging.lastStop == nil)
        #expect(charging.holder == .session(session(.whenTurnedOff)))

        let lowPower = KeepAwakeFunnel.step(running, rulesOn, signals: signals(lowPower: true, onAdapter: false), now: t0)
        #expect(lowPower.lastStop == .lowPowerMode && lowPower.paused != nil)
        #expect(KeepAwakeFunnel.step(lowPower, rulesOn, signals: signals(onAdapter: false), now: t0).session != nil)
    }

    @Test func funnel_aPausedSessionEndsWithItsTimeAndHeatNeverPauses() {
        let timed = session(.at(t0.addingTimeInterval(600), showsClock: false))
        let low = KeepAwakeFunnel.step(.init(session: timed), rulesOn, signals: signals(battery: 5, onAdapter: false), now: t0)
        #expect(low.paused == timed)
        let late = KeepAwakeFunnel.step(low, rulesOn, signals: signals(), now: t0.addingTimeInterval(601))
        #expect(late.session == nil && late.paused == nil, "its time ran out while it waited")

        var hot = signals()
        hot.thermalSerious = true
        let stopped = KeepAwakeFunnel.step(.init(session: session(.whenTurnedOff)), rulesOn, signals: hot, now: t0)
        #expect(stopped.lastStop == .thermal && stopped.paused == nil)
        #expect(KeepAwakeText.tile(nil, skipping: nil, lastStop: .battery(10), paused: true, now: t0) == "Paused · battery 10% · resumes on power")
    }

    /// Off wins until the rule's own condition clears; Low Power Mode hiding
    /// the rule for a while is not "cleared" (caffeine-ng #39).
    @Test func funnel_vetoDoesNotSpendASkip() {
        let skippedState = KeepAwakeFunnel.State(skipped: KeepAwakeFunnel.skipsForOff(rulesOn, signals: signals(displays: 1)))
        #expect(skippedState.skipped == [.externalDisplay])
        let duringVeto = KeepAwakeFunnel.step(skippedState, rulesOn, signals: signals(lowPower: true, onAdapter: false, displays: 1), now: t0)
        #expect(duringVeto.holder == nil && duringVeto.skipped == [.externalDisplay])
        let afterVeto = KeepAwakeFunnel.step(duringVeto, rulesOn, signals: signals(displays: 1), now: t0)
        #expect(afterVeto.holder == nil, "the display never went away, so the skip still holds")
        let unplugged = KeepAwakeFunnel.step(afterVeto, rulesOn, signals: signals(), now: t0)
        let replugged = KeepAwakeFunnel.step(unplugged, rulesOn, signals: signals(displays: 1), now: t0)
        #expect(replugged.holder == .rule(.externalDisplay), "cleared and back: the rule fires again")
        // Vetoes still stop rules from holding.
        #expect(KeepAwakeFunnel.step(.init(), rulesOn, signals: signals(lowPower: true, onAdapter: false, displays: 1), now: t0).holder == nil)
        #expect(KeepAwakeFunnel.step(.init(), rulesOn, signals: signals(lowPower: true, displays: 1), now: t0).holder == .rule(.externalDisplay),
                "Low Power Mode on AC doesn't pause rules")
    }

    /// A session started in Low Power Mode survives it, but a later switch
    /// *to* Low Power Mode (off, then on again) still stops it.
    @Test func funnel_lowPowerModeStopsOnEverySwitchToOn() {
        let started = KeepAwakeSession(startedAt: t0, end: .whenTurnedOff, startedInLowPowerMode: true)
        var state = KeepAwakeFunnel.State(session: started)
        state = KeepAwakeFunnel.step(state, rulesOn, signals: signals(lowPower: true, onAdapter: false), now: t0)
        #expect(state.session != nil)
        state = KeepAwakeFunnel.step(state, rulesOn, signals: signals(), now: t0)
        state = KeepAwakeFunnel.step(state, rulesOn, signals: signals(lowPower: true, onAdapter: false), now: t0)
        #expect(state.session == nil && state.lastStop == .lowPowerMode)
    }

    /// Started below the battery floor: the floor stays off for the whole
    /// session, even after a short charge (KeepingYouAwake's override).
    @Test func funnel_belowFloorOverrideLastsTheSession() {
        let started = KeepAwakeSession(startedAt: t0, end: .whenTurnedOff, startedBelowFloor: true)
        var state = KeepAwakeFunnel.State(session: started)
        state = KeepAwakeFunnel.step(state, rulesOn, signals: signals(battery: 30, onAdapter: true), now: t0)
        state = KeepAwakeFunnel.step(state, rulesOn, signals: signals(battery: 8, onAdapter: false), now: t0)
        #expect(state.session != nil)
    }

    /// "Stopped · Xcode quit" is about the last session; once a rule has held,
    /// it mustn't come back when the rule clears hours later.
    @Test func funnel_ruleHoldingClearsAnOldStopReason() {
        var state = KeepAwakeFunnel.State(lastStop: .appQuit("Xcode"))
        state = KeepAwakeFunnel.step(state, rulesOn, signals: signals(displays: 1), now: t0)
        state = KeepAwakeFunnel.step(state, rulesOn, signals: signals(), now: t0)
        #expect(state.holder == nil && state.lastStop == nil)
    }

    // MARK: AI agents

    /// Only a turn in progress counts: an agent sitting at the prompt must
    /// not keep the Mac awake all night, and a dead or reused pid never counts.
    @Test func agents_claudeCountsOnlyALiveBusySession() {
        let start = "Fri Oct 23 11:21:49 2026"
        let live = KeepAwakeAgents.parseProcStart(start)
        #expect(live != nil)
        #expect(KeepAwakeAgents.claudeWorking(status: "busy", pidDomain: "darwin", procStart: start, liveStart: live))
        #expect(!KeepAwakeAgents.claudeWorking(status: "busy", pidDomain: "darwin", procStart: start, liveStart: nil), "dead pid")
        #expect(!KeepAwakeAgents.claudeWorking(status: "busy", pidDomain: "darwin", procStart: start,
                                               liveStart: live?.addingTimeInterval(60)), "pid reused by another process")
        for status in ["idle", "waiting", "shell", nil] {
            #expect(!KeepAwakeAgents.claudeWorking(status: status, pidDomain: "darwin", procStart: start, liveStart: live))
        }
        #expect(!KeepAwakeAgents.claudeWorking(status: "busy", pidDomain: "vm", procStart: start, liveStart: live), "not this Mac's pid")
        #expect(KeepAwakeAgents.claudeWorking(status: "busy", pidDomain: nil, procStart: nil, liveStart: live), "older files: alive is enough")
        // ps-style padding ("Oct  3") and UTC.
        let padded = KeepAwakeAgents.parseProcStart("Sat Oct  3 08:05:00 2026")
        #expect(padded == ISO8601DateFormatter().date(from: "2026-10-03T08:05:00Z"))
    }

    @Test func agents_codexTurnIsOpenUntilItCompletesOrAborts() throws {
        let started = #"{"type":"event_msg","payload":{"type":"task_started"}}"#
        let done = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
        let aborted = #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#
        #expect(KeepAwakeAgents.codexTurnOpen(tail: done + "\n" + started))
        #expect(!KeepAwakeAgents.codexTurnOpen(tail: started + "\n" + done))
        #expect(!KeepAwakeAgents.codexTurnOpen(tail: started + "\n" + aborted))
        #expect(!KeepAwakeAgents.codexTurnOpen(tail: ""))
        // A turn longer than the scan has no marker in reach: it stays open only
        // while Codex is still writing, so a long turn doesn't let the Mac sleep.
        let long = String(repeating: "x", count: 64)
        #expect(KeepAwakeAgents.codexLongTurnOpen(tail: long, scanned: 64, sinceWrite: 5))
        #expect(!KeepAwakeAgents.codexLongTurnOpen(tail: long, scanned: 64, sinceWrite: 10_000))
        #expect(!KeepAwakeAgents.codexLongTurnOpen(tail: long, scanned: 65, sinceWrite: 5))   // a short new file
        #expect(!KeepAwakeAgents.codexLongTurnOpen(tail: long + done, scanned: 64, sinceWrite: 5))

        // A Codex turn that writes >64 KB of tool output after `task_started`
        // must still be recognized as open by `AgentScan.tailWithTurnMarker`.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("rollout-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let bigOutput = String(repeating: #"{"type":"tool_output","data":"x"}"# + "\n", count: 4000) // ~136 KB
        try Data((started + "\n" + bigOutput).utf8).write(to: tmp)
        let scannedTail = AgentScan.tailWithTurnMarker(of: tmp)
        #expect(scannedTail != nil)
        #expect(KeepAwakeAgents.codexTurnOpen(tail: scannedTail ?? ""))
    }

    /// When `.agentsWorking` and a display-keeping rule (e.g. `.externalDisplay`)
    /// hold at the same time, the display-keeping rule must win even if
    /// `.agentsWorking` appears earlier in the rules list.
    @Test func agents_displayKeepingRuleWinsOverAgentsWorkingRegardlessOfOrder() {
        let settings = KeepAwakeFunnel.Settings(
            rules: [.agentsWorking, .externalDisplay],
            rulesEnabled: true,
            floor: 10,
            stopOnLowPowerMode: true
        )
        var both = signals(displays: 1)
        both.workingAgents = ["Claude Code"]
        let step = KeepAwakeFunnel.step(.init(), settings, signals: both, now: t0)
        #expect(step.holder == .rule(.externalDisplay))
        let plan = KeepAwakePolicy.plan(holder: step.holder, signals: both, keepDisplayOn: true, disk: false, acSystem: false, now: t0)
        #expect(plan.types.contains(KeepAwakePolicy.display))
    }

    /// The grace bridges the short gaps between turns, then lets go.
    @Test func agents_graceThenRelease() {
        let seen = ["Codex": t0 - 119, "Claude Code": t0 - 121]
        #expect(KeepAwakeAgents.working(lastSeen: seen, now: t0) == ["Codex"])
    }

    /// The rule follows the agents; it holds the Mac awake but not the screen,
    /// off skips it until they stop, and the battery floor still vetoes it.
    @Test func agents_ruleHoldsIdleSleepOnly() {
        let settings = KeepAwakeFunnel.Settings(rules: [.agentsWorking], rulesEnabled: true, floor: 10, stopOnLowPowerMode: true)
        var working = signals()
        working.workingAgents = ["Claude Code"]
        #expect(KeepAwakeFunnel.step(.init(), settings, signals: working, now: t0).holder == .rule(.agentsWorking))
        #expect(KeepAwakeFunnel.step(.init(), settings, signals: signals(), now: t0).holder == nil)
        var low = working
        low.batteryPercent = 5
        low.onPowerAdapter = false
        #expect(KeepAwakeFunnel.step(.init(), settings, signals: low, now: t0).holder == nil)
        let off = KeepAwakeFunnel.State(skipped: KeepAwakeFunnel.skipsForOff(settings, signals: working))
        #expect(KeepAwakeFunnel.step(off, settings, signals: working, now: t0).holder == nil)
        let plan = KeepAwakePolicy.plan(holder: .rule(.agentsWorking), signals: working, keepDisplayOn: true,
                                        disk: false, acSystem: false, now: t0)
        #expect(plan.types == [KeepAwakePolicy.idle] && plan.name == "Loki Keep Awake: AI agent working")
        #expect(KeepAwakeText.tile(.rule(.agentsWorking), skipping: nil, lastStop: nil, now: t0, agents: ["Claude Code"])
                == "Claude Code is working")
        #expect(KeepAwakeText.agentWords(["Claude Code", "Codex"]) == "Claude Code and Codex are working")
        #expect(KeepAwakeText.tile(nil, skipping: .agentsWorking, lastStop: nil, now: t0) == "Off · skipping AI agents")
    }

    // MARK: Text

    @Test func sleepBlockersReportOnlyActiveSleepHolds() {
        func assertion(_ type: String, name: String, reason: String? = nil) -> [String: Any] {
            var values: [String: Any] = ["AssertType": type, "AssertLevel": kIOPMAssertionLevelOn,
                                         "AssertName": name, "Process Name": "Video Player"]
            values["HumanReadableReason"] = reason
            return values
        }
        let input: [Int32: [Any]] = [
            20: [assertion("NoDisplaySleepAssertion", name: "video", reason: "Playing a video"),
                 assertion(KeepAwakePolicy.display, name: "video", reason: "Playing a video"),
                 assertion("UserIsActive", name: "Keyboard"),
                 assertion(KeepAwakePolicy.disk, name: "Disk"),
                 ["AssertType": KeepAwakePolicy.idle, "AssertLevel": 0], "malformed"],
            30: [["AssertType": "NoIdleSleepAssertion", "AssertLevel": kIOPMAssertionLevelOn]],
            40: [assertion(KeepAwakePolicy.system, name: "Loki session")],
        ]
        let blockers = SleepBlocker.decode(input, ownPID: 40, processName: { _ in nil })
        #expect(blockers.map(\.owner) == ["Loki", "PID 30", "Video Player"])
        #expect(blockers.map(\.kind) == [.system, .idle, .display])
        #expect(blockers.map(\.reason) == ["Loki session", nil, "Playing a video"])
        #expect(blockers.filter(\.isLoki).count == 1)
        #expect(SleepBlocker.decode([:], ownPID: 40, processName: { _ in nil }).isEmpty)
    }

    @Test func sleepBlockerSummaryNamesServicesAndListsOwnersOncePerEffect() {
        let blockers: [SleepBlocker] = [
            .init(pid: 11, owner: "Video Player", kind: .display, reason: "Playback", isLoki: false),
            .init(pid: 11, owner: "Video Player", kind: .display, reason: "Full screen", isLoki: false),
            .init(pid: 11, owner: "Video Player", kind: .idle, reason: nil, isLoki: false),
            .init(pid: 12, owner: "powerd", kind: .idle, reason: nil, isLoki: false),
            .init(pid: 13, owner: "runningboardd", kind: .idle, reason: nil, isLoki: false),
            .init(pid: 14, owner: "Loki", kind: .idle, reason: nil, isLoki: true),
        ]
        #expect(SleepBlocker.displayOwners(for: .display, in: blockers) == ["Video Player"])
        #expect(SleepBlocker.displayOwners(for: .idle, in: blockers) == [
            "Video Player", "macOS power management", "macOS app management", "Loki (Keep Awake)"
        ])
        #expect(SleepBlocker.displayOwners(for: .system, in: blockers).isEmpty)
    }

    @Test func text_everySurfaceSaysTheSameThing() {
        let now = t0
        #expect(KeepAwakeText.tile(nil, skipping: nil, lastStop: nil, now: now) == "Keep Awake is off")
        #expect(KeepAwakeText.tile(nil, skipping: nil, lastStop: .battery(10), now: now) == "Stopped · battery 10%")
        #expect(KeepAwakeText.tile(nil, skipping: nil, lastStop: .appQuit("Xcode"), now: now) == "Stopped · Xcode quit")
        #expect(KeepAwakeText.tile(nil, skipping: xcode, lastStop: nil, now: now) == "Off · skipping Xcode")
        #expect(KeepAwakeText.tile(.session(session(.whenTurnedOff)), skipping: nil, lastStop: nil, now: now) == "Until you turn it off")
        #expect(KeepAwakeText.tile(.session(session(.at(t0 + 3900, showsClock: false))), skipping: nil, lastStop: nil, now: now) == "1h 05m left")
        #expect(KeepAwakeText.tile(.session(session(.at(t0 + 60, showsClock: true))), skipping: nil, lastStop: nil, now: now, clock: clock) == "Until 5:30 PM")
        #expect(KeepAwakeText.tile(.session(session(.whenAppQuits(bundleID: "x", name: "Xcode"))), skipping: nil, lastStop: nil, now: now) == "While Xcode runs")
        #expect(KeepAwakeText.tile(.rule(.externalDisplay), skipping: nil, lastStop: nil, now: now) == "External display")
        #expect(KeepAwakeText.sidebar(nil, now: now) == "Off")
        #expect(KeepAwakeText.sidebar(.rule(xcode), now: now) == "On · auto")
        #expect(KeepAwakeText.sidebar(.session(session(.at(t0 + 3900, showsClock: false))), now: now) == "On · 1h 05m")
        #expect(KeepAwakeText.length(15 * 60) == "15 min" && KeepAwakeText.length(3600) == "1 hr"
                && KeepAwakeText.length(5400) == "1 hr 30 min")
        // Content style: no em dashes, no "Caffeinate".
        let all = [KeepAwakeText.tile(nil, skipping: xcode, lastStop: .lowPowerMode, now: now),
                   KeepAwakeText.assertionName(.rule(xcode)), KeepAwakeText.ruleTitle(.powerAdapter)]
        #expect(all.allSatisfy { !$0.contains("—") && !$0.contains("Caffeinate") })
    }

    /// ⌥K is a hidden gesture: the pill must say what it did, and the length
    /// menu must say which length is running (not just the default).
    @Test func text_feedbackPillAndLengthMenu() {
        #expect(KeepAwakeText.feedback(nil) == "Keep Awake off")
        #expect(KeepAwakeText.feedback(.session(session(.whenTurnedOff))) == "Keep Awake on")
        #expect(KeepAwakeText.feedback(.session(session(.at(t0 + 3600, showsClock: false)))) == "Keep Awake on · 1 hr")
        #expect(KeepAwakeText.feedback(.session(session(.at(t0 + 60, showsClock: true))), clock: clock) == "Keep Awake on · until 5:30 PM")
        #expect(KeepAwakeText.lengthTitle(nil) == "Until you turn it off" && KeepAwakeText.lengthTitle(1800) == "30 min")
        let hour = session(.at(t0 + 3600, showsClock: false))
        #expect(KeepAwakeMenu.isRunning(3600, in: hour) && !KeepAwakeMenu.isRunning(1800, in: hour))
        #expect(!KeepAwakeMenu.isRunning(nil, in: hour) && KeepAwakeMenu.isRunning(nil, in: session(.whenTurnedOff)))
        #expect(!KeepAwakeMenu.isRunning(3600, in: session(.at(t0 + 3600, showsClock: true))), "an until-time isn't a length")
    }

    /// The menu bar cup is never empty while on (it would read as off) and
    /// changes in quarter steps only, so it isn't redrawn every second.
    @Test func menuBarCup_stepsInQuarters() {
        #expect(KeepAwakeStatusItem.step(level: 0.9, isOn: false) == 0)
        #expect(KeepAwakeStatusItem.step(level: 0.02, isOn: true) == 1)
        #expect(KeepAwakeStatusItem.step(level: 0.5, isOn: true) == 2)
        #expect(KeepAwakeStatusItem.step(level: 1, isOn: true) == 4)
    }

    // MARK: URL

    /// A bad link changes nothing, so a web page can't stop a running session.
    @Test func url_parsesVerbsAndRejectsJunk() throws {
        func parse(_ s: String) -> KeepAwakeURL.Command? { KeepAwakeURL.parse(URL(string: s)!, now: t0) }
        #expect(parse("loki://keep-awake/on") == .on(nil))
        #expect(parse("loki://keep-awake/on?minutes=30") == .on(.at(t0 + 1800, showsClock: false)))
        #expect(parse("loki://keep-awake/on?hours=2") == .on(.at(t0 + 7200, showsClock: false)))
        #expect(parse("loki://keep-awake/on?app=com.apple.dt.Xcode") == .on(.whenAppQuits(bundleID: "com.apple.dt.Xcode", name: "com.apple.dt.Xcode")))
        #expect(parse("loki://keep-awake/off") == .off)
        #expect(parse("loki://keep-awake/toggle") == .toggle)
        if case .on(.at(_, let showsClock))? = parse("loki://keep-awake/on?until=17:30") { #expect(showsClock) } else { Issue.record("until") }
        for junk in ["loki://keep-awake/on?minutes=0", "loki://keep-awake/on?minutes=-5", "loki://keep-awake/on?minutes=abc",
                     "loki://keep-awake/on?minutes=10&hours=1", "loki://keep-awake/on?colour=red", "loki://keep-awake/explode",
                     "loki://writing/on", "https://keep-awake/on", "loki://keep-awake/off?minutes=5", "loki://keep-awake/on?until=25:00",
                     "loki://keep-awake/on?app=../../evil", "loki://keep-awake/on?minutes=99999999"] {
            #expect(parse(junk) == nil, "\(junk)")
        }
    }

    // MARK: Signals

    @Test func signals_readBatteryAndDisplays() {
        let battery: [String: Any] = [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: 25, kIOPSMaxCapacityKey: 100]
        let onAC = KeepAwakeSignals.battery(descriptions: [battery], providing: kIOPMACPowerKey)
        #expect(onAC.percent == 25 && onAC.onPowerAdapter)
        let onBattery = KeepAwakeSignals.battery(descriptions: [battery], providing: kIOPMBatteryPowerKey)
        #expect(!onBattery.onPowerAdapter)
        #expect(KeepAwakeSignals.battery(descriptions: [], providing: kIOPMACPowerKey).percent == nil)   // a desktop
        #expect(KeepAwakeSignals.externalDisplayCount([true, false, false]) == 2)
        #expect(KeepAwakeSignals.externalDisplayCount([true]) == 0)
    }

    /// Closed-lid mode sets `disableLidSleep` on the plan whenever a session or
    /// rule (including `.agentsWorking`) holds, and thermal pressure stops the
    /// session, vetoes rules, and clears `disableLidSleep` so a closed-lid Mac
    /// in a bag never overheats.
    @Test func lidClosed_andThermalStopProtectTheMac() {
        var sig = signals()
        sig.workingAgents = ["Claude Code"]

        let agentPlan = KeepAwakePolicy.plan(
            holder: .rule(.agentsWorking),
            signals: sig,
            keepDisplayOn: true,
            disk: false,
            acSystem: false,
            allowLidClosed: true,
            now: t0
        )
        #expect(agentPlan.disableLidSleep)
        #expect(agentPlan.types == [KeepAwakePolicy.idle])

        let offPlan = KeepAwakePolicy.plan(
            holder: nil,
            signals: sig,
            keepDisplayOn: true,
            disk: false,
            acSystem: false,
            allowLidClosed: true,
            now: t0
        )
        #expect(!offPlan.disableLidSleep)

        // Thermal serious/critical stops a running session and vetoes rules:
        sig.thermalSerious = true
        let running = KeepAwakeFunnel.State(session: session(.whenTurnedOff))
        let stopped = KeepAwakeFunnel.step(running, rulesOn, signals: sig, now: t0)
        #expect(stopped.session == nil)
        #expect(stopped.holder == nil)
        #expect(stopped.lastStop == .thermal)
        #expect(KeepAwakeText.tile(nil, skipping: nil, lastStop: .thermal, now: t0) == "Stopped · Mac running hot")

        let hotPlan = KeepAwakePolicy.plan(
            holder: .session(session(.whenTurnedOff)),
            signals: sig,
            keepDisplayOn: true,
            disk: false,
            acSystem: false,
            allowLidClosed: true,
            now: t0
        )
        #expect(!hotPlan.disableLidSleep)
        #expect(LidSleepController.sudoersRule.contains("/usr/bin/pmset -a disablesleep 0"))
        #expect(LidSleepController.sudoersRule.contains("/usr/bin/pmset -a disablesleep 1"))
    }

    /// ISSUE-028: a running session never reads "0 min".
    @Test func length_neverShowsZeroMinutes() {
        #expect(KeepAwakeText.length(18) == "1 min")
    }
}

extension KeepAwakeModelTests {
    @Test(arguments: [("2026-03-07T14:01:00Z", "2026-03-08T13:00:00Z"),
                      ("2026-10-31T13:01:00Z", "2026-11-01T14:00:00Z")])
    func tomorrowAtNineFollowsTheLocalClockAcrossBothDaylightSavingTransitions(start: String, end: String) throws {
        let formatter = ISO8601DateFormatter()
        let now = try #require(formatter.date(from: start))
        let expected = try #require(formatter.date(from: end))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(KeepAwakePolicy.untilDate(hour: 9, minute: 0, now: now, calendar: calendar) == expected)
    }
}
