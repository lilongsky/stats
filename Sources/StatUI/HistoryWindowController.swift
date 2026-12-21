import AppKit
import StatCore
import UniformTypeIdentifiers

/// Lazy SQLite history viewer window, completely released on close.
public final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    private let onClose: (() -> Void)?
    private let modulePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let metricPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rangeControl = NSSegmentedControl(labels: [
        L("history.range.1h"),
        L("history.range.24h"),
        L("history.range.7d"),
        L("history.range.30d"),
    ], trackingMode: .selectOne, target: nil, action: nil)

    private let chartView = SparklineView()
    private let emptyLabel = HIGTheme.makeLabel(L("history.empty"), font: HIGTheme.bodyFont(12.5), color: .secondaryLabelColor, alignment: .center)
    private let meanValue = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(14, weight: .semibold))
    private let peakValue = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(14, weight: .semibold))
    private let minValue = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(14, weight: .semibold))
    private let samplesValue = HIGTheme.makeLabel("--", font: HIGTheme.monospacedDigits(14, weight: .semibold))

    private var availableSeries: [HistorySeriesInfo] = []
    private var moduleIDs: [String] = []
    private var selectedModule: String
    private var currentMetric: HistorySeriesInfo?
    private let rangeValues: [TimeInterval] = [3600, 86400, 86400 * 7, 86400 * 30]

    public init(initialModule: ModuleID? = nil, onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        self.selectedModule = (initialModule ?? .cpu).rawValue

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = L("history.title")
        win.minSize = NSSize(width: 600, height: 380)
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        win.delegate = self

        buildContent(in: win)
        reloadSeries(preferModule: selectedModule)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func selectModule(_ module: ModuleID) {
        selectedModule = module.rawValue
        reloadSeries(preferModule: selectedModule)
    }

    public func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        onClose?()
    }

    private func buildContent(in window: NSWindow) {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false

        // Toolbar row
        modulePopup.translatesAutoresizingMaskIntoConstraints = false
        modulePopup.controlSize = .regular
        modulePopup.target = self
        modulePopup.action = #selector(moduleChanged(_:))
        modulePopup.setAccessibilityLabel(L("history.module"))

        metricPopup.translatesAutoresizingMaskIntoConstraints = false
        metricPopup.controlSize = .regular
        metricPopup.target = self
        metricPopup.action = #selector(metricChanged(_:))
        metricPopup.setAccessibilityLabel(L("history.metric"))
        metricPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true

        rangeControl.translatesAutoresizingMaskIntoConstraints = false
        rangeControl.selectedSegment = 0
        rangeControl.target = self
        rangeControl.action = #selector(rangeChanged(_:))
        rangeControl.setAccessibilityLabel(L("history.range"))

        let refreshBtn = NSButton(title: L("history.refresh"), target: self, action: #selector(refreshClicked))
        refreshBtn.translatesAutoresizingMaskIntoConstraints = false
        refreshBtn.bezelStyle = .rounded

        let exportBtn = NSButton(title: L("history.exportCSV"), target: self, action: #selector(exportCSVClicked))
        exportBtn.translatesAutoresizingMaskIntoConstraints = false
        exportBtn.bezelStyle = .rounded

        let controlsRow = NSStackView(views: [
            HIGTheme.makeLabel(L("history.module"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor),
            modulePopup,
            HIGTheme.makeLabel(L("history.metric"), font: HIGTheme.captionFont(11), color: .secondaryLabelColor),
            metricPopup,
            rangeControl,
            NSView(),
            refreshBtn,
            exportBtn,
        ])
        controlsRow.translatesAutoresizingMaskIntoConstraints = false
        controlsRow.orientation = .horizontal
        controlsRow.alignment = .centerY
        controlsRow.spacing = 8

        // Summary cards
        let summaryRow = NSStackView(views: [
            makeStatCard(title: L("history.mean"), valueLabel: meanValue),
            makeStatCard(title: L("history.peak"), valueLabel: peakValue),
            makeStatCard(title: L("history.min"), valueLabel: minValue),
            makeStatCard(title: L("history.samples"), valueLabel: samplesValue),
        ])
        summaryRow.translatesAutoresizingMaskIntoConstraints = false
        summaryRow.orientation = .horizontal
        summaryRow.distribution = .fillEqually
        summaryRow.spacing = 10

        // Chart container
        let chartCard = HIGTheme.makeCardView(cornerRadius: 12)
        chartView.mode = .historyBand
        chartView.showAxes = true
        chartView.primaryColor = .controlAccentColor
        chartView.setAccessibilityLabel(L("history.title"))
        chartCard.addSubview(chartView)
        chartCard.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            chartView.topAnchor.constraint(equalTo: chartCard.topAnchor, constant: 12),
            chartView.bottomAnchor.constraint(equalTo: chartCard.bottomAnchor, constant: -10),
            chartView.leadingAnchor.constraint(equalTo: chartCard.leadingAnchor, constant: 10),
            chartView.trailingAnchor.constraint(equalTo: chartCard.trailingAnchor, constant: -10),
            emptyLabel.centerXAnchor.constraint(equalTo: chartCard.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: chartCard.centerYAnchor),
        ])

        let mainStack = NSStackView(views: [controlsRow, summaryRow, chartCard])
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 12
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            controlsRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            summaryRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            chartCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            chartCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 260),
        ])

        let glass = HIGTheme.makeGlassContainer(content: root, cornerRadius: 0, style: .regular, fallbackMaterial: .windowBackground)
        window.contentView = glass
    }

    private func makeStatCard(title: String, valueLabel: NSTextField) -> NSView {
        let card = HIGTheme.makeCardView(cornerRadius: 10)
        let titleLbl = HIGTheme.makeLabel(title.uppercased(), font: HIGTheme.captionFont(10, weight: .semibold), color: .tertiaryLabelColor)
        let stack = NSStackView(views: [titleLbl, valueLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
        ])
        return card
    }

    private func reloadSeries(preferModule: String?) {
        let all = HistoryStore.shared.availableSeries()
        self.availableSeries = all

        let distinctModules = Array(Set(all.map(\.module))).sorted()
        moduleIDs = distinctModules.isEmpty ? ModuleID.allCases.map(\.rawValue) : distinctModules

        modulePopup.removeAllItems()
        for modRaw in moduleIDs {
            if let mod = ModuleID(rawValue: modRaw) {
                modulePopup.addItem(withTitle: moduleDisplayName(mod))
            } else {
                modulePopup.addItem(withTitle: modRaw.uppercased())
            }
        }

        if let preferModule, let idx = moduleIDs.firstIndex(of: preferModule) {
            modulePopup.selectItem(at: idx)
            selectedModule = preferModule
        } else if let first = moduleIDs.first {
            modulePopup.selectItem(at: 0)
            selectedModule = first
        }

        reloadMetricsForSelectedModule()
    }

    private func reloadMetricsForSelectedModule() {
        let previousMetricID = currentMetric?.id
        let filtered = availableSeries.filter { $0.module == selectedModule }
        metricPopup.removeAllItems()
        if filtered.isEmpty {
            metricPopup.addItem(withTitle: "—")
            metricPopup.isEnabled = false
            currentMetric = nil
        } else {
            metricPopup.isEnabled = true
            for s in filtered {
                metricPopup.addItem(withTitle: s.name)
            }
            let selectedIdx = previousMetricID.flatMap { id in filtered.firstIndex(where: { $0.id == id }) } ?? 0
            metricPopup.selectItem(at: selectedIdx)
            currentMetric = filtered[selectedIdx]
        }
        reloadChart()
    }

    private func reloadChart() {
        guard let metric = currentMetric else {
            chartView.historyBuckets = []
            chartView.isHidden = true
            emptyLabel.isHidden = false
            meanValue.stringValue = "--"
            peakValue.stringValue = "--"
            minValue.stringValue = "--"
            samplesValue.stringValue = "0"
            return
        }

        let rangeIdx = max(0, min(rangeValues.count - 1, rangeControl.selectedSegment))
        let range = rangeValues[rangeIdx]
        let buckets = HistoryStore.shared.samples(module: metric.module, metric: metric.id, range: range)

        if let mod = ModuleID(rawValue: metric.module) {
            chartView.primaryColor = HIGTheme.moduleTint(mod)
        } else {
            chartView.primaryColor = .controlAccentColor
        }
        chartView.historyUnit = metric.unit
        chartView.historyBuckets = buckets

        if buckets.isEmpty {
            chartView.isHidden = true
            emptyLabel.isHidden = false
            meanValue.stringValue = "--"
            peakValue.stringValue = "--"
            minValue.stringValue = "--"
            samplesValue.stringValue = "0"
        } else {
            chartView.isHidden = false
            emptyLabel.isHidden = true
            let totalSamples = buckets.reduce(0) { $0 + $1.samples }
            let weightedSum = buckets.reduce(0.0) { $0 + $1.mean * Double($1.samples) }
            let mean = totalSamples > 0 ? weightedSum / Double(totalSamples) : 0
            let peak = buckets.map(\.maximum).max() ?? 0
            let minV = buckets.map(\.minimum).min() ?? 0

            meanValue.stringValue = HIGTheme.formatMetricValue(mean, unit: metric.unit)
            peakValue.stringValue = HIGTheme.formatMetricValue(peak, unit: metric.unit)
            minValue.stringValue = HIGTheme.formatMetricValue(minV, unit: metric.unit)
            samplesValue.stringValue = "\(totalSamples)"
        }
    }

    @objc private func moduleChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard moduleIDs.indices.contains(idx) else { return }
        selectedModule = moduleIDs[idx]
        reloadMetricsForSelectedModule()
    }

    @objc private func metricChanged(_ sender: NSPopUpButton) {
        let filtered = availableSeries.filter { $0.module == selectedModule }
        let idx = sender.indexOfSelectedItem
        guard filtered.indices.contains(idx) else { return }
        currentMetric = filtered[idx]
        reloadChart()
    }

    @objc private func rangeChanged(_ sender: NSSegmentedControl) {
        reloadChart()
    }

    @objc private func refreshClicked() {
        reloadSeries(preferModule: selectedModule)
    }

    @objc private func exportCSVClicked() {
        guard let metric = currentMetric, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "stat-\(metric.module)-\(metric.id).csv"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            let rangeIdx = max(0, min(self.rangeValues.count - 1, self.rangeControl.selectedSegment))
            let csv = HistoryStore.shared.exportCSV(module: metric.module, metric: metric.id, range: self.rangeValues[rangeIdx])
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                let alert = NSAlert()
                alert.messageText = L("history.exportFailed")
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: L("settings.ok"))
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }
}
