import AppKit
import StatCore

/// Lazy 3-step visual Onboarding & Setup Guide window.
/// Lets users preview every menu bar icon visually, pick a preset, learn native macOS controls,
/// and optionally toggle local Prometheus/OTLP API. Completely released on close.
public final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private let actions: StatUIActions
    private let onClose: (() -> Void)?
    private let contentHost = NSView()
    private let previewStrip = LiveMenuBarPreviewStrip(isDark: true)
    private let stepDots = NSStackView()
    private let backButton = NSButton()
    private let nextButton = NSButton()
    private var currentStep = 0
    private var configObserverID: UUID?

    public init(actions: StatUIActions, onClose: (() -> Void)? = nil) {
        self.actions = actions
        self.onClose = onClose

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 540),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = L("onboarding.title")
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        win.delegate = self

        buildChrome()
        renderStep()

        configObserverID = AppConfigStore.shared.addObserver { [weak self] cfg in
            DispatchQueue.main.async {
                self?.previewStrip.refresh(config: cfg, snapshot: TelemetrySnapshotStore.shared.snapshot)
            }
        }
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func windowWillClose(_ notification: Notification) {
        if let id = configObserverID {
            AppConfigStore.shared.removeObserver(id)
            configObserverID = nil
        }
        window?.contentView = nil
        onClose?()
    }

    private func buildChrome() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false

        contentHost.translatesAutoresizingMaskIntoConstraints = false
        stepDots.translatesAutoresizingMaskIntoConstraints = false
        stepDots.orientation = .horizontal
        stepDots.spacing = 6
        stepDots.alignment = .centerY

        backButton.title = L("onboarding.back")
        backButton.bezelStyle = .rounded
        backButton.target = self
        backButton.action = #selector(goBack)

        nextButton.title = L("onboarding.next")
        nextButton.bezelStyle = .rounded
        nextButton.keyEquivalent = "\r"
        nextButton.target = self
        nextButton.action = #selector(goNext)

        let footer = NSStackView(views: [stepDots, NSView(), backButton, nextButton])
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 10

        let divider = HIGTheme.makeDivider()
        root.addSubview(contentHost)
        root.addSubview(divider)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            contentHost.topAnchor.constraint(equalTo: root.topAnchor, constant: 36),
            contentHost.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            contentHost.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            contentHost.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -14),

            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])

        window?.contentView = root
    }

    private func renderStep() {
        for s in contentHost.subviews { s.removeFromSuperview() }
        for v in stepDots.arrangedSubviews {
            stepDots.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        for i in 0..<3 {
            let dot = NSView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3.5
            dot.layer?.backgroundColor = (i == currentStep ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: i == currentStep ? 18 : 7),
                dot.heightAnchor.constraint(equalToConstant: 7),
            ])
            stepDots.addArrangedSubview(dot)
        }

        backButton.isHidden = currentStep == 0
        nextButton.title = currentStep == 2 ? L("onboarding.finish") : L("onboarding.next")

        let view: NSView
        switch currentStep {
        case 0: view = makeStep1IconsAndPresets()
        case 1: view = makeStep2NativeAndFan()
        default: view = makeStep3FinishAndAPI()
        }

        view.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: contentHost.topAnchor),
            view.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
        ])
    }

    private func makeStep1IconsAndPresets() -> NSView {
        let wrap = NSStackView()
        wrap.orientation = .vertical
        wrap.alignment = .leading
        wrap.spacing = 10

        let title = HIGTheme.makeLabel(L("onboarding.step1.title"), font: HIGTheme.titleFont(19, weight: .semibold))
        let sub = HIGTheme.makeLabel(L("onboarding.step1.subtitle"), font: HIGTheme.bodyFont(12), color: .secondaryLabelColor)
        wrap.addArrangedSubview(title)
        wrap.addArrangedSubview(sub)

        let previewLabel = HIGTheme.makeLabel(L("settings.modules.livePreview"), font: HIGTheme.captionFont(11, weight: .semibold), color: .secondaryLabelColor)
        wrap.addArrangedSubview(previewLabel)
        previewStrip.refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
        wrap.addArrangedSubview(previewStrip)
        previewStrip.widthAnchor.constraint(equalTo: wrap.widthAnchor).isActive = true

        // One-click presets
        let p1 = NSButton(title: L("onboarding.preset.classic"), target: self, action: #selector(applyPresetClassic))
        let p2 = NSButton(title: L("onboarding.preset.pro"), target: self, action: #selector(applyPresetPro))
        let p3 = NSButton(title: L("onboarding.preset.minimal"), target: self, action: #selector(applyPresetMinimal))
        for b in [p1, p2, p3] { b.bezelStyle = .rounded; b.controlSize = .small }
        let presetRow = NSStackView(views: [p1, p2, p3, NSView()])
        presetRow.orientation = .horizontal
        presetRow.spacing = 8
        wrap.addArrangedSubview(presetRow)

        // Scrollable visual thumbnail picker
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder

        let doc = OnboardingFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        let list = NSStackView()
        list.translatesAutoresizingMaskIntoConstraints = false
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        doc.addSubview(list)
        scroll.documentView = doc

        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: doc.topAnchor, constant: 2),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -6),
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -8),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])

        let cfg = AppConfigStore.shared.config
        let order: [ModuleID] = [.cpu, .gpu, .ram, .disk, .net, .battery, .sensors, .clock, .bluetooth]
        for mod in order {
            let mc = cfg.module(mod)
            let card = HIGTheme.makeCardView(cornerRadius: 10)
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8

            let check = NSButton(checkboxWithTitle: moduleDisplayName(mod), target: self, action: #selector(toggleModule(_:)))
            check.state = mc.enabled ? .on : .off
            check.font = HIGTheme.bodyFont(12.5, weight: .semibold)
            check.tag = ModuleID.allCases.firstIndex(of: mod) ?? 0
            check.widthAnchor.constraint(equalToConstant: 92).isActive = true
            row.addArrangedSubview(check)

            let styles = WidgetStyleCatalog.supportedStyles(for: mod)
            let tileRow = row
            for st in styles {
                let tile = StyleThumbnailButton(module: mod, style: st, config: mc, compact: cfg.compactMode, isDark: true)
                tile.isSelected = (mc.widgetStyle == st)
                tile.onSelect = { [weak self, weak tileRow, weak check] in
                    AppConfigStore.shared.update { c in
                        var m = c.module(mod)
                        m.widgetStyle = st
                        m.enabled = true
                        c.setModule(mod, m)
                    }
                    check?.state = .on
                    if let tileRow {
                        for case let t as StyleThumbnailButton in tileRow.arrangedSubviews {
                            t.isSelected = (t.style == st)
                        }
                    }
                    self?.previewStrip.refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
                }
                row.addArrangedSubview(tile)
            }
            row.addArrangedSubview(NSView())
            card.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
                row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
                row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
                row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            ])
            list.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }

        wrap.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: wrap.widthAnchor).isActive = true
        return wrap
    }

    private func makeStep2NativeAndFan() -> NSView {
        let wrap = NSStackView()
        wrap.orientation = .vertical
        wrap.alignment = .leading
        wrap.spacing = 14

        wrap.addArrangedSubview(HIGTheme.makeLabel(L("onboarding.step2.title"), font: HIGTheme.titleFont(19, weight: .semibold)))
        wrap.addArrangedSubview(HIGTheme.makeLabel(L("onboarding.step2.subtitle"), font: HIGTheme.bodyFont(12), color: .secondaryLabelColor))

        wrap.addArrangedSubview(makeTipCard(
            symbol: "menubar.rectangle",
            tint: .systemBlue,
            title: L("onboarding.tip.menubar.title"),
            body: L("onboarding.tip.menubar.body"),
            buttonTitle: L("settings.menubar.openSystemSettings"),
            action: #selector(openSystemMenuBarSettings)
        ))

        let fanAvailable = actions.hasControllableFans?() ?? false
        wrap.addArrangedSubview(makeTipCard(
            symbol: fanAvailable ? "fanblades" : "fan.slash",
            tint: fanAvailable ? .systemTeal : .secondaryLabelColor,
            title: L("onboarding.tip.fan.title"),
            body: fanAvailable ? L("onboarding.tip.fan.bodyAvailable") : L("onboarding.tip.fan.bodyFanless"),
            buttonTitle: fanAvailable ? L("onboarding.tip.fan.open") : nil,
            action: #selector(openFanSettings)
        ))

        wrap.addArrangedSubview(makeTipCard(
            symbol: "hand.draw",
            tint: .systemOrange,
            title: L("onboarding.tip.reorder.title"),
            body: L("onboarding.tip.reorder.body"),
            buttonTitle: nil,
            action: nil
        ))

        wrap.addArrangedSubview(NSView())
        return wrap
    }

    private func makeStep3FinishAndAPI() -> NSView {
        let wrap = NSStackView()
        wrap.orientation = .vertical
        wrap.alignment = .leading
        wrap.spacing = 14

        wrap.addArrangedSubview(HIGTheme.makeLabel(L("onboarding.step3.title"), font: HIGTheme.titleFont(19, weight: .semibold)))
        wrap.addArrangedSubview(HIGTheme.makeLabel(L("onboarding.step3.subtitle"), font: HIGTheme.bodyFont(12), color: .secondaryLabelColor))

        let cfg = AppConfigStore.shared.config
        let apiCard = HIGTheme.makeCardView(cornerRadius: 10)
        let inner = NSStackView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 8

        let apiCheck = NSButton(checkboxWithTitle: L("onboarding.step3.apiToggle"), target: self, action: #selector(toggleLocalAPI(_:)))
        apiCheck.state = cfg.api.unixSocketEnabled ? .on : .off
        apiCheck.font = HIGTheme.bodyFont(12.5, weight: .semibold)
        inner.addArrangedSubview(apiCheck)

        let apiHint = HIGTheme.makeLabel(L("onboarding.step3.apiHint"), font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor)
        apiHint.maximumNumberOfLines = 3
        inner.addArrangedSubview(apiHint)

        apiCard.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: apiCard.topAnchor, constant: 12),
            inner.bottomAnchor.constraint(equalTo: apiCard.bottomAnchor, constant: -12),
            inner.leadingAnchor.constraint(equalTo: apiCard.leadingAnchor, constant: 14),
            inner.trailingAnchor.constraint(equalTo: apiCard.trailingAnchor, constant: -14),
        ])
        wrap.addArrangedSubview(apiCard)
        apiCard.widthAnchor.constraint(equalTo: wrap.widthAnchor).isActive = true

        wrap.addArrangedSubview(makeTipCard(
            symbol: "checkmark.seal.fill",
            tint: .systemGreen,
            title: L("onboarding.step3.readyTitle"),
            body: L("onboarding.step3.readyBody"),
            buttonTitle: nil,
            action: nil
        ))

        wrap.addArrangedSubview(NSView())
        return wrap
    }

    private func makeTipCard(symbol: String, tint: NSColor, title: String, body: String, buttonTitle: String?, action: Selector?) -> NSView {
        let card = HIGTheme.makeCardView(cornerRadius: 10)
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = HIGTheme.symbol(symbol, size: 20, weight: .semibold, color: tint)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 28),
            icon.heightAnchor.constraint(equalToConstant: 28),
        ])

        let textStack = NSStackView()
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.addArrangedSubview(HIGTheme.makeLabel(title, font: HIGTheme.bodyFont(13, weight: .semibold)))
        let bodyLabel = HIGTheme.makeLabel(body, font: HIGTheme.captionFont(11.5), color: .secondaryLabelColor)
        bodyLabel.maximumNumberOfLines = 4
        textStack.addArrangedSubview(bodyLabel)

        let row = NSStackView(views: [icon, textStack, NSView()])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12

        if let buttonTitle, let action {
            let btn = NSButton(title: buttonTitle, target: self, action: action)
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            row.addArrangedSubview(btn)
        }

        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
        ])
        card.widthAnchor.constraint(equalToConstant: 632).isActive = true
        return card
    }

    // MARK: - Actions

    @objc private func goBack() {
        guard currentStep > 0 else { return }
        currentStep -= 1
        renderStep()
    }

    @objc private func goNext() {
        if currentStep < 2 {
            currentStep += 1
            renderStep()
        } else {
            AppConfigStore.shared.update { $0.hasCompletedOnboarding = true }
            close()
        }
    }

    @objc private func toggleModule(_ sender: NSButton) {
        let mod = ModuleID.allCases[sender.tag]
        AppConfigStore.shared.update { cfg in
            var mc = cfg.module(mod)
            mc.enabled = (sender.state == .on)
            cfg.setModule(mod, mc)
        }
    }

    @objc private func applyPresetClassic() {
        applyPreset(enabled: [.cpu, .gpu, .ram, .disk, .net, .battery, .clock], styles: [
            .cpu: .lineChart, .gpu: .lineChart, .ram: .pieChart, .disk: .barChart, .net: .speed, .battery: .batteryVertical, .clock: .clock,
        ])
    }

    @objc private func applyPresetPro() {
        applyPreset(enabled: [.cpu, .gpu, .ram, .disk, .net, .battery, .sensors, .clock], styles: [
            .cpu: .barChart, .gpu: .lineChart, .ram: .barChart, .disk: .barChart, .net: .speed, .battery: .battery, .sensors: .mini, .clock: .clock,
        ])
    }

    @objc private func applyPresetMinimal() {
        applyPreset(enabled: [.cpu, .ram, .net, .battery], styles: [
            .cpu: .mini, .ram: .pieChart, .net: .speed, .battery: .batteryVertical,
        ])
    }

    private func applyPreset(enabled: Set<ModuleID>, styles: [ModuleID: WidgetStyle]) {
        AppConfigStore.shared.update { cfg in
            for mod in ModuleID.allCases {
                var mc = cfg.module(mod)
                mc.enabled = enabled.contains(mod)
                if let st = styles[mod] { mc.widgetStyle = st }
                cfg.setModule(mod, mc)
            }
        }
        renderStep()
    }

    @objc private func toggleLocalAPI(_ sender: NSButton) {
        AppConfigStore.shared.update { cfg in
            cfg.api.unixSocketEnabled = (sender.state == .on)
        }
    }

    @objc private func openSystemMenuBarSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.dock",
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) { return }
        }
    }

    @objc private func openFanSettings() {
        actions.onOpenSettings?("fan")
    }
}

private final class OnboardingFlippedView: NSView {
    override var isFlipped: Bool { true }
}
