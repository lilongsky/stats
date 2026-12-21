import CTelemetryBridge
import Foundation

public struct IOReportSnapshot: Sendable, Equatable {
    public let cpuPowerWatts: Double?
    public let gpuPowerWatts: Double?
    public let anePowerWatts: Double?
    public let dramPowerWatts: Double?
    public let packagePowerWatts: Double?
    public let cpuFreqMHz: Double?
    public let gpuFreqMHz: Double?
    public let gpuActiveRatio: Double?

    public init(metrics: StatIOReportMetrics) {
        self.cpuPowerWatts = (metrics.hasPower && metrics.cpuPowerWatts > 0) ? metrics.cpuPowerWatts : nil
        self.gpuPowerWatts = (metrics.hasPower && metrics.gpuPowerWatts > 0) ? metrics.gpuPowerWatts : nil
        self.anePowerWatts = (metrics.hasPower && metrics.anePowerWatts > 0) ? metrics.anePowerWatts : nil
        self.dramPowerWatts = (metrics.hasPower && metrics.dramPowerWatts > 0) ? metrics.dramPowerWatts : nil
        self.packagePowerWatts = (metrics.hasPower && metrics.packagePowerWatts > 0) ? metrics.packagePowerWatts : nil
        self.cpuFreqMHz = (metrics.hasCPUFreq && metrics.cpuFreqMHz > 0) ? metrics.cpuFreqMHz : nil
        self.gpuFreqMHz = (metrics.hasGPUFreq && metrics.gpuFreqMHz > 0) ? metrics.gpuFreqMHz : nil
        self.gpuActiveRatio = metrics.hasGPUActive ? min(1, max(0, metrics.gpuActiveRatio)) : nil
    }
}

/// Thread-safe singleton sharing a single kernel IOReport subscription across CPU, GPU, and Sensors.
/// Delta samples are cached for `cacheTTL` seconds so back-to-back callers within one tick reuse the same delta.
public final class SharedIOReport: @unchecked Sendable {
    public static let shared = SharedIOReport()

    private let lock = NSLock()
    private let cacheTTL: Double
    private var handle: OpaquePointer?
    private var nextRetryCreateTime: Double = -1000
    private var lastSampleTime: Double = -1000
    private var lastSuccessTime: Double = -1000
    private var cachedSnapshot: IOReportSnapshot?

    public init(cacheTTL: Double = 0.5) {
        self.cacheTTL = max(0.05, cacheTTL)
    }

    deinit {
        lock.lock()
        let h = handle
        handle = nil
        lock.unlock()
        if let h {
            stat_ioreport_destroy(h)
        }
    }

    public func sample() -> IOReportSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        let now = stat_monotonic_seconds()
        // Keep the existing baseline window intact when called again within cacheTTL.
        if now - lastSampleTime < cacheTTL {
            return cachedSnapshot
        }

        if handle == nil {
            if now < nextRetryCreateTime {
                return nil
            }
            guard let created = stat_ioreport_create() else {
                nextRetryCreateTime = now + 30.0
                lastSampleTime = now
                return nil
            }
            handle = created
            nextRetryCreateTime = -1000
        }

        guard let activeHandle = handle else { return nil }
        lastSampleTime = now

        var raw = StatIOReportMetrics()
        if stat_ioreport_sample_delta(activeHandle, &raw) {
            let snap = IOReportSnapshot(metrics: raw)
            cachedSnapshot = snap
            lastSuccessTime = now
            return snap
        }

        if (now - lastSuccessTime) <= 15.0 {
            return cachedSnapshot
        }
        cachedSnapshot = nil
        return nil
    }

    public func reset() {
        lock.lock()
        let h = handle
        handle = nil
        nextRetryCreateTime = -1000
        lastSampleTime = -1000
        lastSuccessTime = -1000
        cachedSnapshot = nil
        lock.unlock()

        if let h {
            stat_ioreport_destroy(h)
        }
    }
}
