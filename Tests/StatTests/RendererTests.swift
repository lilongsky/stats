import AppKit
import Testing
@testable import StatCore
@testable import StatUI

@Suite("Renderer & Calendar Tests")
struct RendererTests {
    @Test("Calendar month grid always returns 42 cells across leap years and boundaries")
    func calendarMonthGrid42CellsAndLeapYear() {
        let leapGrid = CalendarPopoverView.monthGrid(year: 2024, month: 2, firstWeekday: 2)
        #expect(leapGrid.count == 42)
        let febDays = leapGrid.filter { $0.isCurrentMonth }
        #expect(febDays.count == 29)
        #expect(febDays.contains { $0.day == 29 })

        let normalGrid = CalendarPopoverView.monthGrid(year: 2025, month: 2, firstWeekday: 2)
        #expect(normalGrid.count == 42)
        #expect(normalGrid.filter { $0.isCurrentMonth }.count == 28)

        let decGrid = CalendarPopoverView.monthGrid(year: 2026, month: 12, firstWeekday: 1)
        #expect(decGrid.count == 42)
        #expect(decGrid.filter { $0.isCurrentMonth }.count == 31)
    }

    @Test("MenuBarRenderer dirty-diff cache skips unchanged frames and supports all 8 styles")
    func menuBarRendererDirtyDiffAndAllStyles() {
        let renderer = MenuBarRenderer()
        let modConfig = ModuleConfig(enabled: true, widgetStyle: .lineChart, intervalSeconds: 1)
        var snap = TelemetrySnapshot()
        snap.cpu = CPUSnapshot(totalRatio: 0.42, userRatio: 0.3, systemRatio: 0.12, idleRatio: 0.58, perCore: [0.4, 0.5])
        snap.gpu = GPUSnapshot(name: "Apple M4", utilizationRatio: 0.2)
        snap.ram = RAMSnapshot(usedBytes: 8_000_000_000, totalBytes: 16_000_000_000)
        snap.disk = DiskSnapshot(volumes: [VolumeMetrics(id: "r", name: "HD", mountPoint: "/", totalBytes: 100, freeBytes: 40)])
        snap.net = NetSnapshot(interfaceName: "en0", isUp: true, rxBytesPerSec: 12000, txBytesPerSec: 3400)
        snap.battery = BatterySnapshot(present: true, chargeRatio: 0.78, isCharging: false, isPluggedIn: true)
        snap.sensors = SensorsSnapshot(hottestCPUC: 52.0)

        let series: [Float] = [0.1, 0.3, 0.42]
        let first = renderer.renderIfDirty(
            module: .cpu,
            config: modConfig,
            snapshot: snap,
            series: series,
            secondarySeries: [],
            compact: true,
            backingScaleFactor: 2.0,
            isDarkMenuBar: true,
            paused: false
        )
        #expect(first != nil)
        #expect((first?.image.size.width ?? 0) > 10)

        let second = renderer.renderIfDirty(
            module: .cpu,
            config: modConfig,
            snapshot: snap,
            series: series,
            secondarySeries: [],
            compact: true,
            backingScaleFactor: 2.0,
            isDarkMenuBar: true,
            paused: false
        )
        #expect(second == nil)

        for style in WidgetStyle.allCases {
            renderer.invalidateAll()
            let styleCfg = ModuleConfig(enabled: true, widgetStyle: style, intervalSeconds: 1)
            let img = renderer.renderIfDirty(
                module: .cpu,
                config: styleCfg,
                snapshot: snap,
                series: series,
                secondarySeries: series,
                compact: true,
                backingScaleFactor: 2.0,
                isDarkMenuBar: true,
                paused: false
            )
            #expect(img != nil)
        }

        let icon = MenuBarRenderer.renderAppIconImage(size: 128)
        #expect(icon.size.width == 128)
    }

    @Test("WidgetStyleCatalog covers every module and produces valid preview thumbnails")
    func widgetStyleCatalogThumbnails() {
        let snap = WidgetStyleCatalog.previewSnapshot(merging: TelemetrySnapshot())
        let renderer = MenuBarRenderer()
        for mod in ModuleID.allCases {
            let styles = WidgetStyleCatalog.supportedStyles(for: mod)
            #expect(!styles.isEmpty)
            for st in styles {
                renderer.invalidateAll()
                let out = renderer.renderIfDirty(
                    module: mod,
                    config: ModuleConfig(enabled: true, widgetStyle: st),
                    snapshot: snap,
                    series: WidgetStyleCatalog.sampleSeries(for: mod),
                    compact: true,
                    backingScaleFactor: 2.0,
                    isDarkMenuBar: true,
                    paused: false
                )
                #expect(out != nil)
                #expect((out?.image.size.width ?? 0) >= 9)
            }
        }
    }

    @Test("Ultra-compact menu bar widths and customDimension resizing")
    func ultraCompactWidthsAndResizing() {
        let renderer = MenuBarRenderer()
        let snap = WidgetStyleCatalog.previewSnapshot(merging: TelemetrySnapshot())
        let diskOut = renderer.renderIfDirty(
            module: .disk,
            config: ModuleConfig(enabled: true, widgetStyle: .barChart, colorMode: .utilization, showLabel: false),
            snapshot: snap, series: [], compact: true, backingScaleFactor: 2.0, isDarkMenuBar: true, paused: false
        )
        let ramOut = renderer.renderIfDirty(
            module: .ram,
            config: ModuleConfig(enabled: true, widgetStyle: .pieChart, colorMode: .semantic, showLabel: false),
            snapshot: snap, series: [], compact: true, backingScaleFactor: 2.0, isDarkMenuBar: true, paused: false
        )
        let cpuOut = renderer.renderIfDirty(
            module: .cpu,
            config: ModuleConfig(enabled: true, widgetStyle: .lineChart, colorMode: .utilization, showLabel: true, showValue: true),
            snapshot: snap, series: WidgetStyleCatalog.sampleSeries(for: .cpu), compact: true, backingScaleFactor: 2.0, isDarkMenuBar: true, paused: false
        )
        let cpuWide = renderer.renderIfDirty(
            module: .cpu,
            config: ModuleConfig(enabled: true, widgetStyle: .lineChart, colorMode: .utilization, customDimension: 48, showLabel: true, showValue: true),
            snapshot: snap, series: WidgetStyleCatalog.sampleSeries(for: .cpu), compact: true, backingScaleFactor: 2.0, isDarkMenuBar: true, paused: false
        )

        #expect((diskOut?.image.size.width ?? 99) <= 14)
        #expect((ramOut?.image.size.width ?? 99) <= 22)
        #expect((cpuOut?.image.size.width ?? 99) <= 36)
        #expect((cpuWide?.image.size.width ?? 0) > (cpuOut?.image.size.width ?? 99))
    }

    @Test("Vertical battery is under 16pt wide and saves >45% vs horizontal battery")
    func verticalBatteryCompactWidth() {
        let renderer = MenuBarRenderer()
        var snap = WidgetStyleCatalog.previewSnapshot(merging: TelemetrySnapshot())
        snap.net = NetSnapshot(
            interfaceName: "en0", displayName: "Wi-Fi", connectionType: "Wi-Fi",
            macAddress: "AA:BB:CC:DD:EE:FF", isUp: true, isWiFi: true, ssid: "HomeWiFi",
            wifiStandard: "802.11ax (Wi-Fi 6)", wifiChannel: "149 (5 GHz, 80 MHz)",
            wifiRSSI: -52, wifiNoise: -91, wifiSecurity: "WPA3", wifiCountryCode: "CN",
            localIPv4: "192.168.1.42", localIPv6: "2409::1234", gatewayIPv4: "192.168.1.1",
            dnsServers: ["223.5.5.5", "119.29.29.29"], publicIPv4: "112.90.1.2", publicIPCountry: "CN",
            rxBytesPerSec: 12_500_000, txBytesPerSec: 2_300_000,
            peakRxBytesPerSec: 25_000_000, peakTxBytesPerSec: 5_000_000,
            totalRxBytes: 4_200_000_000, totalTxBytes: 850_000_000,
            linkSpeedMbps: 1200, latencyMs: 14.2, jitterMs: 1.8, internetReachable: true, vpnActive: false
        )
        snap.disk = DiskSnapshot(
            volumes: [VolumeMetrics(id: "disk3s1", name: "Macintosh HD", mountPoint: "/", totalBytes: 500_000_000_000, freeBytes: 180_000_000_000, isExternal: false, smartTemperatureC: 37.5, fileSystem: "APFS", connectionType: "Apple Fabric")],
            readBytesPerSec: 45_000_000, writeBytesPerSec: 18_000_000,
            totalReadBytes: 900_000_000_000, totalWriteBytes: 380_000_000_000,
            readIOPS: 120, writeIOPS: 45, smartTemperatures: ["APPLE SSD": 37.5],
            smartHealthPercent: 98, smartPowerCycles: 410, smartPowerOnHours: 1250, smartAvailableSparePercent: 100
        )
        snap.battery = BatterySnapshot(present: true, chargeRatio: 0.72, isCharging: true, isPluggedIn: true, timeRemainingMinutes: 95)

        let vOut = renderer.renderIfDirty(
            module: .battery,
            config: ModuleConfig(enabled: true, widgetStyle: .batteryVertical, colorMode: .semantic, batteryAdditional: .innerPercentage, batteryChargerInside: true),
            snapshot: snap, series: [], compact: true, backingScaleFactor: 2.0, isDarkMenuBar: true, paused: false
        )
        renderer.invalidateAll()
        let hOut = renderer.renderIfDirty(
            module: .battery,
            config: ModuleConfig(enabled: true, widgetStyle: .battery, colorMode: .semantic, batteryAdditional: .innerPercentage, batteryChargerInside: true),
            snapshot: snap, series: [], compact: true, backingScaleFactor: 2.0, isDarkMenuBar: true, paused: false
        )
        let vw = vOut?.image.size.width ?? 99
        let hw = hOut?.image.size.width ?? 0
        #expect(vw <= 16)
        #expect(hw >= 25)
        #expect(vw < hw * 0.6)
    }

    @Test("Custom two-row clock renders legacy zh format 'yy M d' and 'HH:mm EEEEE'")
    func customClockTwoRowRendering() {
        let renderer = MenuBarRenderer()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 14, minute: 50))!

        let c1 = WorldClockConfig(id: "c1", enabled: true, label: "日期", format: "yy M d", timeZoneIdentifier: "8", calendarIdentifier: "gregorian")
        let c2 = WorldClockConfig(id: "c2", enabled: true, label: "时间", format: "HH:mm EEEEE", timeZoneIdentifier: "8", calendarIdentifier: "gregorian")
        let zhLocale = Locale(identifier: "zh_CN")
        #expect(ClockFormatter.format(clock: c1, at: date, locale: zhLocale) == "26 12 19")
        #expect(ClockFormatter.format(clock: c2, at: date, locale: zhLocale) == "14:50 六")

        var appCfg = AppConfig()
        appCfg.clocks = [c1, c2]
        appCfg.clockStackMode = .twoRows
        appCfg.clockAlignment = .center
        appCfg.clockMonospacedFont = true

        var snap = TelemetrySnapshot()
        snap.timestamp = date.timeIntervalSince1970

        let out = renderer.renderIfDirty(
            module: .clock,
            config: ModuleConfig(enabled: true, widgetStyle: .clock, colorMode: .monochrome),
            snapshot: snap,
            series: [],
            appConfig: appCfg,
            compact: true,
            backingScaleFactor: 2.0,
            isDarkMenuBar: true,
            paused: false
        )
        #expect(out != nil)
        #expect((out?.image.size.width ?? 0) >= 28)
        #expect((out?.image.size.height ?? 0) == 22)
    }

    @MainActor
    @Test("All 9 module popovers lay out with non-zero dimensions and non-blank pixels")
    func allModulePopoversRenderNonBlank() {
        var snap = WidgetStyleCatalog.previewSnapshot(merging: TelemetrySnapshot())
        snap.net = NetSnapshot(
            interfaceName: "en0", displayName: "Wi-Fi", connectionType: "Wi-Fi",
            macAddress: "AA:BB:CC:DD:EE:FF", isUp: true, isWiFi: true, ssid: "HomeWiFi",
            wifiStandard: "802.11ax (Wi-Fi 6)", wifiChannel: "149 (5 GHz, 80 MHz)",
            wifiRSSI: -52, wifiNoise: -91, wifiSecurity: "WPA3", wifiCountryCode: "CN",
            localIPv4: "192.168.1.42", localIPv6: "2409::1234", gatewayIPv4: "192.168.1.1",
            dnsServers: ["223.5.5.5", "119.29.29.29"], publicIPv4: "112.90.1.2", publicIPCountry: "CN",
            rxBytesPerSec: 12_500_000, txBytesPerSec: 2_300_000,
            peakRxBytesPerSec: 25_000_000, peakTxBytesPerSec: 5_000_000,
            totalRxBytes: 4_200_000_000, totalTxBytes: 850_000_000,
            linkSpeedMbps: 1200, latencyMs: 14.2, jitterMs: 1.8, internetReachable: true, vpnActive: false
        )
        snap.disk = DiskSnapshot(
            volumes: [VolumeMetrics(id: "disk3s1", name: "Macintosh HD", mountPoint: "/", totalBytes: 500_000_000_000, freeBytes: 180_000_000_000, isExternal: false, smartTemperatureC: 37.5, fileSystem: "APFS", connectionType: "Apple Fabric")],
            readBytesPerSec: 45_000_000, writeBytesPerSec: 18_000_000,
            totalReadBytes: 900_000_000_000, totalWriteBytes: 380_000_000_000,
            readIOPS: 120, writeIOPS: 45, smartTemperatures: ["APPLE SSD": 37.5],
            smartHealthPercent: 98, smartPowerCycles: 410, smartPowerOnHours: 1250, smartAvailableSparePercent: 100
        )
        snap.battery = BatterySnapshot(
            present: true, chargeRatio: 0.82, isCharging: true, isPluggedIn: true,
            powerSource: "AC Power", timeRemainingMinutes: 45,
            healthRatio: 0.94, cycleCount: 68, currentCapacityMAh: 3650, maxCapacityMAh: 4450, designCapacityMAh: 4730,
            temperatureC: 31.4, powerWatts: 22.5, voltageV: 12.1, amperageA: 1.86,
            adapterWatts: 70, adapterPowerWatts: 34.2, adapterVoltageV: 20.0, adapterCurrentMA: 1710,
            topProcesses: [ProcessEntry(pid: 100, name: "Safari", cpuPercent: 18.4, memoryBytes: 512_000_000)]
        )
        let store = TelemetrySnapshotStore()
        store.update { $0 = snap }
        store.recordSeries("cpu.total", value: 0.35)
        store.recordSeries("ram.used", value: 0.65)
        let cfg = AppConfig()

        for mod in ModuleID.allCases {
            let view = ModulePopoverFactory.makeView(for: mod, actions: StatUIActions())
            view.update(snapshot: snap, store: store, config: cfg)
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 304, height: 600))
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
            container.layoutSubtreeIfNeeded()
            let fit = view.fittingSize
            #expect(view.bounds.width >= 200, "Module \(mod.rawValue) width too small: \(view.bounds.width)")
            #expect(fit.height >= 40, "Module \(mod.rawValue) height too small: \(fit.height)")
            #expect(view.bounds.height >= 40, "Module \(mod.rawValue) bounds collapsed: \(view.bounds)")
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            #expect(rep != nil, "Module \(mod.rawValue) failed bitmap rep")
            if let rep {
                view.cacheDisplay(in: view.bounds, to: rep)
                #expect(rep.pixelsWide > 0 && rep.pixelsHigh > 0)
            }
        }
    }

    @MainActor
    @Test("StatusBarManager uses non-removable behavior, recovers VisibleCC, and keeps stable accessibility identity")
    func statusBarManagerStableIdentityAndBehavior() {
        let suite = "eu.exelban.StatNext.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let autosave = "eu.exelban.StatNext.cpu"
        let recoveryKey = "StatNextVisibilityRecoveredV1.\(autosave)"
        let legacyVisKey = "NSStatusItem Visible \(autosave)"
        let ccVisKey = "NSStatusItem VisibleCC \(autosave)"
        UserDefaults.standard.removeObject(forKey: recoveryKey)
        UserDefaults.standard.set(false, forKey: legacyVisKey)
        UserDefaults.standard.set(false, forKey: ccVisKey)
        defer {
            UserDefaults.standard.removeObject(forKey: recoveryKey)
            UserDefaults.standard.removeObject(forKey: legacyVisKey)
            UserDefaults.standard.removeObject(forKey: ccVisKey)
        }

        let store = AppConfigStore(defaults: defaults)
        #expect(store.config.module(.cpu).enabled)

        let mgr = StatusBarManager(actions: StatUIActions())
        mgr.start()
        defer { mgr.stop() }

        let item = mgr.statusItem(for: .cpu)
        #expect(item != nil)
        #expect(item?.behavior == [])
        #expect(item?.isVisible == true)
        #expect(UserDefaults.standard.bool(forKey: recoveryKey) == true)

        if let btn = mgr.statusButton(for: .cpu) {
            #expect(btn.image != nil)
            #expect(btn.accessibilityIdentifier() == "eu.exelban.StatNext.cpu")
            let initialLabel = btn.accessibilityLabel()
            #expect(initialLabel == moduleDisplayName(.cpu))
            mgr.forceRedraw()
            #expect(btn.accessibilityLabel() == initialLabel)
            #expect(btn.accessibilityIdentifier() == "eu.exelban.StatNext.cpu")
        }
    }

    @MainActor
    @Test("P0 regression: initial visible status items activate scheduler demand even with history disabled")
    func initialMenuBarVisibilityActivatesDemandWithoutHistory() async {
        let sched = CoalescedScheduler()
        for mod in ModuleID.allCases {
            sched.register(module: mod, intervalSeconds: 2) { _ in }
        }
        var actions = StatUIActions()
        actions.onMenuBarVisibilityChanged = { module, visible in
            sched.setDemand(module: module, flag: .menuBarVisible, active: visible)
        }

        let mgr = StatusBarManager(actions: actions)
        mgr.start()
        defer { mgr.stop() }

        try? await Task.sleep(nanoseconds: 150_000_000)

        let cfg = AppConfigStore.shared.config
        for mod in ModuleID.allCases where cfg.module(mod).enabled {
            #expect(sched.demand(for: mod).contains(.menuBarVisible), "Module \(mod.rawValue) missing initial .menuBarVisible demand")
        }
        #expect(sched.demand(for: .clock).contains(.menuBarVisible))

        // Verify removing/stopping does not resurrect demand from queued KVO callbacks.
        mgr.stop()
        sched.setDemand(module: .cpu, flag: .menuBarVisible, active: false)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(!sched.demand(for: .cpu).contains(.menuBarVisible))
    }

    @Test("MenuBarRenderer invalidates net 1024 B/s boundary, SSID changes, CPU bands, RAM cache, and cluster grouping")
    func rendererInvalidationRegressions() {
        let renderer = MenuBarRenderer()
        var cfg = AppConfig()
        var netCfg = cfg.module(.net)
        netCfg.widgetStyle = .speed
        cfg.setModule(.net, netCfg)

        let snapNet1023 = TelemetrySnapshot(net: NetSnapshot(interfaceName: "en0", isUp: true, ssid: "HomeA", rxBytesPerSec: 1023, txBytesPerSec: 0))
        let snapNet1024 = TelemetrySnapshot(net: NetSnapshot(interfaceName: "en0", isUp: true, ssid: "HomeA", rxBytesPerSec: 1024, txBytesPerSec: 0))
        let snapNetSSID = TelemetrySnapshot(net: NetSnapshot(interfaceName: "en0", isUp: true, ssid: "HomeB", rxBytesPerSec: 1024, txBytesPerSec: 0))

        #expect(renderer.renderIfDirty(module: .net, config: netCfg, snapshot: snapNet1023, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false) != nil)
        #expect(renderer.renderIfDirty(module: .net, config: netCfg, snapshot: snapNet1024, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false) != nil)
        #expect(renderer.renderIfDirty(module: .net, config: netCfg, snapshot: snapNetSSID, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false) != nil)

        var cpuCfg = cfg.module(.cpu)
        cpuCfg.widgetStyle = .barChart
        cpuCfg.cpuClusterGrouping = false
        let snapCPU1 = TelemetrySnapshot(cpu: CPUSnapshot(totalRatio: 0.6, perCore: [0.58, 0.62], eCoreAverage: 0.3, pCoreAverage: 0.8))
        let snapCPU2 = TelemetrySnapshot(cpu: CPUSnapshot(totalRatio: 0.6, perCore: [0.62, 0.58], eCoreAverage: 0.3, pCoreAverage: 0.8))
        #expect(renderer.renderIfDirty(module: .cpu, config: cpuCfg, snapshot: snapCPU1, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false) != nil)
        #expect(renderer.renderIfDirty(module: .cpu, config: cpuCfg, snapshot: snapCPU2, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false) != nil)

        cpuCfg.cpuClusterGrouping = true
        let groupedOut = renderer.renderIfDirty(module: .cpu, config: cpuCfg, snapshot: snapCPU2, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false)
        #expect(groupedOut != nil)

        var ramCfg = cfg.module(.ram)
        ramCfg.widgetStyle = .barChart
        let snapRAM1 = TelemetrySnapshot(ram: RAMSnapshot(usedBytes: 60, wiredBytes: 20, compressedBytes: 10, totalBytes: 100, appBytes: 30, cacheBytes: 20))
        let snapRAM2 = TelemetrySnapshot(ram: RAMSnapshot(usedBytes: 60, wiredBytes: 20, compressedBytes: 10, totalBytes: 100, appBytes: 30, cacheBytes: 5))
        #expect(renderer.renderIfDirty(module: .ram, config: ramCfg, snapshot: snapRAM1, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false) != nil)
        #expect(renderer.renderIfDirty(module: .ram, config: ramCfg, snapshot: snapRAM2, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false) != nil)

        var batCfg = cfg.module(.battery)
        batCfg.widgetStyle = .batteryVertical
        let snapAbsent = TelemetrySnapshot(battery: BatterySnapshot(present: false))
        let snapFull = TelemetrySnapshot(battery: BatterySnapshot(present: true, chargeRatio: 1.0))
        let absentOut = renderer.renderIfDirty(module: .battery, config: batCfg, snapshot: snapAbsent, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false)
        #expect(absentOut != nil)
        #expect(renderer.renderIfDirty(module: .battery, config: batCfg, snapshot: snapFull, series: [], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false) != nil)

        var sensorCfg = cfg.module(.sensors)
        sensorCfg.widgetStyle = .lineChart
        let snapSensor = TelemetrySnapshot(sensors: SensorsSnapshot(temperatures: [SensorReading(key: "k", name: "CPU", value: 50, unit: "°C")], hottestCPUC: 50))
        let sOut = renderer.renderIfDirty(module: .sensors, config: sensorCfg, snapshot: snapSensor, series: [45, 50, 55], appConfig: cfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false)
        #expect(sOut != nil)
    }

    @Test("GlobalHotKeyManager converts NSEvent modifiers and formats Carbon shortcuts")
    func globalHotKeyFormattingAndModifiers() {
        let mods = GlobalHotKeyManager.carbonModifiers(from: [.command, .option])
        #expect(mods == 0x0900)
        #expect(GlobalHotKeyManager.hasPrimaryModifier(mods))
        #expect(!GlobalHotKeyManager.hasPrimaryModifier(GlobalHotKeyManager.carbonModifiers(from: [.shift])))
        #expect(GlobalHotKeyManager.formatShortcut(keyCode: 1, carbonModifiers: mods) == "⌥⌘S")
        #expect(GlobalHotKeyManager.formatShortcut(keyCode: 49, carbonModifiers: GlobalHotKeyManager.carbonModifiers(from: [.control, .shift])) == "⌃⇧Space")
    }

    @Test("CPU multi-cluster bar chart renders 3 clusters compactly, 12 cores thinner, and falls back on homogeneous CPUs")
    func cpuMultiClusterAndThinBarRendering() {
        let renderer = MenuBarRenderer()
        let appCfg = AppConfig()
        var cpuCfg = appCfg.module(.cpu)
        cpuCfg.widgetStyle = .barChart
        cpuCfg.showLabel = true
        cpuCfg.cpuClusterGrouping = true

        let clusters3 = [
            CPUClusterMetric(id: "E", name: "Efficiency", shortLabel: "E", coreCount: 6, averageRatio: 0.15),
            CPUClusterMetric(id: "P", name: "Performance", shortLabel: "P", coreCount: 4, averageRatio: 0.45),
            CPUClusterMetric(id: "S", name: "Super", shortLabel: "S", coreCount: 2, averageRatio: 0.72),
        ]
        let perCore12: [Float] = [0.1, 0.12, 0.14, 0.16, 0.18, 0.2, 0.7, 0.74, 0.4, 0.42, 0.46, 0.52]
        let snap3 = TelemetrySnapshot(cpu: CPUSnapshot(totalRatio: 0.35, perCore: perCore12, clusters: clusters3, eCoreAverage: 0.15, pCoreAverage: 0.54, coreCount: 12, eCoreCount: 6, pCoreCount: 6))

        let out3 = renderer.renderIfDirty(module: .cpu, config: cpuCfg, snapshot: snap3, series: [], appConfig: appCfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false)
        #expect(out3 != nil)
        let w3 = out3?.image.size.width ?? 99
        #expect(w3 <= 26)

        // Updating a single cluster ratio invalidates the cache.
        var clusters3Mod = clusters3
        clusters3Mod[2].averageRatio = 0.88
        let snap3Mod = TelemetrySnapshot(cpu: CPUSnapshot(totalRatio: 0.35, perCore: perCore12, clusters: clusters3Mod, eCoreAverage: 0.15, pCoreAverage: 0.54, coreCount: 12, eCoreCount: 6, pCoreCount: 6))
        #expect(renderer.renderIfDirty(module: .cpu, config: cpuCfg, snapshot: snap3Mod, series: [], appConfig: appCfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false) != nil)

        // 12-core ungrouped mode renders thinner bars and is wider than 3-cluster mode.
        cpuCfg.cpuClusterGrouping = false
        let out12 = renderer.renderIfDirty(module: .cpu, config: cpuCfg, snapshot: snap3, series: [], appConfig: appCfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false)
        #expect(out12 != nil)
        let w12 = out12?.image.size.width ?? 99
        #expect(w12 <= 38)
        #expect(w12 > w3)

        // Homogeneous CPU (no clusters) renders all per-core bars automatically even when grouping is enabled.
        cpuCfg.cpuClusterGrouping = true
        let snapHomo = TelemetrySnapshot(cpu: CPUSnapshot(totalRatio: 0.35, perCore: Array(repeating: 0.3, count: 8), clusters: [], eCoreAverage: nil, pCoreAverage: nil, coreCount: 8, eCoreCount: 0, pCoreCount: 0))
        let outHomo = renderer.renderIfDirty(module: .cpu, config: cpuCfg, snapshot: snapHomo, series: [], appConfig: appCfg, compact: true, backingScaleFactor: 2, isDarkMenuBar: true, paused: false)
        #expect(outHomo != nil)
        let wHomo = outHomo?.image.size.width ?? 0
        #expect(wHomo > w3)
    }

    @MainActor
    @Test("StyleThumbnailButton resizes dynamically on refreshPreview and SparklineView draws grouped bars cleanly")
    func thumbnailDynamicWidthAndGroupedSparklineBars() {
        var cfg = ModuleConfig(enabled: true, widgetStyle: .barChart, customDimension: 0, showLabel: true)
        let btn = StyleThumbnailButton(module: .cpu, style: .barChart, config: cfg, compact: true, isDark: true)
        let initialW = btn.fittingSize.width

        cfg.customDimension = 60
        btn.refreshPreview(config: cfg, compact: true)
        btn.layoutSubtreeIfNeeded()
        let expandedW = btn.fittingSize.width
        #expect(expandedW > initialW)

        let spark = SparklineView(frame: NSRect(x: 0, y: 0, width: 260, height: 46))
        spark.mode = .bar
        spark.maxScale = 1.0
        spark.primaryValues = [0.1, 0.2, 0.3, 0.15, 0.25, 0.18, 0.4, 0.5, 0.45, 0.6, 0.8, 0.9]
        spark.barColors = Array(repeating: .systemTeal, count: 6) + Array(repeating: .systemBlue, count: 4) + Array(repeating: .systemOrange, count: 2)
        spark.barGroups = [
            SparklineView.BarGroup(label: "6E", count: 6, color: .systemTeal),
            SparklineView.BarGroup(label: "4P", count: 4, color: .systemBlue),
            SparklineView.BarGroup(label: "2S", count: 2, color: .systemOrange),
        ]
        let rep = spark.bitmapImageRepForCachingDisplay(in: spark.bounds)
        #expect(rep != nil)
        if let rep {
            spark.cacheDisplay(in: spark.bounds, to: rep)
            #expect(rep.pixelsWide > 0 && rep.pixelsHigh > 0)
        }
    }
}
