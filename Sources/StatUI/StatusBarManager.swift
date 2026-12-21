import AppKit
import StatCore

/// Native macOS status bar item manager.
/// - ZERO private APIs (no `externalItemContentPadding`, no `class_addMethod`, no preferred position writes, no forced `isVisible = true`).
/// - Uses synchronous `autosaveName`, default non-removable behavior (Bartender/Command-drag safe), stable Accessibility identity, KVO `isVisible`, offscreen `button.image` rendering, and dirty-diff caching.
public final class StatusBarManager: NSObject, @unchecked Sendable {
    public let popoverController: PopoverController

    private var actions: StatUIActions
    private let renderer = MenuBarRenderer()
    private var statusItems: [ModuleID: NSStatusItem] = [:]
    private var visibilityObservations: [ModuleID: NSKeyValueObservation] = [:]
    private var visibleStates: [ModuleID: Bool] = [:]
    private var fallbackItem: NSStatusItem?

    private var snapshotListenerID: UUID?
    private var configObserverID: UUID?
    private var themeObserver: NSObjectProtocol?
    private var appearanceObservation: NSKeyValueObservation?
    private let scheduleLock = NSLock()
    private var pendingRenderScheduled = false

    public init(actions: StatUIActions) {
        self.actions = actions
        self.popoverController = PopoverController(actions: actions)
        super.init()
    }

    deinit {
        stop()
    }

    public func updateActions(_ actions: StatUIActions) {
        self.actions = actions
        self.popoverController.updateActions(actions)
    }

    public func start() {
        syncItemsWithConfig(AppConfigStore.shared.config)
        renderAllDirty(snapshot: TelemetrySnapshotStore.shared.snapshot, config: AppConfigStore.shared.config)

        if snapshotListenerID == nil {
            snapshotListenerID = TelemetrySnapshotStore.shared.addListener { [weak self] _ in
                self?.scheduleRender()
            }
        }
        if configObserverID == nil {
            configObserverID = AppConfigStore.shared.addObserver { [weak self] config in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.renderer.invalidateAll()
                    self.syncItemsWithConfig(config)
                    self.renderAllDirty(snapshot: TelemetrySnapshotStore.shared.snapshot, config: config)
                }
            }
        }
        if themeObserver == nil {
            themeObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.forceRedraw()
            }
        }
        if appearanceObservation == nil {
            appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.forceRedraw()
                }
            }
        }
    }

    public func stop() {
        if let obs = themeObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            themeObserver = nil
        }
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        if let id = snapshotListenerID {
            TelemetrySnapshotStore.shared.removeListener(id)
            snapshotListenerID = nil
        }
        if let id = configObserverID {
            AppConfigStore.shared.removeObserver(id)
            configObserverID = nil
        }
        popoverController.close()
        for (_, obs) in visibilityObservations { obs.invalidate() }
        visibilityObservations.removeAll()
        for (_, item) in statusItems {
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItems.removeAll()
        visibleStates.removeAll()
        removeFallbackItem()
    }

    public func statusItem(for module: ModuleID) -> NSStatusItem? {
        statusItems[module]
    }

    public func statusButton(for module: ModuleID) -> NSStatusBarButton? {
        statusItems[module]?.button
    }

    @discardableResult
    public func togglePopover(for module: ModuleID) -> Bool {
        guard let item = statusItems[module], item.isVisible, let button = item.button else {
            return false
        }
        popoverController.toggle(module: module, relativeTo: button)
        return true
    }

    public func dumpStatusDiagnostics() {
        for module in ModuleID.allCases {
            guard let item = statusItems[module] else { continue }
            let btn = item.button
            let imgSize = btn?.image?.size ?? .zero
            let btnFrame = btn?.frame ?? .zero
            let winFrame = btn?.window?.frame ?? .zero
            fputs(
                "[STATUS] module=\(module.rawValue) isVisible=\(item.isVisible) length=\(item.length) imageSize=\(NSStringFromSize(imgSize)) buttonFrame=\(NSStringFromRect(btnFrame)) windowFrame=\(NSStringFromRect(winFrame))\n",
                stderr
            )
        }
        if let fb = fallbackItem {
            let btn = fb.button
            let imgSize = btn?.image?.size ?? .zero
            let btnFrame = btn?.frame ?? .zero
            let winFrame = btn?.window?.frame ?? .zero
            fputs(
                "[STATUS] module=fallback isVisible=\(fb.isVisible) length=\(fb.length) imageSize=\(NSStringFromSize(imgSize)) buttonFrame=\(NSStringFromRect(btnFrame)) windowFrame=\(NSStringFromRect(winFrame))\n",
                stderr
            )
        }
    }

    public func openPopoverForTesting(module: ModuleID, dumpPNGPath: String?) {
        guard let button = statusItems[module]?.button else {
            fputs("[TEST] statusButton missing for \(module.rawValue)\n", stderr)
            return
        }
        popoverController.show(module: module, relativeTo: button)
        if let dumpPNGPath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, let root = self.popoverController.activeContentRootView() else {
                    fputs("[TEST] popover activeContentRootView is nil\n", stderr)
                    return
                }
                root.layoutSubtreeIfNeeded()
                let pop = self.popoverController.activePopover
                fputs("[TEST] popover module=\(module.rawValue) isShown=\(pop?.isShown ?? false) contentSize=\(String(describing: pop?.contentSize)) rootFrame=\(NSStringFromRect(root.frame)) subviews=\(root.subviews.count)\n", stderr)
                let bounds = root.bounds
                guard bounds.width > 1, bounds.height > 1,
                      let rep = root.bitmapImageRepForCachingDisplay(in: bounds) else {
                    fputs("[TEST] failed bitmapImageRepForCachingDisplay for bounds=\(NSStringFromRect(bounds))\n", stderr)
                    return
                }
                root.cacheDisplay(in: bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: URL(fileURLWithPath: dumpPNGPath))
                    fputs("[TEST] wrote popover PNG (\(data.count) bytes) to \(dumpPNGPath)\n", stderr)
                }
            }
        }
    }

    public func forceRedraw() {
        renderer.invalidateAll()
        renderAllDirty(snapshot: TelemetrySnapshotStore.shared.snapshot, config: AppConfigStore.shared.config)
    }

    // MARK: - Item Lifecycle

    private func syncItemsWithConfig(_ config: AppConfig) {
        var anyEnabled = false

        for module in ModuleID.allCases {
            let enabled = config.module(module).enabled
            if enabled {
                anyEnabled = true
                if statusItems[module] == nil {
                    createItem(for: module)
                }
            } else {
                removeItem(for: module)
            }
        }

        if anyEnabled {
            removeFallbackItem()
        } else {
            ensureFallbackItem()
        }
    }

    private func visibilityRecoveryKey(autosave: String) -> String {
        "StatNextVisibilityRecoveredV1.\(autosave)"
    }

    public func resetMenuBarVisibilityRecovery() {
        for module in ModuleID.allCases {
            let autosave = "eu.exelban.StatNext.\(module.rawValue)"
            UserDefaults.standard.removeObject(forKey: visibilityRecoveryKey(autosave: autosave))
            clearStaleVisibilityKeys(autosave: autosave)
        }
        let fb = "eu.exelban.StatNext.fallback"
        UserDefaults.standard.removeObject(forKey: visibilityRecoveryKey(autosave: fb))
        clearStaleVisibilityKeys(autosave: fb)
        for (module, item) in statusItems {
            if !item.isVisible {
                item.isVisible = true
            }
            visibleStates[module] = item.isVisible
            actions.onMenuBarVisibilityChanged?(module, item.isVisible)
        }
        if let fbItem = fallbackItem, !fbItem.isVisible {
            fbItem.isVisible = true
        }
    }

    private func clearStaleVisibilityKeys(autosave: String) {
        for key in ["NSStatusItem Visible \(autosave)", "NSStatusItem VisibleCC \(autosave)"] {
            if UserDefaults.standard.object(forKey: key) != nil {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    private func createItem(for module: ModuleID) {
        let autosave = "eu.exelban.StatNext.\(module.rawValue)"
        let recoveryKey = visibilityRecoveryKey(autosave: autosave)
        let forceRecover = ProcessInfo.processInfo.environment["STAT_FORCE_RECOVER_VISIBILITY"] == "1"
        let needsOneShotRecovery = forceRecover || !UserDefaults.standard.bool(forKey: recoveryKey)
        if needsOneShotRecovery {
            // One-shot versioned recovery for stale legacy Visible / macOS 26/27 VisibleCC keys left by older builds or interrupted drags.
            clearStaleVisibilityKeys(autosave: autosave)
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Assign autosaveName synchronously immediately after creation.
        item.autosaveName = autosave
        // Keep default behavior (`[]`) so Bartender 7 / Command-drag reordering cannot trigger poof-removal.
        item.behavior = []
        if needsOneShotRecovery {
            if !item.isVisible {
                item.isVisible = true
            }
            UserDefaults.standard.set(true, forKey: recoveryKey)
        }

        if let button = item.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.tag = moduleIndex(module)
            button.setAccessibilityRole(.button)
            button.setAccessibilityIdentifier(autosave)
            button.setAccessibilityLabel(moduleDisplayName(module))
        }

        statusItems[module] = item

        // Observe system-controlled visibility (System Settings -> Menu Bar) so hidden items stop rendering & polling.
        // Do NOT pre-populate `visibleStates[module]` before registering `.initial`, otherwise the initial `true` transition is swallowed!
        let obs = item.observe(\.isVisible, options: [.initial, .new]) { [weak self] observed, change in
            guard let visible = change.newValue else { return }
            DispatchQueue.main.async { [weak self, weak observed] in
                guard let self, let observed,
                      self.statusItems[module] === observed,
                      self.visibleStates[module] != visible else { return }
                self.visibleStates[module] = visible
                self.actions.onMenuBarVisibilityChanged?(module, visible)
                if visible {
                    self.renderer.invalidate(module: module)
                    self.scheduleRender()
                }
            }
        }
        visibilityObservations[module] = obs
    }

    private func removeItem(for module: ModuleID) {
        visibilityObservations.removeValue(forKey: module)?.invalidate()
        visibleStates.removeValue(forKey: module)
        renderer.invalidate(module: module)
        if let item = statusItems.removeValue(forKey: module) {
            if popoverController.currentModule == module {
                popoverController.close()
            }
            NSStatusBar.system.removeStatusItem(item)
            actions.onMenuBarVisibilityChanged?(module, false)
        }
    }

    private func ensureFallbackItem() {
        guard fallbackItem == nil else { return }
        let autosave = "eu.exelban.StatNext.fallback"
        let recoveryKey = visibilityRecoveryKey(autosave: autosave)
        let forceRecover = ProcessInfo.processInfo.environment["STAT_FORCE_RECOVER_VISIBILITY"] == "1"
        let needsOneShotRecovery = forceRecover || !UserDefaults.standard.bool(forKey: recoveryKey)
        if needsOneShotRecovery {
            clearStaleVisibilityKeys(autosave: autosave)
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = autosave
        item.behavior = []
        if needsOneShotRecovery {
            if !item.isVisible {
                item.isVisible = true
            }
            UserDefaults.standard.set(true, forKey: recoveryKey)
        }
        if let button = item.button {
            let icon = HIGTheme.symbol("gauge.with.dots.needle.bottom.50percent", size: 14, weight: .medium)
            icon?.isTemplate = true
            button.image = icon
            button.target = self
            button.action = #selector(fallbackClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityRole(.button)
            button.setAccessibilityIdentifier(autosave)
            button.setAccessibilityLabel("Stat")
        }
        fallbackItem = item
    }

    private func removeFallbackItem() {
        if let item = fallbackItem {
            NSStatusBar.system.removeStatusItem(item)
            fallbackItem = nil
        }
    }

    // MARK: - Rendering (Coalesced & Dirty-Diffed)

    private func scheduleRender() {
        scheduleLock.lock()
        if pendingRenderScheduled {
            scheduleLock.unlock()
            return
        }
        pendingRenderScheduled = true
        scheduleLock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduleLock.lock()
            self.pendingRenderScheduled = false
            self.scheduleLock.unlock()
            self.renderAllDirty(
                snapshot: TelemetrySnapshotStore.shared.snapshot,
                config: AppConfigStore.shared.config
            )
        }
    }

    private func renderAllDirty(snapshot: TelemetrySnapshot, config: AppConfig) {
        let store = TelemetrySnapshotStore.shared
        let paused = actions.isPaused?() ?? false

        for (module, item) in statusItems {
            // Skip rendering completely when hidden by macOS Menu Bar settings.
            if visibleStates[module] == false { continue }
            guard let button = item.button else { continue }

            let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (primary, secondary) = seriesFor(module: module, store: store)

            if let output = renderer.renderIfDirty(
                module: module,
                config: config.module(module),
                snapshot: snapshot,
                series: primary,
                secondarySeries: secondary,
                appConfig: config,
                compact: config.compactMode,
                backingScaleFactor: scale,
                isDarkMenuBar: isDark,
                paused: paused
            ) {
                button.image = output.image
                button.toolTip = output.toolTip
                // Keep accessibilityLabel & accessibilityIdentifier stable across ticks so Bartender 7 / Ice never lose identity mid-drag.
                button.setAccessibilityValue(output.accessibilityLabel)
            }
        }
    }

    private func seriesFor(module: ModuleID, store: TelemetrySnapshotStore) -> ([Float], [Float]) {
        switch module {
        case .cpu:
            return (
                TelemetrySeriesHelper.firstSeries(in: store, keys: ["cpu.total", "cpu.user", "cpu"]),
                TelemetrySeriesHelper.firstSeries(in: store, keys: ["cpu.system"])
            )
        case .gpu:
            return (TelemetrySeriesHelper.firstSeries(in: store, keys: ["gpu.utilization", "gpu.util", "gpu"]), [])
        case .ram:
            return (TelemetrySeriesHelper.firstSeries(in: store, keys: ["ram.used", "ram"]), [])
        case .disk:
            return (
                TelemetrySeriesHelper.firstSeries(in: store, keys: ["disk.read"]),
                TelemetrySeriesHelper.firstSeries(in: store, keys: ["disk.write"])
            )
        case .net:
            return (
                TelemetrySeriesHelper.firstSeries(in: store, keys: ["net.rx"]),
                TelemetrySeriesHelper.firstSeries(in: store, keys: ["net.tx"])
            )
        case .sensors:
            return (TelemetrySeriesHelper.firstSeries(in: store, keys: ["sensors.hottest"]), [])
        default:
            return ([], [])
        }
    }

    // MARK: - Click & Context Menu

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let all = ModuleID.allCases
        guard all.indices.contains(sender.tag) else { return }
        let module = all[sender.tag]

        if isContextMenuEvent() {
            showContextMenu(relativeTo: sender)
        } else {
            popoverController.toggle(module: module, relativeTo: sender)
        }
    }

    @objc private func fallbackClicked(_ sender: NSStatusBarButton) {
        showContextMenu(relativeTo: sender)
    }

    private func isContextMenuEvent() -> Bool {
        guard let event = NSApp.currentEvent else { return false }
        if event.type == .rightMouseUp || event.type == .rightMouseDown { return true }
        return event.modifierFlags.contains(.control)
    }

    private func showContextMenu(relativeTo button: NSStatusBarButton) {
        popoverController.close()
        let menu = NSMenu()
        menu.addItem(makeMenuItem(title: L("menu.dashboard"), action: #selector(menuDashboard), key: "d"))
        menu.addItem(makeMenuItem(title: L("menu.history"), action: #selector(menuHistory), key: "h"))
        menu.addItem(makeMenuItem(title: L("menu.settings"), action: #selector(menuSettings), key: ","))
        menu.addItem(makeMenuItem(title: L("menu.guide"), action: #selector(menuGuide), key: ""))
        menu.addItem(.separator())

        let paused = actions.isPaused?() ?? false
        let pauseTitle = paused ? L("menu.resume") : L("menu.pause")
        menu.addItem(makeMenuItem(title: pauseTitle, action: #selector(menuTogglePause), key: ""))
        menu.addItem(makeMenuItem(title: L("menu.refresh"), action: #selector(menuRefresh), key: "r"))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(title: L("menu.quit"), action: #selector(menuQuit), key: "q"))

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    private func makeMenuItem(title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func menuDashboard() { actions.onOpenDashboard?() }
    @objc private func menuHistory() { actions.onOpenHistory?(nil) }
    @objc private func menuSettings() { actions.onOpenSettings?(nil) }
    @objc private func menuGuide() { actions.onOpenOnboarding?() }
    @objc private func menuTogglePause() {
        _ = actions.onTogglePause?()
        forceRedraw()
    }
    @objc private func menuRefresh() { actions.onRefreshNow?() }
    @objc private func menuQuit() {
        if let onQuit = actions.onQuit {
            onQuit()
        } else {
            NSApp.terminate(nil)
        }
    }

    private func moduleIndex(_ module: ModuleID) -> Int {
        ModuleID.allCases.firstIndex(of: module) ?? 0
    }
}
