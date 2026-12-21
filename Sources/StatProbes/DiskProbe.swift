import CTelemetryBridge
import DiskArbitration
import Foundation
import IOKit
import StatCore

public final class DiskProbe: @unchecked Sendable {
    private struct CachedVolume {
        let id: String
        let name: String
        let mountPoint: String
        let isExternal: Bool
        let connectionType: String?
        let deviceModel: String?
        let driverEntryIDs: [UInt64]
    }

    private final class CallbackBox: @unchecked Sendable {
        weak var owner: DiskProbe?
        init(owner: DiskProbe) {
            self.owner = owner
        }
    }

    private let lock = NSLock()
    private let daQueue = DispatchQueue(label: "eu.exelban.StatNext.disk.da", qos: .utility)
    private var daSession: DASession?
    private var callbackBox: Unmanaged<CallbackBox>?

    private var cachedVolumes: [String: CachedVolume] = [:]
    private var daStarted = false
    private struct DeviceIOCounters {
        var read: UInt64
        var write: UInt64
        var readOps: UInt64
        var writeOps: UInt64
    }
    private var prevIOByEntry: [UInt64: DeviceIOCounters] = [:]
    private var lastIOTime: Double = -1000
    private var hasIOBaseline = false

    private struct SmartDetails {
        var temps: [String: Double] = [:]
        var healthPercent: Int?
        var powerCycles: Int?
        var powerOnHours: Int?
        var availableSparePercent: Int?
        var totalReadBytes: UInt64?
        var totalWrittenBytes: UInt64?
    }

    private var cachedSmart = SmartDetails()
    private var lastSmartTime: Double = -1000

    public init() {}

    deinit {
        stop()
    }

    public func start() {
        lock.lock()
        guard daSession == nil else {
            lock.unlock()
            return
        }
        guard let session = DASessionCreate(kCFAllocatorDefault) else {
            lock.unlock()
            return
        }
        let box = CallbackBox(owner: self)
        let unmanaged = Unmanaged.passRetained(box)
        daSession = session
        callbackBox = unmanaged
        daStarted = true
        lock.unlock()

        let context = unmanaged.toOpaque()
        let match = kDADiskDescriptionVolumeMountableKey as String
        let matchingDict: CFDictionary = [match: true] as CFDictionary

        DARegisterDiskAppearedCallback(session, matchingDict, Self.diskAppearedCallback, context)
        DARegisterDiskDisappearedCallback(session, matchingDict, Self.diskDisappearedCallback, context)
        DARegisterDiskDescriptionChangedCallback(
            session,
            matchingDict,
            nil,
            Self.diskDescriptionChangedCallback,
            context
        )
        DASessionSetDispatchQueue(session, daQueue)
    }

    public func stop() {
        lock.lock()
        let session = daSession
        let unmanaged = callbackBox
        daSession = nil
        callbackBox = nil
        daStarted = false
        lock.unlock()

        guard let session else {
            unmanaged?.release()
            return
        }

        let appearedPtr = unsafeBitCast(Self.diskAppearedCallback as DADiskAppearedCallback, to: UnsafeMutableRawPointer.self)
        let disappearedPtr = unsafeBitCast(Self.diskDisappearedCallback as DADiskDisappearedCallback, to: UnsafeMutableRawPointer.self)
        let changedPtr = unsafeBitCast(Self.diskDescriptionChangedCallback as DADiskDescriptionChangedCallback, to: UnsafeMutableRawPointer.self)

        DAUnregisterCallback(session, appearedPtr, unmanaged?.toOpaque())
        DAUnregisterCallback(session, disappearedPtr, unmanaged?.toOpaque())
        DAUnregisterCallback(session, changedPtr, unmanaged?.toOpaque())
        DASessionSetDispatchQueue(session, nil)

        if let unmanaged {
            daQueue.async {
                unmanaged.takeUnretainedValue().owner = nil
                unmanaged.release()
            }
        }
    }

    public func resetIOBaselines() {
        lock.lock()
        prevIOByEntry.removeAll()
        hasIOBaseline = false
        lastIOTime = -1000
        lock.unlock()
    }

    public func sample(demand: DemandFlags, combineProcesses: Bool = true) -> DiskSnapshot {
        let now = monotonicNow()
        let cachedList = currentVolumeList()
        let rootWholeBSD = Self.resolveRootWholeDiskBSDName()
        let smart = readSmartDetailsIfDue(now: now, demand: demand, rootWholeBSD: rootWholeBSD)

        var volumes: [VolumeMetrics] = []
        volumes.reserveCapacity(cachedList.count)

        for vol in cachedList {
            var fs = statfs()
            let ok = vol.mountPoint.withCString { cPath in
                statfs(cPath, &fs) == 0
            }
            guard ok else { continue }
            let blockSize = UInt64(fs.f_bsize)
            var totalBytes = UInt64(fs.f_blocks) * blockSize
            var freeBytes = UInt64(fs.f_bavail) * blockSize

            // Match Finder & legacy Stats on APFS volumes (includes purgeable space).
            let volURL = URL(fileURLWithPath: vol.mountPoint)
            if let vals = try? volURL.resourceValues(forKeys: [
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey,
            ]) {
                if let t = vals.volumeTotalCapacity, t > 0 {
                    totalBytes = UInt64(t)
                }
                if let important = vals.volumeAvailableCapacityForImportantUsage, important > 0 {
                    freeBytes = min(totalBytes, UInt64(important))
                } else if let avail = vals.volumeAvailableCapacity, avail > 0 {
                    freeBytes = min(totalBytes, UInt64(avail))
                }
            }
            guard totalBytes > 0 else { continue }

            let fsName: String? = withUnsafePointer(to: fs.f_fstypename) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { cStr in
                    let s = String(cString: cStr).trimmingCharacters(in: .whitespacesAndNewlines)
                    return s.isEmpty ? nil : s.uppercased()
                }
            }

            let smartTemp = smart.temps[vol.id] ?? smart.temps[vol.name] ?? (vol.mountPoint == "/" ? smart.temps.values.first : nil)
            volumes.append(VolumeMetrics(
                id: vol.id,
                name: vol.name,
                mountPoint: vol.mountPoint,
                totalBytes: totalBytes,
                freeBytes: freeBytes,
                isExternal: vol.isExternal,
                smartTemperatureC: smartTemp,
                fileSystem: fsName,
                connectionType: vol.connectionType,
                deviceModel: vol.deviceModel
            ))
        }

        volumes.sort { lhs, rhs in
            if lhs.mountPoint == "/" { return true }
            if rhs.mountPoint == "/" { return false }
            if lhs.isExternal != rhs.isExternal { return !lhs.isExternal }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        let io = sampleBlockIO(now: now)

        // Attach aggregated per-volume R/W throughput from each volume's ancestor IOBlockStorageDriver(s)
        // (supports single internal/external drives, external APFS containers, and multi-driver Fusion Drives).
        if io.hasDeltas {
            for i in volumes.indices {
                let driverIDs = cachedList.first(where: { $0.id == volumes[i].id })?.driverEntryIDs ?? []
                guard !driverIDs.isEmpty else { continue }
                var matched = false
                var vRead = 0.0
                var vWrite = 0.0
                for dID in driverIDs {
                    if let pair = io.ratesByDriverID[dID] {
                        matched = true
                        vRead += pair.readRate
                        vWrite += pair.writeRate
                    }
                }
                if matched {
                    volumes[i].readBytesPerSec = vRead
                    volumes[i].writeBytesPerSec = vWrite
                }
            }
        }

        let topProcesses: [ProcessEntry] = demand.contains(.processesRequested)
            ? ProcessSampler.shared.topProcesses(limit: 15, sortBy: .diskIO, combineByApp: combineProcesses)
            : []

        return DiskSnapshot(
            volumes: volumes,
            readBytesPerSec: io.readRate,
            writeBytesPerSec: io.writeRate,
            totalReadBytes: io.totalRead,
            totalWriteBytes: io.totalWrite,
            readIOPS: io.readIOPS,
            writeIOPS: io.writeIOPS,
            smartTemperatures: smart.temps,
            smartHealthPercent: smart.healthPercent,
            smartPowerCycles: smart.powerCycles,
            smartPowerOnHours: smart.powerOnHours,
            smartAvailableSparePercent: smart.availableSparePercent,
            smartTotalReadBytes: smart.totalReadBytes,
            smartTotalWrittenBytes: smart.totalWrittenBytes,
            topProcesses: topProcesses
        )
    }

    // MARK: - DiskArbitration Callbacks

    private func handleDiskUpsert(_ disk: DADisk) {
        guard let desc = DADiskCopyDescription(disk) as? [String: Any] else { return }
        guard let volumeURL = desc[kDADiskDescriptionVolumePathKey as String] as? URL else { return }
        let mountPath = volumeURL.path
        guard Self.shouldIncludeMountPoint(mountPath) else {
            handleDiskRemoved(disk)
            return
        }

        let bsdName = (desc[kDADiskDescriptionMediaBSDNameKey as String] as? String)
            ?? DADiskGetBSDName(disk).map { String(cString: $0) }
            ?? mountPath
        let name = (desc[kDADiskDescriptionVolumeNameKey as String] as? String)
            ?? (mountPath == "/" ? "Macintosh HD" : volumeURL.lastPathComponent)
        let isInternal = desc[kDADiskDescriptionDeviceInternalKey as String] as? Bool
        let isRemovable = (desc[kDADiskDescriptionMediaRemovableKey as String] as? Bool) ?? false
        let isEjectable = (desc[kDADiskDescriptionMediaEjectableKey as String] as? Bool) ?? false
        let isExternal = (isInternal == false) || isRemovable || isEjectable
        let connType = desc[kDADiskDescriptionDeviceProtocolKey as String] as? String
        let devModel = (desc[kDADiskDescriptionDeviceModelKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let driverIDs = Self.resolveStorageDriverEntryIDs(disk: disk, bsdName: bsdName)
        let entry = CachedVolume(
            id: bsdName,
            name: name,
            mountPoint: mountPath,
            isExternal: isExternal,
            connectionType: connType,
            deviceModel: devModel,
            driverEntryIDs: driverIDs
        )

        lock.lock()
        // Replace any seeded entry for the same mount point (e.g. keyed by path before DA arrived).
        cachedVolumes = cachedVolumes.filter { $0.key == bsdName || $0.value.mountPoint != mountPath }
        cachedVolumes[bsdName] = entry
        lastSmartTime = -1000
        lock.unlock()
    }

    private func handleDiskRemoved(_ disk: DADisk) {
        let bsdName = DADiskGetBSDName(disk).map { String(cString: $0) }
        guard let bsdName else { return }
        lock.lock()
        cachedVolumes.removeValue(forKey: bsdName)
        lastSmartTime = -1000
        lock.unlock()
    }

    private func currentVolumeList() -> [CachedVolume] {
        lock.lock()
        let list = Array(cachedVolumes.values)
        let started = daStarted
        lock.unlock()

        if !list.isEmpty {
            return list
        }

        // Seed once for synchronous callers (e.g., unit tests before DA delivers async callbacks).
        let seeded = Self.seedVolumesFromFileManager()
        if !started || !seeded.isEmpty {
            lock.lock()
            if cachedVolumes.isEmpty {
                for v in seeded {
                    cachedVolumes[v.id] = v
                }
            }
            let updated = Array(cachedVolumes.values)
            lock.unlock()
            return updated
        }
        return seeded
    }

    private static func seedVolumesFromFileManager() -> [CachedVolume] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeIsLocalKey,
            .volumeIsInternalKey,
            .volumeIsEjectableKey,
            .volumeIsRemovableKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return [CachedVolume(id: "root", name: "Macintosh HD", mountPoint: "/", isExternal: false, connectionType: nil, deviceModel: nil, driverEntryIDs: resolveStorageDriverEntryIDs(mountPoint: "/"))]
        }

        var result: [CachedVolume] = []
        for url in urls {
            let path = url.path
            guard shouldIncludeMountPoint(path) else { continue }
            let vals = try? url.resourceValues(forKeys: Set(keys))
            if vals?.volumeIsLocal == false { continue }
            let name = vals?.volumeName ?? (path == "/" ? "Macintosh HD" : url.lastPathComponent)
            let isExternal = (vals?.volumeIsInternal == false)
                || (vals?.volumeIsEjectable == true)
                || (vals?.volumeIsRemovable == true)
            let bsdName = bsdNameForMountPoint(path)
            let driverIDs = resolveStorageDriverEntryIDs(mountPoint: path, knownBSDName: bsdName)
            result.append(CachedVolume(
                id: bsdName ?? path,
                name: name,
                mountPoint: path,
                isExternal: isExternal,
                connectionType: nil,
                deviceModel: nil,
                driverEntryIDs: driverIDs
            ))
        }
        if !result.contains(where: { $0.mountPoint == "/" }) {
            result.append(CachedVolume(id: "root", name: "Macintosh HD", mountPoint: "/", isExternal: false, connectionType: nil, deviceModel: nil, driverEntryIDs: resolveStorageDriverEntryIDs(mountPoint: "/")))
        }
        return result
    }

    private static func shouldIncludeMountPoint(_ path: String) -> Bool {
        if path == "/" { return true }
        let excludedPrefixes = [
            "/System/Volumes/",
            "/dev",
            "/private/var/vm",
            "/Volumes/.timemachine",
        ]
        for prefix in excludedPrefixes where path.hasPrefix(prefix) {
            return false
        }
        return path.hasPrefix("/Volumes/")
    }

    // MARK: - Block Storage I/O Statistics

    private struct BlockIOResult {
        var readRate: Double = 0
        var writeRate: Double = 0
        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        var readIOPS: Double = 0
        var writeIOPS: Double = 0
        var hasDeltas: Bool = false
        var ratesByDriverID: [UInt64: (readRate: Double, writeRate: Double)] = [:]
    }

    private func sampleBlockIO(now: Double) -> BlockIOResult {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOBlockStorageDriver"),
            &iterator
        ) == KERN_SUCCESS, iterator != 0 else {
            return BlockIOResult()
        }
        defer { IOObjectRelease(iterator) }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        var currentByEntry: [UInt64: DeviceIOCounters] = [:]
        var anonCounter: UInt64 = 1 << 63

        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            var entryID: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &entryID) != KERN_SUCCESS {
                entryID = anonCounter
                anonCounter &+= 1
            }
            if currentByEntry[entryID] != nil {
                continue
            }

            guard let statsRef = IORegistryEntryCreateCFProperty(
                service,
                "Statistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue(),
                  let stats = statsRef as? [String: Any] else {
                continue
            }

            let r = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            let w = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            let ro = (stats["Operations (Read)"] as? NSNumber)?.uint64Value ?? 0
            let wo = (stats["Operations (Write)"] as? NSNumber)?.uint64Value ?? 0
            currentByEntry[entryID] = DeviceIOCounters(read: r, write: w, readOps: ro, writeOps: wo)
            totalRead &+= r
            totalWrite &+= w
        }

        lock.lock()
        defer { lock.unlock() }

        let dt = now - lastIOTime
        var readRate = 0.0
        var writeRate = 0.0
        var readIOPS = 0.0
        var writeIOPS = 0.0
        var hasDeltas = false
        var ratesByDriverID: [UInt64: (readRate: Double, writeRate: Double)] = [:]

        if hasIOBaseline && dt > 0.05 && dt <= 3600.0 {
            hasDeltas = true
            var dRead: UInt64 = 0
            var dWrite: UInt64 = 0
            var dReadOps: UInt64 = 0
            var dWriteOps: UInt64 = 0
            for (entryID, curr) in currentByEntry {
                guard let prev = prevIOByEntry[entryID] else { continue }
                let dr = curr.read >= prev.read ? (curr.read - prev.read) : 0
                let dw = curr.write >= prev.write ? (curr.write - prev.write) : 0
                let dro = curr.readOps >= prev.readOps ? (curr.readOps - prev.readOps) : 0
                let dwo = curr.writeOps >= prev.writeOps ? (curr.writeOps - prev.writeOps) : 0
                dRead &+= dr
                dWrite &+= dw
                dReadOps &+= dro
                dWriteOps &+= dwo
                ratesByDriverID[entryID] = (Double(dr) / dt, Double(dw) / dt)
            }
            readRate = Double(dRead) / dt
            writeRate = Double(dWrite) / dt
            readIOPS = Double(dReadOps) / dt
            writeIOPS = Double(dWriteOps) / dt
        }

        prevIOByEntry = currentByEntry
        lastIOTime = now
        hasIOBaseline = true
        return BlockIOResult(
            readRate: readRate,
            writeRate: writeRate,
            totalRead: totalRead,
            totalWrite: totalWrite,
            readIOPS: readIOPS,
            writeIOPS: writeIOPS,
            hasDeltas: hasDeltas,
            ratesByDriverID: ratesByDriverID
        )
    }

    // MARK: - APFS / Multi-Driver Ancestor Resolution

    private static func bsdNameForMountPoint(_ mountPoint: String) -> String? {
        var fs = statfs()
        let ok = mountPoint.withCString { statfs($0, &fs) == 0 }
        guard ok else { return nil }
        let devPath = withUnsafePointer(to: fs.f_mntfromname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        guard !devPath.isEmpty else { return nil }
        let stripped = devPath.hasPrefix("/dev/") ? String(devPath.dropFirst(5)) : devPath
        return stripped.isEmpty ? nil : stripped
    }

    private static func resolveStorageDriverEntryIDs(mountPoint: String, knownBSDName: String? = nil) -> [UInt64] {
        guard let bsd = knownBSDName ?? bsdNameForMountPoint(mountPoint),
              let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsd) else {
            return []
        }
        return resolveStorageDriverEntryIDs(disk: disk, bsdName: bsd)
    }

    private static func resolveStorageDriverEntryIDs(disk: DADisk, bsdName: String) -> [UInt64] {
        var media = DADiskCopyIOMedia(disk)
        if media == 0, let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) {
            media = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        }
        guard media != 0 else { return [] }
        defer { IOObjectRelease(media) }

        // BFS up the kIOServicePlane ancestry to collect ALL IOBlockStorageDriver ancestors
        // (handles internal APFS, external APFS containers, and multi-driver Fusion Drives).
        var queue: [io_registry_entry_t] = []
        IOObjectRetain(media)
        queue.append(media)

        var visitedEntries = Set<UInt64>()
        var driverIDs: [UInt64] = []
        var driverSet = Set<UInt64>()
        var idx = 0
        let maxNodes = 64

        while idx < queue.count && idx < maxNodes {
            let current = queue[idx]
            idx += 1

            var entryID: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(current, &entryID) == KERN_SUCCESS {
                if !visitedEntries.insert(entryID).inserted {
                    continue
                }
                if IOObjectConformsTo(current, "IOBlockStorageDriver") != 0 {
                    if driverSet.insert(entryID).inserted {
                        driverIDs.append(entryID)
                    }
                    continue
                }
            }

            var parents: io_iterator_t = 0
            if IORegistryEntryGetParentIterator(current, kIOServicePlane, &parents) == KERN_SUCCESS, parents != 0 {
                defer { IOObjectRelease(parents) }
                while true {
                    let parent = IOIteratorNext(parents)
                    if parent == 0 { break }
                    if queue.count < maxNodes {
                        queue.append(parent)
                    } else {
                        IOObjectRelease(parent)
                    }
                }
            }
        }
        for node in queue {
            IOObjectRelease(node)
        }
        return driverIDs
    }

    // MARK: - Safe Read-Only SMART Details (Root-Disk NVMe Plugin + IORegistry Fallback)

    private static func resolveRootWholeDiskBSDName() -> String? {
        var fs = statfs()
        guard statfs("/", &fs) == 0 else { return nil }
        let devPath = withUnsafePointer(to: fs.f_mntfromname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        guard !devPath.isEmpty,
              let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, devPath) else {
            return nil
        }
        let whole = DADiskCopyWholeDisk(disk) ?? disk
        guard let cName = DADiskGetBSDName(whole) else { return nil }
        let name = String(cString: cName)
        return name.isEmpty ? nil : name
    }

    private func readSmartDetailsIfDue(now: Double, demand: DemandFlags, rootWholeBSD: String?) -> SmartDetails {
        let interactive = demand.contains(.popoverOpen) || demand.contains(.dashboardOpen)
        let api = demand.contains(.apiSubscribed)

        lock.lock()
        let elapsed = now - lastSmartTime
        let cached = cachedSmart
        let hasCache = lastSmartTime >= 0
        lock.unlock()

        if interactive {
            if hasCache && elapsed < 60.0 {
                return cached
            }
        } else if api {
            if hasCache && elapsed < 300.0 {
                return cached
            }
        } else {
            return cached
        }

        var details = SmartDetails()
        var nvme = StatNVMeSmartInfo()
        let nvmeOK: Bool
        if let bsd = rootWholeBSD {
            nvmeOK = bsd.withCString { cBSD in
                stat_read_nvme_smart_for_bsd(cBSD, &nvme)
            }
        } else {
            nvmeOK = stat_read_primary_nvme_smart(&nvme)
        }
        if nvmeOK, nvme.valid {
            let label = withUnsafePointer(to: nvme.productName) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: nvme.productName)) {
                    String(cString: $0)
                }
            }
            if nvme.temperatureC > 0 && nvme.temperatureC < 120 {
                details.temps[label.isEmpty ? "NVMe SSD" : label] = nvme.temperatureC
            }
            details.healthPercent = Int(nvme.healthPercent)
            details.powerCycles = Int(nvme.powerCycles)
            details.powerOnHours = Int(nvme.powerOnHours)
            details.availableSparePercent = Int(nvme.availableSparePercent)
            if nvme.totalReadBytes > 0 {
                details.totalReadBytes = nvme.totalReadBytes
            }
            if nvme.totalWrittenBytes > 0 {
                details.totalWrittenBytes = nvme.totalWrittenBytes
            }
        }

        var iterator: io_iterator_t = 0
        if details.temps.isEmpty, IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOBlockStorageDevice"),
            &iterator
        ) == KERN_SUCCESS, iterator != 0 {
            defer { IOObjectRelease(iterator) }
            while true {
                let service = IOIteratorNext(iterator)
                if service == 0 { break }
                defer { IOObjectRelease(service) }

                let tempKeys = ["Temperature", "SMART Temperature", "CurrentTemperature"]
                var foundTemp: Double?
                for key in tempKeys {
                    if let ref = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                       let num = ref as? NSNumber {
                        let raw = num.doubleValue
                        if raw > 200 && raw < 400 {
                            foundTemp = raw - 273.15
                        } else if raw > 0 && raw < 120 {
                            foundTemp = raw
                        }
                        if foundTemp != nil { break }
                    }
                }

                // Read optional read-only NVMe / SMART dictionary exposed directly in IORegistry.
                for dictKey in ["NVMeSMARTData", "SMART Data"] {
                    if let smartRef = IORegistryEntryCreateCFProperty(service, dictKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                       let smartDict = smartRef as? [String: Any] {
                        if foundTemp == nil, let t = (smartDict["Temperature"] as? NSNumber)?.doubleValue {
                            if t > 200 && t < 400 { foundTemp = t - 273.15 }
                            else if t > 0 && t < 120 { foundTemp = t }
                        }
                        if details.healthPercent == nil,
                           let used = (smartDict["PercentageUsed"] as? NSNumber)?.intValue, (0...100).contains(used) {
                            details.healthPercent = max(0, 100 - used)
                        }
                        if details.powerCycles == nil,
                           let pc = (smartDict["PowerCycles"] as? NSNumber)?.intValue, pc >= 0 {
                            details.powerCycles = pc
                        }
                        if details.powerOnHours == nil,
                           let poh = (smartDict["PowerOnHours"] as? NSNumber)?.intValue, poh >= 0 {
                            details.powerOnHours = poh
                        }
                        if details.availableSparePercent == nil,
                           let sp = (smartDict["AvailableSpare"] as? NSNumber)?.intValue, (0...100).contains(sp) {
                            details.availableSparePercent = sp
                        }
                        if details.totalReadBytes == nil,
                           let rUnits = (smartDict["DataUnitsRead"] as? NSNumber)?.uint64Value, rUnits > 0 {
                            details.totalReadBytes = rUnits &* 512_000
                        }
                        if details.totalWrittenBytes == nil,
                           let wUnits = (smartDict["DataUnitsWritten"] as? NSNumber)?.uint64Value, wUnits > 0 {
                            details.totalWrittenBytes = wUnits &* 512_000
                        }
                    }
                }

                if let temp = foundTemp {
                    var label = "Disk"
                    if let charDict = IORegistryEntryCreateCFProperty(
                        service,
                        "Device Characteristics" as CFString,
                        kCFAllocatorDefault,
                        0
                    )?.takeRetainedValue() as? [String: Any],
                       let product = charDict["Product Name"] as? String,
                       !product.isEmpty {
                        label = product.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    details.temps[label] = temp
                }
            }
        }

        lock.lock()
        cachedSmart = details
        lastSmartTime = now
        lock.unlock()
        return details
    }

    private func monotonicNow() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    // MARK: - C Callback Trampolines

    private static let diskAppearedCallback: DADiskAppearedCallback = { disk, context in
        guard let context else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
        box.owner?.handleDiskUpsert(disk)
    }

    private static let diskDisappearedCallback: DADiskDisappearedCallback = { disk, context in
        guard let context else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
        box.owner?.handleDiskRemoved(disk)
    }

    private static let diskDescriptionChangedCallback: DADiskDescriptionChangedCallback = { disk, _, context in
        guard let context else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
        box.owner?.handleDiskUpsert(disk)
    }
}
