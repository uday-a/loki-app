import AppKit
import Sparkle

/// App updates through Sparkle. Only builds made with an update key
/// (`SUPublicEDKey`, set by `build_app.sh` from `SPARKLE_PUBLIC_KEY`) ever
/// check: local builds have none and never contact the update feed. Sparkle
/// asks on the second launch before it checks on its own, and sends nothing
/// but the request for the feed (no system profile).
@MainActor @Observable
final class UpdateChecker: NSObject, SPUStandardUserDriverDelegate {
    static let shared = UpdateChecker()

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?

    /// This build can update itself.
    private(set) var isAvailable = false
    /// Sparkle is idle, so "Check now" can start a check.
    private(set) var canCheck = false
    var checksAutomatically = false {
        // Write only real changes: storing the starting value would save a choice
        // and stop Sparkle from asking the user on the second launch.
        didSet {
            guard checksAutomatically != oldValue else { return }
            controller?.updater.automaticallyChecksForUpdates = checksAutomatically
        }
    }

    func start() {
        guard controller == nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty,
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        self.controller = controller
        isAvailable = true
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        canCheck = controller.updater.canCheckForUpdates
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates) { updater, _ in
            Task { @MainActor in UpdateChecker.shared.canCheck = updater.canCheckForUpdates }
        }
    }

    func checkNow() {
        controller?.checkForUpdates(nil)
    }

    // A menu bar app: show a found update without pulling focus from the
    // user's work; Sparkle surfaces it when Loki is next opened.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
}
