import Foundation
import SQLite3
import Testing
@testable import StatCore
@testable import StatProbes

private final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    func increment() {
        lock.lock()
        _value += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }
}

@Suite("Core Tests")
struct CoreTests {
    @Test("RingBuffer wrap-around and linear stats")
    func ringBufferWrapAroundAndStats() {
        var buf = RingBuffer<Float>(capacity: 4, repeating: 0)
        #expect(buf.count == 0)
        #expect(buf.latest == nil)
        #expect(buf.stats() == nil)

        buf.push(10)
        buf.push(20)
        buf.push(30)
        buf.push(40)
        buf.push(50) // overwrites 10

        #expect(buf.count == 4)
        #expect(buf.toArray() == [20, 30, 40, 50])
        #expect(buf.latest == 50)
        let s = buf.stats()
        #expect(s?.min == 20)
        #expect(s?.max == 50)
        #expect(abs((s?.mean ?? 0) - 35) < 0.001)
    }

    @Test("CoalescedScheduler runs zero times when module has zero demand")
    func coalescedSchedulerZeroDemandZeroRuns() {
        let scheduler = CoalescedScheduler()
        let cpuRuns = CounterBox()
        let sensorsRuns = CounterBox()

        scheduler.register(module: .cpu, intervalSeconds: 1) { _ in
            cpuRuns.increment()
        }
        scheduler.register(module: .sensors, intervalSeconds: 1) { _ in
            sensorsRuns.increment()
        }
        scheduler.setDemand(module: .cpu, flag: .menuBarVisible, active: true)
        scheduler.runOnceNow()
        scheduler.runOnceNow()

        #expect(cpuRuns.value >= 2)
        #expect(sensorsRuns.value == 0)
    }

    @Test("SustainedCondition threshold duration and reset")
    func sustainedCondition() {
        var cond = SustainedCondition()
        let r1 = cond.evaluate(true, now: 100, duration: 10, maximumGap: 5)
        let r2 = cond.evaluate(true, now: 105, duration: 10, maximumGap: 5)
        let r3 = cond.evaluate(true, now: 110, duration: 10, maximumGap: 5)
        let r4 = cond.evaluate(true, now: 115, duration: 10, maximumGap: 5)
        let r5 = cond.evaluate(false, now: 116, duration: 10, maximumGap: 5)
        let r6 = cond.evaluate(true, now: 120, duration: 10, maximumGap: 5)
        let r7 = cond.evaluate(true, now: 130, duration: 10, maximumGap: 15)

        #expect(!r1)
        #expect(!r2)
        #expect(r3)
        #expect(!r4)
        #expect(!r5)
        #expect(!r6)
        #expect(r7)
    }

    @Test("HistoryStore SQLite rollup, query, and CSV export")
    func historyStoreSQLiteRollupAndCSV() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("stat-history-test-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp.path + "-wal"))
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp.path + "-shm"))
        }

        let store = HistoryStore(databaseURL: tmp)
        let now = Date()
        store.record(module: "cpu", metrics: [HistoryMetric(id: "total", name: "CPU Total", unit: "%", value: 25)], at: now.addingTimeInterval(-10))
        store.record(module: "cpu", metrics: [HistoryMetric(id: "total", name: "CPU Total", unit: "%", value: 75)], at: now.addingTimeInterval(-9))
        store.flush()

        let series = store.availableSeries(module: "cpu")
        #expect(series.count == 1)
        #expect(series.first?.id == "total")

        let samples = store.samples(module: "cpu", metric: "total", range: 3600, endingAt: now)
        #expect(!samples.isEmpty)
        let totalSamples = samples.reduce(0) { $0 + $1.samples }
        #expect(totalSamples == 2)

        let csv = store.exportCSV(module: "cpu", metric: "total", range: 3600, endingAt: now)
        #expect(csv.hasPrefix("timestamp,mean,minimum,maximum,samples\n"))
        #expect(csv.contains("25.0"))
        #expect(csv.contains("75.0"))
    }

    @Test("AppConfig decodes legacy JSON missing hasCompletedOnboarding")
    func appConfigLegacyDecode() throws {
        let json = #"{"compactMode":true,"showCalendarWeekNumbers":false,"lowPowerThrottling":true,"language":"zh-Hans"}"#
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(decoded.compactMode == true)
        #expect(decoded.showCalendarWeekNumbers == false)
        #expect(decoded.hasCompletedOnboarding == false)
        #expect(decoded.language == .zhHans)
    }

    @Test("ProbeRegistry setDashboardOpen never activates disabled Bluetooth module")
    func dashboardOpenSkipsDisabledBluetooth() {
        let scheduler = CoalescedScheduler()
        let defaults = UserDefaults(suiteName: "eu.exelban.StatNext.test.\(UUID().uuidString)")!
        let configStore = AppConfigStore(defaults: defaults)
        configStore.update { cfg in
            var bt = cfg.module(.bluetooth)
            bt.enabled = false
            cfg.setModule(.bluetooth, bt)
            var cpu = cfg.module(.cpu)
            cpu.enabled = true
            cfg.setModule(.cpu, cpu)
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("stat-reg-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let registry = ProbeRegistry(
            scheduler: scheduler,
            snapshotStore: TelemetrySnapshotStore(),
            configStore: configStore,
            historyStore: HistoryStore(databaseURL: tmp)
        )
        registry.setDashboardOpen(true)
        #expect(scheduler.demand(for: .cpu).contains(.dashboardOpen))
        #expect(!scheduler.demand(for: .bluetooth).contains(.dashboardOpen))
        registry.setDashboardOpen(false)
        #expect(!scheduler.demand(for: .cpu).contains(.dashboardOpen))
    }

    @Test("Legacy Stats Compact v3 migration imports Clock_list, Battery options, shortcuts, and process counts")
    func legacyV2MigrationImportsClocksAndBattery() throws {
        let suite = "eu.exelban.StatNext.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let clockListJSON = #"[{"tz":"local","calendar":"gregorian","enabled":true,"name":"本地时间","format":"yy M d","id":"c1"},{"tz":"local","calendar":"gregorian","enabled":true,"name":"本地时间2","format":"HH:mm EEEEE","id":"c2"}]"#
        let domain: [String: Any] = [
            "Clock_list": Data(clockListJSON.utf8),
            "Clock_sensors_mode": "twoRows",
            "Clock_sensors_alignment": "center",
            "Clock_sensors_monospacedFont": true,
            "Battery_widget": "battery",
            "Battery_battery_additional": "innerPercentage",
            "Battery_battery_chargerInside": true,
            "Battery_battery_hideAdditionalWhenFull": true,
            "Battery_processes": 15,
            "CPU_processes": 10,
            "Network_speed_icon": "arrows",
            "Network_speed_units": 1,
            "Network_popup_tools": ["activity", "console", "terminal", "network"],
            "RAM_combinedProcesses": true,
        ]

        let store = AppConfigStore(defaults: defaults)
        let ok = store.importLegacyDomain(domain, force: true)
        #expect(ok)

        let cfg = store.config
        #expect(cfg.legacyMigrationVersion == 3)
        #expect(cfg.clocks.count == 2)
        #expect(cfg.clocks[0].format == "yy M d")
        #expect(cfg.clocks[1].format == "HH:mm EEEEE")
        #expect(cfg.clockStackMode == .twoRows)
        #expect(cfg.clockAlignment == .center)
        #expect(cfg.clockMonospacedFont == true)
        #expect(cfg.module(.battery).widgetStyle == .batteryVertical)
        #expect(cfg.module(.battery).batteryAdditional == .innerPercentage)
        #expect(cfg.module(.battery).topProcessCount == 15)
        #expect(cfg.module(.cpu).topProcessCount == 10)
        #expect(cfg.module(.net).netSpeedIcon == .arrows)
        #expect(cfg.module(.net).netShowUnits == true)
        #expect(cfg.module(.net).shortcuts.count == 4)
        #expect(cfg.module(.net).shortcuts.last?.toolID == "network")
        #expect(cfg.module(.ram).combineProcesses == true)
        for mod in ModuleID.allCases {
            #expect(AppShortcutSlot.defaultShortcuts(for: mod).count == 4)
        }
    }

    @Test("ProcessSampler reports phys_footprint memory and supports app grouping")
    func processSamplerFootprintAndGrouping() {
        let individual = ProcessSampler.shared.topProcesses(limit: 10, sortBy: .memory, combineByApp: false)
        #expect(!individual.isEmpty)
        #expect(individual.first!.memoryBytes > 0)

        let grouped = ProcessSampler.shared.topProcesses(limit: 10, sortBy: .memory, combineByApp: true)
        #expect(!grouped.isEmpty)
        #expect(grouped.first!.memoryBytes >= individual.first!.memoryBytes)
    }

    @Test("ProcessSampler groups nested .app helpers, crashpad ppid=1, and CLI children without merging independent apps")
    func processSamplerNestedAppGrouping() {
        let chromeOuter = "/Applications/Google Chrome.app"
        let wechatOuter = "/Applications/WeChat.app"
        let terminalOuter = "/System/Applications/Utilities/Terminal.app"
        let statOuter = "/Applications/Stat.app"

        let runningApps: [ProcessSampler.RunningAppInfo] = [
            .init(pid: 1213, name: "Google Chrome", bundlePath: chromeOuter, outerAppPath: chromeOuter, isRegular: true),
            .init(pid: 1580, name: "Google Chrome Helper (Aperitif Renderer)", bundlePath: "\(chromeOuter)/Contents/Frameworks/Google Chrome Framework.framework/Versions/159/Helpers/Google Chrome Helper (Aperitif Renderer).app", outerAppPath: chromeOuter, isRegular: false),
            .init(pid: 1209, name: "微信", bundlePath: wechatOuter, outerAppPath: wechatOuter, isRegular: true),
            .init(pid: 1839, name: "WeChatAppEx", bundlePath: "\(wechatOuter)/Contents/MacOS/WeChatAppEx.app", outerAppPath: wechatOuter, isRegular: false),
            .init(pid: 1847, name: "WeChatAppEx Helper", bundlePath: "\(wechatOuter)/Contents/MacOS/WeChatAppEx.app/Contents/Frameworks/WeChatAppEx Framework.framework/Versions/C/Helpers/WeChatAppEx Helper.app", outerAppPath: wechatOuter, isRegular: false),
            .init(pid: 2000, name: "Terminal", bundlePath: terminalOuter, outerAppPath: terminalOuter, isRegular: true),
            .init(pid: 5000, name: "Stat", bundlePath: statOuter, outerAppPath: statOuter, isRegular: false),
        ]

        let rawEntries: [ProcessSampler.RawEntry] = [
            .init(pid: 1213, ppid: 1, name: "Google Chrome", outerAppPath: chromeOuter, cpuPercent: 5, memoryBytes: 500, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0),
            .init(pid: 1580, ppid: 1213, name: "Chrome Renderer", outerAppPath: chromeOuter, cpuPercent: 10, memoryBytes: 4000, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0),
            .init(pid: 1400, ppid: 1, name: "chrome_crashpad_handler", outerAppPath: chromeOuter, cpuPercent: 0, memoryBytes: 50, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0),
            .init(pid: 1720, ppid: 1580, name: "ChatGPT for Chrome", outerAppPath: "", cpuPercent: 1, memoryBytes: 150, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0),
            .init(pid: 1209, ppid: 1, name: "WeChat", outerAppPath: wechatOuter, cpuPercent: 3, memoryBytes: 600, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0),
            .init(pid: 1839, ppid: 1209, name: "WeChatAppEx", outerAppPath: wechatOuter, cpuPercent: 2, memoryBytes: 1400, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0),
            .init(pid: 1847, ppid: 1839, name: "WeChatAppEx Helper", outerAppPath: wechatOuter, cpuPercent: 4, memoryBytes: 1700, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0),
            .init(pid: 2000, ppid: 1, name: "Terminal", outerAppPath: terminalOuter, cpuPercent: 1, memoryBytes: 300, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0),
            .init(pid: 5000, ppid: 2000, name: "Stat", outerAppPath: statOuter, cpuPercent: 0.5, memoryBytes: 20, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0),
        ]

        let grouped = ProcessSampler.groupProcesses(rawEntries: rawEntries, runningApps: runningApps, activeProcessorCount: 10)
        let byPID = Dictionary(uniqueKeysWithValues: grouped.map { ($0.pid, $0) })

        #expect(grouped.count == 4)
        #expect(byPID[1213]?.name == "Google Chrome (4)")
        #expect(byPID[1213]?.memoryBytes == 4700)
        #expect(byPID[1209]?.name == "微信 (3)")
        #expect(byPID[1209]?.memoryBytes == 3700)
        #expect(byPID[2000]?.name == "Terminal")
        #expect(byPID[2000]?.memoryBytes == 300)
        #expect(byPID[5000]?.name == "Stat")
        #expect(byPID[5000]?.memoryBytes == 20)
    }

    @Test("RAMProbe satisfies used + free == total and app + wired + compressed == used")
    func ramProbeInvariants() {
        let snap = RAMProbe().sample(demand: [])
        #expect(snap.totalBytes > 0)
        #expect(snap.usedBytes + snap.freeBytes == snap.totalBytes)
        if snap.usedBytes >= snap.wiredBytes + snap.compressedBytes {
            #expect(snap.appBytes + snap.wiredBytes + snap.compressedBytes == snap.usedBytes)
        }
    }

    @Test("NetProbe prefers physical en0 over virtual VPN utun5")
    func netProbePrefersPhysicalOverVPN() {
        let selected = NetProbe.selectActiveInterface(
            scPrimary: "utun5",
            scPhysical: "en0",
            upByIface: ["utun5": true, "en0": true, "utun4": true],
            ipv4ByIface: ["utun5": "198.19.0.1", "en0": "172.20.10.2"],
            pointToPointByIface: ["utun5": true, "en0": false, "utun4": true]
        )
        #expect(selected == "en0")
    }

    @Test("NetProbe parses nettop CSV including dotted bundle names and spaces")
    func netProbeParseNettopCSV() {
        let csv = """
        ,bytes_in,bytes_out,
        kernel_task.0,984,1112,
        launchd.1,0,0,
        WeChat.1209,175176,101285,
        Google Chrome H.1408,93439723,6061056,
        WeChatAppEx Hel.1847,8841,8260,
        com.loon.Loon.L.54683,10897475,10647063,
        """
        let parsed = NetProbe.parseNettopCSV(csv)
        #expect(parsed.count == 5)
        #expect(parsed[0].pid == 1 && parsed[0].name == "launchd" && parsed[0].bytesIn == 0 && parsed[0].bytesOut == 0)
        #expect(parsed[1].pid == 1209 && parsed[1].name == "WeChat" && parsed[1].bytesIn == 175176 && parsed[1].bytesOut == 101285)
        #expect(parsed[2].pid == 1408 && parsed[2].name == "Google Chrome H" && parsed[2].bytesIn == 93439723)
        #expect(parsed[3].pid == 1847 && parsed[3].name == "WeChatAppEx Hel")
        #expect(parsed[4].pid == 54683 && parsed[4].name == "com.loon.Loon.L" && parsed[4].bytesOut == 10647063)
    }

    @Test("NetProbe prefers hardware en0 over VM bridge100 during VPN fallback")
    func netProbePrefersHardwareOverBridge() {
        let selected = NetProbe.selectActiveInterface(
            scPrimary: "utun4",
            scPhysical: "utun4",
            upByIface: ["utun4": true, "bridge100": true, "en0": true],
            ipv4ByIface: ["utun4": "198.19.0.1", "bridge100": "192.168.64.1", "en0": "192.168.1.20"],
            pointToPointByIface: ["utun4": true, "bridge100": false, "en0": false],
            hardwareInterfaces: ["en0"]
        )
        #expect(selected == "en0")
    }

    @Test("NetProbe aggregateNetworkProcesses filters all-zero rows from display")
    func netProbeFiltersZeroRowsFromDisplay() {
        let samples: [NetProbe.RawNetProcessSample] = [
            .init(pid: 1, name: "launchd", bytesIn: 0, bytesOut: 0),
            .init(pid: 100, name: "curl", bytesIn: 500, bytesOut: 100),
        ]
        let (entries, nextPrev) = NetProbe.aggregateNetworkProcesses(
            samples: samples,
            previous: [:],
            dt: 1.0,
            now: 10.0,
            owners: [:],
            combineByApp: false
        )
        #expect(nextPrev.count == 2)
        #expect(entries.count == 1)
        #expect(entries[0].pid == 100)
    }

    @Test("SensorsProbe classifies Apple Silicon CPU families accurately and excludes GPU/PMU tdev")
    func sensorsProbeCPUClassification() {
        #expect(SensorsProbe.isCPUTemperatureSensor(name: "pACC MTR Temp Sensor1", key: "pACC MTR Temp Sensor1"))
        #expect(SensorsProbe.isCPUTemperatureSensor(name: "eACC MTR Temp Sensor1", key: "eACC MTR Temp Sensor1"))
        #expect(SensorsProbe.isCPUTemperatureSensor(name: "PMU tdie1", key: "PMU tdie1"))
        #expect(SensorsProbe.isCPUTemperatureSensor(name: "CPU E-Core 1", key: "Te05"))
        #expect(SensorsProbe.isCPUTemperatureSensor(name: "Tp09", key: "Tp09"))
        #expect(!SensorsProbe.isCPUTemperatureSensor(name: "PMU tdev1", key: "PMU tdev1"))
        #expect(!SensorsProbe.isCPUTemperatureSensor(name: "GPU Die", key: "TG0D"))
        #expect(!SensorsProbe.isCPUTemperatureSensor(name: "NAND CH0 temp", key: "TN0P"))
        #expect(SensorsProbe.isCPUTemperatureSensor(name: "MACC MTR TEMP0", key: "MACC MTR TEMP0"))
        #expect(SensorsProbe.isCPUTemperatureSensor(name: "SACC MTR TEMP1", key: "SACC MTR TEMP1"))
        #expect(SensorsProbe.isCPUTemperatureSensor(name: "MCPU", key: "MCPU"))
        #expect(SensorsProbe.isCPUTemperatureSensor(name: "SCPU", key: "SCPU"))
        #expect(!SensorsProbe.isCPUTemperatureSensor(name: "Memory", key: "TM0P"))
        #expect(!SensorsProbe.isCPUTemperatureSensor(name: "Palm Rest", key: "Ts0P"))
    }

    @Test("HistoryStore retains pending buckets when SQLite commit fails")
    func historyStoreRetainsPendingOnFailure() {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("stat-hist-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("history.sqlite")

        let store = HistoryStore(databaseURL: dbURL)
        let now = Date()
        store.record(module: "cpu", metrics: [HistoryMetric(id: "total", name: "Total", unit: "%", value: 42.0)], at: now.addingTimeInterval(-120))
        store.flush()
        #expect(store.samples(module: "cpu", metric: "total", range: 3600).count >= 1)

        // Inject trigger to reject sample inserts and verify pending sample survives retry.
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        let createTrig = "CREATE TRIGGER fail_insert BEFORE INSERT ON samples BEGIN SELECT RAISE(ABORT, 'disk full'); END;"
        #expect(sqlite3_exec(db, createTrig, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        store.record(module: "cpu", metrics: [HistoryMetric(id: "total", name: "Total", unit: "%", value: 88.0)], at: now.addingTimeInterval(-3600))
        store.flush()
        #expect(store.samples(module: "cpu", metric: "total", range: 86400).count == 1)

        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "DROP TRIGGER fail_insert;", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        store.flush()
        let recovered = store.samples(module: "cpu", metric: "total", range: 86400)
        #expect(recovered.contains(where: { abs($0.mean - 88.0) < 0.01 }))
    }

    @Test("CoalescedScheduler respects pause, isolates display sleep vs session inactive, and serializes stop")
    func schedulerSleepPauseAndStop() async {
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var values: [DemandFlags] = []
            func append(_ d: DemandFlags) { lock.lock(); values.append(d); lock.unlock() }
            func snapshot() -> [DemandFlags] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let counter = Counter()
        let sched = CoalescedScheduler()
        sched.register(module: .cpu, intervalSeconds: 1) { d in counter.append(d) }
        sched.setDemand(module: .cpu, flag: .menuBarVisible, active: true)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let initialCount = counter.snapshot().count
        #expect(initialCount >= 1)

        sched.setUserPaused(true)
        sched.runOnceNow()
        #expect(counter.snapshot().count == initialCount)
        sched.setUserPaused(false)

        sched.setSessionInactive(true)
        sched.setDisplaySleeping(true)
        sched.setDisplaySleeping(false)
        sched.runOnceNow()
        #expect(counter.snapshot().count == initialCount)

        sched.setSessionInactive(false)
        sched.runOnceNow()
        #expect(counter.snapshot().count == initialCount + 1)

        sched.start()
        sched.stop()
        let afterStop = counter.snapshot().count
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        #expect(counter.snapshot().count == afterStop)
    }

    @Test("TelemetrySnapshotStore update records series before notifying listeners")
    func snapshotStoreAtomicSeriesUpdate() {
        final class Box: @unchecked Sendable {
            var count = 0
            var val: Float?
        }
        let store = TelemetrySnapshotStore()
        let box = Box()
        let id = store.addListener { _ in
            let s = store.series("cpu.total")
            box.count = s.count
            box.val = s.last
        }
        defer { store.removeListener(id) }
        store.update({ $0.cpu = CPUSnapshot(totalRatio: 0.55) }, series: [("cpu.total", 0.55)])
        #expect(box.count == 1)
        #expect(box.val == 0.55)
    }

    @Test("NetProbe aggregates delta rates and groups helper processes under owning app")
    func netProbeAggregateNetworkProcesses() {
        let samples: [NetProbe.RawNetProcessSample] = [
            .init(pid: 1209, name: "WeChat", bytesIn: 2000, bytesOut: 1000),
            .init(pid: 1847, name: "WeChatAppEx Hel", bytesIn: 1500, bytesOut: 500),
            .init(pid: 1408, name: "Google Chrome H", bytesIn: 50000, bytesOut: 10000),
        ]
        let prev: [Int32: (rx: UInt64, tx: UInt64, lastActive: Double)] = [
            1209: (rx: 1000, tx: 500, lastActive: 1.0),
            1847: (rx: 500, tx: 0, lastActive: 1.0),
            1408: (rx: 49900, tx: 10000, lastActive: 1.0),
        ]
        let owners: [Int32: (pid: Int32, name: String)] = [
            1209: (pid: 1209, name: "微信"),
            1847: (pid: 1209, name: "微信"),
            1408: (pid: 1213, name: "Google Chrome"),
        ]
        let (entries, _) = NetProbe.aggregateNetworkProcesses(
            samples: samples,
            previous: prev,
            dt: 2.0,
            now: 10.0,
            owners: owners,
            combineByApp: true
        )
        #expect(entries.count == 2)
        // WeChat total delta = (1000+500 rx + 1000+500 tx) / 2 = 1500 B/s > Chrome 50 B/s
        #expect(entries[0].name == "微信 (2)")
        #expect(entries[0].pid == 1209)
        #expect(entries[0].rxBytesPerSec == 1000.0)
        #expect(entries[0].txBytesPerSec == 500.0)
        #expect(entries[0].totalRxBytes == 3500)
        #expect(entries[0].totalTxBytes == 1500)
        #expect(entries[1].name == "Google Chrome")
        #expect(entries[1].rxBytesPerSec == 50.0)
    }

    @Test("Apple M5/M6 SMC CPU temperature keys are classified as CPU sensors")
    func m5m6SMCCPUTemperatureKeys() {
        for key in ["Tp07", "Tp0E", "Tp0G", "Tp0I", "Tp0d", "Tp0g", "Tp0m", "Te07", "Te08", "Te09", "Te0c", "Te0h", "Te0i"] {
            #expect(SensorsProbe.isCPUTemperatureSensor(name: key, key: key), "Expected \(key) to be classified as CPU sensor")
        }
        #expect(!SensorsProbe.isCPUTemperatureSensor(name: "GPU Die", key: "Tg0D"))
        #expect(!SensorsProbe.isCPUTemperatureSensor(name: "NAND CH0 temp", key: "TH0P"))
    }

    @Test("BatteryProbe Apple Silicon charging power resolution prefers BatteryPower then V*I then PPBR")
    func arm64BatteryPowerResolution() {
        // Charging with BatteryData["BatteryPower"] (mW -> W) beats low PPBR
        let p1 = BatteryProbe.resolveArm64BatteryPowerWatts(
            isCharging: true,
            batteryDataPowerMW: 45_600,
            voltageV: 12.0,
            amperageA: 3.0,
            smcPPBR: 12.0
        )
        #expect(p1 == 45.6)

        // Charging without BatteryPower uses V * I over low PPBR
        let p2 = BatteryProbe.resolveArm64BatteryPowerWatts(
            isCharging: true,
            batteryDataPowerMW: nil,
            voltageV: 12.5,
            amperageA: 2.0,
            smcPPBR: 8.0
        )
        #expect(p2 == 25.0)

        // Discharging prefers PPBR when valid
        let p3 = BatteryProbe.resolveArm64BatteryPowerWatts(
            isCharging: false,
            batteryDataPowerMW: 40_000,
            voltageV: 12.0,
            amperageA: -1.0,
            smcPPBR: -14.2
        )
        #expect(p3 == -14.2)

        // Discharging falls back to V * I when PPBR missing
        let p4 = BatteryProbe.resolveArm64BatteryPowerWatts(
            isCharging: false,
            batteryDataPowerMW: nil,
            voltageV: 11.5,
            amperageA: -2.0,
            smcPPBR: nil
        )
        #expect(p4 == -23.0)
    }

    @Test("GPUProbe parses IOAccelerator AppUsage clients and computes delta percentages")
    func gpuClientParsingAndDelta() {
        let props: [String: Any] = [
            "IOUserClientCreator": "pid 4242, WindowServer",
            "AppUsage": [
                ["accumulatedGPUTime": NSNumber(value: UInt64(1_000_000_000))],
                ["accumulatedGPUTime": NSNumber(value: UInt64(500_000_000))],
            ],
        ]
        let parsed = GPUProbe.parseClient(props)
        #expect(parsed?.pid == 4242)
        #expect(parsed?.name == "WindowServer")
        #expect(parsed?.gpuTimeNanos == 1_500_000_000)

        #expect(GPUProbe.parseClient(["IOUserClientCreator": "invalid"]) == nil)

        let prev: [UInt64: GPUProbe.GPUClientSample] = [
            10: GPUProbe.GPUClientSample(pid: 4242, name: "WindowServer", gpuTimeNanos: 1_000_000_000),
            11: GPUProbe.GPUClientSample(pid: 4242, name: "WindowServer", gpuTimeNanos: 500_000_000),
        ]
        let curr: [UInt64: GPUProbe.GPUClientSample] = [
            10: GPUProbe.GPUClientSample(pid: 4242, name: "WindowServer", gpuTimeNanos: 1_500_000_000),
            11: GPUProbe.GPUClientSample(pid: 4242, name: "WindowServer", gpuTimeNanos: 750_000_000),
        ]
        let deltas = GPUProbe.computeGPUProcessDeltas(previous: prev, current: curr, dt: 2.0)
        // (0.5s + 0.25s) / 2.0s * 100% = 37.5%
        #expect(deltas[4242]?.gpuPercent == 37.5)
    }

    @Test("Backward-compatible Codable decoding for new snapshot and hotkey config fields")
    func codableBackwardCompatibility() throws {
        let legacyProc = try JSONDecoder().decode(ProcessEntry.self, from: Data("{\"pid\":1,\"name\":\"launchd\"}".utf8))
        #expect(legacyProc.gpuPercent == 0)

        let legacyGPU = try JSONDecoder().decode(GPUSnapshot.self, from: Data("{\"name\":\"M6\"}".utf8))
        #expect(legacyGPU.topProcesses.isEmpty)

        let legacyRAM = try JSONDecoder().decode(RAMSnapshot.self, from: Data("{\"usedBytes\":10,\"totalBytes\":100}".utf8))
        #expect(legacyRAM.pressurePercent == nil)

        let legacyVol = try JSONDecoder().decode(VolumeMetrics.self, from: Data("{\"id\":\"disk0\",\"name\":\"HD\",\"mountPoint\":\"/\",\"totalBytes\":100,\"freeBytes\":50}".utf8))
        #expect(legacyVol.readBytesPerSec == nil)
        #expect(legacyVol.writeBytesPerSec == nil)

        let legacyCfg = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(!legacyCfg.globalHotKey.enabled)
        #expect(legacyCfg.globalHotKey.target == "overview")
        #expect(legacyCfg.globalHotKey.carbonModifiers == 0x0900)

        let legacyCPU = try JSONDecoder().decode(CPUSnapshot.self, from: Data("{\"totalRatio\":0.25,\"coreCount\":8}".utf8))
        #expect(legacyCPU.clusters.isEmpty)

        let cpuWithClusters = CPUSnapshot(
            totalRatio: 0.4,
            perCore: [0.1, 0.2, 0.3],
            clusters: [
                CPUClusterMetric(id: "E", name: "Efficiency", shortLabel: "E", coreCount: 6, averageRatio: 0.1, coreIndices: [0, 1, 2, 3, 4, 5]),
                CPUClusterMetric(id: "P", name: "Performance", shortLabel: "P", coreCount: 4, averageRatio: 0.2, coreIndices: [8, 9, 10, 11]),
                CPUClusterMetric(id: "S", name: "Super", shortLabel: "S", coreCount: 2, averageRatio: 0.3, coreIndices: [6, 7]),
            ],
            eCoreAverage: 0.1,
            pCoreAverage: 0.233,
            coreCount: 12,
            eCoreCount: 6,
            pCoreCount: 6
        )
        let encoded = try JSONEncoder().encode(cpuWithClusters)
        let decoded = try JSONDecoder().decode(CPUSnapshot.self, from: encoded)
        #expect(decoded.clusters.count == 3)
        #expect(decoded.clusters.map(\.shortLabel) == ["E", "P", "S"])
        #expect(decoded.clusters.map(\.coreCount) == [6, 4, 2])
        #expect(decoded.clusters[1].coreIndices == [8, 9, 10, 11])

        let legacyCluster = try JSONDecoder().decode(CPUClusterMetric.self, from: Data("{\"id\":\"E\",\"name\":\"Efficiency\",\"shortLabel\":\"E\",\"coreCount\":4,\"averageRatio\":0.2}".utf8))
        #expect(legacyCluster.coreIndices.isEmpty)
    }

    @Test("CPUProbe resolves 3-tier M6, 2-tier M1-M4, future S/P/E, sysctl fallback, and homogeneous topologies")
    func cpuTopologyResolution() {
        // Apple M6: perflevel0=Super(2), perflevel1=Performance(4), perflevel2=Efficiency(6)
        // IOKit: cpu0..5="E", cpu6..7="P", cpu8..11="M"
        var m6IOKit: [Int: String] = [:]
        for i in 0...5 { m6IOKit[i] = "E" }
        for i in 6...7 { m6IOKit[i] = "P" }
        for i in 8...11 { m6IOKit[i] = "M" }
        let m6 = CPUProbe.resolveTopology(
            totalCores: 12,
            iokitClustersByID: m6IOKit,
            perfLevels: [("Super", 2), ("Performance", 4), ("Efficiency", 6)]
        )
        #expect(m6.clusters.count == 3)
        #expect(m6.clusters.map(\.shortLabel) == ["E", "P", "S"])
        #expect(m6.clusters.map(\.name) == ["Efficiency", "Performance", "Super"])
        #expect(m6.clusters[0].coreIndices == [0, 1, 2, 3, 4, 5])
        #expect(m6.clusters[1].coreIndices == [8, 9, 10, 11])
        #expect(m6.clusters[2].coreIndices == [6, 7])
        #expect(m6.eCoreCount == 6)
        #expect(m6.pCoreCount == 6)

        // Apple M1-M4 2-tier: 4E + 4P
        var m2IOKit: [Int: String] = [:]
        for i in 0...3 { m2IOKit[i] = "E" }
        for i in 4...7 { m2IOKit[i] = "P" }
        let m2 = CPUProbe.resolveTopology(
            totalCores: 8,
            iokitClustersByID: m2IOKit,
            perfLevels: [("Performance", 4), ("Efficiency", 4)]
        )
        #expect(m2.clusters.count == 2)
        #expect(m2.clusters.map(\.shortLabel) == ["E", "P"])
        #expect(m2.clusters[0].coreIndices == [0, 1, 2, 3])
        #expect(m2.clusters[1].coreIndices == [4, 5, 6, 7])
        #expect(m2.eCoreCount == 4)
        #expect(m2.pCoreCount == 4)

        // Future 3-tier chip using S/P/E cluster-type codes directly
        var futureIOKit: [Int: String] = [:]
        for i in 0...3 { futureIOKit[i] = "E" }
        for i in 4...7 { futureIOKit[i] = "P" }
        for i in 8...9 { futureIOKit[i] = "S" }
        let future = CPUProbe.resolveTopology(
            totalCores: 10,
            iokitClustersByID: futureIOKit,
            perfLevels: [("Super", 2), ("Performance", 4), ("Efficiency", 4)]
        )
        #expect(future.clusters.count == 3)
        #expect(future.clusters.map(\.shortLabel) == ["E", "P", "S"])
        #expect(future.clusters[2].coreIndices == [8, 9])

        // Sysctl-only fallback (empty IOKit) for 3-tier chip
        let fallback = CPUProbe.resolveTopology(
            totalCores: 12,
            iokitClustersByID: [:],
            perfLevels: [("Super", 2), ("Performance", 4), ("Efficiency", 6)]
        )
        #expect(fallback.clusters.count == 3)
        #expect(fallback.clusters.map(\.shortLabel) == ["E", "P", "S"])
        #expect(fallback.clusters[0].coreIndices == [0, 1, 2, 3, 4, 5])
        #expect(fallback.clusters[1].coreIndices == [6, 7, 8, 9])
        #expect(fallback.clusters[2].coreIndices == [10, 11])

        // Homogeneous / Intel 1-tier CPU
        let intel = CPUProbe.resolveTopology(
            totalCores: 8,
            iokitClustersByID: Dictionary(uniqueKeysWithValues: (0..<8).map { ($0, "P") }),
            perfLevels: [("Performance", 8)]
        )
        #expect(intel.clusters.isEmpty)
        #expect(intel.eCoreCount == 0)
        #expect(intel.pCoreCount == 0)
    }
}
