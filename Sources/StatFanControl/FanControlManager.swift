import AppKit
import CTelemetryBridge
import Foundation
import ServiceManagement
import StatCore

public final class FanControlManager: @unchecked Sendable {
    public static let shared = FanControlManager()

    private let lock = NSLock()
    private let pollQueue = DispatchQueue(label: "eu.exelban.StatNext.FanControl.poll", qos: .utility)

    private var xpcConnection: NSXPCConnection?
    private var approvalPollTimer: DispatchSourceTimer?
    private var pollGeneration: UInt64 = 0
    private var ownedFans: Set<Int> = []
    private var forcedModeSent: Set<Int> = []
    private var manualTargets: [Int: Double] = [:]
    private var lastCommandedRPM: [Int: Double] = [:]
    private var lastCommandTime: [Int: TimeInterval] = [:]
    private var lastProcessedSampleTime: Double = -1000
    private var lastValidSampleTimeByFan: [Int: Double] = [:]
    private var staleWatchdogTimer: DispatchSourceTimer?
    private var lastFanRanges: [Int: (min: Double, max: Double, current: Double)] = [:]
    private var curves: [Int: FanCurveConfiguration] = [:]
    private var curvesLoaded = false
    private var sleepObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var installState: FanControlInstallState = .notInstalled
    private var stateObservers: [UUID: @Sendable (FanControlInstallState) -> Void] = [:]

    // Zero overhead at init: no timers, no XPC connections, no SMC writes, no observers.
    private init() {}

    // MARK: - Capability & Status

    public func hasControllableFans(_ fans: [FanReading]) -> Bool {
        fans.contains { fan in
            fan.minRPM.isFinite && fan.maxRPM.isFinite && fan.maxRPM > fan.minRPM && fan.maxRPM > 0
        }
    }

    public func currentInstallState() -> FanControlInstallState {
        lock.lock()
        defer { lock.unlock() }
        return installState
    }

    @discardableResult
    public func addStateObserver(_ observer: @escaping @Sendable (FanControlInstallState) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        stateObservers[id] = observer
        lock.unlock()
        return id
    }

    public func removeStateObserver(_ id: UUID) {
        lock.lock()
        stateObservers.removeValue(forKey: id)
        lock.unlock()
    }

    @discardableResult
    public func refreshInstallState() -> FanControlInstallState {
        let mapped = Self.mapServiceStatus(
            SMAppService.daemon(plistName: FanControlConstants.daemonPlistName).status
        )
        setInstallState(mapped)
        return mapped
    }

    // MARK: - One-Click Install / Uninstall

    public func installAndEnable(completion: @escaping @Sendable (FanControlInstallState) -> Void) {
        let service = SMAppService.daemon(plistName: FanControlConstants.daemonPlistName)
        let currentStatus = service.status
        if currentStatus == .enabled {
            cancelApprovalPoll()
            AppConfigStore.shared.update { $0.fanControlEnabled = true }
            setInstallState(.installed)
            completion(.installed)
            return
        }

        do {
            try service.register()
        } catch {
            let refreshed = Self.mapServiceStatus(service.status)
            if refreshed == .installed {
                cancelApprovalPoll()
                AppConfigStore.shared.update { $0.fanControlEnabled = true }
                setInstallState(.installed)
                completion(.installed)
                return
            }
            if refreshed == .requiresApproval {
                handleRequiresApproval(completion: completion)
                return
            }
            cancelApprovalPoll()
            let errState = FanControlInstallState.error(error.localizedDescription)
            setInstallState(errState)
            completion(errState)
            return
        }

        let afterRegister = service.status
        switch afterRegister {
        case .enabled:
            cancelApprovalPoll()
            AppConfigStore.shared.update { $0.fanControlEnabled = true }
            setInstallState(.installed)
            completion(.installed)
        case .requiresApproval:
            handleRequiresApproval(completion: completion)
        case .notFound:
            cancelApprovalPoll()
            setInstallState(.notSupported)
            completion(.notSupported)
        case .notRegistered:
            cancelApprovalPoll()
            setInstallState(.notInstalled)
            completion(.notInstalled)
        @unknown default:
            cancelApprovalPoll()
            setInstallState(.notInstalled)
            completion(.notInstalled)
        }
    }

    public func uninstallAndDisable(completion: @escaping @Sendable (FanControlInstallState) -> Void) {
        cancelApprovalPoll()
        AppConfigStore.shared.update { $0.fanControlEnabled = false }

        lock.lock()
        let shouldReset = !ownedFans.isEmpty || !forcedModeSent.isEmpty || xpcConnection != nil
        manualTargets.removeAll()
        lastCommandedRPM.removeAll()
        lastCommandTime.removeAll()
        lock.unlock()

        let finishUnregister: @Sendable () -> Void = { [weak self] in
            guard let self else {
                completion(.notInstalled)
                return
            }
            self.invalidateConnectionAndObservers()

            let service = SMAppService.daemon(plistName: FanControlConstants.daemonPlistName)
            let status = service.status
            if status == .notRegistered || status == .notFound {
                let mapped = Self.mapServiceStatus(status)
                self.setInstallState(mapped)
                completion(mapped)
                return
            }

            service.unregister { [weak self] error in
                guard let self else {
                    completion(error.map { .error($0.localizedDescription) } ?? .notInstalled)
                    return
                }
                if let error {
                    let afterStatus = Self.mapServiceStatus(
                        SMAppService.daemon(plistName: FanControlConstants.daemonPlistName).status
                    )
                    if afterStatus == .notInstalled || afterStatus == .notSupported {
                        self.setInstallState(afterStatus)
                        completion(afterStatus)
                    } else {
                        let errState = FanControlInstallState.error(error.localizedDescription)
                        self.setInstallState(errState)
                        completion(errState)
                    }
                } else {
                    self.setInstallState(.notInstalled)
                    completion(.notInstalled)
                }
            }
        }

        if shouldReset {
            resetAllOwnedFans(timeout: 0.5) {
                finishUnregister()
            }
        } else {
            finishUnregister()
        }
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: - Manual Control & Curves

    public func isManualMode(for fanID: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return manualTargets[fanID] != nil
    }

    public func manualTargetRPM(for fanID: Int) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return manualTargets[fanID]
    }

    public func setManualFanSpeed(fanID: Int, rpm: Double) {
        guard (FanControlConstants.minFanID...FanControlConstants.maxFanID).contains(fanID),
              rpm.isFinite,
              AppConfigStore.shared.config.fanControlEnabled else {
            return
        }

        let clamped: Double
        var shouldSendMode = false
        let now = stat_monotonic_seconds()

        lock.lock()
        loadCurvesLocked()
        if let range = lastFanRanges[fanID], range.max > range.min, range.max > 0 {
            clamped = min(range.max, max(range.min, rpm))
        } else {
            clamped = min(FanControlConstants.maxAllowedRPM, max(0, rpm))
        }
        if var existingCurve = curves[fanID], existingCurve.enabled {
            existingCurve.enabled = false
            curves[fanID] = existingCurve
            persistCurvesLocked()
        }
        manualTargets[fanID] = clamped
        ownedFans.insert(fanID)
        shouldSendMode = !forcedModeSent.contains(fanID)
        lastCommandedRPM[fanID] = clamped
        lastCommandTime[fanID] = now
        installLifecycleObserversLocked()
        lock.unlock()

        sendFanCommand(fanID: fanID, rpm: clamped, ensureForcedMode: shouldSendMode)
    }

    public func setFanAutomatic(fanID: Int) {
        guard (FanControlConstants.minFanID...FanControlConstants.maxFanID).contains(fanID) else {
            return
        }

        let needsXPCReset: Bool
        let conn: NSXPCConnection?

        lock.lock()
        loadCurvesLocked()
        if var existingCurve = curves[fanID], existingCurve.enabled {
            existingCurve.enabled = false
            curves[fanID] = existingCurve
            persistCurvesLocked()
        }
        manualTargets.removeValue(forKey: fanID)
        lastCommandedRPM.removeValue(forKey: fanID)
        lastCommandTime.removeValue(forKey: fanID)
        needsXPCReset = ownedFans.contains(fanID) || forcedModeSent.contains(fanID)
        ownedFans.remove(fanID)
        forcedModeSent.remove(fanID)
        conn = needsXPCReset ? xpcConnection : nil
        if ownedFans.isEmpty {
            removeLifecycleObserversLocked()
        }
        lock.unlock()

        guard needsXPCReset, let proxy = conn?.remoteObjectProxyWithErrorHandler({ _ in }) as? FanHelperXPCProtocol else {
            return
        }
        proxy.setFanMode(id: fanID, mode: 0) { _ in }
    }

    public func saveCurve(_ config: FanCurveConfiguration, for fanID: Int) {
        guard (FanControlConstants.minFanID...FanControlConstants.maxFanID).contains(fanID) else {
            return
        }

        var sanitized = config
        if sanitized.enabled && !sanitized.isValid {
            sanitized.enabled = false
        }

        var shouldReleaseToAuto = false
        lock.lock()
        loadCurvesLocked()
        curves[fanID] = sanitized
        persistCurvesLocked()
        if sanitized.enabled {
            manualTargets.removeValue(forKey: fanID)
        } else if manualTargets[fanID] == nil && (ownedFans.contains(fanID) || forcedModeSent.contains(fanID)) {
            shouldReleaseToAuto = true
        }
        lock.unlock()

        if shouldReleaseToAuto {
            setFanAutomatic(fanID: fanID)
        }
    }

    public func curve(for fanID: Int) -> FanCurveConfiguration {
        lock.lock()
        defer { lock.unlock() }
        loadCurvesLocked()
        return curves[fanID] ?? FanCurveConfiguration()
    }

    // MARK: - Sensor-Driven Curve Loop

    /// Evaluates enabled curves ONLY when `fanControlEnabled` is true.
    public func processSensorsSnapshot(_ sensors: SensorsSnapshot) {
        guard AppConfigStore.shared.config.fanControlEnabled else { return }
        guard hasControllableFans(sensors.fans) else { return }

        let now = stat_monotonic_seconds()
        let sampleTS = sensors.sampledAtMonotonic ?? 0
        var commands: [(fanID: Int, rpm: Double, ensureForcedMode: Bool)] = []
        var staleFansToRelease: [Int] = []

        lock.lock()
        if sampleTS > 0 && sampleTS == lastProcessedSampleTime {
            lock.unlock()
            return
        }
        if sampleTS > 0 {
            lastProcessedSampleTime = sampleTS
        } else {
            lastProcessedSampleTime = now
        }
        loadCurvesLocked()

        for fan in sensors.fans {
            guard (FanControlConstants.minFanID...FanControlConstants.maxFanID).contains(fan.id),
                  fan.minRPM.isFinite, fan.maxRPM.isFinite,
                  fan.maxRPM > fan.minRPM, fan.maxRPM > 0 else {
                continue
            }
            lastFanRanges[fan.id] = (min: fan.minRPM, max: fan.maxRPM, current: fan.rpm)

            // Explicit manual override takes precedence over curves.
            if manualTargets[fan.id] != nil { continue }

            guard let curve = curves[fan.id], curve.enabled, curve.isValid else {
                continue
            }

            guard let temperature = Self.resolveTemperature(for: curve.sensorKey, in: sensors),
                  temperature.isFinite else {
                if ownedFans.contains(fan.id) {
                    let lastValid = lastValidSampleTimeByFan[fan.id] ?? now
                    if (now - lastValid) > 15.0 {
                        ownedFans.remove(fan.id)
                        forcedModeSent.remove(fan.id)
                        lastCommandedRPM.removeValue(forKey: fan.id)
                        lastCommandTime.removeValue(forKey: fan.id)
                        staleFansToRelease.append(fan.id)
                    }
                }
                continue
            }
            lastValidSampleTimeByFan[fan.id] = now

            var desired = curve.targetRPM(
                temperature: temperature,
                minimum: fan.minRPM,
                maximum: fan.maxRPM
            )

            // Thermal safety floor based on hottest CPU sensor.
            let emergencyFullSpeed: Bool
            if let hottest = sensors.hottestCPUC, hottest.isFinite {
                if hottest >= 95.0 {
                    desired = fan.maxRPM
                    emergencyFullSpeed = true
                } else if hottest >= 88.0 {
                    desired = max(desired, fan.minRPM + (fan.maxRPM - fan.minRPM) * 0.75)
                    emergencyFullSpeed = false
                } else {
                    emergencyFullSpeed = false
                }
            } else {
                emergencyFullSpeed = false
            }

            desired = min(fan.maxRPM, max(fan.minRPM, desired))

            let limited: Double
            if emergencyFullSpeed {
                limited = fan.maxRPM
            } else {
                let baseRPM = lastCommandedRPM[fan.id] ?? (fan.rpm.isFinite ? fan.rpm : fan.minRPM)
                let prevTime = lastCommandTime[fan.id] ?? (now - 1.0)
                let dt = max(0.05, min(10.0, now - prevTime))
                let maxStep = FanControlConstants.maxSlewRPMPerSecond * dt
                let delta = desired - baseRPM
                if abs(delta) > maxStep {
                    limited = baseRPM + (delta > 0 ? maxStep : -maxStep)
                } else {
                    limited = desired
                }
            }

            let finalRPM = min(fan.maxRPM, max(fan.minRPM, limited))
            let ensureMode = !forcedModeSent.contains(fan.id)

            if !ensureMode,
               let previous = lastCommandedRPM[fan.id],
               abs(finalRPM - previous) < 15.0 {
                continue
            }

            ownedFans.insert(fan.id)
            lastCommandedRPM[fan.id] = finalRPM
            lastCommandTime[fan.id] = now
            installLifecycleObserversLocked()
            ensureStaleWatchdogLocked()
            commands.append((fanID: fan.id, rpm: finalRPM, ensureForcedMode: ensureMode))
        }

        if !hasCurveOwnedFansLocked() {
            cancelStaleWatchdogLocked()
        }
        lock.unlock()

        for fanID in staleFansToRelease {
            releaseFanToAutomatic(fanID: fanID)
        }

        for command in commands {
            sendFanCommand(
                fanID: command.fanID,
                rpm: command.rpm,
                ensureForcedMode: command.ensureForcedMode
            )
        }
    }

    private func hasCurveOwnedFansLocked() -> Bool {
        ownedFans.contains { manualTargets[$0] == nil }
    }

    private func ensureStaleWatchdogLocked() {
        guard staleWatchdogTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + 5.0, repeating: 5.0, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            self?.checkStaleSensorWatchdog()
        }
        staleWatchdogTimer = timer
        timer.resume()
    }

    private func cancelStaleWatchdogLocked() {
        staleWatchdogTimer?.cancel()
        staleWatchdogTimer = nil
    }

    private func checkStaleSensorWatchdog() {
        let now = stat_monotonic_seconds()
        var staleFans: [Int] = []

        lock.lock()
        guard hasCurveOwnedFansLocked() else {
            cancelStaleWatchdogLocked()
            lock.unlock()
            return
        }
        let globalStale = (now - lastProcessedSampleTime) > 15.0
        for fanID in Array(ownedFans) where manualTargets[fanID] == nil {
            let lastValid = lastValidSampleTimeByFan[fanID] ?? lastProcessedSampleTime
            if globalStale || (now - lastValid) > 15.0 {
                ownedFans.remove(fanID)
                forcedModeSent.remove(fanID)
                lastCommandedRPM.removeValue(forKey: fanID)
                lastCommandTime.removeValue(forKey: fanID)
                staleFans.append(fanID)
            }
        }
        if !hasCurveOwnedFansLocked() {
            cancelStaleWatchdogLocked()
        }
        lock.unlock()

        for fanID in staleFans {
            releaseFanToAutomatic(fanID: fanID)
        }
    }

    private func releaseFanToAutomatic(fanID: Int) {
        lock.lock()
        let conn = xpcConnection
        lock.unlock()
        guard let conn,
              let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in }) as? FanHelperXPCProtocol else {
            return
        }
        proxy.setFanMode(id: fanID, mode: 0) { _ in }
    }

    // MARK: - Shutdown

    public func restoreAutomaticAll() {
        restoreAllOwnedFansSync(timeout: 1.5)
    }

    public func shutdown() {
        cancelApprovalPoll()

        lock.lock()
        cancelStaleWatchdogLocked()
        let needsReset = !ownedFans.isEmpty || !forcedModeSent.isEmpty
        lock.unlock()

        if needsReset {
            restoreAllOwnedFansSync(timeout: 0.5)
        }

        invalidateConnectionAndObservers()
    }

    // MARK: - Private Helpers

    private func handleRequiresApproval(completion: @escaping @Sendable (FanControlInstallState) -> Void) {
        setInstallState(.requiresApproval)
        SMAppService.openSystemSettingsLoginItems()
        startApprovalPoll()
        completion(.requiresApproval)
    }

    private func startApprovalPoll() {
        cancelApprovalPoll()
        lock.lock()
        let generation = pollGeneration
        lock.unlock()
        let deadline = ProcessInfo.processInfo.systemUptime + FanControlConstants.approvalPollTimeoutSeconds
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(
            deadline: .now() + FanControlConstants.approvalPollIntervalSeconds,
            repeating: FanControlConstants.approvalPollIntervalSeconds,
            leeway: .milliseconds(250)
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isCurrent = (self.pollGeneration == generation && self.approvalPollTimer != nil)
            self.lock.unlock()
            guard isCurrent else { return }

            if ProcessInfo.processInfo.systemUptime >= deadline {
                self.cancelApprovalPoll()
                return
            }

            let status = SMAppService.daemon(plistName: FanControlConstants.daemonPlistName).status
            switch status {
            case .enabled:
                self.lock.lock()
                guard self.pollGeneration == generation else {
                    self.lock.unlock()
                    return
                }
                self.pollGeneration &+= 1
                let activeTimer = self.approvalPollTimer
                self.approvalPollTimer = nil
                self.lock.unlock()
                activeTimer?.cancel()
                AppConfigStore.shared.update { $0.fanControlEnabled = true }
                self.setInstallState(.installed)
            case .requiresApproval:
                break
            case .notFound:
                self.cancelApprovalPoll()
                self.setInstallState(.notSupported)
            case .notRegistered:
                self.cancelApprovalPoll()
                self.setInstallState(.notInstalled)
            @unknown default:
                self.cancelApprovalPoll()
                self.setInstallState(.notInstalled)
            }
        }

        lock.lock()
        guard pollGeneration == generation else {
            lock.unlock()
            timer.cancel()
            return
        }
        approvalPollTimer = timer
        lock.unlock()
        timer.resume()
    }

    private func cancelApprovalPoll() {
        lock.lock()
        pollGeneration &+= 1
        let timer = approvalPollTimer
        approvalPollTimer = nil
        lock.unlock()
        timer?.cancel()
    }

    private func ensureXPCConnection() -> NSXPCConnection {
        lock.lock()
        if let existing = xpcConnection {
            lock.unlock()
            return existing
        }

        let conn = NSXPCConnection(
            machServiceName: FanControlConstants.machServiceName,
            options: .privileged
        )
        conn.remoteObjectInterface = NSXPCInterface(with: FanHelperXPCProtocol.self)
        conn.interruptionHandler = { [weak self] in
            self?.handleConnectionDropped()
        }
        conn.invalidationHandler = { [weak self] in
            self?.handleConnectionInvalidated()
        }
        xpcConnection = conn
        lock.unlock()

        conn.resume()
        return conn
    }

    private func handleConnectionDropped() {
        lock.lock()
        forcedModeSent.removeAll()
        lock.unlock()
    }

    private func handleConnectionInvalidated() {
        lock.lock()
        xpcConnection = nil
        forcedModeSent.removeAll()
        lock.unlock()
    }

    private func sendFanCommand(fanID: Int, rpm: Double, ensureForcedMode: Bool) {
        let conn = ensureXPCConnection()
        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ [weak self] _ in
            self?.lock.lock()
            self?.forcedModeSent.remove(fanID)
            self?.lock.unlock()
        }) as? FanHelperXPCProtocol else {
            return
        }

        if ensureForcedMode {
            proxy.setFanMode(id: fanID, mode: 1) { [weak self] modeOK in
                guard let self else { return }
                let targetToSend: Double?
                self.lock.lock()
                if modeOK && self.ownedFans.contains(fanID) {
                    self.forcedModeSent.insert(fanID)
                    targetToSend = self.manualTargets[fanID] ?? self.lastCommandedRPM[fanID] ?? rpm
                } else {
                    if !modeOK {
                        self.forcedModeSent.remove(fanID)
                        self.ownedFans.remove(fanID)
                    }
                    targetToSend = nil
                }
                self.lock.unlock()

                if let targetToSend {
                    proxy.setFanSpeed(id: fanID, rpm: targetToSend) { _ in }
                }
            }
        } else {
            proxy.setFanSpeed(id: fanID, rpm: rpm) { _ in }
        }
    }

    private func resetAllOwnedFans(timeout: TimeInterval, completion: @escaping @Sendable () -> Void) {
        lock.lock()
        let conn = xpcConnection
        ownedFans.removeAll()
        forcedModeSent.removeAll()
        lock.unlock()

        guard let conn else {
            completion()
            return
        }

        let once = OnceFlag()
        let finish: @Sendable () -> Void = {
            if once.trySet() {
                completion()
            }
        }

        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler {
            timer.cancel()
            finish()
        }
        timer.resume()

        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            timer.cancel()
            finish()
        }) as? FanHelperXPCProtocol else {
            timer.cancel()
            finish()
            return
        }

        proxy.resetAllFans { _ in
            timer.cancel()
            finish()
        }
    }

    private func restoreAllOwnedFansSync(timeout: TimeInterval) {
        lock.lock()
        let conn = xpcConnection
        ownedFans.removeAll()
        forcedModeSent.removeAll()
        lock.unlock()

        guard let conn,
              let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in }) as? FanHelperXPCProtocol else {
            return
        }

        let semaphore = DispatchSemaphore(value: 0)
        proxy.resetAllFans { _ in
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
    }

    private func invalidateConnectionAndObservers() {
        lock.lock()
        let conn = xpcConnection
        xpcConnection = nil
        ownedFans.removeAll()
        forcedModeSent.removeAll()
        manualTargets.removeAll()
        lastCommandedRPM.removeAll()
        lastCommandTime.removeAll()
        removeLifecycleObserversLocked()
        lock.unlock()

        conn?.interruptionHandler = nil
        conn?.invalidationHandler = nil
        conn?.invalidate()
    }

    private func installLifecycleObserversLocked() {
        guard sleepObserver == nil, terminateObserver == nil else { return }

        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.restoreAllOwnedFansSync(timeout: 0.5)
        }

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.shutdown()
        }
    }

    private func removeLifecycleObserversLocked() {
        if let obs = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            sleepObserver = nil
        }
        if let obs = terminateObserver {
            NotificationCenter.default.removeObserver(obs)
            terminateObserver = nil
        }
    }

    private func setInstallState(_ newState: FanControlInstallState) {
        lock.lock()
        guard installState != newState else {
            lock.unlock()
            return
        }
        installState = newState
        let observers = Array(stateObservers.values)
        lock.unlock()

        for observer in observers {
            observer(newState)
        }
    }

    private func loadCurvesLocked() {
        guard !curvesLoaded else { return }
        curvesLoaded = true
        guard let defaults = UserDefaults(suiteName: AppConfigStore.suiteName),
              let data = defaults.data(forKey: FanControlConstants.curvesDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: FanCurveConfiguration].self, from: data) else {
            return
        }
        var parsed: [Int: FanCurveConfiguration] = [:]
        for (key, value) in decoded {
            if let fanID = Int(key),
               (FanControlConstants.minFanID...FanControlConstants.maxFanID).contains(fanID) {
                parsed[fanID] = value
            }
        }
        curves = parsed
    }

    private func persistCurvesLocked() {
        guard let defaults = UserDefaults(suiteName: AppConfigStore.suiteName) else { return }
        var keyed: [String: FanCurveConfiguration] = [:]
        for (fanID, config) in curves {
            keyed[String(fanID)] = config
        }
        if let data = try? JSONEncoder().encode(keyed) {
            defaults.set(data, forKey: FanControlConstants.curvesDefaultsKey)
        }
    }

    private static func mapServiceStatus(_ status: SMAppService.Status) -> FanControlInstallState {
        switch status {
        case .enabled:
            return .installed
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered:
            return .notInstalled
        case .notFound:
            return .notSupported
        @unknown default:
            return .notInstalled
        }
    }

    private static func resolveTemperature(for sensorKey: String, in sensors: SensorsSnapshot) -> Double? {
        if sensorKey.isEmpty || sensorKey == FanControlConstants.defaultSensorKey {
            if let hottest = sensors.hottestCPUC, hottest.isFinite {
                return hottest
            }
            return sensors.temperatures.map(\.value).filter(\.isFinite).max()
        }
        if let match = sensors.temperatures.first(where: { $0.key == sensorKey || $0.name == sensorKey }),
           match.value.isFinite {
            return match.value
        }
        return sensors.hottestCPUC
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
