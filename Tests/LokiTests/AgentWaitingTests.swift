import Foundation
import Testing
@testable import Loki

/// "Needs you" pulls the user back to a terminal: a false badge trains them to
/// ignore it, a missed one leaves an agent stalled on a question for hours.
struct AgentWaitingTests {
    private let live = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func claudeWaitingNeedsTheSameLiveProcess() {
        #expect(KeepAwakeAgents.claudeWaiting(status: "waiting", pidDomain: nil, procStart: nil, liveStart: live))
        // A crashed session leaves its file behind: no live process, no badge.
        #expect(!KeepAwakeAgents.claudeWaiting(status: "waiting", pidDomain: nil, procStart: nil, liveStart: nil))
        // Busy or idle is not waiting on you.
        #expect(!KeepAwakeAgents.claudeWaiting(status: "busy", pidDomain: nil, procStart: nil, liveStart: live))
        #expect(!KeepAwakeAgents.claudeWaiting(status: "idle", pidDomain: nil, procStart: nil, liveStart: live))
        // A reused pid (different start time) never counts.
        #expect(!KeepAwakeAgents.claudeWaiting(status: "waiting", pidDomain: "darwin",
                                               procStart: "Fri Oct 23 11:21:49 2026", liveStart: live))
    }

    @Test func codexWaitsOnlyWhileTheRequestIsTheLastThing() {
        let open = #"{"type":"task_started"}"#
        let request = #"{"type":"exec_approval_request"}"#
        #expect(KeepAwakeAgents.codexWaiting(tail: open + "\n" + request))
        // Approved: the command ran after the request.
        #expect(!KeepAwakeAgents.codexWaiting(tail: open + "\n" + request + "\n" + #"{"type":"exec_command_begin"}"#))
        // The turn ended: nothing to answer.
        #expect(!KeepAwakeAgents.codexWaiting(tail: open + "\n" + request + "\n" + #"{"type":"task_complete"}"#))
        // An open turn with no request is working, not waiting.
        #expect(!KeepAwakeAgents.codexWaiting(tail: open))
        // A request from an earlier, finished turn doesn't carry over.
        #expect(!KeepAwakeAgents.codexWaiting(tail: request + "\n" + #"{"type":"task_complete"}"# + "\n" + open))
    }

    @Test func waitingWordsAreShortAndPlain() {
        #expect(KeepAwakeText.waitingWords([]) == nil)
        #expect(KeepAwakeText.waitingWords(["Claude Code"]) == "Claude Code needs you")
        #expect(KeepAwakeText.waitingWords(["Claude Code", "Codex"]) == "Claude Code and Codex need you")
        #expect(KeepAwakeText.waitingWords(["A", "B", "C"]) == "3 AI agents need you")
    }
}
