import Foundation
import Testing
@testable import Loki

/// Crash reports leave the Mac, so they must not carry the macOS user name,
/// which is in every path under the home folder.
struct CrashReporterTests {
    @Test func homeFolder_isMaskedInPlainAndJSONEscapedPaths() {
        let home = NSHomeDirectory()
        let plain = "\(home)/Applications/Loki.app/Contents/MacOS/Loki"
        let escaped = #"{"procPath":""# + home.replacingOccurrences(of: "/", with: "\\/") + #"\/Downloads\/Loki.app"}"#
        #expect(CrashReporter.hidingHomeFolder(plain) == "~/Applications/Loki.app/Contents/MacOS/Loki")
        #expect(CrashReporter.hidingHomeFolder(escaped) == #"{"procPath":"~\/Downloads\/Loki.app"}"#)
        #expect(!CrashReporter.hidingHomeFolder(plain + escaped).contains(home.split(separator: "/").last!))
    }

    /// Paths outside the home folder (an app in /Applications) say nothing
    /// about the user and must stay readable.
    @Test func pathsOutsideHome_areUnchanged() {
        let path = "/Applications/Loki.app/Contents/MacOS/Loki"
        #expect(CrashReporter.hidingHomeFolder(path) == path)
    }
}

/// "Report a problem" opens a public issue form: it may carry the version,
/// macOS and Mac model, never anything that names the person.
@MainActor struct ReportProblemTests {
    @Test func link_carriesVersionAndMacOnly() throws {
        let url = try #require(SettingsView.reportProblemURL(version: "1.2.0", build: "120", os: "Version 15.1", mac: "Mac14,2"))
        let body = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "body" }?.value)
        #expect(url.host == "github.com" && url.path == "/uday-a/loki-app/issues/new")
        #expect(body.hasSuffix("Loki 1.2.0 (120) · macOS Version 15.1 · Mac14,2"))
        // The real one, from this Mac: no user name in what gets filled in.
        let real = SettingsView.reportProblemURL().flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first?.value } ?? ""
        #expect(real.contains("Loki ") && !real.contains(NSUserName()) && !real.contains(NSHomeDirectory()))
    }
}
