import Foundation

public enum WidgetStyle: String, CaseIterable, Codable, Sendable {
    case lineChart
    case barChart
    case pieChart
    case mini
    case speed
    case batteryVertical
    case battery
    case stack
    case clock
}

public enum WidgetColorMode: String, CaseIterable, Codable, Sendable {
    case utilization // Blue 0-60% -> Orange 60-80% -> Red 80-100%
    case semantic    // Multi-color RAM pie, Red/Blue Net, Green/Orange/Red Battery
    case accent      // System controlAccentColor
    case monochrome  // Adaptive macOS template monochrome
}

public enum BatteryAdditionalInfo: String, CaseIterable, Codable, Sendable {
    case none
    case innerPercentage
    case percentage
    case time
    case percentageAndTime
    case timeAndPercentage
}

public enum BatteryTimeFormat: String, CaseIterable, Codable, Sendable {
    case short
    case long
}

public enum NetSpeedIcon: String, CaseIterable, Codable, Sendable {
    case arrows
    case dots
    case none
}

public enum ClockStackMode: String, CaseIterable, Codable, Sendable {
    case auto
    case oneRow
    case twoRows
}

public enum ClockAlignment: String, CaseIterable, Codable, Sendable {
    case left
    case center
    case right
}

public enum AppLanguage: String, CaseIterable, Codable, Sendable {
    case system
    case en
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
}

public struct AppShortcutSlot: Codable, Sendable, Equatable {
    public var bundleIdentifier: String
    public var displayName: String
    public var targetURL: String?
    public var toolID: String?

    public init(
        bundleIdentifier: String,
        displayName: String,
        targetURL: String? = nil,
        toolID: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.targetURL = targetURL
        self.toolID = toolID
    }

    public static let builtinCatalog: [AppShortcutSlot] = [
        AppShortcutSlot(bundleIdentifier: "com.apple.ActivityMonitor", displayName: "Activity Monitor", targetURL: "/System/Applications/Utilities/Activity Monitor.app", toolID: "activity"),
        AppShortcutSlot(bundleIdentifier: "com.apple.Console", displayName: "Console", targetURL: "/System/Applications/Utilities/Console.app", toolID: "console"),
        AppShortcutSlot(bundleIdentifier: "com.apple.Terminal", displayName: "Terminal", targetURL: "/System/Applications/Utilities/Terminal.app", toolID: "terminal"),
        AppShortcutSlot(bundleIdentifier: "com.apple.SystemProfiler", displayName: "System Information", targetURL: "/System/Applications/Utilities/System Information.app", toolID: "system"),
        AppShortcutSlot(bundleIdentifier: "com.apple.DiskUtility", displayName: "Disk Utility", targetURL: "/System/Applications/Utilities/Disk Utility.app", toolID: "disk"),
        AppShortcutSlot(bundleIdentifier: "com.apple.systempreferences", displayName: "Network Settings", targetURL: "x-apple.systempreferences:com.apple.Network-Settings.extension", toolID: "network"),
        AppShortcutSlot(bundleIdentifier: "com.apple.systempreferences", displayName: "Battery Settings", targetURL: "x-apple.systempreferences:com.apple.Battery-Settings.extension", toolID: "battery"),
        AppShortcutSlot(bundleIdentifier: "com.apple.systempreferences", displayName: "Bluetooth Settings", targetURL: "x-apple.systempreferences:com.apple.BluetoothSettings", toolID: "bluetooth"),
        AppShortcutSlot(bundleIdentifier: "com.apple.systempreferences", displayName: "Date & Time Settings", targetURL: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension", toolID: "datetime"),
        AppShortcutSlot(bundleIdentifier: "com.apple.iCal", displayName: "Calendar", targetURL: "/System/Applications/Calendar.app", toolID: "calendar"),
    ]

    public static func fromLegacyToolID(_ id: String) -> AppShortcutSlot? {
        if id == "none" || id.isEmpty { return nil }
        if let hit = builtinCatalog.first(where: { $0.toolID == id }) {
            return hit
        }
        if id.hasPrefix("/") {
            let name = URL(fileURLWithPath: id).deletingPathExtension().lastPathComponent
            let bundleID = Bundle(path: id)?.bundleIdentifier ?? ""
            return AppShortcutSlot(bundleIdentifier: bundleID, displayName: name, targetURL: id, toolID: "custom")
        }
        return nil
    }

    public static func defaultShortcuts(for module: ModuleID) -> [AppShortcutSlot] {
        let ids: [String]
        switch module {
        case .disk: ids = ["activity", "console", "terminal", "disk"]
        case .net: ids = ["activity", "console", "terminal", "network"]
        case .battery: ids = ["activity", "console", "terminal", "battery"]
        case .clock: ids = ["activity", "console", "calendar", "datetime"]
        case .bluetooth: ids = ["activity", "console", "system", "bluetooth"]
        default: ids = ["activity", "console", "terminal", "system"]
        }
        return ids.compactMap { fromLegacyToolID($0) }
    }
}

public struct NotificationThreshold: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var value: Double
    public var durationSeconds: TimeInterval

    public init(enabled: Bool = false, value: Double = 90, durationSeconds: TimeInterval = 15) {
        self.enabled = enabled
        self.value = value
        self.durationSeconds = durationSeconds
    }
}

public struct ModuleConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var widgetStyle: WidgetStyle
    public var intervalSeconds: Int
    public var recordHistory: Bool
    public var hiddenSections: [String]
    public var shortcuts: [AppShortcutSlot]
    public var threshold: NotificationThreshold?
    public var colorMode: WidgetColorMode
    public var customDimension: Int // 0 = auto ultra-compact default; otherwise width/diameter in pt
    public var showLabel: Bool      // 6pt vertical 3-letter tag (e.g. C/P/U)
    public var showValue: Bool      // For lineChart: stacks % directly above chart (0 extra width!)
    public var boxStyle: Bool       // High-contrast filled backing box vs subtle outline frame
    public var showFrame: Bool
    public var colorizeValue: Bool
    public var historyPoints: Int
    public var topProcessCount: Int
    public var batteryAdditional: BatteryAdditionalInfo
    public var batteryHideAdditionalWhenFull: Bool
    public var batteryChargerInside: Bool
    public var batteryTimeFormat: BatteryTimeFormat
    public var netSpeedIcon: NetSpeedIcon
    public var netShowUnits: Bool
    public var netUseBits: Bool
    public var netReverseOrder: Bool
    public var cpuClusterGrouping: Bool
    public var splitValueColor: Bool
    public var combineProcesses: Bool

    public init(
        enabled: Bool = true,
        widgetStyle: WidgetStyle = .lineChart,
        intervalSeconds: Int = 2,
        recordHistory: Bool = true,
        hiddenSections: [String] = [],
        shortcuts: [AppShortcutSlot] = [],
        threshold: NotificationThreshold? = nil,
        colorMode: WidgetColorMode = .utilization,
        customDimension: Int = 0,
        showLabel: Bool = false,
        showValue: Bool = false,
        boxStyle: Bool = true,
        showFrame: Bool = false,
        colorizeValue: Bool = false,
        historyPoints: Int = 30,
        topProcessCount: Int = 5,
        batteryAdditional: BatteryAdditionalInfo = .innerPercentage,
        batteryHideAdditionalWhenFull: Bool = true,
        batteryChargerInside: Bool = true,
        batteryTimeFormat: BatteryTimeFormat = .short,
        netSpeedIcon: NetSpeedIcon = .arrows,
        netShowUnits: Bool = true,
        netUseBits: Bool = false,
        netReverseOrder: Bool = false,
        cpuClusterGrouping: Bool = true,
        splitValueColor: Bool = false,
        combineProcesses: Bool = true
    ) {
        self.enabled = enabled
        self.widgetStyle = widgetStyle
        self.intervalSeconds = intervalSeconds
        self.recordHistory = recordHistory
        self.hiddenSections = hiddenSections
        self.shortcuts = shortcuts
        self.threshold = threshold
        self.colorMode = colorMode
        self.customDimension = customDimension
        self.showLabel = showLabel
        self.showValue = showValue
        self.boxStyle = boxStyle
        self.showFrame = showFrame
        self.colorizeValue = colorizeValue
        self.historyPoints = historyPoints
        self.topProcessCount = topProcessCount
        self.batteryAdditional = batteryAdditional
        self.batteryHideAdditionalWhenFull = batteryHideAdditionalWhenFull
        self.batteryChargerInside = batteryChargerInside
        self.batteryTimeFormat = batteryTimeFormat
        self.netSpeedIcon = netSpeedIcon
        self.netShowUnits = netShowUnits
        self.netUseBits = netUseBits
        self.netReverseOrder = netReverseOrder
        self.cpuClusterGrouping = cpuClusterGrouping
        self.splitValueColor = splitValueColor
        self.combineProcesses = combineProcesses
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, widgetStyle, intervalSeconds, recordHistory, hiddenSections, shortcuts, threshold
        case colorMode, customDimension, showLabel, showValue, boxStyle
        case showFrame, colorizeValue, historyPoints, topProcessCount
        case batteryAdditional, batteryHideAdditionalWhenFull, batteryChargerInside, batteryTimeFormat
        case netSpeedIcon, netShowUnits, netUseBits, netReverseOrder
        case cpuClusterGrouping, splitValueColor, combineProcesses
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.widgetStyle = try c.decodeIfPresent(WidgetStyle.self, forKey: .widgetStyle) ?? .lineChart
        self.intervalSeconds = try c.decodeIfPresent(Int.self, forKey: .intervalSeconds) ?? 2
        self.recordHistory = try c.decodeIfPresent(Bool.self, forKey: .recordHistory) ?? true
        self.hiddenSections = try c.decodeIfPresent([String].self, forKey: .hiddenSections) ?? []
        self.shortcuts = try c.decodeIfPresent([AppShortcutSlot].self, forKey: .shortcuts) ?? []
        self.threshold = try c.decodeIfPresent(NotificationThreshold.self, forKey: .threshold)
        self.colorMode = try c.decodeIfPresent(WidgetColorMode.self, forKey: .colorMode) ?? .utilization
        self.customDimension = try c.decodeIfPresent(Int.self, forKey: .customDimension) ?? 0
        self.showLabel = try c.decodeIfPresent(Bool.self, forKey: .showLabel) ?? false
        self.showValue = try c.decodeIfPresent(Bool.self, forKey: .showValue) ?? false
        self.boxStyle = try c.decodeIfPresent(Bool.self, forKey: .boxStyle) ?? true
        self.showFrame = try c.decodeIfPresent(Bool.self, forKey: .showFrame) ?? false
        self.colorizeValue = try c.decodeIfPresent(Bool.self, forKey: .colorizeValue) ?? false
        self.historyPoints = try c.decodeIfPresent(Int.self, forKey: .historyPoints) ?? 30
        self.topProcessCount = try c.decodeIfPresent(Int.self, forKey: .topProcessCount) ?? 5
        self.batteryAdditional = try c.decodeIfPresent(BatteryAdditionalInfo.self, forKey: .batteryAdditional) ?? .innerPercentage
        self.batteryHideAdditionalWhenFull = try c.decodeIfPresent(Bool.self, forKey: .batteryHideAdditionalWhenFull) ?? true
        self.batteryChargerInside = try c.decodeIfPresent(Bool.self, forKey: .batteryChargerInside) ?? true
        self.batteryTimeFormat = try c.decodeIfPresent(BatteryTimeFormat.self, forKey: .batteryTimeFormat) ?? .short
        self.netSpeedIcon = try c.decodeIfPresent(NetSpeedIcon.self, forKey: .netSpeedIcon) ?? .arrows
        self.netShowUnits = try c.decodeIfPresent(Bool.self, forKey: .netShowUnits) ?? true
        self.netUseBits = try c.decodeIfPresent(Bool.self, forKey: .netUseBits) ?? false
        self.netReverseOrder = try c.decodeIfPresent(Bool.self, forKey: .netReverseOrder) ?? false
        self.cpuClusterGrouping = try c.decodeIfPresent(Bool.self, forKey: .cpuClusterGrouping) ?? true
        self.splitValueColor = try c.decodeIfPresent(Bool.self, forKey: .splitValueColor) ?? false
        self.combineProcesses = try c.decodeIfPresent(Bool.self, forKey: .combineProcesses) ?? true
    }
}

public struct APIConfig: Codable, Sendable, Equatable {
    public var unixSocketEnabled: Bool
    public var httpEnabled: Bool
    public var httpPort: UInt16
    public var bearerToken: String

    public init(
        unixSocketEnabled: Bool = false,
        httpEnabled: Bool = false,
        httpPort: UInt16 = 9108,
        bearerToken: String = ""
    ) {
        self.unixSocketEnabled = unixSocketEnabled
        self.httpEnabled = httpEnabled
        self.httpPort = httpPort
        self.bearerToken = bearerToken
    }

    public static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

public struct HistoryConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var retentionDays: Int
    public var maxDatabaseBytes: Int64

    public init(enabled: Bool = true, retentionDays: Int = 7, maxDatabaseBytes: Int64 = 10 * 1024 * 1024) {
        self.enabled = enabled
        self.retentionDays = retentionDays
        self.maxDatabaseBytes = maxDatabaseBytes
    }
}

public struct WorldClockConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var enabled: Bool
    public var label: String
    public var format: String
    public var timeZoneIdentifier: String
    public var calendarIdentifier: String

    public init(
        id: String = UUID().uuidString,
        enabled: Bool = true,
        label: String,
        format: String = "HH:mm",
        timeZoneIdentifier: String = "local",
        calendarIdentifier: String = "gregorian"
    ) {
        self.id = id
        self.enabled = enabled
        self.label = label
        self.format = format
        self.timeZoneIdentifier = timeZoneIdentifier
        self.calendarIdentifier = calendarIdentifier
    }

    private enum CodingKeys: String, CodingKey {
        case id, enabled, label, format, timeZoneIdentifier, calendarIdentifier
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? "Local"
        self.format = try c.decodeIfPresent(String.self, forKey: .format) ?? "HH:mm"
        self.timeZoneIdentifier = try c.decodeIfPresent(String.self, forKey: .timeZoneIdentifier) ?? "local"
        self.calendarIdentifier = try c.decodeIfPresent(String.self, forKey: .calendarIdentifier) ?? "gregorian"
    }
}

public struct GlobalHotKeyConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var keyCode: UInt32
    public var carbonModifiers: UInt32
    public var target: String // "overview" or ModuleID.rawValue

    public init(
        enabled: Bool = false,
        keyCode: UInt32 = 1,          // ANSI 'S'
        carbonModifiers: UInt32 = 0x0900, // cmdKey (0x0100) | optionKey (0x0800) => ⌥⌘S
        target: String = "overview"
    ) {
        self.enabled = enabled
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.target = target
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, keyCode, carbonModifiers, target
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.keyCode = try c.decodeIfPresent(UInt32.self, forKey: .keyCode) ?? 1
        self.carbonModifiers = try c.decodeIfPresent(UInt32.self, forKey: .carbonModifiers) ?? 0x0900
        self.target = try c.decodeIfPresent(String.self, forKey: .target) ?? "overview"
    }
}

public struct AppConfig: Codable, Sendable, Equatable {
    public var modules: [String: ModuleConfig]
    public var compactMode: Bool
    public var showCalendarWeekNumbers: Bool
    public var lowPowerThrottling: Bool
    public var language: AppLanguage
    public var history: HistoryConfig
    public var api: APIConfig
    public var fanControlEnabled: Bool
    public var globalHotKey: GlobalHotKeyConfig
    public var clocks: [WorldClockConfig]
    public var clockStackMode: ClockStackMode
    public var clockAlignment: ClockAlignment
    public var clockMonospacedFont: Bool
    public var selectedSensorKey: String
    public var migratedFromStatsCompact: Bool
    public var legacyMigrationVersion: Int
    public var hasCompletedOnboarding: Bool

    public static func defaultClocks() -> [WorldClockConfig] {
        let isZh = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
        if isZh {
            return [
                WorldClockConfig(id: "local-date", enabled: true, label: "日期", format: "yy M d", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
                WorldClockConfig(id: "local-time", enabled: true, label: "时间", format: "HH:mm EEEEE", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
            ]
        }
        return [
            WorldClockConfig(id: "local-date", enabled: true, label: "Date", format: "EEE d", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
            WorldClockConfig(id: "local-time", enabled: true, label: "Time", format: "HH:mm", timeZoneIdentifier: "local", calendarIdentifier: "gregorian"),
        ]
    }

    public init(
        modules: [String: ModuleConfig] = AppConfig.defaultModules(),
        compactMode: Bool = true,
        showCalendarWeekNumbers: Bool = true,
        lowPowerThrottling: Bool = true,
        language: AppLanguage = .system,
        history: HistoryConfig = HistoryConfig(),
        api: APIConfig = APIConfig(),
        fanControlEnabled: Bool = false,
        globalHotKey: GlobalHotKeyConfig = GlobalHotKeyConfig(),
        clocks: [WorldClockConfig] = AppConfig.defaultClocks(),
        clockStackMode: ClockStackMode = .twoRows,
        clockAlignment: ClockAlignment = .center,
        clockMonospacedFont: Bool = true,
        selectedSensorKey: String = "Hottest CPU",
        migratedFromStatsCompact: Bool = false,
        legacyMigrationVersion: Int = 0,
        hasCompletedOnboarding: Bool = false
    ) {
        self.modules = modules
        self.compactMode = compactMode
        self.showCalendarWeekNumbers = showCalendarWeekNumbers
        self.lowPowerThrottling = lowPowerThrottling
        self.language = language
        self.history = history
        self.api = api
        self.fanControlEnabled = fanControlEnabled
        self.globalHotKey = globalHotKey
        self.clocks = clocks
        self.clockStackMode = clockStackMode
        self.clockAlignment = clockAlignment
        self.clockMonospacedFont = clockMonospacedFont
        self.selectedSensorKey = selectedSensorKey
        self.migratedFromStatsCompact = migratedFromStatsCompact
        self.legacyMigrationVersion = legacyMigrationVersion
        self.hasCompletedOnboarding = hasCompletedOnboarding
    }

    private enum CodingKeys: String, CodingKey {
        case modules, compactMode, showCalendarWeekNumbers, lowPowerThrottling
        case language, history, api, fanControlEnabled, globalHotKey, clocks
        case clockStackMode, clockAlignment, clockMonospacedFont
        case selectedSensorKey, migratedFromStatsCompact, legacyMigrationVersion, hasCompletedOnboarding
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.modules = try c.decodeIfPresent([String: ModuleConfig].self, forKey: .modules) ?? AppConfig.defaultModules()
        self.compactMode = try c.decodeIfPresent(Bool.self, forKey: .compactMode) ?? true
        self.showCalendarWeekNumbers = try c.decodeIfPresent(Bool.self, forKey: .showCalendarWeekNumbers) ?? true
        self.lowPowerThrottling = try c.decodeIfPresent(Bool.self, forKey: .lowPowerThrottling) ?? true
        self.language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        self.history = try c.decodeIfPresent(HistoryConfig.self, forKey: .history) ?? HistoryConfig()
        self.api = try c.decodeIfPresent(APIConfig.self, forKey: .api) ?? APIConfig()
        self.fanControlEnabled = try c.decodeIfPresent(Bool.self, forKey: .fanControlEnabled) ?? false
        self.globalHotKey = try c.decodeIfPresent(GlobalHotKeyConfig.self, forKey: .globalHotKey) ?? GlobalHotKeyConfig()
        self.clocks = try c.decodeIfPresent([WorldClockConfig].self, forKey: .clocks) ?? AppConfig.defaultClocks()
        self.clockStackMode = try c.decodeIfPresent(ClockStackMode.self, forKey: .clockStackMode) ?? .twoRows
        self.clockAlignment = try c.decodeIfPresent(ClockAlignment.self, forKey: .clockAlignment) ?? .center
        self.clockMonospacedFont = try c.decodeIfPresent(Bool.self, forKey: .clockMonospacedFont) ?? true
        self.selectedSensorKey = try c.decodeIfPresent(String.self, forKey: .selectedSensorKey) ?? "Hottest CPU"
        self.migratedFromStatsCompact = try c.decodeIfPresent(Bool.self, forKey: .migratedFromStatsCompact) ?? false
        self.legacyMigrationVersion = try c.decodeIfPresent(Int.self, forKey: .legacyMigrationVersion) ?? 0
        self.hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
    }

    public func module(_ id: ModuleID) -> ModuleConfig {
        modules[id.rawValue] ?? ModuleConfig(enabled: false)
    }

    public mutating func setModule(_ id: ModuleID, _ config: ModuleConfig) {
        modules[id.rawValue] = config
    }

    public static func defaultModules() -> [String: ModuleConfig] {
        [
            ModuleID.cpu.rawValue: ModuleConfig(
                enabled: true, widgetStyle: .lineChart, intervalSeconds: 2, recordHistory: true,
                shortcuts: AppShortcutSlot.defaultShortcuts(for: .cpu),
                threshold: NotificationThreshold(enabled: false, value: 90, durationSeconds: 20),
                colorMode: .utilization, customDimension: 0, showLabel: true, showValue: true, boxStyle: true,
                topProcessCount: 8
            ),
            ModuleID.gpu.rawValue: ModuleConfig(
                enabled: true, widgetStyle: .lineChart, intervalSeconds: 2, recordHistory: true,
                shortcuts: AppShortcutSlot.defaultShortcuts(for: .gpu),
                colorMode: .utilization, customDimension: 0, showLabel: false, showValue: true, boxStyle: true,
                topProcessCount: 5
            ),
            ModuleID.ram.rawValue: ModuleConfig(
                enabled: true, widgetStyle: .pieChart, intervalSeconds: 2, recordHistory: true,
                shortcuts: AppShortcutSlot.defaultShortcuts(for: .ram),
                threshold: NotificationThreshold(enabled: false, value: 90, durationSeconds: 20),
                colorMode: .semantic, customDimension: 0, showLabel: false, showValue: false, boxStyle: true,
                topProcessCount: 8
            ),
            ModuleID.disk.rawValue: ModuleConfig(
                enabled: true, widgetStyle: .barChart, intervalSeconds: 5, recordHistory: true,
                shortcuts: AppShortcutSlot.defaultShortcuts(for: .disk),
                colorMode: .utilization, customDimension: 0, showLabel: false, showValue: false, boxStyle: true,
                topProcessCount: 8
            ),
            ModuleID.net.rawValue: ModuleConfig(
                enabled: true, widgetStyle: .speed, intervalSeconds: 1, recordHistory: true,
                shortcuts: AppShortcutSlot.defaultShortcuts(for: .net),
                colorMode: .semantic, customDimension: 0, showLabel: false, showValue: false, boxStyle: true
            ),
            ModuleID.battery.rawValue: ModuleConfig(
                enabled: true, widgetStyle: .batteryVertical, intervalSeconds: 10, recordHistory: false,
                shortcuts: AppShortcutSlot.defaultShortcuts(for: .battery),
                threshold: NotificationThreshold(enabled: false, value: 20, durationSeconds: 10),
                colorMode: .semantic, customDimension: 0, showLabel: false, showValue: false, boxStyle: true,
                topProcessCount: 8, batteryAdditional: .innerPercentage, batteryHideAdditionalWhenFull: true, batteryChargerInside: true
            ),
            ModuleID.sensors.rawValue: ModuleConfig(
                enabled: false, widgetStyle: .mini, intervalSeconds: 3, recordHistory: false,
                shortcuts: AppShortcutSlot.defaultShortcuts(for: .sensors),
                threshold: NotificationThreshold(enabled: false, value: 95, durationSeconds: 15),
                colorMode: .semantic, customDimension: 0, showLabel: true, showValue: false, boxStyle: true
            ),
            ModuleID.clock.rawValue: ModuleConfig(
                enabled: true, widgetStyle: .clock, intervalSeconds: 1, recordHistory: false,
                shortcuts: AppShortcutSlot.defaultShortcuts(for: .clock),
                colorMode: .monochrome, customDimension: 0, showLabel: false, showValue: false, boxStyle: true
            ),
            ModuleID.bluetooth.rawValue: ModuleConfig(
                enabled: false, widgetStyle: .mini, intervalSeconds: 15, recordHistory: false,
                shortcuts: AppShortcutSlot.defaultShortcuts(for: .bluetooth),
                colorMode: .monochrome, customDimension: 0, showLabel: true, showValue: false, boxStyle: true
            ),
        ]
    }
}

public final class AppConfigStore: @unchecked Sendable {
    public static let shared = AppConfigStore()

    public static let suiteName = "eu.exelban.StatNext"
    private static let configKey = "app_config_v1"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var _config: AppConfig
    private var observers: [UUID: @Sendable (AppConfig) -> Void] = [:]

    public init(defaults: UserDefaults? = nil) {
        let store: UserDefaults
        if let defaults {
            store = defaults
        } else if Bundle.main.bundleIdentifier == Self.suiteName {
            store = .standard
        } else {
            store = UserDefaults(suiteName: Self.suiteName) ?? .standard
        }
        self.defaults = store
        if let data = store.data(forKey: Self.configKey),
           var decoded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            if decoded.legacyMigrationVersion < 3 {
                var changed = false
                for mod in ModuleID.allCases {
                    var mc = decoded.module(mod)
                    let isOldCPUPlaceholder = (mod == .cpu && mc.shortcuts.count == 1 && mc.shortcuts[0].bundleIdentifier == "com.apple.ActivityMonitor" && mc.shortcuts[0].toolID == nil)
                    if mc.shortcuts.isEmpty || isOldCPUPlaceholder {
                        mc.shortcuts = AppShortcutSlot.defaultShortcuts(for: mod)
                        changed = true
                    }
                    if (mod == .cpu || mod == .ram || mod == .disk || mod == .battery) && mc.topProcessCount == 5 {
                        mc.topProcessCount = 8
                        changed = true
                    }
                    decoded.setModule(mod, mc)
                }
                if changed && decoded.migratedFromStatsCompact {
                    // Keep legacyMigrationVersion < 3 so importFromStatsCompact can still read legacy *_popup_tools if present.
                    self._config = decoded
                } else {
                    decoded.legacyMigrationVersion = 3
                    self._config = decoded
                }
                if let upgraded = try? JSONEncoder().encode(self._config) {
                    store.set(upgraded, forKey: Self.configKey)
                }
            } else {
                self._config = decoded
            }
        } else {
            var fresh = AppConfig()
            fresh.legacyMigrationVersion = 3
            self._config = fresh
        }
    }

    public var config: AppConfig {
        lock.lock()
        defer { lock.unlock() }
        return _config
    }

    public func update(_ mutate: (inout AppConfig) -> Void) {
        lock.lock()
        mutate(&_config)
        let snapshot = _config
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.configKey)
        }
        let callbacks = Array(observers.values)
        lock.unlock()

        for cb in callbacks {
            cb(snapshot)
        }
    }

    @discardableResult
    public func addObserver(_ callback: @escaping @Sendable (AppConfig) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        observers[id] = callback
        lock.unlock()
        return id
    }

    public func removeObserver(_ id: UUID) {
        lock.lock()
        observers.removeValue(forKey: id)
        lock.unlock()
    }

    /// Non-destructive migration of module toggles, widget styles, custom clocks,
    /// battery options, process counts, popup shortcuts, and chart settings from legacy Stats Compact preferences.
    @discardableResult
    public func importFromStatsCompact(force: Bool = false) -> Bool {
        let current = config
        if !force && current.migratedFromStatsCompact && current.legacyMigrationVersion >= 3 {
            return false
        }
        guard let legacy = UserDefaults(suiteName: "eu.exelban.Stats.Compact"),
              let domain = legacy.persistentDomain(forName: "eu.exelban.Stats.Compact"),
              !domain.isEmpty else {
            if current.legacyMigrationVersion < 3 {
                update { cfg in
                    Self.upgradeDefaultsToV3(&cfg)
                }
            }
            return false
        }
        return importLegacyDomain(domain, force: force)
    }

    private static func upgradeDefaultsToV3(_ cfg: inout AppConfig) {
        for mod in ModuleID.allCases {
            var mc = cfg.module(mod)
            let isOldCPUPlaceholder = (mod == .cpu && mc.shortcuts.count == 1 && mc.shortcuts[0].bundleIdentifier == "com.apple.ActivityMonitor" && mc.shortcuts[0].toolID == nil)
            if mc.shortcuts.isEmpty || isOldCPUPlaceholder {
                mc.shortcuts = AppShortcutSlot.defaultShortcuts(for: mod)
            }
            if (mod == .cpu || mod == .ram || mod == .disk || mod == .battery) && mc.topProcessCount == 5 {
                mc.topProcessCount = 8
            }
            cfg.setModule(mod, mc)
        }
        cfg.legacyMigrationVersion = 3
    }

    /// Testable core legacy importer accepting a raw `UserDefaults` domain dictionary.
    @discardableResult
    public func importLegacyDomain(_ domain: [String: Any], force: Bool = false) -> Bool {
        let isIncrementalUpgrade = !force && config.migratedFromStatsCompact && config.legacyMigrationVersion < 3
        let isOnlyShortcutsUpgrade = !force && config.migratedFromStatsCompact && config.legacyMigrationVersion == 2
        let mapping: [(ModuleID, String)] = [
            (.cpu, "CPU"), (.gpu, "GPU"), (.ram, "RAM"), (.disk, "Disk"),
            (.net, "Network"), (.battery, "Battery"), (.sensors, "Sensors"),
            (.clock, "Clock"), (.bluetooth, "Bluetooth"),
        ]

        struct LegacyClockDTO: Decodable {
            let id: String?
            let enabled: Bool?
            let name: String?
            let format: String?
            let tz: String?
            let calendar: String?
        }

        update { cfg in
            for (mod, prefix) in mapping {
                var mc = cfg.module(mod)

                if !isIncrementalUpgrade {
                    if let enabled = domain["\(prefix)_state"] as? Bool {
                        mc.enabled = enabled
                    }
                    if let widgetRaw = domain["\(prefix)_widget"] as? String {
                        let tokens = widgetRaw
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                            .filter { !$0.isEmpty }
                        if tokens.isEmpty {
                            if mod != .clock {
                                mc.enabled = false
                            }
                        } else {
                            for token in tokens {
                                let mapped: WidgetStyle?
                                switch token {
                                case "line_chart": mapped = .lineChart
                                case "bar_chart": mapped = .barChart
                                case "pie_chart": mapped = .pieChart
                                case "mini": mapped = .mini
                                case "speed": mapped = .speed
                                case "battery": mapped = .batteryVertical
                                case "stack", "sensors": mapped = .stack
                                default: mapped = nil
                                }
                                if let mapped {
                                    mc.widgetStyle = mapped
                                    break
                                }
                            }
                        }
                    }
                }

                // Migrate legacy label / value / box / frame / color / dimension keys faithfully.
                switch mc.widgetStyle {
                case .lineChart:
                    if !isIncrementalUpgrade {
                        if let v = domain["\(prefix)_line_chart_label"] as? Bool { mc.showLabel = v }
                        if let v = domain["\(prefix)_line_chart_value"] as? Bool { mc.showValue = v }
                        if let v = domain["\(prefix)_line_chart_box"] as? Bool { mc.boxStyle = v }
                        if let dim = domain["\(prefix)_line_chart_customDimension"] as? Int, dim > 0 { mc.customDimension = dim }
                        if let c = domain["\(prefix)_line_chart_color"] as? String {
                            mc.colorMode = Self.legacyColorMode(c, fallback: .utilization)
                        }
                    }
                    if let v = domain["\(prefix)_line_chart_frame"] as? Bool { mc.showFrame = v }
                    if let v = domain["\(prefix)_line_chart_valueColor"] as? Bool { mc.colorizeValue = v }
                    if let n = domain["\(prefix)_line_chart_historyCount"] as? Int, n >= 10 { mc.historyPoints = min(60, n) }
                case .barChart:
                    if !isIncrementalUpgrade {
                        if let v = domain["\(prefix)_bar_chart_label"] as? Bool { mc.showLabel = v }
                        if let v = domain["\(prefix)_bar_chart_box"] as? Bool { mc.boxStyle = v }
                        if let dim = domain["\(prefix)_bar_chart_customDimension"] as? Int, dim > 0 { mc.customDimension = dim }
                        if let c = domain["\(prefix)_bar_chart_color"] as? String {
                            mc.colorMode = Self.legacyColorMode(c, fallback: .utilization)
                        }
                    }
                    if let v = domain["\(prefix)_bar_chart_frame"] as? Bool { mc.showFrame = v }
                case .pieChart:
                    if !isIncrementalUpgrade {
                        if let v = domain["\(prefix)_pie_chart_label"] as? Bool { mc.showLabel = v }
                        if let mono = domain["\(prefix)_pie_chart_monochrome"] as? Bool {
                            mc.colorMode = mono ? .monochrome : .semantic
                        }
                        if let dim = domain["\(prefix)_pie_chart_customDimension"] as? Int, dim > 0 { mc.customDimension = dim }
                    }
                case .battery, .batteryVertical:
                    if !isIncrementalUpgrade {
                        if let color = domain["Battery_battery_color"] as? Bool {
                            mc.colorMode = color ? .semantic : .monochrome
                        }
                        if let xl = domain["Battery_battery_xlSize"] as? Bool, xl {
                            mc.customDimension = mc.widgetStyle == .battery ? 28 : 14
                        }
                    }
                    if let add = domain["Battery_battery_additional"] as? String,
                       let parsed = BatteryAdditionalInfo(rawValue: add) {
                        mc.batteryAdditional = parsed
                    }
                    if let hide = domain["Battery_battery_hideAdditionalWhenFull"] as? Bool {
                        mc.batteryHideAdditionalWhenFull = hide
                    }
                    if let inside = domain["Battery_battery_chargerInside"] as? Bool {
                        mc.batteryChargerInside = inside
                    }
                    if let tf = domain["Battery_timeFormat"] as? String,
                       let parsed = BatteryTimeFormat(rawValue: tf) {
                        mc.batteryTimeFormat = parsed
                    }
                case .speed:
                    if !isIncrementalUpgrade {
                        mc.colorMode = .semantic
                    }
                    if let icon = domain["Network_speed_icon"] as? String {
                        switch icon.lowercased() {
                        case "dots": mc.netSpeedIcon = .dots
                        case "none": mc.netSpeedIcon = .none
                        default: mc.netSpeedIcon = .arrows
                        }
                    }
                    if let units = domain["Network_speed_units"] as? Bool {
                        mc.netShowUnits = units
                    } else if let unitsInt = domain["Network_speed_units"] as? Int {
                        mc.netShowUnits = unitsInt != 0
                    }
                    if let vc = domain["Network_speed_valueColor"] as? String {
                        mc.colorizeValue = (vc.lowercased() != "none" && !vc.isEmpty)
                    }
                default:
                    break
                }

                // Common module-level customizations migrated on both full & incremental upgrades.
                if !isOnlyShortcutsUpgrade {
                    if let pCount = domain["\(prefix)_processes"] as? Int, (0...15).contains(pCount) {
                        mc.topProcessCount = pCount
                    }
                    if let comb = domain["\(prefix)_combinedProcesses"] as? Bool {
                        mc.combineProcesses = comb
                    }
                    if mod == .cpu {
                        if let cg = domain["CPU_clustersGroup"] as? Bool { mc.cpuClusterGrouping = cg }
                        if let sv = domain["CPU_splitValue"] as? Bool { mc.splitValueColor = sv }
                    }
                    if let hidden = domain["\(prefix)_popup_hiddenSections"] as? [String] {
                        mc.hiddenSections = hidden
                    }
                }
                if let tools = domain["\(prefix)_popup_tools"] as? [String], !tools.isEmpty {
                    let mapped = tools.compactMap { AppShortcutSlot.fromLegacyToolID($0) }
                    if !mapped.isEmpty {
                        mc.shortcuts = Array(mapped.prefix(4))
                    }
                } else {
                    let isOldCPUPlaceholder = (mod == .cpu && mc.shortcuts.count == 1 && mc.shortcuts[0].bundleIdentifier == "com.apple.ActivityMonitor" && mc.shortcuts[0].toolID == nil)
                    if mc.shortcuts.isEmpty || isOldCPUPlaceholder {
                        mc.shortcuts = AppShortcutSlot.defaultShortcuts(for: mod)
                    }
                }

                cfg.setModule(mod, mc)
            }

            // Migrate legacy Clock_list JSON array (skip on v2->v3 shortcut-only upgrade so user edits stay untouched)!
            if !isOnlyShortcutsUpgrade,
               let clockData = domain["Clock_list"] as? Data,
               let decoded = try? JSONDecoder().decode([LegacyClockDTO].self, from: clockData),
               !decoded.isEmpty {
                cfg.clocks = decoded.map { dto in
                    WorldClockConfig(
                        id: dto.id ?? UUID().uuidString,
                        enabled: dto.enabled ?? true,
                        label: dto.name ?? "Clock",
                        format: dto.format ?? "HH:mm",
                        timeZoneIdentifier: dto.tz ?? "local",
                        calendarIdentifier: dto.calendar ?? "gregorian"
                    )
                }
            }
            if !isOnlyShortcutsUpgrade {
                if let modeRaw = domain["Clock_sensors_mode"] as? String {
                    switch modeRaw.lowercased() {
                    case "automatic", "auto": cfg.clockStackMode = .auto
                    case "onerow": cfg.clockStackMode = .oneRow
                    case "tworows": cfg.clockStackMode = .twoRows
                    default: break
                    }
                }
                if let alignRaw = domain["Clock_sensors_alignment"] as? String,
                   let align = ClockAlignment(rawValue: alignRaw.lowercased()) {
                    cfg.clockAlignment = align
                }
                if let mono = domain["Clock_sensors_monospacedFont"] as? Bool {
                    cfg.clockMonospacedFont = mono
                }
                if let sensor = domain["Sensors_sensor"] as? String, !sensor.isEmpty {
                    cfg.selectedSensorKey = sensor
                }
            }
            if !isIncrementalUpgrade {
                if let compact = domain["CompactMenuBar"] as? Bool {
                    cfg.compactMode = compact
                }
                if let weeks = domain["Clock_calendarWeekNumbers"] as? Bool {
                    cfg.showCalendarWeekNumbers = weeks
                }
            }
            cfg.migratedFromStatsCompact = true
            cfg.legacyMigrationVersion = 3
            cfg.hasCompletedOnboarding = true
        }
        return true
    }

    private static func legacyColorMode(_ raw: String, fallback: WidgetColorMode) -> WidgetColorMode {
        switch raw.lowercased() {
        case "utilization", "pressure": return .utilization
        case "monochrome", "black", "white": return .monochrome
        case "systemaccent", "accent": return .accent
        default: return fallback
        }
    }

    public func exportJSON() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(config)
    }

    public func importJSON(_ data: Data) throws {
        var decoded = try JSONDecoder().decode(AppConfig.self, from: data)
        update { current in
            // Preserve local legacy migration markers so importing a backup never triggers unintended re-migration.
            decoded.migratedFromStatsCompact = current.migratedFromStatsCompact || decoded.migratedFromStatsCompact
            decoded.legacyMigrationVersion = max(current.legacyMigrationVersion, decoded.legacyMigrationVersion)
            current = decoded
        }
    }

    public static func defaultSupportDirectory() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("StatNext", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func defaultSocketPath() -> String {
        defaultSupportDirectory().appendingPathComponent("stat.sock").path
    }
}
