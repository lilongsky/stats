import Foundation
import IOKit
import StatCore

public final class GPUProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedName: String?
    private var cachedCoreCount: Int?

    public init() {}

    public func sample(demand: DemandFlags, temperatureC: Double? = nil) -> GPUSnapshot {
        _ = demand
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
            }
        }

        if memTotal < memUsed {
            memTotal = memUsed
        }

        let report = SharedIOReport.shared.sample()
        if !foundUtil, let active = report?.gpuActiveRatio {
            utilization = active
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
            packagePowerWatts: report?.packagePowerWatts
        )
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
