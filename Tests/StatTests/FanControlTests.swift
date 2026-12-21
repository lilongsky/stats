import Testing
@testable import StatCore
@testable import StatFanControl

@Suite("FanControl Tests")
struct FanControlTests {
    @Test("Fan curve monotonic validation and RPM interpolation")
    func fanCurveValidationAndInterpolation() {
        var curve = FanCurveConfiguration(
            enabled: true,
            sensorKey: "Hottest CPU",
            points: [
                FanCurvePoint(temperature: 40, percent: 20),
                FanCurvePoint(temperature: 60, percent: 60),
                FanCurvePoint(temperature: 80, percent: 100),
            ]
        )
        #expect(curve.isValid)
        #expect(abs(curve.targetRPM(temperature: 30, minimum: 1000, maximum: 5000) - 1800) < 1.0)
        #expect(abs(curve.targetRPM(temperature: 50, minimum: 1000, maximum: 5000) - 2600) < 1.0)
        #expect(abs(curve.targetRPM(temperature: 95, minimum: 1000, maximum: 5000) - 5000) < 1.0)

        curve.points = [FanCurvePoint(temperature: 60, percent: 20), FanCurvePoint(temperature: 50, percent: 60)]
        #expect(!curve.isValid)
    }

    @Test("Fanless Mac reports not controllable")
    func fanlessMacReportsNotControllable() {
        let manager = FanControlManager.shared
        #expect(!manager.hasControllableFans([]))
        #expect(!manager.hasControllableFans([FanReading(id: 0, name: "None", rpm: 0, minRPM: 0, maxRPM: 0)]))
        #expect(manager.hasControllableFans([FanReading(id: 0, name: "Left", rpm: 1200, minRPM: 1000, maxRPM: 5000)]))
    }
}
