import AppKit
import StatCore

public enum HIGTheme {
    // MARK: - Glass / Material Containers

    public enum GlassStyle {
        case regular
        case clear
    }

    /// Creates a macOS 26/27 native `NSGlassEffectView` container (placing `content` in `contentView`),
    /// falling back gracefully to `NSVisualEffectView` on macOS 14–15.
    public static func makeGlassContainer(
        content: NSView,
        cornerRadius: CGFloat = 14,
        style: GlassStyle = .regular,
        fallbackMaterial: NSVisualEffectView.Material = .popover
    ) -> NSView {
        content.translatesAutoresizingMaskIntoConstraints = false
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.cornerRadius = cornerRadius
            glass.style = (style == .clear) ? .clear : .regular
            glass.contentView = content
            return glass
        } else {
            let effect = NSVisualEffectView()
            effect.translatesAutoresizingMaskIntoConstraints = false
            effect.material = fallbackMaterial
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.masksToBounds = true
            effect.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: effect.topAnchor),
                content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
                content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            ])
            return effect
        }
    }

    /// Semantic card view used inside popovers and dashboard grids.
    public static func makeCardView(cornerRadius: CGFloat = 10) -> NSView {
        let view = CardContainerView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.wantsLayer = true
        view.cornerRadius = cornerRadius
        view.updateAppearanceColors()
        return view
    }

    public static func makeFlexibleSpacer() -> NSView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let w = spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        w.priority = .init(250)
        w.isActive = true
        let h = spacer.heightAnchor.constraint(equalToConstant: 1)
        h.priority = .init(250)
        h.isActive = true
        return spacer
    }

    public static func makeDivider() -> NSBox {
        let line = NSBox()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.boxType = .separator
        return line
    }

    // MARK: - Typography

    public static func titleFont(_ size: CGFloat = 14, weight: NSFont.Weight = .semibold) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    public static func bodyFont(_ size: CGFloat = 12, weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    public static func captionFont(_ size: CGFloat = 11, weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    public static func monospacedDigits(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    public static func makeLabel(
        _ text: String = "",
        font: NSFont = bodyFont(),
        color: NSColor = .labelColor,
        alignment: NSTextAlignment = .left
    ) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = font
        label.textColor = color
        label.alignment = alignment
        label.lineBreakMode = .byTruncatingTail
        label.isSelectable = false
        return label
    }

    // MARK: - Semantic Colors

    public static func pressureColor(_ level: MemoryPressureLevel) -> NSColor {
        switch level {
        case .normal: return .systemGreen
        case .warn: return .systemOrange
        case .critical: return .systemRed
        }
    }

    public static func utilizationColor(_ ratio: Double) -> NSColor {
        if ratio >= 0.85 { return .systemRed }
        if ratio >= 0.65 { return .systemOrange }
        return .systemGreen
    }

    public static func temperatureColor(_ celsius: Double) -> NSColor {
        if celsius >= 90 { return .systemRed }
        if celsius >= 75 { return .systemOrange }
        return .labelColor
    }

    public static func moduleTint(_ module: ModuleID) -> NSColor {
        switch module {
        case .cpu: return .systemBlue
        case .gpu: return .systemPurple
        case .ram: return .systemTeal
        case .disk: return .systemOrange
        case .net: return .systemGreen
        case .battery: return .systemGreen
        case .sensors: return .systemRed
        case .clock: return .controlAccentColor
        case .bluetooth: return .systemIndigo
        }
    }

    public static func moduleSymbolName(_ module: ModuleID) -> String {
        switch module {
        case .cpu: return "cpu"
        case .gpu: return "sparkles.rectangle.stack"
        case .ram: return "memorychip"
        case .disk: return "internaldrive"
        case .net: return "network"
        case .battery: return "battery.100percent"
        case .sensors: return "thermometer.medium"
        case .clock: return "clock"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        }
    }

    // MARK: - SF Symbols

    public static func symbol(
        _ name: String,
        size: CGFloat = 13,
        weight: NSFont.Weight = .medium,
        color: NSColor? = nil
    ) -> NSImage? {
        let fallback = "gauge.medium"
        var image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        if image == nil && name == "battery.100percent" {
            image = NSImage(systemSymbolName: "battery.100", accessibilityDescription: nil)
        }
        if image == nil && name == "battery.100percent.bolt" {
            image = NSImage(systemSymbolName: "battery.100.bolt", accessibilityDescription: nil)
        }
        if image == nil {
            image = NSImage(systemSymbolName: fallback, accessibilityDescription: nil)
        }
        guard let base = image else { return nil }
        var config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        if let color {
            config = config.applying(NSImage.SymbolConfiguration(hierarchicalColor: color))
        }
        return base.withSymbolConfiguration(config) ?? base
    }

    public static func batterySymbolName(chargeRatio: Double, isCharging: Bool) -> String {
        if isCharging {
            return "battery.100percent.bolt"
        }
        if chargeRatio >= 0.875 { return "battery.100percent" }
        if chargeRatio >= 0.625 { return "battery.75percent" }
        if chargeRatio >= 0.375 { return "battery.50percent" }
        if chargeRatio >= 0.125 { return "battery.25percent" }
        return "battery.0percent"
    }

    // MARK: - Formatting Helpers

    public static func formatBytes(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var scaled = value
        var idx = 0
        while scaled >= 1024 && idx < units.count - 1 {
            scaled /= 1024
            idx += 1
        }
        if idx == 0 {
            return "\(bytes) B"
        }
        if scaled >= 100 {
            return String(format: "%.0f %@", scaled, units[idx])
        }
        if scaled >= 10 {
            return String(format: "%.1f %@", scaled, units[idx])
        }
        return String(format: "%.2f %@", scaled, units[idx])
    }

    public static func formatBytesPerSec(_ bps: Double, compact: Bool = false) -> String {
        let safe = max(0, bps.isFinite ? bps : 0)
        if compact {
            if safe < 100 { return "0 KB/s" }
            let kb = safe / 1024
            if kb < 10 { return String(format: "%.1f KB/s", kb) }
            if kb < 1000 { return String(format: "%.0f KB/s", kb) }
            let mb = kb / 1024
            if mb < 10 { return String(format: "%.1f MB/s", mb) }
            if mb < 1000 { return String(format: "%.0f MB/s", mb) }
            let gb = mb / 1024
            return String(format: "%.1f GB/s", gb)
        }
        if safe < 1024 { return String(format: "%.0f B/s", safe) }
        let kb = safe / 1024
        if kb < 1024 { return String(format: kb >= 100 ? "%.0f KB/s" : "%.1f KB/s", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: mb >= 100 ? "%.0f MB/s" : "%.1f MB/s", mb) }
        let gb = mb / 1024
        return String(format: "%.2f GB/s", gb)
    }

    public static func formatPercent(_ ratio: Double, decimals: Int = 0) -> String {
        let pct = max(0, min(100, (ratio.isFinite ? ratio : 0) * 100))
        if decimals <= 0 {
            return String(format: "%.0f%%", pct)
        }
        return String(format: "%.\(decimals)f%%", pct)
    }

    public static func formatWatts(_ watts: Double) -> String {
        let safe = watts.isFinite ? watts : 0
        return abs(safe) >= 10 ? String(format: "%.1f W", safe) : String(format: "%.2f W", safe)
    }

    public static func formatTemp(_ celsius: Double) -> String {
        let safe = celsius.isFinite ? celsius : 0
        return String(format: "%.0f°C", safe)
    }

    public static func formatUptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        if days > 0 {
            return "\(days)d \(hours)h \(mins)m"
        }
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(mins)m"
    }

    public static func formatRPM(_ rpm: Double) -> String {
        let safe = max(0, rpm.isFinite ? rpm : 0)
        return String(format: "%.0f RPM", safe)
    }

    public static func formatFrequency(_ mhz: Double) -> String {
        let safe = max(0, mhz.isFinite ? mhz : 0)
        if safe >= 1000 {
            return String(format: "%.2f GHz", safe / 1000.0)
        }
        return String(format: "%.0f MHz", safe)
    }

    public static func formatDurationMinutes(_ minutes: Int, short: Bool = true) -> String {
        let m = max(0, minutes)
        let h = m / 60
        let rem = m % 60
        if short {
            return String(format: "%d:%02d", h, rem)
        }
        let lang = resolvedLanguage()
        if lang == .zhHans || lang == .zhHant {
            let hourUnit = (lang == .zhHant) ? "小時" : "小时"
            if h > 0 && rem > 0 { return "\(h)\(hourUnit)\(rem)分" }
            if h > 0 { return "\(h)\(hourUnit)" }
            return "\(rem)分"
        }
        if h > 0 && rem > 0 { return "\(h)h \(rem)m" }
        if h > 0 { return "\(h)h" }
        return "\(rem)m"
    }

    public static func formatBitsPerSec(_ bps: Double, compact: Bool = false) -> String {
        let bits = max(0, bps.isFinite ? bps : 0) * 8.0
        if bits < 1000 { return compact ? String(format: "%.0fb", bits) : String(format: "%.0f bps", bits) }
        let kb = bits / 1000.0
        if kb < 1000 { return compact ? String(format: kb >= 100 ? "%.0fk" : "%.1fk", kb) : String(format: kb >= 100 ? "%.0f Kbps" : "%.1f Kbps", kb) }
        let mb = kb / 1000.0
        if mb < 1000 { return compact ? String(format: mb >= 100 ? "%.0fm" : "%.1fm", mb) : String(format: mb >= 100 ? "%.0f Mbps" : "%.1f Mbps", mb) }
        let gb = mb / 1000.0
        return compact ? String(format: "%.1fg", gb) : String(format: "%.2f Gbps", gb)
    }

    public static func formatMetricValue(_ value: Double, unit: String) -> String {
        let safe = value.isFinite ? value : 0
        switch unit {
        case "%", "percent":
            return String(format: "%.1f%%", safe)
        case "ratio":
            return formatPercent(safe, decimals: 1)
        case "B/s", "bytes/s":
            return formatBytesPerSec(safe)
        case "B", "bytes":
            return formatBytes(UInt64(max(0, safe)))
        case "C", "°C":
            return String(format: "%.1f°C", safe)
        case "W":
            return formatWatts(safe)
        case "RPM":
            return formatRPM(safe)
        case "MHz":
            return formatFrequency(safe)
        default:
            if unit.isEmpty {
                return String(format: "%.1f", safe)
            }
            return String(format: "%.1f %@", safe, unit)
        }
    }
}

/// Appearance-reactive semantic card container (zero hardcoded white/lightGray fills).
final class CardContainerView: NSView {
    var cornerRadius: CGFloat = 10 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func updateLayer() {
        updateAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        updateAppearanceColors()
    }

    func updateAppearanceColors() {
        guard let layer else { return }
        layer.cornerRadius = cornerRadius
        layer.masksToBounds = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.42).cgColor
            layer.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
            layer.borderWidth = 0.5
        }
    }
}
