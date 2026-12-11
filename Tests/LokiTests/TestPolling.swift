/// Waits for `condition`, counting this test's own polls instead of wall time.
/// Most suites share the main actor and some hold it for most of a second, so a
/// wall-clock deadline can run out while the test is only waiting for its turn.
/// `polls` × `interval` is the budget of turns, not a time limit.
@MainActor
func waitUntil(polls: Int = 500, every interval: Duration = .milliseconds(20), _ condition: () -> Bool) async {
    var count = 0
    while !condition() && count < polls {
        try? await Task.sleep(for: interval)
        count += 1
    }
}
