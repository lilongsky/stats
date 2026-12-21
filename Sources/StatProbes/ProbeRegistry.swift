import Foundation
import StatCore

public final class ProbeRegistry: @unchecked Sendable {
    private let scheduler: CoalescedScheduler
    private let snapshotStore: TelemetrySnapshotStore
    private let configStore: AppConfigStore
    private let historyStore: HistoryStore
    private let notifier: ThresholdNotifier

    private let cpuProbe = CPUProbe()
    private let gpuProbe = GPUProbe()
    private let ramProbe = RAMProbe()
    private let diskProbe = DiskProbe()
    private let netProbe = NetProbe()
    private let batteryProbe = BatteryProbe()
    private let sensorsProbe = SensorsProbe()
    private let clockProbe = ClockProbe()
    private let bluetoothProbe = BluetoothProbe()

    private let lock = NSLock()
    private var config: AppConfig
    private var configObserverID: UUID?
    private var started = false
    private var menuBarVisibleModules: Set<ModuleID> = []
    private var popoverOpenModules: Set<ModuleID> = []
    private var dashboardOpen = false
    private var apiSubscribed = false
    private var fanControlActive = false
    private var wasBluetoothEnabled = false
    private var cachedGPUTempC: Double?
    private var cachedGPUTempTime: TimeInterval = 0
    private var cachedCPUTempC: Double?
    private var cachedCPUTempTime: TimeInterval = 0

    public init(
        scheduler: CoalescedScheduler,
        snapshotStore: TelemetrySnapshotStore,
        configStore: AppConfigStore,
        historyStore: HistoryStore
    ) {
        self.scheduler = scheduler
        self.snapshotStore = snapshotStore
        self.configStore = configStore
        self.historyStore = historyStore
        self.notifier = .shared
        self.config = configStore.config
    }

    deinit {
        stop()
    }

    public func start() {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        let initialConfig = configStore.config
        config = initialConfig
        let obsID = configStore.addObserver { [weak self] updated in
            self?.applyConfig(updated)
        }
        configObserverID = obsID
        lock.unlock()

        diskProbe.start()
        gpuProbe.onBaselineSeeded = { [weak self] in
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let gpuOpen = self.popoverOpenModules.contains(.gpu)
                self.lock.unlock()
                if gpuOpen {
                    self.scheduler.setDemands(module: .gpu, updates: [], triggerImmediate: true)
                }
            }
        }
        netProbe.onAsyncUpdate = { [weak self] in
            guard let self else { return }
            let includeProcesses = self.scheduler.demand(for: .net).contains(.processesRequested)
            self.snapshotStore.update { snap in
                guard var net = snap.net else { return }
                self.netProbe.mergeAsyncState(into: &net, includeProcesses: includeProcesses)
                snap.net = net
            }
        }
        netProbe.start()

        for module in ModuleID.allCases {
            let interval = max(1, initialConfig.module(module).intervalSeconds)
            scheduler.register(module: module, intervalSeconds: interval) { [weak self] demand in
                self?.sampleOnce(for: module, demand: demand)
            }
        }

        applyConfig(initialConfig)
        scheduler.start()
    }

    public func stop() {
        lock.lock()
        let obsID = configObserverID
        configObserverID = nil
        let wasStarted = started
        started = false
        lock.unlock()

        if let obsID {
            configStore.removeObserver(obsID)
        }
        if wasStarted {
            scheduler.stop()
            diskProbe.stop()
            netProbe.stop()
            historyStore.flush()
        }
    }

    public func applyConfig(_ config: AppConfig) {
        lock.lock()
        let prevBTEnabled = wasBluetoothEnabled
        self.config = config
        wasBluetoothEnabled = config.module(.bluetooth).enabled
        let anyProcessesNeeded = popoverOpenModules.contains { shouldRequestProcessesLocked(for: $0) }
        lock.unlock()

        scheduler.setLowPowerThrottlingEnabled(config.lowPowerThrottling)
        scheduler.setClockRequiresOneSecond(
            config.clocks.contains { $0.enabled && ClockFormatter.formatIncludesSeconds($0.format) }
        )
        historyStore.configure(
            retentionDays: config.history.retentionDays,
            maxDatabaseBytes: config.history.maxDatabaseBytes
        )

        for module in ModuleID.allCases {
            let mc = config.module(module)
            scheduler.updateInterval(module: module, seconds: max(1, mc.intervalSeconds))
            let recordHistory = config.history.enabled && mc.enabled && mc.recordHistory
            scheduler.setDemand(module: module, flag: .historyRecording, active: recordHistory)
            if !mc.enabled {
                lock.lock()
                menuBarVisibleModules.remove(module)
                let procActive = shouldRequestProcessesLocked(for: module)
                lock.unlock()
                var updates: [(DemandFlags, Bool)] = [
                    (.menuBarVisible, false),
                    (.dashboardOpen, false),
                ]
                if Self.supportsProcesses(module) {
                    updates.append((.processesRequested, procActive))
                }
                if module == .bluetooth {
                    updates.append((.apiSubscribed, false))
                }
                scheduler.setDemands(module: module, updates: updates, triggerImmediate: false)
                if module == .bluetooth && (prevBTEnabled || snapshotStore.snapshot.bluetooth != nil) {
                    snapshotStore.update { $0.bluetooth = nil }
                }
                if module == .sensors {
                    lock.lock()
                    cachedGPUTempC = nil
                    cachedGPUTempTime = 0
                    cachedCPUTempC = nil
                    cachedCPUTempTime = 0
                    lock.unlock()
                }
            } else {
                lock.lock()
                let dashOpen = dashboardOpen
                let apiOn = apiSubscribed
                let procActive = shouldRequestProcessesLocked(for: module)
                lock.unlock()
                var updates: [(DemandFlags, Bool)] = [
                    (.dashboardOpen, dashOpen),
                ]
                if Self.supportsProcesses(module) {
                    updates.append((.processesRequested, procActive))
                }
                if module == .bluetooth {
                    updates.append((.apiSubscribed, apiOn))
                }
                scheduler.setDemands(module: module, updates: updates, triggerImmediate: false)
            }
        }
        if !anyProcessesNeeded {
            ProcessSampler.shared.reset()
        }
    }

    public func setMenuBarVisible(_ module: ModuleID, _ visible: Bool) {
        lock.lock()
        if visible {
            menuBarVisibleModules.insert(module)
        } else {
            menuBarVisibleModules.remove(module)
        }
        lock.unlock()

        scheduler.setDemand(module: module, flag: .menuBarVisible, active: visible)
    }

    public func setPopoverOpen(_ module: ModuleID, _ open: Bool) {
        let shouldRequestProcesses: Bool
        let anyProcessesNeeded: Bool
        lock.lock()
        if open {
            popoverOpenModules.insert(module)
        } else {
            popoverOpenModules.remove(module)
        }
        shouldRequestProcesses = shouldRequestProcessesLocked(for: module)
        anyProcessesNeeded = popoverOpenModules.contains { shouldRequestProcessesLocked(for: $0) }
        lock.unlock()

        var updates: [(DemandFlags, Bool)] = [(.popoverOpen, open)]
        if Self.supportsProcesses(module) {
            updates.append((.processesRequested, shouldRequestProcesses))
        }
        scheduler.setDemands(module: module, updates: updates, triggerImmediate: open)
        if module == .gpu && !open {
            gpuProbe.resetProcessBaselines()
        }
        if !anyProcessesNeeded {
            ProcessSampler.shared.reset()
        }
    }

    public func setDashboardOpen(_ open: Bool) {
        lock.lock()
        dashboardOpen = open
        let currentConfig = config
        lock.unlock()

        for module in ModuleID.allCases {
            let enabled = currentConfig.module(module).enabled
            let active = open && enabled
            scheduler.setDemand(module: module, flag: .dashboardOpen, active: active)
        }
    }

    public func setAPISubscribed(_ subscribed: Bool) {
        lock.lock()
        apiSubscribed = subscribed
        let bluetoothEnabled = config.module(.bluetooth).enabled
        lock.unlock()

        for module in ModuleID.allCases {
            if module == .bluetooth {
                scheduler.setDemand(module: module, flag: .apiSubscribed, active: subscribed && bluetoothEnabled)
            } else {
                scheduler.setDemand(module: module, flag: .apiSubscribed, active: subscribed)
            }
        }
    }

    public func setFanControlActive(_ active: Bool) {
        lock.lock()
        fanControlActive = active
        lock.unlock()

        scheduler.setDemand(module: .sensors, flag: .fanControlActive, active: active)
    }

    public func refreshNow() {
        scheduler.runOnceAsync()
    }

    public func handleSystemWake() {
        netProbe.resetCounterBaseline()
        diskProbe.resetIOBaselines()
        gpuProbe.resetProcessBaselines()
        SharedIOReport.shared.reset()
        ProcessSampler.shared.reset()
        scheduler.runOnceAsync()
    }

    public func resetNetworkTotals() {
        netProbe.resetTotals()
        scheduler.setDemands(module: .net, updates: [], triggerImmediate: true)
    }

    public func refreshNetworkPublicIP() {
        netProbe.forceRefreshPublicIP()
    }

    public func requestNetworkLocationPermission() {
        netProbe.requestLocationPermission()
    }

    public func sampleOnce(for module: ModuleID, demand: DemandFlags) {
        lock.lock()
        let currentConfig = config
        let nowTS = Date().timeIntervalSince1970
        var gpuTemp = (nowTS - cachedGPUTempTime) <= 15.0 ? cachedGPUTempC : nil
        var cpuTemp = (nowTS - cachedCPUTempTime) <= 15.0 ? cachedCPUTempC : nil
        let needOnDemandTemp = (module == .cpu || module == .gpu)
            && demand.contains(.popoverOpen)
            && ((module == .cpu && (nowTS - cachedCPUTempTime) > 5.0) || (module == .gpu && (nowTS - cachedGPUTempTime) > 5.0))
        lock.unlock()

        if needOnDemandTemp {
            let sSnap = sensorsProbe.sample(demand: .popoverOpen, selectedSensorKey: currentConfig.selectedSensorKey)
            let freshCPU = sSnap.hottestCPUC
            let freshGPU = sSnap.temperatures.first(where: { $0.name.lowercased().contains("gpu") })?.value
            lock.lock()
            if let freshCPU {
                cachedCPUTempC = freshCPU
                cachedCPUTempTime = nowTS
                cpuTemp = freshCPU
            }
            if let freshGPU {
                cachedGPUTempC = freshGPU
                cachedGPUTempTime = nowTS
                gpuTemp = freshGPU
            }
            lock.unlock()
        }

        let mc = currentConfig.module(module)
        let shouldRecordHistory = currentConfig.history.enabled && mc.recordHistory && demand.contains(.historyRecording)
        let now = Date()

        switch module {
        case .cpu:
            let snap = cpuProbe.sample(demand: demand, temperatureC: cpuTemp, combineProcesses: mc.combineProcesses)
            snapshotStore.update(
                { $0.cpu = snap },
                series: [
                    ("cpu.total", Float(snap.totalRatio)),
                    ("cpu.system", Float(snap.systemRatio)),
                ]
            )
            if shouldRecordHistory {
                var metrics = [
                    HistoryMetric(id: "total", name: "Total", unit: "%", value: snap.totalRatio * 100),
                    HistoryMetric(id: "user", name: "User", unit: "%", value: snap.userRatio * 100),
                    HistoryMetric(id: "system", name: "System", unit: "%", value: snap.systemRatio * 100),
                ]
                if let p = snap.powerWatts {
                    metrics.append(HistoryMetric(id: "power", name: "Power", unit: "W", value: p))
                }
                if let f = snap.frequencyMHz {
                    metrics.append(HistoryMetric(id: "freq", name: "Frequency", unit: "MHz", value: f))
                }
                historyStore.record(module: module.rawValue, metrics: metrics, at: now)
            }
            evaluateThreshold(
                module: module,
                threshold: mc.threshold,
                satisfied: (snap.totalRatio * 100) >= (mc.threshold?.value ?? .infinity),
                title: "High CPU Usage",
                body: String(format: "CPU usage is %.0f%%.", snap.totalRatio * 100),
                now: now
            )

        case .gpu:
            let snap = gpuProbe.sample(demand: demand, temperatureC: gpuTemp, combineProcesses: mc.combineProcesses)
            snapshotStore.update(
                { $0.gpu = snap },
                series: [("gpu.util", Float(snap.utilizationRatio))]
            )
            if shouldRecordHistory {
                var metrics = [
                    HistoryMetric(id: "util", name: "Utilization", unit: "%", value: snap.utilizationRatio * 100),
                    HistoryMetric(id: "render", name: "Renderer", unit: "%", value: snap.renderRatio * 100),
                    HistoryMetric(id: "tiler", name: "Tiler", unit: "%", value: snap.tilerRatio * 100),
                ]
                if let p = snap.powerWatts {
                    metrics.append(HistoryMetric(id: "power", name: "Power", unit: "W", value: p))
                }
                if let ane = snap.anePowerWatts {
                    metrics.append(HistoryMetric(id: "ane_power", name: "ANE Power", unit: "W", value: ane))
                }
                if let f = snap.frequencyMHz {
                    metrics.append(HistoryMetric(id: "freq", name: "Frequency", unit: "MHz", value: f))
                }
                historyStore.record(module: module.rawValue, metrics: metrics, at: now)
            }
            evaluateThreshold(
                module: module,
                threshold: mc.threshold,
                satisfied: (snap.utilizationRatio * 100) >= (mc.threshold?.value ?? .infinity),
                title: "High GPU Usage",
                body: String(format: "GPU utilization is %.0f%%.", snap.utilizationRatio * 100),
                now: now
            )

        case .ram:
            let snap = ramProbe.sample(demand: demand, combineProcesses: mc.combineProcesses)
            snapshotStore.update(
                { $0.ram = snap },
                series: [("ram.used", Float(snap.usedRatio))]
            )
            if shouldRecordHistory {
                var metrics = [
                    HistoryMetric(id: "used", name: "Used", unit: "%", value: snap.usedRatio * 100),
                    HistoryMetric(id: "used_bytes", name: "Used Bytes", unit: "B", value: Double(snap.usedBytes)),
                    HistoryMetric(id: "swap_bytes", name: "Swap Bytes", unit: "B", value: Double(snap.swapUsedBytes)),
                ]
                if let pct = snap.pressurePercent {
                    metrics.append(HistoryMetric(id: "pressure", name: "Pressure", unit: "%", value: Double(pct)))
                }
                historyStore.record(module: module.rawValue, metrics: metrics, at: now)
            }
            evaluateThreshold(
                module: module,
                threshold: mc.threshold,
                satisfied: (snap.usedRatio * 100) >= (mc.threshold?.value ?? .infinity),
                title: "High Memory Usage",
                body: String(format: "Memory usage is %.0f%%.", snap.usedRatio * 100),
                now: now
            )

        case .disk:
            let snap = diskProbe.sample(demand: demand, combineProcesses: mc.combineProcesses)
            snapshotStore.update(
                { $0.disk = snap },
                series: [
                    ("disk.read", Float(snap.readBytesPerSec)),
                    ("disk.write", Float(snap.writeBytesPerSec)),
                ]
            )
            if shouldRecordHistory {
                var metrics = [
                    HistoryMetric(id: "read", name: "Read", unit: "B/s", value: snap.readBytesPerSec),
                    HistoryMetric(id: "write", name: "Write", unit: "B/s", value: snap.writeBytesPerSec),
                ]
                if let primary = snap.primaryVolume {
                    metrics.append(HistoryMetric(id: "used", name: "Used", unit: "%", value: primary.usedRatio * 100))
                }
                historyStore.record(module: module.rawValue, metrics: metrics, at: now)
            }
            let diskPct = (snap.primaryVolume?.usedRatio ?? 0) * 100
            evaluateThreshold(
                module: module,
                threshold: mc.threshold,
                satisfied: diskPct >= (mc.threshold?.value ?? .infinity),
                title: "Low Disk Space",
                body: String(format: "Primary disk is %.0f%% full.", diskPct),
                now: now
            )

        case .net:
            let snap = netProbe.sample(demand: demand, combineProcesses: mc.combineProcesses)
            snapshotStore.update(
                { $0.net = snap },
                series: [
                    ("net.rx", Float(snap.rxBytesPerSec)),
                    ("net.tx", Float(snap.txBytesPerSec)),
                ]
            )
            if shouldRecordHistory {
                let metrics = [
                    HistoryMetric(id: "rx", name: "Download", unit: "B/s", value: snap.rxBytesPerSec),
                    HistoryMetric(id: "tx", name: "Upload", unit: "B/s", value: snap.txBytesPerSec),
                ]
                historyStore.record(module: module.rawValue, metrics: metrics, at: now)
            }
            let peakMBps = max(snap.rxBytesPerSec, snap.txBytesPerSec) / (1024.0 * 1024.0)
            evaluateThreshold(
                module: module,
                threshold: mc.threshold,
                satisfied: peakMBps >= (mc.threshold?.value ?? .infinity),
                title: "High Network Traffic",
                body: String(format: "Peak throughput is %.1f MB/s.", peakMBps),
                now: now
            )

        case .battery:
            let snap = batteryProbe.sample(demand: demand, combineProcesses: mc.combineProcesses)
            snapshotStore.update(
                { $0.battery = snap },
                series: snap.present ? [("battery.charge", Float(snap.chargeRatio))] : []
            )
            if shouldRecordHistory && snap.present {
                var metrics = [
                    HistoryMetric(id: "charge", name: "Charge", unit: "%", value: snap.chargeRatio * 100),
                ]
                if let p = snap.powerWatts {
                    metrics.append(HistoryMetric(id: "power", name: "Power", unit: "W", value: p))
                }
                if let t = snap.temperatureC {
                    metrics.append(HistoryMetric(id: "temp", name: "Temperature", unit: "°C", value: t))
                }
                historyStore.record(module: module.rawValue, metrics: metrics, at: now)
            }
            let lowBattery = snap.present && !snap.isPluggedIn && (snap.chargeRatio * 100) <= (mc.threshold?.value ?? -1)
            evaluateThreshold(
                module: module,
                threshold: mc.threshold,
                satisfied: lowBattery,
                title: "Low Battery",
                body: String(format: "Battery charge is %.0f%%.", snap.chargeRatio * 100),
                now: now
            )

        case .sensors:
            let snap = sensorsProbe.sample(demand: demand, selectedSensorKey: currentConfig.selectedSensorKey)
            lock.lock()
            if let hot = snap.hottestCPUC {
                cachedCPUTempC = hot
                cachedCPUTempTime = now.timeIntervalSince1970
            }
            if let gpuReading = snap.temperatures.first(where: { $0.name.lowercased().contains("gpu") }) {
                cachedGPUTempC = gpuReading.value
                cachedGPUTempTime = now.timeIntervalSince1970
            }
            lock.unlock()
            let sensorSeries: [(String, Float)]
            if let sel = snap.selectedSensorValue ?? snap.hottestCPUC {
                sensorSeries = [("sensors.hottest", Float(sel))]
            } else {
                sensorSeries = []
            }
            snapshotStore.update({ $0.sensors = snap }, series: sensorSeries)
            if shouldRecordHistory {
                var metrics: [HistoryMetric] = []
                if let hottest = snap.hottestCPUC {
                    metrics.append(HistoryMetric(id: "hottest_cpu", name: "Hottest CPU", unit: "°C", value: hottest))
                }
                for fan in snap.fans {
                    metrics.append(HistoryMetric(id: "fan_\(fan.id)", name: fan.name, unit: "RPM", value: fan.rpm))
                }
                if !metrics.isEmpty {
                    historyStore.record(module: module.rawValue, metrics: metrics, at: now)
                }
            }
            let hottest = snap.hottestCPUC ?? -1
            evaluateThreshold(
                module: module,
                threshold: mc.threshold,
                satisfied: hottest >= (mc.threshold?.value ?? .infinity),
                title: "High Temperature",
                body: String(format: "Hottest CPU sensor is %.0f°C.", hottest),
                now: now
            )

        case .clock:
            let snap = clockProbe.sample(clocks: currentConfig.clocks, now: now)
            snapshotStore.update { $0.clock = snap }

        case .bluetooth:
            let snap = bluetoothProbe.sample(demand: demand)
            snapshotStore.update { $0.bluetooth = snap }
        }
    }

    private func evaluateThreshold(
        module: ModuleID,
        threshold: NotificationThreshold?,
        satisfied: Bool,
        title: String,
        body: String,
        now: Date
    ) {
        guard let threshold, threshold.enabled else {
            notifier.evaluate(key: module.rawValue, satisfied: false, duration: 0, title: title, body: body, now: now.timeIntervalSince1970)
            return
        }
        notifier.evaluate(
            key: module.rawValue,
            satisfied: satisfied,
            duration: threshold.durationSeconds,
            title: title,
            body: body,
            now: now.timeIntervalSince1970
        )
    }

    private func shouldRequestProcessesLocked(for module: ModuleID) -> Bool {
        guard Self.supportsProcesses(module) else { return false }
        guard popoverOpenModules.contains(module) else { return false }
        let mc = config.module(module)
        return mc.enabled && mc.topProcessCount > 0 && !mc.hiddenSections.contains("processes")
    }

    private static func supportsProcesses(_ module: ModuleID) -> Bool {
        module == .cpu || module == .gpu || module == .ram || module == .disk || module == .net || module == .battery
    }
}
