import AppKit
import Darwin
import Foundation
import IOKit
#if canImport(IOKit.storage.nvme)
import IOKit.storage.nvme
#else
/// SDKs may ship NVMeSMARTLibExternal.h without exposing its Clang submodule.
/// Fixed storage preserves the header's 512-byte log without an extra bridging file.
public struct NVMeSMARTData: Sendable {
    private var storage: (
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
    )

    public nonisolated init() {
        storage = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }
}
#endif

public struct NVMeSMARTHealth: Sendable, Equatable {
    public let isAvailable: Bool
    public let wearPercentUsed: Int?
    public let totalBytesWritten: UInt64?
    public let totalBytesRead: UInt64?
    public let powerOnHours: Int?
    public let unsafeShutdowns: Int?
    public let mediaErrors: Int?
    public let temperatureCelsius: Int?

    public nonisolated init(
        isAvailable: Bool,
        wearPercentUsed: Int?,
        totalBytesWritten: UInt64?,
        totalBytesRead: UInt64?,
        powerOnHours: Int?,
        unsafeShutdowns: Int?,
        mediaErrors: Int?,
        temperatureCelsius: Int?
    ) {
        self.isAvailable = isAvailable
        self.wearPercentUsed = wearPercentUsed
        self.totalBytesWritten = totalBytesWritten
        self.totalBytesRead = totalBytesRead
        self.powerOnHours = powerOnHours
        self.unsafeShutdowns = unsafeShutdowns
        self.mediaErrors = mediaErrors
        self.temperatureCelsius = temperatureCelsius
    }

    public nonisolated static let unavailable = NVMeSMARTHealth(
        isAvailable: false, wearPercentUsed: nil, totalBytesWritten: nil,
        totalBytesRead: nil, powerOnHours: nil, unsafeShutdowns: nil,
        mediaErrors: nil, temperatureCelsius: nil
    )
}

public struct ExternalVolumeInfo: Identifiable, Sendable, Hashable {
    public let id: String
    public let url: URL
    public let name: String
    public let totalBytes: Int64
    public let freeBytes: Int64
    public let isEjectable: Bool
    public let isExternal: Bool
    public let isDiskImage: Bool
    public let bsdName: String?
    var mountIdentity: VolumeMountIdentity?

    public nonisolated init(
        id: String, url: URL, name: String, totalBytes: Int64, freeBytes: Int64,
        isEjectable: Bool, isExternal: Bool, isDiskImage: Bool, bsdName: String?
    ) {
        self.id = id
        self.url = url
        self.name = name
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.isEjectable = isEjectable
        self.isExternal = isExternal
        self.isDiskImage = isDiskImage
        self.bsdName = bsdName
        self.mountIdentity = nil
    }

    nonisolated init(
        id: String, url: URL, name: String, totalBytes: Int64, freeBytes: Int64,
        isEjectable: Bool, isExternal: Bool, isDiskImage: Bool, bsdName: String?,
        mountIdentity: VolumeMountIdentity
    ) {
        self.init(id: id, url: url, name: name, totalBytes: totalBytes, freeBytes: freeBytes,
                  isEjectable: isEjectable, isExternal: isExternal, isDiskImage: isDiskImage, bsdName: bsdName)
        self.mountIdentity = mountIdentity
    }
}

struct VolumeMountIdentity: Hashable, Sendable {
    let mountPoint: String
    let source: String
    let fsid0: Int32
    let fsid1: Int32
    let volumeUUID: String?
}

public struct VolumeBlockerProcess: Identifiable, Sendable, Hashable {
    public nonisolated var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    public let openFilePath: String?
    public let bundleIdentifier: String?
    public let iconURL: URL?
    var processIdentity: ListenerProcessIdentity?
    var openFileIdentity: VolumeFileIdentity?

    public nonisolated init(
        pid: Int32, name: String, openFilePath: String?,
        bundleIdentifier: String?, iconURL: URL?
    ) {
        self.pid = pid
        self.name = name
        self.openFilePath = openFilePath
        self.bundleIdentifier = bundleIdentifier
        self.iconURL = iconURL
        self.processIdentity = nil
        self.openFileIdentity = nil
    }

    nonisolated init(
        pid: Int32, name: String, openFilePath: String?, bundleIdentifier: String?, iconURL: URL?,
        processIdentity: ListenerProcessIdentity?, openFileIdentity: VolumeFileIdentity?
    ) {
        self.init(pid: pid, name: name, openFilePath: openFilePath,
                  bundleIdentifier: bundleIdentifier, iconURL: iconURL)
        self.processIdentity = processIdentity
        self.openFileIdentity = openFileIdentity
    }
}

struct VolumeFileIdentity: Hashable, Sendable {
    let device: UInt32
    let inode: UInt64
    let generation: UInt32
}

public enum EjectResult: Sendable, Equatable {
    case ejected
    case blocked(blockers: [VolumeBlockerProcess], errorDescription: String)
    case failed(errorDescription: String)
}

enum BlockerSignalResult: Sendable {
    case sent
    case refused
    case failed
}

public enum DiskHealthAndEjectService: Sendable {
    public nonisolated static func readNVMeSMARTHealth() -> NVMeSMARTHealth {
        // IOPropertyMatch searches by capability without assuming a device class.
        let propertyMatch = [
            kIOPropertyMatchKey: ["NVMe SMART Capable": true]
        ] as CFDictionary
        let matches: [CFDictionary] = [propertyMatch] + [
            IOServiceMatching("IONVMeBlockStorageDevice"),
            IOServiceMatching("IOEmbeddedNVMeBlockDevice")
        ].compactMap { $0 }

        for matching in matches {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                let health = readNVMeSMARTHealth(service: service)
                if health.isAvailable { return health }
            }
        }
        return .unavailable
    }

    private nonisolated static func readNVMeSMARTHealth(service: io_service_t) -> NVMeSMARTHealth {
        // UUIDs from the SDK's NVMeSMARTLibExternal.h and IOCFPlugIn.h.
        // These function-like C macros are not imported into Swift.
        let userClientID = CFUUIDGetConstantUUIDWithBytes(nil,
            0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F,
            0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
        let plugInID = CFUUIDGetConstantUUIDWithBytes(nil,
            0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
            0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F)
        let smartID = CFUUIDGetConstantUUIDWithBytes(nil,
            0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF,
            0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)

        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let status = IOCreatePlugInInterfaceForService(service, userClientID, plugInID, &plugIn, &score)
        guard let plugIn else { return .unavailable }
        defer { IODestroyPlugInInterface(plugIn) }
        guard status == KERN_SUCCESS, let interface = plugIn.pointee else { return .unavailable }

        var rawInterface: UnsafeMutableRawPointer?
        let queryStatus = interface.pointee.QueryInterface(
            plugIn, CFUUIDGetUUIDBytes(smartID), &rawInterface
        )
        guard queryStatus == 0, let rawInterface else { return .unavailable }
        #if canImport(IOKit.storage.nvme)
        let smartInterface = rawInterface.assumingMemoryBound(
            to: UnsafeMutablePointer<IONVMeSMARTInterface>.self
        )
        defer { _ = smartInterface.pointee.pointee.Release(smartInterface) }
        var smartData = NVMeSMARTData()
        guard smartInterface.pointee.pointee.SMARTReadData(smartInterface, &smartData) == kIOReturnSuccess else {
            return .unavailable
        }
        #else
        // NVMeSMARTLibExternal.h: IUNKNOWN_C_GUTS occupies four pointer slots,
        // followed by UInt16 version/revision and padding, then SMARTReadData.
        // Load only these documented ABI entries; no other NVMe methods are called.
        typealias ReleaseFunction = @convention(c) (UnsafeMutableRawPointer?) -> UInt32
        typealias ReadFunction = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> IOReturn
        let vtable = rawInterface.load(as: UnsafeRawPointer.self)
        let pointerSize = MemoryLayout<UnsafeRawPointer>.stride
        let release = vtable.load(fromByteOffset: pointerSize * 3, as: ReleaseFunction.self)
        defer { _ = release(rawInterface) }
        let read = vtable.load(fromByteOffset: pointerSize * 5, as: ReadFunction.self)
        var smartData = NVMeSMARTData()
        let readStatus = withUnsafeMutableBytes(of: &smartData) { read(rawInterface, $0.baseAddress) }
        guard readStatus == kIOReturnSuccess else { return .unavailable }
        #endif
        return parseNVMeSMARTData(smartData)
    }

    public nonisolated static func parseNVMeSMARTData(_ data: NVMeSMARTData) -> NVMeSMARTHealth {
        withUnsafeBytes(of: data) { parseNVMeSMARTBytes(Data($0)) }
    }

    /// Packed NVMe SMART / Health Information log (SDK: NVMeSMARTLibExternal.h).
    public nonisolated static func parseNVMeSMARTBytes(_ rawData: Data) -> NVMeSMARTHealth {
        guard rawData.count >= 512 else { return .unavailable }
        return rawData.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let kelvin = UInt16(bytes[1]) | (UInt16(bytes[2]) << 8)
            return NVMeSMARTHealth(
                isAvailable: true,
                wearPercentUsed: Int(bytes[5]),
                totalBytesWritten: dataUnitBytes(bytes, offset: 48),
                totalBytesRead: dataUnitBytes(bytes, offset: 32),
                powerOnHours: clampedCounter(bytes, offset: 128),
                unsafeShutdowns: clampedCounter(bytes, offset: 144),
                mediaErrors: clampedCounter(bytes, offset: 160),
                temperatureCelsius: (180...450).contains(kelvin) ? Int(kelvin) - 273 : nil
            )
        }
    }

    private nonisolated static func lowUInt64(_ bytes: UnsafeRawBufferPointer, offset: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 | (UInt64(bytes[offset + $1]) << ($1 * 8)) }
    }

    private nonisolated static func dataUnitBytes(_ bytes: UnsafeRawBufferPointer, offset: Int) -> UInt64? {
        // A nonzero upper half already exceeds UInt64, even before scaling.
        guard bytes[(offset + 8)..<(offset + 16)].allSatisfy({ $0 == 0 }) else { return nil }
        let (value, overflow) = lowUInt64(bytes, offset: offset).multipliedReportingOverflow(by: 512_000)
        return overflow ? nil : value
    }

    private nonisolated static func clampedCounter(_ bytes: UnsafeRawBufferPointer, offset: Int) -> Int {
        guard bytes[(offset + 8)..<(offset + 16)].allSatisfy({ $0 == 0 }) else { return .max }
        return Int(clamping: lowUInt64(bytes, offset: offset))
    }

    public nonisolated static func scanExternalVolumes() -> [ExternalVolumeInfo] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
            .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsBrowsableKey, .volumeUUIDStringKey
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []

        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsBrowsable != false,
                  let capacity = values.volumeTotalCapacity, capacity >= 0 else { return nil }
            let importantFree = values.volumeAvailableCapacityForImportantUsage
            let ordinaryFree = values.volumeAvailableCapacity.map { Int64($0) }
            guard let free = [importantFree, ordinaryFree].compactMap({ $0 }).first(where: { $0 >= 0 }) else {
                return nil
            }
            let ejectable = values.volumeIsEjectable == true
            let removable = values.volumeIsRemovable == true
            let local = values.volumeIsLocal == true
            var statBuffer = statfs()
            let bsdName: String?
            let mountIdentity: VolumeMountIdentity?
            if statfs(url.path, &statBuffer) == 0 {
                let source = cString(statBuffer.f_mntfromname)
                bsdName = source.hasPrefix("/dev/disk") ? String(source.dropFirst(5)) : nil
                let mountPoint = cString(statBuffer.f_mntonname)
                mountIdentity = normalizedAbsolutePath(mountPoint).map {
                    VolumeMountIdentity(mountPoint: $0, source: source,
                                        fsid0: statBuffer.f_fsid.val.0, fsid1: statBuffer.f_fsid.val.1,
                                        volumeUUID: values.volumeUUIDString)
                }
            } else {
                bsdName = nil
                mountIdentity = nil
            }
            let isDiskImage = diskImageStatus(bsdName: bsdName) ?? (
                local && url.path.hasPrefix("/Volumes/") && values.volumeIsInternal != false
                    && !ejectable && !removable
            )
            // A detected image remains an eject target when physical-device flags are absent.
            guard shouldIncludeVolume(
                path: url.path, isInternal: values.volumeIsInternal,
                isEjectable: ejectable || isDiskImage, isRemovable: removable, isLocal: local
            ) else { return nil }
            guard let mountIdentity else { return nil }
            return ExternalVolumeInfo(
                id: url.standardizedFileURL.path, url: url,
                name: values.volumeName ?? url.lastPathComponent,
                totalBytes: Int64(capacity), freeBytes: free,
                isEjectable: ejectable, isExternal: values.volumeIsInternal == false,
                isDiskImage: isDiskImage, bsdName: bsdName, mountIdentity: mountIdentity
            )
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public nonisolated static func shouldIncludeVolume(
        path: String, isInternal: Bool?, isEjectable: Bool, isRemovable: Bool, isLocal: Bool
    ) -> Bool {
        guard let path = normalizedAbsolutePath(path), path != "/",
              !containsPath(path, root: "/System/Volumes"),
              !containsPath(path, root: "/dev") else { return false }
        let external = isInternal == false
        guard isLocal || external || isEjectable || isRemovable else { return false }
        // Local images may lack physical-device flags but mount below /Volumes.
        return external || isEjectable || isRemovable || (isLocal && path.hasPrefix("/Volumes/"))
    }

    /// nil means the registry could not identify the backing device.
    private nonisolated static func diskImageStatus(bsdName: String?) -> Bool? {
        guard let bsdName, let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return nil }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        while true {
            var className = [CChar](repeating: 0, count: 128)
            if IOObjectGetClass(entry, &className) == KERN_SUCCESS {
                let name = className.withUnsafeBytes { decodeCString($0) }.lowercased()
                if name.contains("diskimage") || name.contains("hdix") { return true }
            }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else {
                return false
            }
            IOObjectRelease(entry)
            entry = parent
        }
    }

    public nonisolated static func ejectVolume(_ volume: ExternalVolumeInfo) async -> EjectResult {
        await Task.detached(priority: .userInitiated) {
            guard matchesCurrentMount(volume, current: currentMountIdentity(at: volume.url.path)) else {
                return .failed(errorDescription: "Volume changed or is no longer mounted. Refresh and try again.")
            }
            do {
                // Apple documents this synchronous API as safe on any thread.
                // https://developer.apple.com/documentation/appkit/nsworkspace/unmountandejectdevice(at:)
                try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
                return EjectResult.ejected
            } catch {
                var blockers = findBlockingProcesses(for: volume)
                let nsError = error as NSError
                // https://developer.apple.com/documentation/foundation/nsfilemanagerunmountdissentingprocessidentifiererrorkey
                if let number = nsError.userInfo[NSFileManagerUnmountDissentingProcessIdentifierErrorKey] as? NSNumber,
                   let pid = Int32(exactly: number.int64Value), pid > 1, pid != getpid(),
                   !blockers.contains(where: { $0.pid == pid }) {
                    blockers.append(blockerProcess(pid: pid, openFilePath: nil))
                }
                if !blockers.isEmpty {
                    return .blocked(blockers: blockers.sorted { $0.pid < $1.pid }, errorDescription: error.localizedDescription)
                }
                return .failed(errorDescription: error.localizedDescription)
            }
        }.value
    }

    public nonisolated static func findBlockingProcesses(for volume: ExternalVolumeInfo) -> [VolumeBlockerProcess] {
        guard matchesCurrentMount(volume, current: currentMountIdentity(at: volume.url.path)) else { return [] }
        return findBlockingProcesses(volumePath: volume.url.path)
    }

    /// Best effort: macOS may deny inspection of another user's or protected processes.
    public nonisolated static func findBlockingProcesses(volumePath: String) -> [VolumeBlockerProcess] {
        guard let root = normalizedAbsolutePath(volumePath), root != "/" else { return [] }
        var seen = Set<Int32>()
        return allProcessIDs().compactMap { pid in
            guard pid > 1, pid != getpid(), seen.insert(pid).inserted,
                  let identity = PortInspector.processIdentity(pid: pid), identity.userID == geteuid(),
                  let resource = blockingResource(pid: pid, root: root),
                  PortInspector.processIdentity(pid: pid) == identity else { return nil }
            return blockerProcess(pid: pid, resource: resource, identity: identity)
        }.sorted { $0.pid < $1.pid }
    }

    nonisolated static func matchesCurrentMount(_ expected: ExternalVolumeInfo, current: VolumeMountIdentity?) -> Bool {
        guard let expectedIdentity = expected.mountIdentity, let current,
              let expectedPath = normalizedAbsolutePath(expected.url.path) else { return false }
        return expectedIdentity == current && current.mountPoint == expectedPath
    }

    nonisolated static func canTerminateBlocker(
        expected: VolumeBlockerProcess, currentIdentity: ListenerProcessIdentity?,
        currentResource: BlockingResource?, expectedVolume: ExternalVolumeInfo,
        currentVolume: VolumeMountIdentity?, selfPID: Int32 = getpid()
    ) -> Bool {
        guard expected.pid > 1, expected.pid != selfPID,
              let expectedIdentity = expected.processIdentity,
              expectedIdentity.userID == geteuid(),
              let expectedPath = expected.openFilePath,
              let expectedFile = expected.openFileIdentity,
              matchesCurrentMount(expectedVolume, current: currentVolume),
              currentIdentity == expectedIdentity,
              currentResource?.path == expectedPath,
              currentResource?.identity == expectedFile else { return false }
        return true
    }

    nonisolated static func terminateBlocker(
        _ expected: VolumeBlockerProcess, for volume: ExternalVolumeInfo, force: Bool = false
    ) -> BlockerSignalResult {
        let currentVolume = currentMountIdentity(at: volume.url.path)
        guard matchesCurrentMount(volume, current: currentVolume),
              let root = normalizedAbsolutePath(volume.url.path),
              let firstIdentity = PortInspector.processIdentity(pid: expected.pid),
              firstIdentity.userID == geteuid(),
              let resource = blockingResource(pid: expected.pid, root: root,
                                              matchingPath: expected.openFilePath,
                                              matchingIdentity: expected.openFileIdentity),
              canTerminateBlocker(expected: expected, currentIdentity: firstIdentity,
                                  currentResource: resource, expectedVolume: volume,
                                  currentVolume: currentVolume),
              PortInspector.processIdentity(pid: expected.pid) == firstIdentity,
              matchesCurrentMount(volume, current: currentMountIdentity(at: volume.url.path)) else {
            return .refused
        }
        return Darwin.kill(expected.pid, force ? SIGKILL : SIGTERM) == 0 ? .sent : .failed
    }

    private nonisolated static func normalizedAbsolutePath(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        // URL.standardizedFileURL may shorten /private paths, unlike proc's kernel paths.
        var components: [Substring] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        return "/" + components.joined(separator: "/")
    }

    private nonisolated static func containsPath(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }

    private nonisolated static func allProcessIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var capacity = Int(count) + 32
        for attempt in 0..<3 {
            var pids = [Int32](repeating: 0, count: capacity)
            let found = pids.withUnsafeMutableBytes {
                proc_listallpids($0.baseAddress, Int32($0.count))
            }
            guard found > 0 else { return [] }
            if Int(found) < capacity || attempt == 2 {
                return Array(pids.prefix(min(Int(found), capacity)))
            }
            capacity *= 2
        }
        return []
    }

    struct BlockingResource: Equatable {
        let path: String
        let identity: VolumeFileIdentity
    }

    private nonisolated static func blockerProcess(
        pid: Int32, resource: BlockingResource, identity: ListenerProcessIdentity
    ) -> VolumeBlockerProcess {
        var process = blockerProcess(pid: pid, openFilePath: resource.path)
        process.processIdentity = identity
        process.openFileIdentity = resource.identity
        return process
    }

    private nonisolated static func blockingResource(
        pid: Int32, root: String, matchingPath: String? = nil, matchingIdentity: VolumeFileIdentity? = nil
    ) -> BlockingResource? {
        var directories = proc_vnodepathinfo()
        let directorySize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &directories, directorySize) == directorySize {
            for directory in [directories.pvi_cdir, directories.pvi_rdir] {
                let path = cString(directory.vip_path)
                if containsPath(path, root: root) {
                    let stat = directory.vip_vi.vi_stat
                    let resource = BlockingResource(path: path, identity: VolumeFileIdentity(
                        device: stat.vst_dev, inode: stat.vst_ino, generation: stat.vst_gen
                    ))
                    if let matchingPath, let matchingIdentity {
                        if resource.path == matchingPath && resource.identity == matchingIdentity { return resource }
                    } else {
                        return resource
                    }
                }
            }
        }

        for descriptor in fileDescriptors(pid: pid) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else {
                continue
            }
            let path = cString(info.pvip.vip_path)
            if containsPath(path, root: root) {
                let stat = info.pvip.vip_vi.vi_stat
                let resource = BlockingResource(path: path, identity: VolumeFileIdentity(
                    device: stat.vst_dev, inode: stat.vst_ino, generation: stat.vst_gen
                ))
                if let matchingPath, let matchingIdentity {
                    if resource.path == matchingPath && resource.identity == matchingIdentity { return resource }
                } else {
                    return resource
                }
            }
        }
        return nil
    }

    nonisolated static func currentMountIdentity(at path: String) -> VolumeMountIdentity? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        let mountPoint = cString(info.f_mntonname)
        guard let normalizedMount = normalizedAbsolutePath(mountPoint),
              normalizedMount == normalizedAbsolutePath(path) else { return nil }
        return VolumeMountIdentity(mountPoint: normalizedMount, source: cString(info.f_mntfromname),
                                   fsid0: info.f_fsid.val.0, fsid1: info.f_fsid.val.1,
                                   volumeUUID: try? URL(fileURLWithPath: path)
                                       .resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
    }

    private nonisolated static func fileDescriptors(pid: Int32) -> [proc_fdinfo] {
        let size = MemoryLayout<proc_fdinfo>.stride
        let required = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard required > 0 else { return [] }
        var capacity = Int(required) / size + 32
        for attempt in 0..<3 {
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
            let bytes = descriptors.withUnsafeMutableBytes {
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
            }
            guard bytes > 0 else { return [] }
            let count = min(Int(bytes) / size, capacity)
            if count < capacity || attempt == 2 { return Array(descriptors.prefix(count)) }
            capacity *= 2
        }
        return []
    }

    private nonisolated static func blockerProcess(pid: Int32, openFilePath: String?) -> VolumeBlockerProcess {
        let application = NSRunningApplication(processIdentifier: pid)
        var nameBuffer = [CChar](repeating: 0, count: 1024)
        let nameLength = nameBuffer.withUnsafeMutableBytes {
            proc_name(pid, $0.baseAddress, UInt32($0.count))
        }
        let processName = nameLength > 0 ? nameBuffer.withUnsafeBytes { decodeCString($0) } : nil
        var iconURL: URL?
        if let bundleURL = application?.bundleURL, let bundle = Bundle(url: bundleURL),
           let iconName = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String {
            iconURL = bundle.url(forResource: iconName, withExtension: nil)
                ?? bundle.url(forResource: iconName, withExtension: "icns")
        }
        return VolumeBlockerProcess(
            pid: pid, name: application?.localizedName ?? processName ?? "Process \(pid)",
            openFilePath: openFilePath, bundleIdentifier: application?.bundleIdentifier, iconURL: iconURL
        )
    }

    private nonisolated static func cString<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { decodeCString($0) }
    }

    private nonisolated static func decodeCString(_ bytes: UnsafeRawBufferPointer) -> String {
        String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}
