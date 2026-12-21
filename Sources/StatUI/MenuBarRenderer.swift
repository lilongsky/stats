import AppKit
import CoreGraphics
import StatCore

public struct MenuBarRenderOutput {
    public let image: NSImage
    public let accessibilityLabel: String
    public let toolTip: String
}

/// Ultra-compact, high-DPI CoreGraphics offscreen menu bar renderer.
/// Designed specifically for horizontal-space-constrained macOS menu bars:
/// - 6pt vertical 3-letter tags (C/P/U, G/P/U, R/A/M, S/S/D) instead of wide side labels
/// - Line chart percentage stacked directly ABOVE the sparkline (zero extra horizontal width)
/// - Rich utilization/semantic color palettes (blue/orange/red usage zones, multi-color RAM pie, red/blue net speed, green/orange/red battery)
/// - User-adjustable dimension (width/diameter), color mode, vertical label, top value, and backing box
/// - Assigns `rep.size` BEFORE creating `NSGraphicsContext` so every pixel draws at native 2× Retina
/// - Dirty-diff `RenderKey` cache skips redundant draws when quantized state is unchanged
public final class MenuBarRenderer {
    private struct RenderKey: Hashable {
        let module: ModuleID
        let style: WidgetStyle
        let colorMode: WidgetColorMode
        let customDimension: Int
        let showLabel: Bool
        let showValue: Bool
        let boxStyle: Bool
        let showFrame: Bool
        let colorizeValue: Bool
        let historyPoints: Int
        let batteryAdditional: BatteryAdditionalInfo
        let batteryHideAdditionalWhenFull: Bool
        let batteryChargerInside: Bool
        let batteryTimeFormat: BatteryTimeFormat
        let netSpeedIcon: NetSpeedIcon
        let netShowUnits: Bool
        let netUseBits: Bool
        let netReverseOrder: Bool
        let cpuClusterGrouping: Bool
        let clockHash: Int
        let compact: Bool
        let scaleMilli: Int
        let isDark: Bool
        let q1: Int
        let q2: Int
        let q3: Int
        let flags: Int
        let label: String
        let secondaryLabel: String
        let toolTip: String
        let chartHash: Int
    }

    private var cache: [ModuleID: (key: RenderKey, output: MenuBarRenderOutput)] = [:]

    public init() {}

    public func invalidateAll() {
        cache.removeAll()
    }

    public func invalidate(module: ModuleID) {
        cache.removeValue(forKey: module)
    }

    public func renderIfDirty(
        module: ModuleID,
        config: ModuleConfig,
        snapshot: TelemetrySnapshot,
        series: [Float],
        secondarySeries: [Float] = [],
        appConfig: AppConfig = AppConfigStore.shared.config,
        compact: Bool,
        backingScaleFactor: CGFloat,
        isDarkMenuBar: Bool,
        paused: Bool
    ) -> MenuBarRenderOutput? {
        let scale = max(1.0, backingScaleFactor.isFinite ? backingScaleFactor : 2.0)
        let style = config.widgetStyle
        let state = extractState(
            module: module,
            config: config,
            appConfig: appConfig,
            snapshot: snapshot,
            series: series,
            secondarySeries: secondarySeries,
            compact: compact,
            paused: paused
        )

        var clockHasher = Hasher()
        if module == .clock {
            clockHasher.combine(appConfig.clockStackMode)
            clockHasher.combine(appConfig.clockAlignment)
            clockHasher.combine(appConfig.clockMonospacedFont)
            for c in appConfig.clocks where c.enabled {
                clockHasher.combine(c.id)
                clockHasher.combine(c.format)
                clockHasher.combine(c.timeZoneIdentifier)
                clockHasher.combine(c.calendarIdentifier)
            }
        }

        let usesTemplate = (config.colorMode == .monochrome)
        let key = RenderKey(
            module: module,
            style: style,
            colorMode: config.colorMode,
            customDimension: config.customDimension,
            showLabel: config.showLabel,
            showValue: config.showValue,
            boxStyle: config.boxStyle,
            showFrame: config.showFrame,
            colorizeValue: config.colorizeValue,
            historyPoints: config.historyPoints,
            batteryAdditional: config.batteryAdditional,
            batteryHideAdditionalWhenFull: config.batteryHideAdditionalWhenFull,
            batteryChargerInside: config.batteryChargerInside,
            batteryTimeFormat: config.batteryTimeFormat,
            netSpeedIcon: config.netSpeedIcon,
            netShowUnits: config.netShowUnits,
            netUseBits: config.netUseBits,
            netReverseOrder: config.netReverseOrder,
            cpuClusterGrouping: config.cpuClusterGrouping,
            clockHash: clockHasher.finalize(),
            compact: compact,
            scaleMilli: Int((scale * 1000).rounded()),
            isDark: usesTemplate ? false : isDarkMenuBar,
            q1: state.q1,
            q2: state.q2,
            q3: state.q3,
            flags: state.flags,
            label: state.primaryText,
            secondaryLabel: state.secondaryText,
            toolTip: state.toolTip,
            chartHash: state.chartHash
        )

        if let existing = cache[module], existing.key == key {
            return nil
        }

        let output = renderImage(
            state: state,
            config: config,
            appConfig: appConfig,
            compact: compact,
            scale: scale,
            isDarkMenuBar: isDarkMenuBar,
            usesTemplate: usesTemplate
        )
        cache[module] = (key, output)
        return output
    }

    // MARK: - Extracted Display State

    private struct RenderState {
        let module: ModuleID
        let ratio: Double
        let secondaryRatio: Double
        let tertiaryRatio: Double
        let quaternaryRatio: Double
        let bars: [Float]
        let primarySeries: [Float]
        let secondarySeries: [Float]
        let primaryText: String
        let secondaryText: String
        let verticalTag: String
        let q1: Int
        let q2: Int
        let q3: Int
        let flags: Int
        let chartHash: Int
        let isCharging: Bool
        let isPluggedIn: Bool
        let isCharged: Bool
        let isLowBattery: Bool
        let isWarnBattery: Bool
        let isBatteryAvailable: Bool
        let timeRemainingMinutes: Int?
        let isPaused: Bool
        let rawRx: Double
        let rawTx: Double
        let temperatureC: Double?
        let clockValues: [String]
        let accessibilityLabel: String
        let toolTip: String
    }

    private func extractState(
        module: ModuleID,
        config: ModuleConfig,
        appConfig: AppConfig,
        snapshot: TelemetrySnapshot,
        series: [Float],
        secondarySeries: [Float],
        compact: Bool,
        paused: Bool
    ) -> RenderState {
        let title = moduleDisplayName(module)
        let style = config.widgetStyle
        var ratio = 0.0
        var secondaryRatio = 0.0
        var tertiaryRatio = 0.0
        var quaternaryRatio = 0.0
        var bars: [Float] = []
        var primaryText = "--"
        var secondaryText = ""
        let verticalTag = shortTag(for: module)
        var q1 = 0
        var q2 = 0
        var q3 = 0
        var flags = paused ? 1 : 0
        var isCharging = false
        var isPluggedIn = false
        var isCharged = false
        var isLowBattery = false
        var isWarnBattery = false
        var isBatteryAvailable = true
        var timeRemainingMinutes: Int? = nil
        var rawRx = 0.0
        var rawTx = 0.0
        var temperatureC: Double? = nil
        var clockValues: [String] = []
        var tip = title

        switch module {
        case .cpu:
            if let cpu = snapshot.cpu {
                ratio = clamp01(cpu.totalRatio)
                secondaryRatio = clamp01(cpu.systemRatio)
                tertiaryRatio = clamp01(cpu.userRatio)
                if config.cpuClusterGrouping {
                    if cpu.clusters.count >= 2 {
                        bars = cpu.clusters.map { Float(clamp01($0.averageRatio)) }
                    } else if let e = cpu.eCoreAverage, let p = cpu.pCoreAverage {
                        bars = [Float(clamp01(e)), Float(clamp01(p))]
                    } else {
                        bars = cpu.perCore.isEmpty ? tail(series, count: 10).map { Float(clamp01(Double($0))) } : cpu.perCore.map { Float(clamp01(Double($0))) }
                    }
                } else {
                    bars = cpu.perCore.isEmpty ? tail(series, count: 10).map { Float(clamp01(Double($0))) } : cpu.perCore.map { Float(clamp01(Double($0))) }
                }
                primaryText = HIGTheme.formatPercent(ratio)
                secondaryText = HIGTheme.formatPercent(cpu.systemRatio)
                q1 = Int((ratio * 1000).rounded())
                q2 = Int((cpu.userRatio * 1000).rounded())
                q3 = Int((cpu.systemRatio * 1000).rounded())
                tip = "\(title): \(primaryText) (\(L("cpu.user")) \(HIGTheme.formatPercent(cpu.userRatio)), \(L("cpu.system")) \(HIGTheme.formatPercent(cpu.systemRatio)))"
            }

        case .gpu:
            if let gpu = snapshot.gpu {
                ratio = clamp01(gpu.utilizationRatio)
                secondaryRatio = clamp01(gpu.tilerRatio)
                bars = tail(series, count: 8).map { Float(clamp01(Double($0))) }
                primaryText = HIGTheme.formatPercent(ratio)
                temperatureC = gpu.temperatureC
                if let temp = gpu.temperatureC {
                    secondaryText = HIGTheme.formatTemp(temp)
                    q2 = Int(temp.rounded())
                }
                q1 = Int((ratio * 1000).rounded())
                tip = "\(title): \(primaryText)"
            }

        case .ram:
            if let ram = snapshot.ram {
                ratio = clamp01(ram.usedRatio)
                let total = Double(max(1, ram.totalBytes))
                if ram.totalBytes > 0 {
                    secondaryRatio = clamp01(Double(ram.appBytes > 0 ? ram.appBytes : ram.activeBytes) / total)
                    tertiaryRatio = clamp01(Double(ram.wiredBytes) / total)
                    quaternaryRatio = clamp01(Double(ram.compressedBytes) / total)
                }
                bars = [
                    Float(secondaryRatio),
                    Float(tertiaryRatio),
                    Float(quaternaryRatio),
                    Float(clamp01(Double(ram.cacheBytes) / total)),
                ]
                primaryText = HIGTheme.formatPercent(ratio)
                secondaryText = HIGTheme.formatBytes(ram.usedBytes)
                q1 = Int((ratio * 1000).rounded())
                q2 = Int((tertiaryRatio * 1000).rounded())
                q3 = Int((quaternaryRatio * 1000).rounded())
                tip = "\(title): \(HIGTheme.formatBytes(ram.usedBytes)) / \(HIGTheme.formatBytes(ram.totalBytes)) (\(primaryText))"
            }

        case .disk:
            if let disk = snapshot.disk {
                let primaryVol = disk.primaryVolume
                ratio = clamp01(primaryVol?.usedRatio ?? 0)
                let read = max(0, disk.readBytesPerSec)
                let write = max(0, disk.writeBytesPerSec)
                rawRx = read
                rawTx = write
                bars = [Float(ratio)]
                if style == .speed {
                    primaryText = ultraCompactSpeed(read)
                    secondaryText = ultraCompactSpeed(write)
                } else {
                    primaryText = HIGTheme.formatPercent(ratio)
                    secondaryText = ultraCompactSpeed(read + write)
                }
                q1 = Int((ratio * 1000).rounded())
                q2 = quantizeRate(read)
                q3 = quantizeRate(write)
                tip = "\(title): \(HIGTheme.formatPercent(ratio)) · R \(HIGTheme.formatBytesPerSec(read)) / W \(HIGTheme.formatBytesPerSec(write))"
            }

        case .net:
            if let net = snapshot.net {
                let rx = max(0, net.rxBytesPerSec)
                let tx = max(0, net.txBytesPerSec)
                rawRx = rx
                rawTx = tx
                let peak = max(1024, max(rx, tx))
                ratio = clamp01(rx / peak)
                secondaryRatio = clamp01(tx / peak)
                primaryText = formatRate(rx, config: config)
                secondaryText = formatRate(tx, config: config)
                q1 = quantizeRate(rx)
                q2 = quantizeRate(tx)
                q3 = net.isUp ? 1 : 0
                if net.vpnActive { flags |= 1 << 4 }
                if rx >= 1024 { flags |= 1 << 7 }
                if tx >= 1024 { flags |= 1 << 8 }
                tip = "\(title): ↓ \(HIGTheme.formatBytesPerSec(rx)) · ↑ \(HIGTheme.formatBytesPerSec(tx))"
                if let ssid = net.ssid, !ssid.isEmpty {
                    tip += " (\(ssid))"
                }
            }

        case .battery:
            if let bat = snapshot.battery, bat.present {
                ratio = clamp01(bat.chargeRatio)
                isCharging = bat.isCharging
                isPluggedIn = bat.isPluggedIn
                isCharged = bat.isCharged || ratio >= 0.995
                isLowBattery = !bat.isCharging && ratio <= 0.20
                isWarnBattery = !bat.isCharging && ratio > 0.20 && ratio <= 0.40
                timeRemainingMinutes = bat.timeRemainingMinutes
                primaryText = "\(Int((ratio * 100).rounded()))"
                if let rem = bat.timeRemainingMinutes, rem > 0 {
                    secondaryText = HIGTheme.formatDurationMinutes(rem, short: config.batteryTimeFormat == .short)
                } else if let w = bat.powerWatts {
                    secondaryText = HIGTheme.formatWatts(abs(w))
                }
                q1 = Int((ratio * 1000).rounded())
                if isCharging { flags |= 1 << 1 }
                if isPluggedIn { flags |= 1 << 2 }
                if isLowBattery { flags |= 1 << 3 }
                if isWarnBattery { flags |= 1 << 5 }
                if isCharged { flags |= 1 << 6 }
                tip = "\(title): \(HIGTheme.formatPercent(ratio))" + (isCharging ? " (\(L("battery.charging")))" : "")
            } else {
                isBatteryAvailable = false
                ratio = 0.0
                primaryText = "AC"
                secondaryText = ""
                q1 = -1
                flags |= 1 << 9
                tip = L("battery.absent")
            }

        case .sensors:
            if let sensors = snapshot.sensors {
                let displayVal = sensors.selectedSensorValue ?? sensors.hottestCPUC ?? sensors.temperatures.first?.value ?? 0
                let displayLabel = sensors.selectedSensorName ?? L("sensors.hottestCPU")
                temperatureC = displayVal > 0 ? displayVal : nil
                ratio = clamp01(displayVal / 105.0)
                primaryText = displayVal > 0 ? HIGTheme.formatTemp(displayVal) : "--"
                if let fan = sensors.fans.first {
                    secondaryText = "\(Int(fan.rpm.rounded()))"
                    q2 = Int((fan.rpm / 25.0).rounded())
                }
                q1 = Int((displayVal * 2).rounded())
                tip = "\(title): \(displayLabel) \(primaryText)"
            }

        case .clock:
            let now = Date(timeIntervalSince1970: snapshot.clock?.timestamp ?? Date().timeIntervalSince1970)
            let enabledClocks = appConfig.clocks.filter(\.enabled)
            let activeClocks = enabledClocks.isEmpty ? Array(appConfig.clocks.prefix(1)) : enabledClocks
            let locale = resolvedLocale()
            let includesSeconds = activeClocks.contains { ClockFormatter.formatIncludesSeconds($0.format) }
            q1 = includesSeconds ? Int(now.timeIntervalSince1970) : Int(now.timeIntervalSince1970 / 60.0)
            let formatted = activeClocks.map { ClockFormatter.format(clock: $0, at: now, locale: locale) }
            clockValues = formatted
            primaryText = formatted.first ?? Self.clockTimeFormatter.string(from: now)
            secondaryText = formatted.count > 1 ? formatted[1] : ""
            q2 = formatted.joined(separator: "|").hashValue
            tip = "\(title): \(formatted.joined(separator: " · "))"

        case .bluetooth:
            let connected = snapshot.bluetooth?.devices.filter(\.isConnected) ?? []
            q1 = connected.count
            if let lowestBat = connected.compactMap(\.batteryPercent).min() {
                q2 = lowestBat
                ratio = clamp01(Double(lowestBat) / 100.0)
                primaryText = "\(lowestBat)%"
                secondaryText = "\(connected.count)"
            } else {
                ratio = connected.isEmpty ? 0 : 1
                primaryText = "\(connected.count)"
                secondaryText = ""
            }
            tip = "\(title): \(connected.count) \(L("bluetooth.connected").lowercased())"
        }

        var hasher = Hasher()
        let histCount = max(10, min(60, config.historyPoints))
        let pSeries = tail(series, count: histCount)
        let sSeries = tail(secondarySeries, count: histCount)
        if style == .lineChart || style == .barChart {
            for v in pSeries { hasher.combine(Int((v * 50).rounded())) }
            for v in sSeries { hasher.combine(Int((v * 50).rounded())) }
            if style == .barChart {
                for b in bars {
                    let clamped = max(0, min(1, b))
                    let band = clamped >= 0.80 ? 2 : (clamped >= 0.60 ? 1 : 0)
                    hasher.combine(Int((clamped * 100).rounded()))
                    hasher.combine(band)
                }
            }
        }
        let chartHash = hasher.finalize()
        let a11y = paused ? "\(tip), \(L("menu.paused"))" : tip

        return RenderState(
            module: module,
            ratio: ratio,
            secondaryRatio: secondaryRatio,
            tertiaryRatio: tertiaryRatio,
            quaternaryRatio: quaternaryRatio,
            bars: bars,
            primarySeries: pSeries,
            secondarySeries: sSeries,
            primaryText: primaryText,
            secondaryText: secondaryText,
            verticalTag: verticalTag,
            q1: q1,
            q2: q2,
            q3: q3,
            flags: flags,
            chartHash: chartHash,
            isCharging: isCharging,
            isPluggedIn: isPluggedIn,
            isCharged: isCharged,
            isLowBattery: isLowBattery,
            isWarnBattery: isWarnBattery,
            isBatteryAvailable: isBatteryAvailable,
            timeRemainingMinutes: timeRemainingMinutes,
            isPaused: paused,
            rawRx: rawRx,
            rawTx: rawTx,
            temperatureC: temperatureC,
            clockValues: clockValues,
            accessibilityLabel: a11y,
            toolTip: tip
        )
    }

    // MARK: - Color Palettes (Matching Legacy Stats High-Contrast Readability)

    private func usageColor(_ value: Double, reversed: Bool = false) -> NSColor {
        let v = clamp01(value)
        let blue = NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
        let orange = NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0)
        let red = NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)
        if reversed {
            if v <= 0.25 { return red }
            if v <= 0.50 { return orange }
            return blue
        }
        if v >= 0.80 { return red }
        if v >= 0.60 { return orange }
        return blue
    }

    private func batteryFillColor(_ state: RenderState, mode: WidgetColorMode, ink: NSColor) -> NSColor {
        if mode == .monochrome { return ink }
        if mode == .accent { return .controlAccentColor }
        if state.isCharging { return NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0) }
        if state.isLowBattery { return NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0) }
        if state.isWarnBattery { return NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0) }
        return NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
    }

    private func tempColor(_ celsius: Double?, mode: WidgetColorMode, ink: NSColor) -> NSColor {
        if mode == .monochrome { return ink }
        if mode == .accent { return .controlAccentColor }
        guard let c = celsius else { return ink }
        if c >= 85 { return NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0) }
        if c >= 65 { return NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0) }
        return ink
    }

    private func resolvedMetricColor(_ value: Double, mode: WidgetColorMode, ink: NSColor, module: ModuleID) -> NSColor {
        switch mode {
        case .monochrome:
            return ink
        case .accent:
            return .controlAccentColor
        case .utilization:
            return usageColor(value, reversed: module == .battery)
        case .semantic:
            switch module {
            case .cpu: return NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
            case .gpu: return NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1.0)
            case .ram: return NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
            case .disk: return usageColor(value)
            case .net: return NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
            case .battery: return usageColor(value, reversed: true)
            case .sensors: return value >= 0.8 ? NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0) : (value >= 0.6 ? NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0) : NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0))
            default: return .controlAccentColor
            }
        }
    }

    // MARK: - High-DPI Offscreen Drawing

    private func renderImage(
        state: RenderState,
        config: ModuleConfig,
        appConfig: AppConfig,
        compact: Bool,
        scale: CGFloat,
        isDarkMenuBar: Bool,
        usesTemplate: Bool
    ) -> MenuBarRenderOutput {
        let height: CGFloat = 22.0
        let ink: NSColor = usesTemplate ? .black : (isDarkMenuBar ? .white : .black)
        let alphaDim: CGFloat = state.isPaused ? 0.45 : 1.0

        let effectiveSize = computeSize(state: state, config: config, appConfig: appConfig, compact: compact, height: height)
        let pixelsW = max(1, Int(ceil(effectiveSize.width * scale)))
        let pixelsH = max(1, Int(ceil(effectiveSize.height * scale)))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsW,
            pixelsHigh: pixelsH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = NSImage(size: effectiveSize)
            fallback.isTemplate = usesTemplate
            return MenuBarRenderOutput(image: fallback, accessibilityLabel: state.accessibilityLabel, toolTip: state.toolTip)
        }

        // CRITICAL: Assign logical point size BEFORE creating NSGraphicsContext for native 2x/3x Retina!
        rep.size = effectiveSize

        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            let fallback = NSImage(size: effectiveSize)
            fallback.isTemplate = usesTemplate
            return MenuBarRenderOutput(image: fallback, accessibilityLabel: state.accessibilityLabel, toolTip: state.toolTip)
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)
        cg.setAllowsFontSmoothing(true)
        cg.setShouldSmoothFonts(false)
        cg.setAllowsFontSubpixelPositioning(true)
        cg.setShouldSubpixelPositionFonts(true)
        cg.setAlpha(alphaDim)

        let bounds = NSRect(origin: .zero, size: effectiveSize)
        switch config.widgetStyle {
        case .lineChart:
            drawLineChart(cg: cg, bounds: bounds, state: state, config: config, compact: compact, scale: scale, ink: ink, isDarkMenuBar: isDarkMenuBar)
        case .barChart:
            drawBarChart(cg: cg, bounds: bounds, state: state, config: config, compact: compact, scale: scale, ink: ink, isDarkMenuBar: isDarkMenuBar)
        case .pieChart:
            drawPieChart(cg: cg, bounds: bounds, state: state, config: config, compact: compact, scale: scale, ink: ink)
        case .mini, .stack:
            drawMini(bounds: bounds, state: state, config: config, ink: ink)
        case .speed:
            drawSpeed(cg: cg, bounds: bounds, state: state, config: config, ink: ink)
        case .batteryVertical:
            drawBatteryVertical(cg: cg, bounds: bounds, state: state, config: config, compact: compact, scale: scale, ink: ink, isDarkMenuBar: isDarkMenuBar)
        case .battery:
            drawBattery(cg: cg, bounds: bounds, state: state, config: config, compact: compact, scale: scale, ink: ink, isDarkMenuBar: isDarkMenuBar)
        case .clock:
            drawClock(bounds: bounds, state: state, config: config, appConfig: appConfig, ink: ink)
        }

        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: effectiveSize)
        image.addRepresentation(rep)
        image.isTemplate = usesTemplate
        return MenuBarRenderOutput(image: image, accessibilityLabel: state.accessibilityLabel, toolTip: state.toolTip)
    }

    private func computeSize(state: RenderState, config: ModuleConfig, appConfig: AppConfig, compact: Bool, height: CGFloat) -> NSSize {
        let labelReserve: CGFloat = config.showLabel ? 7.5 : 0.0
        switch config.widgetStyle {
        case .lineChart:
            let defaultW: CGFloat = compact ? 24 : 32
            let chartW = config.customDimension > 0 ? CGFloat(min(64, max(16, config.customDimension))) : defaultW
            return NSSize(width: ceil(1 + labelReserve + chartW + 1), height: height)

        case .barChart:
            if state.module == .disk {
                let defaultW: CGFloat = compact ? 8 : 10
                let barW = config.customDimension > 0 ? CGFloat(min(24, max(6, config.customDimension))) : defaultW
                return NSSize(width: ceil(1 + labelReserve + barW + 1), height: height)
            }
            let barCount = max(2, min(32, state.bars.isEmpty ? 6 : state.bars.count))
            let autoW: CGFloat
            if barCount <= 4 {
                let perBar: CGFloat = compact ? 3.4 : 4.0
                autoW = ceil(CGFloat(barCount) * perBar + 4.0) // 2->11/12pt, 3->15/16pt, 4->18/20pt
            } else if barCount <= 8 {
                let perBar: CGFloat = compact ? 2.2 : 2.6
                autoW = ceil(max(18, CGFloat(barCount) * perBar + 2.5))
            } else if barCount <= 16 {
                let perBar: CGFloat = compact ? 1.85 : 2.25
                autoW = ceil(CGFloat(barCount) * perBar + 2.5) // 12 cores -> 25pt compact / 30pt normal
            } else {
                let perBar: CGFloat = compact ? 1.5 : 1.8
                autoW = ceil(CGFloat(barCount) * perBar + 2.5)
            }
            let chartW = config.customDimension > 0 ? CGFloat(min(72, max(12, config.customDimension))) : autoW
            return NSSize(width: ceil(1 + labelReserve + chartW + 1), height: height)

        case .pieChart:
            let defaultD: CGFloat = compact ? 17 : 19
            let d = config.customDimension > 0 ? CGFloat(min(20, max(13, config.customDimension))) : defaultD
            return NSSize(width: ceil(1 + labelReserve + d + 1), height: height)

        case .mini, .stack:
            let wTop = config.showLabel ? measureWidth(state.verticalTag, font: NSFont.systemFont(ofSize: 6.5, weight: .semibold)) : 0
            let wBot = measureWidth(state.primaryText, font: NSFont.monospacedDigitSystemFont(ofSize: config.showLabel ? 10.0 : 11.5, weight: .medium))
            let custom = config.customDimension > 0 ? CGFloat(min(60, max(20, config.customDimension))) : 0
            return NSSize(width: ceil(max(custom, max(22, max(wTop, wBot) + 3))), height: height)

        case .speed:
            let font = speedValueFont()
            let sampleW = measureWidth(config.netShowUnits ? (config.netUseBits ? "999m" : "999K") : "999", font: font)
            let wUp = measureWidth(state.secondaryText, font: font)
            let wDown = measureWidth(state.primaryText, font: font)
            let iconW: CGFloat = config.netSpeedIcon == .none ? 0.0 : 7.0
            let autoW = 1 + iconW + max(sampleW, max(wUp, wDown)) + 1
            let w = config.customDimension > 0 ? max(autoW, CGFloat(min(72, max(26, config.customDimension)))) : autoW
            return NSSize(width: ceil(w), height: height)

        case .batteryVertical:
            let defaultW: CGFloat = compact ? 12 : 14
            let bodyW = config.customDimension > 0 ? CGFloat(min(18, max(9, config.customDimension))) : defaultW
            let extraW = batteryAdditionalWidth(state: state, config: config)
            let gap: CGFloat = extraW > 0 ? 2.5 : 0
            return NSSize(width: ceil(1 + extraW + gap + bodyW + 1), height: height)

        case .battery:
            let defaultW: CGFloat = compact ? 24 : 28
            let bodyW = config.customDimension > 0 ? CGFloat(min(36, max(20, config.customDimension))) : defaultW
            let extraW = batteryAdditionalWidth(state: state, config: config)
            let gap: CGFloat = extraW > 0 ? 2.5 : 0
            return NSSize(width: ceil(1 + extraW + gap + bodyW + 3.0 + 1), height: height)

        case .clock:
            let cols = buildClockColumns(values: state.clockValues, mode: appConfig.clockStackMode)
            let twoRowFont = clockRowFont(size: config.customDimension > 0 ? min(11, max(7.5, CGFloat(config.customDimension))) : (compact ? 8.8 : 9.4), mono: appConfig.clockMonospacedFont)
            let oneRowFont = clockRowFont(size: config.customDimension > 0 ? min(13, max(9.5, CGFloat(config.customDimension))) : 11.2, mono: appConfig.clockMonospacedFont)
            var totalW: CGFloat = 0
            for (idx, col) in cols.enumerated() {
                if col.count == 2 {
                    let w1 = measureWidth(col[0], font: twoRowFont)
                    let w2 = measureWidth(col[1], font: twoRowFont)
                    totalW += max(18, max(w1, w2))
                } else if let single = col.first {
                    totalW += max(20, measureWidth(single, font: oneRowFont))
                }
                if idx < cols.count - 1 { totalW += 5.0 }
            }
            return NSSize(width: ceil(max(24, totalW) + 4), height: height)
        }
    }

    // MARK: - Individual Ultra-Compact Painters

    private func drawVerticalLabel(_ text: String, x: CGFloat, height: CGFloat, ink: NSColor) {
        let chars = Array(text.prefix(3).uppercased())
        guard !chars.isEmpty else { return }
        let letterH: CGFloat = (height - 2.0) / CGFloat(chars.count)
        let font = NSFont.systemFont(ofSize: 6.2, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink.withAlphaComponent(0.82)]
        // Draw top-to-bottom (CoreGraphics y=0 is bottom)
        for (idx, ch) in chars.enumerated() {
            let str = String(ch) as NSString
            let sz = str.size(withAttributes: attrs)
            let rowCenterY = height - 1.0 - (CGFloat(idx) + 0.5) * letterH
            str.draw(at: NSPoint(x: x + (6.0 - sz.width) / 2.0, y: rowCenterY - sz.height / 2.0), withAttributes: attrs)
        }
    }

    private func drawLineChart(
        cg: CGContext,
        bounds: NSRect,
        state: RenderState,
        config: ModuleConfig,
        compact: Bool,
        scale: CGFloat,
        ink: NSColor,
        isDarkMenuBar: Bool
    ) {
        var x: CGFloat = 1.0
        if config.showLabel {
            drawVerticalLabel(state.verticalTag, x: x, height: bounds.height, ink: ink)
            x += 7.5
        }
        let chartW = max(12, bounds.width - x - 1.0)
        let chartColor = resolvedMetricColor(state.ratio, mode: config.colorMode, ink: ink, module: state.module)

        let chartTopY: CGFloat
        if config.showValue {
            // Stack percentage RIGHT ABOVE the sparkline — ZERO extra horizontal space!
            let valFont = NSFont.monospacedDigitSystemFont(ofSize: 7.8, weight: .semibold)
            let shouldColor = config.colorizeValue || state.ratio >= 0.65
            let valColor = (config.colorMode == .monochrome) ? ink : (shouldColor ? chartColor : ink)
            drawRightText(
                state.primaryText,
                in: NSRect(x: x, y: 12.2, width: chartW, height: 9.2),
                font: valFont,
                color: valColor
            )
            chartTopY = 12.0
        } else {
            chartTopY = 19.0
        }

        let chartBottomY: CGFloat = config.showValue ? 2.0 : 3.0
        let rawChartRect = CGRect(x: x, y: chartBottomY, width: chartW, height: max(8, chartTopY - chartBottomY))
        let chartRect = pixelAlignedStrokeRect(rawChartRect, lineWidth: 0.6, scale: scale)
        let framePath = CGPath(roundedRect: chartRect, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)

        if config.boxStyle {
            let boxFill = (config.colorMode == .monochrome)
                ? ink.withAlphaComponent(0.16)
                : (isDarkMenuBar ? NSColor.white.withAlphaComponent(0.15) : NSColor.black.withAlphaComponent(0.08))
            cg.setFillColor(boxFill.cgColor)
            cg.addPath(framePath)
            cg.fillPath()
        }

        let samples = state.primarySeries.isEmpty ? [Float(state.ratio), Float(state.ratio)] : state.primarySeries
        let maxVal: Float
        if state.module == .net {
            maxVal = max(1024, samples.max() ?? 1)
        } else if state.module == .sensors {
            maxVal = (samples.max() ?? 0) > 1.5 ? 105.0 : 1.0
        } else {
            maxVal = 1.0
        }
        let count = max(2, samples.count)

        cg.saveGState()
        cg.addPath(framePath)
        cg.clip()

        let linePath = CGMutablePath()
        let fillPath = CGMutablePath()
        let inner = chartRect.insetBy(dx: 0.2, dy: 0.4)
        for i in 0..<count {
            let v = i < samples.count ? samples[i] : samples.last ?? 0
            let norm = CGFloat(max(0.03, min(1.0, v / maxVal)))
            let px = inner.minX + CGFloat(i) / CGFloat(count - 1) * inner.width
            let py = inner.minY + norm * inner.height
            if i == 0 {
                linePath.move(to: CGPoint(x: px, y: py))
                fillPath.move(to: CGPoint(x: px, y: chartRect.minY))
                fillPath.addLine(to: CGPoint(x: px, y: py))
            } else {
                linePath.addLine(to: CGPoint(x: px, y: py))
                fillPath.addLine(to: CGPoint(x: px, y: py))
            }
        }
        fillPath.addLine(to: CGPoint(x: inner.maxX, y: chartRect.minY))
        fillPath.closeSubpath()

        let fillAlpha: CGFloat = (config.colorMode == .monochrome) ? 0.55 : 0.72
        cg.setFillColor(chartColor.withAlphaComponent(fillAlpha).cgColor)
        cg.addPath(fillPath)
        cg.fillPath()

        cg.setStrokeColor(chartColor.cgColor)
        cg.setLineWidth(1.0)
        cg.setLineJoin(.round)
        cg.setLineCap(.round)
        cg.addPath(linePath)
        cg.strokePath()
        cg.restoreGState()

        if config.showFrame || config.boxStyle {
            let strokeAlpha: CGFloat = config.showFrame ? 0.72 : (config.boxStyle ? 0.42 : 0.25)
            cg.setStrokeColor(ink.withAlphaComponent(strokeAlpha).cgColor)
            cg.setLineWidth(config.showFrame ? 0.85 : 0.6)
            cg.addPath(framePath)
            cg.strokePath()
        }
    }

    private func drawBarChart(
        cg: CGContext,
        bounds: NSRect,
        state: RenderState,
        config: ModuleConfig,
        compact: Bool,
        scale: CGFloat,
        ink: NSColor,
        isDarkMenuBar: Bool
    ) {
        var x: CGFloat = 1.0
        if config.showLabel {
            drawVerticalLabel(state.verticalTag, x: x, height: bounds.height, ink: ink)
            x += 7.5
        }
        let plotW = max(6, bounds.width - x - 1.0)

        if state.module == .disk {
            let rawRect = CGRect(x: x, y: 3.0, width: plotW, height: 16.0)
            let gaugeRect = pixelAlignedStrokeRect(rawRect, lineWidth: 0.75, scale: scale)
            let outerPath = CGPath(roundedRect: gaugeRect, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)

            if config.boxStyle {
                let bg = (config.colorMode == .monochrome)
                    ? ink.withAlphaComponent(0.18)
                    : (isDarkMenuBar ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.10))
                cg.setFillColor(bg.cgColor)
                cg.addPath(outerPath)
                cg.fillPath()
            }

            let inner = gaugeRect.insetBy(dx: 0.9, dy: 0.9)
            let fillH = max(1.5, inner.height * CGFloat(clamp01(state.ratio)))
            let fillRect = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: fillH)
            let barColor = resolvedMetricColor(state.ratio, mode: config.colorMode, ink: ink, module: .disk)
            cg.setFillColor(barColor.cgColor)
            cg.addPath(CGPath(roundedRect: fillRect, cornerWidth: 0.8, cornerHeight: 0.8, transform: nil))
            cg.fillPath()

            if config.showFrame || config.boxStyle {
                cg.setStrokeColor(ink.withAlphaComponent(config.showFrame ? 0.72 : 0.48).cgColor)
                cg.setLineWidth(config.showFrame ? 0.85 : 0.75)
                cg.addPath(outerPath)
                cg.strokePath()
            }
            return
        }

        // Per-core (CPU) or semantic breakdown (RAM) vertical bars
        let rawBox = CGRect(x: x, y: 3.0, width: plotW, height: 16.0)
        let boxRect = pixelAlignedStrokeRect(rawBox, lineWidth: 0.6, scale: scale)
        let outerPath = CGPath(roundedRect: boxRect, cornerWidth: 1.6, cornerHeight: 1.6, transform: nil)
        if config.boxStyle {
            let bg = (config.colorMode == .monochrome)
                ? ink.withAlphaComponent(0.15)
                : (isDarkMenuBar ? NSColor.white.withAlphaComponent(0.15) : NSColor.black.withAlphaComponent(0.08))
            cg.setFillColor(bg.cgColor)
            cg.addPath(outerPath)
            cg.fillPath()
        }

        let inner = boxRect.insetBy(dx: 1.0, dy: 1.0)
        let values = state.bars.isEmpty ? [Float(state.ratio)] : Array(state.bars.prefix(32))
        let count = max(1, values.count)
        let gap: CGFloat = count <= 4 ? 1.0 : (count <= 12 ? 0.6 : 0.45)
        let barW = max(0.8, (inner.width - CGFloat(count - 1) * gap) / CGFloat(count))
        let ramColors: [NSColor] = [
            NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0), // App Blue
            NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0), // Wired Orange
            NSColor(srgbRed: 1.0, green: 0.18, blue: 0.33, alpha: 1.0), // Compressed Pink
            NSColor(srgbRed: 0.19, green: 0.69, blue: 0.78, alpha: 1.0), // Cache Teal
        ]

        for (idx, raw) in values.enumerated() {
            let v = CGFloat(max(0.06, min(1.0, raw)))
            let bx = inner.minX + CGFloat(idx) * (barW + gap)
            let bh = max(1.2, v * inner.height)
            let color: NSColor
            if config.colorMode == .monochrome {
                color = ink
            } else if state.module == .ram && config.colorMode == .semantic && idx < ramColors.count {
                color = ramColors[idx]
            } else {
                color = resolvedMetricColor(Double(v), mode: config.colorMode, ink: ink, module: state.module)
            }
            cg.setFillColor(color.cgColor)
            cg.fill(CGRect(x: bx, y: inner.minY, width: barW, height: bh))
        }

        if config.showFrame || config.boxStyle {
            cg.setStrokeColor(ink.withAlphaComponent(config.showFrame ? 0.70 : 0.42).cgColor)
            cg.setLineWidth(config.showFrame ? 0.8 : 0.6)
            cg.addPath(outerPath)
            cg.strokePath()
        }
    }

    private func drawPieChart(
        cg: CGContext,
        bounds: NSRect,
        state: RenderState,
        config: ModuleConfig,
        compact: Bool,
        scale: CGFloat,
        ink: NSColor
    ) {
        var x: CGFloat = 1.0
        if config.showLabel {
            drawVerticalLabel(state.verticalTag, x: x, height: bounds.height, ink: ink)
            x += 7.5
        }
        let diameter = max(12, bounds.width - x - 1.0)
        let center = CGPoint(x: x + diameter / 2.0, y: bounds.midY)
        let radius = diameter / 2.0 - 0.6

        // Background pie disc
        cg.setFillColor(ink.withAlphaComponent(0.20).cgColor)
        cg.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        cg.fillPath()

        // Build colored slices matching legacy Stats PieChart
        let slices: [(Double, NSColor)]
        if config.colorMode == .monochrome {
            slices = [(state.ratio, ink)]
        } else if config.colorMode == .accent {
            slices = [(state.ratio, .controlAccentColor)]
        } else if state.module == .ram && config.colorMode == .semantic {
            slices = [
                (state.secondaryRatio, NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)),  // App (Blue)
                (state.tertiaryRatio, NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0)),   // Wired (Orange)
                (state.quaternaryRatio, NSColor(srgbRed: 1.0, green: 0.18, blue: 0.33, alpha: 1.0)), // Compressed (Pink)
            ]
        } else if state.module == .cpu && config.colorMode == .semantic {
            slices = [
                (state.secondaryRatio, NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)),  // System (Red)
                (state.tertiaryRatio, NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)),   // User (Blue)
            ]
        } else {
            slices = [(state.ratio, usageColor(state.ratio))]
        }

        // Draw filled wedges clockwise from 12 o'clock
        var angle: CGFloat = .pi / 2
        for (rawVal, color) in slices {
            let val = clamp01(rawVal)
            guard val > 0.005 else { continue }
            let sweep = CGFloat(val) * .pi * 2
            let next = angle - sweep
            cg.move(to: center)
            cg.addArc(center: center, radius: radius, startAngle: angle, endAngle: next, clockwise: true)
            cg.closePath()
            cg.setFillColor(color.cgColor)
            cg.fillPath()
            angle = next
        }

        // Subtle outer border ring for razor-sharp contour
        cg.setStrokeColor(ink.withAlphaComponent(0.32).cgColor)
        cg.setLineWidth(0.6)
        cg.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        cg.strokePath()
    }

    private func drawMini(bounds: NSRect, state: RenderState, config: ModuleConfig, ink: NSColor) {
        let valueColor: NSColor
        if state.module == .sensors {
            valueColor = tempColor(state.temperatureC, mode: config.colorMode, ink: ink)
        } else {
            valueColor = (config.colorMode == .monochrome) ? ink : resolvedMetricColor(state.ratio, mode: config.colorMode, ink: ink, module: state.module)
        }
        if config.showLabel {
            let tagFont = NSFont.systemFont(ofSize: 6.5, weight: .semibold)
            let valFont = HIGTheme.monospacedDigits(10.0, weight: .medium)
            drawCenteredText(state.verticalTag, in: NSRect(x: 1, y: 12.2, width: bounds.width - 2, height: 8.5), font: tagFont, color: ink.withAlphaComponent(0.75))
            drawCenteredText(state.primaryText, in: NSRect(x: 1, y: 1.4, width: bounds.width - 2, height: 11.0), font: valFont, color: valueColor)
        } else {
            let valFont = HIGTheme.monospacedDigits(11.5, weight: .medium)
            drawCenteredText(state.primaryText, in: bounds, font: valFont, color: valueColor)
        }
    }

    private func drawSpeed(cg: CGContext, bounds: NSRect, state: RenderState, config: ModuleConfig, ink: NSColor) {
        let upActive = state.rawTx >= 1024
        let downActive = state.rawRx >= 1024

        let upColor: NSColor
        let downColor: NSColor
        if config.colorMode == .monochrome {
            upColor = ink.withAlphaComponent(upActive ? 0.95 : 0.35)
            downColor = ink.withAlphaComponent(downActive ? 1.0 : 0.35)
        } else if config.colorMode == .accent {
            upColor = NSColor.controlAccentColor.withAlphaComponent(upActive ? 0.95 : 0.35)
            downColor = NSColor.controlAccentColor.withAlphaComponent(downActive ? 1.0 : 0.35)
        } else {
            upColor = NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: upActive ? 1.0 : 0.42)
            downColor = NSColor(srgbRed: 0.04, green: 0.56, blue: 1.0, alpha: downActive ? 1.0 : 0.42)
        }

        let topText = config.netReverseOrder ? state.primaryText : state.secondaryText
        let botText = config.netReverseOrder ? state.secondaryText : state.primaryText
        let topColor = config.netReverseOrder ? downColor : upColor
        let botColor = config.netReverseOrder ? upColor : downColor
        let topActive = config.netReverseOrder ? downActive : upActive
        let botActive = config.netReverseOrder ? upActive : downActive

        var textX: CGFloat = 1.0
        if config.netSpeedIcon != .none {
            let cx: CGFloat = 3.5
            let topY: CGFloat = 15.6
            let botY: CGFloat = 6.4
            if config.netSpeedIcon == .dots {
                let r: CGFloat = 2.0
                cg.setFillColor(topColor.cgColor)
                cg.fillEllipse(in: CGRect(x: cx - r, y: topY - r, width: r * 2, height: r * 2))
                cg.setFillColor(botColor.cgColor)
                cg.fillEllipse(in: CGRect(x: cx - r, y: botY - r, width: r * 2, height: r * 2))
            } else {
                let hw: CGFloat = 2.1
                let hh: CGFloat = 2.0
                let drawArrow: (CGFloat, Bool, NSColor) -> Void = { cy, pointsUp, color in
                    let tri = CGMutablePath()
                    if pointsUp {
                        tri.move(to: CGPoint(x: cx, y: cy + hh))
                        tri.addLine(to: CGPoint(x: cx - hw, y: cy - hh))
                        tri.addLine(to: CGPoint(x: cx + hw, y: cy - hh))
                    } else {
                        tri.move(to: CGPoint(x: cx, y: cy - hh))
                        tri.addLine(to: CGPoint(x: cx - hw, y: cy + hh))
                        tri.addLine(to: CGPoint(x: cx + hw, y: cy + hh))
                    }
                    tri.closeSubpath()
                    cg.setFillColor(color.cgColor)
                    cg.addPath(tri)
                    cg.fillPath()
                }
                drawArrow(topY, !config.netReverseOrder, topColor)
                drawArrow(botY, config.netReverseOrder, botColor)
            }
            textX = 7.5
        }

        let font = speedValueFont()
        let textW = max(10, bounds.width - textX - 1.0)
        let topTextColor = config.colorizeValue ? topColor : ink.withAlphaComponent(topActive ? 0.96 : 0.65)
        let botTextColor = config.colorizeValue ? botColor : ink.withAlphaComponent(botActive ? 1.0 : 0.65)
        drawRightText(topText, in: NSRect(x: textX, y: 10.6, width: textW, height: 10.2), font: font, color: topTextColor)
        drawRightText(botText, in: NSRect(x: textX, y: 1.2, width: textW, height: 10.2), font: font, color: botTextColor)
    }

    private func shouldShowBatteryAdditional(state: RenderState, config: ModuleConfig) -> Bool {
        if config.batteryAdditional == .none || config.batteryAdditional == .innerPercentage {
            return false
        }
        if config.batteryHideAdditionalWhenFull && state.isCharged {
            return false
        }
        return true
    }

    private func batteryAdditionalStrings(state: RenderState, config: ModuleConfig) -> (top: String?, bottom: String?) {
        guard shouldShowBatteryAdditional(state: state, config: config) else { return (nil, nil) }
        let pctStr = "\(Int((clamp01(state.ratio) * 100).rounded()))%"
        let timeStr: String
        if let rem = state.timeRemainingMinutes, rem > 0 {
            timeStr = HIGTheme.formatDurationMinutes(rem, short: config.batteryTimeFormat == .short)
        } else {
            timeStr = state.secondaryText.isEmpty ? "--" : state.secondaryText
        }
        switch config.batteryAdditional {
        case .percentage: return (pctStr, nil)
        case .time: return (timeStr, nil)
        case .percentageAndTime: return (pctStr, timeStr)
        case .timeAndPercentage: return (timeStr, pctStr)
        default: return (nil, nil)
        }
    }

    private func batteryAdditionalWidth(state: RenderState, config: ModuleConfig) -> CGFloat {
        let pair = batteryAdditionalStrings(state: state, config: config)
        guard let first = pair.top else { return 0 }
        if let second = pair.bottom {
            let f = NSFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .medium)
            return ceil(max(measureWidth(first, font: f), measureWidth(second, font: f)) + 1)
        }
        let f = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        return ceil(measureWidth(first, font: f) + 1)
    }

    private func drawBatteryAdditional(state: RenderState, config: ModuleConfig, x: CGFloat, width: CGFloat, height: CGFloat, ink: NSColor) {
        let pair = batteryAdditionalStrings(state: state, config: config)
        guard let first = pair.top else { return }
        if let second = pair.bottom {
            let f = NSFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .medium)
            drawRightText(first, in: NSRect(x: x, y: 10.8, width: width, height: 9.8), font: f, color: ink)
            drawRightText(second, in: NSRect(x: x, y: 1.2, width: width, height: 9.8), font: f, color: ink.withAlphaComponent(0.84))
        } else {
            let f = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            drawRightText(first, in: NSRect(x: x, y: 0, width: width, height: height), font: f, color: ink)
        }
    }

    /// Ultra-compact vertical battery silhouette (~12–14pt wide, saves >50% horizontal menu bar space!).
    private func drawBatteryVertical(
        cg: CGContext,
        bounds: NSRect,
        state: RenderState,
        config: ModuleConfig,
        compact: Bool,
        scale: CGFloat,
        ink: NSColor,
        isDarkMenuBar: Bool
    ) {
        var x: CGFloat = 1.0
        let extraW = batteryAdditionalWidth(state: state, config: config)
        if extraW > 0 {
            drawBatteryAdditional(state: state, config: config, x: x, width: extraW, height: bounds.height, ink: ink)
            x += extraW + 2.5
        }

        let bodyW = max(9, bounds.width - x - 1.0)
        let bodyH: CGFloat = 16.0
        let bodyY: CGFloat = 2.0
        let rawBody = CGRect(x: x, y: bodyY, width: bodyW, height: bodyH)
        let bodyRect = pixelAlignedStrokeRect(rawBody, lineWidth: 0.9, scale: scale)
        let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)

        // Positive terminal cap centered ON TOP
        let capW = max(4.0, bodyRect.width * 0.46)
        let capRect = CGRect(x: bodyRect.midX - capW / 2.0, y: bodyRect.maxY + 0.6, width: capW, height: 1.7)
        cg.setFillColor(ink.withAlphaComponent(0.66).cgColor)
        cg.addPath(CGPath(roundedRect: capRect, cornerWidth: 0.8, cornerHeight: 0.8, transform: nil))
        cg.fillPath()

        // Outer shell
        cg.setStrokeColor(ink.withAlphaComponent(0.72).cgColor)
        cg.setLineWidth(0.9)
        cg.addPath(bodyPath)
        cg.strokePath()

        let fillColor = batteryFillColor(state, mode: config.colorMode, ink: ink)
        let insetRect = bodyRect.insetBy(dx: 1.25, dy: 1.25)

        // Subtle unfilled track inside vertical battery
        cg.setFillColor(fillColor.withAlphaComponent(config.colorMode == .monochrome ? 0.18 : 0.24).cgColor)
        cg.addPath(CGPath(roundedRect: insetRect, cornerWidth: 1.1, cornerHeight: 1.1, transform: nil))
        cg.fillPath()

        guard state.isBatteryAvailable else {
            let font = NSFont.monospacedDigitSystemFont(ofSize: bodyW >= 14 ? 5.6 : 5.0, weight: .semibold)
            drawCenteredText("AC", in: insetRect, font: font, color: ink.withAlphaComponent(0.75))
            return
        }

        // Bottom-to-top active level fill
        let fillH = max(1.5, insetRect.height * CGFloat(clamp01(state.ratio)))
        let fillRect = CGRect(x: insetRect.minX, y: insetRect.minY, width: insetRect.width, height: fillH)
        let fillClip = CGPath(roundedRect: fillRect, cornerWidth: 1.1, cornerHeight: 1.1, transform: nil)
        cg.setFillColor(fillColor.cgColor)
        cg.addPath(fillClip)
        cg.fillPath()

        // Inner charging bolt (preferred when charging inside) or ultra-compact inner percentage
        if state.isCharging && config.batteryChargerInside {
            let bx = bodyRect.midX
            let by = bodyRect.midY
            let bolt = CGMutablePath()
            bolt.move(to: CGPoint(x: bx + 0.8, y: by + 4.1))
            bolt.addLine(to: CGPoint(x: bx - 2.2, y: by - 0.3))
            bolt.addLine(to: CGPoint(x: bx + 0.1, y: by - 0.3))
            bolt.addLine(to: CGPoint(x: bx - 0.8, y: by - 4.1))
            bolt.addLine(to: CGPoint(x: bx + 2.2, y: by + 0.3))
            bolt.addLine(to: CGPoint(x: bx - 0.1, y: by + 0.3))
            bolt.closeSubpath()
            cg.setFillColor(NSColor.white.cgColor)
            cg.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
            cg.setLineWidth(0.55)
            cg.addPath(bolt)
            cg.drawPath(using: .fillStroke)
        } else if config.batteryAdditional == .innerPercentage && bodyW >= 11.5 {
            let pctInt = Int((clamp01(state.ratio) * 100).rounded())
            let label = "\(pctInt)"
            let fontSize: CGFloat = pctInt >= 100 ? (bodyW >= 14 ? 5.2 : 4.6) : (bodyW >= 14 ? 7.2 : 6.4)
            let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
            let txtSize = (label as NSString).size(withAttributes: attrs)
            let pt = NSPoint(x: bodyRect.midX - txtSize.width / 2.0, y: bodyRect.midY - txtSize.height / 2.0)
            (label as NSString).draw(at: pt, withAttributes: attrs)

            cg.saveGState()
            cg.addPath(fillClip)
            cg.clip()
            if config.colorMode == .monochrome {
                cg.setBlendMode(.destinationOut)
                (label as NSString).draw(at: pt, withAttributes: [.font: font, .foregroundColor: NSColor.black])
            } else {
                let insideColor: NSColor = state.isWarnBattery ? NSColor(srgbRed: 0.08, green: 0.05, blue: 0.0, alpha: 0.92) : .white
                (label as NSString).draw(at: pt, withAttributes: [.font: font, .foregroundColor: insideColor])
            }
            cg.restoreGState()
        }
    }

    private func drawBattery(
        cg: CGContext,
        bounds: NSRect,
        state: RenderState,
        config: ModuleConfig,
        compact: Bool,
        scale: CGFloat,
        ink: NSColor,
        isDarkMenuBar: Bool
    ) {
        var x: CGFloat = 1.0
        let extraW = batteryAdditionalWidth(state: state, config: config)
        if extraW > 0 {
            drawBatteryAdditional(state: state, config: config, x: x, width: extraW, height: bounds.height, ink: ink)
            x += extraW + 2.5
        }

        let bodyW = max(20, bounds.width - x - 4.0)
        let bodyH: CGFloat = bodyW >= 28 ? 13.5 : 12.2
        let rawBody = CGRect(x: x, y: (bounds.height - bodyH) / 2.0, width: bodyW, height: bodyH)
        let bodyRect = pixelAlignedStrokeRect(rawBody, lineWidth: 0.9, scale: scale)
        let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)

        // Outer shell
        cg.setStrokeColor(ink.withAlphaComponent(0.68).cgColor)
        cg.setLineWidth(0.9)
        cg.addPath(bodyPath)
        cg.strokePath()

        // Positive terminal cap
        let capRect = CGRect(x: bodyRect.maxX + 0.9, y: bounds.midY - 2.0, width: 1.7, height: 4.0)
        cg.setFillColor(ink.withAlphaComponent(0.62).cgColor)
        cg.addPath(CGPath(roundedRect: capRect, cornerWidth: 0.8, cornerHeight: 0.8, transform: nil))
        cg.fillPath()

        let fillColor = batteryFillColor(state, mode: config.colorMode, ink: ink)
        let insetRect = bodyRect.insetBy(dx: 1.3, dy: 1.3)

        // Subtle unfilled track inside battery
        cg.setFillColor(fillColor.withAlphaComponent(config.colorMode == .monochrome ? 0.22 : 0.28).cgColor)
        cg.addPath(CGPath(roundedRect: insetRect, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil))
        cg.fillPath()

        guard state.isBatteryAvailable else {
            let font = NSFont.monospacedDigitSystemFont(ofSize: bodyW >= 28 ? 8.5 : 7.8, weight: .semibold)
            drawCenteredText("AC", in: insetRect, font: font, color: ink.withAlphaComponent(0.75))
            return
        }

        // Active filled bar
        let fillW = max(1.5, insetRect.width * CGFloat(clamp01(state.ratio)))
        let fillRect = CGRect(x: insetRect.minX, y: insetRect.minY, width: fillW, height: insetRect.height)
        let fillClip = CGPath(roundedRect: fillRect, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil)
        cg.setFillColor(fillColor.cgColor)
        cg.addPath(fillClip)
        cg.fillPath()

        let showBoltInside = state.isCharging && config.batteryChargerInside
        let showInnerPct = (config.batteryAdditional == .innerPercentage)

        if showInnerPct {
            let label = state.primaryText
            let fontSize: CGFloat = bodyW >= 28 ? 8.8 : 8.0
            let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)
            let baseAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
            let txtSize = (label as NSString).size(withAttributes: baseAttrs)
            let txtX = showBoltInside ? bodyRect.midX - txtSize.width / 2.0 - 2.0 : bodyRect.midX - txtSize.width / 2.0
            let txtPoint = NSPoint(x: txtX, y: bodyRect.midY - txtSize.height / 2.0 + 0.1)

            (label as NSString).draw(at: txtPoint, withAttributes: baseAttrs)

            cg.saveGState()
            cg.addPath(fillClip)
            cg.clip()
            if config.colorMode == .monochrome {
                cg.setBlendMode(.destinationOut)
                (label as NSString).draw(at: txtPoint, withAttributes: [.font: font, .foregroundColor: NSColor.black])
            } else {
                let insideColor: NSColor = state.isWarnBattery ? NSColor(srgbRed: 0.08, green: 0.05, blue: 0.0, alpha: 0.92) : .white
                (label as NSString).draw(at: txtPoint, withAttributes: [.font: font, .foregroundColor: insideColor])
            }
            cg.restoreGState()
        }

        if showBoltInside {
            let bx = showInnerPct ? (bodyRect.maxX - 4.4) : bodyRect.midX
            let by = bounds.midY
            let bolt = CGMutablePath()
            bolt.move(to: CGPoint(x: bx + 0.7, y: by + 3.4))
            bolt.addLine(to: CGPoint(x: bx - 1.9, y: by - 0.2))
            bolt.addLine(to: CGPoint(x: bx + 0.1, y: by - 0.2))
            bolt.addLine(to: CGPoint(x: bx - 0.7, y: by - 3.4))
            bolt.addLine(to: CGPoint(x: bx + 1.9, y: by + 0.2))
            bolt.addLine(to: CGPoint(x: bx - 0.1, y: by + 0.2))
            bolt.closeSubpath()
            cg.setFillColor(NSColor.white.cgColor)
            cg.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
            cg.setLineWidth(0.5)
            cg.addPath(bolt)
            cg.drawPath(using: .fillStroke)
        }
    }

    private func buildClockColumns(values: [String], mode: ClockStackMode) -> [[String]] {
        let nonEmpty = values.isEmpty ? ["--"] : values
        switch mode {
        case .oneRow:
            return nonEmpty.map { [$0] }
        case .twoRows, .auto:
            var cols: [[String]] = []
            var i = 0
            while i < nonEmpty.count {
                if i + 1 < nonEmpty.count {
                    cols.append([nonEmpty[i], nonEmpty[i + 1]])
                    i += 2
                } else {
                    cols.append([nonEmpty[i]])
                    i += 1
                }
            }
            return cols
        }
    }

    private func clockRowFont(size: CGFloat, mono: Bool) -> NSFont {
        mono ? HIGTheme.monospacedDigits(size, weight: .medium) : NSFont.systemFont(ofSize: size, weight: .medium)
    }

    private func drawClock(bounds: NSRect, state: RenderState, config: ModuleConfig, appConfig: AppConfig, ink: NSColor) {
        let cols = buildClockColumns(values: state.clockValues, mode: appConfig.clockStackMode)
        let compact = appConfig.compactMode
        let twoRowFont = clockRowFont(size: config.customDimension > 0 ? min(11, max(7.5, CGFloat(config.customDimension))) : (compact ? 8.8 : 9.4), mono: appConfig.clockMonospacedFont)
        let oneRowFont = clockRowFont(size: config.customDimension > 0 ? min(13, max(9.5, CGFloat(config.customDimension))) : 11.2, mono: appConfig.clockMonospacedFont)
        let textColor: NSColor = config.colorMode == .accent ? .controlAccentColor : ink

        var x: CGFloat = 2.0
        for (idx, col) in cols.enumerated() {
            if col.count == 2 {
                let w = max(18, max(measureWidth(col[0], font: twoRowFont), measureWidth(col[1], font: twoRowFont)))
                drawAlignedText(col[0], in: NSRect(x: x, y: 11.3, width: w, height: 9.6), font: twoRowFont, color: textColor, alignment: appConfig.clockAlignment)
                drawAlignedText(col[1], in: NSRect(x: x, y: 1.0, width: w, height: 10.2), font: twoRowFont, color: textColor, alignment: appConfig.clockAlignment)
                x += w
            } else if let single = col.first {
                let w = max(20, measureWidth(single, font: oneRowFont))
                drawAlignedText(single, in: NSRect(x: x, y: 0, width: w, height: bounds.height), font: oneRowFont, color: textColor, alignment: appConfig.clockAlignment)
                x += w
            }
            if idx < cols.count - 1 { x += 5.0 }
        }
    }

    private func drawAlignedText(_ text: String, in rect: NSRect, font: NSFont, color: NSColor, alignment: ClockAlignment) {
        switch alignment {
        case .left:
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: NSPoint(x: rect.minX, y: rect.midY - size.height / 2.0), withAttributes: attrs)
        case .center:
            drawCenteredText(text, in: rect, font: font, color: color)
        case .right:
            drawRightText(text, in: rect, font: font, color: color)
        }
    }

    private func formatRate(_ bps: Double, config: ModuleConfig) -> String {
        let safe = max(0, bps.isFinite ? bps : 0)
        if config.netUseBits {
            let bits = safe * 8.0
            let unit = config.netShowUnits
            if bits < 100 { return unit ? "0k" : "0" }
            let kb = bits / 1000.0
            if kb < 10 { return String(format: unit ? "%.1fk" : "%.1f", kb) }
            if kb < 1000 { return String(format: unit ? "%.0fk" : "%.0f", kb) }
            let mb = kb / 1000.0
            if mb < 10 { return String(format: unit ? "%.1fm" : "%.1f", mb) }
            if mb < 1000 { return String(format: unit ? "%.0fm" : "%.0f", mb) }
            return String(format: unit ? "%.1fg" : "%.1f", mb / 1000.0)
        }
        let unit = config.netShowUnits
        if safe < 100 { return unit ? "0K" : "0" }
        let kb = safe / 1024.0
        if kb < 10 { return String(format: unit ? "%.1fK" : "%.1f", kb) }
        if kb < 1000 { return String(format: unit ? "%.0fK" : "%.0f", kb) }
        let mb = kb / 1024.0
        if mb < 10 { return String(format: unit ? "%.1fM" : "%.1f", mb) }
        if mb < 1000 { return String(format: unit ? "%.0fM" : "%.0f", mb) }
        return String(format: unit ? "%.1fG" : "%.1f", mb / 1024.0)
    }

    // MARK: - Text & Geometry Helpers

    private func drawCenteredText(_ text: String, in rect: NSRect, font: NSFont, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attrs)
        let point = NSPoint(x: rect.midX - size.width / 2.0, y: rect.midY - size.height / 2.0)
        (text as NSString).draw(at: point, withAttributes: attrs)
    }

    private func drawRightText(_ text: String, in rect: NSRect, font: NSFont, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attrs)
        let point = NSPoint(x: rect.maxX - size.width, y: rect.midY - size.height / 2.0)
        (text as NSString).draw(at: point, withAttributes: attrs)
    }

    private func measureWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private func speedValueFont() -> NSFont {
        HIGTheme.monospacedDigits(8.8, weight: .semibold)
    }

    private func clockDateFont() -> NSFont {
        NSFont.systemFont(ofSize: 7.2, weight: .medium)
    }

    private func clockTimeFont() -> NSFont {
        HIGTheme.monospacedDigits(10.0, weight: .semibold)
    }

    private func pixelAlignedStrokeRect(_ rect: CGRect, lineWidth: CGFloat, scale: CGFloat) -> CGRect {
        let half = lineWidth * 0.5
        let x1 = (rect.minX * scale).rounded() / scale + half
        let y1 = (rect.minY * scale).rounded() / scale + half
        let x2 = (rect.maxX * scale).rounded() / scale - half
        let y2 = (rect.maxY * scale).rounded() / scale - half
        return CGRect(x: x1, y: y1, width: max(1, x2 - x1), height: max(1, y2 - y1))
    }

    private func shortTag(for module: ModuleID) -> String {
        switch module {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .ram: return "RAM"
        case .disk: return "SSD"
        case .net: return "NET"
        case .battery: return "BAT"
        case .sensors: return "TMP"
        case .clock: return "CLK"
        case .bluetooth: return "BT"
        }
    }

    private func ultraCompactSpeed(_ bps: Double) -> String {
        let safe = max(0, bps.isFinite ? bps : 0)
        if safe < 100 { return "0K" }
        let kb = safe / 1024.0
        if kb < 10 { return String(format: "%.1fK", kb) }
        if kb < 1000 { return String(format: "%.0fK", kb) }
        let mb = kb / 1024.0
        if mb < 10 { return String(format: "%.1fM", mb) }
        if mb < 1000 { return String(format: "%.0fM", mb) }
        let gb = mb / 1024.0
        return String(format: "%.1fG", gb)
    }

    private func clamp01(_ v: Double) -> Double {
        guard v.isFinite else { return 0 }
        return max(0, min(1, v))
    }

    private func tail(_ arr: [Float], count: Int) -> [Float] {
        guard arr.count > count else { return arr }
        return Array(arr.suffix(count))
    }

    private func quantizeRate(_ bps: Double) -> Int {
        let safe = max(0, bps.isFinite ? bps : 0)
        if safe < 100 { return 0 }
        if safe < 10 * 1024 { return 1 + Int((safe / 102.4).rounded()) }
        if safe < 1024 * 1024 { return 100 + Int((safe / 1024.0).rounded()) }
        return 10000 + Int((safe / (1024 * 1024 / 10)).rounded())
    }

    private static let clockTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static func localizedUltraShortDate(_ date: Date) -> String {
        let f = DateFormatter()
        let lang = resolvedLanguage()
        switch lang {
        case .zhHans, .zhHant:
            f.locale = Locale(identifier: lang == .zhHans ? "zh_CN" : "zh_TW")
            f.dateFormat = "M/d E"
        default:
            f.locale = Locale(identifier: "en_US")
            f.dateFormat = "EEE d"
        }
        return f.string(from: date)
    }

    // MARK: - Programmatic App Icon

    public static func renderAppIconImage(size: CGFloat) -> NSImage {
        let scale: CGFloat = size >= 256 ? 1.0 : 2.0
        let px = max(16, Int(ceil(size * scale)))
        let image = NSImage(size: NSSize(width: size, height: size))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return image
        }
        rep.size = NSSize(width: size, height: size)

        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return image
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext

        let pad = size * 0.08
        let rect = CGRect(x: pad, y: pad, width: size - pad * 2, height: size - pad * 2)
        let corner = rect.width * 0.225
        let squircle = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)

        cg.saveGState()
        cg.addPath(squircle)
        cg.clip()

        let colors = [
            NSColor(srgbRed: 0.09, green: 0.14, blue: 0.24, alpha: 1.0).cgColor,
            NSColor(srgbRed: 0.04, green: 0.07, blue: 0.14, alpha: 1.0).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            cg.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.minX, y: rect.maxY),
                end: CGPoint(x: rect.maxX, y: rect.minY),
                options: []
            )
        }

        let barColor = NSColor(srgbRed: 0.25, green: 0.78, blue: 0.96, alpha: 0.25).cgColor
        cg.setFillColor(barColor)
        let barSpecs: [(CGFloat, CGFloat)] = [(0.24, 0.28), (0.43, 0.44), (0.62, 0.62)]
        for (xFrac, hFrac) in barSpecs {
            let bx = rect.minX + rect.width * xFrac
            let bw = rect.width * 0.13
            let bh = rect.height * hFrac
            let by = rect.minY + rect.height * 0.16
            cg.addPath(CGPath(roundedRect: CGRect(x: bx, y: by, width: bw, height: bh), cornerWidth: bw * 0.25, cornerHeight: bw * 0.25, transform: nil))
            cg.fillPath()
        }

        let wave = CGMutablePath()
        let pts: [(CGFloat, CGFloat)] = [
            (0.14, 0.42), (0.31, 0.42), (0.40, 0.66), (0.49, 0.26), (0.58, 0.74), (0.67, 0.48), (0.86, 0.48),
        ]
        for (i, p) in pts.enumerated() {
            let pt = CGPoint(x: rect.minX + rect.width * p.0, y: rect.minY + rect.height * p.1)
            if i == 0 { wave.move(to: pt) } else { wave.addLine(to: pt) }
        }
        cg.setStrokeColor(NSColor(srgbRed: 0.26, green: 0.87, blue: 0.74, alpha: 1.0).cgColor)
        cg.setLineWidth(max(1.5, rect.width * 0.058))
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.addPath(wave)
        cg.strokePath()

        cg.restoreGState()

        cg.setStrokeColor(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.18).cgColor)
        cg.setLineWidth(max(0.75, size * 0.012))
        cg.addPath(squircle)
        cg.strokePath()

        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(rep)
        return image
    }
}
