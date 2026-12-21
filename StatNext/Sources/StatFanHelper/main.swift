import CTelemetryBridge
import Darwin
import Foundation

private enum HelperConstants {
    static let machServiceName = "eu.exelban.StatNext.FanHelper"
    static let helperVersion = "1.0.0"
    static let minFanID = 0
    static let maxFanID = 7
    static let maxAllowedRPM: Double = 12_000
}

@objc(FanHelperXPCProtocol)
protocol FanHelperXPCProtocol {
    func setFanMode(id: Int, mode: Int, reply: @escaping (Bool) -> Void)
    func setFanSpeed(id: Int, rpm: Double, reply: @escaping (Bool) -> Void)
    func resetAllFans(reply: @escaping (Bool) -> Void)
    func version(reply: @escaping (String) -> Void)
}

private final class ForcedFanTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var fansByConnection: [ObjectIdentifier: Set<Int>] = [:]

    func markForced(connectionID: ObjectIdentifier, fanID: Int) {
        lock.lock()
        fansByConnection[connectionID, default: []].insert(fanID)
        lock.unlock()
    }

    func markAutomatic(connectionID: ObjectIdentifier, fanID: Int) {
        lock.lock()
        fansByConnection[connectionID]?.remove(fanID)
        if fansByConnection[connectionID]?.isEmpty == true {
            fansByConnection.removeValue(forKey: connectionID)
        }
        lock.unlock()
    }

    func clearAll() {
        lock.lock()
        fansByConnection.removeAll()
        lock.unlock()
    }

    func takeOwnedFans(for connectionID: ObjectIdentifier) -> (fans: Set<Int>, anyRemaining: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let removed = fansByConnection.removeValue(forKey: connectionID) ?? []
        let anyRemaining = fansByConnection.values.contains { !$0.isEmpty }
        return (removed, anyRemaining)
    }

    func hasAnyForcedFans() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return fansByConnection.values.contains { !$0.isEmpty }
    }
}

private final class FanHelperService: NSObject, FanHelperXPCProtocol {
    private let connectionID: ObjectIdentifier
    private let tracker: ForcedFanTracker

    init(connectionID: ObjectIdentifier, tracker: ForcedFanTracker) {
        self.connectionID = connectionID
        self.tracker = tracker
        super.init()
    }

    func setFanMode(id: Int, mode: Int, reply: @escaping (Bool) -> Void) {
        guard (HelperConstants.minFanID...HelperConstants.maxFanID).contains(id),
              mode == 0 || mode == 1 else {
            reply(false)
            return
        }

        let ok = stat_smc_set_fan_mode(Int32(id), Int32(mode))
        if ok {
            if mode == 1 {
                tracker.markForced(connectionID: connectionID, fanID: id)
            } else {
                tracker.markAutomatic(connectionID: connectionID, fanID: id)
            }
        }
        reply(ok)
    }

    func setFanSpeed(id: Int, rpm: Double, reply: @escaping (Bool) -> Void) {
        guard (HelperConstants.minFanID...HelperConstants.maxFanID).contains(id),
              rpm.isFinite,
              rpm >= 0,
              rpm <= HelperConstants.maxAllowedRPM else {
            reply(false)
            return
        }

        let ok = stat_smc_set_fan_speed(Int32(id), rpm)
        reply(ok)
    }

    func resetAllFans(reply: @escaping (Bool) -> Void) {
        let ok = stat_smc_reset_all_fans()
        if ok {
            tracker.clearAll()
        }
        reply(ok)
    }

    func version(reply: @escaping (String) -> Void) {
        reply(HelperConstants.helperVersion)
    }
}

private final class FanHelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let tracker: ForcedFanTracker
    private static let allowedBundleID = "eu.exelban.StatNext"

    init(tracker: ForcedFanTracker) {
        self.tracker = tracker
        super.init()
    }

    private func isAuthorizedClient(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        guard len > 0 else { return false }
        let exePath = String(cString: pathBuf)

        // Note: ad-hoc signed local builds do not carry an Apple Developer Team ID, so validate bundle path + identifier.
        let suffix = "/Stat.app/Contents/MacOS/Stat"
        guard exePath.hasSuffix(suffix) else { return false }
        let allowDev = ProcessInfo.processInfo.environment["STAT_FAN_HELPER_ALLOW_DEV"] == "1"
        if !allowDev && !exePath.hasPrefix("/Applications/Stat.app/") {
            return false
        }
        let bundlePath = String(exePath.dropLast("/Contents/MacOS/Stat".count))
        guard let bundle = Bundle(url: URL(fileURLWithPath: bundlePath)),
              bundle.bundleIdentifier == Self.allowedBundleID else {
            return false
        }
        return true
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard isAuthorizedClient(pid: newConnection.processIdentifier) else {
            return false
        }
        let connID = ObjectIdentifier(newConnection)
        let service = FanHelperService(connectionID: connID, tracker: tracker)

        newConnection.exportedInterface = NSXPCInterface(with: FanHelperXPCProtocol.self)
        newConnection.exportedObject = service

        let tracker = self.tracker
        newConnection.invalidationHandler = {
            let outcome = tracker.takeOwnedFans(for: connID)
            guard !outcome.fans.isEmpty else { return }
            if outcome.anyRemaining {
                for fanID in outcome.fans {
                    _ = stat_smc_set_fan_mode(Int32(fanID), 0)
                }
            } else {
                _ = stat_smc_reset_all_fans()
            }
        }

        newConnection.resume()
        return true
    }
}

private let tracker = ForcedFanTracker()
private let delegate = FanHelperListenerDelegate(tracker: tracker)
private let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
listener.delegate = delegate

// Cleanly restore automatic fan control if launchd terminates the helper while fans are forced.
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)

private let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigTermSource.setEventHandler {
    if tracker.hasAnyForcedFans() {
        _ = stat_smc_reset_all_fans()
    }
    exit(0)
}
sigTermSource.resume()

private let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigIntSource.setEventHandler {
    if tracker.hasAnyForcedFans() {
        _ = stat_smc_reset_all_fans()
    }
    exit(0)
}
sigIntSource.resume()

listener.resume()
RunLoop.main.run()
