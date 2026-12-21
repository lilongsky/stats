import CTelemetryBridge
import Foundation
import IOKit
import StatCore

public final class GPUProbe: @unchecked Sendable {
    internal struct GPUClientSample: Sendable, Equatable {
        let pid: Int32
        let name: String
        let gpuTimeNanos: UInt64
    }

    private let lock = NSLock()
    private var cachedName: String?
    private var cachedCoreCount: Int?
    private var prevClients: [UInt64: GPUClientSample] = [:]
    private var lastClientSampleTime: Double = -1000

    /// Invoked once when the first GPU process baseline is seeded so the caller
    /// can schedule a quick follow-up tick (~0.6s) while the GPU popover is open.
    public var onBaselineSeeded: (() -> Void)?

    public init() {}

    public func resetProcessBaselines() {
        lock.lock()
        prevClients.removeAll()
        lastClientSampleTime = -1000
        lock.unlock()
    }

    public func sample(demand: DemandFlags, temperatureC: Double? = nil, combineProcesses: Bool = true) -> GPUSnapshot {
        let wantProcesses = demand.contains(.processesRequested)
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator)

        var bestName: String?
        var coreCount: Int?
        var utilization = 0.0
        var renderer = 0.0
        var tiler = 0.0
        var memUsed: UInt64 = 0
        var memTotal: UInt64 = 0
        var foundUtil = false
        var detectedTemp: Double? = temperatureC
        var currentClients: [UInt64: GPUClientSample] = [:]

        if kr == KERN_SUCCESS && iterator != 0 {
            defer { IOObjectRelease(iterator) }

            while true {
                let service = IOIteratorNext(iterator)
                if service == 0 { break }
                defer { IOObjectRelease(service) }

                let name = readModelName(service: service)
                if bestName == nil || (name != nil && !(name?.isEmpty ?? true)) {
                    bestName = name
                }

                if let statsRef = IORegistryEntryCreateCFProperty(
                    service,
                    "PerformanceStatistics" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue(),
                   let stats = statsRef as? [String: Any] {
                    if let devUtil = numberValue(stats["Device Utilization %"]) ?? numberValue(stats["GPU Activity(%)"]) {
                        utilization = max(utilization, clampRatio(devUtil / 100.0))
                        foundUtil = true
                    }
                    if let renUtil = numberValue(stats["Renderer Utilization %"]) {
                        renderer = max(renderer, clampRatio(renUtil / 100.0))
                    }
                    if let tilUtil = numberValue(stats["Tiler Utilization %"]) {
                        tiler = max(tiler, clampRatio(tilUtil / 100.0))
                    }

                    let used = uint64Value(stats["In use system memory"])
                        ?? uint64Value(stats["In use system memory (driver)"])
                        ?? uint64Value(stats["vramUsedBytes"])
                        ?? 0
                    let alloc = uint64Value(stats["Alloc system memory"])
                        ?? uint64Value(stats["allocSystemMemory"])
                        ?? uint64Value(stats["vramTotalBytes"])
                        ?? 0

                    if used > memUsed { memUsed = used }
                    if alloc > memTotal { memTotal = alloc }

                    if detectedTemp == nil, let t = numberValue(stats["Temperature(C)"]) {
                        if t > 0 && t < 150 {
                            detectedTemp = t
                        }
                    }
                }

                if coreCount == nil,
                   let rawCores = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                   let c = numberValue(rawCores), c > 0 {
                    coreCount = Int(c)
                }

                if memTotal == 0,
                   let vramRef = IORegistryEntryCreateCFProperty(
                       service,
                       "VRAM,totalMB" as CFString,
                       kCFAllocatorDefault,
                       0
                   )?.takeRetainedValue(),
                   let mb = numberValue(vramRef), mb > 0 {
                    memTotal = UInt64(mb) * 1024 * 1024
                }

                #if arch(arm64)
                if wantProcesses {
                    collectClients(from: service, into: &currentClients)
                }
                #endif
            }
        }

        if memTotal < memUsed {
            memTotal = memUsed
        }

        let report = SharedIOReport.shared.sample()
        if !foundUtil, let active = report?.gpuActiveRatio {
            utilization = active
        }

        var topProcesses: [ProcessEntry] = []
        var shouldFireBaselineSeeded = false
        #if arch(arm64)
        if wantProcesses {
            let now = stat_monotonic_seconds()
            let previousSnapshot: [UInt64: GPUClientSample]
            let dt: Double
            lock.lock()
            previousSnapshot = prevClients
            dt = lastClientSampleTime > -100 ? (now - lastClientSampleTime) : 0
            shouldFireBaselineSeeded = previousSnapshot.isEmpty && !currentClients.isEmpty
            prevClients = currentClients
            lastClientSampleTime = now
            lock.unlock()

            if !previousSnapshot.isEmpty && dt > 0.05 && dt <= 15.0 {
                let perPID = Self.computeGPUProcessDeltas(previous: previousSnapshot, current: currentClients, dt: dt)
                if !perPID.isEmpty {
                    let ownerMap = ProcessSampler.shared.resolveProcessOwners(combineByApp: combineProcesses)
                    struct GroupedGPU {
                        var pid: Int32
                        var name: String
                        var gpuPercent: Double
                        var count: Int
                    }
                    var grouped: [Int32: GroupedGPU] = [:]
                    for (pid, info) in perPID {
                        let owner = ownerMap[pid]
                        let ownerPID = owner?.pid ?? pid
                        let ownerName = owner?.name ?? info.name
                        if var existing = grouped[ownerPID] {
                            existing.gpuPercent += info.gpuPercent
                            existing.count += 1
                            grouped[ownerPID] = existing
                        } else {
                            grouped[ownerPID] = GroupedGPU(
                                pid: ownerPID,
                                name: ownerName,
                                gpuPercent: info.gpuPercent,
                                count: 1
                            )
                        }
                    }
                    topProcesses = grouped.values
                        .filter { $0.gpuPercent >= 0.05 }
                        .sorted { $0.gpuPercent > $1.gpuPercent }
                        .prefix(15)
                        .map { g in
                            let label = g.count > 1 ? "\(g.name) (\(g.count))" : g.name
                            return ProcessEntry(
                                pid: g.pid,
                                name: label,
                                gpuPercent: min(100.0, g.gpuPercent)
                            )
                        }
                }
            }
        }
        #endif

        if shouldFireBaselineSeeded {
            onBaselineSeeded?()
        }

        let resolvedName: String
        let resolvedCores: Int?
        lock.lock()
        if let bestName, !bestName.isEmpty {
            cachedName = bestName
            resolvedName = bestName
        } else if let cached = cachedName {
            resolvedName = cached
        } else {
            resolvedName = "GPU"
        }
        if let coreCount {
            cachedCoreCount = coreCount
        }
        resolvedCores = cachedCoreCount
        lock.unlock()

        return GPUSnapshot(
            name: resolvedName,
            coreCount: resolvedCores,
            utilizationRatio: clampRatio(utilization),
            renderRatio: clampRatio(renderer),
            tilerRatio: clampRatio(tiler),
            memoryUsedBytes: memUsed,
            memoryTotalBytes: memTotal,
            temperatureC: detectedTemp,
            frequencyMHz: report?.gpuFreqMHz,
            powerWatts: report?.gpuPowerWatts,
            anePowerWatts: report?.anePowerWatts,
            dramPowerWatts: report?.dramPowerWatts,
            packagePowerWatts: report?.packagePowerWatts,
            topProcesses: topProcesses
        )
    }

    // MARK: - Pure IOKit IOAccelerator Client Usage (Zero Subprocesses)

    private func collectClients(from accelerator: io_object_t, into out: inout [UInt64: GPUClientSample]) {
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS, children != 0 else {
            return
        }
        defer { IOObjectRelease(children) }

        while true {
            let child = IOIteratorNext(children)
            if child == 0 { break }
            defer { IOObjectRelease(child) }

            var entryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(child, &entryID) == KERN_SUCCESS else { continue }
            var propsRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(child, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let props = propsRef?.takeRetainedValue() as? [String: Any],
                  let sample = Self.parseClient(props) else {
                continue
            }
            out[entryID] = sample
        }
    }

    internal static func parseClient(_ properties: [String: Any]) -> GPUClientSample? {
        guard let creator = properties["IOUserClientCreator"] as? String,
              creator.hasPrefix("pid "),
              let queues = properties["AppUsage"] as? [[String: Any]] else {
            return nil
        }
        let parts = creator.dropFirst(4).split(separator: ",", maxSplits: 1)
        guard let pidPart = parts.first,
              let pid = Int32(pidPart.trimmingCharacters(in: .whitespaces)),
              pid > 0 else {
            return nil
        }
        var totalTime: UInt64 = 0
        var foundTime = false
        for queue in queues {
            if let num = queue["accumulatedGPUTime"] as? NSNumber {
                totalTime &+= num.uint64Value
                foundTime = true
            }
        }
        guard foundTime else { return nil }
        let name = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "pid \(pid)"
        return GPUClientSample(pid: pid, name: name.isEmpty ? "pid \(pid)" : name, gpuTimeNanos: totalTime)
    }

    internal static func computeGPUProcessDeltas(
        previous: [UInt64: GPUClientSample],
        current: [UInt64: GPUClientSample],
        dt: Double
    ) -> [Int32: (name: String, gpuPercent: Double)] {
        guard dt > 0.05 else { return [:] }
        let denom = dt * 1_000_000_000.0
        var perPID: [Int32: (name: String, gpuPercent: Double)] = [:]
        for (entryID, curr) in current {
            guard let prev = previous[entryID], prev.pid == curr.pid else { continue }
            guard curr.gpuTimeNanos >= prev.gpuTimeNanos else { continue }
            let deltaNanos = Double(curr.gpuTimeNanos - prev.gpuTimeNanos)
            let pct = (deltaNanos / denom) * 100.0
            guard pct.isFinite, pct > 0 else { continue }
            if let existing = perPID[curr.pid] {
                perPID[curr.pid] = (existing.name, min(100.0, existing.gpuPercent + pct))
            } else {
                perPID[curr.pid] = (curr.name, min(100.0, pct))
            }
        }
        return perPID
    }

    private func readModelName(service: io_object_t) -> String? {
        if let prop = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
            if let str = prop as? String, !str.isEmpty {
                return str
            }
            if let data = prop as? Data, !data.isEmpty {
                let trimmed = data.prefix(while: { $0 != 0 })
                if let str = String(data: trimmed, encoding: .utf8), !str.isEmpty {
                    return str
                }
            }
        }

        var parent: io_registry_entry_t = 0
        if IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS && parent != 0 {
            defer { IOObjectRelease(parent) }
            if let prop = IORegistryEntryCreateCFProperty(parent, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                if let str = prop as? String, !str.isEmpty {
                    return str
                }
                if let data = prop as? Data, !data.isEmpty {
                    let trimmed = data.prefix(while: { $0 != 0 })
                    if let str = String(data: trimmed, encoding: .utf8), !str.isEmpty {
                        return str
                    }
                }
            }
        }

        var className = [CChar](repeating: 0, count: 128)
        if IOObjectGetClass(service, &className) == KERN_SUCCESS {
            let name = String(cString: className)
            if !name.isEmpty {
                if name.lowercased().hasPrefix("agxaccelerator") {
                    return "Apple GPU"
                }
                return name
            }
        }
        return nil
    }

    private func clampRatio(_ value: Double) -> Double {
        min(1, max(0, value))
    }

    private func numberValue(_ raw: Any?) -> Double? {
        if let n = raw as? NSNumber { return n.doubleValue }
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let u = raw as? UInt64 { return Double(u) }
        return nil
    }

    private func uint64Value(_ raw: Any?) -> UInt64? {
        if let n = raw as? NSNumber {
            let val = n.int64Value
            return val >= 0 ? UInt64(val) : nil
        }
        if let u = raw as? UInt64 { return u }
        if let i = raw as? Int, i >= 0 { return UInt64(i) }
        return nil
    }
}
