import AppKit
import StatCore

/// Flipped container root view with `translatesAutoresizingMaskIntoConstraints = true`
/// so macOS 26/27 `NSPopover` reliably sizes and renders content instead of collapsing blank.
private final class PopoverRootView: NSView {
    override var isFlipped: Bool { true }
}

private final class FlippedClipDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Native non-activating `NSPopover` controller with 100% lazy view creation,
/// explicit `contentSize` measurement (prevents blank popovers on macOS 26/27),
/// and complete release-on-close.
public final class PopoverController: NSObject, NSPopoverDelegate, @unchecked Sendable {
    private var actions: StatUIActions
    private var popover: NSPopover?
    private var viewController: NSViewController?
    private var hostView: PopoverRootView?
    private var bodyStack: NSStackView?
    private var scrollView: NSScrollView?
    private var documentView: FlippedClipDocumentView?
    private var stackWidthConstraint: NSLayoutConstraint?
    private var activeModule: ModuleID?
    private var activeContentView: ModulePopoverContentView?
    private var pinButton: NSButton?
    private var snapshotListenerID: UUID?
    private var configObserverID: UUID?
    private var pendingUpdateScheduled = false
    private var pendingForceUpdate = false
    private var lastRenderedSnapshot: TelemetrySnapshot?
    private var lastRenderedConfig: AppConfig?
    private var isPinned = false
    private var rootWidth: CGFloat = 336
    private let maxPopoverHeight: CGFloat = 620

    public init(actions: StatUIActions) {
        self.actions = actions
        super.init()
    }

    deinit {
        close()
    }

    public var currentModule: ModuleID? { activeModule }
    public var isShown: Bool { popover?.isShown ?? false }
    public var activePopover: NSPopover? { popover }

    /// Exposes the active popover root view for headless/live visual verification.
    public func activeContentRootView() -> NSView? {
        hostView
    }

    public func updateActions(_ actions: StatUIActions) {
        self.actions = actions
    }

    public func toggle(module: ModuleID, relativeTo button: NSStatusBarButton) {
        if isShown && activeModule == module {
            close()
            return
        }
        show(module: module, relativeTo: button)
    }

    public func show(module: ModuleID, relativeTo button: NSStatusBarButton) {
        if isShown {
            isPinned = false
            let oldPop = popover
            oldPop?.delegate = nil
            oldPop?.behavior = .transient
            oldPop?.performClose(nil)
            cleanupResources()
        }

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self

        let vc = NSViewController()
        let width: CGFloat = module == .clock ? 304 : 336
        self.rootWidth = width

        let content = ModulePopoverFactory.makeView(for: module, actions: actions)
        content.onRequestResize = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.activeContentView != nil else { return }
                _ = self.measureAndApplySize(force: false)
            }
        }

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

        let header = makeToolbarHeader(for: module)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true

        let divider = HIGTheme.makeDivider()
        stack.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true

        stack.addArrangedSubview(content)
        content.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true

        let initialSnapshot = TelemetrySnapshotStore.shared.snapshot
        let initialConfig = AppConfigStore.shared.config
        // Populate synchronously BEFORE measuring so preferredContentSize matches actual content.
        content.update(
            snapshot: initialSnapshot,
            store: TelemetrySnapshotStore.shared,
            config: initialConfig
        )
        self.lastRenderedSnapshot = initialSnapshot
        self.lastRenderedConfig = initialConfig

        let host = PopoverRootView(frame: NSRect(x: 0, y: 0, width: width, height: 420))
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width, .height]

        let doc = FlippedClipDocumentView(frame: NSRect(x: 0, y: 0, width: width, height: 420))
        doc.translatesAutoresizingMaskIntoConstraints = true
        doc.autoresizingMask = [.width]
        doc.addSubview(stack)

        let stackWidthConstraint = stack.widthAnchor.constraint(equalToConstant: width)
        stackWidthConstraint.identifier = "PopoverStackWidth"
        self.stackWidthConstraint = stackWidthConstraint
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stackWidthConstraint,
        ])

        let scroll = NSScrollView(frame: host.bounds)
        scroll.translatesAutoresizingMaskIntoConstraints = true
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = doc

        host.addSubview(scroll)

        self.popover = pop
        self.viewController = vc
        self.hostView = host
        self.bodyStack = stack
        self.scrollView = scroll
        self.documentView = doc
        self.activeModule = module
        self.activeContentView = content
        self.isPinned = false

        let fitted = measureAndApplySize(force: true)
        vc.view = host
        vc.preferredContentSize = fitted
        pop.contentViewController = vc
        pop.contentSize = fitted

        snapshotListenerID = TelemetrySnapshotStore.shared.addListener { [weak self] _ in
            self?.scheduleContentUpdate(force: false)
        }

        configObserverID = AppConfigStore.shared.addObserver { [weak self] _ in
            self?.scheduleContentUpdate(force: true)
        }

        // Notify demand on (ProbeRegistry atomically manages .popoverOpen + .processesRequested and triggers one async refresh).
        actions.onPopoverDemandChanged?(module, true)

        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func scheduleContentUpdate(force: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeContentView != nil else { return }
            if force { self.pendingForceUpdate = true }
            guard !self.pendingUpdateScheduled else { return }
            self.pendingUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let forceNow = self.pendingForceUpdate
                self.pendingUpdateScheduled = false
                self.pendingForceUpdate = false
                guard let view = self.activeContentView, let module = self.activeModule else { return }
                let snapshot = TelemetrySnapshotStore.shared.snapshot
                let config = AppConfigStore.shared.config
                let configChanged = (self.lastRenderedConfig != config)
                let sliceChanged = Self.moduleSliceChanged(module: module, old: self.lastRenderedSnapshot, new: snapshot)
                let clockTick = (module == .clock && self.lastRenderedSnapshot?.timestamp != snapshot.timestamp)
                guard forceNow || configChanged || sliceChanged || clockTick else { return }
                self.lastRenderedSnapshot = snapshot
                self.lastRenderedConfig = config
                view.update(snapshot: snapshot, store: TelemetrySnapshotStore.shared, config: config)
                _ = self.measureAndApplySize(force: false)
            }
        }
    }

    private static func moduleSliceChanged(module: ModuleID, old: TelemetrySnapshot?, new: TelemetrySnapshot) -> Bool {
        guard let old else { return true }
        switch module {
        case .cpu: return old.cpu != new.cpu
        case .gpu: return old.gpu != new.gpu
        case .ram: return old.ram != new.ram
        case .disk: return old.disk != new.disk
        case .net: return old.net != new.net
        case .battery: return old.battery != new.battery
        case .sensors: return old.sensors != new.sensors
        case .clock: return old.clock != new.clock
        case .bluetooth: return old.bluetooth != new.bluetooth
        }
    }

    @discardableResult
    private func measureAndApplySize(force: Bool) -> NSSize {
        guard let stack = bodyStack, let doc = documentView, let host = hostView, let scroll = scrollView else {
            return NSSize(width: rootWidth, height: 220)
        }
        let effectiveW = scroll.contentView.bounds.width > 100 ? scroll.contentView.bounds.width : rootWidth
        stackWidthConstraint?.constant = effectiveW
        doc.frame = NSRect(x: 0, y: 0, width: effectiveW, height: max(120, doc.frame.height))
        stack.layoutSubtreeIfNeeded()
        doc.layoutSubtreeIfNeeded()

        let contentHeight = max(120, ceil(stack.fittingSize.height))
        let targetHeight = min(maxPopoverHeight, contentHeight)
        let targetSize = NSSize(width: rootWidth, height: targetHeight)

        let needsScroller = (contentHeight > maxPopoverHeight + 1)
        scroll.hasVerticalScroller = needsScroller
        let finalDocW = scroll.contentView.bounds.width > 100 ? scroll.contentView.bounds.width : rootWidth
        if let wc = stackWidthConstraint, abs(wc.constant - finalDocW) > 0.5 {
            wc.constant = finalDocW
            stack.layoutSubtreeIfNeeded()
        }
        let docHeight = max(targetHeight, contentHeight)
        if abs(doc.frame.height - docHeight) > 0.5 || abs(doc.frame.width - finalDocW) > 0.5 {
            doc.frame = NSRect(x: 0, y: 0, width: finalDocW, height: docHeight)
        }

        if force || abs(host.frame.height - targetHeight) > 2.0 || abs(host.frame.width - rootWidth) > 0.5 {
            host.frame = NSRect(origin: .zero, size: targetSize)
            scroll.frame = host.bounds
            viewController?.preferredContentSize = targetSize
            if let pop = popover, pop.isShown || force {
                pop.contentSize = targetSize
            }
        }
        return targetSize
    }

    public func close() {
        if let pop = popover, pop.isShown {
            pop.performClose(nil)
        }
        cleanupResources()
    }

    public func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover, closed !== popover {
            return
        }
        cleanupResources()
    }

    private func cleanupResources() {
        if let id = snapshotListenerID {
            TelemetrySnapshotStore.shared.removeListener(id)
            snapshotListenerID = nil
        }
        if let id = configObserverID {
            AppConfigStore.shared.removeObserver(id)
            configObserverID = nil
        }
        if let mod = activeModule {
            actions.onPopoverDemandChanged?(mod, false)
        }
        popover?.contentViewController = nil
        popover = nil
        viewController = nil
        hostView = nil
        bodyStack = nil
        scrollView = nil
        documentView = nil
        stackWidthConstraint = nil
        activeContentView = nil
        activeModule = nil
        pinButton = nil
        pendingUpdateScheduled = false
        pendingForceUpdate = false
        lastRenderedSnapshot = nil
        lastRenderedConfig = nil
        isPinned = false
    }

    // MARK: - Toolbar Header

    private func makeToolbarHeader(for module: ModuleID) -> NSStackView {
        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = HIGTheme.symbol(HIGTheme.moduleSymbolName(module), size: 14, weight: .semibold, color: HIGTheme.moduleTint(module))
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
        ])

        let title = HIGTheme.makeLabel(moduleDisplayName(module), font: HIGTheme.titleFont(13.5, weight: .semibold))

        let pin = makeIconButton(symbol: "pin", label: L("popover.pin"), action: #selector(togglePin))
        self.pinButton = pin
        let history = makeIconButton(symbol: "chart.xyaxis.line", label: L("popover.history"), action: #selector(openHistory))
        let settings = makeIconButton(symbol: "gearshape", label: L("popover.settings"), action: #selector(openSettings))

        let header = NSStackView(views: [iconView, title, HIGTheme.makeFlexibleSpacer(), pin, history, settings])
        header.translatesAutoresizingMaskIntoConstraints = false
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        return header
    }

    private func makeIconButton(symbol: String, label: String, action: Selector) -> NSButton {
        let btn = NSButton()
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.isBordered = false
        btn.bezelStyle = .accessoryBarAction
        btn.image = HIGTheme.symbol(symbol, size: 12, weight: .medium, color: .secondaryLabelColor)
        btn.target = self
        btn.action = action
        btn.toolTip = label
        btn.setAccessibilityRole(.button)
        btn.setAccessibilityLabel(label)
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 22),
            btn.heightAnchor.constraint(equalToConstant: 22),
        ])
        return btn
    }

    @objc private func togglePin() {
        isPinned.toggle()
        popover?.behavior = isPinned ? .applicationDefined : .transient
        let sym = isPinned ? "pin.fill" : "pin"
        let color: NSColor = isPinned ? .controlAccentColor : .secondaryLabelColor
        pinButton?.image = HIGTheme.symbol(sym, size: 12, weight: .medium, color: color)
        let label = isPinned ? L("popover.unpin") : L("popover.pin")
        pinButton?.toolTip = label
        pinButton?.setAccessibilityLabel(label)
    }

    @objc private func openHistory() {
        let mod = activeModule
        if !isPinned { close() }
        actions.onOpenHistory?(mod)
    }

    @objc private func openSettings() {
        if !isPinned { close() }
        actions.onOpenSettings?("modules")
    }
}
