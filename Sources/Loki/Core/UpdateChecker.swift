import AppKit
import Sparkle

/// App updates through Sparkle. Only builds made with an update key
/// (`SUPublicEDKey`, set by `build_app.sh` from `SPARKLE_PUBLIC_KEY`) ever
/// check: local builds have none and never contact the update feed. Automatic
/// checks are on by default (`SUEnableAutomaticChecks` in Info.plist) until the
/// user turns them off in Settings, and send nothing but the request for the
/// feed (no system profile). A found update also downloads and installs on its
/// own by default (`SUAutomaticallyUpdate`), with its own switch.
@MainActor @Observable
final class UpdateChecker: NSObject, SPUStandardUserDriverDelegate, SPUUpdaterDelegate {
    static let shared = UpdateChecker()

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?

    /// This build can update itself.
    private(set) var isAvailable = false
    /// Sparkle is idle, so "Check now" can start a check.
    private(set) var canCheck = false
    /// The newer version a check on its own found: shown in the sidebar and the
    /// menu until it is installed, skipped or put off.
    private(set) var availableVersion: String?
    /// That version is already downloaded: it installs when Loki quits, or now
    /// through `update()`.
    private(set) var isReadyToInstall = false
    @ObservationIgnored private var installNow: (() -> Void)?
    /// Found updates download on their own and install when Loki next quits.
    var installsAutomatically = false {
        didSet {
            guard let updater = controller?.updater,
                  updater.automaticallyDownloadsUpdates != installsAutomatically else { return }
            updater.automaticallyDownloadsUpdates = installsAutomatically
        }
    }
    var checksAutomatically = false {
        // Write only real changes: storing the starting value would save a choice
        // the user never made.
        didSet {
            guard let updater = controller?.updater,
                  updater.automaticallyChecksForUpdates != checksAutomatically else { return }
            updater.automaticallyChecksForUpdates = checksAutomatically
        }
    }

    func start() {
        guard controller == nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty,
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        isAvailable = true
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        installsAutomatically = controller.updater.automaticallyDownloadsUpdates
        canCheck = controller.updater.canCheckForUpdates
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates) { updater, _ in
            Task { @MainActor in UpdateChecker.shared.canCheck = updater.canCheckForUpdates }
        }
    }

    func checkNow() {
        controller?.checkForUpdates(nil)
    }

    /// The sidebar, menu bar panel and menu act on a found update: install the
    /// downloaded one and reopen Loki, or bring up Sparkle's update window.
    func update() {
        if let installNow { installNow() } else { checkNow() }
    }

    // A menu bar app: an update found by a check on its own never opens a window
    // over the user's work. The sidebar and the menu say it is there, and
    // `checkNow()` from either brings up Sparkle's update window.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool { false }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        let version = update.displayVersionString
        MainActor.assumeIsolated { UpdateChecker.shared.availableVersion = version }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            // A downloaded update outlives the session that fetched it.
            if !UpdateChecker.shared.isReadyToInstall { UpdateChecker.shared.availableVersion = nil }
        }
    }

    // An update downloaded on its own. Loki rarely quits, so it offers "Restart to
    // update" instead of waiting; quitting installs it either way.
    nonisolated func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        // Sparkle calls its delegate and this handler on the main thread.
        nonisolated(unsafe) let install = immediateInstallHandler
        MainActor.assumeIsolated {
            UpdateChecker.shared.availableVersion = version
            UpdateChecker.shared.installNow = install
            UpdateChecker.shared.isReadyToInstall = true
        }
        return true
    }
}
