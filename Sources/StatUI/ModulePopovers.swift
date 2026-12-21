import AppKit
import StatCore

public protocol ModulePopoverContentView: NSView {
    var onRequestResize: (() -> Void)? { get set }
    func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig)
}

enum TelemetrySeriesHelper {
    static func firstSeries(in store: TelemetrySnapshotStore, keys: [String], fallback: Float? = nil) -> [Float] {
        for key in keys {
            let values = store.series(key)
            if !values.isEmpty { return values }
        }
        if let fallback, fallback.isFinite {
            return [fallback, fallback]
        }
        return []
    }
}

enum ModulePopoverFactory {
    static func makeView(
        for module: ModuleID,
        actions: StatUIActions
    ) -> ModulePopoverContentView {
        switch module {
        case .cpu: return CPUPopoverContentView(actions: actions)
        case .gpu: return GPUPopoverContentView(actions: actions)
        case .ram: return RAMPopoverContentView(actions: actions)
        case .disk: return DiskPopoverContentView(actions: actions)
        case .net: return NetPopoverContentView(actions: actions)
        case .battery: return BatteryPopoverContentView(actions: actions)
        case .sensors: return SensorsPopoverContentView(actions: actions)
        case .clock: return ClockPopoverContentView(actions: actions)
        case .bluetooth: return BluetoothPopoverContentView(actions: actions)
        }
    }
}

// MARK: - Shared Base Helpers

private class BaseModulePopoverView: NSView, ModulePopoverContentView {
    let module: ModuleID
    let actions: StatUIActions
    var onRequestResize: (() -> Void)?
    let stack = NSStackView()
    private let shortcutsContainer = NSStackView()
    private let shortcutsSection = NSStackView()
    private var renderedShortcutIDs: [String] = []

    init(module: ModuleID, actions: StatUIActions) {
        self.module = module
        self.actions = actions
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        shortcutsSection.translatesAutoresizingMaskIntoConstraints = false
        shortcutsSection.orientation = .vertical
        shortcutsSection.alignment = .leading
        shortcutsSection.spacing = 4

        shortcutsContainer.translatesAutoresizingMaskIntoConstraints = false
        shortcutsContainer.orientation = .vertical
        shortcutsContainer.alignment = .leading
        shortcutsContainer.spacing = 6
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        updateShortcuts(for: config.module(module))
    }

    func isSectionHidden(_ name: String, config: AppConfig) -> Bool {
        config.module(module).hiddenSections.contains(name)
    }

    func addArrangedFullWidth(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    func makeKeyValueRow(key: String, valueLabel: NSTextField) -> NSStackView {
        let k = HIGTheme.makeLabel(key, font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor)
        valueLabel.font = HIGTheme.monospacedDigits(11.5, weight: .medium)
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [k, HIGTheme.makeFlexibleSpacer(), valueLabel])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    func makeColorKeyValueRow(color: NSColor, key: String, valueLabel: NSTextField) -> NSStackView {
        let dot = NSView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = color.cgColor
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
        ])
        let k = HIGTheme.makeLabel(key, font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor)
        valueLabel.font = HIGTheme.monospacedDigits(11.5, weight: .medium)
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [dot, k, HIGTheme.makeFlexibleSpacer(), valueLabel])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    func makeSectionHeader(_ title: String) -> NSTextField {
        HIGTheme.makeLabel(title.uppercased(), font: HIGTheme.captionFont(10, weight: .semibold), color: .tertiaryLabelColor)
    }

    func makeCardStack(spacing: CGFloat = 5, padding: CGFloat = 8) -> (card: NSView, stack: NSStackView) {
        let card = HIGTheme.makeCardView(cornerRadius: 9)
        let inner = NSStackView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = spacing
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: padding),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -padding),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: padding),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -padding),
        ])
        return (card, inner)
    }

    func attachShortcutsFooter() {
        let divider = HIGTheme.makeDivider()
        shortcutsSection.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: shortcutsSection.widthAnchor).isActive = true
        shortcutsSection.addArrangedSubview(makeSectionHeader(L("popover.shortcuts")))
        shortcutsSection.addArrangedSubview(shortcutsContainer)
        shortcutsContainer.widthAnchor.constraint(equalTo: shortcutsSection.widthAnchor).isActive = true
        addArrangedFullWidth(shortcutsSection)
        shortcutsSection.isHidden = true
    }

    private func updateShortcuts(for moduleConfig: ModuleConfig) {
        let slots = Array(moduleConfig.shortcuts.prefix(4))
        let ids = slots.map { "\($0.toolID ?? "")|\($0.bundleIdentifier)|\($0.targetURL ?? "")|\($0.displayName)" }
        if ids == renderedShortcutIDs { return }
        renderedShortcutIDs = ids

        for view in shortcutsContainer.arrangedSubviews {
            shortcutsContainer.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if slots.isEmpty {
            shortcutsSection.isHidden = true
            return
        }
        shortcutsSection.isHidden = false

        var index = 0
        while index < slots.count {
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .centerY
            row.distribution = .fillEqually
            row.spacing = 6
            let end = min(slots.count, index + 2)
            for slot in slots[index..<end] {
                let btn = ShortcutButton(slot: slot)
                btn.target = self
                btn.action = #selector(launchShortcut(_:))
                row.addArrangedSubview(btn)
            }
            if end - index == 1 && slots.count > 2 {
                row.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
            }
            shortcutsContainer.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: shortcutsContainer.widthAnchor).isActive = true
            index += 2
        }
    }

    @objc private func launchShortcut(_ sender: ShortcutButton) {
        let slot = sender.slot
        if let rawTarget = slot.targetURL, !rawTarget.isEmpty {
            if rawTarget.hasPrefix("x-apple.") {
                if let url = URL(string: rawTarget) {
                    NSWorkspace.shared.open(url)
                }
                return
            }
            let fileURL = URL(fileURLWithPath: rawTarget)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                NSWorkspace.shared.openApplication(at: fileURL, configuration: cfg, completionHandler: nil)
                return
            }
        }
        guard !slot.bundleIdentifier.isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: slot.bundleIdentifier) else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil)
    }
}

private final class ShortcutButton: NSButton {
    let slot: AppShortcutSlot

    init(slot: AppShortcutSlot) {
        self.slot = slot
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let labelText: String
        if let tid = slot.toolID, tid != "custom", tid != "none" {
            labelText = L("tool.\(tid)")
        } else {
            labelText = slot.displayName
        }
        title = labelText
        bezelStyle = .rounded
        controlSize = .small
        font = HIGTheme.captionFont(11, weight: .medium)
        imagePosition = .imageLeading
        lineBreakMode = .byTruncatingTail
        toolTip = labelText
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(L("popover.shortcuts")): \(labelText)")

        image = Self.resolveIcon(for: slot)
        heightAnchor.constraint(equalToConstant: 25).isActive = true
    }

    private static func resolveIcon(for slot: AppShortcutSlot) -> NSImage? {
        if let rawTarget = slot.targetURL, rawTarget.hasPrefix("x-apple.") {
            let sym: String
            switch slot.toolID {
            case "network": sym = "network"
            case "battery": sym = "battery.100"
            case "bluetooth": sym = "wave.3.right"
            case "datetime": sym = "calendar.badge.clock"
            default: sym = "gearshape"
            }
            return HIGTheme.symbol(sym, size: 12.5, weight: .medium, color: .controlAccentColor)
        }
        if let rawTarget = slot.targetURL, rawTarget.hasPrefix("/"),
           FileManager.default.fileExists(atPath: rawTarget) {
            let icon = NSWorkspace.shared.icon(forFile: rawTarget)
            icon.size = NSSize(width: 15, height: 15)
            return icon
        }
        if !slot.bundleIdentifier.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: slot.bundleIdentifier) {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 15, height: 15)
            return icon
        }
        return HIGTheme.symbol("app", size: 12, weight: .regular, color: .secondaryLabelColor)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Reusable Top Processes table card (up to 15 rows, zero churn!).
private final class TopProcessesCard: NSView {
    enum MetricMode {
        case cpu
        case gpu
        case ram
        case disk
    }

    private let metricMode: MetricMode
    private var rows: [(name: NSTextField, value: NSTextField)] = []
    private let emptyLabel = HIGTheme.makeLabel(L("popover.noData"), font: HIGTheme.captionFont(11), color: .tertiaryLabelColor)

    init(mode: MetricMode, maxRows: Int = 15) {
        self.metricMode = mode
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let card = HIGTheme.makeCardView(cornerRadius: 9)
        addSubview(card)
        let inner = NSStackView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 4
        card.addSubview(inner)

        let title = HIGTheme.makeLabel(L("popover.topProcesses").uppercased(), font: HIGTheme.captionFont(10, weight: .semibold), color: .tertiaryLabelColor)
        inner.addArrangedSubview(title)

        for _ in 0..<maxRows {
            let name = HIGTheme.makeLabel("", font: HIGTheme.captionFont(11.5), color: .labelColor)
            let val = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(11.5, weight: .medium), color: .secondaryLabelColor, alignment: .right)
            val.setContentHuggingPriority(.required, for: .horizontal)
            val.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = NSStackView(views: [name, HIGTheme.makeFlexibleSpacer(), val])
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.spacing = 6
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            row.isHidden = true
            rows.append((name, val))
        }
        inner.addArrangedSubview(emptyLabel)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(entries: [ProcessEntry], limit: Int = 5) {
        let clampedLimit = max(0, min(rows.count, limit))
        let shown = Array(entries.prefix(clampedLimit))
        emptyLabel.isHidden = !shown.isEmpty
        for i in 0..<rows.count {
            let rowView = rows[i].name.superview
            if i < shown.count {
                let p = shown[i]
                rows[i].name.stringValue = p.name
                switch metricMode {
                case .cpu:
                    rows[i].value.stringValue = String(format: "%.1f%%", p.cpuPercent)
                    rowView?.toolTip = nil
                case .gpu:
                    rows[i].value.stringValue = String(format: "%.1f%%", p.gpuPercent)
                    rowView?.toolTip = nil
                case .ram:
                    rows[i].value.stringValue = HIGTheme.formatBytes(p.memoryBytes)
                    rowView?.toolTip = nil
                case .disk:
                    let r = p.diskReadBytesPerSec
                    let w = p.diskWriteBytesPerSec
                    if r > 0 && w > 0 {
                        rows[i].value.stringValue = "↓\(HIGTheme.formatBytesPerSec(r, compact: true)) ↑\(HIGTheme.formatBytesPerSec(w, compact: true))"
                    } else if r > 0 {
                        rows[i].value.stringValue = "↓ \(HIGTheme.formatBytesPerSec(r, compact: false))"
                    } else if w > 0 {
                        rows[i].value.stringValue = "↑ \(HIGTheme.formatBytesPerSec(w, compact: false))"
                    } else {
                        rows[i].value.stringValue = HIGTheme.formatBytesPerSec(0, compact: false)
                    }
                    rowView?.toolTip = "↓ \(HIGTheme.formatBytesPerSec(r, compact: false)) · ↑ \(HIGTheme.formatBytesPerSec(w, compact: false))"
                }
                rowView?.isHidden = false
            } else {
                rowView?.isHidden = true
            }
        }
    }
}

/// Reusable dual-rate (↓ / ↑) Top Network Apps card (up to 15 pre-allocated rows, zero churn).
private final class NetTopProcessesCard: NSView {
    private struct Row {
        let container: NSStackView
        let name: NSTextField
        let rx: NSTextField
        let tx: NSTextField
    }

    private var rows: [Row] = []
    private let emptyLabel = HIGTheme.makeLabel(L("popover.noData"), font: HIGTheme.captionFont(11), color: .tertiaryLabelColor)

    init(maxRows: Int = 15) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let card = HIGTheme.makeCardView(cornerRadius: 9)
        addSubview(card)
        let inner = NSStackView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 4
        card.addSubview(inner)

        let rxHdr = HIGTheme.makeLabel("↓", font: HIGTheme.monospacedDigits(10, weight: .semibold), color: .systemGreen, alignment: .right)
        let txHdr = HIGTheme.makeLabel("↑", font: HIGTheme.monospacedDigits(10, weight: .semibold), color: .systemBlue, alignment: .right)
        rxHdr.widthAnchor.constraint(equalToConstant: 70).isActive = true
        txHdr.widthAnchor.constraint(equalToConstant: 70).isActive = true
        let hdr = NSStackView(views: [
            HIGTheme.makeLabel(L("net.topProcesses").uppercased(), font: HIGTheme.captionFont(10, weight: .semibold), color: .tertiaryLabelColor),
            HIGTheme.makeFlexibleSpacer(),
            rxHdr,
            txHdr,
        ])
        hdr.translatesAutoresizingMaskIntoConstraints = false
        hdr.orientation = .horizontal
        hdr.spacing = 6
        inner.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        for _ in 0..<maxRows {
            let name = HIGTheme.makeLabel("", font: HIGTheme.captionFont(11.5), color: .labelColor)
            name.lineBreakMode = .byTruncatingTail
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let rx = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(10.5, weight: .medium), color: .systemGreen, alignment: .right)
            let tx = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(10.5, weight: .medium), color: .systemBlue, alignment: .right)
            rx.setContentHuggingPriority(.required, for: .horizontal)
            tx.setContentHuggingPriority(.required, for: .horizontal)
            rx.setContentCompressionResistancePriority(.required, for: .horizontal)
            tx.setContentCompressionResistancePriority(.required, for: .horizontal)
            rx.widthAnchor.constraint(equalToConstant: 70).isActive = true
            tx.widthAnchor.constraint(equalToConstant: 70).isActive = true

            let row = NSStackView(views: [name, HIGTheme.makeFlexibleSpacer(), rx, tx])
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            row.isHidden = true
            rows.append(Row(container: row, name: name, rx: rx, tx: tx))
        }
        inner.addArrangedSubview(emptyLabel)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(entries: [NetworkProcessEntry], limit: Int = 5, useBits: Bool = false) {
        let fmt: (Double) -> String = { useBits ? HIGTheme.formatBitsPerSec($0) : HIGTheme.formatBytesPerSec($0, compact: false) }
        let clampedLimit = max(0, min(rows.count, limit))
        let shown = Array(entries.prefix(clampedLimit))
        emptyLabel.isHidden = !shown.isEmpty

        for i in 0..<rows.count {
            if i < shown.count {
                let p = shown[i]
                rows[i].name.stringValue = p.name
                rows[i].rx.stringValue = fmt(p.rxBytesPerSec)
                rows[i].tx.stringValue = fmt(p.txBytesPerSec)
                rows[i].rx.textColor = p.rxBytesPerSec > 0 ? .systemGreen : .tertiaryLabelColor
                rows[i].tx.textColor = p.txBytesPerSec > 0 ? .systemBlue : .tertiaryLabelColor
                rows[i].container.toolTip = "↓ \(L("disk.total")): \(HIGTheme.formatBytes(p.totalRxBytes)) · ↑ \(L("disk.total")): \(HIGTheme.formatBytes(p.totalTxBytes))"
                rows[i].container.isHidden = false
            } else {
                rows[i].container.isHidden = true
            }
        }
    }
}

/// Reusable horizontal progress bar for volume / battery / Bluetooth charge.
private final class MetricBarView: NSView {
    var ratio: Double = 0 {
        didSet { needsDisplay = true }
    }
    var fillColor: NSColor = .controlAccentColor {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 6).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.height / 2
        cg.setFillColor(NSColor.quaternaryLabelColor.withAlphaComponent(0.28).cgColor)
        cg.addPath(CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil))
        cg.fillPath()

        let w = max(0, min(1, CGFloat(ratio))) * bounds.width
        if w > 0.5 {
            cg.setFillColor(fillColor.cgColor)
            cg.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: max(bounds.height, w), height: bounds.height), cornerWidth: r, cornerHeight: r, transform: nil))
            cg.fillPath()
        }
    }
}

/// Reusable chart card with inline `Live / 1h / 6h / 24h` switcher backed by `HistoryStore`.
/// Zero idle overhead: SQLite is only queried asynchronously when the user switches away from Live.
private final class PopoverChartCard: NSView {
    enum Range: Int, CaseIterable {
        case live = 0
        case h1 = 1
        case h6 = 2
        case h24 = 3

        var seconds: TimeInterval? {
            switch self {
            case .live: return nil
            case .h1: return 3600
            case .h6: return 21600
            case .h24: return 86400
            }
        }

        var title: String {
            switch self {
            case .live: return L("chart.range.live")
            case .h1: return L("chart.range.1h")
            case .h6: return L("chart.range.6h")
            case .h24: return L("chart.range.24h")
            }
        }
    }

    let sparkline = SparklineView()
    var onRangeChanged: (() -> Void)?

    private let moduleID: ModuleID
    private let primaryMetric: String
    private let secondaryMetric: String?
    private let unit: String
    private let liveMode: SparklineView.Mode
    private let liveMaxScale: Double?
    private let historyMaxScale: Double?
    private let liveHeight: CGFloat
    private let historyHeight: CGFloat
    private let segmented = NSSegmentedControl()
    private let captionLabel = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(9.5, weight: .regular), color: .tertiaryLabelColor)
    private var chartHeightConstraint: NSLayoutConstraint!
    private var selectedRange: Range = .live
    private var queryGeneration: UInt64 = 0
    private var lastQueryTime: TimeInterval = 0
    private var lastQueriedRange: Range?
    private var lastLivePrimary: [Float] = []
    private var lastLiveSecondary: [Float] = []

    init(
        title: String? = nil,
        module: ModuleID,
        primaryMetric: String,
        secondaryMetric: String? = nil,
        unit: String,
        mode: SparklineView.Mode,
        primaryColor: NSColor,
        secondaryColor: NSColor = .systemOrange,
        liveMaxScale: Double? = 1.0,
        historyMaxScale: Double? = 100.0,
        liveHeight: CGFloat = 56,
        historyHeight: CGFloat = 78
    ) {
        self.moduleID = module
        self.primaryMetric = primaryMetric
        self.secondaryMetric = secondaryMetric
        self.unit = unit
        self.liveMode = mode
        self.liveMaxScale = liveMaxScale
        self.historyMaxScale = historyMaxScale
        self.liveHeight = liveHeight
        self.historyHeight = historyHeight
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let card = HIGTheme.makeCardView(cornerRadius: 9)
        addSubview(card)
        let inner = NSStackView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 4
        card.addSubview(inner)

        segmented.translatesAutoresizingMaskIntoConstraints = false
        segmented.segmentCount = Range.allCases.count
        segmented.segmentStyle = .rounded
        segmented.controlSize = .small
        segmented.font = HIGTheme.captionFont(10.5, weight: .medium)
        segmented.trackingMode = .selectOne
        for r in Range.allCases {
            segmented.setLabel(r.title, forSegment: r.rawValue)
        }
        segmented.selectedSegment = 0
        segmented.target = self
        segmented.action = #selector(rangeChanged(_:))

        let header = NSStackView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        if let title, !title.isEmpty {
            header.addArrangedSubview(HIGTheme.makeLabel(title.uppercased(), font: HIGTheme.captionFont(9.5, weight: .semibold), color: .tertiaryLabelColor))
        }
        header.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
        header.addArrangedSubview(segmented)
        inner.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        sparkline.mode = mode
        sparkline.primaryColor = primaryColor
        sparkline.secondaryColor = secondaryColor
        sparkline.maxScale = liveMaxScale
        chartHeightConstraint = sparkline.heightAnchor.constraint(equalToConstant: liveHeight)
        chartHeightConstraint.isActive = true
        inner.addArrangedSubview(sparkline)
        sparkline.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        captionLabel.isHidden = true
        inner.addArrangedSubview(captionLabel)
        captionLabel.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 7),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -7),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateLive(primary: [Float], secondary: [Float] = []) {
        lastLivePrimary = primary
        lastLiveSecondary = secondary
        if selectedRange == .live {
            sparkline.mode = liveMode
            sparkline.showAxes = false
            sparkline.maxScale = liveMaxScale
            sparkline.primaryValues = primary
            if secondaryMetric != nil {
                sparkline.secondaryValues = secondary
            }
            captionLabel.isHidden = true
        } else {
            refreshHistoryIfDue(force: false)
        }
    }

    @objc private func rangeChanged(_ sender: NSSegmentedControl) {
        let newRange = Range(rawValue: sender.selectedSegment) ?? .live
        guard newRange != selectedRange else { return }
        selectedRange = newRange
        queryGeneration &+= 1

        if newRange == .live {
            chartHeightConstraint.constant = liveHeight
            sparkline.mode = liveMode
            sparkline.showAxes = false
            sparkline.maxScale = liveMaxScale
            sparkline.historyBuckets = []
            sparkline.primaryValues = lastLivePrimary
            if secondaryMetric != nil {
                sparkline.secondaryValues = lastLiveSecondary
            }
            captionLabel.isHidden = true
        } else {
            chartHeightConstraint.constant = historyHeight
            refreshHistoryIfDue(force: true)
        }
        onRangeChanged?()
    }

    private func refreshHistoryIfDue(force: Bool) {
        guard let seconds = selectedRange.seconds else { return }
        let now = Date().timeIntervalSince1970
        if !force && lastQueriedRange == selectedRange && (now - lastQueryTime) < 30.0 {
            return
        }
        lastQueriedRange = selectedRange
        lastQueryTime = now
        queryGeneration &+= 1
        let gen = queryGeneration
        let modRaw = moduleID.rawValue
        let pKey = primaryMetric
        let sKey = secondaryMetric
        let u = unit

        if force {
            captionLabel.stringValue = L("chart.history.loading")
            captionLabel.isHidden = false
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let pBuckets = HistoryStore.shared.samples(module: modRaw, metric: pKey, range: seconds)
            let sBuckets = sKey.map { HistoryStore.shared.samples(module: modRaw, metric: $0, range: seconds) } ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self, self.queryGeneration == gen, self.selectedRange != .live else { return }
                self.applyHistory(primary: pBuckets, secondary: sBuckets, unit: u)
            }
        }
    }

    private func applyHistory(primary: [HistoryBucket], secondary: [HistoryBucket], unit: String) {
        if secondaryMetric != nil {
            if primary.isEmpty && secondary.isEmpty {
                sparkline.mode = .dualLine
                sparkline.showAxes = false
                sparkline.primaryValues = []
                sparkline.secondaryValues = []
                captionLabel.stringValue = L("chart.history.empty")
                captionLabel.isHidden = false
                return
            }
            sparkline.mode = .dualLine
            sparkline.showAxes = false
            sparkline.maxScale = nil
            sparkline.primaryValues = primary.map { Float($0.mean) }
            sparkline.secondaryValues = secondary.map { Float($0.mean) }
            let pMax = primary.map(\.maximum).max() ?? 0
            let sMax = secondary.map(\.maximum).max() ?? 0
            let fmt: (Double) -> String = { unit == "B/s" ? HIGTheme.formatBytesPerSec($0, compact: true) : HIGTheme.formatMetricValue($0, unit: unit) }
            captionLabel.stringValue = "\(L("chart.history.max")): ↓ \(fmt(pMax)) · ↑ \(fmt(sMax))"
            captionLabel.isHidden = false
        } else {
            if primary.isEmpty {
                sparkline.mode = .historyBand
                sparkline.showAxes = false
                sparkline.historyBuckets = []
                captionLabel.stringValue = L("chart.history.empty")
                captionLabel.isHidden = false
                return
            }
            sparkline.mode = .historyBand
            sparkline.showAxes = true
            sparkline.historyUnit = unit
            sparkline.maxScale = historyMaxScale
            sparkline.historyBuckets = primary
            let minV = primary.map(\.minimum).min() ?? 0
            let maxV = primary.map(\.maximum).max() ?? 0
            let avgV = primary.map(\.mean).reduce(0, +) / Double(primary.count)
            let fmt: (Double) -> String = { HIGTheme.formatMetricValue($0, unit: unit) }
            captionLabel.stringValue = "\(L("chart.history.min")) \(fmt(minV)) · \(L("chart.history.avg")) \(fmt(avgV)) · \(L("chart.history.max")) \(fmt(maxV))"
            captionLabel.isHidden = false
        }
    }
}

// MARK: - 1. CPU Popover

private final class CPUPopoverContentView: BaseModulePopoverView {
    private let heroLabel = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(28, weight: .semibold))
    private let subtitleLabel = HIGTheme.makeLabel("", font: HIGTheme.captionFont(11), color: .secondaryLabelColor)
    private let chartCard = PopoverChartCard(
        module: .cpu,
        primaryMetric: "total",
        unit: "%",
        mode: .dualLine,
        primaryColor: .systemBlue,
        secondaryColor: .systemRed,
        liveMaxScale: 1.0,
        historyMaxScale: 100.0
    )
    private let coresChart = SparklineView()
    private let coresSection = NSStackView()

    private let userVal = HIGTheme.makeLabel("--")
    private let sysVal = HIGTheme.makeLabel("--")
    private let idleVal = HIGTheme.makeLabel("--")
    private let loadVal = HIGTheme.makeLabel("--")
    private let epKeyLabel = HIGTheme.makeLabel("\(L("cpu.eCores")) / \(L("cpu.pCores"))", font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor)
    private let epVal = HIGTheme.makeLabel("--")
    private let freqVal = HIGTheme.makeLabel("--")
    private let tempVal = HIGTheme.makeLabel("--")
    private let powerVal = HIGTheme.makeLabel("--")
    private let pkgPowerVal = HIGTheme.makeLabel("--")
    private let sysPowerVal = HIGTheme.makeLabel("--")
    private let uptimeVal = HIGTheme.makeLabel("--")
    private let processesCard = TopProcessesCard(mode: .cpu)

    init(actions: StatUIActions) {
        super.init(module: .cpu, actions: actions)

        let heroRow = NSStackView(views: [heroLabel, HIGTheme.makeFlexibleSpacer(), subtitleLabel])
        heroRow.translatesAutoresizingMaskIntoConstraints = false
        heroRow.alignment = .lastBaseline
        addArrangedFullWidth(heroRow)

        chartCard.sparkline.setAccessibilityLabel("CPU utilization history")
        chartCard.onRangeChanged = { [weak self] in self?.onRequestResize?() }
        addArrangedFullWidth(chartCard)

        // Core bars
        coresSection.translatesAutoresizingMaskIntoConstraints = false
        coresSection.orientation = .vertical
        coresSection.alignment = .leading
        coresSection.spacing = 4
        coresChart.mode = .bar
        coresChart.primaryColor = .systemBlue
        coresChart.maxScale = 1.0
        coresChart.heightAnchor.constraint(equalToConstant: 46).isActive = true
        coresChart.setAccessibilityLabel(L("cpu.perCore"))
        let coreCard = makeCardStack(spacing: 4, padding: 8)
        coreCard.stack.addArrangedSubview(makeSectionHeader(L("cpu.perCore")))
        coreCard.stack.addArrangedSubview(coresChart)
        coresChart.widthAnchor.constraint(equalTo: coreCard.stack.widthAnchor).isActive = true
        coresSection.addArrangedSubview(coreCard.card)
        coreCard.card.widthAnchor.constraint(equalTo: coresSection.widthAnchor).isActive = true
        addArrangedFullWidth(coresSection)

        epVal.font = HIGTheme.monospacedDigits(11.5, weight: .medium)
        epVal.alignment = .right
        epVal.setContentHuggingPriority(.required, for: .horizontal)
        epVal.setContentCompressionResistancePriority(.required, for: .horizontal)
        let epRow = NSStackView(views: [epKeyLabel, HIGTheme.makeFlexibleSpacer(), epVal])
        epRow.translatesAutoresizingMaskIntoConstraints = false
        epRow.orientation = .horizontal
        epRow.alignment = .centerY
        epRow.spacing = 6

        // Stats card
        let stats = makeCardStack(spacing: 4, padding: 8)
        let rows = [
            makeColorKeyValueRow(color: .systemBlue, key: L("cpu.user"), valueLabel: userVal),
            makeColorKeyValueRow(color: .systemRed, key: L("cpu.system"), valueLabel: sysVal),
            makeColorKeyValueRow(color: .quaternaryLabelColor, key: L("cpu.idle"), valueLabel: idleVal),
            makeKeyValueRow(key: L("cpu.load"), valueLabel: loadVal),
            epRow,
            makeKeyValueRow(key: L("cpu.frequency"), valueLabel: freqVal),
            makeKeyValueRow(key: L("cpu.temperature"), valueLabel: tempVal),
            makeKeyValueRow(key: L("cpu.power"), valueLabel: powerVal),
            makeKeyValueRow(key: L("cpu.packagePower"), valueLabel: pkgPowerVal),
            makeKeyValueRow(key: L("cpu.systemPower"), valueLabel: sysPowerVal),
            makeKeyValueRow(key: L("cpu.uptime"), valueLabel: uptimeVal),
        ]
        for r in rows {
            stats.stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stats.stack.widthAnchor).isActive = true
        }
        addArrangedFullWidth(stats.card)

        addArrangedFullWidth(processesCard)
        attachShortcutsFooter()
    }

    private static func clusterTintColor(_ cluster: CPUClusterMetric) -> NSColor {
        switch cluster.shortLabel.uppercased() {
        case "E": return .systemTeal
        case "P": return .systemBlue
        case "S": return .systemOrange
        case "M": return .systemCyan
        default: return .systemBlue
        }
    }

    private static func localizedShortClusterName(_ cluster: CPUClusterMetric) -> String {
        switch cluster.shortLabel.uppercased() {
        case "E": return L("cpu.cluster.E")
        case "P": return L("cpu.cluster.P")
        case "S": return L("cpu.cluster.S")
        case "M": return L("cpu.cluster.M")
        default: return cluster.shortLabel.isEmpty ? cluster.name : cluster.shortLabel
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        super.update(snapshot: snapshot, store: store, config: config)
        guard let cpu = snapshot.cpu else {
            subtitleLabel.stringValue = L("popover.noData")
            return
        }
        heroLabel.stringValue = HIGTheme.formatPercent(cpu.totalRatio, decimals: 1)
        heroLabel.textColor = HIGTheme.utilizationColor(cpu.totalRatio)
        let coreCount = cpu.coreCount > 0 ? cpu.coreCount : SystemMetadata.activeProcessorCount
        let topoText: String
        if cpu.clusters.count >= 2 {
            topoText = " (" + cpu.clusters.map { "\($0.coreCount)\($0.shortLabel)" }.joined(separator: "+") + ")"
        } else if cpu.eCoreCount > 0 && cpu.pCoreCount > 0 {
            topoText = " (\(cpu.eCoreCount)E+\(cpu.pCoreCount)P)"
        } else {
            topoText = ""
        }
        let modelPrefix = cpu.modelName.isEmpty ? "" : "\(cpu.modelName) · "
        subtitleLabel.stringValue = "\(modelPrefix)\(coreCount) \(L("cpu.coresUnit"))\(topoText)"
        subtitleLabel.lineBreakMode = .byTruncatingTail

        chartCard.updateLive(
            primary: TelemetrySeriesHelper.firstSeries(in: store, keys: ["cpu.total", "cpu.user", "cpu"], fallback: Float(cpu.totalRatio)),
            secondary: TelemetrySeriesHelper.firstSeries(in: store, keys: ["cpu.system"])
        )

        let hideCores = isSectionHidden("cores", config: config) || cpu.perCore.isEmpty
        coresSection.isHidden = hideCores
        if !hideCores {
            let flatIndices = cpu.clusters.flatMap(\.coreIndices)
            if cpu.clusters.count >= 2 &&
                flatIndices.count == cpu.perCore.count &&
                flatIndices.allSatisfy({ $0 >= 0 && $0 < cpu.perCore.count }) {
                var orderedValues: [Float] = []
                orderedValues.reserveCapacity(cpu.perCore.count)
                var colors: [NSColor] = []
                colors.reserveCapacity(cpu.perCore.count)
                var groups: [SparklineView.BarGroup] = []
                groups.reserveCapacity(cpu.clusters.count)
                for c in cpu.clusters {
                    let tint = Self.clusterTintColor(c)
                    for idx in c.coreIndices {
                        orderedValues.append(cpu.perCore[idx])
                        colors.append(tint)
                    }
                    groups.append(SparklineView.BarGroup(label: "\(c.coreCount)\(c.shortLabel)", count: c.coreIndices.count, color: tint))
                }
                coresChart.barGroups = groups
                coresChart.barColors = colors
                coresChart.primaryValues = orderedValues
            } else {
                coresChart.barGroups = []
                coresChart.barColors = []
                coresChart.primaryValues = cpu.perCore
            }
        }

        userVal.stringValue = HIGTheme.formatPercent(cpu.userRatio, decimals: 1)
        sysVal.stringValue = HIGTheme.formatPercent(cpu.systemRatio, decimals: 1)
        idleVal.stringValue = HIGTheme.formatPercent(cpu.idleRatio, decimals: 1)
        loadVal.stringValue = String(format: "%.2f · %.2f · %.2f", cpu.load1, cpu.load5, cpu.load15)

        if cpu.clusters.count >= 2 {
            if cpu.clusters.count == 2 && cpu.clusters[0].shortLabel == "E" && cpu.clusters[1].shortLabel == "P" {
                epKeyLabel.stringValue = "\(L("cpu.eCores")) / \(L("cpu.pCores"))"
            } else {
                epKeyLabel.stringValue = cpu.clusters.map { Self.localizedShortClusterName($0) }.joined(separator: " / ")
            }
            epVal.stringValue = cpu.clusters.map { HIGTheme.formatPercent($0.averageRatio) }.joined(separator: " / ")
            epVal.superview?.isHidden = false
        } else if let e = cpu.eCoreAverage, let p = cpu.pCoreAverage {
            epKeyLabel.stringValue = "\(L("cpu.eCores")) / \(L("cpu.pCores"))"
            epVal.stringValue = "\(HIGTheme.formatPercent(e)) / \(HIGTheme.formatPercent(p))"
            epVal.superview?.isHidden = false
        } else {
            epVal.superview?.isHidden = true
        }
        if let f = cpu.frequencyMHz {
            freqVal.stringValue = HIGTheme.formatFrequency(f)
            freqVal.superview?.isHidden = false
        } else {
            freqVal.superview?.isHidden = true
        }
        if let t = cpu.temperatureC {
            tempVal.stringValue = HIGTheme.formatTemp(t)
            tempVal.textColor = HIGTheme.temperatureColor(t)
            tempVal.superview?.isHidden = false
        } else {
            tempVal.superview?.isHidden = true
        }
        if let w = cpu.powerWatts {
            powerVal.stringValue = HIGTheme.formatWatts(w)
            powerVal.superview?.isHidden = false
        } else {
            powerVal.superview?.isHidden = true
        }
        if let pw = cpu.packagePowerWatts {
            pkgPowerVal.stringValue = HIGTheme.formatWatts(pw)
            pkgPowerVal.superview?.isHidden = false
        } else {
            pkgPowerVal.superview?.isHidden = true
        }
        if let sw = cpu.systemPowerWatts, cpu.packagePowerWatts == nil {
            sysPowerVal.stringValue = HIGTheme.formatWatts(sw)
            sysPowerVal.superview?.isHidden = false
        } else {
            sysPowerVal.superview?.isHidden = true
        }
        uptimeVal.stringValue = HIGTheme.formatUptime(cpu.uptimeSeconds)

        let mc = config.module(.cpu)
        let hideProcs = isSectionHidden("processes", config: config) || mc.topProcessCount <= 0
        processesCard.isHidden = hideProcs
        if !hideProcs {
            processesCard.update(entries: cpu.topProcesses, limit: mc.topProcessCount)
        }
    }
}

// MARK: - 2. GPU Popover

private final class GPUPopoverContentView: BaseModulePopoverView {
    private let heroLabel = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(28, weight: .semibold))
    private let gpuNameLabel = HIGTheme.makeLabel("", font: HIGTheme.captionFont(11), color: .secondaryLabelColor)
    private let chartCard = PopoverChartCard(
        module: .gpu,
        primaryMetric: "util",
        unit: "%",
        mode: .line,
        primaryColor: .systemPurple,
        liveMaxScale: 1.0,
        historyMaxScale: 100.0
    )
    private let renderVal = HIGTheme.makeLabel("--")
    private let tilerVal = HIGTheme.makeLabel("--")
    private let memVal = HIGTheme.makeLabel("--")
    private let memAllocVal = HIGTheme.makeLabel("--")
    private let tempVal = HIGTheme.makeLabel("--")
    private let freqVal = HIGTheme.makeLabel("--")
    private let powerVal = HIGTheme.makeLabel("--")
    private let aneVal = HIGTheme.makeLabel("--")
    private let dramVal = HIGTheme.makeLabel("--")
    private let pkgVal = HIGTheme.makeLabel("--")
    private let processesCard = TopProcessesCard(mode: .gpu)

    init(actions: StatUIActions) {
        super.init(module: .gpu, actions: actions)

        let hero = NSStackView(views: [heroLabel, HIGTheme.makeFlexibleSpacer(), gpuNameLabel])
        hero.translatesAutoresizingMaskIntoConstraints = false
        hero.alignment = .lastBaseline
        addArrangedFullWidth(hero)

        chartCard.onRangeChanged = { [weak self] in self?.onRequestResize?() }
        addArrangedFullWidth(chartCard)

        let stats = makeCardStack(spacing: 4, padding: 8)
        for row in [
            makeKeyValueRow(key: L("gpu.render"), valueLabel: renderVal),
            makeKeyValueRow(key: L("gpu.tiler"), valueLabel: tilerVal),
            makeKeyValueRow(key: L("gpu.memoryUsed"), valueLabel: memVal),
            makeKeyValueRow(key: L("gpu.memoryAllocated"), valueLabel: memAllocVal),
            makeKeyValueRow(key: L("gpu.temperature"), valueLabel: tempVal),
            makeKeyValueRow(key: L("gpu.frequency"), valueLabel: freqVal),
            makeKeyValueRow(key: L("gpu.power"), valueLabel: powerVal),
            makeKeyValueRow(key: L("gpu.anePower"), valueLabel: aneVal),
            makeKeyValueRow(key: L("gpu.dramPower"), valueLabel: dramVal),
            makeKeyValueRow(key: L("cpu.packagePower"), valueLabel: pkgVal),
        ] {
            stats.stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stats.stack.widthAnchor).isActive = true
        }
        addArrangedFullWidth(stats.card)
        addArrangedFullWidth(processesCard)
        attachShortcutsFooter()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        super.update(snapshot: snapshot, store: store, config: config)
        guard let gpu = snapshot.gpu else {
            gpuNameLabel.stringValue = L("popover.noData")
            return
        }
        heroLabel.stringValue = HIGTheme.formatPercent(gpu.utilizationRatio, decimals: 1)
        if let c = gpu.coreCount, c > 0 {
            gpuNameLabel.stringValue = "\(gpu.name) · \(c) \(L("cpu.coresUnit"))"
        } else {
            gpuNameLabel.stringValue = gpu.name
        }
        chartCard.updateLive(primary: TelemetrySeriesHelper.firstSeries(in: store, keys: ["gpu.utilization", "gpu.util", "gpu"], fallback: Float(gpu.utilizationRatio)))
        renderVal.stringValue = HIGTheme.formatPercent(gpu.renderRatio, decimals: 1)
        tilerVal.stringValue = HIGTheme.formatPercent(gpu.tilerRatio, decimals: 1)
        if gpu.memoryUsedBytes > 0 {
            memVal.stringValue = HIGTheme.formatBytes(gpu.memoryUsedBytes)
            memVal.superview?.isHidden = false
        } else {
            memVal.superview?.isHidden = true
        }
        if gpu.memoryTotalBytes > 0 {
            memAllocVal.stringValue = HIGTheme.formatBytes(gpu.memoryTotalBytes)
            memAllocVal.superview?.isHidden = false
        } else {
            memAllocVal.superview?.isHidden = true
        }
        if let t = gpu.temperatureC {
            tempVal.stringValue = HIGTheme.formatTemp(t)
            tempVal.textColor = HIGTheme.temperatureColor(t)
            tempVal.superview?.isHidden = false
        } else {
            tempVal.superview?.isHidden = true
        }
        if let f = gpu.frequencyMHz {
            freqVal.stringValue = HIGTheme.formatFrequency(f)
            freqVal.superview?.isHidden = false
        } else {
            freqVal.superview?.isHidden = true
        }
        if let p = gpu.powerWatts {
            powerVal.stringValue = HIGTheme.formatWatts(p)
            powerVal.superview?.isHidden = false
        } else {
            powerVal.superview?.isHidden = true
        }
        if let a = gpu.anePowerWatts {
            aneVal.stringValue = HIGTheme.formatWatts(a)
            aneVal.superview?.isHidden = false
        } else {
            aneVal.superview?.isHidden = true
        }
        if let d = gpu.dramPowerWatts {
            dramVal.stringValue = HIGTheme.formatWatts(d)
            dramVal.superview?.isHidden = false
        } else {
            dramVal.superview?.isHidden = true
        }
        if let pk = gpu.packagePowerWatts {
            pkgVal.stringValue = HIGTheme.formatWatts(pk)
            pkgVal.superview?.isHidden = false
        } else {
            pkgVal.superview?.isHidden = true
        }

        let mc = config.module(.gpu)
        let hideProcs = isSectionHidden("processes", config: config) || mc.topProcessCount <= 0
        processesCard.isHidden = hideProcs
        if !hideProcs {
            processesCard.update(entries: gpu.topProcesses, limit: mc.topProcessCount)
        }
    }
}

// MARK: - 3. RAM Popover

private final class RAMPopoverContentView: BaseModulePopoverView {
    private let donut = SparklineView()
    private let pressureBadge = HIGTheme.makeLabel("--", font: HIGTheme.captionFont(11, weight: .semibold))
    private let usedSummary = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(12, weight: .medium))
    private let appVal = HIGTheme.makeLabel("--")
    private let wiredVal = HIGTheme.makeLabel("--")
    private let compressedVal = HIGTheme.makeLabel("--")
    private let cacheVal = HIGTheme.makeLabel("--")
    private let activeVal = HIGTheme.makeLabel("--")
    private let inactiveVal = HIGTheme.makeLabel("--")
    private let purgeableVal = HIGTheme.makeLabel("--")
    private let freeVal = HIGTheme.makeLabel("--")
    private let swapVal = HIGTheme.makeLabel("--")
    private let pagingVal = HIGTheme.makeLabel("--")
    private let historyCard = PopoverChartCard(
        module: .ram,
        primaryMetric: "used",
        unit: "%",
        mode: .line,
        primaryColor: .systemTeal,
        liveMaxScale: 1.0,
        historyMaxScale: 100.0,
        liveHeight: 46,
        historyHeight: 74
    )
    private let processesCard = TopProcessesCard(mode: .ram)

    init(actions: StatUIActions) {
        super.init(module: .ram, actions: actions)

        donut.mode = .pie
        NSLayoutConstraint.activate([
            donut.widthAnchor.constraint(equalToConstant: 88),
            donut.heightAnchor.constraint(equalToConstant: 88),
        ])

        let summaryCol = NSStackView(views: [
            usedSummary,
            makeKeyValueRow(key: L("ram.pressure"), valueLabel: pressureBadge),
        ])
        summaryCol.translatesAutoresizingMaskIntoConstraints = false
        summaryCol.orientation = .vertical
        summaryCol.alignment = .leading
        summaryCol.spacing = 6

        let topCard = makeCardStack(spacing: 6, padding: 10)
        let topRow = NSStackView(views: [donut, summaryCol])
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 14
        topCard.stack.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: topCard.stack.widthAnchor).isActive = true
        summaryCol.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        addArrangedFullWidth(topCard.card)

        historyCard.onRangeChanged = { [weak self] in self?.onRequestResize?() }
        addArrangedFullWidth(historyCard)

        let stats = makeCardStack(spacing: 4, padding: 8)
        for row in [
            makeColorKeyValueRow(color: .systemBlue, key: L("ram.app"), valueLabel: appVal),
            makeColorKeyValueRow(color: .systemOrange, key: L("ram.wired"), valueLabel: wiredVal),
            makeColorKeyValueRow(color: .systemPurple, key: L("ram.compressed"), valueLabel: compressedVal),
            makeColorKeyValueRow(color: .systemTeal, key: L("ram.cache"), valueLabel: cacheVal),
            makeColorKeyValueRow(color: .quaternaryLabelColor, key: L("ram.free"), valueLabel: freeVal),
            makeKeyValueRow(key: L("ram.active"), valueLabel: activeVal),
            makeKeyValueRow(key: L("ram.inactive"), valueLabel: inactiveVal),
            makeKeyValueRow(key: L("ram.purgeable"), valueLabel: purgeableVal),
            makeKeyValueRow(key: L("ram.swap"), valueLabel: swapVal),
            makeKeyValueRow(key: L("ram.paging"), valueLabel: pagingVal),
        ] {
            stats.stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stats.stack.widthAnchor).isActive = true
        }
        addArrangedFullWidth(stats.card)
        addArrangedFullWidth(processesCard)
        attachShortcutsFooter()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        super.update(snapshot: snapshot, store: store, config: config)
        guard let ram = snapshot.ram else { return }
        let total = Double(max(1, ram.totalBytes))
        donut.pieSlices = [
            .init(value: Double(ram.appBytes) / total, color: .systemBlue),
            .init(value: Double(ram.wiredBytes) / total, color: .systemOrange),
            .init(value: Double(ram.compressedBytes) / total, color: .systemPurple),
            .init(value: Double(ram.cacheBytes) / total, color: .systemTeal),
        ]
        donut.centerText = HIGTheme.formatPercent(ram.usedRatio)
        usedSummary.stringValue = "\(HIGTheme.formatBytes(ram.usedBytes)) / \(HIGTheme.formatBytes(ram.totalBytes))"
        let pText = L("ram.pressure.\(ram.pressureLevel.rawValue)")
        if let pct = ram.pressurePercent {
            pressureBadge.stringValue = "\(pText) · \(pct)%"
        } else {
            pressureBadge.stringValue = pText
        }
        pressureBadge.textColor = HIGTheme.pressureColor(ram.pressureLevel)

        appVal.stringValue = HIGTheme.formatBytes(ram.appBytes)
        wiredVal.stringValue = HIGTheme.formatBytes(ram.wiredBytes)
        compressedVal.stringValue = HIGTheme.formatBytes(ram.compressedBytes)
        cacheVal.stringValue = HIGTheme.formatBytes(ram.cacheBytes)
        activeVal.stringValue = HIGTheme.formatBytes(ram.activeBytes)
        inactiveVal.stringValue = HIGTheme.formatBytes(ram.inactiveBytes)
        purgeableVal.stringValue = HIGTheme.formatBytes(ram.purgeableBytes)
        freeVal.stringValue = HIGTheme.formatBytes(ram.freeBytes)
        swapVal.stringValue = ram.swapTotalBytes > 0
            ? "\(HIGTheme.formatBytes(ram.swapUsedBytes)) / \(HIGTheme.formatBytes(ram.swapTotalBytes))"
            : HIGTheme.formatBytes(ram.swapUsedBytes)
        if ram.pageIns > 0 || ram.pageOuts > 0 {
            pagingVal.stringValue = "\(ram.pageIns) / \(ram.pageOuts)"
            pagingVal.superview?.isHidden = false
        } else {
            pagingVal.superview?.isHidden = true
        }

        let hideHistory = isSectionHidden("history", config: config)
        historyCard.isHidden = hideHistory
        if !hideHistory {
            historyCard.updateLive(primary: TelemetrySeriesHelper.firstSeries(in: store, keys: ["ram.used", "ram"], fallback: Float(ram.usedRatio)))
        }

        let mc = config.module(.ram)
        let hideProcs = isSectionHidden("processes", config: config) || mc.topProcessCount <= 0
        processesCard.isHidden = hideProcs
        if !hideProcs {
            processesCard.update(entries: ram.topProcesses, limit: mc.topProcessCount)
        }
    }
}

// MARK: - 4. Disk Popover

private final class DiskPopoverContentView: BaseModulePopoverView {
    private let readVal = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(13, weight: .semibold), color: .systemBlue)
    private let writeVal = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(13, weight: .semibold), color: .systemOrange)
    private let readSub = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(9.5), color: .tertiaryLabelColor)
    private let writeSub = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(9.5), color: .tertiaryLabelColor)
    private let ioChartCard = PopoverChartCard(
        module: .disk,
        primaryMetric: "read",
        secondaryMetric: "write",
        unit: "B/s",
        mode: .dualLine,
        primaryColor: .systemBlue,
        secondaryColor: .systemOrange,
        liveMaxScale: nil,
        historyMaxScale: nil,
        liveHeight: 52,
        historyHeight: 70
    )
    private let volumesStack = NSStackView()
    private var volumeRowViews: [String: DiskVolumeRow] = [:]
    private var renderedVolumeIDs: [String] = []
    private var expandedVolumeIDs: Set<String> = []
    private var didSeedVolumeExpansion = false
    private let smartCard: NSView
    private let smartToggleButton = NSButton()
    private let smartDetailsStack = NSStackView()
    private var smartExpanded = true
    private var didSeedSmartExpansion = false
    private let smartTempVal = HIGTheme.makeLabel("--")
    private let smartHealthVal = HIGTheme.makeLabel("--")
    private let smartCyclesVal = HIGTheme.makeLabel("--")
    private let smartHoursVal = HIGTheme.makeLabel("--")
    private let smartSpareVal = HIGTheme.makeLabel("--")
    private let smartReadVal = HIGTheme.makeLabel("--")
    private let smartWrittenVal = HIGTheme.makeLabel("--")
    private let processesCard = TopProcessesCard(mode: .disk)

    private final class DiskVolumeRow {
        let id: String
        let container = NSStackView()
        let toggleButton = NSButton()
        let bar = MetricBarView()
        let rightLabel = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(10.5), color: .secondaryLabelColor, alignment: .right)
        let detailsStack = NSStackView()
        let metaLabel = HIGTheme.makeLabel("", font: HIGTheme.captionFont(9.5), color: .tertiaryLabelColor)
        let ioLabel = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(9.5), color: .secondaryLabelColor)

        init(id: String, name: String, onToggle: @escaping () -> Void) {
            self.id = id
            container.translatesAutoresizingMaskIntoConstraints = false
            container.orientation = .vertical
            container.alignment = .leading
            container.spacing = 3

            toggleButton.translatesAutoresizingMaskIntoConstraints = false
            toggleButton.isBordered = false
            toggleButton.imagePosition = .imageLeading
            toggleButton.font = HIGTheme.captionFont(11.5, weight: .medium)
            toggleButton.title = name
            toggleButton.alignment = .left
            toggleButton.contentTintColor = .labelColor
            toggleButton.lineBreakMode = .byTruncatingTail
            toggleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let box = VolumeToggleBox(onToggle)
            objc_setAssociatedObject(toggleButton, &volumeToggleAssocKey, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            toggleButton.target = box
            toggleButton.action = #selector(VolumeToggleBox.invoke)

            rightLabel.setContentHuggingPriority(.required, for: .horizontal)
            rightLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            let header = NSStackView(views: [toggleButton, HIGTheme.makeFlexibleSpacer(), rightLabel])
            header.translatesAutoresizingMaskIntoConstraints = false
            header.orientation = .horizontal
            header.alignment = .centerY
            header.spacing = 4
            container.addArrangedSubview(header)
            header.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

            container.addArrangedSubview(bar)
            bar.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

            detailsStack.translatesAutoresizingMaskIntoConstraints = false
            detailsStack.orientation = .vertical
            detailsStack.alignment = .leading
            detailsStack.spacing = 1
            metaLabel.maximumNumberOfLines = 2
            metaLabel.lineBreakMode = .byWordWrapping
            detailsStack.addArrangedSubview(metaLabel)
            detailsStack.addArrangedSubview(ioLabel)
            ioLabel.isHidden = true
            container.addArrangedSubview(detailsStack)
            detailsStack.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
        }

        func apply(volume vol: VolumeMetrics, expanded: Bool) {
            let name = vol.isExternal ? "\(vol.name) (\(L("disk.external")))" : vol.name
            toggleButton.title = name
            let chevron = expanded ? "chevron.down" : "chevron.right"
            toggleButton.image = HIGTheme.symbol(chevron, size: 9, weight: .semibold, color: .secondaryLabelColor)

            var rightText = "\(HIGTheme.formatBytes(vol.usedBytes)) / \(HIGTheme.formatBytes(vol.totalBytes))"
            if let smart = vol.smartTemperatureC {
                rightText += " · \(HIGTheme.formatTemp(smart))"
            }
            rightLabel.stringValue = rightText
            bar.ratio = vol.usedRatio
            bar.fillColor = HIGTheme.utilizationColor(vol.usedRatio)

            var metaParts: [String] = []
            if let fs = vol.fileSystem, !fs.isEmpty { metaParts.append(fs) }
            if let conn = vol.connectionType, !conn.isEmpty { metaParts.append(conn) }
            if let model = vol.deviceModel, !model.isEmpty { metaParts.append(model) }
            metaParts.append("\(L("disk.free")): \(HIGTheme.formatBytes(vol.freeBytes))")
            if vol.mountPoint != "/" {
                metaParts.append("\(L("disk.mountPoint")): \(vol.mountPoint)")
            }
            metaLabel.stringValue = metaParts.joined(separator: " · ")

            if let r = vol.readBytesPerSec, let w = vol.writeBytesPerSec {
                ioLabel.stringValue = "\(L("disk.read")): \(HIGTheme.formatBytesPerSec(r, compact: true)) · \(L("disk.write")): \(HIGTheme.formatBytesPerSec(w, compact: true))"
                ioLabel.isHidden = false
            } else {
                ioLabel.isHidden = true
            }
            detailsStack.isHidden = !expanded
        }
    }

    init(actions: StatUIActions) {
        let sCard = HIGTheme.makeCardView(cornerRadius: 9)
        self.smartCard = sCard
        super.init(module: .disk, actions: actions)

        let ioRow = NSStackView(views: [
            makeIOReadout(title: L("disk.read"), label: readVal, sub: readSub, align: .leading),
            HIGTheme.makeFlexibleSpacer(),
            makeIOReadout(title: L("disk.write"), label: writeVal, sub: writeSub, align: .trailing),
        ])
        ioRow.translatesAutoresizingMaskIntoConstraints = false
        addArrangedFullWidth(ioRow)

        ioChartCard.onRangeChanged = { [weak self] in self?.onRequestResize?() }
        addArrangedFullWidth(ioChartCard)

        let volCard = makeCardStack(spacing: 6, padding: 8)
        volCard.stack.addArrangedSubview(makeSectionHeader(L("disk.volumes")))
        volumesStack.translatesAutoresizingMaskIntoConstraints = false
        volumesStack.orientation = .vertical
        volumesStack.alignment = .leading
        volumesStack.spacing = 6
        volCard.stack.addArrangedSubview(volumesStack)
        volumesStack.widthAnchor.constraint(equalTo: volCard.stack.widthAnchor).isActive = true
        addArrangedFullWidth(volCard.card)

        let sInner = NSStackView()
        sInner.translatesAutoresizingMaskIntoConstraints = false
        sInner.orientation = .vertical
        sInner.alignment = .leading
        sInner.spacing = 4
        smartToggleButton.translatesAutoresizingMaskIntoConstraints = false
        smartToggleButton.isBordered = false
        smartToggleButton.imagePosition = .imageTrailing
        smartToggleButton.font = HIGTheme.captionFont(10, weight: .semibold)
        smartToggleButton.contentTintColor = .secondaryLabelColor
        smartToggleButton.title = L("disk.details")
        smartToggleButton.image = HIGTheme.symbol("chevron.down", size: 9, weight: .semibold, color: .secondaryLabelColor)
        smartToggleButton.target = self
        smartToggleButton.action = #selector(toggleSmartDetails)
        let smartHdr = NSStackView(views: [makeSectionHeader("SMART"), HIGTheme.makeFlexibleSpacer(), smartToggleButton])
        smartHdr.translatesAutoresizingMaskIntoConstraints = false
        smartHdr.alignment = .centerY
        sInner.addArrangedSubview(smartHdr)
        smartHdr.widthAnchor.constraint(equalTo: sInner.widthAnchor).isActive = true

        smartDetailsStack.translatesAutoresizingMaskIntoConstraints = false
        smartDetailsStack.orientation = .vertical
        smartDetailsStack.alignment = .leading
        smartDetailsStack.spacing = 4
        for row in [
            makeKeyValueRow(key: L("disk.smartTemp"), valueLabel: smartTempVal),
            makeKeyValueRow(key: L("disk.health"), valueLabel: smartHealthVal),
            makeKeyValueRow(key: L("disk.powerCycles"), valueLabel: smartCyclesVal),
            makeKeyValueRow(key: L("disk.powerOnHours"), valueLabel: smartHoursVal),
            makeKeyValueRow(key: L("disk.availableSpare"), valueLabel: smartSpareVal),
            makeKeyValueRow(key: L("disk.smartRead"), valueLabel: smartReadVal),
            makeKeyValueRow(key: L("disk.smartWritten"), valueLabel: smartWrittenVal),
        ] {
            smartDetailsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: smartDetailsStack.widthAnchor).isActive = true
        }
        sInner.addArrangedSubview(smartDetailsStack)
        smartDetailsStack.widthAnchor.constraint(equalTo: sInner.widthAnchor).isActive = true

        smartCard.addSubview(sInner)
        NSLayoutConstraint.activate([
            sInner.topAnchor.constraint(equalTo: smartCard.topAnchor, constant: 8),
            sInner.bottomAnchor.constraint(equalTo: smartCard.bottomAnchor, constant: -8),
            sInner.leadingAnchor.constraint(equalTo: smartCard.leadingAnchor, constant: 8),
            sInner.trailingAnchor.constraint(equalTo: smartCard.trailingAnchor, constant: -8),
        ])
        addArrangedFullWidth(smartCard)

        addArrangedFullWidth(processesCard)
        attachShortcutsFooter()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggleSmartDetails() {
        smartExpanded.toggle()
        applySmartExpandedState()
        onRequestResize?()
    }

    private func applySmartExpandedState() {
        smartDetailsStack.isHidden = !smartExpanded
        let chevron = smartExpanded ? "chevron.down" : "chevron.right"
        smartToggleButton.image = HIGTheme.symbol(chevron, size: 9, weight: .semibold, color: .secondaryLabelColor)
        smartToggleButton.title = smartExpanded ? L("disk.details") : L("disk.details")
    }

    private func makeIOReadout(title: String, label: NSTextField, sub: NSTextField, align: NSLayoutConstraint.Attribute) -> NSStackView {
        let s = NSStackView(views: [HIGTheme.makeLabel(title, font: HIGTheme.captionFont(10.5), color: .secondaryLabelColor), label, sub])
        s.orientation = .vertical
        s.alignment = align
        s.spacing = 1
        return s
    }

    override func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        super.update(snapshot: snapshot, store: store, config: config)
        guard let disk = snapshot.disk else { return }

        readVal.stringValue = HIGTheme.formatBytesPerSec(disk.readBytesPerSec)
        writeVal.stringValue = HIGTheme.formatBytesPerSec(disk.writeBytesPerSec)
        let rTotal = HIGTheme.formatBytes(disk.totalReadBytes)
        let wTotal = HIGTheme.formatBytes(disk.totalWriteBytes)
        readSub.stringValue = "\(L("disk.total")): \(rTotal)" + (disk.readIOPS >= 1 ? " · \(Int(disk.readIOPS)) IOPS" : "")
        writeSub.stringValue = "\(L("disk.total")): \(wTotal)" + (disk.writeIOPS >= 1 ? " · \(Int(disk.writeIOPS)) IOPS" : "")
        ioChartCard.updateLive(
            primary: TelemetrySeriesHelper.firstSeries(in: store, keys: ["disk.read"], fallback: Float(disk.readBytesPerSec)),
            secondary: TelemetrySeriesHelper.firstSeries(in: store, keys: ["disk.write"], fallback: Float(disk.writeBytesPerSec))
        )

        let shownVolumes = Array(disk.volumes.prefix(8))
        if !didSeedVolumeExpansion && !shownVolumes.isEmpty {
            didSeedVolumeExpansion = true
            if let rootVol = shownVolumes.first(where: { $0.mountPoint == "/" }) ?? shownVolumes.first {
                expandedVolumeIDs.insert(rootVol.id)
            }
        }
        if !didSeedSmartExpansion && !shownVolumes.isEmpty {
            didSeedSmartExpansion = true
            smartExpanded = (shownVolumes.count <= 1)
            applySmartExpandedState()
        }

        let currentIDs = shownVolumes.map(\.id)
        if currentIDs != renderedVolumeIDs {
            renderedVolumeIDs = currentIDs
            volumeRowViews.removeAll()
            for v in volumesStack.arrangedSubviews {
                volumesStack.removeArrangedSubview(v)
                v.removeFromSuperview()
            }
            for vol in shownVolumes {
                let volID = vol.id
                let row = DiskVolumeRow(id: volID, name: vol.name) { [weak self] in
                    guard let self else { return }
                    if self.expandedVolumeIDs.contains(volID) {
                        self.expandedVolumeIDs.remove(volID)
                    } else {
                        self.expandedVolumeIDs.insert(volID)
                    }
                    if let latest = TelemetrySnapshotStore.shared.snapshot.disk?.volumes.first(where: { $0.id == volID }) {
                        self.volumeRowViews[volID]?.apply(volume: latest, expanded: self.expandedVolumeIDs.contains(volID))
                    }
                    self.onRequestResize?()
                }
                volumeRowViews[volID] = row
                volumesStack.addArrangedSubview(row.container)
                row.container.widthAnchor.constraint(equalTo: volumesStack.widthAnchor).isActive = true
            }
        }
        for vol in shownVolumes {
            volumeRowViews[vol.id]?.apply(volume: vol, expanded: expandedVolumeIDs.contains(vol.id))
        }

        let firstTemp = disk.smartTemperatures.values.first
        let hasSMART = (firstTemp != nil || disk.smartHealthPercent != nil || disk.smartPowerCycles != nil || disk.smartPowerOnHours != nil || disk.smartAvailableSparePercent != nil || disk.smartTotalReadBytes != nil || disk.smartTotalWrittenBytes != nil)
        smartCard.isHidden = !hasSMART
        if hasSMART {
            if let t = firstTemp {
                smartTempVal.stringValue = HIGTheme.formatTemp(t)
                smartTempVal.textColor = HIGTheme.temperatureColor(t)
                smartTempVal.superview?.isHidden = false
            } else {
                smartTempVal.superview?.isHidden = true
            }
            if let h = disk.smartHealthPercent {
                smartHealthVal.stringValue = "\(h)%"
                smartHealthVal.textColor = h >= 80 ? .systemGreen : (h >= 50 ? .systemOrange : .systemRed)
                smartHealthVal.superview?.isHidden = false
            } else {
                smartHealthVal.superview?.isHidden = true
            }
            if let pc = disk.smartPowerCycles {
                smartCyclesVal.stringValue = "\(pc)"
                smartCyclesVal.superview?.isHidden = false
            } else {
                smartCyclesVal.superview?.isHidden = true
            }
            if let poh = disk.smartPowerOnHours {
                smartHoursVal.stringValue = "\(poh) h"
                smartHoursVal.superview?.isHidden = false
            } else {
                smartHoursVal.superview?.isHidden = true
            }
            if let sp = disk.smartAvailableSparePercent {
                smartSpareVal.stringValue = "\(sp)%"
                smartSpareVal.superview?.isHidden = false
            } else {
                smartSpareVal.superview?.isHidden = true
            }
            if let rb = disk.smartTotalReadBytes {
                smartReadVal.stringValue = HIGTheme.formatBytes(rb)
                smartReadVal.superview?.isHidden = false
            } else {
                smartReadVal.superview?.isHidden = true
            }
            if let wb = disk.smartTotalWrittenBytes {
                smartWrittenVal.stringValue = HIGTheme.formatBytes(wb)
                smartWrittenVal.superview?.isHidden = false
            } else {
                smartWrittenVal.superview?.isHidden = true
            }
        }

        let mc = config.module(.disk)
        let hideProcs = isSectionHidden("processes", config: config) || mc.topProcessCount <= 0
        processesCard.isHidden = hideProcs
        if !hideProcs {
            processesCard.update(entries: disk.topProcesses, limit: mc.topProcessCount)
        }
    }
}

private var volumeToggleAssocKey: UInt8 = 0

private final class VolumeToggleBox: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke() { handler() }
}

// MARK: - 5. Network Popover

private final class NetPopoverContentView: BaseModulePopoverView {
    private let rxLabel = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(14, weight: .semibold), color: .systemGreen)
    private let txLabel = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(14, weight: .semibold), color: .systemBlue)
    private let rxPeakLabel = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(9.5), color: .tertiaryLabelColor)
    private let txPeakLabel = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(9.5), color: .tertiaryLabelColor)
    private let chartCard = PopoverChartCard(
        module: .net,
        primaryMetric: "rx",
        secondaryMetric: "tx",
        unit: "B/s",
        mode: .dualLine,
        primaryColor: .systemGreen,
        secondaryColor: .systemBlue,
        liveMaxScale: nil,
        historyMaxScale: nil,
        liveHeight: 56,
        historyHeight: 72
    )

    // Traffic & Connectivity
    private let totalRxVal = HIGTheme.makeLabel("--")
    private let totalTxVal = HIGTheme.makeLabel("--")
    private let statusVal = HIGTheme.makeLabel("--")
    private let reachVal = HIGTheme.makeLabel("--")
    private let latencyVal = HIGTheme.makeLabel("--")
    private let jitterVal = HIGTheme.makeLabel("--")
    private let resetTrafficButton = NSButton()

    // Interface & Wi-Fi
    private let ifaceVal = HIGTheme.makeLabel("--")
    private let macVal = HIGTheme.makeLabel("--")
    private let ssidVal = HIGTheme.makeLabel("--")
    private let locationPermButton = NSButton()
    private let standardVal = HIGTheme.makeLabel("--")
    private let channelVal = HIGTheme.makeLabel("--")
    private let signalVal = HIGTheme.makeLabel("--")
    private let securityVal = HIGTheme.makeLabel("--")
    private let linkVal = HIGTheme.makeLabel("--")
    private let gatewayVal = HIGTheme.makeLabel("--")
    private let dnsVal = HIGTheme.makeLabel("--")

    // Addresses
    private let ipv4Val = HIGTheme.makeLabel("--")
    private let ipv6Val = HIGTheme.makeLabel("--")
    private let ipv6Block = NSStackView()
    private let publicIPv4Val = HIGTheme.makeLabel("--")
    private let publicIPv6Val = HIGTheme.makeLabel("--")
    private let publicIPv6Block = NSStackView()
    private let copyIPButton = NSButton()
    private let refreshIPButton = NSButton()
    private var currentIPv4: String?
    private var currentIPv6: String?
    private var currentPublicIPv6: String?
    private let netProcessesCard = NetTopProcessesCard()

    init(actions: StatUIActions) {
        super.init(module: .net, actions: actions)

        let rxCol = NSStackView(views: [HIGTheme.makeLabel("↓ " + L("net.download"), font: HIGTheme.captionFont(10.5), color: .secondaryLabelColor), rxLabel, rxPeakLabel])
        rxCol.orientation = .vertical
        rxCol.alignment = .leading
        rxCol.spacing = 1
        let txCol = NSStackView(views: [HIGTheme.makeLabel("↑ " + L("net.upload"), font: HIGTheme.captionFont(10.5), color: .secondaryLabelColor), txLabel, txPeakLabel])
        txCol.orientation = .vertical
        txCol.alignment = .trailing
        txCol.spacing = 1
        let speedRow = NSStackView(views: [rxCol, HIGTheme.makeFlexibleSpacer(), txCol])
        speedRow.translatesAutoresizingMaskIntoConstraints = false
        addArrangedFullWidth(speedRow)

        chartCard.onRangeChanged = { [weak self] in self?.onRequestResize?() }
        addArrangedFullWidth(chartCard)

        // Card 1: Traffic & Connectivity
        let connCard = makeCardStack(spacing: 4, padding: 8)
        resetTrafficButton.translatesAutoresizingMaskIntoConstraints = false
        resetTrafficButton.isBordered = false
        resetTrafficButton.image = HIGTheme.symbol("arrow.counterclockwise", size: 10.5, weight: .medium, color: .secondaryLabelColor)
        resetTrafficButton.toolTip = L("net.resetTraffic")
        resetTrafficButton.target = self
        resetTrafficButton.action = #selector(resetTraffic)
        resetTrafficButton.setAccessibilityLabel(L("net.resetTraffic"))
        let connHdr = NSStackView(views: [makeSectionHeader(L("net.connectivity")), HIGTheme.makeFlexibleSpacer(), resetTrafficButton])
        connHdr.translatesAutoresizingMaskIntoConstraints = false
        connCard.stack.addArrangedSubview(connHdr)
        connHdr.widthAnchor.constraint(equalTo: connCard.stack.widthAnchor).isActive = true
        for row in [
            makeColorKeyValueRow(color: .systemGreen, key: L("net.totalRx"), valueLabel: totalRxVal),
            makeColorKeyValueRow(color: .systemBlue, key: L("net.totalTx"), valueLabel: totalTxVal),
            makeKeyValueRow(key: L("net.status"), valueLabel: statusVal),
            makeKeyValueRow(key: L("net.internet"), valueLabel: reachVal),
            makeKeyValueRow(key: L("net.latency"), valueLabel: latencyVal),
            makeKeyValueRow(key: L("net.jitter"), valueLabel: jitterVal),
        ] {
            connCard.stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: connCard.stack.widthAnchor).isActive = true
        }
        addArrangedFullWidth(connCard.card)

        // Card 2: Interface & Wi-Fi
        let ifaceCard = makeCardStack(spacing: 4, padding: 8)
        ifaceCard.stack.addArrangedSubview(makeSectionHeader(L("net.interface")))
        dnsVal.maximumNumberOfLines = 3
        dnsVal.lineBreakMode = .byWordWrapping
        for row in [
            makeKeyValueRow(key: L("net.interface"), valueLabel: ifaceVal),
            makeKeyValueRow(key: L("net.mac"), valueLabel: macVal),
            makeKeyValueRow(key: L("net.ssid"), valueLabel: ssidVal),
            makeKeyValueRow(key: L("net.standard"), valueLabel: standardVal),
            makeKeyValueRow(key: L("net.channel"), valueLabel: channelVal),
            makeKeyValueRow(key: L("net.signal"), valueLabel: signalVal),
            makeKeyValueRow(key: L("net.security"), valueLabel: securityVal),
            makeKeyValueRow(key: L("net.linkSpeed"), valueLabel: linkVal),
            makeKeyValueRow(key: L("net.gateway"), valueLabel: gatewayVal),
            makeKeyValueRow(key: L("net.dns"), valueLabel: dnsVal),
        ] {
            ifaceCard.stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: ifaceCard.stack.widthAnchor).isActive = true
        }
        locationPermButton.translatesAutoresizingMaskIntoConstraints = false
        locationPermButton.title = L("net.locationPermission")
        locationPermButton.bezelStyle = .inline
        locationPermButton.controlSize = .small
        locationPermButton.target = self
        locationPermButton.action = #selector(openLocationSettings)
        locationPermButton.isHidden = true
        ifaceCard.stack.addArrangedSubview(locationPermButton)
        addArrangedFullWidth(ifaceCard.card)

        // Card 3: Addresses
        let addrCard = makeCardStack(spacing: 4, padding: 8)
        refreshIPButton.translatesAutoresizingMaskIntoConstraints = false
        refreshIPButton.isBordered = false
        refreshIPButton.image = HIGTheme.symbol("arrow.clockwise", size: 10.5, weight: .medium, color: .secondaryLabelColor)
        refreshIPButton.toolTip = L("net.refreshPublicIP")
        refreshIPButton.target = self
        refreshIPButton.action = #selector(refreshPublicIP)
        refreshIPButton.setAccessibilityLabel(L("net.refreshPublicIP"))
        let addrHdr = NSStackView(views: [makeSectionHeader(L("net.addresses")), HIGTheme.makeFlexibleSpacer(), refreshIPButton])
        addrHdr.translatesAutoresizingMaskIntoConstraints = false
        addrCard.stack.addArrangedSubview(addrHdr)
        addrHdr.widthAnchor.constraint(equalTo: addrCard.stack.widthAnchor).isActive = true
        ipv4Val.isSelectable = true
        publicIPv4Val.isSelectable = true
        let ipv4Row = makeKeyValueRow(key: L("net.ipv4"), valueLabel: ipv4Val)
        addrCard.stack.addArrangedSubview(ipv4Row)
        ipv4Row.widthAnchor.constraint(equalTo: addrCard.stack.widthAnchor).isActive = true

        configureMultilineIPv6Block(block: ipv6Block, title: L("net.ipv6"), valueLabel: ipv6Val, copyAction: #selector(copyLocalIPv6))
        addrCard.stack.addArrangedSubview(ipv6Block)
        ipv6Block.widthAnchor.constraint(equalTo: addrCard.stack.widthAnchor).isActive = true

        let pubV4Row = makeKeyValueRow(key: L("net.publicIPv4"), valueLabel: publicIPv4Val)
        addrCard.stack.addArrangedSubview(pubV4Row)
        pubV4Row.widthAnchor.constraint(equalTo: addrCard.stack.widthAnchor).isActive = true

        configureMultilineIPv6Block(block: publicIPv6Block, title: L("net.publicIPv6"), valueLabel: publicIPv6Val, copyAction: #selector(copyPublicIPv6))
        addrCard.stack.addArrangedSubview(publicIPv6Block)
        publicIPv6Block.widthAnchor.constraint(equalTo: addrCard.stack.widthAnchor).isActive = true
        copyIPButton.translatesAutoresizingMaskIntoConstraints = false
        copyIPButton.title = L("net.copyIP")
        copyIPButton.bezelStyle = .inline
        copyIPButton.controlSize = .small
        copyIPButton.target = self
        copyIPButton.action = #selector(copyIP)
        copyIPButton.setAccessibilityLabel(L("net.copyIP"))
        addrCard.stack.addArrangedSubview(copyIPButton)
        addArrangedFullWidth(addrCard.card)

        addArrangedFullWidth(netProcessesCard)
        attachShortcutsFooter()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func resetTraffic() {
        actions.onResetNetworkTotals?()
    }

    @objc private func refreshPublicIP() {
        publicIPv4Val.stringValue = "…"
        actions.onRefreshPublicIP?()
    }

    @objc private func openLocationSettings() {
        if let req = actions.onRequestLocationPermission {
            req()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    private func configureMultilineIPv6Block(block: NSStackView, title: String, valueLabel: NSTextField, copyAction: Selector) {
        block.translatesAutoresizingMaskIntoConstraints = false
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = 2

        let copyBtn = NSButton()
        copyBtn.translatesAutoresizingMaskIntoConstraints = false
        copyBtn.isBordered = false
        copyBtn.image = HIGTheme.symbol("doc.on.doc", size: 9.5, weight: .regular, color: .secondaryLabelColor)
        copyBtn.toolTip = L("net.copy")
        copyBtn.target = self
        copyBtn.action = copyAction
        copyBtn.setAccessibilityLabel("\(L("net.copy")) \(title)")

        let hdr = NSStackView(views: [
            HIGTheme.makeLabel(title, font: HIGTheme.captionFont(11), color: .secondaryLabelColor),
            HIGTheme.makeFlexibleSpacer(),
            copyBtn,
        ])
        hdr.translatesAutoresizingMaskIntoConstraints = false
        hdr.orientation = .horizontal
        hdr.alignment = .centerY
        block.addArrangedSubview(hdr)
        hdr.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true

        valueLabel.font = HIGTheme.monospacedDigits(10.5, weight: .medium)
        valueLabel.alignment = .left
        valueLabel.isSelectable = true
        valueLabel.maximumNumberOfLines = 3
        valueLabel.lineBreakMode = .byCharWrapping
        valueLabel.preferredMaxLayoutWidth = 280
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        block.addArrangedSubview(valueLabel)
        valueLabel.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
    }

    @objc private func copyLocalIPv6() {
        guard let ip = currentIPv6, !ip.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
    }

    @objc private func copyPublicIPv6() {
        guard let ip = currentPublicIPv6, !ip.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
    }

    @objc private func copyIP() {
        guard let ip = currentIPv4, !ip.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
        copyIPButton.title = L("net.copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.copyIPButton.title = L("net.copyIP")
        }
    }

    override func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        super.update(snapshot: snapshot, store: store, config: config)
        guard let net = snapshot.net else { return }
        let useBits = config.module(.net).netUseBits
        let fmt: (Double) -> String = { useBits ? HIGTheme.formatBitsPerSec($0) : HIGTheme.formatBytesPerSec($0) }
        rxLabel.stringValue = fmt(net.rxBytesPerSec)
        txLabel.stringValue = fmt(net.txBytesPerSec)
        rxPeakLabel.stringValue = net.peakRxBytesPerSec > 0 ? "\(L("net.peak")): \(fmt(net.peakRxBytesPerSec))" : ""
        txPeakLabel.stringValue = net.peakTxBytesPerSec > 0 ? "\(L("net.peak")): \(fmt(net.peakTxBytesPerSec))" : ""
        chartCard.updateLive(
            primary: TelemetrySeriesHelper.firstSeries(in: store, keys: ["net.rx"], fallback: Float(net.rxBytesPerSec)),
            secondary: TelemetrySeriesHelper.firstSeries(in: store, keys: ["net.tx"], fallback: Float(net.txBytesPerSec))
        )

        totalRxVal.stringValue = HIGTheme.formatBytes(net.totalRxBytes)
        totalTxVal.stringValue = HIGTheme.formatBytes(net.totalTxBytes)

        var statusText = net.isUp ? L("net.up") : L("net.down")
        if net.vpnActive { statusText += " · \(L("net.vpn"))" }
        statusVal.stringValue = statusText
        statusVal.textColor = net.isUp ? .systemGreen : .systemRed

        if let reach = net.internetReachable {
            reachVal.stringValue = reach ? L("net.reachable") : L("net.unreachable")
            reachVal.textColor = reach ? .systemGreen : .systemRed
            reachVal.superview?.isHidden = false
        } else {
            reachVal.superview?.isHidden = true
        }
        if let lat = net.latencyMs {
            latencyVal.stringValue = String(format: "%.1f ms", lat)
            latencyVal.textColor = lat < 60 ? .systemGreen : (lat < 150 ? .systemOrange : .systemRed)
            latencyVal.superview?.isHidden = false
        } else {
            latencyVal.superview?.isHidden = true
        }
        if let jit = net.jitterMs {
            jitterVal.stringValue = String(format: "%.1f ms", jit)
            jitterVal.superview?.isHidden = false
        } else {
            jitterVal.superview?.isHidden = true
        }

        let namePart = net.displayName.isEmpty ? net.interfaceName : "\(net.displayName) (\(net.interfaceName))"
        if let ct = net.connectionType, !ct.isEmpty, !namePart.localizedCaseInsensitiveContains(ct) {
            ifaceVal.stringValue = "\(ct) · \(namePart)"
        } else {
            ifaceVal.stringValue = namePart
        }
        if let mac = net.macAddress, !mac.isEmpty {
            macVal.stringValue = mac
            macVal.superview?.isHidden = false
        } else {
            macVal.superview?.isHidden = true
        }
        if let ssid = net.ssid, !ssid.isEmpty {
            ssidVal.stringValue = ssid
            ssidVal.superview?.isHidden = false
            locationPermButton.isHidden = true
        } else if net.isWiFi {
            ssidVal.stringValue = L("net.ssidUnavailable")
            ssidVal.superview?.isHidden = false
            locationPermButton.isHidden = false
        } else {
            ssidVal.superview?.isHidden = true
            locationPermButton.isHidden = true
        }
        if let std = net.wifiStandard, !std.isEmpty {
            standardVal.stringValue = std
            standardVal.superview?.isHidden = false
        } else {
            standardVal.superview?.isHidden = true
        }
        if let ch = net.wifiChannel, !ch.isEmpty {
            channelVal.stringValue = ch
            channelVal.superview?.isHidden = false
        } else {
            channelVal.superview?.isHidden = true
        }
        if let rssi = net.wifiRSSI {
            if let noise = net.wifiNoise {
                signalVal.stringValue = "\(rssi) dBm / \(noise) dBm"
            } else {
                signalVal.stringValue = "\(rssi) dBm"
            }
            signalVal.textColor = rssi >= -60 ? .systemGreen : (rssi >= -75 ? .systemOrange : .systemRed)
            signalVal.superview?.isHidden = false
        } else {
            signalVal.superview?.isHidden = true
        }
        if let sec = net.wifiSecurity, !sec.isEmpty {
            securityVal.stringValue = net.wifiCountryCode.map { "\(sec) · \($0)" } ?? sec
            securityVal.superview?.isHidden = false
        } else {
            securityVal.superview?.isHidden = true
        }
        if let ls = net.linkSpeedMbps, ls > 0 {
            linkVal.stringValue = String(format: "%.0f Mbps", ls)
            linkVal.superview?.isHidden = false
        } else {
            linkVal.superview?.isHidden = true
        }
        if let gw = net.gatewayIPv4, !gw.isEmpty {
            gatewayVal.stringValue = gw
            gatewayVal.superview?.isHidden = false
        } else {
            gatewayVal.superview?.isHidden = true
        }
        if !net.dnsServers.isEmpty {
            dnsVal.stringValue = net.dnsServers.joined(separator: "\n")
            dnsVal.superview?.isHidden = false
        } else {
            dnsVal.superview?.isHidden = true
        }

        currentIPv4 = net.localIPv4
        currentIPv6 = net.localIPv6
        currentPublicIPv6 = net.publicIPv6
        ipv4Val.stringValue = net.localIPv4 ?? "--"
        copyIPButton.isHidden = (net.localIPv4?.isEmpty ?? true)
        if let v6 = net.localIPv6, !v6.isEmpty {
            ipv6Val.stringValue = v6
            ipv6Block.isHidden = false
        } else {
            ipv6Block.isHidden = true
        }
        if let pv4 = net.publicIPv4, !pv4.isEmpty {
            publicIPv4Val.stringValue = net.publicIPCountry.map { "\(pv4) (\($0))" } ?? pv4
            publicIPv4Val.superview?.isHidden = false
        } else {
            publicIPv4Val.stringValue = "--"
            publicIPv4Val.superview?.isHidden = false
        }
        if let pv6 = net.publicIPv6, !pv6.isEmpty {
            publicIPv6Val.stringValue = pv6
            publicIPv6Block.isHidden = false
        } else {
            publicIPv6Block.isHidden = true
        }

        let mc = config.module(.net)
        let hideProcs = isSectionHidden("processes", config: config) || mc.topProcessCount <= 0
        netProcessesCard.isHidden = hideProcs
        if !hideProcs {
            netProcessesCard.update(entries: net.topProcesses, limit: mc.topProcessCount, useBits: mc.netUseBits)
        }
    }
}

// MARK: - 6. Battery Popover (Rich Legacy Parity)

private final class BatteryHeroGaugeView: NSView {
    var ratio: Double = 0 { didSet { needsDisplay = true } }
    var isPluggedIn: Bool = false { didSet { needsDisplay = true } }
    var isCharging: Bool = false { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 96),
            heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let bodyRect = CGRect(x: 2, y: 3, width: bounds.width - 10, height: bounds.height - 6)
        let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: 9, cornerHeight: 9, transform: nil)
        cg.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(0.75).cgColor)
        cg.setLineWidth(1.8)
        cg.addPath(bodyPath)
        cg.strokePath()

        let capRect = CGRect(x: bodyRect.maxX + 1.5, y: bounds.midY - 7, width: 4.5, height: 14)
        cg.setFillColor(NSColor.secondaryLabelColor.withAlphaComponent(0.75).cgColor)
        cg.addPath(CGPath(roundedRect: capRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        cg.fillPath()

        let inset = bodyRect.insetBy(dx: 4, dy: 4)
        let fillColor: NSColor
        if isCharging {
            fillColor = .systemGreen
        } else if ratio <= 0.20 {
            fillColor = .systemRed
        } else if ratio <= 0.40 {
            fillColor = .systemOrange
        } else {
            fillColor = .systemGreen
        }
        cg.setFillColor(fillColor.withAlphaComponent(0.18).cgColor)
        cg.addPath(CGPath(roundedRect: inset, cornerWidth: 6, cornerHeight: 6, transform: nil))
        cg.fillPath()

        let w = max(6, inset.width * CGFloat(max(0, min(1, ratio))))
        let fillRect = CGRect(x: inset.minX, y: inset.minY, width: w, height: inset.height)
        cg.setFillColor(fillColor.cgColor)
        cg.addPath(CGPath(roundedRect: fillRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
        cg.fillPath()

        if isPluggedIn {
            let symName = isCharging ? "bolt.fill" : "powerplug.fill"
            if let img = HIGTheme.symbol(symName, size: 17, weight: .bold, color: ratio > 0.55 ? .white : .labelColor) {
                let sz = img.size
                img.draw(in: NSRect(x: bodyRect.midX - sz.width / 2, y: bodyRect.midY - sz.height / 2, width: sz.width, height: sz.height))
            }
        }
    }
}

private final class BatteryPopoverContentView: BaseModulePopoverView {
    private let absentLabel = HIGTheme.makeLabel(L("battery.absent"), font: HIGTheme.bodyFont(12), color: .secondaryLabelColor)
    private let contentStack = NSStackView()
    private let heroGauge = BatteryHeroGaugeView()
    private let pctLabel = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(26, weight: .semibold))
    private let statePill = NSView()
    private let stateLabel = HIGTheme.makeLabel("", font: HIGTheme.captionFont(10.5, weight: .semibold), color: .secondaryLabelColor)
    private let historyCard = PopoverChartCard(
        title: L("battery.history"),
        module: .battery,
        primaryMetric: "charge",
        unit: "%",
        mode: .line,
        primaryColor: .systemGreen,
        liveMaxScale: 1.0,
        historyMaxScale: 100.0,
        liveHeight: 46,
        historyHeight: 74
    )

    private let sourceVal = HIGTheme.makeLabel("--")
    private let timeRowKey = HIGTheme.makeLabel(L("battery.remaining"), font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor)
    private let timeVal = HIGTheme.makeLabel("--")

    private let capCaptionRow = NSStackView()
    private let capValRow = NSStackView()
    private let maxCapLabel = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(11, weight: .medium), color: .secondaryLabelColor)
    private let designCapLabel = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(11, weight: .medium), color: .secondaryLabelColor, alignment: .right)
    private let healthBar = MetricBarView()
    private let healthVal = HIGTheme.makeLabel("--")
    private let cycleVal = HIGTheme.makeLabel("--")
    private let tempVal = HIGTheme.makeLabel("--")
    private let powerVal = HIGTheme.makeLabel("--")
    private let currentVal = HIGTheme.makeLabel("--")
    private let voltageVal = HIGTheme.makeLabel("--")

    private let adapterCard: NSView
    private let adapterChargingVal = HIGTheme.makeLabel("--")
    private let adapterPowerVal = HIGTheme.makeLabel("--")
    private let adapterCurrentVal = HIGTheme.makeLabel("--")
    private let adapterVoltageVal = HIGTheme.makeLabel("--")

    private let processesCard = TopProcessesCard(mode: .cpu)

    init(actions: StatUIActions) {
        let aCard = HIGTheme.makeCardView(cornerRadius: 9)
        self.adapterCard = aCard
        super.init(module: .battery, actions: actions)
        absentLabel.maximumNumberOfLines = 2
        addArrangedFullWidth(absentLabel)

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 8

        // Hero overview card
        statePill.translatesAutoresizingMaskIntoConstraints = false
        statePill.wantsLayer = true
        statePill.layer?.cornerRadius = 6
        statePill.addSubview(stateLabel)
        NSLayoutConstraint.activate([
            stateLabel.topAnchor.constraint(equalTo: statePill.topAnchor, constant: 2),
            stateLabel.bottomAnchor.constraint(equalTo: statePill.bottomAnchor, constant: -2),
            stateLabel.leadingAnchor.constraint(equalTo: statePill.leadingAnchor, constant: 7),
            stateLabel.trailingAnchor.constraint(equalTo: statePill.trailingAnchor, constant: -7),
        ])

        let pctCol = NSStackView(views: [pctLabel, statePill])
        pctCol.translatesAutoresizingMaskIntoConstraints = false
        pctCol.orientation = .vertical
        pctCol.alignment = .trailing
        pctCol.spacing = 4

        let heroCard = makeCardStack(spacing: 4, padding: 10)
        let heroRow = NSStackView(views: [heroGauge, HIGTheme.makeFlexibleSpacer(), pctCol])
        heroRow.translatesAutoresizingMaskIntoConstraints = false
        heroRow.alignment = .centerY
        heroCard.stack.addArrangedSubview(heroRow)
        heroRow.widthAnchor.constraint(equalTo: heroCard.stack.widthAnchor).isActive = true
        contentStack.addArrangedSubview(heroCard.card)
        heroCard.card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        historyCard.onRangeChanged = { [weak self] in self?.onRequestResize?() }
        contentStack.addArrangedSubview(historyCard)
        historyCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        // Details card (Power source + remaining time)
        let details = makeCardStack(spacing: 4, padding: 8)
        details.stack.addArrangedSubview(makeSectionHeader(L("battery.details")))
        let srcRow = makeKeyValueRow(key: L("battery.source"), valueLabel: sourceVal)
        details.stack.addArrangedSubview(srcRow)
        srcRow.widthAnchor.constraint(equalTo: details.stack.widthAnchor).isActive = true
        timeVal.font = HIGTheme.monospacedDigits(11.5, weight: .medium)
        timeVal.alignment = .right
        let timeRow = NSStackView(views: [timeRowKey, HIGTheme.makeFlexibleSpacer(), timeVal])
        timeRow.translatesAutoresizingMaskIntoConstraints = false
        timeRow.alignment = .centerY
        details.stack.addArrangedSubview(timeRow)
        timeRow.widthAnchor.constraint(equalTo: details.stack.widthAnchor).isActive = true
        contentStack.addArrangedSubview(details.card)
        details.card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        // Health & electrical specs card
        let healthCard = makeCardStack(spacing: 4, padding: 8)
        healthCard.stack.addArrangedSubview(makeSectionHeader(L("battery.healthSection")))
        capCaptionRow.translatesAutoresizingMaskIntoConstraints = false
        capCaptionRow.orientation = .horizontal
        capCaptionRow.alignment = .centerY
        capCaptionRow.addArrangedSubview(HIGTheme.makeLabel(L("battery.maxCapacity"), font: HIGTheme.captionFont(9.5), color: .tertiaryLabelColor))
        capCaptionRow.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
        capCaptionRow.addArrangedSubview(HIGTheme.makeLabel(L("battery.designCapacity"), font: HIGTheme.captionFont(9.5), color: .tertiaryLabelColor, alignment: .right))
        capValRow.translatesAutoresizingMaskIntoConstraints = false
        capValRow.orientation = .horizontal
        capValRow.alignment = .centerY
        capValRow.addArrangedSubview(maxCapLabel)
        capValRow.addArrangedSubview(HIGTheme.makeFlexibleSpacer())
        capValRow.addArrangedSubview(designCapLabel)
        healthCard.stack.addArrangedSubview(capCaptionRow)
        capCaptionRow.widthAnchor.constraint(equalTo: healthCard.stack.widthAnchor).isActive = true
        healthCard.stack.addArrangedSubview(capValRow)
        capValRow.widthAnchor.constraint(equalTo: healthCard.stack.widthAnchor).isActive = true
        healthCard.stack.addArrangedSubview(healthBar)
        healthBar.widthAnchor.constraint(equalTo: healthCard.stack.widthAnchor).isActive = true
        for row in [
            makeKeyValueRow(key: L("battery.health"), valueLabel: healthVal),
            makeKeyValueRow(key: L("battery.cycles"), valueLabel: cycleVal),
            makeKeyValueRow(key: L("battery.temperature"), valueLabel: tempVal),
            makeKeyValueRow(key: L("battery.power"), valueLabel: powerVal),
            makeKeyValueRow(key: L("battery.amperage"), valueLabel: currentVal),
            makeKeyValueRow(key: L("battery.voltage"), valueLabel: voltageVal),
        ] {
            healthCard.stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: healthCard.stack.widthAnchor).isActive = true
        }
        contentStack.addArrangedSubview(healthCard.card)
        healthCard.card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        // Power Adapter card (shown when plugged in)
        let aInner = NSStackView()
        aInner.translatesAutoresizingMaskIntoConstraints = false
        aInner.orientation = .vertical
        aInner.alignment = .leading
        aInner.spacing = 4
        aInner.addArrangedSubview(makeSectionHeader(L("battery.adapter")))
        for row in [
            makeKeyValueRow(key: L("battery.charging"), valueLabel: adapterChargingVal),
            makeKeyValueRow(key: L("battery.power"), valueLabel: adapterPowerVal),
            makeKeyValueRow(key: L("battery.amperage"), valueLabel: adapterCurrentVal),
            makeKeyValueRow(key: L("battery.voltage"), valueLabel: adapterVoltageVal),
        ] {
            aInner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: aInner.widthAnchor).isActive = true
        }
        adapterCard.addSubview(aInner)
        NSLayoutConstraint.activate([
            aInner.topAnchor.constraint(equalTo: adapterCard.topAnchor, constant: 8),
            aInner.bottomAnchor.constraint(equalTo: adapterCard.bottomAnchor, constant: -8),
            aInner.leadingAnchor.constraint(equalTo: adapterCard.leadingAnchor, constant: 8),
            aInner.trailingAnchor.constraint(equalTo: adapterCard.trailingAnchor, constant: -8),
        ])
        contentStack.addArrangedSubview(adapterCard)
        adapterCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        contentStack.addArrangedSubview(processesCard)
        processesCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        addArrangedFullWidth(contentStack)
        attachShortcutsFooter()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        super.update(snapshot: snapshot, store: store, config: config)
        guard let bat = snapshot.battery, bat.present else {
            absentLabel.isHidden = false
            contentStack.isHidden = true
            return
        }
        absentLabel.isHidden = true
        contentStack.isHidden = false

        let mc = config.module(.battery)
        let isShort = (mc.batteryTimeFormat == .short)

        heroGauge.ratio = bat.chargeRatio
        heroGauge.isPluggedIn = bat.isPluggedIn
        heroGauge.isCharging = bat.isCharging
        pctLabel.stringValue = HIGTheme.formatPercent(bat.chargeRatio)

        let pillColor: NSColor
        if bat.isCharging {
            stateLabel.stringValue = L("battery.charging")
            pillColor = .systemGreen
        } else if bat.isCharged && bat.chargeRatio >= 0.99 {
            stateLabel.stringValue = L("battery.fullyCharged")
            pillColor = .systemGreen
        } else if bat.optimizedChargingEngaged {
            stateLabel.stringValue = L("battery.onHold")
            pillColor = .systemOrange
        } else if bat.isPluggedIn {
            stateLabel.stringValue = L("battery.plugged")
            pillColor = .secondaryLabelColor
        } else {
            stateLabel.stringValue = L("battery.onBattery")
            pillColor = bat.chargeRatio <= 0.20 ? .systemRed : .secondaryLabelColor
        }
        stateLabel.textColor = pillColor
        statePill.layer?.backgroundColor = pillColor.withAlphaComponent(0.16).cgColor

        let hideHistory = isSectionHidden("history", config: config)
        historyCard.isHidden = hideHistory
        if !hideHistory {
            historyCard.updateLive(
                primary: TelemetrySeriesHelper.firstSeries(in: store, keys: ["battery.charge"], fallback: Float(bat.chargeRatio))
            )
        }

        sourceVal.stringValue = bat.isPluggedIn ? L("battery.sourceAC") : L("battery.sourceBattery")
        timeRowKey.stringValue = bat.isPluggedIn ? L("battery.timeToCharge") : L("battery.timeToDischarge")
        if bat.isCharged && bat.chargeRatio >= 0.99 {
            timeVal.stringValue = L("battery.fullyCharged")
        } else if bat.optimizedChargingEngaged {
            timeVal.stringValue = L("battery.onHold")
        } else if let rem = bat.timeRemainingMinutes, rem > 0 {
            timeVal.stringValue = HIGTheme.formatDurationMinutes(rem, short: isShort)
        } else {
            timeVal.stringValue = L("battery.calculating")
        }

        if let maxC = bat.maxCapacityMAh, let desC = bat.designCapacityMAh {
            if let curC = bat.currentCapacityMAh {
                maxCapLabel.stringValue = "\(curC) / \(maxC) mAh"
            } else {
                maxCapLabel.stringValue = "\(maxC) mAh"
            }
            designCapLabel.stringValue = "\(desC) mAh"
            capCaptionRow.isHidden = false
            capValRow.isHidden = false
        } else {
            capCaptionRow.isHidden = true
            capValRow.isHidden = true
        }
        if let h = bat.healthRatio {
            healthBar.ratio = min(1, max(0, h))
            healthBar.fillColor = h >= 0.85 ? .systemGreen : (h >= 0.75 ? .systemOrange : .systemRed)
            healthBar.isHidden = false
            healthVal.stringValue = HIGTheme.formatPercent(h, decimals: 1)
            healthVal.superview?.isHidden = false
        } else {
            healthBar.isHidden = true
            healthVal.superview?.isHidden = true
        }
        if let c = bat.cycleCount {
            cycleVal.stringValue = "\(c)"
            cycleVal.superview?.isHidden = false
        } else {
            cycleVal.superview?.isHidden = true
        }
        if let t = bat.temperatureC {
            tempVal.stringValue = HIGTheme.formatTemp(t)
            tempVal.textColor = HIGTheme.temperatureColor(t)
            tempVal.superview?.isHidden = false
        } else {
            tempVal.superview?.isHidden = true
        }
        if let w = bat.powerWatts {
            powerVal.stringValue = HIGTheme.formatWatts(abs(w))
            powerVal.superview?.isHidden = false
        } else {
            powerVal.superview?.isHidden = true
        }
        if let a = bat.amperageA {
            currentVal.stringValue = "\(Int((a * 1000).rounded())) mA"
            currentVal.superview?.isHidden = false
        } else {
            currentVal.superview?.isHidden = true
        }
        if let v = bat.voltageV {
            voltageVal.stringValue = String(format: "%.2f V", v)
            voltageVal.superview?.isHidden = false
        } else {
            voltageVal.superview?.isHidden = true
        }

        let showAdapter = bat.isPluggedIn && !isSectionHidden("adapter", config: config)
        adapterCard.isHidden = !showAdapter
        if showAdapter {
            adapterChargingVal.stringValue = bat.isCharging ? L("battery.yes") : L("battery.no")
            adapterChargingVal.textColor = bat.isCharging ? .systemGreen : .secondaryLabelColor
            if let ap = bat.adapterPowerWatts, let rated = bat.adapterWatts, rated > 0 {
                adapterPowerVal.stringValue = String(format: "%.1f W / %d W", ap, rated)
            } else if let ap = bat.adapterPowerWatts {
                adapterPowerVal.stringValue = String(format: "%.1f W", ap)
            } else if let rated = bat.adapterWatts, rated > 0 {
                adapterPowerVal.stringValue = "\(rated) W"
            } else {
                adapterPowerVal.stringValue = "--"
            }
            if let ama = bat.adapterCurrentMA {
                adapterCurrentVal.stringValue = "\(ama) mA"
                adapterCurrentVal.superview?.isHidden = false
            } else {
                adapterCurrentVal.superview?.isHidden = true
            }
            if let av = bat.adapterVoltageV {
                adapterVoltageVal.stringValue = String(format: "%.2f V", av)
                adapterVoltageVal.superview?.isHidden = false
            } else {
                adapterVoltageVal.superview?.isHidden = true
            }
        }

        let hideProcs = isSectionHidden("processes", config: config) || mc.topProcessCount <= 0
        processesCard.isHidden = hideProcs
        if !hideProcs {
            processesCard.update(entries: bat.topProcesses, limit: mc.topProcessCount)
        }
    }
}

// MARK: - 7. Sensors Popover

private final class SensorsPopoverContentView: BaseModulePopoverView {
    private let hottestLabel = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(24, weight: .semibold))
    private let listStack = NSStackView()
    private let fanButton = NSButton()

    init(actions: StatUIActions) {
        super.init(module: .sensors, actions: actions)

        let hero = NSStackView(views: [HIGTheme.makeLabel(L("sensors.hottestCPU"), font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor), HIGTheme.makeFlexibleSpacer(), hottestLabel])
        hero.translatesAutoresizingMaskIntoConstraints = false
        hero.alignment = .centerY
        addArrangedFullWidth(hero)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.heightAnchor.constraint(equalToConstant: 280).isActive = true

        listStack.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 6
        let clipDoc = NSView()
        clipDoc.translatesAutoresizingMaskIntoConstraints = false
        clipDoc.addSubview(listStack)
        scroll.documentView = clipDoc
        NSLayoutConstraint.activate([
            listStack.topAnchor.constraint(equalTo: clipDoc.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: clipDoc.bottomAnchor),
            listStack.leadingAnchor.constraint(equalTo: clipDoc.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: clipDoc.trailingAnchor),
            clipDoc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        addArrangedFullWidth(scroll)

        fanButton.translatesAutoresizingMaskIntoConstraints = false
        fanButton.title = L("sensors.openFanControl")
        fanButton.bezelStyle = .rounded
        fanButton.controlSize = .small
        fanButton.target = self
        fanButton.action = #selector(openFanSettings)
        fanButton.setAccessibilityLabel(L("sensors.openFanControl"))
        addArrangedFullWidth(fanButton)

        attachShortcutsFooter()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func openFanSettings() {
        actions.onOpenSettings?("fan")
    }

    override func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        super.update(snapshot: snapshot, store: store, config: config)
        for v in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        guard let sensors = snapshot.sensors else {
            listStack.addArrangedSubview(HIGTheme.makeLabel(L("sensors.empty"), font: HIGTheme.captionFont(11.5), color: .tertiaryLabelColor))
            return
        }

        if let hot = sensors.hottestCPUC {
            hottestLabel.stringValue = HIGTheme.formatTemp(hot)
            hottestLabel.textColor = HIGTheme.temperatureColor(hot)
        } else {
            hottestLabel.stringValue = "--"
            hottestLabel.textColor = .labelColor
        }

        if !isSectionHidden("fans", config: config), !sensors.fans.isEmpty {
            appendSection(title: L("sensors.fans"), rows: sensors.fans.map { fan in
                let mode = fan.mode == 1 ? L("sensors.fanManual") : L("sensors.fanAuto")
                return ("\(fan.name) (\(mode))", HIGTheme.formatRPM(fan.rpm), .labelColor)
            })
        }
        if !isSectionHidden("temperatures", config: config), !sensors.temperatures.isEmpty {
            appendSection(title: "\(L("sensors.temperatures")) (\(sensors.temperatures.count))", rows: sensors.temperatures.map { r in
                (r.name, HIGTheme.formatTemp(r.value), HIGTheme.temperatureColor(r.value))
            })
        }
        if !isSectionHidden("powers", config: config), !sensors.powers.isEmpty {
            appendSection(title: "\(L("sensors.powers")) (\(sensors.powers.count))", rows: sensors.powers.map { r in
                (r.name, HIGTheme.formatWatts(r.value), .labelColor)
            })
        }
        if !isSectionHidden("voltages", config: config), !sensors.voltages.isEmpty {
            appendSection(title: "\(L("sensors.voltages")) (\(sensors.voltages.count))", rows: sensors.voltages.map { r in
                (r.name, String(format: "%.2f V", r.value), .labelColor)
            })
        }
        if !isSectionHidden("currents", config: config), !sensors.currents.isEmpty {
            appendSection(title: "\(L("sensors.currents")) (\(sensors.currents.count))", rows: sensors.currents.map { r in
                (r.name, String(format: "%.2f A", r.value), .labelColor)
            })
        }

        fanButton.isHidden = !(actions.hasControllableFans?() ?? !sensors.fans.isEmpty)
    }

    private func appendSection(title: String, rows: [(String, String, NSColor)]) {
        let card = makeCardStack(spacing: 3, padding: 8)
        card.stack.addArrangedSubview(makeSectionHeader(title))
        for (name, val, color) in rows {
            let vl = HIGTheme.makeLabel(val, color: color)
            let row = makeKeyValueRow(key: name, valueLabel: vl)
            card.stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: card.stack.widthAnchor).isActive = true
        }
        listStack.addArrangedSubview(card.card)
        card.card.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
    }
}

// MARK: - 8. Clock & Calendar Popover

private final class ClockPopoverContentView: BaseModulePopoverView {
    private let metaLabel = HIGTheme.makeLabel("", font: HIGTheme.captionFont(10.5), color: .secondaryLabelColor, alignment: .center)
    private let calendarView = CalendarPopoverView()
    private let worldClocksStack = NSStackView()
    private let worldClocksCardContainer: NSView

    init(actions: StatUIActions) {
        let card = HIGTheme.makeCardView(cornerRadius: 9)
        self.worldClocksCardContainer = card
        super.init(module: .clock, actions: actions)

        addArrangedFullWidth(metaLabel)
        let calCard = makeCardStack(spacing: 4, padding: 8)
        calCard.stack.addArrangedSubview(calendarView)
        addArrangedFullWidth(calCard.card)

        let inner = NSStackView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 4
        card.addSubview(inner)
        inner.addArrangedSubview(makeSectionHeader(L("clock.worldClocks")))
        worldClocksStack.translatesAutoresizingMaskIntoConstraints = false
        worldClocksStack.orientation = .vertical
        worldClocksStack.alignment = .leading
        worldClocksStack.spacing = 4
        inner.addArrangedSubview(worldClocksStack)
        worldClocksStack.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
        ])
        addArrangedFullWidth(card)
        attachShortcutsFooter()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        super.update(snapshot: snapshot, store: store, config: config)
        calendarView.showWeekNumbers = config.showCalendarWeekNumbers
        calendarView.refreshTodayIfNeeded()

        for v in worldClocksStack.arrangedSubviews {
            worldClocksStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        let now = Date()
        let cal = Calendar.current
        let weekOfYear = cal.component(.weekOfYear, from: now)
        let dayOfYear = cal.ordinality(of: .day, in: .year, for: now) ?? 0
        let offSec = TimeZone.current.secondsFromGMT(for: now)
        let sign = offSec >= 0 ? "+" : "-"
        let absSec = abs(offSec)
        let offHours = absSec / 3600
        let offMins = (absSec % 3600) / 60
        let offStr = offMins == 0 ? "UTC\(sign)\(offHours)" : String(format: "UTC%@%d:%02d", sign, offHours, offMins)
        metaLabel.stringValue = "\(L("clock.weekNumber")) \(weekOfYear) · \(L("clock.dayOfYear")) \(dayOfYear) · \(offStr)"
        let configured = config.clocks
        worldClocksCardContainer.isHidden = configured.isEmpty || isSectionHidden("clocks", config: config)
        for cfg in configured {
            let tz = ClockFormatter.resolveTimeZone(cfg.timeZoneIdentifier)
            let displayVal = ClockFormatter.format(clock: cfg, at: now, locale: resolvedLocale())
            let timeLbl = HIGTheme.makeLabel(displayVal, font: HIGTheme.monospacedDigits(13, weight: .semibold))
            let calName = ClockFormatter.localizedCalendarName(cfg.calendarIdentifier, locale: resolvedLocale())
            let subtitle = cfg.calendarIdentifier == "gregorian" ? tz.identifier : "\(tz.identifier) · \(calName)"
            let left = NSStackView(views: [
                HIGTheme.makeLabel(cfg.label, font: HIGTheme.bodyFont(12, weight: .medium)),
                HIGTheme.makeLabel(subtitle, font: HIGTheme.captionFont(9.5), color: .tertiaryLabelColor),
            ])
            left.orientation = .vertical
            left.alignment = .leading
            left.spacing = 0
            let row = NSStackView(views: [left, HIGTheme.makeFlexibleSpacer(), timeLbl])
            row.translatesAutoresizingMaskIntoConstraints = false
            row.alignment = .centerY
            worldClocksStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: worldClocksStack.widthAnchor).isActive = true
        }
    }
}

// MARK: - 9. Bluetooth Popover

private final class BluetoothPopoverContentView: BaseModulePopoverView {
    private let listStack = NSStackView()

    init(actions: StatUIActions) {
        super.init(module: .bluetooth, actions: actions)
        listStack.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 6
        addArrangedFullWidth(listStack)
        attachShortcutsFooter()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        super.update(snapshot: snapshot, store: store, config: config)
        for v in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        let devices = snapshot.bluetooth?.devices ?? []
        if devices.isEmpty {
            let card = makeCardStack(padding: 10)
            card.stack.addArrangedSubview(HIGTheme.makeLabel(L("bluetooth.empty"), font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor))
            listStack.addArrangedSubview(card.card)
            card.card.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            return
        }

        let connected = devices.filter(\.isConnected)
        let disconnected = devices.filter { !$0.isConnected }

        if !connected.isEmpty {
            appendDeviceGroup(title: L("bluetooth.connected"), devices: connected)
        }
        if !isSectionHidden("disconnected", config: config), !disconnected.isEmpty {
            appendDeviceGroup(title: L("bluetooth.disconnected"), devices: disconnected)
        }
    }

    private func appendDeviceGroup(title: String, devices: [BluetoothDeviceEntry]) {
        let card = makeCardStack(spacing: 6, padding: 8)
        card.stack.addArrangedSubview(makeSectionHeader(title))
        for dev in devices.prefix(10) {
            let batText = dev.batteryPercent.map { "\($0)%" } ?? (dev.isConnected ? "●" : "–")
            let batColor: NSColor
            if let pct = dev.batteryPercent {
                batColor = pct <= 20 ? .systemRed : (pct <= 40 ? .systemOrange : .systemGreen)
            } else {
                batColor = dev.isConnected ? .systemGreen : .tertiaryLabelColor
            }
            let valLbl = HIGTheme.makeLabel(batText, font: HIGTheme.monospacedDigits(11.5, weight: .medium), color: batColor, alignment: .right)
            let nameCol = NSStackView(views: [
                HIGTheme.makeLabel(dev.name, font: HIGTheme.captionFont(12, weight: .medium), color: dev.isConnected ? .labelColor : .secondaryLabelColor),
            ])
            nameCol.orientation = .vertical
            nameCol.alignment = .leading
            nameCol.spacing = 0
            if !dev.address.isEmpty {
                nameCol.addArrangedSubview(HIGTheme.makeLabel(dev.address, font: HIGTheme.monospacedDigits(9, weight: .regular), color: .tertiaryLabelColor))
            }
            let row = NSStackView(views: [
                nameCol,
                HIGTheme.makeFlexibleSpacer(),
                valLbl,
            ])
            row.translatesAutoresizingMaskIntoConstraints = false
            card.stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: card.stack.widthAnchor).isActive = true

            if let pct = dev.batteryPercent {
                let bar = MetricBarView()
                bar.ratio = Double(pct) / 100.0
                bar.fillColor = batColor
                card.stack.addArrangedSubview(bar)
                bar.widthAnchor.constraint(equalTo: card.stack.widthAnchor).isActive = true
            }
        }
        listStack.addArrangedSubview(card.card)
        card.card.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
    }
}
