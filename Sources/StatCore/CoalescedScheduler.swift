import Foundation

public struct DemandFlags: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let menuBarVisible     = DemandFlags(rawValue: 1 << 0)
    public static let popoverOpen        = DemandFlags(rawValue: 1 << 1)
    public static let processesRequested = DemandFlags(rawValue: 1 << 2)
    public static let historyRecording   = DemandFlags(rawValue: 1 << 3)
    public static let apiSubscribed      = DemandFlags(rawValue: 1 << 4)
    public static let dashboardOpen      = DemandFlags(rawValue: 1 << 5)
    public static let fanControlActive   = DemandFlags(rawValue: 1 << 6)
}

/// Single coalesced utility timer driving all active probes.
/// Replaces 10+ independent Repeater queues + alignQueue timers.
public final class CoalescedScheduler: @unchecked Sendable {
    public typealias ProbeHandler = @Sendable (DemandFlags) -> Void

    private struct Registration {
        var baseIntervalSeconds: Int
        var handler: ProbeHandler
        var demand: DemandFlags = []
        var lastRunTick: Int = -1000
    }

    private let queue = DispatchQueue(label: "eu.exelban.StatNext.scheduler", qos: .utility)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var timer: DispatchSourceTimer?
    private var isRunning = false
    private var tickCount: Int = 0
    private var registrations: [ModuleID: Registration] = [:]
    private var isPausedByUser = false
    private var isSystemSleeping = false
    private var isDisplaySleeping = false
    private var isSessionInactive = false
    private var clockRequiresOneSecond = false
    private var lowPowerThrottlingEnabled = true
    private var onTickComplete: (@Sendable () -> Void)?

    public init() {
        queue.setSpecific(key: queueKey, value: 1)
    }

    deinit {
        stop()
    }

    public func setOnTickComplete(_ callback: (@Sendable () -> Void)?) {
        queue.async { [weak self] in
            self?.onTickComplete = callback
        }
    }

    public func register(module: ModuleID, intervalSeconds: Int, handler: @escaping ProbeHandler) {
        queue.async { [weak self] in
            guard let self else { return }
            let existing = self.registrations[module]?.demand ?? []
            self.registrations[module] = Registration(
                baseIntervalSeconds: max(1, intervalSeconds),
                handler: handler,
                demand: existing,
                lastRunTick: -1000
            )
        }
    }

    public func updateInterval(module: ModuleID, seconds: Int) {
        queue.async { [weak self] in
            self?.registrations[module]?.baseIntervalSeconds = max(1, seconds)
        }
    }

    public func setDemand(module: ModuleID, flag: DemandFlags, active: Bool) {
        setDemands(module: module, updates: [(flag, active)], triggerImmediate: active && flag.contains(.popoverOpen))
    }

    public func setDemands(module: ModuleID, updates: [(DemandFlags, Bool)], triggerImmediate: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            guard var reg = self.registrations[module] else {
                var placeholder = Registration(baseIntervalSeconds: 2, handler: { _ in })
                for (flag, active) in updates {
                    if active { placeholder.demand.insert(flag) }
                }
                self.registrations[module] = placeholder
                return
            }
            let wasEmpty = reg.demand.isEmpty
            for (flag, active) in updates {
                if active {
                    reg.demand.insert(flag)
                } else {
                    reg.demand.remove(flag)
                }
            }
            self.registrations[module] = reg

            let shouldRunNow = (wasEmpty && !reg.demand.isEmpty) || triggerImmediate
            guard shouldRunNow else { return }
            let lowPowerMultiplier = self.currentLowPowerMultiplier()
            guard let (effectiveDemand, _) = self.effectiveDemandAndInterval(
                for: module,
                reg: reg,
                lowPowerMultiplier: lowPowerMultiplier
            ) else {
                return
            }
            reg.lastRunTick = self.tickCount
            self.registrations[module] = reg
            reg.handler(effectiveDemand)
            self.onTickComplete?()
        }
    }

    public func demand(for module: ModuleID) -> DemandFlags {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return registrations[module]?.demand ?? []
        }
        return queue.sync {
            registrations[module]?.demand ?? []
        }
    }

    public func setUserPaused(_ paused: Bool) {
        queue.async { [weak self] in
            self?.isPausedByUser = paused
        }
    }

    public func setSystemSleeping(_ sleeping: Bool) {
        queue.async { [weak self] in
            self?.isSystemSleeping = sleeping
        }
    }

    public func setDisplaySleeping(_ sleeping: Bool) {
        queue.async { [weak self] in
            self?.isDisplaySleeping = sleeping
        }
    }

    public func setSessionInactive(_ inactive: Bool) {
        queue.async { [weak self] in
            self?.isSessionInactive = inactive
        }
    }

    public func setClockRequiresOneSecond(_ required: Bool) {
        queue.async { [weak self] in
            self?.clockRequiresOneSecond = required
        }
    }

    public func setLowPowerThrottlingEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            self?.lowPowerThrottlingEnabled = enabled
        }
    }

    public func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isRunning = true
            guard self.timer == nil else { return }
            let src = DispatchSource.makeTimerSource(queue: self.queue)
            src.schedule(deadline: .now() + .milliseconds(100), repeating: .seconds(1), leeway: .milliseconds(200))
            src.setEventHandler { [weak self] in
                self?.fireTick()
            }
            self.timer = src
            src.resume()
        }
    }

    public func stop() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            stopLocked()
        } else {
            queue.sync {
                stopLocked()
            }
        }
    }

    private func stopLocked() {
        isRunning = false
        if let t = timer {
            t.setEventHandler {}
            t.cancel()
            timer = nil
        }
    }

    /// Triggers an immediate synchronous pass for all effectively demanded modules (useful for tests).
    public func runOnceNow() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            runOnceLocked()
        } else {
            queue.sync {
                runOnceLocked()
            }
        }
    }

    /// Triggers an immediate asynchronous pass for all effectively demanded modules (safe for UI/wake).
    public func runOnceAsync() {
        queue.async { [weak self] in
            self?.runOnceLocked()
        }
    }

    private func runOnceLocked() {
        guard !shouldSuspend() else { return }
        tickCount += 1
        let lowPowerMultiplier = currentLowPowerMultiplier()
        var ranAny = false
        for (module, var reg) in registrations {
            guard let (effectiveDemand, _) = effectiveDemandAndInterval(
                for: module,
                reg: reg,
                lowPowerMultiplier: lowPowerMultiplier
            ) else {
                continue
            }
            reg.lastRunTick = tickCount
            registrations[module] = reg
            reg.handler(effectiveDemand)
            ranAny = true
        }
        if ranAny {
            onTickComplete?()
        }
    }

    private func shouldSuspend() -> Bool {
        isPausedByUser || isSystemSleeping
    }

    private func currentLowPowerMultiplier() -> Int {
        (lowPowerThrottlingEnabled && ProcessInfo.processInfo.isLowPowerModeEnabled) ? 2 : 1
    }

    private func effectiveDemandAndInterval(
        for module: ModuleID,
        reg: Registration,
        lowPowerMultiplier: Int
    ) -> (DemandFlags, Int)? {
        guard !shouldSuspend(), !reg.demand.isEmpty else { return nil }

        var effectiveDemand = reg.demand
        var interval = reg.baseIntervalSeconds * lowPowerMultiplier

        if isDisplaySleeping || isSessionInactive {
            effectiveDemand.remove(.menuBarVisible)
            effectiveDemand.remove(.popoverOpen)
            effectiveDemand.remove(.processesRequested)
            effectiveDemand.remove(.dashboardOpen)
            if effectiveDemand.isEmpty { return nil }
            if module == .sensors && effectiveDemand.contains(.fanControlActive) {
                interval = reg.baseIntervalSeconds
            } else {
                interval = max(interval * 4, 4)
            }
        } else {
            if module == .clock && clockRequiresOneSecond {
                interval = 1
            }
            // Popover open always feels crisp (1s cadence).
            if effectiveDemand.contains(.popoverOpen) {
                interval = 1
            }
        }

        return (effectiveDemand, max(1, interval))
    }

    private func fireTick() {
        guard isRunning, !shouldSuspend() else { return }
        tickCount += 1

        let lowPowerMultiplier = currentLowPowerMultiplier()
        var ranAny = false

        for (module, var reg) in registrations {
            guard let (effectiveDemand, interval) = effectiveDemandAndInterval(
                for: module,
                reg: reg,
                lowPowerMultiplier: lowPowerMultiplier
            ) else {
                continue
            }

            if tickCount - reg.lastRunTick >= interval {
                reg.lastRunTick = tickCount
                registrations[module] = reg
                reg.handler(effectiveDemand)
                ranAny = true
            }
        }

        if ranAny {
            onTickComplete?()
        }
    }
}
