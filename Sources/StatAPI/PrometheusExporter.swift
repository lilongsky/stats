import Foundation
import StatCore

/// Renders a `TelemetrySnapshot` in Prometheus text exposition format (0.0.4)
/// or OpenMetrics 1.0 format when `openMetrics == true`.
public enum PrometheusExporter {
    private enum MetricType: String {
        case gauge
        case counter
        case info
    }

    private struct Sample {
        let name: String
        let labels: [(String, String)]
        let value: String
    }

    private struct Family {
        let name: String
        let help: String
        let type: MetricType
        let unit: String?
        var samples: [Sample] = []
    }

    private struct Builder {
        let openMetrics: Bool
        private var families: [Family] = []
        private var indexByName: [String: Int] = [:]

        init(openMetrics: Bool) {
            self.openMetrics = openMetrics
        }

        mutating func add(
            family name: String,
            sampleName: String? = nil,
            help: String,
            type: MetricType = .gauge,
            unit: String? = nil,
            labels: [(String, String)] = [],
            value: Double
        ) {
            guard value.isFinite else { return }
            addRaw(
                family: name,
                sampleName: sampleName ?? name,
                help: help,
                type: type,
                unit: unit,
                labels: labels,
                value: formatDouble(value)
            )
        }

        mutating func add(
            family name: String,
            sampleName: String? = nil,
            help: String,
            type: MetricType = .gauge,
            unit: String? = nil,
            labels: [(String, String)] = [],
            value: UInt64
        ) {
            addRaw(
                family: name,
                sampleName: sampleName ?? name,
                help: help,
                type: type,
                unit: unit,
                labels: labels,
                value: String(value)
            )
        }

        mutating func add(
            family name: String,
            sampleName: String? = nil,
            help: String,
            type: MetricType = .gauge,
            unit: String? = nil,
            labels: [(String, String)] = [],
            value: Int
        ) {
            addRaw(
                family: name,
                sampleName: sampleName ?? name,
                help: help,
                type: type,
                unit: unit,
                labels: labels,
                value: String(value)
            )
        }

        private mutating func addRaw(
            family name: String,
            sampleName: String,
            help: String,
            type: MetricType,
            unit: String?,
            labels: [(String, String)],
            value: String
        ) {
            let sample = Sample(name: sampleName, labels: labels, value: value)
            if let idx = indexByName[name] {
                families[idx].samples.append(sample)
            } else {
                indexByName[name] = families.count
                families.append(Family(name: name, help: help, type: type, unit: unit, samples: [sample]))
            }
        }

        mutating func addCounter(
            baseName: String,
            help: String,
            unit: String? = nil,
            labels: [(String, String)] = [],
            value: UInt64
        ) {
            let familyName = openMetrics ? baseName : "\(baseName)_total"
            let sampleName = "\(baseName)_total"
            add(family: familyName, sampleName: sampleName, help: help, type: .counter, unit: unit, labels: labels, value: value)
        }

        func build() -> String {
            var lines: [String] = []
            lines.reserveCapacity(families.count * 4)

            for family in families where !family.samples.isEmpty {
                lines.append("# HELP \(family.name) \(escapeHelp(family.help))")
                let emittedType: MetricType = (family.type == .info && !openMetrics) ? .gauge : family.type
                lines.append("# TYPE \(family.name) \(emittedType.rawValue)")
                if openMetrics, let unit = family.unit, family.name.hasSuffix("_\(unit)") {
                    lines.append("# UNIT \(family.name) \(unit)")
                }
                for sample in family.samples {
                    if sample.labels.isEmpty {
                        lines.append("\(sample.name) \(sample.value)")
                    } else {
                        let renderedLabels = sample.labels
                            .map { "\($0.0)=\"\(escapeLabel($0.1))\"" }
                            .joined(separator: ",")
                        lines.append("\(sample.name){\(renderedLabels)} \(sample.value)")
                    }
                }
            }

            if openMetrics {
                lines.append("# EOF")
            }

            return lines.joined(separator: "\n") + "\n"
        }
    }

    public static func render(snapshot: TelemetrySnapshot, openMetrics: Bool = false) -> String {
        var b = Builder(openMetrics: openMetrics)

        // Machine metadata info metric
        b.add(
            family: openMetrics ? "stat_host" : "stat_host_info",
            sampleName: "stat_host_info",
            help: "Static host metadata for StatNext.",
            type: .info,
            labels: [
                ("hostname", snapshot.hostname),
                ("model", snapshot.macModel),
                ("os", snapshot.osVersion),
                ("arch", snapshot.architecture),
            ],
            value: 1
        )
        b.add(
            family: "stat_snapshot_timestamp_seconds",
            help: "Unix timestamp in seconds when the telemetry snapshot was recorded.",
            unit: "seconds",
            value: snapshot.timestamp
        )

        if let cpu = snapshot.cpu {
            renderCPU(cpu, into: &b)
        }
        if let gpu = snapshot.gpu {
            renderGPU(gpu, into: &b)
        }
        if let ram = snapshot.ram {
            renderRAM(ram, into: &b)
        }
        if let disk = snapshot.disk {
            renderDisk(disk, into: &b)
        }
        if let net = snapshot.net {
            renderNet(net, into: &b)
        }
        if let battery = snapshot.battery {
            renderBattery(battery, into: &b)
        }
        if let sensors = snapshot.sensors {
            renderSensors(sensors, into: &b)
        }
        if let clock = snapshot.clock {
            renderClock(clock, into: &b)
        }
        if let bluetooth = snapshot.bluetooth {
            renderBluetooth(bluetooth, into: &b)
        }

        return b.build()
    }

    // MARK: - Module Renderers

    private static func renderCPU(_ cpu: CPUSnapshot, into b: inout Builder) {
        b.add(family: "stat_cpu_usage_ratio", help: "CPU utilization ratio by mode (0..1).", unit: "ratio", labels: [("mode", "total")], value: cpu.totalRatio)
        b.add(family: "stat_cpu_usage_ratio", help: "CPU utilization ratio by mode (0..1).", unit: "ratio", labels: [("mode", "user")], value: cpu.userRatio)
        b.add(family: "stat_cpu_usage_ratio", help: "CPU utilization ratio by mode (0..1).", unit: "ratio", labels: [("mode", "system")], value: cpu.systemRatio)
        b.add(family: "stat_cpu_usage_ratio", help: "CPU utilization ratio by mode (0..1).", unit: "ratio", labels: [("mode", "idle")], value: cpu.idleRatio)

        for (idx, value) in cpu.perCore.enumerated() {
            b.add(
                family: "stat_cpu_core_usage_ratio",
                help: "Per-core CPU utilization ratio (0..1).",
                unit: "ratio",
                labels: [("core", String(idx))],
                value: Double(value)
            )
        }

        if let eCore = cpu.eCoreAverage {
            b.add(family: "stat_cpu_ecore_usage_ratio", help: "Average efficiency-core CPU utilization ratio (0..1).", unit: "ratio", value: eCore)
        }
        if let pCore = cpu.pCoreAverage {
            b.add(family: "stat_cpu_pcore_usage_ratio", help: "Average performance-core CPU utilization ratio (0..1).", unit: "ratio", value: pCore)
        }
        for cluster in cpu.clusters {
            b.add(
                family: "stat_cpu_cluster_usage_ratio",
                help: "Average CPU utilization ratio per core cluster (0..1).",
                unit: "ratio",
                labels: [("cluster", cluster.shortLabel.lowercased()), ("name", cluster.name)],
                value: cluster.averageRatio
            )
        }

        b.add(family: "stat_cpu_load_average", help: "System load average.", labels: [("period", "1m")], value: cpu.load1)
        b.add(family: "stat_cpu_load_average", help: "System load average.", labels: [("period", "5m")], value: cpu.load5)
        b.add(family: "stat_cpu_load_average", help: "System load average.", labels: [("period", "15m")], value: cpu.load15)

        if let freqMHz = cpu.frequencyMHz {
            b.add(family: "stat_cpu_frequency_hertz", help: "CPU clock frequency in hertz.", unit: "hertz", value: freqMHz * 1_000_000)
        }
        if let power = cpu.powerWatts {
            b.add(family: "stat_cpu_power_watts", help: "CPU package power consumption in watts.", unit: "watts", value: power)
        }

        b.add(family: "stat_cpu_uptime_seconds", help: "System uptime in seconds.", unit: "seconds", value: cpu.uptimeSeconds)
        b.add(family: "stat_cpu_cores", help: "Number of logical CPU cores.", value: cpu.coreCount)

        for proc in cpu.topProcesses {
            let labels = [("pid", String(proc.pid)), ("name", proc.name)]
            b.add(family: "stat_process_cpu_percent", help: "Process CPU usage percentage.", unit: "percent", labels: labels, value: proc.cpuPercent)
            b.add(family: "stat_process_memory_bytes", help: "Process resident memory usage in bytes.", unit: "bytes", labels: labels, value: proc.memoryBytes)
        }
    }

    private static func renderGPU(_ gpu: GPUSnapshot, into b: inout Builder) {
        let labels = [("gpu", gpu.name)]
        b.add(family: "stat_gpu_utilization_ratio", help: "Overall GPU utilization ratio (0..1).", unit: "ratio", labels: labels, value: gpu.utilizationRatio)
        b.add(family: "stat_gpu_render_ratio", help: "GPU renderer utilization ratio (0..1).", unit: "ratio", labels: labels, value: gpu.renderRatio)
        b.add(family: "stat_gpu_tiler_ratio", help: "GPU tiler utilization ratio (0..1).", unit: "ratio", labels: labels, value: gpu.tilerRatio)
        b.add(family: "stat_gpu_memory_used_bytes", help: "GPU memory currently in use in bytes.", unit: "bytes", labels: labels, value: gpu.memoryUsedBytes)
        b.add(family: "stat_gpu_memory_total_bytes", help: "Total GPU memory capacity in bytes.", unit: "bytes", labels: labels, value: gpu.memoryTotalBytes)

        if let temp = gpu.temperatureC {
            b.add(family: "stat_gpu_temperature_celsius", help: "GPU temperature in degrees Celsius.", unit: "celsius", labels: labels, value: temp)
        }
        if let freqMHz = gpu.frequencyMHz {
            b.add(family: "stat_gpu_frequency_hertz", help: "GPU clock frequency in hertz.", unit: "hertz", labels: labels, value: freqMHz * 1_000_000)
        }
        if let power = gpu.powerWatts {
            b.add(family: "stat_gpu_power_watts", help: "GPU power consumption in watts.", unit: "watts", labels: labels, value: power)
        }
        if let anePower = gpu.anePowerWatts {
            b.add(family: "stat_gpu_ane_power_watts", help: "Apple Neural Engine power consumption in watts.", unit: "watts", labels: labels, value: anePower)
        }
    }

    private static func renderRAM(_ ram: RAMSnapshot, into b: inout Builder) {
        b.add(family: "stat_ram_used_bytes", help: "Used physical memory in bytes.", unit: "bytes", value: ram.usedBytes)
        b.add(family: "stat_ram_used_ratio", help: "Used physical memory ratio (0..1).", unit: "ratio", value: ram.usedRatio)
        b.add(family: "stat_ram_active_bytes", help: "Active physical memory in bytes.", unit: "bytes", value: ram.activeBytes)
        b.add(family: "stat_ram_wired_bytes", help: "Wired kernel memory in bytes.", unit: "bytes", value: ram.wiredBytes)
        b.add(family: "stat_ram_compressed_bytes", help: "Compressed memory in bytes.", unit: "bytes", value: ram.compressedBytes)
        b.add(family: "stat_ram_free_bytes", help: "Free physical memory in bytes.", unit: "bytes", value: ram.freeBytes)
        b.add(family: "stat_ram_total_bytes", help: "Total physical memory in bytes.", unit: "bytes", value: ram.totalBytes)
        b.add(family: "stat_ram_app_bytes", help: "Application memory in bytes.", unit: "bytes", value: ram.appBytes)
        b.add(family: "stat_ram_cache_bytes", help: "Cached file memory in bytes.", unit: "bytes", value: ram.cacheBytes)
        b.add(family: "stat_ram_swap_used_bytes", help: "Used swap memory in bytes.", unit: "bytes", value: ram.swapUsedBytes)
        b.add(family: "stat_ram_swap_total_bytes", help: "Total swap memory capacity in bytes.", unit: "bytes", value: ram.swapTotalBytes)

        let pressureValue: Int
        switch ram.pressureLevel {
        case .normal: pressureValue = 0
        case .warn: pressureValue = 1
        case .critical: pressureValue = 2
        }
        b.add(family: "stat_ram_pressure_level", help: "Memory pressure level (0=normal, 1=warn, 2=critical).", value: pressureValue)
        if let pct = ram.pressurePercent {
            b.add(family: "stat_ram_pressure_ratio", help: "Memory pressure ratio (0..1) derived from kern.memorystatus_level.", unit: "ratio", value: Double(pct) / 100.0)
        }
    }

    private static func renderDisk(_ disk: DiskSnapshot, into b: inout Builder) {
        b.add(family: "stat_disk_read_bytes_per_second", help: "Aggregate disk read throughput in bytes per second.", unit: "bytes_per_second", value: disk.readBytesPerSec)
        b.add(family: "stat_disk_write_bytes_per_second", help: "Aggregate disk write throughput in bytes per second.", unit: "bytes_per_second", value: disk.writeBytesPerSec)

        for vol in disk.volumes {
            let labels = [
                ("id", vol.id),
                ("name", vol.name),
                ("mount", vol.mountPoint),
                ("external", vol.isExternal ? "true" : "false"),
            ]
            b.add(family: "stat_disk_volume_total_bytes", help: "Total volume capacity in bytes.", unit: "bytes", labels: labels, value: vol.totalBytes)
            b.add(family: "stat_disk_volume_free_bytes", help: "Free volume capacity in bytes.", unit: "bytes", labels: labels, value: vol.freeBytes)
            b.add(family: "stat_disk_volume_used_bytes", help: "Used volume capacity in bytes.", unit: "bytes", labels: labels, value: vol.usedBytes)
            b.add(family: "stat_disk_volume_used_ratio", help: "Used volume capacity ratio (0..1).", unit: "ratio", labels: labels, value: vol.usedRatio)
            if let temp = vol.smartTemperatureC {
                b.add(family: "stat_disk_volume_smart_temperature_celsius", help: "Volume SMART temperature in degrees Celsius.", unit: "celsius", labels: labels, value: temp)
            }
        }

        for device in disk.smartTemperatures.keys.sorted() {
            if let temp = disk.smartTemperatures[device] {
                b.add(
                    family: "stat_disk_smart_temperature_celsius",
                    help: "Disk SMART temperature in degrees Celsius.",
                    unit: "celsius",
                    labels: [("device", device)],
                    value: temp
                )
            }
        }
    }

    private static func renderNet(_ net: NetSnapshot, into b: inout Builder) {
        let ifaceLabels = [("interface", net.interfaceName)]
        let infoLabels = [
            ("interface", net.interfaceName),
            ("display_name", net.displayName),
            ("wifi", net.isWiFi ? "true" : "false"),
        ]
        b.add(family: "stat_net_up", help: "Network interface operational status (1=up, 0=down).", labels: infoLabels, value: net.isUp ? 1 : 0)
        b.add(family: "stat_net_vpn_active", help: "Whether a VPN interface is active (1=active, 0=inactive).", labels: ifaceLabels, value: net.vpnActive ? 1 : 0)
        b.add(family: "stat_net_rx_bytes_per_second", help: "Network receive throughput in bytes per second.", unit: "bytes_per_second", labels: ifaceLabels, value: net.rxBytesPerSec)
        b.add(family: "stat_net_tx_bytes_per_second", help: "Network transmit throughput in bytes per second.", unit: "bytes_per_second", labels: ifaceLabels, value: net.txBytesPerSec)
        b.addCounter(baseName: "stat_net_rx_bytes", help: "Total network bytes received.", unit: "bytes", labels: ifaceLabels, value: net.totalRxBytes)
        b.addCounter(baseName: "stat_net_tx_bytes", help: "Total network bytes transmitted.", unit: "bytes", labels: ifaceLabels, value: net.totalTxBytes)

        if let linkMbps = net.linkSpeedMbps {
            b.add(
                family: "stat_net_link_speed_bytes_per_second",
                help: "Network link speed in bytes per second.",
                unit: "bytes_per_second",
                labels: ifaceLabels,
                value: linkMbps * 125_000
            )
        }
    }

    private static func renderBattery(_ battery: BatterySnapshot, into b: inout Builder) {
        b.add(family: "stat_battery_present", help: "Whether a battery is present (1=present, 0=absent).", value: battery.present ? 1 : 0)
        guard battery.present else { return }

        b.add(family: "stat_battery_charge_ratio", help: "Battery state of charge ratio (0..1).", unit: "ratio", value: battery.chargeRatio)
        b.add(family: "stat_battery_charging", help: "Whether the battery is actively charging (1=yes, 0=no).", value: battery.isCharging ? 1 : 0)
        b.add(family: "stat_battery_plugged_in", help: "Whether external power is connected (1=yes, 0=no).", value: battery.isPluggedIn ? 1 : 0)

        if let minutes = battery.timeRemainingMinutes {
            b.add(family: "stat_battery_time_remaining_seconds", help: "Estimated battery time remaining in seconds.", unit: "seconds", value: max(0, minutes) * 60)
        }
        if let health = battery.healthRatio {
            b.add(family: "stat_battery_health_ratio", help: "Battery health ratio relative to design capacity (0..1).", unit: "ratio", value: health)
        }
        if let cycles = battery.cycleCount {
            b.add(family: "stat_battery_cycle_count", help: "Battery charge cycle count.", value: cycles)
        }
        if let temp = battery.temperatureC {
            b.add(family: "stat_battery_temperature_celsius", help: "Battery temperature in degrees Celsius.", unit: "celsius", value: temp)
        }
        if let power = battery.powerWatts {
            b.add(family: "stat_battery_power_watts", help: "Battery power draw/charge rate in watts.", unit: "watts", value: power)
        }
        if let voltage = battery.voltageV {
            b.add(family: "stat_battery_voltage_volts", help: "Battery voltage in volts.", unit: "volts", value: voltage)
        }
        if let amperage = battery.amperageA {
            b.add(family: "stat_battery_current_amperes", help: "Battery current in amperes.", unit: "amperes", value: amperage)
        }
        if let adapterWatts = battery.adapterWatts {
            b.add(family: "stat_battery_adapter_power_watts", help: "Connected power adapter rating in watts.", unit: "watts", value: adapterWatts)
        }
    }

    private static func renderSensors(_ sensors: SensorsSnapshot, into b: inout Builder) {
        if let hottest = sensors.hottestCPUC {
            b.add(family: "stat_sensors_hottest_cpu_celsius", help: "Hottest CPU temperature sensor in degrees Celsius.", unit: "celsius", value: hottest)
        }

        for reading in sensors.temperatures {
            b.add(family: "stat_sensor_temperature_celsius", help: "Temperature sensor reading in degrees Celsius.", unit: "celsius", labels: [("key", reading.key), ("name", reading.name)], value: reading.value)
        }
        for reading in sensors.voltages {
            b.add(family: "stat_sensor_voltage_volts", help: "Voltage sensor reading in volts.", unit: "volts", labels: [("key", reading.key), ("name", reading.name)], value: reading.value)
        }
        for reading in sensors.currents {
            b.add(family: "stat_sensor_current_amperes", help: "Current sensor reading in amperes.", unit: "amperes", labels: [("key", reading.key), ("name", reading.name)], value: reading.value)
        }
        for reading in sensors.powers {
            b.add(family: "stat_sensor_power_watts", help: "Power sensor reading in watts.", unit: "watts", labels: [("key", reading.key), ("name", reading.name)], value: reading.value)
        }
        for fan in sensors.fans {
            let modeLabel: String
            switch fan.mode {
            case 0: modeLabel = "auto"
            case 1: modeLabel = "forced"
            default: modeLabel = "unknown"
            }
            let fanLabels = [("id", String(fan.id)), ("name", fan.name)]
            b.add(family: "stat_fan_speed_rpm", help: "Current fan speed in revolutions per minute.", unit: "rpm", labels: fanLabels + [("mode", modeLabel)], value: fan.rpm)
            b.add(family: "stat_fan_min_rpm", help: "Minimum rated fan speed in revolutions per minute.", unit: "rpm", labels: fanLabels, value: fan.minRPM)
            b.add(family: "stat_fan_max_rpm", help: "Maximum rated fan speed in revolutions per minute.", unit: "rpm", labels: fanLabels, value: fan.maxRPM)
        }
    }

    private static func renderClock(_ clock: ClockSnapshot, into b: inout Builder) {
        b.add(family: "stat_clock_timestamp_seconds", help: "Clock module timestamp in Unix seconds.", unit: "seconds", value: clock.timestamp)
        b.add(family: "stat_clock_count", help: "Number of configured world clocks.", value: clock.clocks.count)
        for entry in clock.clocks {
            b.add(
                family: "stat_clock_utc_offset_seconds",
                help: "World clock offset from UTC in seconds.",
                unit: "seconds",
                labels: [
                    ("id", entry.id),
                    ("label", entry.label),
                    ("timezone", entry.timeZoneIdentifier),
                ],
                value: entry.utcOffsetSeconds
            )
        }
    }

    private static func renderBluetooth(_ bluetooth: BluetoothSnapshot, into b: inout Builder) {
        let connectedCount = bluetooth.devices.reduce(0) { $0 + ($1.isConnected ? 1 : 0) }
        b.add(family: "stat_bluetooth_devices_connected", help: "Number of connected Bluetooth devices.", value: connectedCount)
        for device in bluetooth.devices {
            let labels = [("address", device.address), ("name", device.name)]
            b.add(family: "stat_bluetooth_device_connected", help: "Bluetooth device connection state (1=connected, 0=disconnected).", labels: labels, value: device.isConnected ? 1 : 0)
            if let pct = device.batteryPercent {
                b.add(family: "stat_bluetooth_device_battery_percent", help: "Bluetooth device battery level percentage (0..100).", unit: "percent", labels: labels, value: pct)
            }
        }
    }

    // MARK: - Formatting & Escaping

    private static func escapeLabel(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "\\": out.append("\\\\")
            case "\"": out.append("\\\"")
            case "\n": out.append("\\n")
            default: out.append(ch)
            }
        }
        return out
    }

    private static func escapeHelp(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "\\": out.append("\\\\")
            case "\n": out.append("\\n")
            default: out.append(ch)
            }
        }
        return out
    }

    private static func formatDouble(_ value: Double) -> String {
        if value == 0 { return "0" }
        let absVal = abs(value)
        if absVal >= 1e-4 && absVal < 1e15 && value.rounded(.towardZero) == value {
            return String(Int64(value))
        }
        return String(value)
    }
}
