import Foundation
import StatCore

/// Encodes a `TelemetrySnapshot` as an OpenTelemetry OTLP/HTTP JSON
/// `ExportMetricsServiceRequest` payload.
public enum OTLPExporter {
    private struct ExportMetricsServiceRequest: Encodable {
        let resourceMetrics: [ResourceMetrics]
    }

    private struct ResourceMetrics: Encodable {
        let resource: Resource
        let scopeMetrics: [ScopeMetrics]
    }

    private struct Resource: Encodable {
        let attributes: [KeyValue]
    }

    private struct ScopeMetrics: Encodable {
        let scope: InstrumentationScope
        let metrics: [Metric]
    }

    private struct InstrumentationScope: Encodable {
        let name: String
        let version: String
    }

    private struct Metric: Encodable {
        let name: String
        let description: String
        let unit: String
        let gauge: Gauge?
        let sum: Sum?
    }

    private struct Gauge: Encodable {
        let dataPoints: [NumberDataPoint]
    }

    private struct Sum: Encodable {
        let dataPoints: [NumberDataPoint]
        /// OTLP AGGREGATION_TEMPORALITY_CUMULATIVE = 2.
        let aggregationTemporality: Int
        let isMonotonic: Bool
    }

    private struct NumberDataPoint: Encodable {
        let attributes: [KeyValue]?
        let timeUnixNano: String
        let asDouble: Double?
        let asInt: String?
    }

    private struct KeyValue: Encodable {
        let key: String
        let value: AnyValue
    }

    private struct AnyValue: Encodable {
        let stringValue: String
    }

    private struct Builder {
        let timeUnixNano: String
        var metrics: [Metric] = []

        mutating func addGauge(
            name: String,
            description: String,
            unit: String,
            points: [(attributes: [(String, String)], value: Double)]
        ) {
            let valid = points.compactMap { pt -> NumberDataPoint? in
                guard pt.value.isFinite else { return nil }
                return NumberDataPoint(
                    attributes: encodeAttributes(pt.attributes),
                    timeUnixNano: timeUnixNano,
                    asDouble: pt.value,
                    asInt: nil
                )
            }
            guard !valid.isEmpty else { return }
            metrics.append(Metric(name: name, description: description, unit: unit, gauge: Gauge(dataPoints: valid), sum: nil))
        }

        mutating func addGaugeInt(
            name: String,
            description: String,
            unit: String,
            points: [(attributes: [(String, String)], value: Int64)]
        ) {
            let dataPoints = points.map { pt in
                NumberDataPoint(
                    attributes: encodeAttributes(pt.attributes),
                    timeUnixNano: timeUnixNano,
                    asDouble: nil,
                    asInt: String(pt.value)
                )
            }
            guard !dataPoints.isEmpty else { return }
            metrics.append(Metric(name: name, description: description, unit: unit, gauge: Gauge(dataPoints: dataPoints), sum: nil))
        }

        mutating func addGaugeUInt(
            name: String,
            description: String,
            unit: String,
            points: [(attributes: [(String, String)], value: UInt64)]
        ) {
            let dataPoints = points.map { pt in
                NumberDataPoint(
                    attributes: encodeAttributes(pt.attributes),
                    timeUnixNano: timeUnixNano,
                    asDouble: nil,
                    asInt: String(pt.value)
                )
            }
            guard !dataPoints.isEmpty else { return }
            metrics.append(Metric(name: name, description: description, unit: unit, gauge: Gauge(dataPoints: dataPoints), sum: nil))
        }

        mutating func addCumulativeSumUInt(
            name: String,
            description: String,
            unit: String,
            points: [(attributes: [(String, String)], value: UInt64)]
        ) {
            let dataPoints = points.map { pt in
                NumberDataPoint(
                    attributes: encodeAttributes(pt.attributes),
                    timeUnixNano: timeUnixNano,
                    asDouble: nil,
                    asInt: String(pt.value)
                )
            }
            guard !dataPoints.isEmpty else { return }
            metrics.append(
                Metric(
                    name: name,
                    description: description,
                    unit: unit,
                    gauge: nil,
                    sum: Sum(dataPoints: dataPoints, aggregationTemporality: 2, isMonotonic: true)
                )
            )
        }

        private func encodeAttributes(_ pairs: [(String, String)]) -> [KeyValue]? {
            guard !pairs.isEmpty else { return nil }
            return pairs.map { KeyValue(key: $0.0, value: AnyValue(stringValue: $0.1)) }
        }
    }

    public static func encodeMetricsJSON(snapshot: TelemetrySnapshot) -> Data {
        var b = Builder(timeUnixNano: formatUnixNano(snapshot.timestamp))

        if let cpu = snapshot.cpu {
            encodeCPU(cpu, into: &b)
        }
        if let gpu = snapshot.gpu {
            encodeGPU(gpu, into: &b)
        }
        if let ram = snapshot.ram {
            encodeRAM(ram, into: &b)
        }
        if let disk = snapshot.disk {
            encodeDisk(disk, into: &b)
        }
        if let net = snapshot.net {
            encodeNet(net, into: &b)
        }
        if let battery = snapshot.battery {
            encodeBattery(battery, into: &b)
        }
        if let sensors = snapshot.sensors {
            encodeSensors(sensors, into: &b)
        }
        if let clock = snapshot.clock {
            encodeClock(clock, into: &b)
        }
        if let bluetooth = snapshot.bluetooth {
            encodeBluetooth(bluetooth, into: &b)
        }

        let request = ExportMetricsServiceRequest(
            resourceMetrics: [
                ResourceMetrics(
                    resource: Resource(attributes: [
                        KeyValue(key: "host.name", value: AnyValue(stringValue: snapshot.hostname)),
                        KeyValue(key: "host.arch", value: AnyValue(stringValue: snapshot.architecture)),
                        KeyValue(key: "host.model", value: AnyValue(stringValue: snapshot.macModel)),
                        KeyValue(key: "os.type", value: AnyValue(stringValue: "darwin")),
                        KeyValue(key: "os.version", value: AnyValue(stringValue: snapshot.osVersion)),
                        KeyValue(key: "service.name", value: AnyValue(stringValue: "StatNext")),
                    ]),
                    scopeMetrics: [
                        ScopeMetrics(
                            scope: InstrumentationScope(name: "StatNext", version: "1.0.0"),
                            metrics: b.metrics
                        ),
                    ]
                ),
            ]
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(request)) ?? Data("{\"resourceMetrics\":[]}".utf8)
    }

    // MARK: - Module Encoders

    private static func encodeCPU(_ cpu: CPUSnapshot, into b: inout Builder) {
        b.addGauge(name: "stat.cpu.usage.ratio", description: "CPU utilization ratio by mode (0..1).", unit: "1", points: [
            ([("mode", "total")], cpu.totalRatio),
            ([("mode", "user")], cpu.userRatio),
            ([("mode", "system")], cpu.systemRatio),
            ([("mode", "idle")], cpu.idleRatio),
        ])
        if !cpu.perCore.isEmpty {
            b.addGauge(
                name: "stat.cpu.core.usage.ratio",
                description: "Per-core CPU utilization ratio (0..1).",
                unit: "1",
                points: cpu.perCore.enumerated().map { ([("core", String($0.offset))], Double($0.element)) }
            )
        }
        if let eCore = cpu.eCoreAverage {
            b.addGauge(name: "stat.cpu.ecore.usage.ratio", description: "Efficiency-core average utilization ratio.", unit: "1", points: [([], eCore)])
        }
        if let pCore = cpu.pCoreAverage {
            b.addGauge(name: "stat.cpu.pcore.usage.ratio", description: "Performance-core average utilization ratio.", unit: "1", points: [([], pCore)])
        }
        if !cpu.clusters.isEmpty {
            b.addGauge(
                name: "stat.cpu.cluster.usage.ratio",
                description: "Average CPU utilization ratio per core cluster.",
                unit: "1",
                points: cpu.clusters.map { ([("cluster", $0.shortLabel.lowercased()), ("name", $0.name)], $0.averageRatio) }
            )
        }
        b.addGauge(name: "stat.cpu.load.average", description: "System load average.", unit: "1", points: [
            ([("period", "1m")], cpu.load1),
            ([("period", "5m")], cpu.load5),
            ([("period", "15m")], cpu.load15),
        ])
        if let freqMHz = cpu.frequencyMHz {
            b.addGauge(name: "stat.cpu.frequency", description: "CPU frequency in hertz.", unit: "Hz", points: [([], freqMHz * 1_000_000)])
        }
        if let power = cpu.powerWatts {
            b.addGauge(name: "stat.cpu.power", description: "CPU package power in watts.", unit: "W", points: [([], power)])
        }
        b.addGauge(name: "stat.cpu.uptime", description: "System uptime in seconds.", unit: "s", points: [([], cpu.uptimeSeconds)])
        b.addGaugeInt(name: "stat.cpu.cores", description: "Logical CPU core count.", unit: "1", points: [([], Int64(cpu.coreCount))])

        if !cpu.topProcesses.isEmpty {
            b.addGauge(
                name: "stat.process.cpu.percent",
                description: "Top process CPU usage percentage.",
                unit: "%",
                points: cpu.topProcesses.map { ([("pid", String($0.pid)), ("name", $0.name)], $0.cpuPercent) }
            )
            b.addGaugeUInt(
                name: "stat.process.memory.bytes",
                description: "Top process resident memory in bytes.",
                unit: "By",
                points: cpu.topProcesses.map { ([("pid", String($0.pid)), ("name", $0.name)], $0.memoryBytes) }
            )
        }
    }

    private static func encodeGPU(_ gpu: GPUSnapshot, into b: inout Builder) {
        let attrs = [("gpu", gpu.name)]
        b.addGauge(name: "stat.gpu.utilization.ratio", description: "Overall GPU utilization ratio (0..1).", unit: "1", points: [(attrs, gpu.utilizationRatio)])
        b.addGauge(name: "stat.gpu.render.ratio", description: "GPU renderer utilization ratio (0..1).", unit: "1", points: [(attrs, gpu.renderRatio)])
        b.addGauge(name: "stat.gpu.tiler.ratio", description: "GPU tiler utilization ratio (0..1).", unit: "1", points: [(attrs, gpu.tilerRatio)])
        b.addGaugeUInt(name: "stat.gpu.memory.used", description: "GPU memory used in bytes.", unit: "By", points: [(attrs, gpu.memoryUsedBytes)])
        b.addGaugeUInt(name: "stat.gpu.memory.total", description: "GPU memory total in bytes.", unit: "By", points: [(attrs, gpu.memoryTotalBytes)])
        if let temp = gpu.temperatureC {
            b.addGauge(name: "stat.gpu.temperature", description: "GPU temperature in degrees Celsius.", unit: "Cel", points: [(attrs, temp)])
        }
        if let freqMHz = gpu.frequencyMHz {
            b.addGauge(name: "stat.gpu.frequency", description: "GPU clock frequency in hertz.", unit: "Hz", points: [(attrs, freqMHz * 1_000_000)])
        }
        if let power = gpu.powerWatts {
            b.addGauge(name: "stat.gpu.power", description: "GPU power in watts.", unit: "W", points: [(attrs, power)])
        }
        if let ane = gpu.anePowerWatts {
            b.addGauge(name: "stat.gpu.ane.power", description: "Apple Neural Engine power in watts.", unit: "W", points: [(attrs, ane)])
        }
    }

    private static func encodeRAM(_ ram: RAMSnapshot, into b: inout Builder) {
        b.addGaugeUInt(name: "stat.ram.used", description: "Used physical memory in bytes.", unit: "By", points: [([], ram.usedBytes)])
        b.addGauge(name: "stat.ram.used.ratio", description: "Used physical memory ratio (0..1).", unit: "1", points: [([], ram.usedRatio)])
        b.addGaugeUInt(name: "stat.ram.active", description: "Active memory in bytes.", unit: "By", points: [([], ram.activeBytes)])
        b.addGaugeUInt(name: "stat.ram.wired", description: "Wired kernel memory in bytes.", unit: "By", points: [([], ram.wiredBytes)])
        b.addGaugeUInt(name: "stat.ram.compressed", description: "Compressed memory in bytes.", unit: "By", points: [([], ram.compressedBytes)])
        b.addGaugeUInt(name: "stat.ram.free", description: "Free memory in bytes.", unit: "By", points: [([], ram.freeBytes)])
        b.addGaugeUInt(name: "stat.ram.total", description: "Total physical memory in bytes.", unit: "By", points: [([], ram.totalBytes)])
        b.addGaugeUInt(name: "stat.ram.app", description: "Application memory in bytes.", unit: "By", points: [([], ram.appBytes)])
        b.addGaugeUInt(name: "stat.ram.cache", description: "Cached file memory in bytes.", unit: "By", points: [([], ram.cacheBytes)])
        b.addGaugeUInt(name: "stat.ram.swap.used", description: "Used swap memory in bytes.", unit: "By", points: [([], ram.swapUsedBytes)])
        b.addGaugeUInt(name: "stat.ram.swap.total", description: "Total swap memory in bytes.", unit: "By", points: [([], ram.swapTotalBytes)])

        let pressure: Int64
        switch ram.pressureLevel {
        case .normal: pressure = 0
        case .warn: pressure = 1
        case .critical: pressure = 2
        }
        b.addGaugeInt(name: "stat.ram.pressure.level", description: "Memory pressure level (0=normal, 1=warn, 2=critical).", unit: "1", points: [([], pressure)])
    }

    private static func encodeDisk(_ disk: DiskSnapshot, into b: inout Builder) {
        b.addGauge(name: "stat.disk.read.rate", description: "Disk read throughput in bytes per second.", unit: "By/s", points: [([], disk.readBytesPerSec)])
        b.addGauge(name: "stat.disk.write.rate", description: "Disk write throughput in bytes per second.", unit: "By/s", points: [([], disk.writeBytesPerSec)])

        if !disk.volumes.isEmpty {
            func volAttrs(_ vol: VolumeMetrics) -> [(String, String)] {
                [
                    ("id", vol.id),
                    ("name", vol.name),
                    ("mount", vol.mountPoint),
                    ("external", vol.isExternal ? "true" : "false"),
                ]
            }
            b.addGaugeUInt(name: "stat.disk.volume.total", description: "Volume total capacity in bytes.", unit: "By", points: disk.volumes.map { (volAttrs($0), $0.totalBytes) })
            b.addGaugeUInt(name: "stat.disk.volume.free", description: "Volume free capacity in bytes.", unit: "By", points: disk.volumes.map { (volAttrs($0), $0.freeBytes) })
            b.addGaugeUInt(name: "stat.disk.volume.used", description: "Volume used capacity in bytes.", unit: "By", points: disk.volumes.map { (volAttrs($0), $0.usedBytes) })
            b.addGauge(name: "stat.disk.volume.used.ratio", description: "Volume used capacity ratio (0..1).", unit: "1", points: disk.volumes.map { (volAttrs($0), $0.usedRatio) })
            let smartVolPoints = disk.volumes.compactMap { vol -> ([(String, String)], Double)? in
                guard let temp = vol.smartTemperatureC else { return nil }
                return (volAttrs(vol), temp)
            }
            b.addGauge(name: "stat.disk.volume.smart.temperature", description: "Volume SMART temperature in degrees Celsius.", unit: "Cel", points: smartVolPoints)
        }

        if !disk.smartTemperatures.isEmpty {
            let smartPoints = disk.smartTemperatures.keys.sorted().compactMap { dev -> ([(String, String)], Double)? in
                guard let temp = disk.smartTemperatures[dev] else { return nil }
                return ([("device", dev)], temp)
            }
            b.addGauge(name: "stat.disk.smart.temperature", description: "Disk SMART temperature in degrees Celsius.", unit: "Cel", points: smartPoints)
        }
    }

    private static func encodeNet(_ net: NetSnapshot, into b: inout Builder) {
        let ifaceAttrs = [("interface", net.interfaceName)]
        let infoAttrs = [
            ("interface", net.interfaceName),
            ("display_name", net.displayName),
            ("wifi", net.isWiFi ? "true" : "false"),
        ]
        b.addGaugeInt(name: "stat.net.up", description: "Network interface up state (1=up, 0=down).", unit: "1", points: [(infoAttrs, net.isUp ? 1 : 0)])
        b.addGaugeInt(name: "stat.net.vpn.active", description: "VPN active state (1=active, 0=inactive).", unit: "1", points: [(ifaceAttrs, net.vpnActive ? 1 : 0)])
        b.addGauge(name: "stat.net.rx.rate", description: "Network receive throughput in bytes per second.", unit: "By/s", points: [(ifaceAttrs, net.rxBytesPerSec)])
        b.addGauge(name: "stat.net.tx.rate", description: "Network transmit throughput in bytes per second.", unit: "By/s", points: [(ifaceAttrs, net.txBytesPerSec)])
        b.addCumulativeSumUInt(name: "stat.net.rx.bytes", description: "Cumulative received network bytes.", unit: "By", points: [(ifaceAttrs, net.totalRxBytes)])
        b.addCumulativeSumUInt(name: "stat.net.tx.bytes", description: "Cumulative transmitted network bytes.", unit: "By", points: [(ifaceAttrs, net.totalTxBytes)])
        if let speedMbps = net.linkSpeedMbps {
            b.addGauge(name: "stat.net.link.speed", description: "Network link speed in bytes per second.", unit: "By/s", points: [(ifaceAttrs, speedMbps * 125_000)])
        }
    }

    private static func encodeBattery(_ battery: BatterySnapshot, into b: inout Builder) {
        b.addGaugeInt(name: "stat.battery.present", description: "Battery presence (1=present, 0=absent).", unit: "1", points: [([], battery.present ? 1 : 0)])
        guard battery.present else { return }

        b.addGauge(name: "stat.battery.charge.ratio", description: "Battery charge ratio (0..1).", unit: "1", points: [([], battery.chargeRatio)])
        b.addGaugeInt(name: "stat.battery.charging", description: "Battery charging state (1=yes, 0=no).", unit: "1", points: [([], battery.isCharging ? 1 : 0)])
        b.addGaugeInt(name: "stat.battery.plugged_in", description: "External power connected (1=yes, 0=no).", unit: "1", points: [([], battery.isPluggedIn ? 1 : 0)])

        if let minutes = battery.timeRemainingMinutes {
            b.addGaugeInt(name: "stat.battery.time_remaining", description: "Estimated time remaining in seconds.", unit: "s", points: [([], Int64(max(0, minutes) * 60))])
        }
        if let health = battery.healthRatio {
            b.addGauge(name: "stat.battery.health.ratio", description: "Battery health ratio (0..1).", unit: "1", points: [([], health)])
        }
        if let cycles = battery.cycleCount {
            b.addGaugeInt(name: "stat.battery.cycle_count", description: "Battery cycle count.", unit: "1", points: [([], Int64(cycles))])
        }
        if let temp = battery.temperatureC {
            b.addGauge(name: "stat.battery.temperature", description: "Battery temperature in degrees Celsius.", unit: "Cel", points: [([], temp)])
        }
        if let power = battery.powerWatts {
            b.addGauge(name: "stat.battery.power", description: "Battery power in watts.", unit: "W", points: [([], power)])
        }
        if let voltage = battery.voltageV {
            b.addGauge(name: "stat.battery.voltage", description: "Battery voltage in volts.", unit: "V", points: [([], voltage)])
        }
        if let amperage = battery.amperageA {
            b.addGauge(name: "stat.battery.current", description: "Battery current in amperes.", unit: "A", points: [([], amperage)])
        }
        if let adapterWatts = battery.adapterWatts {
            b.addGaugeInt(name: "stat.battery.adapter.power", description: "Connected adapter rated power in watts.", unit: "W", points: [([], Int64(adapterWatts))])
        }
    }

    private static func encodeSensors(_ sensors: SensorsSnapshot, into b: inout Builder) {
        if let hottest = sensors.hottestCPUC {
            b.addGauge(name: "stat.sensors.hottest_cpu.temperature", description: "Hottest CPU sensor temperature in degrees Celsius.", unit: "Cel", points: [([], hottest)])
        }
        if !sensors.temperatures.isEmpty {
            b.addGauge(
                name: "stat.sensor.temperature",
                description: "Temperature sensor reading in degrees Celsius.",
                unit: "Cel",
                points: sensors.temperatures.map { ([("key", $0.key), ("name", $0.name)], $0.value) }
            )
        }
        if !sensors.voltages.isEmpty {
            b.addGauge(
                name: "stat.sensor.voltage",
                description: "Voltage sensor reading in volts.",
                unit: "V",
                points: sensors.voltages.map { ([("key", $0.key), ("name", $0.name)], $0.value) }
            )
        }
        if !sensors.currents.isEmpty {
            b.addGauge(
                name: "stat.sensor.current",
                description: "Current sensor reading in amperes.",
                unit: "A",
                points: sensors.currents.map { ([("key", $0.key), ("name", $0.name)], $0.value) }
            )
        }
        if !sensors.powers.isEmpty {
            b.addGauge(
                name: "stat.sensor.power",
                description: "Power sensor reading in watts.",
                unit: "W",
                points: sensors.powers.map { ([("key", $0.key), ("name", $0.name)], $0.value) }
            )
        }
        if !sensors.fans.isEmpty {
            b.addGauge(
                name: "stat.fan.speed",
                description: "Current fan speed in RPM.",
                unit: "{rpm}",
                points: sensors.fans.map { fan in
                    let mode: String
                    switch fan.mode {
                    case 0: mode = "auto"
                    case 1: mode = "forced"
                    default: mode = "unknown"
                    }
                    return ([("id", String(fan.id)), ("name", fan.name), ("mode", mode)], fan.rpm)
                }
            )
            b.addGauge(
                name: "stat.fan.min_speed",
                description: "Minimum rated fan speed in RPM.",
                unit: "{rpm}",
                points: sensors.fans.map { ([("id", String($0.id)), ("name", $0.name)], $0.minRPM) }
            )
            b.addGauge(
                name: "stat.fan.max_speed",
                description: "Maximum rated fan speed in RPM.",
                unit: "{rpm}",
                points: sensors.fans.map { ([("id", String($0.id)), ("name", $0.name)], $0.maxRPM) }
            )
        }
    }

    private static func encodeClock(_ clock: ClockSnapshot, into b: inout Builder) {
        b.addGauge(name: "stat.clock.timestamp", description: "Clock module Unix timestamp in seconds.", unit: "s", points: [([], clock.timestamp)])
        b.addGaugeInt(name: "stat.clock.count", description: "Number of configured world clocks.", unit: "1", points: [([], Int64(clock.clocks.count))])
        if !clock.clocks.isEmpty {
            b.addGaugeInt(
                name: "stat.clock.utc_offset",
                description: "World clock UTC offset in seconds.",
                unit: "s",
                points: clock.clocks.map { ([("id", $0.id), ("label", $0.label), ("timezone", $0.timeZoneIdentifier)], Int64($0.utcOffsetSeconds)) }
            )
        }
    }

    private static func encodeBluetooth(_ bluetooth: BluetoothSnapshot, into b: inout Builder) {
        let connected = bluetooth.devices.reduce(Int64(0)) { $0 + ($1.isConnected ? 1 : 0) }
        b.addGaugeInt(name: "stat.bluetooth.devices.connected", description: "Number of connected Bluetooth devices.", unit: "1", points: [([], connected)])
        if !bluetooth.devices.isEmpty {
            b.addGaugeInt(
                name: "stat.bluetooth.device.connected",
                description: "Bluetooth device connection state (1=connected, 0=disconnected).",
                unit: "1",
                points: bluetooth.devices.map { ([("address", $0.address), ("name", $0.name)], $0.isConnected ? 1 : 0) }
            )
            let batteryPoints = bluetooth.devices.compactMap { dev -> ([(String, String)], Int64)? in
                guard let pct = dev.batteryPercent else { return nil }
                return ([("address", dev.address), ("name", dev.name)], Int64(pct))
            }
            b.addGaugeInt(name: "stat.bluetooth.device.battery.percent", description: "Bluetooth device battery percentage (0..100).", unit: "%", points: batteryPoints)
        }
    }

    private static func formatUnixNano(_ timestamp: TimeInterval) -> String {
        guard timestamp.isFinite, timestamp > 0 else { return "0" }
        let whole = floor(timestamp)
        let frac = timestamp - whole
        var seconds = UInt64(whole)
        var nanos = UInt64((frac * 1_000_000_000.0).rounded())
        if nanos >= 1_000_000_000 {
            seconds &+= 1
            nanos -= 1_000_000_000
        }
        let total = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        if total.overflow { return "0" }
        let sum = total.partialValue.addingReportingOverflow(nanos)
        return sum.overflow ? "0" : String(sum.partialValue)
    }
}
