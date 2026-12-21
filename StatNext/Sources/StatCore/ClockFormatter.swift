import Foundation

/// Thread-safe, cached date/time formatter shared by `ClockProbe` and `MenuBarRenderer`.
/// Supports legacy Stats `Clock_list` tokens (e.g. `yy M d`, `HH:mm EEEEE`), UTC offsets,
/// and system calendars (Gregorian, Chinese, ISO 8601, Japanese, ROC, etc.).
public enum ClockFormatter {
    private static let lock = NSLock()
    private static var cache: [String: DateFormatter] = [:]
    private static let maxCacheEntries = 128

    public static let supportedCalendars: [(id: String, name: String)] = [
        ("gregorian", "Gregorian"),
        ("chinese", "Chinese"),
        ("iso8601", "ISO 8601"),
        ("japanese", "Japanese"),
        ("buddhist", "Buddhist"),
        ("hebrew", "Hebrew"),
        ("islamic", "Islamic"),
        ("islamic-civil", "Islamic (Civil)"),
        ("islamic-umalqura", "Islamic (Umm al-Qura)"),
        ("persian", "Persian"),
        ("roc", "ROC"),
        ("indian", "Indian"),
    ]

    public static let commonTimeZones: [(id: String, label: String)] = [
        ("local", "Local"),
        ("0", "UTC"),
        ("8", "UTC+8 (Beijing/Taipei/SG)"),
        ("9", "UTC+9 (Tokyo/Seoul)"),
        ("7", "UTC+7 (Bangkok)"),
        ("5:30", "UTC+5:30 (India)"),
        ("1", "UTC+1 (CET)"),
        ("-5", "UTC-5 (EST)"),
        ("-8", "UTC-8 (PST)"),
        ("Asia/Shanghai", "Asia/Shanghai"),
        ("Asia/Hong_Kong", "Asia/Hong_Kong"),
        ("Asia/Taipei", "Asia/Taipei"),
        ("Asia/Tokyo", "Asia/Tokyo"),
        ("Asia/Seoul", "Asia/Seoul"),
        ("Asia/Singapore", "Asia/Singapore"),
        ("Europe/London", "Europe/London"),
        ("Europe/Paris", "Europe/Paris"),
        ("Europe/Berlin", "Europe/Berlin"),
        ("America/New_York", "America/New_York"),
        ("America/Chicago", "America/Chicago"),
        ("America/Los_Angeles", "America/Los_Angeles"),
        ("Australia/Sydney", "Australia/Sydney"),
    ]

    public static func resolveTimeZone(_ raw: String) -> TimeZone {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "local" {
            return .current
        }
        if let tz = TimeZone(identifier: trimmed) {
            return tz
        }
        // Parse numeric UTC offsets such as "8", "+8", "-5", "-4:30", "5:30".
        var sign = 1
        var body = trimmed
        if body.hasPrefix("-") {
            sign = -1
            body.removeFirst()
        } else if body.hasPrefix("+") {
            body.removeFirst()
        }
        let parts = body.split(separator: ":")
        if parts.count == 1, let hours = Int(parts[0]), abs(hours) <= 18 {
            return TimeZone(secondsFromGMT: sign * hours * 3600) ?? .current
        }
        if parts.count == 2, let hours = Int(parts[0]), let mins = Int(parts[1]), abs(hours) <= 18, (0..<60).contains(mins) {
            return TimeZone(secondsFromGMT: sign * (hours * 3600 + mins * 60)) ?? .current
        }
        return .current
    }

    public static func resolveCalendar(_ key: String) -> Calendar {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let nsCal = NSCalendar(calendarIdentifier: NSCalendar.Identifier(normalized)) {
            return nsCal as Calendar
        }
        return Calendar(identifier: .gregorian)
    }

    public static func format(clock: WorldClockConfig, at date: Date, locale: Locale = .current) -> String {
        let pattern = clock.format.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFormat = pattern.isEmpty ? "HH:mm" : pattern
        let tz = resolveTimeZone(clock.timeZoneIdentifier)
        let calKey = clock.calendarIdentifier.lowercased()
        let key = "\(locale.identifier)|\(calKey)|\(tz.identifier)|\(effectiveFormat)"

        lock.lock()
        let formatter: DateFormatter
        if let existing = cache[key] {
            formatter = existing
        } else {
            let fmt = DateFormatter()
            var cal = resolveCalendar(calKey)
            cal.timeZone = tz
            cal.locale = locale
            fmt.calendar = cal
            fmt.locale = locale
            fmt.timeZone = tz
            fmt.dateFormat = effectiveFormat
            if cache.count >= maxCacheEntries {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = fmt
            formatter = fmt
        }
        let result = formatter.string(from: date)
        lock.unlock()
        return result
    }

    public static func formatIncludesSeconds(_ format: String) -> Bool {
        var inQuotes = false
        for ch in format {
            if ch == "'" {
                inQuotes.toggle()
            } else if !inQuotes && (ch == "s" || ch == "S") {
                return true
            }
        }
        return false
    }

    public static func localizedCalendarName(_ id: String, locale: Locale = .current) -> String {
        if let localized = (locale as NSLocale).localizedString(forCalendarIdentifier: id), !localized.isEmpty {
            return localized
        }
        return supportedCalendars.first(where: { $0.id == id })?.name ?? id
    }

    public static func clearCache() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }
}
