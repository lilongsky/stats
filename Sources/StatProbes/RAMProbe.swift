import Darwin
import Foundation
import StatCore

public final class RAMProbe: @unchecked Sendable {
    private let hostPort: mach_port_t
    private let pageSize: UInt64
    private let totalBytes: UInt64

    public init() {
        let host = mach_host_self()
        self.hostPort = host
        var ps: vm_size_t = 0
        if host_page_size(host, &ps) == KERN_SUCCESS && ps > 0 {
            self.pageSize = UInt64(ps)
        } else {
            self.pageSize = 16384
        }
        self.totalBytes = SystemMetadata.physicalMemoryBytes
    }

    deinit {
        mach_port_deallocate(mach_task_self_, hostPort)
    }

    public func sample(demand: DemandFlags, combineProcesses: Bool = true) -> RAMSnapshot {
        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)

        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }

        var activeBytes: UInt64 = 0
        var inactiveBytes: UInt64 = 0
        var wiredBytes: UInt64 = 0
        var compressedBytes: UInt64 = 0
        var purgeableBytes: UInt64 = 0
        var freeBytes: UInt64 = 0
        var appBytes: UInt64 = 0
        var cacheBytes: UInt64 = 0
        var usedBytes: UInt64 = 0
        var pageIns: UInt64 = 0
        var pageOuts: UInt64 = 0

        if kr == KERN_SUCCESS {
            activeBytes = UInt64(vmStats.active_count) * pageSize
            let speculativeBytes = UInt64(vmStats.speculative_count) * pageSize
            inactiveBytes = UInt64(vmStats.inactive_count) * pageSize
            wiredBytes = UInt64(vmStats.wire_count) * pageSize
            compressedBytes = UInt64(vmStats.compressor_page_count) * pageSize
            purgeableBytes = UInt64(vmStats.purgeable_count) * pageSize
            let externalBytes = UInt64(vmStats.external_page_count) * pageSize
            pageIns = UInt64(vmStats.pageins)
            pageOuts = UInt64(vmStats.pageouts)

            // Match legacy Stats & macOS Activity Monitor formulas so:
            //   usedBytes + freeBytes == totalBytes
            //   appBytes + wiredBytes + compressedBytes == usedBytes
            //   cacheBytes == purgeableBytes + externalBytes
            cacheBytes = purgeableBytes &+ externalBytes
            let grossUsed = activeBytes &+ inactiveBytes &+ speculativeBytes &+ wiredBytes &+ compressedBytes
            let rawUsed = grossUsed > cacheBytes ? (grossUsed - cacheBytes) : 0
            usedBytes = min(totalBytes, rawUsed)
            freeBytes = totalBytes >= usedBytes ? (totalBytes - usedBytes) : 0
            let wiredAndCompressed = wiredBytes &+ compressedBytes
            appBytes = usedBytes >= wiredAndCompressed ? (usedBytes - wiredAndCompressed) : 0
        }

        let (swapUsed, swapTotal) = readSwapUsage()
        let pressure = readPressureLevel()
        let pressurePercent = readPressurePercent()

        let topProcesses: [ProcessEntry] = demand.contains(.processesRequested)
            ? ProcessSampler.shared.topProcesses(limit: 15, sortBy: .memory, combineByApp: combineProcesses)
            : []

        return RAMSnapshot(
            usedBytes: usedBytes,
            activeBytes: activeBytes,
            inactiveBytes: inactiveBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            purgeableBytes: purgeableBytes,
            freeBytes: freeBytes,
            totalBytes: totalBytes,
            appBytes: appBytes,
            cacheBytes: cacheBytes,
            swapUsedBytes: swapUsed,
            swapTotalBytes: swapTotal,
            pageIns: pageIns,
            pageOuts: pageOuts,
            pressureLevel: pressure,
            pressurePercent: pressurePercent,
            topProcesses: topProcesses
        )
    }

    private func readSwapUsage() -> (used: UInt64, total: UInt64) {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else {
            return (0, 0)
        }
        return (swap.xsu_used, swap.xsu_total)
    }

    private func readPressureLevel() -> MemoryPressureLevel {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .normal
        }
        switch level {
        case 4:
            return .critical
        case 2:
            return .warn
        default:
            return .normal
        }
    }

    private func readPressurePercent() -> Int? {
        var memoryLevel: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &memoryLevel, &size, nil, 0) == 0,
              size == MemoryLayout<Int32>.size,
              (0...100).contains(memoryLevel) else {
            return nil
        }
        return 100 - Int(memoryLevel)
    }
}
