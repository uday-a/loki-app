import Foundation

/// UserDefaults suites for tests, stored as plists in a temp folder. A plain
/// suite name lands in ~/Library/Preferences, where cfprefsd keeps an emptied
/// file even after `removePersistentDomain`; runs left hundreds behind and
/// App Manager listed ~1,100 of them as leftovers of removed apps.
enum TestDefaults {
    private static let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loki-test-defaults", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// The preferences domain for `suite`: an absolute path, so never ~/Library/Preferences.
    static func domain(_ suite: String) -> String {
        folder.appendingPathComponent(suite).path
    }

    static func make(_ suite: String) -> UserDefaults {
        UserDefaults(suiteName: domain(suite))!
    }
}
