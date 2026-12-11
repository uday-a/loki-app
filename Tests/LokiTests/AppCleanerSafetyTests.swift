import Foundation
import os
import Testing
@testable import Loki

@MainActor
struct AppCleanerSafetyTests {
    /// Reset is a preferences/state reset, not an uninstall of user databases,
    /// shared containers, login data, or background agents.
    @Test func resetPreservesUserDataAndOnlyCountsWhatItWillMove() {
        let allowed: Set<ResidualCategory> = [.caches, .preferences, .savedState]
        let items = ResidualCategory.allCases.map {
            ResidualItem(url: URL(fileURLWithPath: "/tmp/loki-fixture/\($0.rawValue)"), category: $0, bytes: 100)
        }
        let app = ScannedApp(id: "com.example.fixture", name: "Fixture", version: "1", bundleURL: nil, residuals: items)
        for category in ResidualCategory.allCases {
            #expect(category.isResettable == allowed.contains(category))
        }
        #expect(app.resetStateBytes == 300, "the confirmation must count only the reset allowlist")
    }

    @Test func resetSendsOnlyPreferencesCachesAndStateToTrashAndKeepsTheRest() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-reset-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("cache.json")
        let items = ResidualCategory.allCases.map {
            ResidualItem(url: dir.appendingPathComponent($0.rawValue), category: $0, bytes: 100)
        }
        let app = ScannedApp(id: "com.example.fixture", name: "Fixture", version: "1", bundleURL: nil, residuals: items)
        try JSONEncoder().encode([app]).write(to: cache)
        let service = AppCleanerService(scanOnLaunch: false, watchFileSystem: false, cacheURL: cache)
        service.quitAppsForCleanup = { _ in true }
        let allowed: Set<ResidualCategory> = [.caches, .preferences, .savedState]
        service.trashOnDisk = { app in
            let selected = app.residuals.filter(\.isSelected)
            #expect(Set(selected.map(\.category)) == allowed, "the actual Reset action must use the allowlist")
            return (selected.count, selected.reduce(0) { $0 + $1.bytes }, app.residuals.filter { !$0.isSelected }, [], nil)
        }
        let result = try await service.resetAppState(for: app.id)
        #expect(result.trashedCount == 3 && result.trashedBytes == 300)
        let kept = Set(ResidualCategory.allCases).subtracting(allowed)
        #expect(Set(service.apps.first?.residuals.map(\.category) ?? []) == kept)

        // Verify persistence too: a relaunch must not forget the remaining user data.
        var persisted = false
        for _ in 0..<200 {
            let saved = try JSONDecoder().decode([ScannedApp].self, from: Data(contentsOf: cache))
            if Set(saved.first?.residuals.map(\.category) ?? []) == kept { persisted = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(persisted)
    }

    @Test func refusingToQuitAbortsCleanupWithoutMovingAnyFiles() async {
        let service = isolatedService()
        service.quitAppsForCleanup = { _ in false }
        service.trashOnDisk = { app in
            Issue.record("cleanup touched disk while the target app was still running")
            return (0, 0, app.residuals, [], nil)
        }
        let app = fixture()
        let result = await service.trashItems(for: app)
        #expect(result.trashedCount == 0 && result.trashedBytes == 0)
        #expect(result.remainingResiduals.map(\.url) == app.residuals.map(\.url))
        #expect(service.trashErrorMessage?.contains("Quit Fixture") == true)
    }

    @Test func aCacheRemovedWhileTheAppQuitsDoesNotCountAsMovedToTrash() async throws {
        let files = FileManager.default
        let folder = files.homeDirectoryForCurrentUser.appendingPathComponent(".loki-cleanup-count-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }

        let cache = folder.appendingPathComponent("cache.bin")
        try Data(count: 4_096).write(to: cache)
        let item = ResidualItem(url: cache, category: .caches, bytes: 4_096)
        let app = ScannedApp(id: "com.example.fixture", name: "Fixture", version: "1", bundleURL: nil, residuals: [item])
        let service = isolatedService()
        service.quitAppsForCleanup = { _ in
            do {
                try files.removeItem(at: cache)
                return true
            } catch {
                Issue.record("Unable to simulate the fixture removing its cache while quitting")
                return false
            }
        }

        let result = await service.trashItems(for: app)

        #expect(result.trashedCount == 0 && result.trashedBytes == 0)
        #expect(result.remainingResiduals.isEmpty, "An already absent cache should disappear from the inventory")
    }

    @Test func anAlreadyOpenConfirmationCannotAdoptAReplacementFromARescan() async throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent("loki-confirmation-test-\(UUID().uuidString)")
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("cache.bin")
        let original = dir.appendingPathComponent("original.bin")
        let scanCache = dir.appendingPathComponent("scan.json")
        try Data("original".utf8).write(to: cache)
        let confirmed = ScannedApp(id: "com.example.fixture", name: "Fixture", version: "1", bundleURL: nil,
                                   residuals: [ResidualItem(url: cache, category: .caches, bytes: 8)])
        try JSONEncoder().encode([confirmed]).write(to: scanCache)
        let service = AppCleanerService(scanOnLaunch: false, watchFileSystem: false, cacheURL: scanCache)

        try files.moveItem(at: cache, to: original)
        let replacement = Data("replacement".utf8)
        try replacement.write(to: cache)
        var rescanned = confirmed
        rescanned.residuals = [ResidualItem(url: cache, category: .caches, bytes: Int64(replacement.count))]
        try JSONEncoder().encode([rescanned]).write(to: scanCache)
        service.loadCache()
        #expect(service.apps.first?.residuals.first?.id == rescanned.residuals.first?.id)
        service.quitAppsForCleanup = { _ in
            Issue.record("The stale confirmation must be rejected before requesting quit")
            return false
        }

        let result = try await service.purgeCaches(for: confirmed.id, expectedApp: confirmed)

        #expect(result.trashedCount == 0 && result.trashedBytes == 0)
        #expect(service.trashErrorMessage?.contains("changed since the scan") == true)
        #expect(try Data(contentsOf: cache) == replacement)
        #expect(try Data(contentsOf: original) == Data("original".utf8))
    }

    @Test func theTrashWorkerRechecksAReplacementCreatedWhileQuitting() async throws {
        let files = FileManager.default
        let dir = files.homeDirectoryForCurrentUser.appendingPathComponent(".loki-cleanup-swap-\(UUID().uuidString)")
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("cache.bin")
        let original = dir.appendingPathComponent("original.bin")
        let replacement = Data("replacement".utf8)
        try Data("original".utf8).write(to: cache)
        let app = ScannedApp(id: "com.example.fixture", name: "Fixture", version: "1", bundleURL: nil,
                             residuals: [ResidualItem(url: cache, category: .caches, bytes: 8)])
        let service = isolatedService()
        service.quitAppsForCleanup = { _ in
            do {
                try files.moveItem(at: cache, to: original)
                try replacement.write(to: cache)
                return true
            } catch {
                Issue.record("Unable to swap the disposable cache")
                return false
            }
        }
        service.trashOnDisk = { app in
            AppCleanerService.trashItemsOnDisk(for: app) { _ in
                Issue.record("A replacement created while quitting must never reach the file mover")
            }
        }

        let result = await service.trashItems(for: app)

        #expect(result.trashedCount == 0 && result.trashedBytes == 0)
        #expect(result.remainingResiduals.map(\.url) == [cache])
        #expect(service.trashErrorMessage?.contains("changed since the scan") == true)
        #expect(try Data(contentsOf: cache) == replacement)
    }

    @Test nonisolated func homebrewDrainsStderrBeforeWaitingForExit() throws {
        let process = Process()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf 'fixture error\\n' >&2; exec /usr/bin/head -c 200000 /dev/zero >&2"]
        process.standardError = stderr
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let watchdog = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: watchdog)
        defer { watchdog.cancel() }

        let (status, text) = AppCleanerService.waitForExitAndCaptureStderr(process: process, pipe: stderr)

        #expect(status == 0, "the child must finish normally without the watchdog")
        #expect(text.hasPrefix("fixture error\n"))
        #expect(text.utf8.count == 64 * 1024, "retain the diagnostic prefix without buffering the entire stream")
    }

    /// Accepting a quit request does not mean the app has closed: a save dialog
    /// or a cancelled quit must leave every file in place.
    @Test func cleanupWaitsForActualExitAndNeverEscalatesToForceQuit() async {
        var waits = 0
        let refused = await AppCleanerService.quitForCleanup(requestTermination: { false }, hasTerminated: { false },
                                                             wait: { waits += 1 }, attempts: 3)
        #expect(!refused && waits == 0)
        let stillOpen = await AppCleanerService.quitForCleanup(requestTermination: { true }, hasTerminated: { false },
                                                               wait: { waits += 1 }, attempts: 3)
        #expect(!stillOpen && waits == 3)
        waits = 0
        let closed = await AppCleanerService.quitForCleanup(requestTermination: { true }, hasTerminated: { waits == 2 },
                                                            wait: { waits += 1 }, attempts: 3)
        #expect(closed && waits == 2)
    }

    /// Trash fallbacks can wait on Finder or an administrator dialog. The main
    /// actor must remain free to redraw and handle cancellation while they wait.
    @Test func diskAndProcessWorkRunsAwayFromTheMainThread() async {
        let service = isolatedService()
        service.quitAppsForCleanup = { _ in true }
        service.trashOnDisk = { app in
            #expect(!Thread.isMainThread, "synchronous disk work and subprocess waits must not freeze the UI")
            return (0, 0, app.residuals, [], nil)
        }
        _ = await service.trashItems(for: fixture())
    }

    @Test func aSuspendedCleanupBlocksOverlapAndSurvivesAReorderedScan() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-cleanup-race-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("cache.json")
        let first = fixture()
        let other = ScannedApp(id: "com.example.other", name: "Other", version: "1", bundleURL: nil,
                               residuals: [ResidualItem(url: dir.appendingPathComponent("other-data"), category: .applicationSupport, bytes: 200)])
        try JSONEncoder().encode([first, other]).write(to: cache)
        let service = AppCleanerService(scanOnLaunch: false, watchFileSystem: false, cacheURL: cache)
        var resumeQuit: CheckedContinuation<Bool, Never>?
        service.quitAppsForCleanup = { _ in await withCheckedContinuation { resumeQuit = $0 } }
        let jobs = OSAllocatedUnfairLock(initialState: 0)
        service.trashOnDisk = { app in
            jobs.withLock { $0 += 1 }
            let selected = app.residuals.filter(\.isSelected)
            return (selected.count, selected.reduce(0) { $0 + $1.bytes }, app.residuals.filter { !$0.isSelected }, [], nil)
        }
        let cleanup = Task { try await service.purgeCaches(for: first.id) }
        for _ in 0..<200 where resumeQuit == nil { try await Task.sleep(for: .milliseconds(5)) }
        let quit = try #require(resumeQuit)
        #expect(service.isTrashing)
        let overlap = try await service.uninstallApp(for: other.id)
        #expect(overlap.trashedCount == 0)

        // A scan replaces/reorders the list and discovers another path while
        // cleanup is awaiting the user's app. Only the original cache may move.
        var rescanned = first
        rescanned.residuals.append(ResidualItem(url: dir.appendingPathComponent("new-cache"), category: .caches, bytes: 300))
        try JSONEncoder().encode([other, rescanned]).write(to: cache)
        service.loadCache()
        quit.resume(returning: true)
        let result = try await cleanup.value
        #expect(result.trashedCount == 1 && result.trashedBytes == 100)
        #expect(jobs.withLock { $0 } == 1)
        #expect(!service.isTrashing)
        #expect(service.apps.map(\.id) == [other.id, first.id])
        #expect(service.apps[0].residuals.map(\.url) == other.residuals.map(\.url))
        #expect(service.apps[1].residuals.map(\.url) == [dir.appendingPathComponent("new-cache")])

        var persisted = false
        for _ in 0..<200 {
            let saved = try JSONDecoder().decode([ScannedApp].self, from: Data(contentsOf: cache))
            if saved.last?.residuals.count == 1 { persisted = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(persisted)
    }

    private func isolatedService() -> AppCleanerService {
        AppCleanerService(scanOnLaunch: false, watchFileSystem: false,
                          cacheURL: FileManager.default.temporaryDirectory.appendingPathComponent("loki-unused-cache-\(UUID().uuidString).json"))
    }

    private func fixture() -> ScannedApp {
        ScannedApp(id: "com.example.fixture", name: "Fixture", version: "1", bundleURL: nil,
                   residuals: [ResidualItem(url: URL(fileURLWithPath: "/tmp/loki-fixture/cache"), category: .caches, bytes: 100)])
    }
}
