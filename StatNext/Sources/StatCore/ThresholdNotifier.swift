import Foundation
import UserNotifications

/// Evaluates sustained threshold conditions before firing a notification.
public struct SustainedCondition: Sendable {
    private var started: TimeInterval?
    private var lastSeen: TimeInterval?
    private var fired = false
    private var previousDuration: TimeInterval?
    private var previousSignature: String?

    public init() {}

    public mutating func evaluate(
        _ satisfied: Bool,
        now: TimeInterval,
        duration: TimeInterval,
        maximumGap: TimeInterval,
        signature: String? = nil
    ) -> Bool {
        let clampedDuration = max(0, duration)
        if !satisfied || !now.isFinite {
            self = SustainedCondition()
            return false
        }
        if previousDuration != clampedDuration || previousSignature != signature ||
            lastSeen.map({ now < $0 || now - $0 > maximumGap }) == true {
            self = SustainedCondition()
        }
        previousDuration = clampedDuration
        previousSignature = signature
        lastSeen = now
        if started == nil { started = now }
        guard !fired, now - (started ?? now) >= clampedDuration else { return false }
        fired = true
        return true
    }
}

public final class ThresholdNotifier: @unchecked Sendable {
    public static let shared = ThresholdNotifier()

    private let lock = NSLock()
    private var conditions: [String: SustainedCondition] = [:]
    private var lastSent: [String: TimeInterval] = [:]
    private let cooldownSeconds: TimeInterval = 300

    public init() {}

    public func evaluate(key: String, satisfied: Bool, duration: TimeInterval, maximumGap: TimeInterval? = nil, title: String, body: String, now: TimeInterval = Date().timeIntervalSince1970) {
        let shouldSend: Bool
        lock.lock()
        var cond = conditions[key] ?? SustainedCondition()
        let gap = maximumGap ?? max(30, duration * 2.5)
        let fired = cond.evaluate(satisfied, now: now, duration: duration, maximumGap: gap)
        conditions[key] = cond
        if fired {
            let prev = lastSent[key] ?? 0
            if now - prev >= cooldownSeconds {
                lastSent[key] = now
                shouldSend = true
            } else {
                shouldSend = false
            }
        } else {
            shouldSend = false
        }
        lock.unlock()

        if shouldSend {
            postNotification(identifier: key, title: title, body: body)
        }
    }

    private func postNotification(identifier: String, title: String, body: String) {
        // Avoid crashing when running outside a proper .app bundle (e.g. unit tests / CLI).
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(identifier: "stat.\(identifier)", content: content, trigger: nil)
            center.add(request, withCompletionHandler: nil)
        }
    }
}
