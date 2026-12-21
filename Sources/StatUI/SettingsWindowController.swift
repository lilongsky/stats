import AppKit
import ServiceManagement
import StatCore
import UniformTypeIdentifiers

/// Lazy native macOS Settings window built with `NSSplitViewController` sidebar
/// and `NSToolbar` (`.unified`), completely released on close.
public final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, @unchecked Sendable {
    private enum Section: String, CaseIterable {
        case overview
        case modules
        case menubar
        case history
        case api
        case fan
        case general

        var title: String { L("settings.section.\(rawValue)") }

        var symbolName: String {
            switch self {
            case .overview: return "square.grid.2x2"
            case .modules: return "square.stack.3d.up"
            case .menubar: return "menubar.rectangle"
            case .history: return "chart.xyaxis.line"
            case .api: return "terminal"
            case .fan: return "fanblades"
            case .general: return "gearshape"
            }
        }
    }

    private let actions: StatUIActions
    private let onClose: (() -> Void)?
    private let splitVC = NSSplitViewController()
    private let sidebarTable = NSTableView()
    private let detailContainer = NSView()

    private var activeSection: Section = .overview
    private var dashboardView: DashboardView?
    private var snapshotListenerID: UUID?
    private var configObserverID: UUID?
    private var apiTokenRevealed = false
    private var apiTokenField: NSTextField?
    private var apiRevealButton: NSButton?
    private var apiStatusLabel: NSTextField?
    private var apiEndpointRows: [(path: String, label: NSTextField, button: NSButton)] = []
    private var historyDBSizeLabel: NSTextField?
    private weak var modulesPreviewStrip: LiveMenuBarPreviewStrip?
    private var hotKeyMonitor: Any?
    private var hotKeyResignObserver: NSObjectProtocol?
    private weak var hotKeyRecordButton: NSButton?
    private weak var hotKeyValueLabel: NSTextField?
    private weak var hotKeyHintLabel: NSTextField?

    public var currentSectionIdentifier: String { activeSection.rawValue }

    public init(actions: StatUIActions, initialSection: String? = nil, onClose: (() -> Void)? = nil) {
        self.actions = actions
        self.onClose = onClose
        if let initialSection, let match = Section(rawValue: initialSection) {
            self.activeSection = match
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = L("settings.title")
        win.titleVisibility = .visible
        win.toolbarStyle = .unified
        win.toolbar = NSToolbar(identifier: "eu.exelban.StatNext.settings.toolbar")
        win.minSize = NSSize(width: 680, height: 480)
        win.isReleasedWhenClosed = false
        win.center()

        super.init(window: win)
        win.delegate = self

        setupSplitView()
        win.contentViewController = splitVC
        selectSection(activeSection)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func selectSection(_ identifier: String) {
        if let sec = Section(rawValue: identifier) {
            selectSection(sec)
        }
    }

    public func windowWillClose(_ notification: Notification) {
        teardownObserversAndDashboard()
        window?.contentViewController = nil
        onClose?()
    }

    private func teardownObserversAndDashboard() {
        stopHotKeyRecording()
        if let id = snapshotListenerID {
            TelemetrySnapshotStore.shared.removeListener(id)
            snapshotListenerID = nil
        }
        if let id = configObserverID {
            AppConfigStore.shared.removeObserver(id)
            configObserverID = nil
        }
        if dashboardView != nil {
            actions.onDashboardDemandChanged?(false)
            dashboardView = nil
        }
    }

    // MARK: - Split View & Sidebar

    private func setupSplitView() {
        let sidebarVC = NSViewController()
        let sidebarRoot = NSView(frame: NSRect(x: 0, y: 0, width: 190, height: 500))
        sidebarRoot.autoresizingMask = [.width, .height]

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Section"))
        col.resizingMask = .autoresizingMask
        sidebarTable.addTableColumn(col)
        sidebarTable.headerView = nil
        sidebarTable.rowHeight = 30
        sidebarTable.style = .sourceList
        sidebarTable.backgroundColor = .clear
        sidebarTable.dataSource = self
        sidebarTable.delegate = self
        sidebarTable.setAccessibilityLabel(L("settings.title"))

        let sidebarScroll = NSScrollView()
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false
        sidebarScroll.drawsBackground = false
        sidebarScroll.borderType = .noBorder
        sidebarScroll.documentView = sidebarTable
        sidebarScroll.hasVerticalScroller = true

        sidebarRoot.addSubview(sidebarScroll)
        NSLayoutConstraint.activate([
            sidebarScroll.topAnchor.constraint(equalTo: sidebarRoot.topAnchor, constant: 48),
            sidebarScroll.bottomAnchor.constraint(equalTo: sidebarRoot.bottomAnchor, constant: -10),
            sidebarScroll.leadingAnchor.constraint(equalTo: sidebarRoot.leadingAnchor),
            sidebarScroll.trailingAnchor.constraint(equalTo: sidebarRoot.trailingAnchor),
        ])
        sidebarVC.view = sidebarRoot

        let detailVC = NSViewController()
        detailContainer.frame = NSRect(x: 0, y: 0, width: 580, height: 500)
        detailContainer.autoresizingMask = [.width, .height]
        detailVC.view = detailContainer

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 175
        sidebarItem.maximumThickness = 220
        sidebarItem.canCollapse = false

        let detailItem = NSSplitViewItem(viewController: detailVC)
        detailItem.minimumThickness = 480

        splitVC.addSplitViewItem(sidebarItem)
        splitVC.addSplitViewItem(detailItem)

        configObserverID = AppConfigStore.shared.addObserver { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.historyDBSizeLabel?.stringValue = HIGTheme.formatBytes(UInt64(max(0, HistoryStore.shared.databaseFileSizeBytes())))
                self.apiStatusLabel?.stringValue = self.actions.onAPIStatusSummary?() ?? L("settings.api.statusUnknown")
            }
        }
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        Section.allCases.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let sec = Section.allCases[row]
        let cell = NSTableCellView()
        let img = NSImageView()
        img.translatesAutoresizingMaskIntoConstraints = false
        img.image = HIGTheme.symbol(sec.symbolName, size: 13, weight: .medium, color: .secondaryLabelColor)
        let tf = HIGTheme.makeLabel(sec.title, font: HIGTheme.bodyFont(12.5, weight: .medium))
        cell.addSubview(img)
        cell.addSubview(tf)
        cell.imageView = img
        cell.textField = tf
        NSLayoutConstraint.activate([
            img.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            img.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            img.widthAnchor.constraint(equalToConstant: 18),
            img.heightAnchor.constraint(equalToConstant: 18),
            tf.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 8),
            tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.setAccessibilityLabel(sec.title)
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let row = sidebarTable.selectedRow
        guard Section.allCases.indices.contains(row) else { return }
        let sec = Section.allCases[row]
        if sec != activeSection {
            selectSection(sec)
        }
    }

    private func selectSection(_ section: Section) {
        stopHotKeyRecording()
        activeSection = section
        if let idx = Section.allCases.firstIndex(of: section), sidebarTable.selectedRow != idx {
            sidebarTable.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        }

        // Release dashboard & live listener when leaving Overview.
        if section != .overview {
            if let id = snapshotListenerID {
                TelemetrySnapshotStore.shared.removeListener(id)
                snapshotListenerID = nil
            }
            if dashboardView != nil {
                actions.onDashboardDemandChanged?(false)
                dashboardView = nil
            }
        }

        apiTokenField = nil
        apiRevealButton = nil
        apiStatusLabel = nil
        historyDBSizeLabel = nil

        for sub in detailContainer.subviews {
            sub.removeFromSuperview()
        }

        let pane: NSView
        switch section {
        case .overview: pane = makeOverviewPane()
        case .modules: pane = makeModulesPane()
        case .menubar: pane = makeMenuBarPane()
        case .history: pane = makeHistoryPane()
        case .api: pane = makeAPIPane()
        case .fan: pane = makeFanPane()
        case .general: pane = makeGeneralPane()
        }

        pane.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: detailContainer.topAnchor, constant: 44),
            pane.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
            pane.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
        ])
    }

    // MARK: - 1. Overview Pane

    private func makeOverviewPane() -> NSView {
        let dash = DashboardView(actions: actions)
        dashboardView = dash
        actions.onDashboardDemandChanged?(true)

        if snapshotListenerID == nil {
            snapshotListenerID = TelemetrySnapshotStore.shared.addListener { [weak self] snapshot in
                DispatchQueue.main.async {
                    guard let self, let dv = self.dashboardView else { return }
                    dv.update(snapshot: snapshot, store: TelemetrySnapshotStore.shared, config: AppConfigStore.shared.config)
                }
            }
        }
        return dash
    }

    // MARK: - 2. Modules Pane

    private func makeModulesPane() -> NSView {
        let (scroll, stack) = makeScrollablePaneStack(title: L("settings.section.modules"))

        // Live menu bar preview strip so users immediately see how icons look together.
        let previewHeader = HIGTheme.makeLabel(L("settings.modules.livePreview"), font: HIGTheme.captionFont(11, weight: .semibold), color: .secondaryLabelColor)
        stack.addArrangedSubview(previewHeader)
        let previewStrip = LiveMenuBarPreviewStrip(isDark: true)
        self.modulesPreviewStrip = previewStrip
        stack.addArrangedSubview(previewStrip)
        previewStrip.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        for module in ModuleID.allCases {
            let card = HIGTheme.makeCardView(cornerRadius: 10)
            let inner = NSStackView()
            inner.translatesAutoresizingMaskIntoConstraints = false
            inner.orientation = .vertical
            inner.alignment = .leading
            inner.spacing = 8
            card.addSubview(inner)
            NSLayoutConstraint.activate([
                inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
                inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            ])
            rebuildModuleCardBody(module: module, inner: inner, previewStrip: previewStrip)
            stack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let note = HIGTheme.makeLabel(L("settings.modules.shortcutNote"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor)
        note.maximumNumberOfLines = 3
        stack.addArrangedSubview(note)
        return scroll
    }

    private func bindAction(_ control: NSControl, _ handler: @escaping () -> Void) {
        let hook = ControlActionBox(handler)
        objc_setAssociatedObject(control, &controlHookKey, hook, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        control.target = hook
        control.action = #selector(ControlActionBox.invoke)
    }

    private func makeCheckbox(_ title: String, checked: Bool, onChange: @escaping (Bool) -> Void) -> NSButton {
        let btn = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        btn.controlSize = .small
        btn.state = checked ? .on : .off
        bindAction(btn) { [weak btn] in
            onChange(btn?.state == .on)
        }
        return btn
    }

    private func makeSectionToggleCheckbox(_ title: String, module: ModuleID, section: String, config: ModuleConfig) -> NSButton {
        makeCheckbox(title, checked: !config.hiddenSections.contains(section)) { show in
            AppConfigStore.shared.update { c in
                var m = c.module(module)
                var set = Set(m.hiddenSections)
                if show { set.remove(section) } else { set.insert(section) }
                m.hiddenSections = Array(set).sorted()
                c.setModule(module, m)
            }
        }
    }

    private func rebuildModuleCardBody(module: ModuleID, inner: NSStackView, previewStrip: LiveMenuBarPreviewStrip) {
        for v in inner.arrangedSubviews {
            inner.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        let cfg = AppConfigStore.shared.config
        let mc = cfg.module(module)
        let modIdx = ModuleID.allCases.firstIndex(of: module) ?? 0

        // Top row: enable toggle + interval popup + history checkbox
        let enableBtn = NSButton(checkboxWithTitle: moduleDisplayName(module), target: self, action: #selector(moduleEnabledToggled(_:)))
        enableBtn.state = mc.enabled ? .on : .off
        enableBtn.font = HIGTheme.bodyFont(12.5, weight: .semibold)
        enableBtn.tag = modIdx
        enableBtn.setAccessibilityLabel("\(moduleDisplayName(module)) \(L("settings.modules.enabled"))")

        let intervals = [1, 2, 3, 5, 10, 15, 30]
        let intervalPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        intervalPopup.controlSize = .small
        intervalPopup.tag = modIdx
        for sec in intervals {
            intervalPopup.addItem(withTitle: "\(sec)s")
            intervalPopup.lastItem?.tag = sec
        }
        if let closest = intervals.firstIndex(of: mc.intervalSeconds) ?? intervals.firstIndex(where: { $0 >= mc.intervalSeconds }) {
            intervalPopup.selectItem(at: closest)
        }
        intervalPopup.target = self
        intervalPopup.action = #selector(moduleIntervalChanged(_:))
        intervalPopup.setAccessibilityLabel("\(moduleDisplayName(module)) \(L("settings.modules.interval"))")

        let histBtn = NSButton(checkboxWithTitle: L("settings.modules.history"), target: self, action: #selector(moduleHistoryToggled(_:)))
        histBtn.controlSize = .small
        histBtn.state = mc.recordHistory ? .on : .off
        histBtn.tag = modIdx

        let topRow = NSStackView(views: [enableBtn, HIGTheme.makeFlexibleSpacer(), intervalPopup, histBtn])
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.alignment = .centerY
        topRow.spacing = 8
        inner.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        // Visual 2× Retina thumbnail picker row
        let styles = WidgetStyleCatalog.supportedStyles(for: module)
        let tileRow = NSStackView()
        tileRow.translatesAutoresizingMaskIntoConstraints = false
        tileRow.orientation = .horizontal
        tileRow.alignment = .centerY
        tileRow.spacing = 8
        let refreshPreviewsOnly: () -> Void = { [weak tileRow, weak previewStrip] in
            let latestCfg = AppConfigStore.shared.config
            let latestMod = latestCfg.module(module)
            if let tileRow {
                for case let t as StyleThumbnailButton in tileRow.arrangedSubviews {
                    t.isSelected = (t.style == latestMod.widgetStyle)
                    t.refreshPreview(config: latestMod, compact: latestCfg.compactMode)
                }
            }
            previewStrip?.refresh(config: latestCfg, snapshot: TelemetrySnapshotStore.shared.snapshot)
        }
        for st in styles {
            let tile = StyleThumbnailButton(module: module, style: st, config: mc, compact: cfg.compactMode, isDark: true)
            tile.isSelected = (mc.widgetStyle == st)
            tile.onSelect = { [weak self, weak inner, weak previewStrip] in
                AppConfigStore.shared.update { c in
                    var m = c.module(module)
                    m.widgetStyle = st
                    c.setModule(module, m)
                }
                if let self, let inner, let previewStrip {
                    previewStrip.refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
                    self.rebuildModuleCardBody(module: module, inner: inner, previewStrip: previewStrip)
                }
            }
            tileRow.addArrangedSubview(tile)
        }
        tileRow.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
        inner.addArrangedSubview(tileRow)
        tileRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        // Appearance options row
        let optionsRow = NSStackView()
        optionsRow.translatesAutoresizingMaskIntoConstraints = false
        optionsRow.orientation = .horizontal
        optionsRow.alignment = .centerY
        optionsRow.spacing = 8

        let colorModes = WidgetStyleCatalog.supportedColorModes(for: module)
        if colorModes.count > 1 {
            let colorPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            colorPopup.controlSize = .small
            for (i, cm) in colorModes.enumerated() {
                colorPopup.addItem(withTitle: WidgetStyleCatalog.colorModeName(cm))
                colorPopup.item(at: i)?.representedObject = cm.rawValue
                if cm == mc.colorMode { colorPopup.selectItem(at: i) }
            }
            bindAction(colorPopup) { [weak colorPopup] in
                guard let raw = colorPopup?.selectedItem?.representedObject as? String,
                      let mode = WidgetColorMode(rawValue: raw) else { return }
                AppConfigStore.shared.update { c in
                    var m = c.module(module)
                    m.colorMode = mode
                    c.setModule(module, m)
                }
                refreshPreviewsOnly()
            }
            optionsRow.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.colorMode"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            optionsRow.addArrangedSubview(colorPopup)
        }

        if WidgetStyleCatalog.supportsVerticalLabel(module: module, style: mc.widgetStyle) {
            optionsRow.addArrangedSubview(makeCheckbox(L("settings.modules.verticalLabel"), checked: mc.showLabel) { on in
                AppConfigStore.shared.update { c in var m = c.module(module); m.showLabel = on; c.setModule(module, m) }
                refreshPreviewsOnly()
            })
        }

        if mc.widgetStyle == .lineChart {
            optionsRow.addArrangedSubview(makeCheckbox(L("settings.modules.showValue"), checked: mc.showValue) { on in
                AppConfigStore.shared.update { c in var m = c.module(module); m.showValue = on; c.setModule(module, m) }
                refreshPreviewsOnly()
            })
            optionsRow.addArrangedSubview(makeCheckbox(L("settings.modules.colorizeValue"), checked: mc.colorizeValue) { on in
                AppConfigStore.shared.update { c in var m = c.module(module); m.colorizeValue = on; c.setModule(module, m) }
                refreshPreviewsOnly()
            })
        }

        if mc.widgetStyle == .lineChart || mc.widgetStyle == .barChart {
            optionsRow.addArrangedSubview(makeCheckbox(L("settings.modules.filledBox"), checked: mc.boxStyle) { on in
                AppConfigStore.shared.update { c in var m = c.module(module); m.boxStyle = on; c.setModule(module, m) }
                refreshPreviewsOnly()
            })
            optionsRow.addArrangedSubview(makeCheckbox(L("settings.modules.frame"), checked: mc.showFrame) { on in
                AppConfigStore.shared.update { c in var m = c.module(module); m.showFrame = on; c.setModule(module, m) }
                refreshPreviewsOnly()
            })
            if module == .cpu && mc.widgetStyle == .barChart {
                let snapCPU = TelemetrySnapshotStore.shared.snapshot.cpu
                let hasClusters: Bool
                if let snapCPU {
                    hasClusters = snapCPU.clusters.count >= 2 || (snapCPU.eCoreCount > 0 && snapCPU.pCoreCount > 0)
                } else {
                    var levels: Int32 = 0
                    var sz = MemoryLayout<Int32>.size
                    hasClusters = sysctlbyname("hw.nperflevels", &levels, &sz, nil, 0) == 0 && levels >= 2
                }
                if hasClusters {
                    let coreCount = max(1, (snapCPU?.coreCount ?? 0) > 0 ? snapCPU!.coreCount : ProcessInfo.processInfo.activeProcessorCount)
                    let showAllCheck = makeCheckbox(L("settings.modules.showAllCores"), checked: !mc.cpuClusterGrouping) { on in
                        AppConfigStore.shared.update { c in
                            var m = c.module(.cpu)
                            m.cpuClusterGrouping = !on
                            c.setModule(.cpu, m)
                        }
                        refreshPreviewsOnly()
                    }
                    let clusterSummary: String
                    if let clusters = snapCPU?.clusters, clusters.count >= 2 {
                        clusterSummary = clusters.map { "\($0.coreCount)\($0.shortLabel)" }.joined(separator: "+")
                    } else if let e = snapCPU?.eCoreCount, let p = snapCPU?.pCoreCount, e > 0, p > 0 {
                        clusterSummary = "\(e)E+\(p)P"
                    } else {
                        clusterSummary = ""
                    }
                    if !clusterSummary.isEmpty {
                        showAllCheck.toolTip = String(format: L("settings.modules.showAllCores.tooltip"), coreCount, clusterSummary)
                    }
                    optionsRow.addArrangedSubview(showAllCheck)
                }
            }
        }

        optionsRow.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
        if optionsRow.arrangedSubviews.count > 1 {
            inner.addArrangedSubview(optionsRow)
            optionsRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        // Size slider row
        if let dimRange = WidgetStyleCatalog.dimensionRange(for: module, style: mc.widgetStyle) {
            let sizeRow = NSStackView()
            sizeRow.translatesAutoresizingMaskIntoConstraints = false
            sizeRow.orientation = .horizontal
            sizeRow.alignment = .centerY
            sizeRow.spacing = 8

            let autoDim = WidgetStyleCatalog.defaultDimension(for: module, style: mc.widgetStyle, compact: cfg.compactMode)
            let initialDim = mc.customDimension > 0 ? mc.customDimension : autoDim
            let slider = NSSlider(value: Double(initialDim), minValue: Double(dimRange.lowerBound), maxValue: Double(dimRange.upperBound), target: nil, action: nil)
            slider.controlSize = .small
            slider.isContinuous = true
            slider.widthAnchor.constraint(equalToConstant: 120).isActive = true

            let valueLabel = HIGTheme.makeLabel(mc.customDimension > 0 ? "\(mc.customDimension) pt" : "\(L("settings.modules.sizeAuto")) (\(autoDim) pt)", font: HIGTheme.monospacedDigits(11), color: .secondaryLabelColor)
            valueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true

            bindAction(slider) { [weak slider, weak valueLabel] in
                guard let v = slider?.integerValue else { return }
                AppConfigStore.shared.update { c in var m = c.module(module); m.customDimension = v; c.setModule(module, m) }
                valueLabel?.stringValue = "\(v) pt"
                refreshPreviewsOnly()
            }

            let autoBtn = NSButton(title: L("settings.modules.sizeAuto"), target: nil, action: nil)
            autoBtn.bezelStyle = .rounded
            autoBtn.controlSize = .mini
            bindAction(autoBtn) { [weak slider, weak valueLabel] in
                let fallback = WidgetStyleCatalog.defaultDimension(for: module, style: AppConfigStore.shared.config.module(module).widgetStyle, compact: AppConfigStore.shared.config.compactMode)
                AppConfigStore.shared.update { c in var m = c.module(module); m.customDimension = 0; c.setModule(module, m) }
                slider?.integerValue = fallback
                valueLabel?.stringValue = "\(L("settings.modules.sizeAuto")) (\(fallback) pt)"
                refreshPreviewsOnly()
            }

            sizeRow.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.size"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            sizeRow.addArrangedSubview(slider)
            sizeRow.addArrangedSubview(valueLabel)
            sizeRow.addArrangedSubview(autoBtn)
            sizeRow.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(sizeRow)
            sizeRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        // Module-specific rich customization controls
        appendModuleSpecificControls(module: module, mc: mc, cfg: cfg, inner: inner, previewStrip: previewStrip, refreshPreviewsOnly: refreshPreviewsOnly)

        // Optional notification threshold row
        if let thresh = mc.threshold {
            let threshCheck = NSButton(checkboxWithTitle: L("settings.modules.threshold"), target: self, action: #selector(moduleThresholdToggled(_:)))
            threshCheck.controlSize = .small
            threshCheck.state = thresh.enabled ? .on : .off
            threshCheck.tag = modIdx

            let valField = NSTextField(string: String(format: "%.0f", thresh.value))
            valField.controlSize = .small
            valField.font = HIGTheme.monospacedDigits(11.5)
            valField.alignment = .right
            valField.tag = modIdx
            valField.target = self
            valField.action = #selector(moduleThresholdValueChanged(_:))
            valField.widthAnchor.constraint(equalToConstant: 48).isActive = true

            let durField = NSTextField(string: String(format: "%.0f", thresh.durationSeconds))
            durField.controlSize = .small
            durField.font = HIGTheme.monospacedDigits(11.5)
            durField.alignment = .right
            durField.tag = modIdx
            durField.target = self
            durField.action = #selector(moduleThresholdDurationChanged(_:))
            durField.widthAnchor.constraint(equalToConstant: 48).isActive = true

            let threshRow = NSStackView(views: [
                threshCheck,
                valField,
                HIGTheme.makeLabel(module == .sensors ? "°C" : "%", font: HIGTheme.captionFont(11), color: .secondaryLabelColor),
                HIGTheme.makeFlexibleSpacer(),
                HIGTheme.makeLabel(L("settings.modules.duration"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor),
                durField,
                HIGTheme.makeLabel("s", font: HIGTheme.captionFont(11), color: .secondaryLabelColor),
            ])
            threshRow.translatesAutoresizingMaskIntoConstraints = false
            threshRow.alignment = .centerY
            threshRow.spacing = 6
            inner.addArrangedSubview(threshRow)
            threshRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }
    }

    private func makeProcessCountPopup(module: ModuleID, current: Int) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.controlSize = .small
        let options = [0, 5, 8, 10, 15]
        for n in options {
            popup.addItem(withTitle: "\(n)")
            popup.lastItem?.tag = n
        }
        if let idx = options.firstIndex(of: current) ?? options.firstIndex(where: { $0 >= current }) {
            popup.selectItem(at: idx)
        }
        bindAction(popup) { [weak popup] in
            let n = popup?.selectedItem?.tag ?? 5
            AppConfigStore.shared.update { c in
                var m = c.module(module)
                m.topProcessCount = n
                c.setModule(module, m)
            }
        }
        return popup
    }

    private func appendModuleSpecificControls(
        module: ModuleID,
        mc: ModuleConfig,
        cfg: AppConfig,
        inner: NSStackView,
        previewStrip: LiveMenuBarPreviewStrip,
        refreshPreviewsOnly: @escaping () -> Void
    ) {
        switch module {
        case .cpu:
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            if mc.widgetStyle == .lineChart {
                let pts = NSPopUpButton(frame: .zero, pullsDown: false)
                pts.controlSize = .small
                let opts = [15, 30, 60]
                for p in opts { pts.addItem(withTitle: "\(p)"); pts.lastItem?.tag = p }
                if let idx = opts.firstIndex(of: mc.historyPoints) ?? opts.firstIndex(where: { $0 >= mc.historyPoints }) { pts.selectItem(at: idx) }
                bindAction(pts) { [weak pts] in
                    let v = pts?.selectedItem?.tag ?? 30
                    AppConfigStore.shared.update { c in var m = c.module(.cpu); m.historyPoints = v; c.setModule(.cpu, m) }
                    refreshPreviewsOnly()
                }
                row.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.historyPoints"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
                row.addArrangedSubview(pts)
            }
            row.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.topProcesses"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            row.addArrangedSubview(makeProcessCountPopup(module: .cpu, current: mc.topProcessCount))
            row.addArrangedSubview(makeCheckbox(L("settings.modules.combineProcesses"), checked: mc.combineProcesses) { on in
                AppConfigStore.shared.update { c in var m = c.module(.cpu); m.combineProcesses = on; c.setModule(.cpu, m) }
            })
            row.addArrangedSubview(makeSectionToggleCheckbox(L("settings.modules.showCoresSection"), module: .cpu, section: "cores", config: mc))
            row.addArrangedSubview(makeSectionToggleCheckbox(L("settings.modules.showProcessesSection"), module: .cpu, section: "processes", config: mc))
            row.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        case .gpu:
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            if mc.widgetStyle == .lineChart {
                let pts = NSPopUpButton(frame: .zero, pullsDown: false)
                pts.controlSize = .small
                let opts = [15, 30, 60]
                for p in opts { pts.addItem(withTitle: "\(p)"); pts.lastItem?.tag = p }
                if let idx = opts.firstIndex(of: mc.historyPoints) ?? opts.firstIndex(where: { $0 >= mc.historyPoints }) { pts.selectItem(at: idx) }
                bindAction(pts) { [weak pts] in
                    let v = pts?.selectedItem?.tag ?? 30
                    AppConfigStore.shared.update { c in var m = c.module(.gpu); m.historyPoints = v; c.setModule(.gpu, m) }
                    refreshPreviewsOnly()
                }
                row.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.historyPoints"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
                row.addArrangedSubview(pts)
            }
            row.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.topProcesses"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            row.addArrangedSubview(makeProcessCountPopup(module: .gpu, current: mc.topProcessCount))
            row.addArrangedSubview(makeCheckbox(L("settings.modules.combineProcesses"), checked: mc.combineProcesses) { on in
                AppConfigStore.shared.update { c in var m = c.module(.gpu); m.combineProcesses = on; c.setModule(.gpu, m) }
            })
            row.addArrangedSubview(makeSectionToggleCheckbox(L("settings.modules.showProcessesSection"), module: .gpu, section: "processes", config: mc))
            row.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        case .ram:
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.topProcesses"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            row.addArrangedSubview(makeProcessCountPopup(module: .ram, current: mc.topProcessCount))
            row.addArrangedSubview(makeCheckbox(L("settings.modules.combineProcesses"), checked: mc.combineProcesses) { on in
                AppConfigStore.shared.update { c in var m = c.module(.ram); m.combineProcesses = on; c.setModule(.ram, m) }
            })
            row.addArrangedSubview(makeSectionToggleCheckbox(L("settings.modules.showHistorySection"), module: .ram, section: "history", config: mc))
            row.addArrangedSubview(makeSectionToggleCheckbox(L("settings.modules.showProcessesSection"), module: .ram, section: "processes", config: mc))
            row.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        case .disk:
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.topProcesses"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            row.addArrangedSubview(makeProcessCountPopup(module: .disk, current: mc.topProcessCount))
            row.addArrangedSubview(makeCheckbox(L("settings.modules.combineProcesses"), checked: mc.combineProcesses) { on in
                AppConfigStore.shared.update { c in var m = c.module(.disk); m.combineProcesses = on; c.setModule(.disk, m) }
            })
            row.addArrangedSubview(makeSectionToggleCheckbox(L("settings.modules.showProcessesSection"), module: .disk, section: "processes", config: mc))
            row.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        case .net:
            if mc.widgetStyle == .speed {
                let row = NSStackView()
                row.translatesAutoresizingMaskIntoConstraints = false
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = 8
                let iconPopup = NSPopUpButton(frame: .zero, pullsDown: false)
                iconPopup.controlSize = .small
                for (i, ic) in NetSpeedIcon.allCases.enumerated() {
                    iconPopup.addItem(withTitle: L("settings.net.icon.\(ic.rawValue)"))
                    iconPopup.item(at: i)?.representedObject = ic.rawValue
                    if ic == mc.netSpeedIcon { iconPopup.selectItem(at: i) }
                }
                bindAction(iconPopup) { [weak iconPopup] in
                    guard let raw = iconPopup?.selectedItem?.representedObject as? String,
                          let icon = NetSpeedIcon(rawValue: raw) else { return }
                    AppConfigStore.shared.update { c in var m = c.module(.net); m.netSpeedIcon = icon; c.setModule(.net, m) }
                    refreshPreviewsOnly()
                }
                row.addArrangedSubview(HIGTheme.makeLabel(L("settings.net.iconStyle"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
                row.addArrangedSubview(iconPopup)
                row.addArrangedSubview(makeCheckbox(L("settings.net.showUnits"), checked: mc.netShowUnits) { on in
                    AppConfigStore.shared.update { c in var m = c.module(.net); m.netShowUnits = on; c.setModule(.net, m) }
                    refreshPreviewsOnly()
                })
                row.addArrangedSubview(makeCheckbox(L("settings.net.useBits"), checked: mc.netUseBits) { on in
                    AppConfigStore.shared.update { c in var m = c.module(.net); m.netUseBits = on; c.setModule(.net, m) }
                    refreshPreviewsOnly()
                })
                row.addArrangedSubview(makeCheckbox(L("settings.net.reverseOrder"), checked: mc.netReverseOrder) { on in
                    AppConfigStore.shared.update { c in var m = c.module(.net); m.netReverseOrder = on; c.setModule(.net, m) }
                    refreshPreviewsOnly()
                })
                row.addArrangedSubview(makeCheckbox(L("settings.modules.colorizeValue"), checked: mc.colorizeValue) { on in
                    AppConfigStore.shared.update { c in var m = c.module(.net); m.colorizeValue = on; c.setModule(.net, m) }
                    refreshPreviewsOnly()
                })
                row.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
                inner.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            }
            let procRow = NSStackView()
            procRow.translatesAutoresizingMaskIntoConstraints = false
            procRow.orientation = .horizontal
            procRow.alignment = .centerY
            procRow.spacing = 8
            procRow.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.topProcesses"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            procRow.addArrangedSubview(makeProcessCountPopup(module: .net, current: mc.topProcessCount))
            procRow.addArrangedSubview(makeCheckbox(L("settings.modules.combineProcesses"), checked: mc.combineProcesses) { on in
                AppConfigStore.shared.update { c in var m = c.module(.net); m.combineProcesses = on; c.setModule(.net, m) }
            })
            procRow.addArrangedSubview(makeSectionToggleCheckbox(L("settings.modules.showProcessesSection"), module: .net, section: "processes", config: mc))
            procRow.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(procRow)
            procRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        case .battery:
            let row1 = NSStackView()
            row1.translatesAutoresizingMaskIntoConstraints = false
            row1.orientation = .horizontal
            row1.alignment = .centerY
            row1.spacing = 8

            let addPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            addPopup.controlSize = .small
            for (i, opt) in BatteryAdditionalInfo.allCases.enumerated() {
                addPopup.addItem(withTitle: L("settings.battery.add.\(opt.rawValue)"))
                addPopup.item(at: i)?.representedObject = opt.rawValue
                if opt == mc.batteryAdditional { addPopup.selectItem(at: i) }
            }
            bindAction(addPopup) { [weak addPopup] in
                guard let raw = addPopup?.selectedItem?.representedObject as? String,
                      let opt = BatteryAdditionalInfo(rawValue: raw) else { return }
                AppConfigStore.shared.update { c in var m = c.module(.battery); m.batteryAdditional = opt; c.setModule(.battery, m) }
                refreshPreviewsOnly()
            }
            row1.addArrangedSubview(HIGTheme.makeLabel(L("settings.battery.additional"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            row1.addArrangedSubview(addPopup)
            row1.addArrangedSubview(makeCheckbox(L("settings.battery.hideFull"), checked: mc.batteryHideAdditionalWhenFull) { on in
                AppConfigStore.shared.update { c in var m = c.module(.battery); m.batteryHideAdditionalWhenFull = on; c.setModule(.battery, m) }
                refreshPreviewsOnly()
            })
            row1.addArrangedSubview(makeCheckbox(L("settings.battery.chargerInside"), checked: mc.batteryChargerInside) { on in
                AppConfigStore.shared.update { c in var m = c.module(.battery); m.batteryChargerInside = on; c.setModule(.battery, m) }
                refreshPreviewsOnly()
            })
            row1.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(row1)
            row1.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

            let row2 = NSStackView()
            row2.translatesAutoresizingMaskIntoConstraints = false
            row2.orientation = .horizontal
            row2.alignment = .centerY
            row2.spacing = 8
            let tfPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            tfPopup.controlSize = .small
            tfPopup.addItem(withTitle: L("settings.battery.timeShort"))
            tfPopup.lastItem?.representedObject = BatteryTimeFormat.short.rawValue
            tfPopup.addItem(withTitle: L("settings.battery.timeLong"))
            tfPopup.lastItem?.representedObject = BatteryTimeFormat.long.rawValue
            tfPopup.selectItem(at: mc.batteryTimeFormat == .long ? 1 : 0)
            bindAction(tfPopup) { [weak tfPopup] in
                guard let raw = tfPopup?.selectedItem?.representedObject as? String,
                      let tf = BatteryTimeFormat(rawValue: raw) else { return }
                AppConfigStore.shared.update { c in var m = c.module(.battery); m.batteryTimeFormat = tf; c.setModule(.battery, m) }
                refreshPreviewsOnly()
            }
            row2.addArrangedSubview(HIGTheme.makeLabel(L("settings.battery.timeFormat"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            row2.addArrangedSubview(tfPopup)
            row2.addArrangedSubview(HIGTheme.makeLabel(L("settings.modules.topProcesses"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            row2.addArrangedSubview(makeProcessCountPopup(module: .battery, current: mc.topProcessCount))
            row2.addArrangedSubview(makeCheckbox(L("settings.modules.combineProcesses"), checked: mc.combineProcesses) { on in
                AppConfigStore.shared.update { c in var m = c.module(.battery); m.combineProcesses = on; c.setModule(.battery, m) }
            })
            row2.addArrangedSubview(makeSectionToggleCheckbox(L("settings.modules.showHistorySection"), module: .battery, section: "history", config: mc))
            row2.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(row2)
            row2.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        case .sensors:
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            let sensorPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            sensorPopup.controlSize = .small
            var seenKeys = Set<String>()
            func addSensorChoice(title: String, key: String) {
                guard seenKeys.insert(key).inserted else { return }
                sensorPopup.addItem(withTitle: title)
                sensorPopup.lastItem?.representedObject = key
            }
            addSensorChoice(title: L("sensors.hottestCPU"), key: "Hottest CPU")
            if let temps = TelemetrySnapshotStore.shared.snapshot.sensors?.temperatures {
                for r in temps {
                    addSensorChoice(title: r.name, key: r.key)
                }
            }
            if !seenKeys.contains(cfg.selectedSensorKey) && !cfg.selectedSensorKey.isEmpty {
                addSensorChoice(title: cfg.selectedSensorKey, key: cfg.selectedSensorKey)
            }
            if let idx = sensorPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == cfg.selectedSensorKey }) {
                sensorPopup.selectItem(at: idx)
            } else {
                sensorPopup.selectItem(withTitle: cfg.selectedSensorKey)
            }
            bindAction(sensorPopup) { [weak sensorPopup] in
                guard let key = (sensorPopup?.selectedItem?.representedObject as? String) ?? sensorPopup?.selectedItem?.title else { return }
                AppConfigStore.shared.update { $0.selectedSensorKey = key }
                refreshPreviewsOnly()
            }
            row.addArrangedSubview(HIGTheme.makeLabel(L("settings.sensors.selected"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
            row.addArrangedSubview(sensorPopup)
            row.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        case .clock:
            appendClockEditor(cfg: cfg, inner: inner, previewStrip: previewStrip, refreshPreviewsOnly: refreshPreviewsOnly)

        case .bluetooth:
            break
        }

        appendShortcutsEditor(module: module, mc: mc, inner: inner, previewStrip: previewStrip)
    }

    private func appendShortcutsEditor(
        module: ModuleID,
        mc: ModuleConfig,
        inner: NSStackView,
        previewStrip: LiveMenuBarPreviewStrip
    ) {
        let sep = HIGTheme.makeDivider()
        inner.addArrangedSubview(sep)
        sep.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        let hdr = NSStackView()
        hdr.translatesAutoresizingMaskIntoConstraints = false
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        hdr.spacing = 8
        hdr.addArrangedSubview(HIGTheme.makeLabel(L("popover.shortcuts"), font: HIGTheme.captionFont(11, weight: .semibold), color: .secondaryLabelColor))
        hdr.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
        let resetBtn = NSButton(title: L("settings.shortcuts.reset"), target: nil, action: nil)
        resetBtn.bezelStyle = .inline
        resetBtn.controlSize = .small
        bindAction(resetBtn) { [weak self, weak inner] in
            AppConfigStore.shared.update { c in
                var m = c.module(module)
                m.shortcuts = AppShortcutSlot.defaultShortcuts(for: module)
                c.setModule(module, m)
            }
            if let self, let inner {
                self.rebuildModuleCardBody(module: module, inner: inner, previewStrip: previewStrip)
            }
        }
        hdr.addArrangedSubview(resetBtn)
        inner.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        let slotsRow = NSStackView()
        slotsRow.translatesAutoresizingMaskIntoConstraints = false
        slotsRow.orientation = .horizontal
        slotsRow.alignment = .centerY
        slotsRow.distribution = .fillEqually
        slotsRow.spacing = 6

        let catalog = AppShortcutSlot.builtinCatalog
        for slotIdx in 0..<4 {
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.controlSize = .small
            popup.addItem(withTitle: L("settings.shortcuts.none"))
            popup.lastItem?.representedObject = "none"
            for entry in catalog {
                let tid = entry.toolID ?? ""
                popup.addItem(withTitle: tid.isEmpty ? entry.displayName : L("tool.\(tid)"))
                popup.lastItem?.representedObject = tid
            }
            var currentSlot: AppShortcutSlot? = slotIdx < mc.shortcuts.count ? mc.shortcuts[slotIdx] : nil
            if let cur = currentSlot, cur.toolID == "custom" || (cur.toolID == nil && !cur.bundleIdentifier.isEmpty) {
                popup.addItem(withTitle: cur.displayName)
                popup.lastItem?.representedObject = "custom_keep"
                popup.select(popup.lastItem)
            } else if let cur = currentSlot, let tid = cur.toolID,
                      let idx = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == tid }) {
                popup.selectItem(at: idx)
            } else {
                popup.selectItem(at: 0)
                currentSlot = nil
            }
            popup.addItem(withTitle: L("settings.shortcuts.chooseApp"))
            popup.lastItem?.representedObject = "choose"

            let capturedCurrent = currentSlot
            bindAction(popup) { [weak self, weak popup, weak inner] in
                guard let self, let popup, let token = popup.selectedItem?.representedObject as? String else { return }
                var nextSlot: AppShortcutSlot?
                if token == "choose" {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.applicationBundle]
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.directoryURL = URL(fileURLWithPath: "/Applications")
                    if panel.runModal() == .OK, let url = panel.url {
                        let name = url.deletingPathExtension().lastPathComponent
                        let bid = Bundle(url: url)?.bundleIdentifier ?? ""
                        nextSlot = AppShortcutSlot(bundleIdentifier: bid, displayName: name, targetURL: url.path, toolID: "custom")
                    } else {
                        if let inner {
                            self.rebuildModuleCardBody(module: module, inner: inner, previewStrip: previewStrip)
                        }
                        return
                    }
                } else if token == "none" {
                    nextSlot = nil
                } else if token == "custom_keep" {
                    nextSlot = capturedCurrent
                } else {
                    nextSlot = AppShortcutSlot.fromLegacyToolID(token)
                }

                AppConfigStore.shared.update { c in
                    var m = c.module(module)
                    var updated = Array(m.shortcuts.prefix(4))
                    // Pad or update slot cleanly.
                    if let nextSlot {
                        if slotIdx < updated.count {
                            updated[slotIdx] = nextSlot
                        } else {
                            updated.append(nextSlot)
                        }
                    } else if slotIdx < updated.count {
                        updated.remove(at: slotIdx)
                    }
                    m.shortcuts = updated
                    c.setModule(module, m)
                }
                if let inner {
                    self.rebuildModuleCardBody(module: module, inner: inner, previewStrip: previewStrip)
                }
            }
            popup.toolTip = String(format: L("settings.shortcuts.slot"), slotIdx + 1)
            slotsRow.addArrangedSubview(popup)
        }
        inner.addArrangedSubview(slotsRow)
        slotsRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
    }

    private func appendClockEditor(
        cfg: AppConfig,
        inner: NSStackView,
        previewStrip: LiveMenuBarPreviewStrip,
        refreshPreviewsOnly: @escaping () -> Void
    ) {
        let layoutRow = NSStackView()
        layoutRow.translatesAutoresizingMaskIntoConstraints = false
        layoutRow.orientation = .horizontal
        layoutRow.alignment = .centerY
        layoutRow.spacing = 8

        let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        modePopup.controlSize = .small
        for (i, m) in ClockStackMode.allCases.enumerated() {
            modePopup.addItem(withTitle: L("settings.clock.mode.\(m.rawValue)"))
            modePopup.item(at: i)?.representedObject = m.rawValue
            if m == cfg.clockStackMode { modePopup.selectItem(at: i) }
        }
        bindAction(modePopup) { [weak modePopup] in
            guard let raw = modePopup?.selectedItem?.representedObject as? String,
                  let mode = ClockStackMode(rawValue: raw) else { return }
            AppConfigStore.shared.update { $0.clockStackMode = mode }
            refreshPreviewsOnly()
        }

        let alignPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        alignPopup.controlSize = .small
        for (i, a) in ClockAlignment.allCases.enumerated() {
            alignPopup.addItem(withTitle: L("settings.clock.align.\(a.rawValue)"))
            alignPopup.item(at: i)?.representedObject = a.rawValue
            if a == cfg.clockAlignment { alignPopup.selectItem(at: i) }
        }
        bindAction(alignPopup) { [weak alignPopup] in
            guard let raw = alignPopup?.selectedItem?.representedObject as? String,
                  let align = ClockAlignment(rawValue: raw) else { return }
            AppConfigStore.shared.update { $0.clockAlignment = align }
            refreshPreviewsOnly()
        }

        layoutRow.addArrangedSubview(HIGTheme.makeLabel(L("settings.clock.mode"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
        layoutRow.addArrangedSubview(modePopup)
        layoutRow.addArrangedSubview(HIGTheme.makeLabel(L("settings.clock.align"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
        layoutRow.addArrangedSubview(alignPopup)
        layoutRow.addArrangedSubview(makeCheckbox(L("settings.clock.monospaced"), checked: cfg.clockMonospacedFont) { on in
            AppConfigStore.shared.update { $0.clockMonospacedFont = on }
            refreshPreviewsOnly()
        })
        layoutRow.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
        inner.addArrangedSubview(layoutRow)
        layoutRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        // Quick format presets row
        let presetPopup = NSPopUpButton(frame: .zero, pullsDown: true)
        presetPopup.controlSize = .small
        presetPopup.addItem(withTitle: L("settings.clock.presets"))
        let presets: [(String, [WorldClockConfig])] = [
            (L("settings.clock.preset.zhCompact"), [
                WorldClockConfig(id: UUID().uuidString, enabled: true, label: "日期", format: "yy M d", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
                WorldClockConfig(id: UUID().uuidString, enabled: true, label: "时间", format: "HH:mm EEEEE", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
            ]),
            (L("settings.clock.preset.zhSlash"), [
                WorldClockConfig(id: UUID().uuidString, enabled: true, label: "日期", format: "M/d E", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
                WorldClockConfig(id: UUID().uuidString, enabled: true, label: "时间", format: "HH:mm", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
            ]),
            (L("settings.clock.preset.fullSec"), [
                WorldClockConfig(id: UUID().uuidString, enabled: true, label: "日期", format: "yyyy-MM-dd", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
                WorldClockConfig(id: UUID().uuidString, enabled: true, label: "时间", format: "HH:mm:ss", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
            ]),
            (L("settings.clock.preset.lunar"), [
                WorldClockConfig(id: UUID().uuidString, enabled: true, label: "农历", format: "MMMdd", timeZoneIdentifier: "local", calendarIdentifier: "chinese"),
                WorldClockConfig(id: UUID().uuidString, enabled: true, label: "时间", format: "HH:mm EEEEE", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
            ]),
        ]
        for (idx, p) in presets.enumerated() {
            presetPopup.addItem(withTitle: p.0)
            presetPopup.lastItem?.tag = idx
        }
        bindAction(presetPopup) { [weak self, weak presetPopup, weak inner, weak previewStrip] in
            let tag = presetPopup?.selectedItem?.tag ?? -1
            guard presets.indices.contains(tag) else { return }
            let chosen = presets[tag].1
            AppConfigStore.shared.update { c in
                c.clocks = chosen
                c.clockStackMode = .twoRows
            }
            if let self, let inner, let previewStrip {
                previewStrip.refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
                self.rebuildModuleCardBody(module: .clock, inner: inner, previewStrip: previewStrip)
            }
        }

        let presetRow = NSStackView(views: [presetPopup, makeCheckbox(L("settings.menubar.weekNumbers"), checked: cfg.showCalendarWeekNumbers) { on in
            AppConfigStore.shared.update { $0.showCalendarWeekNumbers = on }
        }, HIGTheme.makeFlexibleSpacer()])
        presetRow.translatesAutoresizingMaskIntoConstraints = false
        presetRow.alignment = .centerY
        presetRow.spacing = 8
        inner.addArrangedSubview(presetRow)
        presetRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        // Editable clock rows
        let clocks = cfg.clocks
        let locale = resolvedLocale()
        for (idx, clock) in clocks.enumerated() {
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 5

            let enBtn = NSButton(checkboxWithTitle: "", target: nil, action: nil)
            enBtn.controlSize = .small
            enBtn.state = clock.enabled ? .on : .off
            bindAction(enBtn) { [weak enBtn] in
                AppConfigStore.shared.update { c in
                    guard c.clocks.indices.contains(idx) else { return }
                    c.clocks[idx].enabled = (enBtn?.state == .on)
                }
                refreshPreviewsOnly()
            }

            let nameField = NSTextField(string: clock.label)
            nameField.controlSize = .small
            nameField.placeholderString = L("settings.clock.namePlaceholder")
            nameField.font = HIGTheme.captionFont(11)
            nameField.widthAnchor.constraint(equalToConstant: 66).isActive = true
            let nameDel = LiveTextFieldDelegate { text in
                AppConfigStore.shared.update { c in
                    guard c.clocks.indices.contains(idx) else { return }
                    c.clocks[idx].label = text
                }
            }
            objc_setAssociatedObject(nameField, &controlHookKey, nameDel, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            nameField.delegate = nameDel

            let fmtField = NSTextField(string: clock.format)
            fmtField.controlSize = .small
            fmtField.placeholderString = L("settings.clock.formatPlaceholder")
            fmtField.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            fmtField.widthAnchor.constraint(equalToConstant: 102).isActive = true
            let fmtDel = LiveTextFieldDelegate { text in
                AppConfigStore.shared.update { c in
                    guard c.clocks.indices.contains(idx) else { return }
                    c.clocks[idx].format = text
                }
                refreshPreviewsOnly()
            }
            objc_setAssociatedObject(fmtField, &controlHookKey, fmtDel, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            fmtField.delegate = fmtDel

            let tzPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            tzPopup.controlSize = .small
            tzPopup.widthAnchor.constraint(equalToConstant: 96).isActive = true
            var tzOptions = ClockFormatter.commonTimeZones
            if !tzOptions.contains(where: { $0.id == clock.timeZoneIdentifier }) {
                tzOptions.insert((clock.timeZoneIdentifier, clock.timeZoneIdentifier), at: 1)
            }
            for (i, tz) in tzOptions.enumerated() {
                tzPopup.addItem(withTitle: tz.label)
                tzPopup.item(at: i)?.representedObject = tz.id
                if tz.id == clock.timeZoneIdentifier { tzPopup.selectItem(at: i) }
            }
            bindAction(tzPopup) { [weak tzPopup] in
                guard let id = tzPopup?.selectedItem?.representedObject as? String else { return }
                AppConfigStore.shared.update { c in
                    guard c.clocks.indices.contains(idx) else { return }
                    c.clocks[idx].timeZoneIdentifier = id
                }
                refreshPreviewsOnly()
            }

            let calPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            calPopup.controlSize = .small
            calPopup.widthAnchor.constraint(equalToConstant: 78).isActive = true
            for (i, cal) in ClockFormatter.supportedCalendars.enumerated() {
                calPopup.addItem(withTitle: ClockFormatter.localizedCalendarName(cal.id, locale: locale))
                calPopup.item(at: i)?.representedObject = cal.id
                if cal.id == clock.calendarIdentifier { calPopup.selectItem(at: i) }
            }
            bindAction(calPopup) { [weak calPopup] in
                guard let id = calPopup?.selectedItem?.representedObject as? String else { return }
                AppConfigStore.shared.update { c in
                    guard c.clocks.indices.contains(idx) else { return }
                    c.clocks[idx].calendarIdentifier = id
                }
                refreshPreviewsOnly()
            }

            let upBtn = NSButton(title: "↑", target: nil, action: nil)
            upBtn.bezelStyle = .rounded
            upBtn.controlSize = .mini
            upBtn.isEnabled = idx > 0
            upBtn.toolTip = L("settings.clock.moveUp")
            bindAction(upBtn) { [weak self, weak inner, weak previewStrip] in
                AppConfigStore.shared.update { c in
                    guard idx > 0, c.clocks.indices.contains(idx) else { return }
                    c.clocks.swapAt(idx, idx - 1)
                }
                if let self, let inner, let previewStrip {
                    previewStrip.refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
                    self.rebuildModuleCardBody(module: .clock, inner: inner, previewStrip: previewStrip)
                }
            }

            let dnBtn = NSButton(title: "↓", target: nil, action: nil)
            dnBtn.bezelStyle = .rounded
            dnBtn.controlSize = .mini
            dnBtn.isEnabled = idx < clocks.count - 1
            dnBtn.toolTip = L("settings.clock.moveDown")
            bindAction(dnBtn) { [weak self, weak inner, weak previewStrip] in
                AppConfigStore.shared.update { c in
                    guard idx < c.clocks.count - 1 else { return }
                    c.clocks.swapAt(idx, idx + 1)
                }
                if let self, let inner, let previewStrip {
                    previewStrip.refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
                    self.rebuildModuleCardBody(module: .clock, inner: inner, previewStrip: previewStrip)
                }
            }

            let delBtn = NSButton(title: "−", target: nil, action: nil)
            delBtn.bezelStyle = .rounded
            delBtn.controlSize = .mini
            delBtn.isEnabled = clocks.count > 1
            delBtn.toolTip = L("settings.clock.delete")
            bindAction(delBtn) { [weak self, weak inner, weak previewStrip] in
                AppConfigStore.shared.update { c in
                    guard c.clocks.count > 1, c.clocks.indices.contains(idx) else { return }
                    c.clocks.remove(at: idx)
                }
                if let self, let inner, let previewStrip {
                    previewStrip.refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
                    self.rebuildModuleCardBody(module: .clock, inner: inner, previewStrip: previewStrip)
                }
            }

            row.addArrangedSubview(enBtn)
            row.addArrangedSubview(nameField)
            row.addArrangedSubview(fmtField)
            row.addArrangedSubview(tzPopup)
            row.addArrangedSubview(calPopup)
            row.addArrangedSubview(upBtn)
            row.addArrangedSubview(dnBtn)
            row.addArrangedSubview(delBtn)
            row.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        // Footer: Add Clock + Format Help
        let addBtn = NSButton(title: "+ \(L("settings.clock.add"))", target: nil, action: nil)
        addBtn.bezelStyle = .rounded
        addBtn.controlSize = .small
        bindAction(addBtn) { [weak self, weak inner, weak previewStrip] in
            AppConfigStore.shared.update { c in
                c.clocks.append(WorldClockConfig(
                    id: UUID().uuidString,
                    enabled: true,
                    label: "Clock \(c.clocks.count + 1)",
                    format: "HH:mm",
                    timeZoneIdentifier: "local",
                    calendarIdentifier: "gregorian"
                ))
            }
            if let self, let inner, let previewStrip {
                previewStrip.refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
                self.rebuildModuleCardBody(module: .clock, inner: inner, previewStrip: previewStrip)
            }
        }

        let helpBtn = NSButton(title: L("settings.clock.help"), target: self, action: #selector(showClockFormatHelp))
        helpBtn.bezelStyle = .rounded
        helpBtn.controlSize = .small

        let footerRow = NSStackView(views: [addBtn, helpBtn, HIGTheme.makeFlexibleSpacer()])
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        footerRow.alignment = .centerY
        footerRow.spacing = 8
        inner.addArrangedSubview(footerRow)
        footerRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
    }

    @objc private func showClockFormatHelp() {
        let now = Date()
        let loc = resolvedLocale()
        let tokens = ["yy M d", "yyyy-MM-dd", "M/d E", "HH:mm EEEEE", "HH:mm:ss", "hh:mm a", "MMMdd"]
        let lines = tokens.map { tok -> String in
            let cal = tok == "MMMdd" ? "chinese" : "gregorian"
            let sample = ClockFormatter.format(clock: WorldClockConfig(label: "", format: tok, timeZoneIdentifier: "local", calendarIdentifier: cal), at: now, locale: loc)
            let suffix = cal == "chinese" ? " (Chinese)" : ""
            return "\(tok)  →  \(sample)\(suffix)"
        }
        showSheetAlert(title: L("settings.clock.helpTitle"), message: lines.joined(separator: "\n"))
    }

    @objc private func moduleEnabledToggled(_ sender: NSButton) {
        let mod = ModuleID.allCases[sender.tag]
        AppConfigStore.shared.update { cfg in
            var mc = cfg.module(mod)
            mc.enabled = (sender.state == .on)
            cfg.setModule(mod, mc)
        }
        modulesPreviewStrip?.refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
    }

    @objc private func moduleStyleChanged(_ sender: NSPopUpButton) {
        let mod = ModuleID.allCases[sender.tag]
        let idx = sender.indexOfSelectedItem
        guard WidgetStyle.allCases.indices.contains(idx) else { return }
        AppConfigStore.shared.update { cfg in
            var mc = cfg.module(mod)
            mc.widgetStyle = WidgetStyle.allCases[idx]
            cfg.setModule(mod, mc)
        }
    }

    @objc private func moduleIntervalChanged(_ sender: NSPopUpButton) {
        let mod = ModuleID.allCases[sender.tag]
        let sec = max(1, sender.selectedItem?.tag ?? 2)
        AppConfigStore.shared.update { cfg in
            var mc = cfg.module(mod)
            mc.intervalSeconds = sec
            cfg.setModule(mod, mc)
        }
    }

    @objc private func moduleHistoryToggled(_ sender: NSButton) {
        let mod = ModuleID.allCases[sender.tag]
        AppConfigStore.shared.update { cfg in
            var mc = cfg.module(mod)
            mc.recordHistory = (sender.state == .on)
            cfg.setModule(mod, mc)
        }
    }

    @objc private func moduleThresholdToggled(_ sender: NSButton) {
        let mod = ModuleID.allCases[sender.tag]
        AppConfigStore.shared.update { cfg in
            var mc = cfg.module(mod)
            var t = mc.threshold ?? NotificationThreshold()
            t.enabled = (sender.state == .on)
            mc.threshold = t
            cfg.setModule(mod, mc)
        }
    }

    @objc private func moduleThresholdValueChanged(_ sender: NSTextField) {
        let mod = ModuleID.allCases[sender.tag]
        guard let v = Double(sender.stringValue), v.isFinite else { return }
        AppConfigStore.shared.update { cfg in
            var mc = cfg.module(mod)
            var t = mc.threshold ?? NotificationThreshold()
            t.value = v
            mc.threshold = t
            cfg.setModule(mod, mc)
        }
    }

    @objc private func moduleThresholdDurationChanged(_ sender: NSTextField) {
        let mod = ModuleID.allCases[sender.tag]
        guard let d = Double(sender.stringValue), d >= 0, d.isFinite else { return }
        AppConfigStore.shared.update { cfg in
            var mc = cfg.module(mod)
            var t = mc.threshold ?? NotificationThreshold()
            t.durationSeconds = d
            mc.threshold = t
            cfg.setModule(mod, mc)
        }
    }

    // MARK: - 3. Menu Bar Pane

    private func makeMenuBarPane() -> NSView {
        let (scroll, stack) = makeScrollablePaneStack(title: L("settings.section.menubar"))
        let cfg = AppConfigStore.shared.config

        let card = makeFormCard(stack: stack)
        let compactBtn = NSButton(checkboxWithTitle: L("settings.menubar.compact"), target: self, action: #selector(compactModeToggled(_:)))
        compactBtn.state = cfg.compactMode ? .on : .off
        card.addArrangedSubview(compactBtn)
        let compactHint = HIGTheme.makeLabel(L("settings.menubar.compactHint"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor)
        compactHint.maximumNumberOfLines = 2
        card.addArrangedSubview(compactHint)

        card.addArrangedSubview(HIGTheme.makeDivider())

        let weekBtn = NSButton(checkboxWithTitle: L("settings.menubar.weekNumbers"), target: self, action: #selector(weekNumbersToggled(_:)))
        weekBtn.state = cfg.showCalendarWeekNumbers ? .on : .off
        card.addArrangedSubview(weekBtn)

        let sysCard = makeFormCard(stack: stack)
        let sysHint = HIGTheme.makeLabel(L("settings.menubar.systemHint"), font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor)
        sysHint.maximumNumberOfLines = 3
        sysCard.addArrangedSubview(sysHint)
        let openSysBtn = NSButton(title: L("settings.menubar.openSystemSettings"), target: self, action: #selector(openSystemMenuBarSettings))
        openSysBtn.bezelStyle = .rounded
        openSysBtn.setAccessibilityLabel(L("settings.menubar.openSystemSettings"))
        sysCard.addArrangedSubview(openSysBtn)

        return scroll
    }

    @objc private func compactModeToggled(_ sender: NSButton) {
        AppConfigStore.shared.update { $0.compactMode = (sender.state == .on) }
    }

    @objc private func weekNumbersToggled(_ sender: NSButton) {
        AppConfigStore.shared.update { $0.showCalendarWeekNumbers = (sender.state == .on) }
    }

    @objc private func openSystemMenuBarSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension",
            "x-apple.systempreferences:com.apple.MenuBar-Settings.extension",
            "x-apple.systempreferences:",
        ]
        for str in candidates {
            if let url = URL(string: str), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    // MARK: - 4. History Pane

    private func makeHistoryPane() -> NSView {
        let (scroll, stack) = makeScrollablePaneStack(title: L("settings.section.history"))
        let cfg = AppConfigStore.shared.config

        let card = makeFormCard(stack: stack)
        let enableBtn = NSButton(checkboxWithTitle: L("settings.history.enable"), target: self, action: #selector(historyEnabledToggled(_:)))
        enableBtn.state = cfg.history.enabled ? .on : .off
        card.addArrangedSubview(enableBtn)

        let retentionPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        let daysOptions = [1, 3, 7, 14, 30, 90]
        for d in daysOptions {
            retentionPopup.addItem(withTitle: String(format: L("settings.history.daysFormat"), d))
            retentionPopup.lastItem?.tag = d
        }
        if let idx = daysOptions.firstIndex(of: cfg.history.retentionDays) ?? daysOptions.firstIndex(where: { $0 >= cfg.history.retentionDays }) {
            retentionPopup.selectItem(at: idx)
        }
        retentionPopup.target = self
        retentionPopup.action = #selector(historyRetentionChanged(_:))
        card.addArrangedSubview(makeLabeledRow(L("settings.history.retention"), control: retentionPopup))

        let sizePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        let mbOptions = [5, 10, 25, 50, 100]
        let curMB = Int(cfg.history.maxDatabaseBytes / (1024 * 1024))
        for mb in mbOptions {
            sizePopup.addItem(withTitle: "\(mb) MB")
            sizePopup.lastItem?.tag = mb
        }
        if let idx = mbOptions.firstIndex(of: curMB) ?? mbOptions.firstIndex(where: { $0 >= curMB }) {
            sizePopup.selectItem(at: idx)
        }
        sizePopup.target = self
        sizePopup.action = #selector(historyMaxSizeChanged(_:))
        card.addArrangedSubview(makeLabeledRow(L("settings.history.maxSize"), control: sizePopup))

        let sizeLbl = HIGTheme.makeLabel(HIGTheme.formatBytes(UInt64(max(0, HistoryStore.shared.databaseFileSizeBytes()))), font: HIGTheme.monospacedDigits(12, weight: .medium))
        historyDBSizeLabel = sizeLbl
        card.addArrangedSubview(makeLabeledRow(L("settings.history.currentSize"), control: sizeLbl))

        let openBtn = NSButton(title: L("settings.history.openViewer"), target: self, action: #selector(openHistoryWindow))
        openBtn.bezelStyle = .rounded
        card.addArrangedSubview(openBtn)

        return scroll
    }

    @objc private func historyEnabledToggled(_ sender: NSButton) {
        AppConfigStore.shared.update { $0.history.enabled = (sender.state == .on) }
    }

    @objc private func historyRetentionChanged(_ sender: NSPopUpButton) {
        let days = max(1, sender.selectedItem?.tag ?? 7)
        AppConfigStore.shared.update { $0.history.retentionDays = days }
        let hc = AppConfigStore.shared.config.history
        HistoryStore.shared.configure(retentionDays: hc.retentionDays, maxDatabaseBytes: hc.maxDatabaseBytes)
    }

    @objc private func historyMaxSizeChanged(_ sender: NSPopUpButton) {
        let mb = Int64(max(1, sender.selectedItem?.tag ?? 10))
        AppConfigStore.shared.update { $0.history.maxDatabaseBytes = mb * 1024 * 1024 }
        let hc = AppConfigStore.shared.config.history
        HistoryStore.shared.configure(retentionDays: hc.retentionDays, maxDatabaseBytes: hc.maxDatabaseBytes)
    }

    @objc private func openHistoryWindow() {
        actions.onOpenHistory?(nil)
    }

    // MARK: - 5. API Pane

    private func makeAPIPane() -> NSView {
        let (scroll, stack) = makeScrollablePaneStack(title: L("settings.section.api"))
        let cfg = AppConfigStore.shared.config.api

        let statusCard = makeFormCard(stack: stack)
        let statusLbl = HIGTheme.makeLabel(actions.onAPIStatusSummary?() ?? L("settings.api.statusUnknown"), font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor)
        apiStatusLabel = statusLbl
        statusCard.addArrangedSubview(makeLabeledRow(L("settings.api.status"), control: statusLbl))

        let unixCheck = NSButton(checkboxWithTitle: L("settings.api.unixSocket"), target: self, action: #selector(apiUnixToggled(_:)))
        unixCheck.state = cfg.unixSocketEnabled ? .on : .off
        statusCard.addArrangedSubview(unixCheck)

        let sockPath = actions.onAPISocketPath?() ?? AppConfigStore.defaultSocketPath()
        let sockField = HIGTheme.makeLabel(sockPath, font: .monospacedSystemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor)
        sockField.isSelectable = true
        let copySockBtn = NSButton(title: L("settings.api.copy"), target: self, action: #selector(copyTextSender(_:)))
        copySockBtn.bezelStyle = .rounded
        copySockBtn.controlSize = .small
        copySockBtn.identifier = NSUserInterfaceItemIdentifier(sockPath)
        let sockRow = NSStackView(views: [sockField, NSView(), copySockBtn])
        sockRow.translatesAutoresizingMaskIntoConstraints = false
        sockRow.alignment = .centerY
        statusCard.addArrangedSubview(sockRow)
        sockRow.widthAnchor.constraint(equalTo: statusCard.widthAnchor).isActive = true

        statusCard.addArrangedSubview(HIGTheme.makeDivider())

        let httpCheck = NSButton(checkboxWithTitle: L("settings.api.http"), target: self, action: #selector(apiHTTPToggled(_:)))
        httpCheck.state = cfg.httpEnabled ? .on : .off
        statusCard.addArrangedSubview(httpCheck)

        let portField = NSTextField(string: "\(cfg.httpPort)")
        portField.font = HIGTheme.monospacedDigits(12)
        portField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        portField.target = self
        portField.action = #selector(apiPortChanged(_:))
        statusCard.addArrangedSubview(makeLabeledRow(L("settings.api.port"), control: portField))

        let tokenField = NSTextField(string: maskedToken(cfg.bearerToken))
        tokenField.isEditable = false
        tokenField.isSelectable = true
        tokenField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tokenField.lineBreakMode = .byTruncatingMiddle
        tokenField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tokenField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        apiTokenField = tokenField

        let revealBtn = NSButton(title: apiTokenRevealed ? L("settings.api.hide") : L("settings.api.show"), target: self, action: #selector(toggleTokenReveal))
        revealBtn.bezelStyle = .rounded
        revealBtn.controlSize = .small
        apiRevealButton = revealBtn

        let genBtn = NSButton(title: L("settings.api.generate"), target: self, action: #selector(generateToken))
        genBtn.bezelStyle = .rounded
        genBtn.controlSize = .small

        let copyBtn = NSButton(title: L("settings.api.copy"), target: self, action: #selector(copyToken))
        copyBtn.bezelStyle = .rounded
        copyBtn.controlSize = .small

        let tokenRow = NSStackView(views: [tokenField, revealBtn, genBtn, copyBtn])
        tokenRow.translatesAutoresizingMaskIntoConstraints = false
        tokenRow.alignment = .centerY
        tokenRow.spacing = 6
        statusCard.addArrangedSubview(HIGTheme.makeLabel(L("settings.api.token"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor))
        statusCard.addArrangedSubview(tokenRow)
        tokenRow.widthAnchor.constraint(equalTo: statusCard.widthAnchor).isActive = true

        // Endpoints card
        apiEndpointRows.removeAll()
        let epCard = makeFormCard(stack: stack)
        epCard.addArrangedSubview(HIGTheme.makeLabel(L("settings.api.endpoints").uppercased(), font: HIGTheme.captionFont(10, weight: .semibold), color: .tertiaryLabelColor))
        let baseURL = "http://127.0.0.1:\(cfg.httpPort)"
        for path in ["/metrics", "/v1/otlp/metrics", "/openapi.json", "/v1/snapshot", "/v1/stream"] {
            let full = baseURL + path
            let lbl = HIGTheme.makeLabel(full, font: .monospacedSystemFont(ofSize: 11.5, weight: .regular))
            lbl.isSelectable = true
            let btn = NSButton(title: L("settings.api.copy"), target: self, action: #selector(copyTextSender(_:)))
            btn.bezelStyle = .inline
            btn.controlSize = .small
            btn.identifier = NSUserInterfaceItemIdentifier("api_endpoint:\(path)")
            btn.setAccessibilityLabel("\(L("settings.api.copy")) \(full)")
            apiEndpointRows.append((path: path, label: lbl, button: btn))
            let row = NSStackView(views: [lbl, NSView(), btn])
            row.translatesAutoresizingMaskIntoConstraints = false
            row.alignment = .centerY
            epCard.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: epCard.widthAnchor).isActive = true
        }

        return scroll
    }

    private func maskedToken(_ token: String) -> String {
        if token.isEmpty { return "—" }
        if apiTokenRevealed { return token }
        return String(repeating: "•", count: min(24, max(8, token.count)))
    }

    @objc private func apiUnixToggled(_ sender: NSButton) {
        AppConfigStore.shared.update { $0.api.unixSocketEnabled = (sender.state == .on) }
    }

    @objc private func apiHTTPToggled(_ sender: NSButton) {
        AppConfigStore.shared.update { $0.api.httpEnabled = (sender.state == .on) }
    }

    @objc private func apiPortChanged(_ sender: NSTextField) {
        if let port = UInt16(sender.stringValue), port >= 1024 {
            AppConfigStore.shared.update { $0.api.httpPort = port }
            let baseURL = "http://127.0.0.1:\(port)"
            for row in apiEndpointRows {
                let full = baseURL + row.path
                row.label.stringValue = full
                row.button.setAccessibilityLabel("\(L("settings.api.copy")) \(full)")
            }
        } else {
            let alert = NSAlert()
            alert.messageText = L("settings.api.invalidPort")
            alert.addButton(withTitle: L("settings.ok"))
            if let window { alert.beginSheetModal(for: window, completionHandler: nil) }
            sender.stringValue = "\(AppConfigStore.shared.config.api.httpPort)"
        }
    }

    @objc private func toggleTokenReveal() {
        apiTokenRevealed.toggle()
        apiTokenField?.stringValue = maskedToken(AppConfigStore.shared.config.api.bearerToken)
        apiRevealButton?.title = apiTokenRevealed ? L("settings.api.hide") : L("settings.api.show")
    }

    @objc private func generateToken() {
        let token = APIConfig.generateToken()
        AppConfigStore.shared.update { $0.api.bearerToken = token }
        apiTokenField?.stringValue = maskedToken(token)
    }

    @objc private func copyToken() {
        let token = AppConfigStore.shared.config.api.bearerToken
        guard !token.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(token, forType: .string)
    }

    @objc private func copyTextSender(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        let str: String
        if raw.hasPrefix("api_endpoint:") {
            let path = String(raw.dropFirst("api_endpoint:".count))
            str = "http://127.0.0.1:\(AppConfigStore.shared.config.api.httpPort)\(path)"
        } else {
            str = raw
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(str, forType: .string)
    }

    // MARK: - 6. Fan Control Pane (Injected Hook)

    private func makeFanPane() -> NSView {
        let (scroll, stack) = makeScrollablePaneStack(title: L("settings.section.fan"))
        if let provider = actions.fanControlViewProvider {
            let customView = provider()
            customView.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(customView)
            customView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else {
            let card = makeFormCard(stack: stack)
            let msg = HIGTheme.makeLabel(L("settings.fan.unavailable"), font: HIGTheme.bodyFont(12.5), color: .secondaryLabelColor)
            msg.maximumNumberOfLines = 3
            card.addArrangedSubview(msg)
        }
        return scroll
    }

    // MARK: - 7. General Pane

    private func makeGeneralPane() -> NSView {
        let (scroll, stack) = makeScrollablePaneStack(title: L("settings.section.general"))
        let cfg = AppConfigStore.shared.config

        let card = makeFormCard(stack: stack)

        let launchCheck = NSButton(checkboxWithTitle: L("settings.general.launchAtLogin"), target: self, action: #selector(launchAtLoginToggled(_:)))
        let isAppBundle = Bundle.main.bundleURL.pathExtension == "app"
        launchCheck.isEnabled = isAppBundle
        if isAppBundle {
            launchCheck.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        } else {
            launchCheck.state = .off
        }
        card.addArrangedSubview(launchCheck)
        if !isAppBundle {
            let hint = HIGTheme.makeLabel(L("settings.general.launchAtLoginUnavailable"), font: HIGTheme.captionFont(11), color: .tertiaryLabelColor)
            card.addArrangedSubview(hint)
        }

        card.addArrangedSubview(HIGTheme.makeDivider())

        let langPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        let langItems: [(AppLanguage, String)] = [
            (.system, L("settings.general.langSystem")),
            (.en, "English"),
            (.zhHans, "简体中文"),
            (.zhHant, "繁體中文"),
        ]
        for (idx, item) in langItems.enumerated() {
            langPopup.addItem(withTitle: item.1)
            langPopup.item(at: idx)?.representedObject = item.0.rawValue
            if item.0 == cfg.language { langPopup.selectItem(at: idx) }
        }
        langPopup.target = self
        langPopup.action = #selector(languageChanged(_:))
        card.addArrangedSubview(makeLabeledRow(L("settings.general.language"), control: langPopup))

        let lpCheck = NSButton(checkboxWithTitle: L("settings.general.lowPower"), target: self, action: #selector(lowPowerToggled(_:)))
        lpCheck.state = cfg.lowPowerThrottling ? .on : .off
        card.addArrangedSubview(lpCheck)
        let lpHint = HIGTheme.makeLabel(L("settings.general.lowPowerHint"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor)
        card.addArrangedSubview(lpHint)

        // Permissionless Global Shortcut card (Carbon RegisterEventHotKey)
        let hkCard = makeFormCard(stack: stack)
        let hkCfg = cfg.globalHotKey
        let hkHeader = HIGTheme.makeLabel(L("settings.hotkey.section"), font: HIGTheme.bodyFont(12.5, weight: .semibold))
        hkCard.addArrangedSubview(hkHeader)

        let hkEnableCheck = NSButton(checkboxWithTitle: L("settings.hotkey.enable"), target: self, action: #selector(hotKeyEnabledToggled(_:)))
        hkEnableCheck.state = hkCfg.enabled ? .on : .off
        hkCard.addArrangedSubview(hkEnableCheck)

        let targetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        targetPopup.addItem(withTitle: L("settings.hotkey.targetOverview"))
        targetPopup.lastItem?.representedObject = "overview"
        if hkCfg.target == "overview" { targetPopup.selectItem(at: 0) }
        for (offset, mod) in ModuleID.allCases.enumerated() {
            targetPopup.addItem(withTitle: L("module.\(mod.rawValue)"))
            targetPopup.item(at: offset + 1)?.representedObject = mod.rawValue
            if hkCfg.target == mod.rawValue { targetPopup.selectItem(at: offset + 1) }
        }
        targetPopup.target = self
        targetPopup.action = #selector(hotKeyTargetChanged(_:))
        hkCard.addArrangedSubview(makeLabeledRow(L("settings.hotkey.target"), control: targetPopup))

        let valueLabel = HIGTheme.makeLabel(
            GlobalHotKeyManager.formatShortcut(keyCode: hkCfg.keyCode, carbonModifiers: hkCfg.carbonModifiers),
            font: HIGTheme.monospacedDigits(12, weight: .semibold),
            color: .labelColor
        )
        self.hotKeyValueLabel = valueLabel
        let recordBtn = NSButton(title: L("settings.hotkey.record"), target: self, action: #selector(hotKeyRecordClicked(_:)))
        recordBtn.bezelStyle = .rounded
        recordBtn.controlSize = .small
        self.hotKeyRecordButton = recordBtn
        let resetBtn = NSButton(title: L("settings.hotkey.reset"), target: self, action: #selector(hotKeyResetClicked))
        resetBtn.bezelStyle = .rounded
        resetBtn.controlSize = .small
        let hkControlRow = NSStackView(views: [valueLabel, recordBtn, resetBtn])
        hkControlRow.translatesAutoresizingMaskIntoConstraints = false
        hkControlRow.orientation = .horizontal
        hkControlRow.alignment = .centerY
        hkControlRow.spacing = 8
        hkCard.addArrangedSubview(makeLabeledRow(L("settings.hotkey.shortcut"), control: hkControlRow))

        let hkHint = HIGTheme.makeLabel(L("settings.hotkey.hint"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor)
        self.hotKeyHintLabel = hkHint
        hkCard.addArrangedSubview(hkHint)

        // Import / Export card
        let ioCard = makeFormCard(stack: stack)
        let legacyBtn = NSButton(title: L("settings.general.importLegacy"), target: self, action: #selector(importLegacyClicked))
        legacyBtn.bezelStyle = .rounded
        let exportBtn = NSButton(title: L("settings.general.exportConfig"), target: self, action: #selector(exportConfigClicked))
        exportBtn.bezelStyle = .rounded
        let importBtn = NSButton(title: L("settings.general.importConfig"), target: self, action: #selector(importConfigClicked))
        importBtn.bezelStyle = .rounded

        let guideBtn = NSButton(title: L("settings.general.openGuide"), target: self, action: #selector(openGuideClicked))
        guideBtn.bezelStyle = .rounded

        let btnRow = NSStackView(views: [guideBtn, legacyBtn, exportBtn, importBtn])
        btnRow.translatesAutoresizingMaskIntoConstraints = false
        btnRow.orientation = .horizontal
        btnRow.spacing = 8
        ioCard.addArrangedSubview(btnRow)

        let footer = HIGTheme.makeLabel(L("settings.general.version"), font: HIGTheme.captionFont(11), color: .tertiaryLabelColor)
        stack.addArrangedSubview(footer)

        return scroll
    }

    @objc private func openGuideClicked() {
        actions.onOpenOnboarding?()
    }

    @objc private func launchAtLoginToggled(_ sender: NSButton) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        do {
            if sender.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            sender.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
            showSheetAlert(title: L("settings.general.launchAtLogin"), message: error.localizedDescription)
        }
    }

    @objc private func languageChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let lang = AppLanguage(rawValue: raw) else { return }
        AppConfigStore.shared.update { $0.language = lang }
        window?.title = L("settings.title")
        sidebarTable.reloadData()
        selectSection(activeSection)
    }

    @objc private func lowPowerToggled(_ sender: NSButton) {
        AppConfigStore.shared.update { $0.lowPowerThrottling = (sender.state == .on) }
    }

    @objc private func hotKeyEnabledToggled(_ sender: NSButton) {
        AppConfigStore.shared.update { $0.globalHotKey.enabled = (sender.state == .on) }
    }

    @objc private func hotKeyTargetChanged(_ sender: NSPopUpButton) {
        guard let target = sender.selectedItem?.representedObject as? String else { return }
        AppConfigStore.shared.update { $0.globalHotKey.target = target }
    }

    @objc private func hotKeyResetClicked() {
        stopHotKeyRecording()
        let defaults = GlobalHotKeyConfig()
        AppConfigStore.shared.update {
            $0.globalHotKey.keyCode = defaults.keyCode
            $0.globalHotKey.carbonModifiers = defaults.carbonModifiers
        }
        hotKeyValueLabel?.stringValue = GlobalHotKeyManager.formatShortcut(keyCode: defaults.keyCode, carbonModifiers: defaults.carbonModifiers)
        hotKeyHintLabel?.stringValue = L("settings.hotkey.hint")
    }

    @objc private func hotKeyRecordClicked(_ sender: NSButton) {
        if hotKeyMonitor != nil {
            stopHotKeyRecording()
            return
        }
        guard let win = window else { return }
        sender.title = L("settings.hotkey.recording")
        NotificationCenter.default.post(name: GlobalHotKeyManager.recordingStateChangedNotification, object: true)
        hotKeyResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            self?.stopHotKeyRecording()
        }
        hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.keyCode == 53 { // Escape cancels recording
                self.stopHotKeyRecording()
                return nil
            }
            let carbonMods = GlobalHotKeyManager.carbonModifiers(from: event.modifierFlags)
            guard GlobalHotKeyManager.hasPrimaryModifier(carbonMods) else {
                self.hotKeyHintLabel?.stringValue = L("settings.hotkey.modifierRequired")
                return nil
            }
            let kc = UInt32(event.keyCode)
            AppConfigStore.shared.update {
                $0.globalHotKey.keyCode = kc
                $0.globalHotKey.carbonModifiers = carbonMods
            }
            self.hotKeyValueLabel?.stringValue = GlobalHotKeyManager.formatShortcut(keyCode: kc, carbonModifiers: carbonMods)
            self.hotKeyHintLabel?.stringValue = L("settings.hotkey.hint")
            self.stopHotKeyRecording()
            return nil
        }
    }

    private func stopHotKeyRecording() {
        let wasRecording = (hotKeyMonitor != nil)
        if let mon = hotKeyMonitor {
            NSEvent.removeMonitor(mon)
            hotKeyMonitor = nil
        }
        if let obs = hotKeyResignObserver {
            NotificationCenter.default.removeObserver(obs)
            hotKeyResignObserver = nil
        }
        hotKeyRecordButton?.title = L("settings.hotkey.record")
        if wasRecording {
            NotificationCenter.default.post(name: GlobalHotKeyManager.recordingStateChangedNotification, object: false)
        }
    }

    @objc private func importLegacyClicked() {
        let imported = AppConfigStore.shared.importFromStatsCompact(force: true)
        showSheetAlert(
            title: L("settings.general.importLegacy"),
            message: imported ? L("settings.general.importLegacySuccess") : L("settings.general.importLegacyMissing")
        )
    }

    @objc private func exportConfigClicked() {
        guard let window, let data = AppConfigStore.shared.exportJSON() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "StatNext-config.json"
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                self?.showSheetAlert(title: L("settings.general.configError"), message: error.localizedDescription)
            }
        }
    }

    @objc private func importConfigClicked() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                try AppConfigStore.shared.importJSON(data)
                self?.selectSection(self?.activeSection ?? .general)
                self?.showSheetAlert(title: L("settings.section.general"), message: L("settings.general.configImported"))
            } catch {
                self?.showSheetAlert(title: L("settings.general.configError"), message: error.localizedDescription)
            }
        }
    }

    // MARK: - Helpers

    private func makeScrollablePaneStack(title: String) -> (scroll: NSScrollView, stack: NSStackView) {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let doc = FlippedSettingsDocument()
        doc.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.addArrangedSubview(HIGTheme.makeLabel(title, font: HIGTheme.titleFont(18, weight: .semibold)))

        doc.addSubview(stack)
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        return (scroll, stack)
    }

    private func makeFormCard(stack: NSStackView) -> NSStackView {
        let card = HIGTheme.makeCardView(cornerRadius: 11)
        let inner = NSStackView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 8
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
        ])
        stack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return inner
    }

    private func makeLabeledRow(_ label: String, control: NSView) -> NSStackView {
        let lbl = HIGTheme.makeLabel(label, font: HIGTheme.bodyFont(12), color: .secondaryLabelColor)
        let row = NSStackView(views: [lbl, NSView(), control])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func showSheetAlert(title: String, message: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L("settings.ok"))
        alert.beginSheetModal(for: window, completionHandler: nil)
    }
}

private final class FlippedSettingsDocument: NSView {
    override var isFlipped: Bool { true }
}

private var controlHookKey: UInt8 = 0

private final class ControlActionBox: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke() { handler() }
}

private final class LiveTextFieldDelegate: NSObject, NSTextFieldDelegate {
    let onChange: (String) -> Void
    init(_ onChange: @escaping (String) -> Void) { self.onChange = onChange }
    func controlTextDidChange(_ obj: Notification) {
        if let tf = obj.object as? NSTextField {
            onChange(tf.stringValue)
        }
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        if let tf = obj.object as? NSTextField {
            onChange(tf.stringValue)
        }
    }
}
