import AppKit
import CoreGraphics
import StatCore

/// Lightweight zero-timer CoreGraphics chart view for popovers and dashboard cards.
/// Supports line, dual-line, bar, segmented pie/donut, and min-max-mean history band modes.
public final class SparklineView: NSView {
    public enum Mode {
        case line
        case dualLine
        case bar
        case pie
        case historyBand
    }

    public struct PieSlice {
        public let value: Double
        public let color: NSColor

        public init(value: Double, color: NSColor) {
            self.value = value
            self.color = color
        }
    }

    public struct BarGroup {
        public let label: String
        public let count: Int
        public let color: NSColor

        public init(label: String, count: Int, color: NSColor) {
            self.label = label
            self.count = count
            self.color = color
        }
    }

    public var mode: Mode = .line {
        didSet { needsDisplay = true }
    }

    public var primaryValues: [Float] = [] {
        didSet { needsDisplay = true }
    }

    public var secondaryValues: [Float] = [] {
        didSet { needsDisplay = true }
    }

    public var barColors: [NSColor] = [] {
        didSet { needsDisplay = true }
    }

    public var barGroups: [BarGroup] = [] {
        didSet { needsDisplay = true }
    }

    public var primaryColor: NSColor = .controlAccentColor {
        didSet { needsDisplay = true }
    }

    public var secondaryColor: NSColor = .systemOrange {
        didSet { needsDisplay = true }
    }

    public var maxScale: Double? {
        didSet { needsDisplay = true }
    }

    public var pieSlices: [PieSlice] = [] {
        didSet { needsDisplay = true }
    }

    public var centerText: String? {
        didSet { needsDisplay = true }
    }

    public var historyBuckets: [HistoryBucket] = [] {
        didSet { needsDisplay = true }
    }

    public var historyUnit: String = "" {
        didSet { needsDisplay = true }
    }

    public var showAxes: Bool = false {
        didSet { needsDisplay = true }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.image)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.image)
    }

    public override var isOpaque: Bool { false }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        _ = window?.backingScaleFactor ?? 2.0
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)

        switch mode {
        case .line:
            drawLineChart(cg: cg, dual: false)
        case .dualLine:
            drawLineChart(cg: cg, dual: true)
        case .bar:
            drawBarChart(cg: cg)
        case .pie:
            drawPieChart(cg: cg)
        case .historyBand:
            drawHistoryChart(cg: cg)
        }
    }

    // MARK: - Line / Dual Line

    private func drawLineChart(cg: CGContext, dual: Bool) {
        let plotRect = bounds.insetBy(dx: 1, dy: 2)
        guard plotRect.width > 4, plotRect.height > 4 else { return }

        // Subtle baseline & mid gridline
        cg.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.3).cgColor)
        cg.setLineWidth(0.5)
        cg.move(to: CGPoint(x: plotRect.minX, y: plotRect.midY))
        cg.addLine(to: CGPoint(x: plotRect.maxX, y: plotRect.midY))
        cg.strokePath()

        let peakPrimary = primaryValues.max().map(Double.init) ?? 0
        let peakSecondary = dual ? (secondaryValues.max().map(Double.init) ?? 0) : 0
        let resolvedMax = max(1e-6, maxScale ?? max(peakPrimary, peakSecondary, 1.0))

        if dual && secondaryValues.count >= 2 {
            strokeSeries(cg: cg, values: secondaryValues, rect: plotRect, maxVal: resolvedMax, color: secondaryColor, fillAlpha: 0.12)
        }
        if primaryValues.count >= 2 {
            strokeSeries(cg: cg, values: primaryValues, rect: plotRect, maxVal: resolvedMax, color: primaryColor, fillAlpha: 0.22)
        } else if let single = primaryValues.first {
            strokeSeries(cg: cg, values: [single, single], rect: plotRect, maxVal: resolvedMax, color: primaryColor, fillAlpha: 0.18)
        }
    }

    private func strokeSeries(
        cg: CGContext,
        values: [Float],
        rect: NSRect,
        maxVal: Double,
        color: NSColor,
        fillAlpha: CGFloat
    ) {
        let count = values.count
        guard count >= 2 else { return }

        let line = CGMutablePath()
        let fill = CGMutablePath()
        for i in 0..<count {
            let norm = CGFloat(max(0, min(1, Double(values[i]) / maxVal)))
            let x = rect.minX + CGFloat(i) / CGFloat(count - 1) * rect.width
            let y = rect.minY + norm * rect.height
            if i == 0 {
                line.move(to: CGPoint(x: x, y: y))
                fill.move(to: CGPoint(x: x, y: rect.minY))
                fill.addLine(to: CGPoint(x: x, y: y))
            } else {
                line.addLine(to: CGPoint(x: x, y: y))
                fill.addLine(to: CGPoint(x: x, y: y))
            }
        }
        fill.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        fill.closeSubpath()

        cg.setFillColor(color.withAlphaComponent(fillAlpha).cgColor)
        cg.addPath(fill)
        cg.fillPath()

        cg.setStrokeColor(color.cgColor)
        cg.setLineWidth(1.5)
        cg.setLineJoin(.round)
        cg.setLineCap(.round)
        cg.addPath(line)
        cg.strokePath()
    }

    // MARK: - Bar Chart

    private func drawBarChart(cg: CGContext) {
        let rect = bounds.insetBy(dx: 1, dy: 2)
        guard rect.width > 4, rect.height > 4, !primaryValues.isEmpty else { return }
        let count = primaryValues.count
        let maxVal = max(1e-6, maxScale ?? 1.0)
        let hasValidGroups = barGroups.count >= 2 && barGroups.reduce(0) { $0 + max(0, $1.count) } == count

        if hasValidGroups {
            let labelHeight: CGFloat = 12.0
            let barRect = CGRect(x: rect.minX, y: rect.minY + labelHeight, width: rect.width, height: max(8, rect.height - labelHeight))
            let gap: CGFloat = count > 16 ? 1.5 : 2.0
            let groupGap: CGFloat = 5.0
            let totalGaps = CGFloat(count - 1) * gap + CGFloat(barGroups.count - 1) * groupGap
            let barW = max(1.8, (barRect.width - totalGaps) / CGFloat(count))
            let labelFont = HIGTheme.monospacedDigits(8.5, weight: .medium)

            var x = barRect.minX
            var valueIndex = 0
            for (gIdx, group) in barGroups.enumerated() where group.count > 0 {
                let groupStartX = x
                for j in 0..<group.count {
                    let norm = CGFloat(max(0.03, min(1.0, Double(primaryValues[valueIndex]) / maxVal)))
                    let h = norm * barRect.height
                    let color = valueIndex < barColors.count ? barColors[valueIndex] : group.color

                    cg.setFillColor(NSColor.quaternaryLabelColor.withAlphaComponent(0.22).cgColor)
                    cg.addPath(CGPath(roundedRect: CGRect(x: x, y: barRect.minY, width: barW, height: barRect.height), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
                    cg.fillPath()

                    cg.setFillColor(color.cgColor)
                    cg.addPath(CGPath(roundedRect: CGRect(x: x, y: barRect.minY, width: barW, height: h), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
                    cg.fillPath()

                    valueIndex += 1
                    x += barW
                    if j < group.count - 1 { x += gap }
                }
                let groupEndX = x
                if !group.label.isEmpty {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: labelFont,
                        .foregroundColor: group.color.withAlphaComponent(0.85),
                    ]
                    let nsLabel = group.label as NSString
                    let sz = nsLabel.size(withAttributes: attrs)
                    let centerX = (groupStartX + groupEndX) / 2.0
                    let clampedX = max(rect.minX, min(rect.maxX - sz.width, centerX - sz.width / 2.0))
                    nsLabel.draw(at: NSPoint(x: clampedX, y: rect.minY + (labelHeight - sz.height) / 2.0 - 0.5), withAttributes: attrs)
                }
                if gIdx < barGroups.count - 1 {
                    x += gap + groupGap
                }
            }
            return
        }

        let gap: CGFloat = count > 16 ? 1.5 : 2.5
        let barW = max(2.0, (rect.width - CGFloat(count - 1) * gap) / CGFloat(count))

        for i in 0..<count {
            let norm = CGFloat(max(0.03, min(1.0, Double(primaryValues[i]) / maxVal)))
            let x = rect.minX + CGFloat(i) * (barW + gap)
            let h = norm * rect.height
            let color = i < barColors.count ? barColors[i] : primaryColor

            cg.setFillColor(NSColor.quaternaryLabelColor.withAlphaComponent(0.25).cgColor)
            cg.addPath(CGPath(roundedRect: CGRect(x: x, y: rect.minY, width: barW, height: rect.height), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            cg.fillPath()

            cg.setFillColor(color.cgColor)
            cg.addPath(CGPath(roundedRect: CGRect(x: x, y: rect.minY, width: barW, height: h), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            cg.fillPath()
        }
    }

    // MARK: - Pie / Donut

    private func drawPieChart(cg: CGContext) {
        let side = min(bounds.width, bounds.height)
        guard side > 10 else { return }
        let lineW = max(6, side * 0.14)
        let radius = side / 2 - lineW / 2 - 2
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        cg.setStrokeColor(NSColor.quaternaryLabelColor.withAlphaComponent(0.25).cgColor)
        cg.setLineWidth(lineW)
        cg.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        cg.strokePath()

        let total = pieSlices.reduce(0.0) { $0 + max(0, $1.value) }
        if total > 0 {
            var angle: CGFloat = .pi / 2
            let denom = max(1.0, total)
            for slice in pieSlices where slice.value > 0 {
                let sweep = CGFloat(slice.value / denom) * .pi * 2
                let end = angle - sweep
                cg.setStrokeColor(slice.color.cgColor)
                cg.setLineWidth(lineW)
                cg.setLineCap(.butt)
                cg.addArc(center: center, radius: radius, startAngle: angle, endAngle: end, clockwise: true)
                cg.strokePath()
                angle = end
            }
        }

        if let centerText, !centerText.isEmpty {
            let font = HIGTheme.monospacedDigits(max(10, side * 0.19), weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
            let size = (centerText as NSString).size(withAttributes: attrs)
            (centerText as NSString).draw(
                at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2),
                withAttributes: attrs
            )
        }
    }

    // MARK: - History Band Chart

    private func drawHistoryChart(cg: CGContext) {
        let compact = bounds.height < 90
        let leftMargin: CGFloat = showAxes ? (compact ? 38 : 58) : 6
        let bottomMargin: CGFloat = showAxes ? (compact ? 16 : 22) : 6
        let topMargin: CGFloat = compact ? 6 : 10
        let rightMargin: CGFloat = compact ? 6 : 12
        let rect = NSRect(
            x: leftMargin,
            y: bottomMargin,
            width: max(10, bounds.width - leftMargin - rightMargin),
            height: max(10, bounds.height - topMargin - bottomMargin)
        )

        guard !historyBuckets.isEmpty else { return }

        let minRaw = historyBuckets.map(\.minimum).min() ?? 0
        let maxRaw = historyBuckets.map(\.maximum).max() ?? 1
        let yMin = minRaw >= 0 ? 0.0 : minRaw
        let yMax: Double
        if let fixed = maxScale, fixed > yMin {
            yMax = max(fixed, maxRaw)
        } else {
            yMax = yMin + max(1e-6, (maxRaw - yMin) * 1.1)
        }
        let span = max(1e-6, yMax - yMin)

        let tMin = historyBuckets.first!.timestamp
        let tMax = max(tMin + 1, historyBuckets.last!.timestamp)

        // Horizontal gridlines & Y labels
        let steps = compact ? 2 : 4
        let labelFont = HIGTheme.monospacedDigits(compact ? 8.5 : 10, weight: .regular)
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        for i in 0...steps {
            let frac = CGFloat(i) / CGFloat(steps)
            let y = rect.minY + frac * rect.height
            cg.setStrokeColor(NSColor.separatorColor.withAlphaComponent(i == 0 ? 0.6 : 0.25).cgColor)
            cg.setLineWidth(i == 0 ? 1.0 : 0.5)
            cg.move(to: CGPoint(x: rect.minX, y: y))
            cg.addLine(to: CGPoint(x: rect.maxX, y: y))
            cg.strokePath()

            if showAxes {
                let val = yMin + Double(frac) * span
                let text = HIGTheme.formatMetricValue(val, unit: historyUnit)
                let sz = (text as NSString).size(withAttributes: labelAttrs)
                let labelY = max(rect.minY - 2, min(bounds.height - sz.height, y - sz.height / 2))
                (text as NSString).draw(at: NSPoint(x: max(0, rect.minX - sz.width - 4), y: labelY), withAttributes: labelAttrs)
            }
        }

        // X-axis labels
        if showAxes {
            let spanSec = tMax - tMin
            let fmt = DateFormatter()
            fmt.dateFormat = spanSec <= 86400 * 1.5 ? "HH:mm" : "MM/dd HH:mm"
            let ticks = compact ? 3 : 5
            for i in 0..<ticks {
                let frac = Double(i) / Double(ticks - 1)
                let ts = tMin + frac * spanSec
                let text = fmt.string(from: Date(timeIntervalSince1970: ts))
                let sz = (text as NSString).size(withAttributes: labelAttrs)
                var x = rect.minX + CGFloat(frac) * rect.width - sz.width / 2
                x = max(rect.minX, min(rect.maxX - sz.width, x))
                (text as NSString).draw(at: NSPoint(x: x, y: compact ? 2 : 4), withAttributes: labelAttrs)
            }
        }

        func point(ts: Double, value: Double) -> CGPoint {
            let xFrac = CGFloat((ts - tMin) / (tMax - tMin))
            let yFrac = CGFloat((value - yMin) / (yMax - yMin))
            return CGPoint(
                x: rect.minX + max(0, min(1, xFrac)) * rect.width,
                y: rect.minY + max(0, min(1, yFrac)) * rect.height
            )
        }

        // Min-max envelope band
        if historyBuckets.count >= 2 {
            let band = CGMutablePath()
            for (idx, b) in historyBuckets.enumerated() {
                let p = point(ts: b.timestamp, value: b.maximum)
                if idx == 0 { band.move(to: p) } else { band.addLine(to: p) }
            }
            for b in historyBuckets.reversed() {
                band.addLine(to: point(ts: b.timestamp, value: b.minimum))
            }
            band.closeSubpath()
            cg.setFillColor(primaryColor.withAlphaComponent(0.16).cgColor)
            cg.addPath(band)
            cg.fillPath()
        }

        // Mean line
        let meanPath = CGMutablePath()
        for (idx, b) in historyBuckets.enumerated() {
            let p = point(ts: b.timestamp, value: b.mean)
            if idx == 0 { meanPath.move(to: p) } else { meanPath.addLine(to: p) }
        }
        cg.setStrokeColor(primaryColor.cgColor)
        cg.setLineWidth(1.8)
        cg.setLineJoin(.round)
        cg.setLineCap(.round)
        cg.addPath(meanPath)
        cg.strokePath()

        if historyBuckets.count == 1, let only = historyBuckets.first {
            let p = point(ts: only.timestamp, value: only.mean)
            cg.setFillColor(primaryColor.cgColor)
            cg.fillEllipse(in: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6))
        }
    }
}
