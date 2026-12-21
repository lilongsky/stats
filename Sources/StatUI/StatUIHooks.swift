import AppKit
import StatCore

/// Optional protocol abstraction matching probe registry demand operations
/// so `StatApp` can adapt `ProbeRegistry` without coupling `StatUI` to `StatProbes`.
public protocol TelemetryController: AnyObject {
    func setMenuBarVisible(_ module: ModuleID, _ visible: Bool)
    func setPopoverOpen(_ module: ModuleID, _ open: Bool)
    func setDashboardOpen(_ open: Bool)
    func applyConfig(_ config: AppConfig)
    func refreshNow()
}

/// Decoupled action callbacks injected by `StatApp` to connect `StatUI`
/// with `StatProbes`, `StatAPI`, and `StatFanControl` without tight compile-time coupling.
public struct StatUIActions {
    public var onMenuBarVisibilityChanged: ((ModuleID, Bool) -> Void)?
    public var onPopoverDemandChanged: ((ModuleID, Bool) -> Void)?
    public var onProcessesDemandChanged: ((ModuleID, Bool) -> Void)?
    public var onDashboardDemandChanged: ((Bool) -> Void)?
    public var onConfigChanged: ((AppConfig) -> Void)?

    public var onTogglePause: (() -> Bool)?
    public var isPaused: (() -> Bool)?
    public var onRefreshNow: (() -> Void)?
    public var onResetNetworkTotals: (() -> Void)?
    public var onRefreshPublicIP: (() -> Void)?
    public var onRequestLocationPermission: (() -> Void)?

    public var onOpenDashboard: (() -> Void)?
    public var onOpenHistory: ((ModuleID?) -> Void)?
    public var onOpenSettings: ((String?) -> Void)?
    public var onOpenOnboarding: (() -> Void)?
    public var onQuit: (() -> Void)?

    public var onAPIStatusSummary: (() -> String)?
    public var onAPISocketPath: (() -> String)?

    public var fanControlViewProvider: (() -> NSView)?
    public var hasControllableFans: (() -> Bool)?

    public init(
        onMenuBarVisibilityChanged: ((ModuleID, Bool) -> Void)? = nil,
        onPopoverDemandChanged: ((ModuleID, Bool) -> Void)? = nil,
        onProcessesDemandChanged: ((ModuleID, Bool) -> Void)? = nil,
        onDashboardDemandChanged: ((Bool) -> Void)? = nil,
        onConfigChanged: ((AppConfig) -> Void)? = nil,
        onTogglePause: (() -> Bool)? = nil,
        isPaused: (() -> Bool)? = nil,
        onRefreshNow: (() -> Void)? = nil,
        onResetNetworkTotals: (() -> Void)? = nil,
        onRefreshPublicIP: (() -> Void)? = nil,
        onRequestLocationPermission: (() -> Void)? = nil,
        onOpenDashboard: (() -> Void)? = nil,
        onOpenHistory: ((ModuleID?) -> Void)? = nil,
        onOpenSettings: ((String?) -> Void)? = nil,
        onOpenOnboarding: (() -> Void)? = nil,
        onQuit: (() -> Void)? = nil,
        onAPIStatusSummary: (() -> String)? = nil,
        onAPISocketPath: (() -> String)? = nil,
        fanControlViewProvider: (() -> NSView)? = nil,
        hasControllableFans: (() -> Bool)? = nil
    ) {
        self.onMenuBarVisibilityChanged = onMenuBarVisibilityChanged
        self.onPopoverDemandChanged = onPopoverDemandChanged
        self.onProcessesDemandChanged = onProcessesDemandChanged
        self.onDashboardDemandChanged = onDashboardDemandChanged
        self.onConfigChanged = onConfigChanged
        self.onTogglePause = onTogglePause
        self.isPaused = isPaused
        self.onRefreshNow = onRefreshNow
        self.onResetNetworkTotals = onResetNetworkTotals
        self.onRefreshPublicIP = onRefreshPublicIP
        self.onRequestLocationPermission = onRequestLocationPermission
        self.onOpenDashboard = onOpenDashboard
        self.onOpenHistory = onOpenHistory
        self.onOpenSettings = onOpenSettings
        self.onOpenOnboarding = onOpenOnboarding
        self.onQuit = onQuit
        self.onAPIStatusSummary = onAPIStatusSummary
        self.onAPISocketPath = onAPISocketPath
        self.fanControlViewProvider = fanControlViewProvider
        self.hasControllableFans = hasControllableFans
    }

    public mutating func bind(telemetry: TelemetryController) {
        onMenuBarVisibilityChanged = { [weak telemetry] module, visible in
            telemetry?.setMenuBarVisible(module, visible)
        }
        onPopoverDemandChanged = { [weak telemetry] module, open in
            telemetry?.setPopoverOpen(module, open)
        }
        onDashboardDemandChanged = { [weak telemetry] open in
            telemetry?.setDashboardOpen(open)
        }
        onConfigChanged = { [weak telemetry] config in
            telemetry?.applyConfig(config)
        }
        onRefreshNow = { [weak telemetry] in
            telemetry?.refreshNow()
        }
    }
}
