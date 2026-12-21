import Foundation
import StatCore

public struct CalendarDayCell: Sendable, Equatable {
    public let date: Date
    public let year: Int
    public let month: Int
    public let day: Int
    public let isInCurrentMonth: Bool
    public let isToday: Bool
    public let isWeekend: Bool
    public let weekOfYear: Int

    public init(
        date: Date,
        year: Int,
        month: Int,
        day: Int,
        isInCurrentMonth: Bool,
        isToday: Bool,
        isWeekend: Bool,
        weekOfYear: Int
    ) {
        self.date = date
        self.year = year
        self.month = month
        self.day = day
        self.isInCurrentMonth = isInCurrentMonth
        self.isToday = isToday
        self.isWeekend = isWeekend
        self.weekOfYear = weekOfYear
    }
}

/// Pure-Swift 6x7 (42-cell) Gregorian calendar grid supporting week numbers,
/// leap years, year boundaries, and today highlighting.
public struct CalendarMonthGrid: Sendable, Equatable {
    public let year: Int
    public let month: Int
    public let monthTitle: String
    public let firstWeekday: Int
    public let weekdaySymbols: [String]
    public let weekNumbers: [Int]
    public let cells: [CalendarDayCell]

    public init(
        year: Int,
        month: Int,
        monthTitle: String,
        firstWeekday: Int,
        weekdaySymbols: [String],
        weekNumbers: [Int],
        cells: [CalendarDayCell]
    ) {
        self.year = year
        self.month = month
        self.monthTitle = monthTitle
        self.firstWeekday = firstWeekday
        self.weekdaySymbols = weekdaySymbols
        self.weekNumbers = weekNumbers
        self.cells = cells
    }

    public static func build(
        for monthDate: Date,
        today: Date = Date(),
        firstWeekday: Int = 2,
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> CalendarMonthGrid {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        let clampedFirstWeekday = (1...7).contains(firstWeekday) ? firstWeekday : 2
        calendar.firstWeekday = clampedFirstWeekday
        calendar.minimumDaysInFirstWeek = (clampedFirstWeekday == 2) ? 4 : 1

        let targetComponents = calendar.dateComponents([.year, .month], from: monthDate)
        let targetYear = targetComponents.year ?? 1970
        let targetMonth = targetComponents.month ?? 1
        let startOfMonth = calendar.date(from: DateComponents(year: targetYear, month: targetMonth, day: 1)) ?? monthDate

        let todayComponents = calendar.dateComponents([.year, .month, .day], from: today)
        let firstWeekdayOfMonth = calendar.component(.weekday, from: startOfMonth)
        let leadingDays = (firstWeekdayOfMonth - clampedFirstWeekday + 7) % 7
        let gridStart = calendar.date(byAdding: .day, value: -leadingDays, to: startOfMonth) ?? startOfMonth

        var cells: [CalendarDayCell] = []
        cells.reserveCapacity(42)
        var weekNumbers: [Int] = []
        weekNumbers.reserveCapacity(6)

        for index in 0..<42 {
            let cellDate = calendar.date(byAdding: .day, value: index, to: gridStart) ?? gridStart
            let comps = calendar.dateComponents([.year, .month, .day, .weekday, .weekOfYear], from: cellDate)
            let y = comps.year ?? targetYear
            let m = comps.month ?? targetMonth
            let d = comps.day ?? 1
            let weekday = comps.weekday ?? 1
            let week = comps.weekOfYear ?? 1

            let isToday = (y == todayComponents.year && m == todayComponents.month && d == todayComponents.day)
            let isInCurrentMonth = (y == targetYear && m == targetMonth)
            let isWeekend = (weekday == 1 || weekday == 7)

            if index % 7 == 0 {
                weekNumbers.append(week)
            }

            cells.append(CalendarDayCell(
                date: cellDate,
                year: y,
                month: m,
                day: d,
                isInCurrentMonth: isInCurrentMonth,
                isToday: isToday,
                isWeekend: isWeekend,
                weekOfYear: week
            ))
        }

        let baseSymbols = calendar.shortStandaloneWeekdaySymbols
        var orderedSymbols: [String] = []
        orderedSymbols.reserveCapacity(7)
        for offset in 0..<7 {
            let idx = (clampedFirstWeekday - 1 + offset) % 7
            orderedSymbols.append(idx < baseSymbols.count ? baseSymbols[idx] : "")
        }

        let monthTitleFormatter = DateFormatter()
        monthTitleFormatter.calendar = calendar
        monthTitleFormatter.timeZone = timeZone
        monthTitleFormatter.locale = locale
        monthTitleFormatter.dateFormat = "LLLL yyyy"
        let title = monthTitleFormatter.string(from: startOfMonth)

        return CalendarMonthGrid(
            year: targetYear,
            month: targetMonth,
            monthTitle: title,
            firstWeekday: clampedFirstWeekday,
            weekdaySymbols: orderedSymbols,
            weekNumbers: weekNumbers,
            cells: cells
        )
    }
}

public final class ClockProbe: @unchecked Sendable {
    private struct FormatterPair {
        let time: DateFormatter
        let date: DateFormatter
        let timeZone: TimeZone
    }

    private let lock = NSLock()
    private var formatters: [String: FormatterPair] = [:]

    public init() {}

    public func sample(clocks: [WorldClockConfig], now: Date = Date()) -> ClockSnapshot {
        let configured = clocks.isEmpty
            ? AppConfig.defaultClocks()
            : clocks

        var entries: [WorldClockEntry] = []
        entries.reserveCapacity(configured.count)

        lock.lock()
        for cfg in configured {
            let tz = ClockFormatter.resolveTimeZone(cfg.timeZoneIdentifier)
            let pair = formatterPair(for: tz.identifier)
            let formattedCustom = ClockFormatter.format(clock: cfg, at: now, locale: .current)
            entries.append(WorldClockEntry(
                id: cfg.id,
                label: cfg.label,
                timeZoneIdentifier: tz.identifier,
                calendarIdentifier: cfg.calendarIdentifier,
                enabled: cfg.enabled,
                formattedValue: formattedCustom,
                formattedTime: pair.time.string(from: now),
                formattedDate: pair.date.string(from: now),
                utcOffsetSeconds: tz.secondsFromGMT(for: now)
            ))
        }
        lock.unlock()

        return ClockSnapshot(timestamp: now.timeIntervalSince1970, clocks: entries)
    }

    private func formatterPair(for identifier: String) -> FormatterPair {
        if let existing = formatters[identifier] {
            return existing
        }
        let tz = TimeZone(identifier: identifier) ?? .current
        let timeFmt = DateFormatter()
        timeFmt.timeZone = tz
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.dateFormat = "HH:mm:ss"

        let dateFmt = DateFormatter()
        dateFmt.timeZone = tz
        dateFmt.locale = .current
        dateFmt.dateFormat = "EEE, MMM d"

        let pair = FormatterPair(time: timeFmt, date: dateFmt, timeZone: tz)
        formatters[identifier] = pair
        return pair
    }
}
