import Foundation

public enum FanControlConstants {
    public static let machServiceName = "eu.exelban.StatNext.FanHelper"
    public static let daemonPlistName = "eu.exelban.StatNext.FanHelper.plist"
    public static let helperVersion = "1.0.0"

    public static let minFanID = 0
    public static let maxFanID = 7
    public static let maxAllowedRPM: Double = 12_000
    public static let maxSlewRPMPerSecond: Double = 300
    public static let approvalPollIntervalSeconds: TimeInterval = 1.0
    public static let approvalPollTimeoutSeconds: TimeInterval = 60.0
    public static let curvesDefaultsKey = "fan_control_curves_v1"
    public static let defaultSensorKey = "Hottest CPU"
}

public struct FanCurvePoint: Codable, Sendable, Equatable {
    public var temperature: Double
    public var percent: Double

    public init(temperature: Double, percent: Double) {
        self.temperature = temperature
        self.percent = percent
    }
}

public struct FanCurveConfiguration: Codable, Sendable, Equatable {
    public static let defaultPoints: [FanCurvePoint] = [
        FanCurvePoint(temperature: 45, percent: 0),
        FanCurvePoint(temperature: 70, percent: 50),
        FanCurvePoint(temperature: 90, percent: 100),
    ]

    public var enabled: Bool
    public var sensorKey: String
    public var points: [FanCurvePoint]

    public init(
        enabled: Bool = false,
        sensorKey: String = FanControlConstants.defaultSensorKey,
        points: [FanCurvePoint] = FanCurveConfiguration.defaultPoints
    ) {
        self.enabled = enabled
        self.sensorKey = sensorKey
        self.points = points
    }

    /// Requires at least two points with strictly increasing temperatures in 0...120 °C
    /// and non-decreasing percentages in 0...100 %.
    public var isValid: Bool {
        guard points.count >= 2 else { return false }
        for idx in points.indices {
            let point = points[idx]
            guard point.temperature.isFinite, point.percent.isFinite else { return false }
            guard (0.0...120.0).contains(point.temperature) else { return false }
            guard (0.0...100.0).contains(point.percent) else { return false }
            if idx > 0 {
                let prev = points[idx - 1]
                if point.temperature <= prev.temperature { return false }
                if point.percent < prev.percent { return false }
            }
        }
        return true
    }

    /// Linearly interpolates the curve and clamps the resulting RPM to `minimum...maximum`.
    public func targetRPM(temperature: Double, minimum: Double, maximum: Double) -> Double {
        let safeMin = minimum.isFinite ? max(0, minimum) : 0
        guard maximum.isFinite, maximum > safeMin, maximum > 0 else {
            return safeMin
        }
        guard isValid, temperature.isFinite else {
            return safeMin
        }

        let percent: Double
        if let first = points.first, temperature <= first.temperature {
            percent = first.percent
        } else if let last = points.last, temperature >= last.temperature {
            percent = last.percent
        } else {
            var interpolated = points[0].percent
            for idx in 1..<points.count {
                let p0 = points[idx - 1]
                let p1 = points[idx]
                if temperature >= p0.temperature && temperature <= p1.temperature {
                    let span = p1.temperature - p0.temperature
                    let ratio = span > 0 ? (temperature - p0.temperature) / span : 0
                    interpolated = p0.percent + (p1.percent - p0.percent) * ratio
                    break
                }
            }
            percent = interpolated
        }

        let clampedPercent = min(100.0, max(0.0, percent))
        let rawRPM = safeMin + (maximum - safeMin) * (clampedPercent / 100.0)
        return min(maximum, max(safeMin, rawRPM))
    }
}

public enum FanControlInstallState: Sendable, Equatable {
    case notSupported
    case notInstalled
    case requiresApproval
    case installed
    case error(String)
}

@objc(FanHelperXPCProtocol)
public protocol FanHelperXPCProtocol {
    func setFanMode(id: Int, mode: Int, reply: @escaping (Bool) -> Void)
    func setFanSpeed(id: Int, rpm: Double, reply: @escaping (Bool) -> Void)
    func resetAllFans(reply: @escaping (Bool) -> Void)
    func version(reply: @escaping (String) -> Void)
}
