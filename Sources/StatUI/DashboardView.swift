import AppKit
import StatCore

/// Compact HIG grid of live telemetry cards for enabled modules.
/// Created lazily only when the Overview dashboard is shown.
public final class DashboardView: NSView {
    private let actions: StatUIActions
    private let scrollView = NSScrollView()
    private let gridContainer = NSStackView()
    private let emptyLabel = HIGTheme.makeLabel(L("dashboard.noEnabled"), font: HIGTheme.bodyFont(13), color: .secondaryLabelColor, alignment: .center)
    private var cards: [ModuleID: DashboardCardView] = [:]
    private var renderedEnabled: [ModuleID] = []

    public init(actions: StatUIActions) {
        self.actions = actions
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildUI()
        update(snapshot: TelemetrySnapshotStore.shared.snapshot, store: TelemetrySnapshotStore.shared, config: AppConfigStore.shared.config)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI() {
        let title = HIGTheme.makeLabel(L("dashboard.title"), font: HIGTheme.titleFont(18, weight: .semibold))
        let subtitle = HIGTheme.makeLabel(L("dashboard.subtitle"), font: HIGTheme.captionFont(12), color: .secondaryLabelColor)
        let header = NSStackView(views: [title, subtitle])
        header.translatesAutoresizingMaskIntoConstraints = false
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 2
        addSubview(header)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder

        let doc = FlippedContainerView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        gridContainer.translatesAutoresizingMaskIntoConstraints = false
        gridContainer.orientation = .vertical
        gridContainer.alignment = .leading
        gridContainer.spacing = 10
        doc.addSubview(gridContainer)
        scrollView.documentView = doc

        NSLayoutConstraint.activate([
            gridContainer.topAnchor.constraint(equalTo: doc.topAnchor, constant: 2),
            gridContainer.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -8),
            gridContainer.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 2),
            gridContainer.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -8),
            doc.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])

        addSubview(scrollView)
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),

            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
    }

    public func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        let enabled = ModuleID.allCases.filter { config.module($0).enabled }
        if enabled != renderedEnabled {
            rebuildGrid(enabledModules: enabled)
            renderedEnabled = enabled
        }
        emptyLabel.isHidden = !enabled.isEmpty
        scrollView.isHidden = enabled.isEmpty

        for mod in enabled {
            cards[mod]?.update(snapshot: snapshot, store: store, config: config)
        }
    }

    private func rebuildGrid(enabledModules: [ModuleID]) {
        for v in gridContainer.arrangedSubviews {
            gridContainer.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        cards.removeAll()

        let columns = 2
        var idx = 0
        while idx < enabledModules.count {
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 10

            for col in 0..<columns {
                let itemIndex = idx + col
                if itemIndex < enabledModules.count {
                    let mod = enabledModules[itemIndex]
                    let card = DashboardCardView(module: mod) { [weak self] in
                        self?.actions.onOpenHistory?(mod)
                    }
                    cards[mod] = card
                    row.addArrangedSubview(card)
                } else {
                    let spacer = NSView()
                    spacer.translatesAutoresizingMaskIntoConstraints = false
                    row.addArrangedSubview(spacer)
                }
            }
            gridContainer.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: gridContainer.widthAnchor).isActive = true
            idx += columns
        }
    }
}

private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

private final class DashboardCardView: NSView {
    private let module: ModuleID
    private let onOpenHistory: () -> Void
    private let cardView: NSView
    private let primaryLabel = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(20, weight: .semibold))
    private let detailLabel = HIGTheme.makeLabel("", font: HIGTheme.captionFont(11), color: .secondaryLabelColor)
    private let sparkline = SparklineView()

    init(module: ModuleID, onOpenHistory: @escaping () -> Void) {
        self.module = module
        self.onOpenHistory = onOpenHistory
        self.cardView = HIGTheme.makeCardView(cornerRadius: 11)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        addSubview(cardView)
        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: topAnchor),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor),
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 118),
        ])

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = HIGTheme.symbol(HIGTheme.moduleSymbolName(module), size: 13, weight: .semibold, color: HIGTheme.moduleTint(module))
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])

        let title = HIGTheme.makeLabel(moduleDisplayName(module), font: HIGTheme.bodyFont(12.5, weight: .semibold))

        let histBtn = NSButton()
        histBtn.translatesAutoresizingMaskIntoConstraints = false
        histBtn.isBordered = false
        histBtn.bezelStyle = .accessoryBarAction
        histBtn.image = HIGTheme.symbol("chart.xyaxis.line", size: 11, weight: .medium, color: .tertiaryLabelColor)
        histBtn.target = self
        histBtn.action = #selector(historyClicked)
        histBtn.toolTip = L("popover.history")
        histBtn.setAccessibilityRole(.button)
        histBtn.setAccessibilityLabel("\(moduleDisplayName(module)) \(L("popover.history"))")

        let topRow = NSStackView(views: [icon, title, NSView(), histBtn])
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.alignment = .centerY
        topRow.spacing = 6

        sparkline.primaryColor = HIGTheme.moduleTint(module)
        sparkline.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let inner = NSStackView(views: [topRow, primaryLabel, detailLabel, sparkline])
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 4
        cardView.addSubview(inner)

        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 10),
            inner.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -10),
            inner.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            inner.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
            topRow.widthAnchor.constraint(equalTo: inner.widthAnchor),
            sparkline.widthAnchor.constraint(equalTo: inner.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func historyClicked() {
        onOpenHistory()
    }

    func update(snapshot: TelemetrySnapshot, store: TelemetrySnapshotStore, config: AppConfig) {
        switch module {
        case .cpu:
            guard let cpu = snapshot.cpu else { primaryLabel.stringValue = "--"; return }
            primaryLabel.stringValue = HIGTheme.formatPercent(cpu.totalRatio, decimals: 1)
            detailLabel.stringValue = "\(L("cpu.user")) \(HIGTheme.formatPercent(cpu.userRatio)) · \(L("cpu.system")) \(HIGTheme.formatPercent(cpu.systemRatio))"
            sparkline.mode = .dualLine
            sparkline.secondaryColor = .systemRed
            sparkline.maxScale = 1.0
            sparkline.primaryValues = TelemetrySeriesHelper.firstSeries(in: store, keys: ["cpu.total", "cpu.user", "cpu"], fallback: Float(cpu.totalRatio))
            sparkline.secondaryValues = TelemetrySeriesHelper.firstSeries(in: store, keys: ["cpu.system"])
            sparkline.isHidden = false

        case .gpu:
            guard let gpu = snapshot.gpu else { primaryLabel.stringValue = "--"; return }
            primaryLabel.stringValue = HIGTheme.formatPercent(gpu.utilizationRatio, decimals: 1)
            detailLabel.stringValue = gpu.name
            sparkline.mode = .line
            sparkline.maxScale = 1.0
            sparkline.primaryValues = TelemetrySeriesHelper.firstSeries(in: store, keys: ["gpu.utilization", "gpu.util", "gpu"], fallback: Float(gpu.utilizationRatio))
            sparkline.isHidden = false

        case .ram:
            guard let ram = snapshot.ram else { primaryLabel.stringValue = "--"; return }
            primaryLabel.stringValue = HIGTheme.formatPercent(ram.usedRatio, decimals: 1)
            let pLabel = L("ram.pressure.\(ram.pressureLevel.rawValue)")
            let pressureText = ram.pressurePercent.map { " · \(pLabel) \($0)%" } ?? ""
            detailLabel.stringValue = "\(HIGTheme.formatBytes(ram.usedBytes)) / \(HIGTheme.formatBytes(ram.totalBytes))\(pressureText)"
            sparkline.mode = .line
            sparkline.maxScale = 1.0
            sparkline.primaryValues = TelemetrySeriesHelper.firstSeries(in: store, keys: ["ram.used", "ram"], fallback: Float(ram.usedRatio))
            sparkline.isHidden = false

        case .disk:
            guard let disk = snapshot.disk else { primaryLabel.stringValue = "--"; return }
            let pct = disk.primaryVolume?.usedRatio ?? 0
            primaryLabel.stringValue = HIGTheme.formatPercent(pct)
            detailLabel.stringValue = "R \(HIGTheme.formatBytesPerSec(disk.readBytesPerSec, compact: true)) · W \(HIGTheme.formatBytesPerSec(disk.writeBytesPerSec, compact: true))"
            sparkline.mode = .dualLine
            sparkline.primaryColor = .systemBlue
            sparkline.secondaryColor = .systemOrange
            sparkline.maxScale = nil
            sparkline.primaryValues = TelemetrySeriesHelper.firstSeries(in: store, keys: ["disk.read"], fallback: Float(disk.readBytesPerSec))
            sparkline.secondaryValues = TelemetrySeriesHelper.firstSeries(in: store, keys: ["disk.write"], fallback: Float(disk.writeBytesPerSec))
            sparkline.isHidden = false

        case .net:
            guard let net = snapshot.net else { primaryLabel.stringValue = "--"; return }
            primaryLabel.stringValue = "↓ " + HIGTheme.formatBytesPerSec(net.rxBytesPerSec, compact: true)
            detailLabel.stringValue = "↑ \(HIGTheme.formatBytesPerSec(net.txBytesPerSec, compact: true)) · \(net.interfaceName)"
            sparkline.mode = .dualLine
            sparkline.primaryColor = .systemGreen
            sparkline.secondaryColor = .systemBlue
            sparkline.maxScale = nil
            sparkline.primaryValues = TelemetrySeriesHelper.firstSeries(in: store, keys: ["net.rx"], fallback: Float(net.rxBytesPerSec))
            sparkline.secondaryValues = TelemetrySeriesHelper.firstSeries(in: store, keys: ["net.tx"], fallback: Float(net.txBytesPerSec))
            sparkline.isHidden = false

        case .battery:
            guard let bat = snapshot.battery, bat.present else {
                primaryLabel.stringValue = "AC"
                detailLabel.stringValue = L("battery.absent")
                sparkline.isHidden = true
                return
            }
            primaryLabel.stringValue = HIGTheme.formatPercent(bat.chargeRatio)
            detailLabel.stringValue = bat.isCharging ? L("battery.charging") : (bat.isPluggedIn ? L("battery.plugged") : L("battery.onBattery"))
            sparkline.mode = .line
            sparkline.maxScale = 1.0
            sparkline.primaryValues = TelemetrySeriesHelper.firstSeries(in: store, keys: ["battery.charge"], fallback: Float(bat.chargeRatio))
            sparkline.isHidden = false

        case .sensors:
            guard let s = snapshot.sensors else { primaryLabel.stringValue = "--"; return }
            if let hot = s.hottestCPUC {
                primaryLabel.stringValue = HIGTheme.formatTemp(hot)
            } else {
                primaryLabel.stringValue = "--"
            }
            detailLabel.stringValue = "\(s.temperatures.count) \(L("sensors.temperatures")) · \(s.fans.count) \(L("sensors.fans"))"
            sparkline.isHidden = true

        case .clock:
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm:ss"
            let dFmt = DateFormatter()
            dFmt.dateStyle = .medium
            let now = Date()
            primaryLabel.stringValue = fmt.string(from: now)
            detailLabel.stringValue = dFmt.string(from: now)
            sparkline.isHidden = true

        case .bluetooth:
            let connected = snapshot.bluetooth?.devices.filter(\.isConnected) ?? []
            primaryLabel.stringValue = "\(connected.count)"
            detailLabel.stringValue = connected.first?.name ?? L("bluetooth.empty")
            sparkline.isHidden = true
        }
    }
}
