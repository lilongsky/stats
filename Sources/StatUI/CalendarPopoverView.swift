import AppKit
import StatCore

public struct CalendarDay: Equatable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int
    public let isCurrentMonth: Bool
    public let weekday: Int   // 1 = Sunday ... 7 = Saturday (Gregorian)
    public let weekOfYear: Int

    public init(year: Int, month: Int, day: Int, isCurrentMonth: Bool, weekday: Int, weekOfYear: Int) {
        self.year = year
        self.month = month
        self.day = day
        self.isCurrentMonth = isCurrentMonth
        self.weekday = weekday
        self.weekOfYear = weekOfYear
    }
}

/// Pure AppKit HIG calendar view with 6×7 = 42 reusable day cells,
/// native `NSPopUpButton` month/year selectors, optional week numbers,
/// full VoiceOver support, and keyboard navigation.
public final class CalendarPopoverView: NSView {
    /// Generates an exact 6×7 (42-cell) Gregorian month grid with proper leap-year & year-boundary handling.
    public static func monthGrid(year: Int, month: Int, firstWeekday: Int = Calendar.current.firstWeekday) -> [CalendarDay] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let clampedFirst = ((firstWeekday - 1) % 7 + 7) % 7 + 1
        cal.firstWeekday = clampedFirst
        cal.minimumDaysInFirstWeek = 4

        let normalizedMonth = max(1, min(12, month))
        guard let firstOfMonth = cal.date(from: DateComponents(year: year, month: normalizedMonth, day: 1, hour: 12)) else {
            return []
        }

        let startWeekday = cal.component(.weekday, from: firstOfMonth)
        let leadingDays = (startWeekday - clampedFirst + 7) % 7
        guard let gridStart = cal.date(byAdding: .day, value: -leadingDays, to: firstOfMonth) else {
            return []
        }

        var result: [CalendarDay] = []
        result.reserveCapacity(42)

        for offset in 0..<42 {
            guard let date = cal.date(byAdding: .day, value: offset, to: gridStart) else { continue }
            let comps = cal.dateComponents([.year, .month, .day, .weekday, .weekOfYear], from: date)
            let y = comps.year ?? year
            let m = comps.month ?? normalizedMonth
            let d = comps.day ?? 1
            let wd = comps.weekday ?? 1
            let woy = comps.weekOfYear ?? 1
            result.append(CalendarDay(
                year: y,
                month: m,
                day: d,
                isCurrentMonth: (y == year && m == normalizedMonth),
                weekday: wd,
                weekOfYear: woy
            ))
        }
        return result
    }

    // MARK: - State

    public var showWeekNumbers: Bool = AppConfigStore.shared.config.showCalendarWeekNumbers {
        didSet {
            guard showWeekNumbers != oldValue else { return }
            updateWeekColumnVisibility()
            reloadGrid()
        }
    }

    private struct GridKey: Equatable {
        let year: Int
        let month: Int
        let todayY: Int
        let todayM: Int
        let todayD: Int
        let selY: Int
        let selM: Int
        let selD: Int
        let firstWd: Int
        let showWeek: Bool
    }

    private var displayedYear: Int
    private var displayedMonth: Int
    private var selectedDate: (year: Int, month: Int, day: Int)
    private var currentDays: [CalendarDay] = []
    private var lastGridKey: GridKey?
    private let baseYearRange = 1970...2100

    // Reusable UI elements (6 × 7 = 42 day buttons, 6 week labels)
    private let monthPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let yearPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let prevButton = NSButton()
    private let nextButton = NSButton()
    private let todayButton = NSButton()
    private let weekHeaderLabel = HIGTheme.makeLabel(L("clock.weekAbbr"), font: HIGTheme.captionFont(9.5, weight: .semibold), color: .tertiaryLabelColor, alignment: .center)
    private var weekdayLabels: [NSTextField] = []
    private var weekNumberLabels: [NSTextField] = []
    private var dayButtons: [CalendarDayButton] = []
    private var weekColumnViews: [NSView] = []

    public override init(frame frameRect: NSRect) {
        let now = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        self.displayedYear = now.year ?? 2026
        self.displayedMonth = now.month ?? 1
        self.selectedDate = (displayedYear, displayedMonth, now.day ?? 1)
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        buildUI()
        reloadGrid()
    }

    public required init?(coder: NSCoder) {
        let now = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        self.displayedYear = now.year ?? 2026
        self.displayedMonth = now.month ?? 1
        self.selectedDate = (displayedYear, displayedMonth, now.day ?? 1)
        super.init(coder: coder)
        translatesAutoresizingMaskIntoConstraints = false
        buildUI()
        reloadGrid()
    }

    public override var acceptsFirstResponder: Bool { true }

    public func refreshTodayIfNeeded() {
        let todayComps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let key = GridKey(
            year: displayedYear,
            month: displayedMonth,
            todayY: todayComps.year ?? 0,
            todayM: todayComps.month ?? 0,
            todayD: todayComps.day ?? 0,
            selY: selectedDate.year,
            selM: selectedDate.month,
            selD: selectedDate.day,
            firstWd: Calendar.current.firstWeekday,
            showWeek: showWeekNumbers
        )
        guard key != lastGridKey else { return }
        reloadGrid()
    }

    // MARK: - Build Reusable Grid

    private func buildUI() {
        let rootStack = NSStackView()
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.orientation = .vertical
        rootStack.spacing = 6
        rootStack.alignment = .centerX
        addSubview(rootStack)

        // Header bar
        monthPopup.translatesAutoresizingMaskIntoConstraints = false
        monthPopup.controlSize = .small
        monthPopup.font = HIGTheme.bodyFont(11.5, weight: .medium)
        monthPopup.target = self
        monthPopup.action = #selector(monthChanged(_:))
        monthPopup.setAccessibilityLabel(L("clock.month"))

        let monthFmt = DateFormatter()
        monthFmt.locale = resolvedLocale()
        let monthNames = monthFmt.monthSymbols ?? (1...12).map { "\($0)" }
        monthPopup.addItems(withTitles: monthNames)

        yearPopup.translatesAutoresizingMaskIntoConstraints = false
        yearPopup.controlSize = .small
        yearPopup.font = HIGTheme.monospacedDigits(11.5, weight: .medium)
        yearPopup.target = self
        yearPopup.action = #selector(yearChanged(_:))
        yearPopup.setAccessibilityLabel(L("clock.year"))
        yearPopup.addItems(withTitles: baseYearRange.map { "\($0)" })

        configureNavButton(prevButton, symbol: "chevron.left", label: L("clock.prevMonth"), action: #selector(goPrevMonth))
        configureNavButton(nextButton, symbol: "chevron.right", label: L("clock.nextMonth"), action: #selector(goNextMonth))

        todayButton.translatesAutoresizingMaskIntoConstraints = false
        todayButton.title = L("clock.today")
        todayButton.bezelStyle = .inline
        todayButton.controlSize = .small
        todayButton.font = HIGTheme.captionFont(10.5, weight: .medium)
        todayButton.target = self
        todayButton.action = #selector(goToday)
        todayButton.setAccessibilityLabel(L("clock.today"))

        let header = NSStackView(views: [prevButton, monthPopup, yearPopup, nextButton, HIGTheme.makeFlexibleSpacer(), todayButton])
        header.translatesAutoresizingMaskIntoConstraints = false
        header.orientation = .horizontal
        header.spacing = 4
        header.alignment = .centerY
        rootStack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Weekday header row
        let weekdayRow = NSStackView()
        weekdayRow.translatesAutoresizingMaskIntoConstraints = false
        weekdayRow.orientation = .horizontal
        weekdayRow.spacing = 2
        weekdayRow.alignment = .centerY

        weekHeaderLabel.widthAnchor.constraint(equalToConstant: 24).isActive = true
        weekdayRow.addArrangedSubview(weekHeaderLabel)
        weekColumnViews.append(weekHeaderLabel)

        let wdFmt = DateFormatter()
        wdFmt.locale = resolvedLocale()
        let rawWeekdays = wdFmt.veryShortStandaloneWeekdaySymbols ?? wdFmt.shortWeekdaySymbols ?? ["S", "M", "T", "W", "T", "F", "S"]
        let firstWd = max(1, min(7, Calendar.current.firstWeekday))
        for i in 0..<7 {
            let idx = (firstWd - 1 + i) % 7
            let label = HIGTheme.makeLabel(
                rawWeekdays[idx],
                font: HIGTheme.captionFont(10, weight: .semibold),
                color: .secondaryLabelColor,
                alignment: .center
            )
            label.widthAnchor.constraint(equalToConstant: 30).isActive = true
            weekdayLabels.append(label)
            weekdayRow.addArrangedSubview(label)
        }
        rootStack.addArrangedSubview(weekdayRow)

        // 6 × 7 reusable day grid
        let gridStack = NSStackView()
        gridStack.translatesAutoresizingMaskIntoConstraints = false
        gridStack.orientation = .vertical
        gridStack.spacing = 2
        gridStack.alignment = .leading

        for row in 0..<6 {
            let rowStack = NSStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.orientation = .horizontal
            rowStack.spacing = 2
            rowStack.alignment = .centerY

            let weekLbl = HIGTheme.makeLabel("", font: HIGTheme.monospacedDigits(9.5, weight: .regular), color: .tertiaryLabelColor, alignment: .center)
            weekLbl.widthAnchor.constraint(equalToConstant: 24).isActive = true
            weekNumberLabels.append(weekLbl)
            weekColumnViews.append(weekLbl)
            rowStack.addArrangedSubview(weekLbl)

            for col in 0..<7 {
                let cellIndex = row * 7 + col
                let btn = CalendarDayButton()
                btn.tag = cellIndex
                btn.target = self
                btn.action = #selector(dayClicked(_:))
                NSLayoutConstraint.activate([
                    btn.widthAnchor.constraint(equalToConstant: 30),
                    btn.heightAnchor.constraint(equalToConstant: 24),
                ])
                dayButtons.append(btn)
                rowStack.addArrangedSubview(btn)
            }
            gridStack.addArrangedSubview(rowStack)
        }
        rootStack.addArrangedSubview(gridStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        updateWeekColumnVisibility()
    }

    private func configureNavButton(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.image = HIGTheme.symbol(symbol, size: 11, weight: .semibold, color: .secondaryLabelColor)
        button.target = self
        button.action = action
        button.setAccessibilityLabel(label)
        button.toolTip = label
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 20),
            button.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    private func updateWeekColumnVisibility() {
        for v in weekColumnViews {
            v.isHidden = !showWeekNumbers
        }
    }

    private func reloadGrid() {
        let clampedYear = max(baseYearRange.lowerBound, min(baseYearRange.upperBound, displayedYear))
        displayedYear = clampedYear
        monthPopup.selectItem(at: max(0, min(11, displayedMonth - 1)))
        yearPopup.selectItem(at: clampedYear - baseYearRange.lowerBound)

        let days = Self.monthGrid(year: displayedYear, month: displayedMonth, firstWeekday: Calendar.current.firstWeekday)
        currentDays = days

        let todayComps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        lastGridKey = GridKey(
            year: displayedYear,
            month: displayedMonth,
            todayY: todayComps.year ?? 0,
            todayM: todayComps.month ?? 0,
            todayD: todayComps.day ?? 0,
            selY: selectedDate.year,
            selM: selectedDate.month,
            selD: selectedDate.day,
            firstWd: Calendar.current.firstWeekday,
            showWeek: showWeekNumbers
        )
        let monthFmt = DateFormatter()
        monthFmt.locale = resolvedLocale()
        monthFmt.dateStyle = .long
        let gregorian = Calendar(identifier: .gregorian)

        for row in 0..<6 {
            let idx = row * 7
            if idx < days.count {
                let woy = days[idx].weekOfYear
                weekNumberLabels[row].stringValue = "\(woy)"
                weekNumberLabels[row].setAccessibilityLabel("\(L("clock.weekNumber")) \(woy)")
            }
        }

        for i in 0..<min(dayButtons.count, days.count) {
            let d = days[i]
            let isToday = (d.year == todayComps.year && d.month == todayComps.month && d.day == todayComps.day)
            let isSelected = (d.year == selectedDate.year && d.month == selectedDate.month && d.day == selectedDate.day)
            let btn = dayButtons[i]
            btn.configure(day: d.day, isCurrentMonth: d.isCurrentMonth, isToday: isToday, isSelected: isSelected)

            if let date = gregorian.date(from: DateComponents(year: d.year, month: d.month, day: d.day, hour: 12)) {
                var a11y = monthFmt.string(from: date)
                if isToday { a11y += ", \(L("clock.today"))" }
                btn.setAccessibilityLabel(a11y)
            } else {
                btn.setAccessibilityLabel("\(d.year)-\(d.month)-\(d.day)")
            }
        }
    }

    // MARK: - Actions & Keyboard

    @objc private func monthChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if (0..<12).contains(idx) {
            displayedMonth = idx + 1
            reloadGrid()
        }
    }

    @objc private func yearChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        let year = baseYearRange.lowerBound + idx
        if baseYearRange.contains(year) {
            displayedYear = year
            reloadGrid()
        }
    }

    @objc private func goPrevMonth() {
        shiftMonth(by: -1)
    }

    @objc private func goNextMonth() {
        shiftMonth(by: 1)
    }

    @objc private func goToday() {
        let now = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        displayedYear = now.year ?? displayedYear
        displayedMonth = now.month ?? displayedMonth
        selectedDate = (displayedYear, displayedMonth, now.day ?? 1)
        reloadGrid()
    }

    @objc private func dayClicked(_ sender: NSButton) {
        let idx = sender.tag
        guard currentDays.indices.contains(idx) else { return }
        let day = currentDays[idx]
        selectedDate = (day.year, day.month, day.day)
        if !day.isCurrentMonth {
            displayedYear = day.year
            displayedMonth = day.month
        }
        reloadGrid()
    }

    private func shiftMonth(by delta: Int) {
        var m = displayedMonth + delta
        var y = displayedYear
        while m < 1 {
            m += 12
            y -= 1
        }
        while m > 12 {
            m -= 12
            y += 1
        }
        displayedYear = max(baseYearRange.lowerBound, min(baseYearRange.upperBound, y))
        displayedMonth = m
        reloadGrid()
    }

    private func shiftSelectedDay(by deltaDays: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        guard let cur = cal.date(from: DateComponents(year: selectedDate.year, month: selectedDate.month, day: selectedDate.day, hour: 12)),
              let next = cal.date(byAdding: .day, value: deltaDays, to: cur) else { return }
        let c = cal.dateComponents([.year, .month, .day], from: next)
        guard let ny = c.year, let nm = c.month, let nd = c.day else { return }
        selectedDate = (ny, nm, nd)
        displayedYear = ny
        displayedMonth = nm
        reloadGrid()
    }

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: shiftSelectedDay(by: -1)   // Left
        case 124: shiftSelectedDay(by: 1)    // Right
        case 126: shiftSelectedDay(by: -7)   // Up
        case 125: shiftSelectedDay(by: 7)    // Down
        case 116: shiftMonth(by: -1)         // PageUp
        case 121: shiftMonth(by: 1)          // PageDown
        default:
            if event.charactersIgnoringModifiers?.lowercased() == "t" {
                goToday()
            } else if event.charactersIgnoringModifiers == "[" {
                shiftMonth(by: -1)
            } else if event.charactersIgnoringModifiers == "]" {
                shiftMonth(by: 1)
            } else {
                super.keyDown(with: event)
            }
        }
    }
}

/// Reusable semantic calendar day button cell.
private final class CalendarDayButton: NSButton {
    private var dayNumber: Int = 1
    private var isCurrentMonth: Bool = true
    private var isToday: Bool = false
    private var isDaySelected: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        title = ""
        setButtonType(.momentaryPushIn)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        title = ""
        setAccessibilityRole(.button)
    }

    func configure(day: Int, isCurrentMonth: Bool, isToday: Bool, isSelected: Bool) {
        self.dayNumber = day
        self.isCurrentMonth = isCurrentMonth
        self.isToday = isToday
        self.isDaySelected = isSelected
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let pillRect = bounds.insetBy(dx: 3, dy: 1)
        let corner = min(pillRect.width, pillRect.height) / 2

        if isToday {
            cg.setFillColor(NSColor.controlAccentColor.cgColor)
            cg.addPath(CGPath(roundedRect: pillRect, cornerWidth: corner, cornerHeight: corner, transform: nil))
            cg.fillPath()
        } else if isDaySelected {
            cg.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor)
            cg.addPath(CGPath(roundedRect: pillRect, cornerWidth: corner, cornerHeight: corner, transform: nil))
            cg.fillPath()
        } else if isHighlighted {
            cg.setFillColor(NSColor.quaternaryLabelColor.withAlphaComponent(0.35).cgColor)
            cg.addPath(CGPath(roundedRect: pillRect, cornerWidth: corner, cornerHeight: corner, transform: nil))
            cg.fillPath()
        }

        let textColor: NSColor
        let weight: NSFont.Weight
        if isToday {
            textColor = .white
            weight = .bold
        } else if isDaySelected {
            textColor = .labelColor
            weight = .semibold
        } else if isCurrentMonth {
            textColor = .labelColor
            weight = .regular
        } else {
            textColor = .tertiaryLabelColor
            weight = .regular
        }

        let text = "\(dayNumber)"
        let font = HIGTheme.monospacedDigits(11.0, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let sz = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2), withAttributes: attrs)
    }
}
