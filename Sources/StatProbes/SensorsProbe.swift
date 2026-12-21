import CTelemetryBridge
import Foundation
import StatCore

/// Strictly read-only sensors probe backed by cached Apple Silicon HID reads,
/// read-only SMC keys/fans, and the shared IOReport power subscription.
/// Never invokes any SMC write entrypoint.
public final class SensorsProbe: @unchecked Sendable {
    // Apple Silicon HID sensor presets (matching IOHIDEventTypes / AppleVendor pages).
    private static let pageVendor: Int32 = 0xff00
    private static let usageTemperature: Int32 = 0x0005
    private static let eventTemperature: Int32 = 15

    private static let pagePower: Int32 = 0xff08
    private static let usageCurrent: Int32 = 0x0002
    private static let usageVoltage: Int32 = 0x0003
    private static let eventPower: Int32 = 25

    private static let fallbackCPUKeys: [String] = [
        "PMU tdie1", "PMU tdie2", "PMU tcal",
        "Te05", "Te0L", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0T",
        "TC0P", "TC0E", "TC0D", "TC0F",
    ]

    private static let appleSiliconSMCCPUKeys: [(key: String, name: String)] = [
        // E-Core keys (M1–M6)
        ("Te05", "CPU E-Core 1"),
        ("Te07", "CPU E-Core 2"),
        ("Te08", "CPU E-Core 3"),
        ("Te09", "CPU E-Core 4"),
        ("Te0H", "CPU E-Core 5"),
        ("Te0L", "CPU E-Core 6"),
        ("Te0P", "CPU E-Core 7"),
        ("Te0S", "CPU E-Core 8"),
        ("Te0c", "CPU E-Core 9"),
        ("Te0h", "CPU E-Core 10"),
        ("Te0i", "CPU E-Core 11"),
        // P-Core keys (M1–M6)
        ("Tp00", "CPU P-Core 1"),
        ("Tp01", "CPU P-Core 2"),
        ("Tp04", "CPU P-Core 3"),
        ("Tp05", "CPU P-Core 4"),
        ("Tp07", "CPU P-Core 5"),
        ("Tp08", "CPU P-Core 6"),
        ("Tp09", "CPU P-Core 7"),
        ("Tp0C", "CPU P-Core 8"),
        ("Tp0D", "CPU P-Core 9"),
        ("Tp0E", "CPU P-Core 10"),
        ("Tp0G", "CPU P-Core 11"),
        ("Tp0H", "CPU P-Core 12"),
        ("Tp0I", "CPU P-Core 13"),
        ("Tp0K", "CPU P-Core 14"),
        ("Tp0L", "CPU P-Core 15"),
        ("Tp0O", "CPU P-Core 16"),
        ("Tp0P", "CPU P-Core 17"),
        ("Tp0R", "CPU P-Core 18"),
        ("Tp0S", "CPU P-Core 19"),
        ("Tp0T", "CPU P-Core 20"),
        ("Tp0U", "CPU P-Core 21"),
        ("Tp0V", "CPU P-Core 22"),
        ("Tp0X", "CPU P-Core 23"),
        ("Tp0Y", "CPU P-Core 24"),
        ("Tp0a", "CPU P-Core 25"),
        ("Tp0b", "CPU P-Core 26"),
        ("Tp0d", "CPU P-Core 27"),
        ("Tp0e", "CPU P-Core 28"),
        ("Tp0f", "CPU P-Core 29"),
        ("Tp0g", "CPU P-Core 30"),
        ("Tp0j", "CPU P-Core 31"),
        ("Tp0m", "CPU P-Core 32"),
        ("Tp0p", "CPU P-Core 33"),
        ("Tp0u", "CPU P-Core 34"),
        ("Tp0y", "CPU P-Core 35"),
    ]

    private static let fallbackSMCTempKeys: [(key: String, name: String)] = [
        ("TC0P", "CPU Proximity"),
        ("TC0E", "CPU Diode"),
        ("TC0F", "CPU Core"),
        ("TC0D", "CPU Die"),
        ("TG0P", "GPU Proximity"),
        ("TG0D", "GPU Die"),
        ("TM0P", "Memory"),
        ("TW0P", "AirPort"),
        ("TN0P", "Northbridge"),
        ("TH0P", "Storage"),
        ("TB0T", "Battery"),
        ("Ts0P", "Palm Rest"),
    ]

    private let lock = NSLock()
    private var cachedHottestSensorKey: String?
    private var cachedHottestIsSMC = false
    private var lastHottestScanTime: Double = -1000

    public init() {}

    public func sample(demand: DemandFlags, selectedSensorKey: String) -> SensorsSnapshot {
        let needsFullScan = !demand.isDisjoint(with: [
            .popoverOpen,
            .historyRecording,
            .apiSubscribed,
            .fanControlActive,
            .dashboardOpen,
        ])

        if !needsFullScan {
            return sampleSingleSensor(selectedKey: selectedSensorKey)
        }
        return sampleFull(selectedKey: selectedSensorKey)
    }

    // MARK: - Menu-Bar-Only Fast Path (Single Sensor Read)

    private func sampleSingleSensor(selectedKey: String) -> SensorsSnapshot {
        let now = stat_monotonic_seconds()
        let trimmed = selectedKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if !trimmed.isEmpty && trimmed != "Hottest CPU" {
            if let reading = readSingleTemperature(key: trimmed) {
                return SensorsSnapshot(
                    temperatures: [reading],
                    hottestCPUC: Self.isCPUTemperatureSensor(name: reading.name, key: reading.key) ? reading.value : nil,
                    sampledAtMonotonic: now,
                    selectedSensorKey: reading.key,
                    selectedSensorName: reading.name,
                    selectedSensorValue: reading.value
                )
            }
            return SensorsSnapshot(
                sampledAtMonotonic: now,
                selectedSensorKey: trimmed
            )
        }

        lock.lock()
        let cachedKey = cachedHottestSensorKey
        let cachedSMC = cachedHottestIsSMC
        let cacheFresh = (now - lastHottestScanTime) < 30.0
        lock.unlock()

        if let cachedKey, cacheFresh {
            if cachedSMC {
                if let val = readSMCDouble(key: cachedKey), Self.isValidTemp(val) {
                    let reading = SensorReading(key: cachedKey, name: cachedKey, value: val, unit: "°C")
                    return SensorsSnapshot(
                        temperatures: [reading],
                        hottestCPUC: val,
                        sampledAtMonotonic: now,
                        selectedSensorKey: reading.key,
                        selectedSensorName: reading.name,
                        selectedSensorValue: val
                    )
                }
            } else if let val = readSingleHID(page: Self.pageVendor, usage: Self.usageTemperature, eventType: Self.eventTemperature, name: cachedKey),
                      Self.isValidTemp(val) {
                let reading = SensorReading(key: cachedKey, name: cachedKey, value: val, unit: "°C")
                return SensorsSnapshot(
                    temperatures: [reading],
                    hottestCPUC: val,
                    sampledAtMonotonic: now,
                    selectedSensorKey: reading.key,
                    selectedSensorName: reading.name,
                    selectedSensorValue: val
                )
            }
        }

        // Periodically scan all CPU candidates to find the current hottest core.
        var best: (key: String, value: Double, isSMC: Bool)?
        let hidTemps = readHIDSensors(
            page: Self.pageVendor,
            usage: Self.usageTemperature,
            eventType: Self.eventTemperature,
            unit: "°C",
            filter: Self.isValidTemp
        )
        for r in hidTemps where Self.isCPUTemperatureSensor(name: r.name, key: r.key) {
            if best == nil || r.value > best!.value {
                best = (key: r.key, value: r.value, isSMC: false)
            }
        }
        if best == nil {
            var checkedSMC = Set<String>()
            for candidate in Self.fallbackCPUKeys {
                if let val = readSingleHID(page: Self.pageVendor, usage: Self.usageTemperature, eventType: Self.eventTemperature, name: candidate),
                   Self.isValidTemp(val),
                   Self.isCPUTemperatureSensor(name: candidate, key: candidate) {
                    if best == nil || val > best!.value {
                        best = (key: candidate, value: val, isSMC: false)
                    }
                    continue
                }
                if candidate.utf8.count == 4, checkedSMC.insert(candidate).inserted,
                   let val = readSMCDouble(key: candidate), Self.isValidTemp(val) {
                    if best == nil || val > best!.value {
                        best = (key: candidate, value: val, isSMC: true)
                    }
                }
            }
            for item in Self.appleSiliconSMCCPUKeys where checkedSMC.insert(item.key).inserted {
                if let val = readSMCDouble(key: item.key), Self.isValidTemp(val) {
                    if best == nil || val > best!.value {
                        best = (key: item.key, value: val, isSMC: true)
                    }
                }
            }
        }

        if let best {
            lock.lock()
            cachedHottestSensorKey = best.key
            cachedHottestIsSMC = best.isSMC
            lastHottestScanTime = now
            lock.unlock()
            let reading = SensorReading(key: best.key, name: best.key, value: best.value, unit: "°C")
            return SensorsSnapshot(
                temperatures: [reading],
                hottestCPUC: best.value,
                sampledAtMonotonic: now,
                selectedSensorKey: reading.key,
                selectedSensorName: reading.name,
                selectedSensorValue: best.value
            )
        }

        return SensorsSnapshot(sampledAtMonotonic: now)
    }

    // MARK: - Full Scan Path

    private func sampleFull(selectedKey: String) -> SensorsSnapshot {
        let now = stat_monotonic_seconds()
        var temperatures = readHIDSensors(
            page: Self.pageVendor,
            usage: Self.usageTemperature,
            eventType: Self.eventTemperature,
            unit: "°C",
            filter: Self.isValidTemp
        )

        var usedSMCForCPU = false
        if temperatures.isEmpty {
            usedSMCForCPU = true
            for item in Self.fallbackSMCTempKeys {
                if let val = readSMCDouble(key: item.key), Self.isValidTemp(val) {
                    temperatures.append(SensorReading(key: item.key, name: item.name, value: val, unit: "°C"))
                }
            }
        }

        // Supplement with Apple Silicon SMC CPU core keys when HID returns no CPU-classified sensors.
        let hasHIDCPUTemp = temperatures.contains { Self.isCPUTemperatureSensor(name: $0.name, key: $0.key) }
        if !hasHIDCPUTemp {
            var existingKeys = Set(temperatures.map(\.key))
            var addedSMC = false
            for item in Self.appleSiliconSMCCPUKeys where !existingKeys.contains(item.key) {
                if let val = readSMCDouble(key: item.key), Self.isValidTemp(val) {
                    temperatures.append(SensorReading(key: item.key, name: item.name, value: val, unit: "°C"))
                    existingKeys.insert(item.key)
                    addedSMC = true
                }
            }
            if addedSMC {
                usedSMCForCPU = true
                temperatures.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }

        let voltages = readHIDSensors(
            page: Self.pagePower,
            usage: Self.usageVoltage,
            eventType: Self.eventPower,
            unit: "V",
            filter: { $0 >= 0 && $0 < 100 }
        )

        let currents = readHIDSensors(
            page: Self.pagePower,
            usage: Self.usageCurrent,
            eventType: Self.eventPower,
            unit: "A",
            filter: { $0 >= 0 && $0 < 200 }
        )

        var powers: [SensorReading] = []
        if let report = SharedIOReport.shared.sample() {
            if let v = report.cpuPowerWatts {
                powers.append(SensorReading(key: "cpu_power", name: "CPU", value: v, unit: "W"))
            }
            if let v = report.gpuPowerWatts {
                powers.append(SensorReading(key: "gpu_power", name: "GPU", value: v, unit: "W"))
            }
            if let v = report.anePowerWatts {
                powers.append(SensorReading(key: "ane_power", name: "ANE", value: v, unit: "W"))
            }
            if let v = report.dramPowerWatts {
                powers.append(SensorReading(key: "dram_power", name: "DRAM", value: v, unit: "W"))
            }
            if let v = report.packagePowerWatts {
                powers.append(SensorReading(key: "package_power", name: "Package", value: v, unit: "W"))
            }
        }
        if let pstr = readSMCDouble(key: "PSTR"), pstr >= 0.1 && pstr <= 400.0 {
            powers.append(SensorReading(key: "PSTR", name: "System Total", value: pstr, unit: "W"))
        }
        if let pd0r = readSMCDouble(key: "PD0R"), pd0r >= 0.1 && pd0r <= 400.0 {
            powers.append(SensorReading(key: "PD0R", name: "DC In Rail Power", value: pd0r, unit: "W"))
        }
        if let pdtr = readSMCDouble(key: "PDTR"), pdtr >= 0.1 && pdtr <= 400.0 {
            powers.append(SensorReading(key: "PDTR", name: "DC In", value: pdtr, unit: "W"))
        }

        let fans = readFansReadOnly()

        var hottestEntry: SensorReading?
        for temp in temperatures where Self.isCPUTemperatureSensor(name: temp.name, key: temp.key) {
            if hottestEntry == nil || temp.value > (hottestEntry?.value ?? -1) {
                hottestEntry = temp
            }
        }

        if let hottestEntry {
            lock.lock()
            cachedHottestSensorKey = hottestEntry.key
            cachedHottestIsSMC = usedSMCForCPU && hottestEntry.key.utf8.count == 4
            lastHottestScanTime = now
            lock.unlock()
        }

        let trimmedSelected = selectedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedSelected: SensorReading?
        if !trimmedSelected.isEmpty && trimmedSelected != "Hottest CPU" {
            resolvedSelected = temperatures.first(where: { $0.key == trimmedSelected })
                ?? temperatures.first(where: { $0.name == trimmedSelected })
                ?? readSingleTemperature(key: trimmedSelected)
        } else {
            resolvedSelected = hottestEntry
        }

        return SensorsSnapshot(
            temperatures: temperatures,
            voltages: voltages,
            currents: currents,
            powers: powers,
            fans: fans,
            hottestCPUC: hottestEntry?.value,
            sampledAtMonotonic: now,
            selectedSensorKey: resolvedSelected?.key ?? (trimmedSelected.isEmpty ? nil : trimmedSelected),
            selectedSensorName: resolvedSelected?.name,
            selectedSensorValue: resolvedSelected?.value
        )
    }

    // MARK: - Low-Level Read-Only Helpers

    private func readSingleTemperature(key: String) -> SensorReading? {
        if let val = readSingleHID(page: Self.pageVendor, usage: Self.usageTemperature, eventType: Self.eventTemperature, name: key),
           Self.isValidTemp(val) {
            return SensorReading(key: key, name: key, value: val, unit: "°C")
        }
        if key.utf8.count == 4, let val = readSMCDouble(key: key), Self.isValidTemp(val) {
            return SensorReading(key: key, name: key, value: val, unit: "°C")
        }
        return nil
    }

    private func readSingleHID(page: Int32, usage: Int32, eventType: Int32, name: String) -> Double? {
        var value: Double = 0
        let ok = name.withCString { cName in
            stat_hid_read_single_sensor(page, usage, eventType, cName, &value)
        }
        guard ok, value.isFinite else { return nil }
        return value
    }

    private func readSMCDouble(key: String) -> Double? {
        var value: Double = 0
        let ok = key.withCString { cKey in
            stat_smc_read_double(cKey, &value)
        }
        guard ok, value.isFinite else { return nil }
        return value
    }

    private func readHIDSensors(
        page: Int32,
        usage: Int32,
        eventType: Int32,
        unit: String,
        filter: (Double) -> Bool
    ) -> [SensorReading] {
        let maxEntries = 256
        var buffer = Array(repeating: StatHIDSensorEntry(), count: maxEntries)
        let count = buffer.withUnsafeMutableBufferPointer { ptr -> Int in
            guard let base = ptr.baseAddress else { return 0 }
            return Int(stat_hid_read_sensors(page, usage, eventType, base, Int32(maxEntries)))
        }
        guard count > 0 else { return [] }

        var result: [SensorReading] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let entry = buffer[i]
            guard entry.value.isFinite, filter(entry.value) else { continue }
            let name = Self.stringFromTuple(entry.name)
            guard !name.isEmpty else { continue }
            result.append(SensorReading(key: name, name: name, value: entry.value, unit: unit))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func readFansReadOnly() -> [FanReading] {
        let maxFans = 8
        var buffer = Array(repeating: StatFanInfo(), count: maxFans)
        let count = buffer.withUnsafeMutableBufferPointer { ptr -> Int in
            guard let base = ptr.baseAddress else { return 0 }
            return Int(stat_smc_read_fans(base, Int32(maxFans)))
        }
        guard count > 0 else { return [] }

        var fans: [FanReading] = []
        fans.reserveCapacity(count)
        for i in 0..<count {
            let raw = buffer[i]
            let name = Self.stringFromTuple(raw.name)
            fans.append(FanReading(
                id: Int(raw.id),
                name: name.isEmpty ? "Fan \(raw.id + 1)" : name,
                rpm: max(0, raw.rpm),
                minRPM: max(0, raw.minRPM),
                maxRPM: max(0, raw.maxRPM),
                mode: Int(raw.mode)
            ))
        }
        return fans
    }

    private static func isValidTemp(_ value: Double) -> Bool {
        value > 0 && value < 150
    }

    internal static func isCPUTemperatureSensor(name: String, key: String = "") -> Bool {
        let lowerName = name.lowercased()
        let lowerKey = key.lowercased()
        let combined = lowerName + " " + lowerKey

        let exclusions = [
            "gpu", "tdev", "pmu2", "nand", "battery", "airport", "memory",
            "palm", "storage", "ssd", "drive", "charger", "adapter",
            "display", "camera", "ambient", "skin",
        ]
        if exclusions.contains(where: { combined.contains($0) }) {
            return false
        }

        let cpuFamilies = [
            "pacc mtr temp",
            "eacc mtr temp",
            "macc mtr temp",
            "sacc mtr temp",
            "pmu tdie",
            "cpu",
            "ecpu",
            "pcpu",
            "mcpu",
            "scpu",
            "pcore",
            "ecore",
            "mcore",
            "score",
        ]
        if cpuFamilies.contains(where: { combined.contains($0) }) {
            return true
        }

        let smcPrefixes = ["tc0", "tc1", "tp0", "tp1", "te0", "te1"]
        for candidate in [lowerKey, lowerName] where !candidate.isEmpty {
            if candidate.count == 4 && smcPrefixes.contains(where: { candidate.hasPrefix($0) }) {
                return true
            }
        }
        return false
    }

    private static func stringFromTuple<T>(_ tuple: T) -> String {
        withUnsafePointer(to: tuple) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cStr in
                String(cString: cStr)
            }
        }
    }
}
