import CTelemetryBridge
import Darwin
import Foundation
import IOKit
import StatCore

public final class CPUProbe: @unchecked Sendable {
    private struct CoreTicks {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64
    }

    struct ClusterSpec: Sendable, Equatable {
        let id: String          // "E", "P", "S", etc.
        let name: String        // "Efficiency", "Performance", "Super", etc.
        let shortLabel: String  // "E", "P", "S"
        let coreIndices: [Int]  // sorted logical CPU indices belonging to this cluster
    }

    struct CoreTopology: Sendable, Equatable {
        let clusters: [ClusterSpec] // ordered lowest-power to highest-power (e.g. E -> P -> S)
        let eCoreCount: Int
        let pCoreCount: Int         // total non-Efficiency cores for legacy 2-bucket compatibility
    }

    private let lock = NSLock()
    private let hostPort: mach_port_t
    private var previousTicks: [CoreTicks] = []
    private let logicalCoreCount: Int
    private let physicalCoreCount: Int
    private let modelName: String
    private let topology: CoreTopology

    public init() {
        self.hostPort = mach_host_self()
        self.logicalCoreCount = max(1, Self.readIntSysctl("hw.logicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount)
        self.physicalCoreCount = max(1, Self.readIntSysctl("hw.physicalcpu") ?? self.logicalCoreCount)
        let brand = Self.readStringSysctl("machdep.cpu.brand_string")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let brand, !brand.isEmpty {
            self.modelName = brand
        } else {
            self.modelName = Self.readStringSysctl("hw.model") ?? "CPU"
        }
        self.topology = Self.detectTopology(totalCores: self.logicalCoreCount)
    }

    deinit {
        mach_port_deallocate(mach_task_self_, hostPort)
    }

    public func sample(demand: DemandFlags, temperatureC: Double? = nil, combineProcesses: Bool = true) -> CPUSnapshot {
        let ticks = readProcessorTicks()
        let load = readLoadAverage()
        let uptime = Self.readUptimeSeconds()
        let report = SharedIOReport.shared.sample()

        var userRatio = 0.0
        var systemRatio = 0.0
        var idleRatio = 1.0
        var totalRatio = 0.0
        var perCore: [Float] = []

        lock.lock()
        if !ticks.isEmpty && previousTicks.count == ticks.count {
            var sumUser: Double = 0
            var sumSys: Double = 0
            var sumIdle: Double = 0
            var sumNice: Double = 0
            perCore.reserveCapacity(ticks.count)

            for i in 0..<ticks.count {
                let curr = ticks[i]
                let prev = previousTicks[i]
                let dUser = curr.user >= prev.user ? Double(curr.user - prev.user) : 0
                let dSys = curr.system >= prev.system ? Double(curr.system - prev.system) : 0
                let dIdle = curr.idle >= prev.idle ? Double(curr.idle - prev.idle) : 0
                let dNice = curr.nice >= prev.nice ? Double(curr.nice - prev.nice) : 0
                let total = dUser + dSys + dIdle + dNice

                sumUser += dUser
                sumSys += dSys
                sumIdle += dIdle
                sumNice += dNice

                if total > 0 {
                    let busy = (dUser + dSys + dNice) / total
                    perCore.append(Float(min(1, max(0, busy))))
                } else {
                    perCore.append(0)
                }
            }

            let grandTotal = sumUser + sumSys + sumIdle + sumNice
            if grandTotal > 0 {
                userRatio = min(1, max(0, (sumUser + sumNice) / grandTotal))
                systemRatio = min(1, max(0, sumSys / grandTotal))
                idleRatio = min(1, max(0, sumIdle / grandTotal))
                totalRatio = min(1, max(0, userRatio + systemRatio))
            }
        } else if !ticks.isEmpty {
            perCore = Array(repeating: 0, count: ticks.count)
        }
        previousTicks = ticks
        lock.unlock()

        var clusterMetrics: [CPUClusterMetric] = []
        var eCoreAvg: Double?
        var pCoreAvg: Double?
        if topology.clusters.count >= 2 && !perCore.isEmpty {
            var eSum = 0.0, eCnt = 0
            var pSum = 0.0, pCnt = 0
            clusterMetrics.reserveCapacity(topology.clusters.count)
            for spec in topology.clusters {
                var sum = 0.0
                var cnt = 0
                for idx in spec.coreIndices where idx >= 0 && idx < perCore.count {
                    sum += Double(perCore[idx])
                    cnt += 1
                }
                let avg = cnt > 0 ? (sum / Double(cnt)) : 0.0
                clusterMetrics.append(
                    CPUClusterMetric(
                        id: spec.id,
                        name: spec.name,
                        shortLabel: spec.shortLabel,
                        coreCount: spec.coreIndices.count,
                        averageRatio: avg,
                        coreIndices: spec.coreIndices
                    )
                )
                if spec.shortLabel == "E" || spec.name.lowercased().contains("efficiency") {
                    eSum += sum
                    eCnt += cnt
                } else {
                    pSum += sum
                    pCnt += cnt
                }
            }
            if eCnt > 0 { eCoreAvg = eSum / Double(eCnt) }
            if pCnt > 0 { pCoreAvg = pSum / Double(pCnt) }
        }

        let pkgPower = report?.packagePowerWatts
        var sysPower: Double?
        var pstr = 0.0
        if stat_smc_read_double("PSTR", &pstr), pstr.isFinite, pstr >= 0.1, pstr <= 400.0 {
            sysPower = pstr
        }

        let topProcesses: [ProcessEntry] = demand.contains(.processesRequested)
            ? ProcessSampler.shared.topProcesses(limit: 15, sortBy: .cpu, combineByApp: combineProcesses)
            : []

        return CPUSnapshot(
            totalRatio: totalRatio,
            userRatio: userRatio,
            systemRatio: systemRatio,
            idleRatio: idleRatio,
            perCore: perCore,
            clusters: clusterMetrics,
            eCoreAverage: eCoreAvg,
            pCoreAverage: pCoreAvg,
            load1: load.0,
            load5: load.1,
            load15: load.2,
            frequencyMHz: report?.cpuFreqMHz,
            powerWatts: report?.cpuPowerWatts,
            packagePowerWatts: pkgPower,
            systemPowerWatts: sysPower,
            temperatureC: temperatureC,
            uptimeSeconds: uptime,
            coreCount: ticks.isEmpty ? logicalCoreCount : ticks.count,
            physicalCoreCount: physicalCoreCount,
            eCoreCount: topology.eCoreCount,
            pCoreCount: topology.pCoreCount,
            modelName: modelName,
            topProcesses: topProcesses
        )
    }

    private func readProcessorTicks() -> [CoreTicks] {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let result = host_processor_info(
            hostPort,
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard result == KERN_SUCCESS, let info = cpuInfo else {
            return []
        }

        defer {
            let byteSize = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteSize)
        }

        let cpuCount = Int(numCPUs)
        let stride = Int(CPU_STATE_MAX)
        guard cpuCount > 0, Int(numCPUInfo) >= cpuCount * stride else {
            return []
        }

        var ticks: [CoreTicks] = []
        ticks.reserveCapacity(cpuCount)
        for i in 0..<cpuCount {
            let base = i * stride
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            ticks.append(CoreTicks(user: user, system: system, idle: idle, nice: nice))
        }
        return ticks
    }

    private func readLoadAverage() -> (Double, Double, Double) {
        var loads = [Double](repeating: 0, count: 3)
        let count = getloadavg(&loads, 3)
        guard count == 3 else { return (0, 0, 0) }
        return (loads[0], loads[1], loads[2])
    }

    private static func readUptimeSeconds() -> TimeInterval {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &bootTime, &size, nil, 0) == 0 else { return 0 }
        let bootTS = Double(bootTime.tv_sec) + Double(bootTime.tv_usec) / 1_000_000.0
        return max(0, Date().timeIntervalSince1970 - bootTS)
    }

    private static func readIntSysctl(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    private static func readStringSysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    private static func shortLabel(forName name: String, fallbackCode: String) -> String {
        let lower = name.lowercased()
        if lower.contains("efficiency") { return "E" }
        if lower.contains("super") { return "S" }
        if lower.contains("performance") { return "P" }
        if lower.contains("medium") { return "M" }
        if let ch = fallbackCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().first {
            return String(ch)
        }
        if let ch = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().first {
            return String(ch)
        }
        return "C"
    }

    private static func defaultName(forCode code: String) -> String {
        switch code.uppercased() {
        case "E": return "Efficiency"
        case "M": return "Medium"
        case "P": return "Performance"
        case "S": return "Super"
        default: return code.uppercased()
        }
    }

    private static func iokitCodeRank(_ code: String, hasS: Bool, hasM: Bool) -> Int {
        let c = code.uppercased()
        if hasS {
            switch c {
            case "S": return 0
            case "P": return 1
            case "M": return 2
            case "E": return 3
            default: return 2
            }
        } else if hasM {
            // Apple M6 uses "P" for 2 Super cores, "M" for 4 Performance cores, "E" for 6 Efficiency cores.
            switch c {
            case "P": return 0
            case "M": return 1
            case "E": return 2
            default: return 1
            }
        } else {
            switch c {
            case "P": return 0
            case "E": return 1
            default: return 1
            }
        }
    }

    private static func nameHintMatchesCode(name: String, code: String) -> Bool {
        let lower = name.lowercased()
        switch code.uppercased() {
        case "E": return lower.contains("efficiency")
        case "S": return lower.contains("super")
        case "M": return lower.contains("medium") || lower.contains("performance")
        case "P": return lower.contains("performance") || lower.contains("super")
        default: return false
        }
    }

    private static func buildTopology(fromLowestToHighest specs: [ClusterSpec]) -> CoreTopology {
        guard specs.count >= 2 else {
            return CoreTopology(clusters: [], eCoreCount: 0, pCoreCount: 0)
        }
        var eCount = 0
        var pCount = 0
        for s in specs {
            if s.shortLabel == "E" || s.name.lowercased().contains("efficiency") {
                eCount += s.coreIndices.count
            } else {
                pCount += s.coreIndices.count
            }
        }
        return CoreTopology(clusters: specs, eCoreCount: eCount, pCoreCount: pCount)
    }

    static func resolveTopology(
        totalCores: Int,
        iokitClustersByID: [Int: String],
        perfLevels: [(name: String, count: Int)]
    ) -> CoreTopology {
        let validPerfLevels = perfLevels.filter { $0.count > 0 }
        let perfTotal = validPerfLevels.reduce(0) { $0 + $1.count }

        // Case A: IOKit has cluster-type for all logical cores.
        if totalCores > 0 && iokitClustersByID.count == totalCores {
            var grouped: [String: [Int]] = [:]
            for (lid, rawCode) in iokitClustersByID {
                let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                guard !code.isEmpty else { continue }
                grouped[code, default: []].append(lid)
            }
            if grouped.values.reduce(0, { $0 + $1.count }) == totalCores {
                if grouped.count <= 1 {
                    return CoreTopology(clusters: [], eCoreCount: 0, pCoreCount: 0)
                }
                let codes = Set(grouped.keys)
                let hasS = codes.contains("S")
                let hasM = codes.contains("M")
                let sortedGroups: [(code: String, ids: [Int])] = grouped
                    .map { (code: $0.key, ids: $0.value.sorted()) }
                    .sorted {
                        let r0 = iokitCodeRank($0.code, hasS: hasS, hasM: hasM)
                        let r1 = iokitCodeRank($1.code, hasS: hasS, hasM: hasM)
                        if r0 != r1 { return r0 < r1 }
                        return ($0.ids.first ?? 0) > ($1.ids.first ?? 0)
                    }

                var highToLowSpecs: [ClusterSpec] = []
                if validPerfLevels.count == sortedGroups.count && perfTotal == totalCores {
                    if zip(sortedGroups, validPerfLevels).allSatisfy({ $0.ids.count == $1.count }) {
                        for (g, pl) in zip(sortedGroups, validPerfLevels) {
                            let label = shortLabel(forName: pl.name, fallbackCode: g.code)
                            highToLowSpecs.append(ClusterSpec(id: label, name: pl.name, shortLabel: label, coreIndices: g.ids))
                        }
                    } else {
                        // Greedy match by (name hint && count), then remaining by count.
                        var usedPerf = Array(repeating: false, count: validPerfLevels.count)
                        var matched = Array<ClusterSpec?>(repeating: nil, count: sortedGroups.count)
                        for (gi, g) in sortedGroups.enumerated() {
                            if let pi = validPerfLevels.indices.first(where: { !usedPerf[$0] && validPerfLevels[$0].count == g.ids.count && nameHintMatchesCode(name: validPerfLevels[$0].name, code: g.code) }) {
                                usedPerf[pi] = true
                                let pl = validPerfLevels[pi]
                                let label = shortLabel(forName: pl.name, fallbackCode: g.code)
                                matched[gi] = ClusterSpec(id: label, name: pl.name, shortLabel: label, coreIndices: g.ids)
                            }
                        }
                        for (gi, g) in sortedGroups.enumerated() where matched[gi] == nil {
                            if let pi = validPerfLevels.indices.first(where: { !usedPerf[$0] && validPerfLevels[$0].count == g.ids.count }) {
                                usedPerf[pi] = true
                                let pl = validPerfLevels[pi]
                                let label = shortLabel(forName: pl.name, fallbackCode: g.code)
                                matched[gi] = ClusterSpec(id: label, name: pl.name, shortLabel: label, coreIndices: g.ids)
                            }
                        }
                        if matched.allSatisfy({ $0 != nil }) {
                            highToLowSpecs = matched.compactMap { $0 }
                        } else {
                            highToLowSpecs = sortedGroups.map { g in
                                let name = defaultName(forCode: g.code)
                                let label = shortLabel(forName: name, fallbackCode: g.code)
                                return ClusterSpec(id: label, name: name, shortLabel: label, coreIndices: g.ids)
                            }
                        }
                    }
                } else {
                    highToLowSpecs = sortedGroups.map { g in
                        let name = defaultName(forCode: g.code)
                        let label = shortLabel(forName: name, fallbackCode: g.code)
                        return ClusterSpec(id: label, name: name, shortLabel: label, coreIndices: g.ids)
                    }
                }

                // Reverse so clusters are ordered lowest-power to highest-power (e.g. E -> P -> S).
                return buildTopology(fromLowestToHighest: Array(highToLowSpecs.reversed()))
            }
        }

        // Case B: IOKit incomplete/unavailable, fall back to sysctl perflevels (lowest -> highest).
        if validPerfLevels.count >= 2 && perfTotal == totalCores {
            var specs: [ClusterSpec] = []
            var offset = 0
            for pl in validPerfLevels.reversed() {
                let label = shortLabel(forName: pl.name, fallbackCode: "")
                let indices = Array(offset..<(offset + pl.count))
                specs.append(ClusterSpec(id: label, name: pl.name, shortLabel: label, coreIndices: indices))
                offset += pl.count
            }
            return buildTopology(fromLowestToHighest: specs)
        }

        // Case C: Homogeneous / single perflevel / Intel.
        return CoreTopology(clusters: [], eCoreCount: 0, pCoreCount: 0)
    }

    private static func detectTopology(totalCores: Int) -> CoreTopology {
        var clusterByID: [Int: String] = [:]
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPlatformDevice"), &iterator) == KERN_SUCCESS,
           iterator != 0 {
            defer { IOObjectRelease(iterator) }
            while true {
                let entry = IOIteratorNext(iterator)
                if entry == 0 { break }
                defer { IOObjectRelease(entry) }

                guard let nameData = IORegistryEntryCreateCFProperty(entry, "name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data else {
                    continue
                }
                let rawName = String(decoding: nameData.prefix(while: { $0 != 0 }), as: UTF8.self)
                guard rawName.hasPrefix("cpu"), rawName.count > 3, let nameIdx = Int(rawName.dropFirst(3)) else {
                    continue
                }
                let logicalID: Int
                if let lidRef = IORegistryEntryCreateCFProperty(entry, "logical-cpu-id" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber {
                    logicalID = lidRef.intValue
                } else {
                    logicalID = nameIdx
                }
                if let cData = IORegistryEntryCreateCFProperty(entry, "cluster-type" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data {
                    let cStr = String(decoding: cData.prefix(while: { $0 != 0 }), as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .uppercased()
                    if !cStr.isEmpty {
                        clusterByID[logicalID] = cStr
                    }
                }
            }
        }

        var perfLevels: [(name: String, count: Int)] = []
        if let levels = readIntSysctl("hw.nperflevels"), levels >= 1 {
            perfLevels.reserveCapacity(levels)
            for idx in 0..<levels {
                let name = readStringSysctl("hw.perflevel\(idx).name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let count = readIntSysctl("hw.perflevel\(idx).logicalcpu") ?? 0
                perfLevels.append((name: name, count: count))
            }
        }

        return resolveTopology(totalCores: totalCores, iokitClustersByID: clusterByID, perfLevels: perfLevels)
    }
}
