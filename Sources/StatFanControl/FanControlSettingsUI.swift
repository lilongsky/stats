import AppKit
import Foundation
import StatCore

private enum FanControlStrings {
    enum ResolvedLang {
        case en
        case zhHans
        case zhHant
    }

    static var current: ResolvedLang {
        switch AppConfigStore.shared.config.language {
        case .en:
            return .en
        case .zhHans:
            return .zhHans
        case .zhHant:
            return .zhHant
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            if preferred.hasPrefix("zh-hant")
                || preferred.contains("-tw")
                || preferred.contains("-hk")
                || preferred.contains("-mo") {
                return .zhHant
            }
            if preferred.hasPrefix("zh") {
                return .zhHans
            }
            return .en
        }
    }

    static func tr(_ en: String, _ zhHans: String, _ zhHant: String) -> String {
        switch current {
        case .en: return en
        case .zhHans: return zhHans
        case .zhHant: return zhHant
        }
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class FanCardView: NSView {
    let fanID: Int
    private var minRPM: Double
    private var maxRPM: Double
    private var curve: FanCurveConfiguration
    private var isInteractive: Bool = false

    private let nameLabel = NSTextField(labelWithString: "")
    private let rpmLabel = NSTextField(labelWithString: "")
    private let modeControl = NSSegmentedControl(labels: ["", "", ""], trackingMode: .selectOne, target: nil, action: nil)

    private let manualContainer = NSView()
    private let manualTitleLabel = NSTextField(labelWithString: "")
    private let manualSlider = NSSlider()
    private let manualValueLabel = NSTextField(labelWithString: "")

    private let curveContainer = NSView()
    private let sensorLabel = NSTextField(labelWithString: "")
    private let sensorPopup = NSPopUpButton()
    private let pointLabels: [NSTextField] = [
        NSTextField(labelWithString: ""),
        NSTextField(labelWithString: ""),
        NSTextField(labelWithString: ""),
    ]
    private var tempFields: [NSTextField] = []
    private var tempSteppers: [NSStepper] = []
    private var percentSliders: [NSSlider] = []
    private var percentLabels: [NSTextField] = []
    private let curveErrorLabel = NSTextField(labelWithString: "")

    private var availableSensorKeys: [String] = []
    private var isDraggingManual = false

    init(fan: FanReading, initialCurve: FanCurveConfiguration) {
        self.fanID = fan.id
        self.minRPM = fan.minRPM
        self.maxRPM = fan.maxRPM
        self.curve = initialCurve.points.count >= 3 ? initialCurve : FanCurveConfiguration(
            enabled: initialCurve.enabled,
            sensorKey: initialCurve.sensorKey,
            points: FanCurveConfiguration.defaultPoints
        )
        super.init(frame: .zero)
        setupUI()
        updateLocalization()
        updateFan(fan, sensorOptions: [], controlsEnabled: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    private func setupUI() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor

        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = .labelColor

        rpmLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        rpmLabel.textColor = .secondaryLabelColor
        rpmLabel.alignment = .right

        modeControl.segmentStyle = .rounded
        modeControl.target = self
        modeControl.action = #selector(modeChanged(_:))

        let headerStack = NSStackView(views: [nameLabel, NSView(), rpmLabel, modeControl])
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = 10
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        // Manual slider row
        manualTitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        manualTitleLabel.textColor = .secondaryLabelColor
        manualTitleLabel.setContentHuggingPriority(.required, for: .horizontal)

        manualSlider.minValue = minRPM
        manualSlider.maxValue = max(minRPM + 1, maxRPM)
        manualSlider.doubleValue = minRPM
        manualSlider.isContinuous = true
        manualSlider.target = self
        manualSlider.action = #selector(manualSliderChanged(_:))

        manualValueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        manualValueLabel.textColor = .labelColor
        manualValueLabel.alignment = .right
        manualValueLabel.widthAnchor.constraint(equalToConstant: 78).isActive = true

        let manualRow = NSStackView(views: [manualTitleLabel, manualSlider, manualValueLabel])
        manualRow.orientation = .horizontal
        manualRow.alignment = .centerY
        manualRow.spacing = 8
        manualRow.translatesAutoresizingMaskIntoConstraints = false
        manualContainer.translatesAutoresizingMaskIntoConstraints = false
        manualContainer.addSubview(manualRow)
        NSLayoutConstraint.activate([
            manualRow.leadingAnchor.constraint(equalTo: manualContainer.leadingAnchor),
            manualRow.trailingAnchor.constraint(equalTo: manualContainer.trailingAnchor),
            manualRow.topAnchor.constraint(equalTo: manualContainer.topAnchor),
            manualRow.bottomAnchor.constraint(equalTo: manualContainer.bottomAnchor),
        ])

        // Curve editor section
        curveContainer.translatesAutoresizingMaskIntoConstraints = false
        sensorLabel.font = .systemFont(ofSize: 12, weight: .regular)
        sensorLabel.textColor = .secondaryLabelColor
        sensorLabel.setContentHuggingPriority(.required, for: .horizontal)

        sensorPopup.controlSize = .small
        sensorPopup.target = self
        sensorPopup.action = #selector(sensorChanged(_:))

        let sensorRow = NSStackView(views: [sensorLabel, sensorPopup, NSView()])
        sensorRow.orientation = .horizontal
        sensorRow.alignment = .centerY
        sensorRow.spacing = 8

        let curveRows = NSStackView()
        curveRows.orientation = .vertical
        curveRows.alignment = .leading
        curveRows.spacing = 6

        curveRows.addArrangedSubview(sensorRow)
        sensorRow.widthAnchor.constraint(equalTo: curveRows.widthAnchor).isActive = true

        for index in 0..<3 {
            let label = pointLabels[index]
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.widthAnchor.constraint(equalToConstant: 46).isActive = true

            let tempField = NSTextField(string: "")
            tempField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            tempField.alignment = .right
            tempField.isEditable = false
            tempField.isBezeled = true
            tempField.bezelStyle = .roundedBezel
            tempField.widthAnchor.constraint(equalToConstant: 52).isActive = true

            let stepper = NSStepper()
            stepper.controlSize = .small
            stepper.minValue = 0
            stepper.maxValue = 120
            stepper.increment = 1
            stepper.valueWraps = false
            stepper.tag = index
            stepper.target = self
            stepper.action = #selector(tempStepperChanged(_:))

            let pctSlider = NSSlider()
            pctSlider.controlSize = .small
            pctSlider.minValue = 0
            pctSlider.maxValue = 100
            pctSlider.isContinuous = true
            pctSlider.tag = index
            pctSlider.target = self
            pctSlider.action = #selector(percentSliderChanged(_:))

            let pctLabel = NSTextField(labelWithString: "0%")
            pctLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            pctLabel.textColor = .labelColor
            pctLabel.alignment = .right
            pctLabel.widthAnchor.constraint(equalToConstant: 40).isActive = true

            tempFields.append(tempField)
            tempSteppers.append(stepper)
            percentSliders.append(pctSlider)
            percentLabels.append(pctLabel)

            let row = NSStackView(views: [label, tempField, stepper, pctSlider, pctLabel])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            curveRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: curveRows.widthAnchor).isActive = true
        }

        curveErrorLabel.font = .systemFont(ofSize: 11, weight: .regular)
        curveErrorLabel.textColor = .systemRed
        curveErrorLabel.isHidden = true
        curveRows.addArrangedSubview(curveErrorLabel)

        curveRows.translatesAutoresizingMaskIntoConstraints = false
        curveContainer.addSubview(curveRows)
        NSLayoutConstraint.activate([
            curveRows.leadingAnchor.constraint(equalTo: curveContainer.leadingAnchor),
            curveRows.trailingAnchor.constraint(equalTo: curveContainer.trailingAnchor),
            curveRows.topAnchor.constraint(equalTo: curveContainer.topAnchor),
            curveRows.bottomAnchor.constraint(equalTo: curveContainer.bottomAnchor),
        ])

        let separator = NSBox()
        separator.boxType = .separator

        let rootStack = NSStackView(views: [headerStack, separator, manualContainer, curveContainer])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            rootStack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            headerStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            separator.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            manualContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            curveContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
        ])
    }

    func updateLocalization() {
        modeControl.setLabel(FanControlStrings.tr("Auto", "自动", "自動"), forSegment: 0)
        modeControl.setLabel(FanControlStrings.tr("Manual", "手动", "手動"), forSegment: 1)
        modeControl.setLabel(FanControlStrings.tr("Curve", "曲线", "曲線"), forSegment: 2)
        modeControl.setAccessibilityLabel(
            FanControlStrings.tr("Fan control mode", "风扇控制模式", "風扇控制模式")
        )

        manualTitleLabel.stringValue = FanControlStrings.tr("Target RPM", "目标转速", "目標轉速")
        manualSlider.setAccessibilityLabel(
            FanControlStrings.tr("Manual fan speed slider", "手动风扇转速滑块", "手動風扇轉速滑桿")
        )

        sensorLabel.stringValue = FanControlStrings.tr("Sensor", "传感器", "感測器")
        sensorPopup.setAccessibilityLabel(
            FanControlStrings.tr("Temperature sensor for fan curve", "风扇曲线温度传感器", "風扇曲線溫度感測器")
        )

        let titles = [
            FanControlStrings.tr("Low", "低点", "低點"),
            FanControlStrings.tr("Mid", "中点", "中點"),
            FanControlStrings.tr("High", "高点", "高點"),
        ]
        for idx in 0..<3 {
            pointLabels[idx].stringValue = titles[idx]
            tempSteppers[idx].setAccessibilityLabel(
                "\(titles[idx]) " + FanControlStrings.tr("temperature", "温度", "溫度")
            )
            percentSliders[idx].setAccessibilityLabel(
                "\(titles[idx]) " + FanControlStrings.tr("speed percentage", "转速百分比", "轉速百分比")
            )
        }

        if !curve.isValid {
            curveErrorLabel.stringValue = FanControlStrings.tr(
                "Temperatures must strictly increase (0–120 °C) and percentages must not decrease (0–100%).",
                "温度必须严格递增（0–120 °C），百分比不得递减（0–100%）。",
                "溫度必須嚴格遞增（0–120 °C），百分比不得遞減（0–100%）。"
            )
        }
    }

    func updateFan(_ fan: FanReading, sensorOptions: [(key: String, title: String)], controlsEnabled: Bool) {
        self.minRPM = fan.minRPM
        self.maxRPM = fan.maxRPM
        self.isInteractive = controlsEnabled

        nameLabel.stringValue = fan.name.isEmpty
            ? FanControlStrings.tr("Fan \(fan.id + 1)", "风扇 \(fan.id + 1)", "風扇 \(fan.id + 1)")
            : fan.name
        rpmLabel.stringValue = String(
            format: "%.0f / %.0f–%.0f RPM",
            fan.rpm.isFinite ? fan.rpm : 0,
            fan.minRPM.isFinite ? fan.minRPM : 0,
            fan.maxRPM.isFinite ? fan.maxRPM : 0
        )
        rpmLabel.setAccessibilityLabel("\(nameLabel.stringValue) \(rpmLabel.stringValue)")

        let manager = FanControlManager.shared
        let storedCurve = manager.curve(for: fanID)
        if storedCurve.points.count >= 3 && curve != storedCurve && curve.isValid {
            curve = storedCurve
        }

        let isManual = manager.isManualMode(for: fanID)
        if isManual {
            modeControl.selectedSegment = 1
        } else if storedCurve.enabled {
            modeControl.selectedSegment = 2
        } else if !curve.isValid && modeControl.selectedSegment == 2 {
            // Keep Curve tab visible while the user fixes an invalid curve.
            modeControl.selectedSegment = 2
        } else {
            modeControl.selectedSegment = 0
        }

        modeControl.isEnabled = controlsEnabled
        manualSlider.minValue = fan.minRPM
        manualSlider.maxValue = max(fan.minRPM + 1, fan.maxRPM)
        if !isDraggingManual {
            let target = manager.manualTargetRPM(for: fanID) ?? (fan.rpm.isFinite ? fan.rpm : fan.minRPM)
            let clamped = min(manualSlider.maxValue, max(manualSlider.minValue, target))
            manualSlider.doubleValue = clamped
            manualValueLabel.stringValue = String(format: "%.0f RPM", clamped)
        }
        manualSlider.isEnabled = controlsEnabled && modeControl.selectedSegment == 1

        updateSensorPopup(options: sensorOptions)
        sensorPopup.isEnabled = controlsEnabled

        for idx in 0..<3 where idx < curve.points.count {
            let point = curve.points[idx]
            tempFields[idx].stringValue = String(format: "%.0f °C", point.temperature)
            tempSteppers[idx].doubleValue = point.temperature
            tempSteppers[idx].isEnabled = controlsEnabled
            percentSliders[idx].doubleValue = point.percent
            percentSliders[idx].isEnabled = controlsEnabled
            percentLabels[idx].stringValue = String(format: "%.0f%%", point.percent)
        }

        updateCurveValidationUI()
        manualContainer.isHidden = modeControl.selectedSegment != 1
        curveContainer.isHidden = modeControl.selectedSegment == 1
    }

    private func updateSensorPopup(options: [(key: String, title: String)]) {
        let defaultEntry = (
            key: FanControlConstants.defaultSensorKey,
            title: FanControlStrings.tr("Hottest CPU", "CPU 最高温度", "CPU 最高溫度")
        )
        var merged: [(key: String, title: String)] = [defaultEntry]
        for option in options where option.key != defaultEntry.key {
            merged.append(option)
        }

        let newKeys = merged.map(\.key)
        if newKeys != availableSensorKeys {
            availableSensorKeys = newKeys
            sensorPopup.removeAllItems()
            for item in merged {
                sensorPopup.addItem(withTitle: item.title)
                sensorPopup.lastItem?.representedObject = item.key
            }
        }

        if let matchIndex = availableSensorKeys.firstIndex(of: curve.sensorKey) {
            sensorPopup.selectItem(at: matchIndex)
        } else {
            sensorPopup.selectItem(at: 0)
        }
    }

    private func updateCurveValidationUI() {
        let valid = curve.isValid
        curveErrorLabel.isHidden = valid
        if !valid {
            curveErrorLabel.stringValue = FanControlStrings.tr(
                "Temperatures must strictly increase (0–120 °C) and percentages must not decrease (0–100%).",
                "温度必须严格递增（0–120 °C），百分比不得递减（0–100%）。",
                "溫度必須嚴格遞增（0–120 °C），百分比不得遞減（0–100%）。"
            )
        }
    }

    private func persistCurveIfValid(forceEnable: Bool? = nil) {
        if let forceEnable {
            curve.enabled = forceEnable
        }
        updateCurveValidationUI()
        guard curve.isValid else { return }
        FanControlManager.shared.saveCurve(curve, for: fanID)
    }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        guard isInteractive else { return }
        switch sender.selectedSegment {
        case 0:
            curve.enabled = false
            FanControlManager.shared.setFanAutomatic(fanID: fanID)
        case 1:
            curve.enabled = false
            let rpm = min(maxRPM, max(minRPM, manualSlider.doubleValue))
            manualValueLabel.stringValue = String(format: "%.0f RPM", rpm)
            FanControlManager.shared.setManualFanSpeed(fanID: fanID, rpm: rpm)
        case 2:
            if curve.isValid {
                persistCurveIfValid(forceEnable: true)
            } else {
                updateCurveValidationUI()
            }
        default:
            break
        }
        manualSlider.isEnabled = isInteractive && sender.selectedSegment == 1
        manualContainer.isHidden = sender.selectedSegment != 1
        curveContainer.isHidden = sender.selectedSegment == 1
    }

    @objc private func manualSliderChanged(_ sender: NSSlider) {
        guard isInteractive else { return }
        isDraggingManual = true
        let clamped = min(maxRPM, max(minRPM, sender.doubleValue))
        manualValueLabel.stringValue = String(format: "%.0f RPM", clamped)
        FanControlManager.shared.setManualFanSpeed(fanID: fanID, rpm: clamped)
        if let event = NSApp.currentEvent, event.type == .leftMouseUp {
            isDraggingManual = false
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.isDraggingManual = false
            }
        }
    }

    @objc private func sensorChanged(_ sender: NSPopUpButton) {
        guard let key = sender.selectedItem?.representedObject as? String else { return }
        curve.sensorKey = key
        persistCurveIfValid()
    }

    @objc private func tempStepperChanged(_ sender: NSStepper) {
        let idx = sender.tag
        guard idx >= 0, idx < curve.points.count else { return }
        let temp = round(sender.doubleValue)
        curve.points[idx].temperature = temp
        tempFields[idx].stringValue = String(format: "%.0f °C", temp)
        persistCurveIfValid()
    }

    @objc private func percentSliderChanged(_ sender: NSSlider) {
        let idx = sender.tag
        guard idx >= 0, idx < curve.points.count else { return }
        let pct = round(sender.doubleValue)
        curve.points[idx].percent = pct
        percentLabels[idx].stringValue = String(format: "%.0f%%", pct)
        persistCurveIfValid()
    }
}

public final class FanControlSettingsView: NSView {
    private let snapshotStore: TelemetrySnapshotStore
    private let onToggleDemand: @Sendable (Bool) -> Void

    private var snapshotObserverID: UUID?
    private var configObserverID: UUID?
    private var stateObserverID: UUID?
    private var demandActive = false
    private var isUpdatingSwitch = false
    private var latestSnapshot: TelemetrySnapshot
    private var installState: FanControlInstallState

    private let scrollView = NSScrollView()
    private let documentView = FlippedDocumentView()
    private let contentStack = NSStackView()

    // Empty state (fanless / no controllable fans)
    private let emptyContainer = NSView()
    private let emptyIconView = NSImageView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptySubtitleLabel = NSTextField(wrappingLabelWithString: "")

    // Active state header card
    private let headerCard = NSView()
    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let headerSubtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let enableSwitch = NSSwitch()
    private let statusDot = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let openLoginItemsButton = NSButton(title: "", target: nil, action: nil)

    // Per-fan cards
    private let fansStack = NSStackView()
    private var fanCards: [Int: FanCardView] = [:]
    private var displayedFanIDs: [Int] = []

    public static func makeView(
        snapshotStore: TelemetrySnapshotStore,
        onToggleDemand: @escaping @Sendable (Bool) -> Void
    ) -> NSView {
        FanControlSettingsView(snapshotStore: snapshotStore, onToggleDemand: onToggleDemand)
    }

    public init(
        snapshotStore: TelemetrySnapshotStore,
        onToggleDemand: @escaping @Sendable (Bool) -> Void
    ) {
        self.snapshotStore = snapshotStore
        self.onToggleDemand = onToggleDemand
        self.latestSnapshot = snapshotStore.snapshot
        self.installState = FanControlManager.shared.refreshInstallState()
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 420))
        setupLayout()
        installObservers()
        refreshUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let id = snapshotObserverID {
            snapshotStore.removeListener(id)
        }
        if let id = configObserverID {
            AppConfigStore.shared.removeObserver(id)
        }
        if let id = stateObserverID {
            FanControlManager.shared.removeStateObserver(id)
        }
        if demandActive {
            onToggleDemand(false)
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let shouldDemand = (window != nil)
        if shouldDemand != demandActive {
            demandActive = shouldDemand
            onToggleDemand(shouldDemand)
        }
        if shouldDemand {
            installState = FanControlManager.shared.refreshInstallState()
            latestSnapshot = snapshotStore.snapshot
            refreshUI()
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        headerCard.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        headerCard.layer?.borderColor = NSColor.separatorColor.cgColor
        updateStatusAppearance()
    }

    private func setupLayout() {
        translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(contentStack)

        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -16),
            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 16),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -16),
        ])

        setupEmptyState()
        setupHeaderCard()

        fansStack.orientation = .vertical
        fansStack.alignment = .leading
        fansStack.spacing = 10
        fansStack.translatesAutoresizingMaskIntoConstraints = false

        contentStack.addArrangedSubview(emptyContainer)
        contentStack.addArrangedSubview(headerCard)
        contentStack.addArrangedSubview(fansStack)

        NSLayoutConstraint.activate([
            emptyContainer.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            headerCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            fansStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
        ])
    }

    private func setupEmptyState() {
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 36, weight: .light)
        emptyIconView.image = NSImage(systemSymbolName: "fan.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig)
        emptyIconView.contentTintColor = .secondaryLabelColor
        emptyIconView.translatesAutoresizingMaskIntoConstraints = false

        emptyTitleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyTitleLabel.textColor = .labelColor
        emptyTitleLabel.alignment = .center

        emptySubtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        emptySubtitleLabel.textColor = .secondaryLabelColor
        emptySubtitleLabel.alignment = .center
        emptySubtitleLabel.maximumNumberOfLines = 4
        emptySubtitleLabel.preferredMaxLayoutWidth = 380

        let stack = NSStackView(views: [emptyIconView, emptyTitleLabel, emptySubtitleLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        emptyContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            emptyContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),
            stack.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyContainer.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyContainer.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: emptyContainer.trailingAnchor, constant: -24),
        ])
    }

    private func setupHeaderCard() {
        headerCard.translatesAutoresizingMaskIntoConstraints = false
        headerCard.wantsLayer = true
        headerCard.layer?.cornerRadius = 10
        headerCard.layer?.borderWidth = 1
        headerCard.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        headerCard.layer?.borderColor = NSColor.separatorColor.cgColor

        headerTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headerTitleLabel.textColor = .labelColor

        headerSubtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        headerSubtitleLabel.textColor = .secondaryLabelColor
        headerSubtitleLabel.maximumNumberOfLines = 2

        let titleStack = NSStackView(views: [headerTitleLabel, headerSubtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2

        enableSwitch.controlSize = .regular
        enableSwitch.target = self
        enableSwitch.action = #selector(enableSwitchChanged(_:))

        let topRow = NSStackView(views: [titleStack, NSView(), enableSwitch])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 12

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 8).isActive = true

        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor

        openLoginItemsButton.bezelStyle = .rounded
        openLoginItemsButton.controlSize = .small
        openLoginItemsButton.target = self
        openLoginItemsButton.action = #selector(openLoginItemsTapped(_:))
        openLoginItemsButton.isHidden = true

        let statusRow = NSStackView(views: [statusDot, statusLabel, NSView(), openLoginItemsButton])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6

        let stack = NSStackView(views: [topRow, statusRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        headerCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: headerCard.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: headerCard.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: headerCard.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: -12),
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func installObservers() {
        snapshotObserverID = snapshotStore.addListener { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self else { return }
                self.latestSnapshot = snapshot
                self.refreshUI()
            }
        }

        configObserverID = AppConfigStore.shared.addObserver { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshUI()
            }
        }

        stateObserverID = FanControlManager.shared.addStateObserver { [weak self] newState in
            DispatchQueue.main.async {
                guard let self else { return }
                self.installState = newState
                self.refreshUI()
            }
        }
    }

    private func refreshUI() {
        let fans = (latestSnapshot.sensors?.fans ?? []).filter {
            $0.minRPM.isFinite && $0.maxRPM.isFinite && $0.maxRPM > $0.minRPM && $0.maxRPM > 0
        }
        let hasFans = FanControlManager.shared.hasControllableFans(fans)

        updateLocalizedStrings()

        emptyContainer.isHidden = hasFans
        headerCard.isHidden = !hasFans
        fansStack.isHidden = !hasFans

        guard hasFans else { return }

        let enabled = AppConfigStore.shared.config.fanControlEnabled
        isUpdatingSwitch = true
        enableSwitch.state = (enabled && installState == .installed) || installState == .requiresApproval ? .on : .off
        isUpdatingSwitch = false

        updateStatusAppearance()

        let fanIDs = fans.map(\.id)
        if fanIDs != displayedFanIDs {
            rebuildFanCards(for: fans)
            displayedFanIDs = fanIDs
        }

        let sensorOptions = (latestSnapshot.sensors?.temperatures ?? []).map {
            (key: $0.key, title: "\($0.name) (\($0.key))")
        }
        let controlsEnabled = enabled && installState == .installed

        for fan in fans {
            if let card = fanCards[fan.id] {
                card.updateLocalization()
                card.updateFan(fan, sensorOptions: sensorOptions, controlsEnabled: controlsEnabled)
            }
        }
    }

    private func rebuildFanCards(for fans: [FanReading]) {
        for view in fansStack.arrangedSubviews {
            fansStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        fanCards.removeAll()

        for fan in fans {
            let card = FanCardView(fan: fan, initialCurve: FanControlManager.shared.curve(for: fan.id))
            fanCards[fan.id] = card
            fansStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: fansStack.widthAnchor).isActive = true
        }
    }

    private func updateLocalizedStrings() {
        emptyTitleLabel.stringValue = FanControlStrings.tr(
            "No Controllable Fans Detected",
            "未检测到可控风扇",
            "未偵測到可控風扇"
        )
        emptySubtitleLabel.stringValue = FanControlStrings.tr(
            "This Mac is fanless or does not expose writable SMC fan controls. Fan Control remains completely inactive with zero background overhead.",
            "此 Mac 为无风扇设计或未开放可写 SMC 风扇控制接口。风扇控制将保持完全停用，零后台开销。",
            "此 Mac 為無風扇設計或未開放可寫 SMC 風扇控制介面。風扇控制將保持完全停用，零背景開銷。"
        )
        emptyIconView.setAccessibilityLabel(emptyTitleLabel.stringValue)

        headerTitleLabel.stringValue = FanControlStrings.tr(
            "One-Click Install & Enable Fan Control",
            "一键安装并启用风扇控制",
            "一鍵安裝並啟用風扇控制"
        )
        headerSubtitleLabel.stringValue = FanControlStrings.tr(
            "Installs the privileged SMC helper daemon via SMAppService. Disabling restores automatic macOS cooling.",
            "通过 SMAppService 安装特权 SMC 辅助守护进程。停用后将自动恢复 macOS 系统温控。",
            "透過 SMAppService 安裝特權 SMC 輔助守護進程。停用後將自動恢復 macOS 系統溫控。"
        )
        enableSwitch.setAccessibilityLabel(headerTitleLabel.stringValue)

        openLoginItemsButton.title = FanControlStrings.tr(
            "Open Login Items",
            "打开登录项设置",
            "打開登入項目設定"
        )
        openLoginItemsButton.setAccessibilityLabel(openLoginItemsButton.title)
    }

    private func updateStatusAppearance() {
        let color: NSColor
        let text: String
        var showLoginItems = false

        switch installState {
        case .installed:
            if AppConfigStore.shared.config.fanControlEnabled {
                color = .systemGreen
                text = FanControlStrings.tr("Helper installed & active", "辅助进程已安装并启用", "輔助進程已安裝並啟用")
            } else {
                color = .tertiaryLabelColor
                text = FanControlStrings.tr("Helper installed (paused)", "辅助进程已安装（已暂停）", "輔助進程已安裝（已暫停）")
            }
        case .requiresApproval:
            color = .systemOrange
            text = FanControlStrings.tr(
                "Approval required in Login Items",
                "请在系统设置 → 登录项中允许",
                "請在系統設定 → 登入項目中允許"
            )
            showLoginItems = true
        case .notInstalled:
            color = .tertiaryLabelColor
            text = FanControlStrings.tr("Not installed", "未安装", "未安裝")
        case .notSupported:
            color = .tertiaryLabelColor
            text = FanControlStrings.tr("Helper daemon plist not found in app bundle", "应用包中未包含辅助守护进程配置", "應用程式包中未包含輔助守護進程設定")
        case .error(let message):
            color = .systemRed
            text = FanControlStrings.tr("Error: \(message)", "错误：\(message)", "錯誤：\(message)")
        }

        statusDot.layer?.backgroundColor = color.cgColor
        statusLabel.stringValue = text
        statusLabel.setAccessibilityLabel(text)
        statusDot.setAccessibilityLabel(text)
        openLoginItemsButton.isHidden = !showLoginItems
    }

    @objc private func enableSwitchChanged(_ sender: NSSwitch) {
        guard !isUpdatingSwitch else { return }
        if sender.state == .on {
            FanControlManager.shared.installAndEnable { [weak self] state in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.installState = state
                    self.refreshUI()
                }
            }
        } else {
            FanControlManager.shared.uninstallAndDisable { [weak self] state in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.installState = state
                    self.refreshUI()
                }
            }
        }
    }

    @objc private func openLoginItemsTapped(_ sender: NSButton) {
        FanControlManager.shared.openLoginItemsSettings()
    }
}
