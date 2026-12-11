import Foundation
import Darwin
import Testing
@testable import Loki

@MainActor
struct DiskAnalyzerTests {

    @Test(arguments: ["/Volumes/../System/Volumes/Data", "/Volumes/../dev/disk7", "/Volumes/..", "Volumes/External"])
    func anAmbiguousMountIsNeverOfferedForEjectionEvenWhenHardwareFlagsDisagree(path: String) {
        for local in [true, false] {
            #expect(!DiskHealthAndEjectService.shouldIncludeVolume(path: path, isInternal: nil, isEjectable: true,
                                                                  isRemovable: true, isLocal: local))
        }
    }

    @Test func storageCategory_properties() {
        for cat in StorageCategory.allCases {
            #expect(!cat.rawValue.isEmpty)
            #expect(!cat.symbolName.isEmpty)
        }
    }

    @Test func developerArtifacts_metadata() {
        for type in DeveloperArtifactType.allCases {
            #expect(!type.rawValue.isEmpty)
            #expect(!type.symbolName.isEmpty)
            #expect(!type.description.isEmpty)
        }
    }

    @Test func diskNode_pathAndCategory() {
        let node = DiskNode(
            url: URL(fileURLWithPath: "/tmp/mockproject/node_modules"),
            bytes: 52_428_800, // 50 MB
            isDirectory: true,
            category: .developer,
            childCount: 150
        )

        #expect(node.name == "node_modules")
        #expect(node.bytes == 52_428_800)
        #expect(node.isDirectory == true)
        #expect(node.category == .developer)
        #expect(node.childCount == 150)
        #expect(!node.formattedSize.isEmpty)
    }

    @Test func service_volumeStatsAndPurgeSelection() {
        let service = DiskAnalyzerService(scanOnLaunch: false)
        service.refreshVolumeStats()
        #expect(service.totalVolumeBytes > 0)
        #expect(service.freeVolumeBytes > 0)
        #expect(service.usedVolumeBytes > 0)

        let item1 = DeveloperPurgeItem(type: .derivedData, url: URL(fileURLWithPath: "/tmp/DerivedData"), bytes: 1000, isSelected: true)
        let item2 = DeveloperPurgeItem(type: .nodeModules, url: URL(fileURLWithPath: "/tmp/node_modules"), bytes: 2000, isSelected: false)

        #expect(item1.isSelected == true)
        #expect(item2.isSelected == false)

        service.selectAllDeveloperCaches(true)
        #expect(service.selectedCategoryFilter == nil)
        service.selectedCategoryFilter = .developer
        #expect(service.selectedCategoryFilter == .developer)
        service.selectedCategoryFilter = nil
        #expect(service.selectedCategoryFilter == nil)
    }

    @Test func service_statfsVolumeStats() {
        let (total, free) = DiskAnalyzerService.readVolumeStatsWithStatfs()
        #expect(total > 0)
        #expect(free >= 0)
        #expect(total >= free)
    }

    @Test func service_initialEstimatedSectorsNotEmpty() {
        let sectors = DiskAnalyzerService.estimateStorageSectors(total: 500_000_000_000, free: 200_000_000_000)
        #expect(!sectors.isEmpty)
        let totalPct = sectors.reduce(0.0) { $0 + $1.percentage }
        #expect(abs(totalPct - 1.0) < 0.05)
    }

    @Test func blockerSignalRequiresSameMountedVolumeProcessAndOpenFile() {
        let mount = VolumeMountIdentity(mountPoint: "/Volumes/Fixture", source: "/dev/disk9s1", fsid0: 7, fsid1: 11,
                                        volumeUUID: "fixture-volume-a")
        let volume = ExternalVolumeInfo(
            id: "/Volumes/Fixture", url: URL(fileURLWithPath: "/Volumes/Fixture"), name: "Fixture",
            totalBytes: 10, freeBytes: 5, isEjectable: true, isExternal: true, isDiskImage: true,
            bsdName: "disk9s1", mountIdentity: mount
        )
        let identity = ListenerProcessIdentity(pid: 42, userID: geteuid(), startSeconds: 100, startMicroseconds: 12)
        let file = VolumeFileIdentity(device: 9, inode: 1234, generation: 8)
        let blocker = VolumeBlockerProcess(
            pid: 42, name: "Fixture helper", openFilePath: "/Volumes/Fixture/open.txt",
            bundleIdentifier: nil, iconURL: nil, processIdentity: identity, openFileIdentity: file
        )
        let resource = DiskHealthAndEjectService.BlockingResource(path: blocker.openFilePath!, identity: file)
        #expect(DiskHealthAndEjectService.canTerminateBlocker(
            expected: blocker, currentIdentity: identity, currentResource: resource,
            expectedVolume: volume, currentVolume: mount
        ))

        let replacementIdentity = ListenerProcessIdentity(pid: 42, userID: geteuid(), startSeconds: 101, startMicroseconds: 0)
        #expect(!DiskHealthAndEjectService.canTerminateBlocker(
            expected: blocker, currentIdentity: replacementIdentity, currentResource: resource,
            expectedVolume: volume, currentVolume: mount
        ))
        #expect(!DiskHealthAndEjectService.canTerminateBlocker(
            expected: blocker, currentIdentity: identity,
            currentResource: DiskHealthAndEjectService.BlockingResource(path: "/Volumes/Fixture/other.txt", identity: file),
            expectedVolume: volume, currentVolume: mount
        ))
        #expect(!DiskHealthAndEjectService.canTerminateBlocker(
            expected: blocker, currentIdentity: identity,
            currentResource: DiskHealthAndEjectService.BlockingResource(
                path: blocker.openFilePath!, identity: VolumeFileIdentity(device: 9, inode: 1235, generation: 8)
            ), expectedVolume: volume, currentVolume: mount
        ))
        #expect(!DiskHealthAndEjectService.canTerminateBlocker(
            expected: blocker, currentIdentity: nil, currentResource: nil,
            expectedVolume: volume, currentVolume: mount
        ))
        #expect(!DiskHealthAndEjectService.canTerminateBlocker(
            expected: blocker, currentIdentity: identity, currentResource: resource, expectedVolume: volume,
            currentVolume: VolumeMountIdentity(mountPoint: mount.mountPoint, source: mount.source, fsid0: 99, fsid1: 11,
                                               volumeUUID: mount.volumeUUID)
        ))
        #expect(!DiskHealthAndEjectService.matchesCurrentMount(
            volume, current: VolumeMountIdentity(mountPoint: "/Volumes/Fixture/nested", source: mount.source,
                                                 fsid0: mount.fsid0, fsid1: mount.fsid1, volumeUUID: mount.volumeUUID)
        ))
        #expect(!DiskHealthAndEjectService.matchesCurrentMount(
            volume, current: VolumeMountIdentity(mountPoint: mount.mountPoint, source: mount.source,
                                                 fsid0: mount.fsid0, fsid1: mount.fsid1, volumeUUID: "fixture-volume-b")
        ))
        #expect(!DiskHealthAndEjectService.canTerminateBlocker(
            expected: VolumeBlockerProcess(pid: 42, name: "Fixture helper", openFilePath: nil,
                                           bundleIdentifier: nil, iconURL: nil),
            currentIdentity: identity, currentResource: resource, expectedVolume: volume, currentVolume: mount
        ))

        for pid: Int32 in [0, 1, getpid()] {
            let invalidIdentity = ListenerProcessIdentity(pid: pid, userID: geteuid(), startSeconds: 100, startMicroseconds: 12)
            let invalidBlocker = VolumeBlockerProcess(
                pid: pid, name: "Fixture helper", openFilePath: "/Volumes/Fixture/open.txt",
                bundleIdentifier: nil, iconURL: nil, processIdentity: invalidIdentity, openFileIdentity: file
            )
            #expect(!DiskHealthAndEjectService.canTerminateBlocker(
                expected: invalidBlocker, currentIdentity: invalidIdentity, currentResource: resource,
                expectedVolume: volume, currentVolume: mount
            ), "system and self PIDs cannot be signaled even when every captured identity matches")
        }

        let otherUser: uid_t = geteuid() == 0 ? 1 : 0
        let foreignIdentity = ListenerProcessIdentity(pid: 42, userID: otherUser, startSeconds: 100, startMicroseconds: 12)
        let foreignBlocker = VolumeBlockerProcess(
            pid: 42, name: "Other user's helper", openFilePath: "/Volumes/Fixture/open.txt",
            bundleIdentifier: nil, iconURL: nil, processIdentity: foreignIdentity, openFileIdentity: file
        )
        #expect(!DiskHealthAndEjectService.canTerminateBlocker(
            expected: foreignBlocker, currentIdentity: foreignIdentity, currentResource: resource,
            expectedVolume: volume, currentVolume: mount
        ), "blocker signals are limited to processes owned by the current user")
    }

    @Test func scannedVolumeIdentityMatchesDispatchTimeIdentity() {
        for volume in DiskHealthAndEjectService.scanExternalVolumes() {
            #expect(volume.mountIdentity == DiskHealthAndEjectService.currentMountIdentity(at: volume.url.path))
        }
    }

    @Test func service_cachedSummaryAvailableWithoutStartingAnalysis() {
        let service = DiskAnalyzerService(scanOnLaunch: false)
        #expect(!service.sectors.isEmpty)
        #expect(!service.currentDirectoryNodes.isEmpty)
        #expect(!service.isScanning)
        #expect(!service.isScanningLargeFiles)
        #expect(!service.isScanningDeepClean)
        #expect(service.sizingNodeIds.isEmpty)
    }

    /// The Space Lens menu ignores the throw, so a refused move must still tell the user.
    @Test func service_trashNodeFailureIsReported() async throws {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".loki-trash-test-\(UUID().uuidString)", isDirectory: true)
        let locked = root.appendingPathComponent("locked", isDirectory: true)
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        let file = locked.appendingPathComponent("big.bin")
        try Data(count: 16).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fm.removeItem(at: root)
        }

        let service = DiskAnalyzerService(scanOnLaunch: false)
        service.feedbackMessage = nil
        let node = DiskNode(url: file, bytes: 16, isDirectory: false, category: .documents)
        await #expect(throws: (any Error).self) { try await service.trashNode(node) }
        #expect(fm.fileExists(atPath: file.path))
        #expect(service.feedbackMessage?.isEmpty == false)
    }

    @Test func service_scanDirectoryChildrenImmediate() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let nodes = DiskAnalyzerService.scanDirectoryChildren(url: home)
        #expect(!nodes.isEmpty)
    }

    @Test func diskSubtab_metadata() {
        for tab in DiskSubtab.allCases {
            #expect(!tab.rawValue.isEmpty)
            #expect(!tab.symbolName.isEmpty)
        }
        #expect(DiskSubtab.allCases.count == 4)
    }

    @Test func largeFileKind_detection() {
        #expect(LargeFileKind.kind(for: URL(fileURLWithPath: "/tmp/test.dmg")) == .diskImage)
        #expect(LargeFileKind.kind(for: URL(fileURLWithPath: "/tmp/test.iso")) == .diskImage)
        #expect(LargeFileKind.kind(for: URL(fileURLWithPath: "/tmp/test.zip")) == .archive)
        #expect(LargeFileKind.kind(for: URL(fileURLWithPath: "/tmp/test.tar.gz")) == .archive)
        #expect(LargeFileKind.kind(for: URL(fileURLWithPath: "/tmp/video.mp4")) == .media)
        #expect(LargeFileKind.kind(for: URL(fileURLWithPath: "/tmp/recording.wav")) == .audio)
        #expect(LargeFileKind.kind(for: URL(fileURLWithPath: "/tmp/manual.pdf")) == .document)
        #expect(LargeFileKind.kind(for: URL(fileURLWithPath: "/tmp/binary.bin")) == .other)
    }

    @Test func confirmingLargeFileCleanupLeavesASameNameReplacementUntouched() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("loki-large-file-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }

        let chosen = folder.appendingPathComponent("chosen.mov")
        let old = folder.appendingPathComponent("saved-original.mov")
        let unchanged = folder.appendingPathComponent("unchanged.mov")
        let fixtureTrash = folder.appendingPathComponent("fixture-trash.mov")
        try Data("original".utf8).write(to: chosen)
        try Data("right file".utf8).write(to: unchanged)
        let selected = DiskAnalyzerService.LargeFileSelection(
            item: LargeFileItem(url: chosen, bytes: 8, dateModified: Date()),
            identity: try #require(DiskAnalyzerService.liveFileIdentity(at: chosen))
        )
        let adjacent = DiskAnalyzerService.LargeFileSelection(
            item: LargeFileItem(url: unchanged, bytes: 10, dateModified: Date()),
            identity: try #require(DiskAnalyzerService.liveFileIdentity(at: unchanged))
        )
        try fm.moveItem(at: chosen, to: old)
        try Data("replacement".utf8).write(to: chosen)

        let move = { try fm.moveItem(at: $0, to: fixtureTrash) }
        #expect(try !DiskAnalyzerService.moveConfirmedLargeFile(selected, move: move))
        #expect(try String(contentsOf: chosen, encoding: .utf8) == "replacement")
        #expect(try DiskAnalyzerService.moveConfirmedLargeFile(adjacent, move: move))
        #expect(try String(contentsOf: fixtureTrash, encoding: .utf8) == "right file")
    }

    @Test func largeFileFilters_sizeAndAge() {
        let sizeFilter = LargeFileSizeFilter.over1GB
        #expect(sizeFilter.matches(bytes: 2_000_000_000))
        #expect(!sizeFilter.matches(bytes: 500_000_000))

        let ageFilter = LargeFileAgeFilter.overYear
        let twoYearsAgo = Date().addingTimeInterval(-730 * 86400)
        let yesterday = Date().addingTimeInterval(-86400)
        #expect(ageFilter.matches(date: twoYearsAgo))
        #expect(!ageFilter.matches(date: yesterday))
    }

    @Test func deepClean_groupsAndItems() {
        for group in DeepCleanGroup.allCases {
            #expect(!group.rawValue.isEmpty)
            #expect(!group.symbolName.isEmpty)
            #expect(!group.description.isEmpty)
        }

        let item = DeepCleanItem(
            name: "Test Cache",
            group: .developer,
            url: URL(fileURLWithPath: "/tmp/testcache"),
            bytes: 104_857_600, // 100 MB
            itemCount: 42,
            explanation: "Temporary test cache."
        )

        #expect(item.name == "Test Cache")
        #expect(item.group == .developer)
        #expect(item.bytes == 104_857_600)
        #expect(item.itemCount == 42)
        #expect(item.isSelected == true)
        #expect(!item.sizeFormatted.isEmpty)
    }

    @Test func service_isUnsafePathSafeguards() {
        let home = FileManager.default.homeDirectoryForCurrentUser

        // Roots must be deemed unsafe
        #expect(DiskAnalyzerService.isUnsafePath(URL(fileURLWithPath: "/")))
        #expect(DiskAnalyzerService.isUnsafePath(URL(fileURLWithPath: "/Users")))
        #expect(DiskAnalyzerService.isUnsafePath(home))

        // System roots
        #expect(DiskAnalyzerService.isUnsafePath(URL(fileURLWithPath: "/System")))
        #expect(DiskAnalyzerService.isUnsafePath(URL(fileURLWithPath: "/usr")))
        #expect(DiskAnalyzerService.isUnsafePath(URL(fileURLWithPath: "/bin")))

        // User top-level roots
        #expect(DiskAnalyzerService.isUnsafePath(home.appendingPathComponent("Library")))
        #expect(DiskAnalyzerService.isUnsafePath(home.appendingPathComponent("Desktop")))
        #expect(DiskAnalyzerService.isUnsafePath(home.appendingPathComponent("Documents")))
        #expect(DiskAnalyzerService.isUnsafePath(home.appendingPathComponent("Downloads")))

        // Specific sub-folders and files should be permitted
        #expect(!DiskAnalyzerService.isUnsafePath(home.appendingPathComponent("Downloads/OldInstaller.dmg")))
        #expect(!DiskAnalyzerService.isUnsafePath(home.appendingPathComponent("code/myproject/node_modules")))
    }

    @Test func spaceLens_sortingAndRelativeGauges() {
        let service = DiskAnalyzerService(scanOnLaunch: false)
        #expect(service.spaceLensSortOrder == .sizeDescending)

        service.spaceLensSortOrder = .nameAscending
        service.applySpaceLensSorting()
        #expect(service.spaceLensSortOrder == .nameAscending)

        service.spaceLensSortOrder = .childCountDescending
        service.applySpaceLensSorting()
        #expect(service.spaceLensSortOrder == .childCountDescending)
    }

    @Test func treemapLayoutGenerator_squarified() {
        let n1 = DiskNode(url: URL(fileURLWithPath: "/tmp/a"), bytes: 500, isDirectory: true, category: .developer)
        let n2 = DiskNode(url: URL(fileURLWithPath: "/tmp/b"), bytes: 300, isDirectory: false, category: .documents)
        let n3 = DiskNode(url: URL(fileURLWithPath: "/tmp/c"), bytes: 200, isDirectory: false, category: .caches)

        let targetRect = CGRect(x: 0, y: 0, width: 800, height: 600)
        let tiles = TreemapLayoutGenerator.generate(from: [n1, n2, n3], in: targetRect)

        #expect(tiles.count == 3)
        #expect(tiles[0].name == "a")
        #expect(tiles[0].bytes == 500)
        #expect(tiles[0].rect.width > 0)
        #expect(tiles[0].rect.height > 0)
        #expect(tiles[0].percentage > 0.45 && tiles[0].percentage < 0.55)
    }

    @Test func diskSidebarItem_treemap() {
        let service = DiskAnalyzerService(scanOnLaunch: false)
        #expect(DiskSidebarItem.treemap.rawValue == "Treemap")
        #expect(DiskSidebarItem.treemap.symbolName == "square.grid.3x3.topleft.filled")
        #expect(DiskSidebarItem.radarItems.contains(.treemap))
        #expect(service.bytes(for: .treemap) >= 0)
        #expect(service.itemsCount(for: .treemap) >= 0)
    }

    @Test func diskAnalyzer_cacheRoundTrip() throws {
        let sector = StorageSector(category: .documents, bytes: 50_000_000_000, percentage: 0.5)
        let largeFile = LargeFileItem(
            url: URL(fileURLWithPath: "/tmp/large.iso"),
            bytes: 5_000_000_000,
            dateModified: Date(),
            kind: .diskImage
        )
        let deepClean = DeepCleanItem(
            name: "Test DerivedData",
            group: .developer,
            url: URL(fileURLWithPath: "/tmp/DerivedData"),
            bytes: 1_200_000_000,
            explanation: "Build caches"
        )
        let node = DiskNode(
            url: URL(fileURLWithPath: "/Users/test/code"),
            bytes: 140_000_000_000,
            isDirectory: true,
            category: .documents,
            childCount: 42
        )
        let cachedDir = CachedDirSize(bytes: 140_000_000_000, count: 42)

        let cache = DiskAnalyzerService.CacheData(
            sectors: [sector],
            totalVolumeBytes: 1_000_000_000_000,
            freeVolumeBytes: 500_000_000_000,
            usedVolumeBytes: 500_000_000_000,
            largeFiles: [largeFile],
            deepCleanItems: [deepClean],
            homeNodes: [node],
            directorySizeCache: ["/Users/test/code": cachedDir]
        )

        let encoded = try JSONEncoder().encode(cache)
        let decoded = try JSONDecoder().decode(DiskAnalyzerService.CacheData.self, from: encoded)

        #expect(decoded.sectors.count == 1)
        #expect(decoded.sectors.first?.category == .documents)
        #expect(decoded.largeFiles.count == 1)
        #expect(decoded.largeFiles.first?.bytes == 5_000_000_000)
        #expect(decoded.deepCleanItems.count == 1)
        #expect(decoded.deepCleanItems.first?.bytes == 1_200_000_000)
        #expect(decoded.homeNodes.count == 1)
        #expect(decoded.homeNodes.first?.bytes == 140_000_000_000)
        #expect(decoded.directorySizeCache["/Users/test/code"]?.bytes == 140_000_000_000)
    }

    @Test func diskAnalyzer_cachedSizesInjection() {
        let tmpDir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let subFolder = tmpDir.appendingPathComponent("Project")
        try? FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cache: [String: CachedDirSize] = [
            subFolder.path: CachedDirSize(bytes: 123_456_789, count: 88)
        ]

        let nodes = DiskAnalyzerService.scanDirectoryChildren(url: tmpDir, cachedSizes: cache)
        let projectNode = nodes.first { $0.url.resolvingSymlinksInPath().path == subFolder.path }
        #expect(projectNode != nil)
        #expect(projectNode?.bytes == 123_456_789)
        #expect(projectNode?.childCount == 88)
        #expect(projectNode?.isDirectory == true)
    }

    @Test func deepCleanCategorySelectionNeverTouchesHiddenGroups() {
        let developer = DeepCleanItem(name: "DerivedData", group: .developer,
                                      url: URL(fileURLWithPath: "/tmp/derived"), bytes: 10,
                                      explanation: "Build cache")
        let packages = DeepCleanItem(name: "npm", group: .packageManagers,
                                     url: URL(fileURLWithPath: "/tmp/npm"), bytes: 20,
                                     explanation: "Package cache")
        let trash = DeepCleanItem(name: "Trash", group: .trash,
                                  url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"), bytes: 30,
                                  explanation: "Trash contents", isSelected: false)
        let items = [developer, packages, trash]

        #expect(Set(DiskAnalyzerService.deepCleanItems(items, for: .developerCaches).map(\.id)) == [developer.id])
        #expect(Set(DiskAnalyzerService.deepCleanItems(items, for: .packageManagers).map(\.id)) == [packages.id])
        #expect(Set(DiskAnalyzerService.deepCleanItems(items, for: .allClean).map(\.id)) == Set(items.map(\.id)))
        #expect(!trash.isSelected)
    }

    @Test func deepCleanExecutionSnapshotsSelectionAndProcessesTrashFirst() {
        let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        let childURL = trashURL.appendingPathComponent("old-item")
        let cacheURL = URL(fileURLWithPath: "/tmp/loki-cache-fixture")
        let trash = DeepCleanItem(name: "Trash", group: .trash, url: trashURL, bytes: 999,
                                  explanation: "Trash contents", isSelected: false)
        let cache = DeepCleanItem(name: "Cache", group: .developer, url: cacheURL, bytes: 42,
                                  explanation: "Build cache")
        let rootIdentity = DiskAnalyzerService.DeepCleanSelectionSnapshot.FileIdentity(device: 1, inode: 1, birthTimeSeconds: 1, birthTimeNanoseconds: 1, mode: 0o40755, generation: 1)
        let childIdentity = DiskAnalyzerService.DeepCleanSelectionSnapshot.FileIdentity(device: 1, inode: 2, birthTimeSeconds: 1, birthTimeNanoseconds: 2, mode: 0o100644, generation: 1)

        var existing: Set<String> = [trashURL.path, childURL.path, cacheURL.path]
        var events: [String] = []
        let operations = DiskAnalyzerService.DeepCleanFileOperations(
            fileExists: { existing.contains($0.path) },
            isDirectory: { $0 == trashURL },
            fileIdentity: { url in
                guard existing.contains(url.path) else { return nil }
                return url == trashURL ? rootIdentity : childIdentity
            },
            removeItem: { url in
                events.append("remove:\(url.lastPathComponent)")
                existing.remove(url.path)
            },
            trashItem: { url in
                events.append("trash:\(url.lastPathComponent)")
                existing.remove(url.path)
            }
        )

        // The caller's later category/scan changes cannot add to this immutable array.
        let confirmationSnapshot = [trash, cache]
        let execution = DiskAnalyzerService.executeDeepClean(
            snapshot: DiskAnalyzerService.DeepCleanSelectionSnapshot(
                items: confirmationSnapshot,
                trashChildren: [.init(url: childURL, identity: childIdentity)],
                trashRootIdentity: rootIdentity
            ),
            expectedTrashURL: trashURL.standardizedFileURL,
            operations: operations
        )

        #expect(execution.result.trashedCount == 1)
        #expect(execution.result.trashedBytes == 42)
        #expect(execution.result.permanentlyDeletedCount == 1)
        #expect(execution.result.failedCount == 0)
        #expect(events == ["remove:old-item", "trash:loki-cache-fixture"])
        #expect(execution.processedIDs == Set([trash.id, cache.id]))
    }

    @Test func deepCleanExecutionRejectsTamperedTrashAndKeepsPartialCountsHonest() {
        let expectedTrash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        let tamperedTrashURL = URL(fileURLWithPath: "/tmp/not-the-real-trash")
        let cacheURL = URL(fileURLWithPath: "/tmp/loki-cache-partial")
        let tamperedTrash = DeepCleanItem(name: "Trash", group: .trash, url: tamperedTrashURL, bytes: 800,
                                          explanation: "Tampered cache entry")
        let cache = DeepCleanItem(name: "Cache", group: .developer, url: cacheURL, bytes: 50,
                                  explanation: "Build cache")
        var existing: Set<String> = [tamperedTrashURL.path, cacheURL.path]
        let operations = DiskAnalyzerService.DeepCleanFileOperations(
            fileExists: { existing.contains($0.path) },
            isDirectory: { $0 == expectedTrash },
            fileIdentity: { _ in nil },
            removeItem: { _ in },
            trashItem: { url in existing.remove(url.path) }
        )

        let execution = DiskAnalyzerService.executeDeepClean(
            snapshot: DiskAnalyzerService.DeepCleanSelectionSnapshot(items: [tamperedTrash, cache], trashChildren: nil),
            expectedTrashURL: expectedTrash.standardizedFileURL, operations: operations
        )

        #expect(execution.result.trashedCount == 1)
        #expect(execution.result.trashedBytes == 50)
        #expect(execution.result.failedCount == 1)
        #expect(execution.result.failedBytes == 800)
        #expect(execution.result.permanentlyDeletedCount == 0)
        #expect(execution.processedIDs == Set([cache.id]))
    }

    @Test func deepCleanExecutionLeavesFailedTrashChildrenAndReportsPartialDeletion() {
        let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        let childA = trashURL.appendingPathComponent("removable")
        let childB = trashURL.appendingPathComponent("blocked")
        let trash = DeepCleanItem(name: "Trash", group: .trash, url: trashURL, bytes: 1000,
                                  explanation: "Trash contents")
        let rootIdentity = DiskAnalyzerService.DeepCleanSelectionSnapshot.FileIdentity(device: 1, inode: 3, birthTimeSeconds: 1, birthTimeNanoseconds: 3, mode: 0o40755, generation: 1)
        let childAIdentity = DiskAnalyzerService.DeepCleanSelectionSnapshot.FileIdentity(device: 1, inode: 4, birthTimeSeconds: 1, birthTimeNanoseconds: 4, mode: 0o100644, generation: 1)
        let childBIdentity = DiskAnalyzerService.DeepCleanSelectionSnapshot.FileIdentity(device: 1, inode: 5, birthTimeSeconds: 1, birthTimeNanoseconds: 5, mode: 0o100644, generation: 1)
        var existing: Set<String> = [trashURL.path, childA.path, childB.path]
        let operations = DiskAnalyzerService.DeepCleanFileOperations(
            fileExists: { existing.contains($0.path) },
            isDirectory: { $0 == trashURL },
            fileIdentity: { url in
                guard existing.contains(url.path) else { return nil }
                if url == trashURL { return rootIdentity }
                if url == childA { return childAIdentity }
                return childBIdentity
            },
            removeItem: { url in
                if url == childB { throw CocoaError(.fileWriteUnknown) }
                existing.remove(url.path)
            },
            trashItem: { _ in throw CocoaError(.fileWriteUnknown) }
        )

        let execution = DiskAnalyzerService.executeDeepClean(
            snapshot: DiskAnalyzerService.DeepCleanSelectionSnapshot(
                items: [trash],
                trashChildren: [
                    .init(url: childA, identity: childAIdentity),
                    .init(url: childB, identity: childBIdentity)
                ],
                trashRootIdentity: rootIdentity
            ),
            expectedTrashURL: trashURL.standardizedFileURL, operations: operations
        )

        #expect(execution.result.trashedCount == 0)
        #expect(execution.result.failedCount == 1)
        #expect(execution.result.permanentlyDeletedCount == 1)
        #expect(existing.contains(childB.path))
        #expect(execution.processedIDs.isEmpty)
    }

    @Test func deepCleanExecutionRejectsReplacedTrashRoot() {
        let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        let childURL = trashURL.appendingPathComponent("replacement-child")
        let trash = DeepCleanItem(name: "Trash", group: .trash, url: trashURL, bytes: 100,
                                  explanation: "Trash contents")
        var removed = false
        let originalRootIdentity = DiskAnalyzerService.DeepCleanSelectionSnapshot.FileIdentity(device: 1, inode: 6, birthTimeSeconds: 1, birthTimeNanoseconds: 6, mode: 0o40755, generation: 1)
        let replacementRootIdentity = DiskAnalyzerService.DeepCleanSelectionSnapshot.FileIdentity(device: 1, inode: 7, birthTimeSeconds: 2, birthTimeNanoseconds: 7, mode: 0o40755, generation: 2)
        let childIdentity = DiskAnalyzerService.DeepCleanSelectionSnapshot.FileIdentity(device: 1, inode: 8, birthTimeSeconds: 1, birthTimeNanoseconds: 8, mode: 0o100644, generation: 1)
        let operations = DiskAnalyzerService.DeepCleanFileOperations(
            fileExists: { _ in true },
            isDirectory: { $0 == trashURL },
            fileIdentity: { url in url == trashURL ? replacementRootIdentity : childIdentity },
            removeItem: { _ in removed = true },
            trashItem: { _ in }
        )

        let execution = DiskAnalyzerService.executeDeepClean(
            snapshot: DiskAnalyzerService.DeepCleanSelectionSnapshot(
                items: [trash],
                trashChildren: [.init(url: childURL, identity: childIdentity)],
                trashRootIdentity: originalRootIdentity
            ),
            expectedTrashURL: trashURL.standardizedFileURL,
            operations: operations
        )

        #expect(!removed)
        #expect(execution.result.permanentlyDeletedCount == 0)
        #expect(execution.result.failedCount == 1)
        #expect(execution.processedIDs.isEmpty)
    }

    @Test func deepCleanLiveIdentityRejectsSameNameReplacementAndSkipsLateArrival() throws {
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appendingPathComponent("loki-deep-clean-\(UUID().uuidString)", isDirectory: true)
        let root = fixture.appendingPathComponent("Trash", isDirectory: true)
        let child = root.appendingPathComponent("same-name")
        let late = root.appendingPathComponent("late-arrival")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixture) }
        try Data("same-size".utf8).write(to: child)

        let rootIdentity = try #require(DiskAnalyzerService.liveFileIdentity(at: root))
        let childIdentity = try #require(DiskAnalyzerService.liveFileIdentity(at: child))
        #expect(DiskAnalyzerService.liveFileIdentity(at: URL(fileURLWithPath: root.path)) == rootIdentity)
        #expect(DiskAnalyzerService.liveFileIdentity(at: URL(fileURLWithPath: child.path)) == childIdentity)
        try fm.removeItem(at: child)
        try Data("same-size".utf8).write(to: child)
        try Data("late".utf8).write(to: late)

        let item = DeepCleanItem(name: "Trash", group: .trash, url: root, bytes: 100,
                                 explanation: "Fixture Trash contents")
        let execution = DiskAnalyzerService.executeDeepClean(
            snapshot: DiskAnalyzerService.DeepCleanSelectionSnapshot(
                items: [item],
                trashChildren: [.init(url: child, identity: childIdentity)],
                trashRootIdentity: rootIdentity
            ),
            expectedTrashURL: root.standardizedFileURL,
            operations: .live
        )

        #expect(execution.result.permanentlyDeletedCount == 0)
        #expect(execution.result.failedCount == 1)
        #expect(fm.fileExists(atPath: child.path))
        #expect(fm.fileExists(atPath: late.path))

        let replacedRoot = fixture.appendingPathComponent("ReplacedTrash", isDirectory: true)
        let replacedChild = replacedRoot.appendingPathComponent("same-name")
        try fm.createDirectory(at: replacedRoot, withIntermediateDirectories: true)
        try Data("same-size".utf8).write(to: replacedChild)
        let replacedRootIdentity = try #require(DiskAnalyzerService.liveFileIdentity(at: replacedRoot))
        let replacedChildIdentity = try #require(DiskAnalyzerService.liveFileIdentity(at: replacedChild))
        try fm.removeItem(at: replacedRoot)
        try fm.createDirectory(at: replacedRoot, withIntermediateDirectories: true)
        try Data("same-size".utf8).write(to: replacedChild)
        let currentReplacedRootIdentity = try #require(DiskAnalyzerService.liveFileIdentity(at: replacedRoot))
        let currentReplacedChildIdentity = try #require(DiskAnalyzerService.liveFileIdentity(at: replacedChild))
        #expect(replacedRootIdentity != currentReplacedRootIdentity)
        #expect(replacedChildIdentity != currentReplacedChildIdentity)
        let replacedItem = DeepCleanItem(name: "Trash", group: .trash, url: replacedRoot, bytes: 100,
                                          explanation: "Fixture Trash contents")

        let replacementExecution = DiskAnalyzerService.executeDeepClean(
            snapshot: DiskAnalyzerService.DeepCleanSelectionSnapshot(
                items: [replacedItem],
                trashChildren: [.init(url: replacedChild, identity: replacedChildIdentity)],
                trashRootIdentity: replacedRootIdentity
            ),
            expectedTrashURL: replacedRoot.standardizedFileURL,
            operations: .live
        )

        #expect(replacementExecution.result.permanentlyDeletedCount == 0)
        #expect(replacementExecution.result.failedCount == 1)
        #expect(fm.fileExists(atPath: replacedChild.path))
    }

    @Test func deepCleanLiveIdentityTreatsDirectChildSymlinkAsTheLink() throws {
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appendingPathComponent("loki-deep-clean-link-\(UUID().uuidString)", isDirectory: true)
        let root = fixture.appendingPathComponent("Trash", isDirectory: true)
        let target = fixture.appendingPathComponent("target")
        let link = root.appendingPathComponent("link")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixture) }
        try Data("target".utf8).write(to: target)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        let rootIdentity = try #require(DiskAnalyzerService.liveFileIdentity(at: root))
        let linkIdentity = try #require(DiskAnalyzerService.liveFileIdentity(at: link))
        let item = DeepCleanItem(name: "Trash", group: .trash, url: root, bytes: 10,
                                 explanation: "Fixture Trash contents")
        let execution = DiskAnalyzerService.executeDeepClean(
            snapshot: DiskAnalyzerService.DeepCleanSelectionSnapshot(
                items: [item],
                trashChildren: [.init(url: link, identity: linkIdentity)],
                trashRootIdentity: rootIdentity
            ),
            expectedTrashURL: root.standardizedFileURL,
            operations: .live
        )

        #expect(execution.result.permanentlyDeletedCount == 1)
        #expect(!fm.fileExists(atPath: link.path))
        #expect(fm.fileExists(atPath: target.path))
    }
}
