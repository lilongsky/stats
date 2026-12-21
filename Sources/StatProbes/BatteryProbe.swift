import CTelemetryBridge
import Foundation
import IOKit
import IOKit.ps
import StatCore

public final class BatteryProbe: @unchecked Sendable {
    public init() {}

    public func sample(demand: DemandFlags, combineProcesses: Bool = true) -> BatterySnapshot {
        _ = demand

        var present = false
        var chargeRatio = 0.0
        var isCharging = false
        var isPluggedIn = false
        var isCharged = false
        var optimizedChargingEngaged = false
        var powerSource: String?
        var timeRemainingMinutes: Int?
        var healthRatio: Double?
        var cycleCount: Int?
        var currentCapacityMAh: Int?
        var maxCapacityMAh: Int?
        var designCapacityMAh: Int?
        var temperatureC: Double?
        var powerWatts: Double?
        var voltageV: Double?
        var amperageA: Double?
        var adapterWatts: Int?
        var adapterPowerWatts: Double?
        var adapterVoltageV: Double?
        var adapterCurrentMA: Int?
        var topProcesses: [ProcessEntry] = []

        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }
                let type = desc[kIOPSTypeKey as String] as? String
                guard type == kIOPSInternalBatteryType as String else { continue }
                present = true

                let current = (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.doubleValue ?? 0
                let maxCap = (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.doubleValue ?? 0
                if maxCap > 0 {
                    chargeRatio = min(1, max(0, current / maxCap))
                }

                isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
                let state = desc[kIOPSPowerSourceStateKey as String] as? String
                powerSource = state
                isPluggedIn = (state == kIOPSACPowerValue as String)
                if let charged = desc[kIOPSIsChargedKey as String] as? Bool {
                    isCharged = charged
                }

                if isCharging {
                    if let ttf = (desc[kIOPSTimeToFullChargeKey as String] as? NSNumber)?.intValue, ttf >= 0 {
                        timeRemainingMinutes = ttf
                    }
                } else {
                    if let tte = (desc[kIOPSTimeToEmptyKey as String] as? NSNumber)?.intValue, tte >= 0 {
                        timeRemainingMinutes = tte
                    }
                }
                break
            }
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }

            let hasBatteryProp = readProperty(service, key: "BatteryInstalled") as? Bool
            if hasBatteryProp == true {
                present = true
            }

            if present {
                let batteryData = readProperty(service, key: "BatteryData") as? [String: Any]
                let rawCurrMah = numberValue(readProperty(service, key: "AppleRawCurrentCapacity"))
                let fallbackCurr = numberValue(readProperty(service, key: "CurrentCapacity"))
                let rawMax = numberValue(readProperty(service, key: "AppleRawMaxCapacity"))
                let nominalCap = numberValue(readProperty(service, key: "NominalChargeCapacity"))
                let bdNominalCap = numberValue(batteryData?["NominalChargeCapacity"])
                let nominalMax = numberValue(readProperty(service, key: "MaxCapacity"))
                let designCap = numberValue(readProperty(service, key: "DesignCapacity"))
                    .flatMap { $0 > 100 ? $0 : nil }
                    ?? numberValue(batteryData?["DesignCapacity"]).flatMap { $0 > 100 ? $0 : nil }

                let mAhMax: Double? = [rawMax, nominalCap, nominalMax, bdNominalCap]
                    .compactMap { $0 }
                    .first(where: { $0 > 100 })

                if let rawCurrMah, rawCurrMah >= 0 {
                    currentCapacityMAh = Int(rawCurrMah.rounded())
                } else if let fallbackCurr, fallbackCurr > 100 {
                    currentCapacityMAh = Int(fallbackCurr.rounded())
                }
                if let mAhMax {
                    maxCapacityMAh = Int(mAhMax.rounded())
                }
                if let designCap {
                    designCapacityMAh = Int(designCap.rounded())
                }
                if let mAhMax, let designCap {
                    healthRatio = max(0, mAhMax / designCap)
                }

                if let cycles = numberValue(readProperty(service, key: "CycleCount"))
                    ?? numberValue(batteryData?["CycleCount"]) {
                    cycleCount = Int(cycles)
                }

                if !isCharged, let fc = readProperty(service, key: "FullyCharged") as? Bool {
                    isCharged = fc
                }
                if let opt = readProperty(service, key: "OptimizedBatteryChargingEngaged") as? Bool {
                    optimizedChargingEngaged = opt
                }

                if let tempRaw = numberValue(readProperty(service, key: "Temperature")) {
                    // AppleSmartBattery reports centi-Kelvin (~29000-35000) or centi-Celsius (~2000-7000).
                    let c: Double
                    if tempRaw > 20000 {
                        c = (tempRaw / 100.0) - 273.15
                    } else if tempRaw > 1000 {
                        c = tempRaw / 100.0
                    } else {
                        c = tempRaw
                    }
                    if c > -20 && c < 120 {
                        temperatureC = c
                    }
                }

                if let mv = numberValue(readProperty(service, key: "Voltage")), mv > 0 {
                    voltageV = mv / 1000.0
                }

                let ampRaw = readProperty(service, key: "InstantAmperage") ?? readProperty(service, key: "Amperage")
                if let signedMA = signedInt64Value(ampRaw) {
                    amperageA = Double(signedMA) / 1000.0
                }

                if let v = voltageV, let a = amperageA {
                    powerWatts = v * a
                }

                #if arch(arm64)
                var ppbr = 0.0
                if stat_smc_read_double("PPBR", &ppbr), ppbr.isFinite, abs(ppbr) > 0.01, ppbr >= -150.0, ppbr <= 150.0 {
                    powerWatts = ppbr
                }
                #endif

                if let adapter = readProperty(service, key: "AdapterDetails") as? [String: Any] {
                    if let w = numberValue(adapter["Watts"]) {
                        adapterWatts = Int(w)
                    }
                    if let mv = numberValue(adapter["AdapterVoltage"]), mv > 0 {
                        adapterVoltageV = mv / 1000.0
                    }
                    if let ma = numberValue(adapter["Current"]), ma > 0 {
                        adapterCurrentMA = Int(ma.rounded())
                    }
                }

                if !isCharging, let chargingProp = readProperty(service, key: "IsCharging") as? Bool {
                    isCharging = chargingProp
                }
                if !isPluggedIn, let extProp = readProperty(service, key: "ExternalConnected") as? Bool {
                    isPluggedIn = extProp
                }
                if powerSource == nil {
                    powerSource = isPluggedIn ? (kIOPSACPowerValue as String) : (kIOPSBatteryPowerValue as String)
                }

                if let chargerData = readProperty(service, key: "ChargerData") as? [String: Any] {
                    if isPluggedIn {
                        if adapterCurrentMA == nil, let cc = numberValue(chargerData["ChargingCurrent"]), cc > 0 {
                            adapterCurrentMA = Int(cc.rounded())
                        }
                        if adapterVoltageV == nil, let cv = numberValue(chargerData["ChargingVoltage"]), cv > 0 {
                            adapterVoltageV = cv / 1000.0
                        }
                    }
                    if !optimizedChargingEngaged && isPluggedIn && !isCharging && chargeRatio < 1.0,
                       let reason = numberValue(chargerData["NotChargingReason"]), reason != 0 {
                        optimizedChargingEngaged = true
                    }
                }

                if isPluggedIn {
                    var pdtr = 0.0
                    if stat_smc_read_double("PDTR", &pdtr), pdtr.isFinite, pdtr >= 0.1, pdtr <= 250.0 {
                        adapterPowerWatts = pdtr
                    }
                }

                if chargeRatio == 0 {
                    if let rawCurr = numberValue(readProperty(service, key: "AppleRawCurrentCapacity")),
                       let mAhMax, mAhMax > 100 {
                        chargeRatio = min(1, max(0, rawCurr / mAhMax))
                    } else if let curr = numberValue(readProperty(service, key: "CurrentCapacity")) {
                        if let mAhMax, curr > 100 {
                            chargeRatio = min(1, max(0, curr / mAhMax))
                        } else if let nominalMax, nominalMax > 0, curr <= 100 && nominalMax <= 100 {
                            chargeRatio = min(1, max(0, curr / nominalMax))
                        }
                    }
                }
            }
        }

        if demand.contains(.processesRequested) {
            topProcesses = ProcessSampler.shared.topProcesses(limit: 15, sortBy: .cpu, combineByApp: combineProcesses)
        }

        guard present else {
            return BatterySnapshot(present: false)
        }

        return BatterySnapshot(
            present: true,
            chargeRatio: chargeRatio,
            isCharging: isCharging,
            isPluggedIn: isPluggedIn,
            isCharged: isCharged,
            optimizedChargingEngaged: optimizedChargingEngaged,
            powerSource: powerSource,
            timeRemainingMinutes: timeRemainingMinutes,
            healthRatio: healthRatio,
            cycleCount: cycleCount,
            currentCapacityMAh: currentCapacityMAh,
            maxCapacityMAh: maxCapacityMAh,
            designCapacityMAh: designCapacityMAh,
            temperatureC: temperatureC,
            powerWatts: powerWatts,
            voltageV: voltageV,
            amperageA: amperageA,
            adapterWatts: adapterWatts,
            adapterPowerWatts: adapterPowerWatts,
            adapterVoltageV: adapterVoltageV,
            adapterCurrentMA: adapterCurrentMA,
            topProcesses: topProcesses
        )
    }

    private func readProperty(_ service: io_object_t, key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func numberValue(_ raw: Any?) -> Double? {
        if let n = raw as? NSNumber { return n.doubleValue }
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let u = raw as? UInt64 { return Double(u) }
        return nil
    }

    private func signedInt64Value(_ raw: Any?) -> Int64? {
        guard let n = raw as? NSNumber else { return nil }
        return Int64(bitPattern: n.uint64Value)
    }
}
