import AppKit
import CTelemetryBridge
import Foundation
import StatCore

public enum ProcessSort: Sendable {
    case cpu
    case memory
    case diskIO
}

/// Thread-safe, zero-fork process sampler backed by `libproc` (`stat_list_processes`).
/// Uses `ri_phys_footprint` to match macOS Activity Monitor's Memory column,
/// and groups nested helper/renderer `.app` bundles and child processes under
/// their outermost owning application.
public final class ProcessSampler: @unchecked Sendable {
    public static let shared = ProcessSampler()

    internal struct RawEntry: Sendable {
        let pid: Int32
        let ppid: Int32
        let name: String
        let outerAppPath: String
        let cpuPercent: Double
        let memoryBytes: UInt64
        let diskReadBytesPerSec: Double
        let diskWriteBytesPerSec: Double
    }

    internal struct RunningAppInfo: Sendable {
        let pid: Int32
        let name: String
        let bundlePath: String
        let outerAppPath: String
        let isRegular: Bool
    }

    private struct PreviousSample {
        let totalCPUNanos: UInt64
        let diskReadBytes: UInt64
        let diskWriteBytes: UInt64
    }

    private let lock = NSLock()
    private let cacheTTL: Double
    private var capacity = 2048
    private let maxCapacity = 16384
    private var buffer: [StatRawProcess]
    private var previous: [Int32: PreviousSample] = [:]
    private var lastSampleTime: Double = -1000
    private var cachedEntries: [RawEntry] = []
    private var cachedRunningApps: [RunningAppInfo] = []

    public init(cacheTTL: Double = 0.5) {
        self.cacheTTL = max(0.05, cacheTTL)
        self.buffer = Array(repeating: StatRawProcess(), count: 2048)
    }

    public func topProcesses(limit: Int = 8, sortBy: ProcessSort, combineByApp: Bool = false) -> [ProcessEntry] {
        guard limit > 0 else { return [] }
        let (rawEntries, runningApps) = sampleEntries()
        guard !rawEntries.isEmpty else { return [] }

        let entries: [ProcessEntry]
        if combineByApp {
            entries = Self.groupProcesses(
                rawEntries: rawEntries,
                runningApps: runningApps,
                activeProcessorCount: SystemMetadata.activeProcessorCount
            )
        } else {
            var appNamesByPID: [Int32: String] = Dictionary(minimumCapacity: runningApps.count)
            for app in runningApps {
                appNamesByPID[app.pid] = app.name
            }
            entries = rawEntries.map { r in
                ProcessEntry(
                    pid: r.pid,
                    name: appNamesByPID[r.pid] ?? r.name,
                    cpuPercent: r.cpuPercent,
                    memoryBytes: r.memoryBytes,
                    diskReadBytesPerSec: r.diskReadBytesPerSec,
                    diskWriteBytesPerSec: r.diskWriteBytesPerSec
                )
            }
        }

        let sorted: [ProcessEntry]
        switch sortBy {
        case .cpu:
            sorted = entries.sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.memoryBytes > rhs.memoryBytes
            }
        case .memory:
            sorted = entries.sorted { lhs, rhs in
                if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
                return lhs.cpuPercent > rhs.cpuPercent
            }
        case .diskIO:
            sorted = entries.sorted { lhs, rhs in
                let lTotal = lhs.diskReadBytesPerSec + lhs.diskWriteBytesPerSec
                let rTotal = rhs.diskReadBytesPerSec + rhs.diskWriteBytesPerSec
                if lTotal != rTotal { return lTotal > rTotal }
                return lhs.memoryBytes > rhs.memoryBytes
            }
        }

        if sorted.count <= limit {
            return sorted
        }
        return Array(sorted.prefix(limit))
    }

    internal static func extractOutermostAppPath(from rawPath: String) -> String {
        guard !rawPath.isEmpty else { return "" }
        if let range = rawPath.range(of: ".app/") {
            return String(rawPath[..<range.lowerBound]) + ".app"
        }
        if rawPath.hasSuffix(".app") {
            return rawPath
        }
        return ""
    }

    public func resolveProcessOwners(combineByApp: Bool) -> [Int32: (pid: Int32, name: String)] {
        let (rawEntries, runningApps) = sampleEntries()
        guard !rawEntries.isEmpty else { return [:] }
        return Self.buildOwnerMap(rawEntries: rawEntries, runningApps: runningApps, combineByApp: combineByApp)
    }

    internal static func buildOwnerMap(
        rawEntries: [RawEntry],
        runningApps: [RunningAppInfo],
        combineByApp: Bool
    ) -> [Int32: (pid: Int32, name: String)] {
        if !combineByApp {
            var appNamesByPID: [Int32: String] = Dictionary(minimumCapacity: runningApps.count)
            for app in runningApps {
                appNamesByPID[app.pid] = app.name
            }
            var map: [Int32: (pid: Int32, name: String)] = Dictionary(minimumCapacity: rawEntries.count)
            for r in rawEntries {
                map[r.pid] = (r.pid, appNamesByPID[r.pid] ?? r.name)
            }
            return map
        }

        // Build canonical owner per outermost .app bundle path:
        // prefer exact bundlePath == outerAppPath && isRegular, then exact bundlePath == outerAppPath, then lowest PID.
        struct CanonicalCandidate {
            let pid: Int32
            let name: String
            let priority: Int // higher is better
        }
        var canonicalByOuterPath: [String: CanonicalCandidate] = [:]
        var appByPID: [Int32: RunningAppInfo] = Dictionary(minimumCapacity: runningApps.count)

        for app in runningApps {
            appByPID[app.pid] = app
            let outer = app.outerAppPath
            guard !outer.isEmpty else { continue }
            let exactMatch = (app.bundlePath == outer)
            let priority = (exactMatch && app.isRegular) ? 3 : (exactMatch ? 2 : 1)
            if let existing = canonicalByOuterPath[outer] {
                if priority > existing.priority || (priority == existing.priority && app.pid < existing.pid) {
                    canonicalByOuterPath[outer] = CanonicalCandidate(pid: app.pid, name: app.name, priority: priority)
                }
            } else {
                canonicalByOuterPath[outer] = CanonicalCandidate(pid: app.pid, name: app.name, priority: priority)
            }
        }

        // Track fallback lowest PID & display name for standalone .app paths missing from NSWorkspace.
        var fallbackByOuterPath: [String: (pid: Int32, name: String)] = [:]
        var entryByPID: [Int32: RawEntry] = Dictionary(minimumCapacity: rawEntries.count)
        for r in rawEntries {
            entryByPID[r.pid] = r
            guard !r.outerAppPath.isEmpty, canonicalByOuterPath[r.outerAppPath] == nil else { continue }
            let basename = URL(fileURLWithPath: r.outerAppPath).deletingPathExtension().lastPathComponent
            let preferredName = appByPID[r.pid]?.name ?? (basename.isEmpty ? r.name : basename)
            if let existing = fallbackByOuterPath[r.outerAppPath] {
                if r.pid < existing.pid {
                    fallbackByOuterPath[r.outerAppPath] = (r.pid, preferredName)
                }
            } else {
                fallbackByOuterPath[r.outerAppPath] = (r.pid, preferredName)
            }
        }

        func ownerForOuterPath(_ path: String) -> (Int32, String)? {
            guard !path.isEmpty else { return nil }
            if let c = canonicalByOuterPath[path] {
                return (c.pid, c.name)
            }
            if let f = fallbackByOuterPath[path] {
                return (f.pid, f.name)
            }
            return nil
        }

        func resolveOwner(for r: RawEntry) -> (Int32, String)? {
            // 1. If the executable itself lives inside an .app bundle, always group by its outermost .app.
            if !r.outerAppPath.isEmpty {
                return ownerForOuterPath(r.outerAppPath)
            }

            // 2. Non-.app executable (e.g., browser main binary running from code_sign_clone,
            //    native extension host, or helper CLI): prefer self if registered in NSWorkspace,
            //    else walk ppid upward to the first owning app ancestor and roll up via outermost .app path.
            if let selfApp = appByPID[r.pid] {
                if !selfApp.outerAppPath.isEmpty, let owner = ownerForOuterPath(selfApp.outerAppPath) {
                    return owner
                }
                return (selfApp.pid, selfApp.name)
            }

            var cur = r.ppid
            var visited: Set<Int32> = [r.pid]
            var hops = 0
            while cur > 1 && hops < 16 {
                if visited.contains(cur) { break }
                visited.insert(cur)

                if let ancEntry = entryByPID[cur], !ancEntry.outerAppPath.isEmpty {
                    if let owner = ownerForOuterPath(ancEntry.outerAppPath) {
                        return owner
                    }
                }
                if let ancApp = appByPID[cur] {
                    if !ancApp.outerAppPath.isEmpty, let owner = ownerForOuterPath(ancApp.outerAppPath) {
                        return owner
                    }
                    return (ancApp.pid, ancApp.name)
                }
                guard let ancEntry = entryByPID[cur], ancEntry.ppid != cur else { break }
                cur = ancEntry.ppid
                hops += 1
            }

            return nil
        }

        var map: [Int32: (pid: Int32, name: String)] = Dictionary(minimumCapacity: rawEntries.count)
        for r in rawEntries {
            if let owner = resolveOwner(for: r) {
                map[r.pid] = owner
            } else {
                map[r.pid] = (r.pid, appByPID[r.pid]?.name ?? r.name)
            }
        }
        return map
    }

    internal static func groupProcesses(
        rawEntries: [RawEntry],
        runningApps: [RunningAppInfo],
        activeProcessorCount: Int
    ) -> [ProcessEntry] {
        let ownerMap = buildOwnerMap(rawEntries: rawEntries, runningApps: runningApps, combineByApp: true)

        struct Grouped {
            var pid: Int32
            var name: String
            var cpu: Double
            var mem: UInt64
            var read: Double
            var write: Double
            var count: Int
        }

        var grouped: [Int32: Grouped] = Dictionary(minimumCapacity: rawEntries.count)
        for r in rawEntries {
            let owner = ownerMap[r.pid]
            let key = owner?.pid ?? r.pid
            let displayName = owner?.name ?? r.name
            if var existing = grouped[key] {
                existing.cpu += r.cpuPercent
                existing.mem &+= r.memoryBytes
                existing.read += r.diskReadBytesPerSec
                existing.write += r.diskWriteBytesPerSec
                existing.count += 1
                grouped[key] = existing
            } else {
                grouped[key] = Grouped(
                    pid: key,
                    name: displayName,
                    cpu: r.cpuPercent,
                    mem: r.memoryBytes,
                    read: r.diskReadBytesPerSec,
                    write: r.diskWriteBytesPerSec,
                    count: 1
                )
            }
        }

        let maxCPU = Double(max(1, activeProcessorCount)) * 100.0
        return grouped.values.map { g in
            let finalName = g.count > 1 ? "\(g.name) (\(g.count))" : g.name
            return ProcessEntry(
                pid: g.pid,
                name: finalName,
                cpuPercent: min(maxCPU, g.cpu),
                memoryBytes: g.mem,
                diskReadBytesPerSec: g.read,
                diskWriteBytesPerSec: g.write
            )
        }
    }

    public func reset() {
        lock.lock()
        previous.removeAll()
        cachedEntries.removeAll()
        cachedRunningApps.removeAll()
        lastSampleTime = -1000
        lock.unlock()
    }

    private func sampleEntries() -> ([RawEntry], [RunningAppInfo]) {
        lock.lock()
        defer { lock.unlock() }

        let now = stat_monotonic_seconds()
        if !cachedEntries.isEmpty && (now - lastSampleTime) < cacheTTL {
            return (cachedEntries, cachedRunningApps)
        }

        var count = 0
        while true {
            count = buffer.withUnsafeMutableBufferPointer { ptr -> Int in
                guard let base = ptr.baseAddress else { return 0 }
                return Int(stat_list_processes(base, Int32(capacity)))
            }
            if count == capacity && capacity < maxCapacity {
                capacity = min(maxCapacity, capacity * 2)
                buffer = Array(repeating: StatRawProcess(), count: capacity)
                continue
            }
            break
        }

        let dt = lastSampleTime > -100 ? (now - lastSampleTime) : 0
        let hasBaseline = !previous.isEmpty && dt > 0.05 && dt <= 15.0
        let maxCPUPercent = Double(max(1, SystemMetadata.activeProcessorCount)) * 100.0

        var runningApps: [RunningAppInfo] = []
        let wsApps = NSWorkspace.shared.runningApplications
        runningApps.reserveCapacity(wsApps.count)
        for app in wsApps {
            let loc = (app.localizedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var bundlePath = app.bundleURL?.path ?? ""
            while bundlePath.count > 1 && bundlePath.hasSuffix("/") {
                bundlePath.removeLast()
            }
            let outerAppPath = Self.extractOutermostAppPath(from: bundlePath)
            guard !loc.isEmpty else { continue }
            runningApps.append(RunningAppInfo(
                pid: app.processIdentifier,
                name: loc,
                bundlePath: bundlePath,
                outerAppPath: outerAppPath,
                isRegular: app.activationPolicy == .regular
            ))
        }

        var nextPrevious: [Int32: PreviousSample] = Dictionary(minimumCapacity: count)
        var entries: [RawEntry] = []
        entries.reserveCapacity(count)

        for i in 0..<count {
            let raw = buffer[i]
            let pid = raw.pid
            let current = PreviousSample(
                totalCPUNanos: raw.totalCPUNanos,
                diskReadBytes: raw.diskReadBytes,
                diskWriteBytes: raw.diskWriteBytes
            )
            nextPrevious[pid] = current

            var cpuPct = 0.0
            var readRate = 0.0
            var writeRate = 0.0

            if hasBaseline, let prev = previous[pid] {
                if raw.totalCPUNanos >= prev.totalCPUNanos {
                    let deltaNanos = Double(raw.totalCPUNanos - prev.totalCPUNanos)
                    cpuPct = min(maxCPUPercent, max(0, (deltaNanos / (dt * 1_000_000_000.0)) * 100.0))
                }
                if raw.diskReadBytes >= prev.diskReadBytes {
                    readRate = Double(raw.diskReadBytes - prev.diskReadBytes) / dt
                }
                if raw.diskWriteBytes >= prev.diskWriteBytes {
                    writeRate = Double(raw.diskWriteBytes - prev.diskWriteBytes) / dt
                }
            }

            let name = Self.stringFromTuple(raw.name)
            let outerAppPath = Self.stringFromTuple(raw.appBundlePath)
            entries.append(RawEntry(
                pid: pid,
                ppid: raw.ppid,
                name: name.isEmpty ? "pid \(pid)" : name,
                outerAppPath: outerAppPath,
                cpuPercent: cpuPct,
                memoryBytes: raw.residentBytes,
                diskReadBytesPerSec: readRate,
                diskWriteBytesPerSec: writeRate
            ))
        }

        previous = nextPrevious
        lastSampleTime = now
        cachedEntries = entries
        cachedRunningApps = runningApps
        return (entries, runningApps)
    }

    private static func stringFromTuple<T>(_ tuple: T) -> String {
        withUnsafePointer(to: tuple) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cStr in
                String(cString: cStr)
            }
        }
    }
}
