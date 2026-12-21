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

    private enum ClusterType: Sendable {
        case efficiency
        case performance
        case superOrMedium
        case unknown
    }

    private struct CoreTopology {
        let eCoreCount: Int
        let pCoreCount: Int
        let clusters: [ClusterType]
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

        var eCoreAvg: Double?
        var pCoreAvg: Double?
        if topology.clusters.count == perCore.count && topology.eCoreCount > 0 && topology.pCoreCount > 0 {
            var eSum = 0.0, eCnt = 0
            var pSum = 0.0, pCnt = 0
            for i in 0..<perCore.count {
                switch topology.clusters[i] {
                case .efficiency:
                    eSum += Double(perCore[i])
                    eCnt += 1
                case .performance, .superOrMedium:
                    pSum += Double(perCore[i])
                    pCnt += 1
                case .unknown:
                    break
                }
            }
            if eCnt > 0 { eCoreAvg = eSum / Double(eCnt) }
            if pCnt > 0 { pCoreAvg = pSum / Double(pCnt) }
        } else if topology.eCoreCount > 0 && topology.pCoreCount > 0 &&
                    (topology.eCoreCount + topology.pCoreCount) == perCore.count {
            let eSlice = perCore[0..<topology.eCoreCount]
            let pSlice = perCore[topology.eCoreCount..<perCore.count]
            eCoreAvg = Double(eSlice.reduce(0, +)) / Double(eSlice.count)
            pCoreAvg = Double(pSlice.reduce(0, +)) / Double(pSlice.count)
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

    private static func detectTopology(totalCores: Int) -> CoreTopology {
        var clusterByID: [Int: ClusterType] = [:]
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
                var cluster: ClusterType = .unknown
                if let cData = IORegistryEntryCreateCFProperty(entry, "cluster-type" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data {
                    let cStr = String(decoding: cData.prefix(while: { $0 != 0 }), as: UTF8.self).uppercased()
                    switch cStr {
                    case "E": cluster = .efficiency
                    case "P": cluster = .performance
                    case "M", "S": cluster = .superOrMedium
                    default: cluster = .unknown
                    }
                }
                if cluster != .unknown {
                    clusterByID[logicalID] = cluster
                }
            }
        }

        if clusterByID.count == totalCores && totalCores > 0 {
            let clusters = (0..<totalCores).map { clusterByID[$0] ?? .unknown }
            let eCount = clusters.filter { $0 == .efficiency }.count
            let pCount = clusters.filter { $0 == .performance || $0 == .superOrMedium }.count
            if eCount + pCount == totalCores {
                return CoreTopology(eCoreCount: eCount, pCoreCount: pCount, clusters: clusters)
            }
        }

        guard let levels = readIntSysctl("hw.nperflevels"), levels >= 2 else {
            return CoreTopology(eCoreCount: 0, pCoreCount: 0, clusters: [])
        }
        var eCount = 0
        var pCount = 0
        for idx in 0..<levels {
            let name = (readStringSysctl("hw.perflevel\(idx).name") ?? "").lowercased()
            let count = readIntSysctl("hw.perflevel\(idx).logicalcpu") ?? 0
            if name.contains("efficiency") {
                eCount += count
            } else {
                pCount += count
            }
        }
        guard eCount + pCount == totalCores else {
            return CoreTopology(eCoreCount: 0, pCoreCount: 0, clusters: [])
        }
        return CoreTopology(eCoreCount: eCount, pCoreCount: pCount, clusters: [])
    }
}
