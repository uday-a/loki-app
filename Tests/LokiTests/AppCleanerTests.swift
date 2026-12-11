import Foundation
import Testing
@testable import Loki

@MainActor
struct AppCleanerTests {

    @Test(arguments: [false, true])
    func validLaunchAgentsRemainInstalledWhenTheirFirstArgumentIsNotAPath(explicitProgram: Bool) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".plist")
        defer { try? FileManager.default.removeItem(at: url) }
        var plist: [String: Any] = ["Label": "org.example.worker", "ProgramArguments": ["true"]]
        if explicitProgram {
            plist["Program"] = "/usr/bin/true"
            plist["ProgramArguments"] = ["worker display name", "--quiet"]
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: url)
        #expect(!AppCleanerProtection.isBrokenLaunchAgent(at: url))
    }

    @Test func protectedBundleIdentifiers_blocksAppleAndSensors() {
        // Apple system bundles
        #expect(AppCleanerProtection.isProtectedBundleId("com.apple.finder"))
        #expect(AppCleanerProtection.isProtectedBundleId("com.apple.Safari"))
        #expect(AppCleanerProtection.isProtectedBundleId("com.apple.SystemSettings"))
        #expect(AppCleanerProtection.isProtectedBundleId("com.apple.dock"))

        // Security / MDM agents
        #expect(AppCleanerProtection.isProtectedBundleId("com.crowdstrike.falcon"))
        #expect(AppCleanerProtection.isProtectedBundleId("com.sentinelone.sentineld"))
        #expect(AppCleanerProtection.isProtectedBundleId("com.jamf.management"))
        #expect(AppCleanerProtection.isProtectedBundleId("com.kandji.agent"))

        // Loki itself
        #expect(AppCleanerProtection.isProtectedBundleId("com.uday.loki"))
        #expect(AppCleanerProtection.isProtectedBundleId("com.uday.GemmaWriter"))

        // Developer toolchains and build tools must never be treated as deleted apps
        #expect(AppCleanerProtection.isProtectedBundleId("org.swift.swiftpm"))
        #expect(AppCleanerProtection.isProtectedBundleId("swiftpm-testing-helper"))
        #expect(AppCleanerProtection.isProtectedBundleId("com.apple.dt.xcode"))

        // Legitimate third-party apps should NOT be protected
        #expect(!AppCleanerProtection.isProtectedBundleId("com.spotify.client"))
        #expect(!AppCleanerProtection.isProtectedBundleId("com.tinyspeck.slackmacgap"))
        #expect(!AppCleanerProtection.isProtectedBundleId("org.videolan.vlc"))
    }

    @Test func protectedPaths_blocksSystemAndCredentials() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        // System root and binaries
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: "/System/Library/CoreServices")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: "/usr/bin/bash")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: "/sbin/launchd")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: "/private/var/log")))

        // User root and top-level directories
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home)))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Application Support")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Caches")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Preferences")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Containers")))

        // Developer credentials and keys
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/.ssh/id_ed25519")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/.aws/credentials")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/.git/config")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/.gnupg/pubring.kbx")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Application Support/1Password")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Application Support/Docker Desktop")))

        // macOS Sequoia bugs & Vision runtime
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Caches/com.apple.Settings.cache")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Caches/com.apple.controlcenter")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Caches/com.apple.e5rt.e5bundlecache")))

        // Standard user app residue SHOULD be allowed
        let appResidual = URL(fileURLWithPath: home + "/Library/Application Support/com.example.testapp")
        #expect(!AppCleanerProtection.isProtectedPath(appResidual))
    }

    @Test func candidateLocations_resolvesStandardResidualLocations() {
        let tempHome = URL(fileURLWithPath: "/Users/mockuser", isDirectory: true)
        let candidates = AppCleanerProtection.candidateLocations(
            forBundleId: "com.example.mockapp",
            name: "MockApp",
            homeDir: tempHome
        )

        let paths = Set(candidates.map { $0.url.path })
        #expect(paths.contains("/Users/mockuser/Library/Application Support/com.example.mockapp"))
        #expect(paths.contains("/Users/mockuser/Library/Application Support/MockApp"))
        #expect(paths.contains("/Users/mockuser/Library/Caches/com.example.mockapp"))
        #expect(paths.contains("/Users/mockuser/Library/Preferences/com.example.mockapp.plist"))
        #expect(paths.contains("/Users/mockuser/Library/Containers/com.example.mockapp"))
        #expect(paths.contains("/Users/mockuser/Library/Group Containers/com.example.mockapp"))
        #expect(paths.contains("/Users/mockuser/Library/Group Containers/group.com.example.mockapp"))
        #expect(paths.contains("/Users/mockuser/Library/Saved Application State/com.example.mockapp.savedState"))
        #expect(paths.contains("/Users/mockuser/Library/Saved Application State/MockApp.savedState"))
        #expect(paths.contains("/Users/mockuser/Library/WebKit/com.example.mockapp"))
        #expect(paths.contains("/Users/mockuser/Library/Logs/com.example.mockapp"))
        #expect(paths.contains("/Users/mockuser/Library/LaunchAgents/com.example.mockapp.plist"))
    }

    @Test func byteFormatting_formatsAccurately() {
        let zero = AppCleanerProtection.formatBytes(0)
        #expect(zero.contains("0") || zero.contains("Zero"))

        let oneMB = AppCleanerProtection.formatBytes(1_048_576)
        #expect(oneMB.contains("1") && oneMB.contains("MB"))

        let oneGB = AppCleanerProtection.formatBytes(1_073_741_824)
        #expect(oneGB.contains("1") && oneGB.contains("GB"))
    }

    @Test func calculateSize_measuresFilesAndDirectoriesAccurately() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("loki-cleaner-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // Create 2 files with known sizes
        let file1 = tempDir.appendingPathComponent("file1.dat")
        let file2 = tempDir.appendingPathComponent("file2.dat")
        let data1 = Data(repeating: 0x41, count: 1024)
        let data2 = Data(repeating: 0x42, count: 2048)
        try data1.write(to: file1)
        try data2.write(to: file2)

        let (size, count) = AppCleanerService.calculateSize(of: tempDir)
        #expect(count == 2)
        #expect(size >= 3072)
    }

    @Test func service_selectionAndFiltering() {
        let dummyItem1 = ResidualItem(url: URL(fileURLWithPath: "/tmp/mock1"), category: .applicationSupport, bytes: 500, isSelected: true)
        let dummyItem2 = ResidualItem(url: URL(fileURLWithPath: "/tmp/mock2"), category: .caches, bytes: 1000, isSelected: true)

        let dummyApp = ScannedApp(
            id: "com.test.dummy",
            name: "DummyApp",
            version: "1.0",
            bundleURL: URL(fileURLWithPath: "/Applications/DummyApp.app"),
            residuals: [dummyItem1, dummyItem2]
        )

        #expect(dummyApp.totalBytes == 1500)
        #expect(dummyApp.selectedBytes == 1500)
        #expect(dummyApp.selectedCount == 2)

        let service = AppCleanerService(scanOnLaunch: false)
        // Inject app into service state for testing
        if let bundleURL = dummyApp.bundleURL {
            service.inspectApp(at: bundleURL)
        }

        service.searchQuery = "Dummy"
        #expect(service.searchQuery == "Dummy")
    }

    @Test func orphanedApp_creationAndFilterModes() {
        let leftoverItem = ResidualItem(url: URL(fileURLWithPath: "/tmp/oldapp/caches"), category: .caches, bytes: 2048, isSelected: true)
        let orphanedApp = ScannedApp(
            id: "com.oldvendor.oldapp",
            name: "OldApp",
            version: "Deleted",
            bundleURL: nil,
            kind: .orphaned,
            residuals: [leftoverItem]
        )

        #expect(orphanedApp.isOrphaned == true)
        #expect(orphanedApp.bundleURL == nil)
        #expect(orphanedApp.totalBytes == 2048)
        #expect(AppCleanerProtection.displayName(forIdentifier: "com.oldvendor.oldapp") == "oldapp")
    }

    @Test func batchSelectionAndCheckmarks() {
        let service = AppCleanerService(scanOnLaunch: false)
        service.toggleAppCheck("com.test.app1")
        #expect(service.checkedAppIds.contains("com.test.app1"))
        #expect(service.checkedCount == 0) // No actual ScannedApp in list yet

        service.toggleAppCheck("com.test.app1")
        #expect(!service.checkedAppIds.contains("com.test.app1"))

        service.checkedAppIds.insert("com.test.app2")
        service.uncheckAll()
        #expect(service.checkedAppIds.isEmpty)
    }

    @Test func launchAgentSafetyChecks() {
        // Non-plist should be ignored
        let textFile = URL(fileURLWithPath: "/tmp/notaplist.txt")
        AppCleanerProtection.unloadLaunchAgent(at: textFile)

        // Protected LaunchAgents path check
        let launchAgentsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        #expect(AppCleanerProtection.isProtectedPath(launchAgentsDir))
    }

    @Test func brokenLaunchAgent_detectsMissingExecutable() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("loki-agent-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let plistURL = tempDir.appendingPathComponent("com.broken.daemon.plist")
        let plistDict: [String: Any] = [
            "Label": "com.broken.daemon",
            "ProgramArguments": ["/Applications/NonExistentDeletedApp.app/Contents/MacOS/daemon"]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        try plistData.write(to: plistURL)

        #expect(AppCleanerProtection.isBrokenLaunchAgent(at: plistURL) == true)

        let validPlistURL = tempDir.appendingPathComponent("com.valid.daemon.plist")
        let validDict: [String: Any] = [
            "Label": "com.valid.daemon",
            "ProgramArguments": ["/bin/sh", "-c", "echo hello"]
        ]
        let validData = try PropertyListSerialization.data(fromPropertyList: validDict, format: .xml, options: 0)
        try validData.write(to: validPlistURL)

        #expect(AppCleanerProtection.isBrokenLaunchAgent(at: validPlistURL) == false)
    }

    @Test func appArchitecture_ranksAndSortOrder() {
        #expect(AppArchitecture.appleSilicon.rank == 0)
        #expect(AppArchitecture.universal.rank == 1)
        #expect(AppArchitecture.intel.rank == 2)
        #expect(AppArchitecture.unknown.rank == 3)

        #expect(AppSortOrder.allCases.count == 4)
        #expect(AppSortOrder.size.rawValue == "Size")
        #expect(AppSortOrder.name.rawValue == "Name")
        #expect(AppSortOrder.architecture.rawValue == "Architecture")
        #expect(AppSortOrder.recent.rawValue == "Recent")
    }

    @Test func scannedApp_metadataAndLaunchAgentDetection() {
        let launchAgentItem = ResidualItem(
            url: URL(fileURLWithPath: "/Users/test/Library/LaunchAgents/com.test.agent.plist"),
            category: .launchAgents,
            bytes: 512
        )
        let appWithAgent = ScannedApp(
            id: "com.test.agent",
            name: "AgentApp",
            version: "1.0",
            bundleURL: URL(fileURLWithPath: "/Applications/Safari.app"),
            kind: .installed,
            residuals: [launchAgentItem]
        )

        #expect(appWithAgent.hasLaunchAgent == true)
        #expect(appWithAgent.launchAgentItem?.category == .launchAgents)
        #expect(appWithAgent.lastModifiedDate != nil)
        #expect(!appWithAgent.lastModifiedFormatted.isEmpty)

        let appWithoutAgent = ScannedApp(
            id: "com.test.noagent",
            name: "NoAgentApp",
            version: "1.0",
            bundleURL: nil,
            kind: .installed,
            residuals: []
        )
        #expect(appWithoutAgent.hasLaunchAgent == false)
        #expect(appWithoutAgent.lastModifiedFormatted == "Unknown")
    }

    @Test func service_processLifecycleAndTelemetry() {
        let service = AppCleanerService.shared
        let currentApp = ScannedApp(
            id: Bundle.main.bundleIdentifier ?? "com.apple.dt.xcode",
            name: "CurrentApp",
            version: "1.0",
            bundleURL: Bundle.main.bundleURL,
            kind: .installed
        )

        // Telemetry should return non-nil if PID exists, or nil safely
        let telemetry = service.liveProcessTelemetry(for: currentApp)
        if currentApp.runningPID != nil {
            #expect(telemetry != nil)
        }

        // Terminating non-existent app returns false safely
        let fakeApp = ScannedApp(id: "com.nonexistent.fakeapp.\(UUID().uuidString)", name: "Fake", version: "0", bundleURL: nil)
        #expect(service.terminateApp(for: fakeApp.id, force: false) == false)
    }

    @Test func cache_encodingAndLossyDecodingRoundTrip() throws {
        let residual = ResidualItem(
            url: URL(fileURLWithPath: "/Users/test/Library/Caches/com.test.app"),
            category: .caches,
            bytes: 1024 * 1024,
            itemCount: 42,
            isSelected: true
        )
        let app = ScannedApp(
            id: "com.test.app",
            name: "Test App",
            version: "2.1.0",
            bundleURL: URL(fileURLWithPath: "/Applications/TestApp.app"),
            kind: .installed,
            residuals: [residual]
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode([app])

        let decoded = AppCleanerService.decodeApps(from: data)
        #expect(decoded.count == 1)
        #expect(decoded.first?.id == "com.test.app")
        #expect(decoded.first?.name == "Test App")
        #expect(decoded.first?.residuals.count == 1)
        #expect(decoded.first?.residuals.first?.category == .caches)
        #expect(decoded.first?.residuals.first?.bytes == Int64(1024 * 1024))

        // Lossy decoding: array with 1 valid app and 1 corrupt element
        let malformedJSON = """
        [
            {"id": "com.test.good", "name": "Good App", "version": "1.0", "bundleURL": null, "kind": "Installed", "residuals": []},
            {"id": 12345, "invalid": true}
        ]
        """.data(using: .utf8)!

        let lossyDecoded = AppCleanerService.decodeApps(from: malformedJSON)
        #expect(lossyDecoded.count == 1)
        #expect(lossyDecoded.first?.id == "com.test.good")
    }

    @Test func calculateSize_ignoresSymlinksAndContainerManagerMetadata() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("loki-container-skeleton-\(UUID().uuidString)", isDirectory: true)
        let dataDir = tempDir.appendingPathComponent("Data", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // Create macOS containermanagerd skeleton metadata files and a symlink
        let metaPlist = tempDir.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        let cfEncoding = dataDir.appendingPathComponent(".CFUserTextEncoding")
        try Data(repeating: 0x30, count: 4096).write(to: metaPlist)
        try Data("0x8000100:0x0".utf8).write(to: cfEncoding)
        let desktopLink = dataDir.appendingPathComponent("Desktop")
        try fm.createSymbolicLink(at: desktopLink, withDestinationURL: URL(fileURLWithPath: "/Users/Shared"))

        // An empty container skeleton with only metadata + symlinks must measure as 0 bytes
        let (emptyBytes, emptyCount) = AppCleanerService.calculateSize(of: tempDir)
        #expect(emptyBytes == 0)
        #expect(emptyCount == 0)

        // Adding a real user payload file inside Data/Library/Caches should be measured
        let cacheDir = dataDir.appendingPathComponent("Library/Caches", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let payload = cacheDir.appendingPathComponent("cache.db")
        try Data(repeating: 0x55, count: 2048).write(to: payload)

        let (realBytes, realCount) = AppCleanerService.calculateSize(of: tempDir)
        #expect(realCount == 1)
        #expect(realBytes >= 2048)
    }

    @Test func candidateLocations_discoversTeamIdPrefixedGroupContainers() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("loki-home-\(UUID().uuidString)", isDirectory: true)
        let groupContainers = tempHome.appendingPathComponent("Library/Group Containers", isDirectory: true)
        let teamGroup = groupContainers.appendingPathComponent("6HB5Y2QTA3.com.hp.SmartMac", isDirectory: true)
        try fm.createDirectory(at: teamGroup, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempHome) }

        let candidates = AppCleanerProtection.candidateLocations(
            forBundleId: "com.hp.SmartMac",
            name: "HP",
            homeDir: tempHome
        )
        let paths = Set(candidates.map { $0.url.resolvingSymlinksInPath().path })
        #expect(paths.contains(teamGroup.resolvingSymlinksInPath().path))
    }

    @Test func homebrewPackage_modelsAndFiltering() {
        #expect(AppManagerTab.allCases.contains(.homebrew))
        #expect(AppFleetFilter.allCases.contains(.homebrew))
        #expect(HomebrewFilter.allCases.count == 4)

        let caskItem = HomebrewPackageItem(
            id: "cask:homebrew-app",
            name: "homebrew-app",
            version: "1.2.0",
            kind: .cask,
            pathURL: URL(fileURLWithPath: "/opt/homebrew/Caskroom/homebrew-app"),
            linkedAppURL: URL(fileURLWithPath: "/Applications/Homebrew.app"),
            bytes: 12_582_912,
            installedOnRequest: true
        )
        #expect(caskItem.badgeLabel == "Cask")
        #expect(caskItem.displayAppName == "Homebrew")

        let directUniqueDep = HomebrewDependencyLink(
            name: "libgit2",
            version: "1.8.1",
            isDirect: true,
            bytes: 4_194_304,
            pathURL: URL(fileURLWithPath: "/opt/homebrew/Cellar/libgit2"),
            sharedByPrimaryNames: []
        )
        let transitiveSharedDep = HomebrewDependencyLink(
            name: "ca-certificates",
            version: "2025-09-01",
            isDirect: false,
            bytes: 262_144,
            pathURL: URL(fileURLWithPath: "/opt/homebrew/Cellar/ca-certificates"),
            sharedByPrimaryNames: ["awscli", "glab"]
        )

        let formulaItem = HomebrewPackageItem(
            id: "formula:gh",
            name: "gh",
            version: "2.58.0",
            kind: .formula,
            pathURL: URL(fileURLWithPath: "/opt/homebrew/Cellar/gh"),
            bytes: 41_943_040,
            installedOnRequest: true,
            dependencies: [directUniqueDep, transitiveSharedDep]
        )
        #expect(formulaItem.badgeLabel == "Formula")
        #expect(formulaItem.displayAppName == nil)
        #expect(formulaItem.isPrimary == true)
        #expect(formulaItem.directDependencies.count == 1)
        #expect(formulaItem.transitiveDependencies.count == 1)
        #expect(formulaItem.uniqueDependenciesBytes == 4_194_304)
        #expect(formulaItem.sharedDependenciesBytes == 262_144)
        #expect(formulaItem.totalClosureBytes == 41_943_040 + 4_194_304 + 262_144)

        let depItem = HomebrewPackageItem(
            id: "formula:ca-certificates",
            name: "ca-certificates",
            version: "2025-09-01",
            kind: .formula,
            pathURL: URL(fileURLWithPath: "/opt/homebrew/Cellar/ca-certificates"),
            bytes: 262_144,
            installedOnRequest: false,
            requiredByPrimaryNames: []
        )
        #expect(depItem.badgeLabel == "Dependency")
        #expect(depItem.isPrimary == false)
        #expect(depItem.isOrphanedDependency == true)
    }

    /// ISSUE-023: only system and security tools are off limits; ordinary apps
    /// whose ID or folder merely resembles a protected word must stay cleanable.
    @Test func protection_doesNotBlockLookalikeApps() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(!AppCleanerProtection.isProtectedBundleId("com.github.GitHubClient"))
        #expect(!AppCleanerProtection.isProtectedBundleId("com.sidetree.applemusicconverter"))
        #expect(AppCleanerProtection.isProtectedBundleId("group.com.apple.notes"))
        #expect(!AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Application Support/Obsidian/Knowledge Vault cache")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Application Support/Knowledge")))
        #expect(AppCleanerProtection.isProtectedPath(URL(fileURLWithPath: home + "/Library/Developer/Xcode/DerivedData")))
    }
}

extension AppCleanerTests {
    @Test(.enabled(if: geteuid() != 0))
    func permissionDeniedCannotClassifyAnInstalledAgentAsBroken() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let restricted = root.appendingPathComponent("restricted")
        try fm.createDirectory(at: restricted, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restricted.path)
            try? fm.removeItem(at: root)
        }
        let program = restricted.appendingPathComponent("worker")
        try Data("fixture".utf8).write(to: program)
        let job = root.appendingPathComponent("worker.plist")
        try PropertyListSerialization.data(fromPropertyList: ["Program": program.path], format: .binary, options: 0).write(to: job)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: restricted.path)
        try #require(access(program.path, F_OK) == -1 && errno == EACCES)
        #expect(!AppCleanerProtection.isBrokenLaunchAgent(at: job))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restricted.path)
        #expect(!AppCleanerProtection.isBrokenLaunchAgent(at: job))
        try fm.removeItem(at: program)
        #expect(AppCleanerProtection.isBrokenLaunchAgent(at: job))
    }
}
