import Foundation
import os

extension Process {
    /// Starts the tool and waits for it to end. False when it could not start
    /// (logged): waiting on a process that never started raises an exception.
    @discardableResult
    func runToExit() -> Bool {
        do {
            try run()
        } catch {
            Logger(subsystem: "com.uday.loki", category: "process")
                .error("could not start \(self.executableURL?.lastPathComponent ?? "tool", privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
        waitUntilExit()
        return true
    }
}
