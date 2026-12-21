import AppKit
import StatCore

/// Defines sensible widget styles per module, dimension ranges, rich sample snapshots,
/// and reusable 2× Retina thumbnail pickers + live menu bar preview strip.
public enum WidgetStyleCatalog {
    public static func supportedStyles(for module: ModuleID) -> [WidgetStyle] {
        switch module {
        case .cpu: return [.lineChart, .barChart, .mini]
        case .gpu: return [.lineChart, .mini]
        case .ram: return [.pieChart, .lineChart, .barChart, .mini]
        case .disk: return [.barChart, .speed, .mini]
        case .net: return [.speed, .lineChart]
        case .battery: return [.batteryVertical, .battery, .mini]
        case .sensors: return [.mini, .lineChart]
        case .clock: return [.clock]
        case .bluetooth: return [.mini]
        }
    }

    public static func supportedColorModes(for module: ModuleID) -> [WidgetColorMode] {
        switch module {
        case .clock, .bluetooth:
            return [.monochrome, .accent]
        case .ram, .net, .battery, .sensors:
            return [.semantic, .utilization, .accent, .monochrome]
        case .cpu, .gpu, .disk:
            return [.utilization, .semantic, .accent, .monochrome]
        }
    }

    public static func dimensionRange(for module: ModuleID, style: WidgetStyle) -> ClosedRange<Int>? {
        switch style {
        case .lineChart:
            return 16...60
        case .barChart:
            return module == .disk ? (6...20) : (12...64)
        case .pieChart:
            return 13...20
        case .batteryVertical:
            return 9...18
        case .battery:
            return 20...34
        case .speed:
            return 28...64
        case .clock:
            return 8...12
        default:
            return nil
        }
    }

    public static func defaultDimension(for module: ModuleID, style: WidgetStyle, compact: Bool) -> Int {
        switch style {
        case .lineChart:
            return compact ? 24 : 32
        case .barChart:
            return module == .disk ? (compact ? 8 : 10) : (compact ? 22 : 28)
        case .pieChart:
            return compact ? 17 : 19
        case .batteryVertical:
            return compact ? 12 : 14
        case .battery:
            return compact ? 24 : 28
        case .speed:
            return 38
        case .clock:
            return compact ? 9 : 10
        default:
            return 0
        }
    }

    public static func supportsVerticalLabel(module: ModuleID, style: WidgetStyle) -> Bool {
        switch style {
        case .lineChart, .barChart, .pieChart, .mini, .stack:
            return module != .clock
        default:
            return false
        }
    }

    public static func colorModeName(_ mode: WidgetColorMode) -> String {
        L("color.\(mode.rawValue)")
    }

    public static func styleCaption(module: ModuleID, style: WidgetStyle) -> String {
        switch (module, style) {
        case (.disk, .barChart): return L("style.caption.diskBar")
        case (.cpu, .barChart): return L("style.caption.cpuBar")
        case (.ram, .barChart): return L("style.caption.ramBar")
        case (.net, .speed): return L("style.caption.netSpeed")
        case (.disk, .speed): return L("style.caption.diskSpeed")
        case (.ram, .pieChart): return L("style.caption.ring")
        case (.battery, .batteryVertical): return L("style.caption.batteryVertical")
        case (.battery, .battery): return L("style.caption.batteryIcon")
        case (.sensors, .mini): return L("style.caption.tempValue")
        case (.clock, .clock): return L("style.caption.clockTwoRow")
        default: return widgetStyleDisplayName(style)
        }
    }

    public static func previewSnapshot(merging live: TelemetrySnapshot) -> TelemetrySnapshot {
        var snap = live
        if snap.timestamp <= 0 {
            snap.timestamp = Date().timeIntervalSince1970
        }
        if snap.cpu == nil {
            snap.cpu = CPUSnapshot(
                totalRatio: 0.28, userRatio: 0.19, systemRatio: 0.09, idleRatio: 0.72,
                perCore: [0.18, 0.42, 0.65, 0.84, 0.22, 0.48, 0.14, 0.34]
            )
        }
        if snap.gpu == nil {
            snap.gpu = GPUSnapshot(name: "GPU", utilizationRatio: 0.36)
        }
        if snap.ram == nil {
            snap.ram = RAMSnapshot(
                usedBytes: 11_200_000_000, activeBytes: 5_200_000_000,
                wiredBytes: 2_800_000_000, compressedBytes: 3_200_000_000,
                totalBytes: 16_000_000_000, appBytes: 5_200_000_000, cacheBytes: 1_800_000_000
            )
        }
        if snap.disk == nil {
            snap.disk = DiskSnapshot(
                volumes: [VolumeMetrics(id: "root", name: "SSD", mountPoint: "/", totalBytes: 500_000_000_000, freeBytes: 160_000_000_000)],
                readBytesPerSec: 12_400_000, writeBytesPerSec: 3_200_000
            )
        }
        if snap.net == nil {
            snap.net = NetSnapshot(interfaceName: "en0", isUp: true, isWiFi: true, rxBytesPerSec: 128_000, txBytesPerSec: 4_096)
        }
        if snap.battery == nil || snap.battery?.present == false {
            snap.battery = BatterySnapshot(present: true, chargeRatio: 0.76, isCharging: true, isPluggedIn: true)
        }
        if snap.sensors == nil || (snap.sensors?.hottestCPUC ?? 0) <= 0 {
            snap.sensors = SensorsSnapshot(hottestCPUC: 58.0)
        }
        if snap.bluetooth == nil {
            snap.bluetooth = BluetoothSnapshot(devices: [BluetoothDeviceEntry(address: "00", name: "Trackpad", isConnected: true, batteryPercent: 85)])
        }
        return snap
    }

    public static func sampleSeries(for module: ModuleID) -> [Float] {
        switch module {
        case .cpu: return [0.16, 0.28, 0.22, 0.36, 0.62, 0.42, 0.26, 0.44, 0.30, 0.28]
        case .gpu: return [0.08, 0.16, 0.28, 0.40, 0.64, 0.42, 0.24, 0.38, 0.36, 0.36]
        case .ram: return [0.58, 0.62, 0.64, 0.66, 0.67, 0.68, 0.69, 0.69, 0.70, 0.70]
        case .net: return [12_000, 48_000, 128_000, 96_000, 210_000, 160_000, 88_000, 140_000, 128_000]
        case .sensors: return [0.42, 0.48, 0.50, 0.54, 0.58, 0.56, 0.52, 0.55, 0.58, 0.58]
        default: return [0.3, 0.4, 0.35, 0.5, 0.45, 0.6, 0.52, 0.48]
        }
    }

    public static func tintedImage(_ image: NSImage, isDark: Bool) -> NSImage {
        guard image.isTemplate else { return image }
        let scale: CGFloat = 2.0
        let size = image.size
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(ceil(size.width * scale))),
            pixelsHigh: max(1, Int(ceil(size.height * scale))),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return image }
        rep.size = size
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let color: NSColor = isDark ? .white : .black
        color.set()
        NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .destinationIn, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: size)
        out.addRepresentation(rep)
        return out
    }
}

/// Interactive card button displaying a live 2× Retina thumbnail of a menu bar style.
public final class StyleThumbnailButton: NSControl {
    public let module: ModuleID
    public let style: WidgetStyle
    public var isSelected: Bool = false {
        didSet { updateBorder() }
    }
    public var onSelect: (() -> Void)?

    private let pillView = NSView()
    private let previewImage = NSImageView()
    private let captionLabel = HIGTheme.makeLabel("", font: HIGTheme.captionFont(10.5, weight: .medium), color: .secondaryLabelColor, alignment: .center)
    private let isDark: Bool
    private let renderer = MenuBarRenderer()
    private var pillWidthConstraint: NSLayoutConstraint?
    private var buttonWidthConstraint: NSLayoutConstraint?

    public init(module: ModuleID, style: WidgetStyle, config: ModuleConfig, compact: Bool, isDark: Bool) {
        self.module = module
        self.style = style
        self.isDark = isDark
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1.5

        pillView.translatesAutoresizingMaskIntoConstraints = false
        pillView.wantsLayer = true
        pillView.layer?.cornerRadius = 5
        pillView.layer?.backgroundColor = isDark
            ? NSColor(srgbRed: 0.08, green: 0.13, blue: 0.22, alpha: 1.0).cgColor
            : NSColor(srgbRed: 0.91, green: 0.93, blue: 0.96, alpha: 1.0).cgColor

        previewImage.translatesAutoresizingMaskIntoConstraints = false
        previewImage.imageScaling = .scaleNone
        captionLabel.stringValue = WidgetStyleCatalog.styleCaption(module: module, style: style)
        captionLabel.lineBreakMode = .byTruncatingTail

        pillView.addSubview(previewImage)
        addSubview(pillView)
        addSubview(captionLabel)

        refreshPreview(config: config, compact: compact)

        let minPillW = max(52, (previewImage.image?.size.width ?? 36) + 14)
        let pillWC = pillView.widthAnchor.constraint(greaterThanOrEqualToConstant: minPillW)
        let btnWC = widthAnchor.constraint(greaterThanOrEqualToConstant: max(68, minPillW + 10))
        self.pillWidthConstraint = pillWC
        self.buttonWidthConstraint = btnWC
        NSLayoutConstraint.activate([
            pillView.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            pillView.centerXAnchor.constraint(equalTo: centerXAnchor),
            pillView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            pillView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            pillWC,
            pillView.heightAnchor.constraint(equalToConstant: 28),

            previewImage.centerXAnchor.constraint(equalTo: pillView.centerXAnchor),
            previewImage.centerYAnchor.constraint(equalTo: pillView.centerYAnchor),

            captionLabel.topAnchor.constraint(equalTo: pillView.bottomAnchor, constant: 4),
            captionLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            captionLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            btnWC,
        ])

        setAccessibilityRole(.button)
        setAccessibilityLabel("\(moduleDisplayName(module)): \(captionLabel.stringValue)")
        updateBorder()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func refreshPreview(config: ModuleConfig, compact: Bool) {
        var previewCfg = config
        previewCfg.widgetStyle = style
        renderer.invalidateAll()
        let snap = WidgetStyleCatalog.previewSnapshot(merging: TelemetrySnapshotStore.shared.snapshot)
        let liveSeries = TelemetrySnapshotStore.shared.series("\(module.rawValue).total")
        let series = liveSeries.isEmpty ? WidgetStyleCatalog.sampleSeries(for: module) : liveSeries
        if let out = renderer.renderIfDirty(
            module: module, config: previewCfg, snapshot: snap, series: series,
            appConfig: AppConfigStore.shared.config,
            compact: compact, backingScaleFactor: 2.0, isDarkMenuBar: isDark, paused: false
        ) {
            previewImage.image = WidgetStyleCatalog.tintedImage(out.image, isDark: isDark)
            let minPillW = max(52, out.image.size.width + 14)
            pillWidthConstraint?.constant = minPillW
            buttonWidthConstraint?.constant = max(68, minPillW + 10)
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        if isSelected {
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
            captionLabel.textColor = .labelColor
        } else {
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
            layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.45).cgColor
            captionLabel.textColor = .secondaryLabelColor
        }
    }

    public override func mouseDown(with event: NSEvent) {
        onSelect?()
        sendAction(action, to: target)
    }
}

/// Horizontal strip showing a realistic live preview of all enabled menu bar items + total width.
public final class LiveMenuBarPreviewStrip: NSView {
    private let row = NSStackView()
    private let widthLabel = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(10, weight: .medium))
    private let renderer = MenuBarRenderer()
    private let isDarkBar: Bool

    public init(isDark: Bool = true) {
        self.isDarkBar = isDark
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = isDark
            ? NSColor(srgbRed: 0.07, green: 0.13, blue: 0.24, alpha: 1.0).cgColor
            : NSColor(srgbRed: 0.90, green: 0.92, blue: 0.95, alpha: 1.0).cgColor
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

        widthLabel.textColor = isDark ? NSColor.white.withAlphaComponent(0.50) : NSColor.secondaryLabelColor

        row.translatesAutoresizingMaskIntoConstraints = false
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        addSubview(widthLabel)
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            widthLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            widthLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: widthLabel.trailingAnchor, constant: 10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        refresh(config: AppConfigStore.shared.config, snapshot: TelemetrySnapshotStore.shared.snapshot)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func refresh(config: AppConfig, snapshot: TelemetrySnapshot) {
        for v in row.arrangedSubviews {
            row.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        renderer.invalidateAll()
        let previewSnap = WidgetStyleCatalog.previewSnapshot(merging: snapshot)
        let order: [ModuleID] = [.cpu, .gpu, .ram, .disk, .net, .battery, .sensors, .bluetooth, .clock]
        let enabled = order.filter { config.module($0).enabled }
        if enabled.isEmpty {
            let empty = HIGTheme.makeLabel(L("dashboard.noEnabled"), font: HIGTheme.captionFont(11), color: isDarkBar ? .white.withAlphaComponent(0.6) : .secondaryLabelColor)
            row.addArrangedSubview(empty)
            widthLabel.stringValue = "0 pt"
            return
        }

        var totalW: CGFloat = 0
        for mod in enabled {
            let mc = config.module(mod)
            let series = WidgetStyleCatalog.sampleSeries(for: mod)
            if let out = renderer.renderIfDirty(
                module: mod, config: mc, snapshot: previewSnap, series: series,
                appConfig: config,
                compact: config.compactMode, backingScaleFactor: 2.0, isDarkMenuBar: isDarkBar, paused: false
            ) {
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                iv.imageScaling = .scaleNone
                iv.image = WidgetStyleCatalog.tintedImage(out.image, isDark: isDarkBar)
                iv.toolTip = out.toolTip
                row.addArrangedSubview(iv)
                totalW += out.image.size.width
            }
        }
        widthLabel.stringValue = String(format: "~%.0f pt", totalW)
    }
}
