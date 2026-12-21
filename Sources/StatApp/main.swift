import AppKit
import Foundation
import StatAPI
import StatCore
import StatFanControl
import StatProbes
import StatUI

private final class ProbeTelemetryAdapter: TelemetryController {
    let registry: ProbeRegistry

    init(registry: ProbeRegistry) {
        self.registry = registry
    }

    func setMenuBarVisible(_ module: ModuleID, _ visible: Bool) {
        registry.setMenuBarVisible(module, visible)
    }

    func setPopoverOpen(_ module: ModuleID, _ open: Bool) {
        registry.setPopoverOpen(module, open)
    }

    func setDashboardOpen(_ open: Bool) {
        registry.setDashboardOpen(open)
    }

    func applyConfig(_ config: AppConfig) {
        registry.applyConfig(config)
    }

    func refreshNow() {
        registry.refreshNow()
    }
}

private final class StatAppDelegate: NSObject, NSApplicationDelegate {
    private let scheduler = CoalescedScheduler()
    private let snapshotStore = TelemetrySnapshotStore.shared
    private let configStore = AppConfigStore.shared
    private let historyStore = HistoryStore.shared

    private var probeRegistry: ProbeRegistry!
    private var telemetryAdapter: ProbeTelemetryAdapter!
    private var apiServer: LocalAPIServer!
    private var statusBarManager: StatusBarManager!
    private let globalHotKeyManager = GlobalHotKeyManager()
    private var lastAppliedHotKeyConfig: GlobalHotKeyConfig?

    private var settingsWindowController: SettingsWindowController?
    private var historyWindowController: HistoryWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private var fanSensorListenerID: UUID?
    private var apiConfigObserverID: UUID?
    private var isPaused = false
    private var overrideHTTPPort: UInt16?
    private var overrideSocketPath: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        if let portStr = env["STAT_TEST_HTTP_PORT"], let port = UInt16(portStr) {
            overrideHTTPPort = port
        }
        if let sock = env["STAT_TEST_SOCKET_PATH"], !sock.isEmpty {
            overrideSocketPath = sock
        }

        // First-launch non-destructive migration of module toggles from legacy Stats Compact.
        if env["STAT_SKIP_MIGRATION"] != "1" {
            configStore.importFromStatsCompact(force: false)
        }

        // Configure history retention and hard cap.
        let cfg = configStore.config
        historyStore.configure(retentionDays: cfg.history.retentionDays, maxDatabaseBytes: cfg.history.maxDatabaseBytes)
        scheduler.setLowPowerThrottlingEnabled(cfg.lowPowerThrottling)

        // Build demand-driven probe registry (zero polling when demand == 0).
        probeRegistry = ProbeRegistry(
            scheduler: scheduler,
            snapshotStore: snapshotStore,
            configStore: configStore,
            historyStore: historyStore
        )
        telemetryAdapter = ProbeTelemetryAdapter(registry: probeRegistry)

        // Build industry-standard local API server (Prometheus/OpenMetrics + OTLP + OpenAPI 3.1 + SSE + UDS).
        apiServer = LocalAPIServer(snapshotStore: snapshotStore, historyStore: historyStore) { [weak self] active in
            self?.probeRegistry.setAPISubscribed(active)
        }
        applyAPIConfig(cfg.api)

        // Wire decoupled UI actions (zero compile-time coupling inside StatUI).
        let actions = currentUIActions()

        // Observe API / power / fan / hotkey config changes (sync fan listener & hotkey on main thread to avoid races).
        apiConfigObserverID = configStore.addObserver { [weak self] updated in
            self?.historyStore.configure(retentionDays: updated.history.retentionDays, maxDatabaseBytes: updated.history.maxDatabaseBytes)
            self?.scheduler.setLowPowerThrottlingEnabled(updated.lowPowerThrottling)
            self?.applyAPIConfig(updated.api)
            let fanEnabled = updated.fanControlEnabled
            let hotKeyCfg = updated.globalHotKey
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.syncFanControlSubscription(enabled: fanEnabled)
                if self.lastAppliedHotKeyConfig != hotKeyCfg {
                    self.lastAppliedHotKeyConfig = hotKeyCfg
                    self.globalHotKeyManager.apply(config: hotKeyCfg)
                }
            }
        }

        // Only attach fan curve listener when user explicitly enabled Fan Control.
        syncFanControlSubscription(enabled: cfg.fanControlEnabled)

        // Observe sleep/wake/screen lock to suspend/throttle telemetry cleanly.
        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(self, selector: #selector(handleSystemSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(handleSystemWake), name: NSWorkspace.didWakeNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(handleScreenSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(handleScreenWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(handleSessionResign), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(handleSessionBecome), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        // Start native status bar manager (zero eager popovers/settings/dashboard views!).
        statusBarManager = StatusBarManager(actions: actions)
        statusBarManager.start()

        // Start probes & coalesced scheduler.
        probeRegistry.start()

        // Permissionless Carbon global hotkey (zero Accessibility prompt).
        globalHotKeyManager.onTrigger = { [weak self] target in
            guard let self else { return }
            if target == "overview" {
                if let win = self.settingsWindowController?.window, win.isVisible, NSApp.isActive,
                   self.settingsWindowController?.currentSectionIdentifier == "overview" {
                    win.performClose(nil)
                } else {
                    self.openSettings(section: "overview")
                }
            } else if let mod = ModuleID(rawValue: target) {
                if !(self.statusBarManager?.togglePopover(for: mod) ?? false) {
                    self.openSettings(section: "overview")
                }
            } else {
                self.openSettings(section: "overview")
            }
        }
        lastAppliedHotKeyConfig = cfg.globalHotKey
        globalHotKeyManager.apply(config: cfg.globalHotKey)

        // Optional headless test hooks for local verification of every window & popover.
        if env["STAT_TEST_OPEN_SETTINGS"] == "1" {
            openSettings(section: env["STAT_TEST_OPEN_SECTION"] ?? "overview")
        }
        if env["STAT_TEST_OPEN_ONBOARDING"] == "1" {
            openOnboarding()
        }
        if let modRaw = env["STAT_TEST_OPEN_POPOVER"], let mod = ModuleID(rawValue: modRaw) {
            let dumpPath = env["STAT_TEST_DUMP_POPOVER_PNG"]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.statusBarManager?.openPopoverForTesting(module: mod, dumpPNGPath: dumpPath)
            }
        }
        if env["STAT_TEST_DUMP_STATUS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.statusBarManager?.dumpStatusDiagnostics()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let id = apiConfigObserverID {
            configStore.removeObserver(id)
            apiConfigObserverID = nil
        }
        if let id = fanSensorListenerID {
            snapshotStore.removeListener(id)
            fanSensorListenerID = nil
        }
        settingsWindowController?.close()
        settingsWindowController = nil
        historyWindowController?.close()
        historyWindowController = nil
        onboardingWindowController?.close()
        onboardingWindowController = nil
        globalHotKeyManager.stop()
        statusBarManager?.stop()
        apiServer?.stop()
        probeRegistry?.stop()
        FanControlManager.shared.shutdown()
        historyStore.flush()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openSettings(section: "overview")
        }
        return true
    }

    // MARK: - Helpers

    private func applyAPIConfig(_ api: APIConfig) {
        var effective = api
        if let port = overrideHTTPPort {
            effective.httpEnabled = true
            effective.httpPort = port
        }
        if overrideSocketPath != nil {
            effective.unixSocketEnabled = true
        }
        apiServer.apply(config: effective, socketPath: overrideSocketPath ?? AppConfigStore.defaultSocketPath())
    }

    private func apiStatusSummary() -> String {
        var parts: [String] = []
        if apiServer.isHTTPRunning, let port = apiServer.activeHTTPPort {
            parts.append("HTTP 127.0.0.1:\(port)")
        }
        if apiServer.isUnixSocketRunning, let sock = apiServer.activeSocketPath {
            parts.append("UDS \(sock)")
        }
        if parts.isEmpty {
            return L("api.status.stopped")
        }
        return parts.joined(separator: " • ")
    }

    private func syncFanControlSubscription(enabled: Bool) {
        probeRegistry.setFanControlActive(enabled)
        if enabled {
            if fanSensorListenerID == nil {
                fanSensorListenerID = snapshotStore.addListener { snap in
                    guard let sensors = snap.sensors else { return }
                    FanControlManager.shared.processSensorsSnapshot(sensors)
                }
            }
        } else if let id = fanSensorListenerID {
            snapshotStore.removeListener(id)
            fanSensorListenerID = nil
            FanControlManager.shared.restoreAutomaticAll()
        }
    }

    private func openSettings(section: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let existing = self.settingsWindowController {
                if let section { existing.selectSection(section) }
                existing.showWindow(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            var actions = self.currentUIActions()
            actions.onAPIStatusSummary = { [weak self] in self?.apiStatusSummary() ?? "" }
            let controller = SettingsWindowController(actions: actions, initialSection: section) { [weak self] in
                self?.settingsWindowController = nil
            }
            self.settingsWindowController = controller
            controller.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func openOnboarding() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let existing = self.onboardingWindowController {
                existing.showWindow(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            let controller = OnboardingWindowController(actions: self.currentUIActions()) { [weak self] in
                self?.onboardingWindowController = nil
            }
            self.onboardingWindowController = controller
            controller.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func openHistory(module: ModuleID?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let existing = self.historyWindowController {
                if let module { existing.selectModule(module) }
                existing.showWindow(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            let controller = HistoryWindowController(initialModule: module) { [weak self] in
                self?.historyWindowController = nil
            }
            self.historyWindowController = controller
            controller.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func currentUIActions() -> StatUIActions {
        var actions = StatUIActions()
        actions.bind(telemetry: telemetryAdapter)
        actions.onResetNetworkTotals = { [weak self] in
            self?.probeRegistry.resetNetworkTotals()
        }
        actions.onRefreshPublicIP = { [weak self] in
            self?.probeRegistry.refreshNetworkPublicIP()
        }
        actions.onRequestLocationPermission = { [weak self] in
            self?.probeRegistry.requestNetworkLocationPermission()
        }
        actions.onTogglePause = { [weak self] in
            guard let self else { return false }
            self.isPaused.toggle()
            if self.isPaused && self.configStore.config.fanControlEnabled {
                FanControlManager.shared.restoreAutomaticAll()
            }
            self.scheduler.setUserPaused(self.isPaused)
            return self.isPaused
        }
        actions.isPaused = { [weak self] in self?.isPaused ?? false }
        actions.onOpenDashboard = { [weak self] in self?.openSettings(section: "overview") }
        actions.onOpenHistory = { [weak self] module in self?.openHistory(module: module) }
        actions.onOpenSettings = { [weak self] section in self?.openSettings(section: section) }
        actions.onOpenOnboarding = { [weak self] in self?.openOnboarding() }
        actions.onQuit = { NSApp.terminate(nil) }
        actions.onAPIStatusSummary = { [weak self] in self?.apiStatusSummary() ?? "" }
        actions.onAPISocketPath = { [weak self] in self?.overrideSocketPath ?? AppConfigStore.defaultSocketPath() }
        actions.hasControllableFans = { [weak self] in
            let fans = self?.snapshotStore.snapshot.sensors?.fans ?? []
            return FanControlManager.shared.hasControllableFans(fans)
        }
        actions.fanControlViewProvider = { [weak self] in
            guard let self else { return NSView() }
            return FanControlSettingsView.makeView(snapshotStore: self.snapshotStore) { [weak self] active in
                guard let self else { return }
                let keepActive = active || self.configStore.config.fanControlEnabled
                self.probeRegistry.setFanControlActive(keepActive)
            }
        }
        return actions
    }

    @objc private func handleSystemSleep() {
        scheduler.setSystemSleeping(true)
    }

    @objc private func handleSystemWake() {
        scheduler.setSystemSleeping(false)
        probeRegistry.handleSystemWake()
    }

    @objc private func handleScreenSleep() {
        scheduler.setDisplaySleeping(true)
    }

    @objc private func handleScreenWake() {
        scheduler.setDisplaySleeping(false)
        scheduler.runOnceAsync()
    }

    @objc private func handleSessionResign() {
        scheduler.setSessionInactive(true)
    }

    @objc private func handleSessionBecome() {
        scheduler.setSessionInactive(false)
        scheduler.runOnceAsync()
    }
}

// Single-instance guard before creating any readers or UI.
if let bundleID = Bundle.main.bundleIdentifier, bundleID == "eu.exelban.StatNext" {
    let current = NSRunningApplication.current
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    if let existing = running.first(where: { $0.processIdentifier != current.processIdentifier && !$0.isTerminated }) {
        existing.activate()
        exit(0)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
private let delegate = StatAppDelegate()
app.delegate = delegate
app.run()
