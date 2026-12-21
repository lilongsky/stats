import Foundation

public enum ModuleID: String, CaseIterable, Codable, Sendable, Identifiable {
    case cpu
    case gpu
    case ram
    case disk
    case net
    case battery
    case sensors
    case clock
    case bluetooth

    public var id: String { rawValue }
}

public struct ProcessEntry: Codable, Sendable, Equatable {
    public let pid: Int32
    public let name: String
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let diskReadBytesPerSec: Double
    public let diskWriteBytesPerSec: Double
    public let gpuPercent: Double

    public init(
        pid: Int32,
        name: String,
        cpuPercent: Double = 0,
        memoryBytes: UInt64 = 0,
        diskReadBytesPerSec: Double = 0,
        diskWriteBytesPerSec: Double = 0,
        gpuPercent: Double = 0
    ) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.gpuPercent = gpuPercent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.pid = try c.decodeIfPresent(Int32.self, forKey: .pid) ?? 0
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.cpuPercent = try c.decodeIfPresent(Double.self, forKey: .cpuPercent) ?? 0
        self.memoryBytes = try c.decodeIfPresent(UInt64.self, forKey: .memoryBytes) ?? 0
        self.diskReadBytesPerSec = try c.decodeIfPresent(Double.self, forKey: .diskReadBytesPerSec) ?? 0
        self.diskWriteBytesPerSec = try c.decodeIfPresent(Double.self, forKey: .diskWriteBytesPerSec) ?? 0
        self.gpuPercent = try c.decodeIfPresent(Double.self, forKey: .gpuPercent) ?? 0
    }
}

public struct CPUClusterMetric: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var shortLabel: String
    public var coreCount: Int
    public var averageRatio: Double
    public var coreIndices: [Int]

    public init(
        id: String,
        name: String,
        shortLabel: String,
        coreCount: Int,
        averageRatio: Double = 0,
        coreIndices: [Int] = []
    ) {
        self.id = id
        self.name = name
        self.shortLabel = shortLabel
        self.coreCount = coreCount
        self.averageRatio = averageRatio
        self.coreIndices = coreIndices
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.shortLabel = try c.decodeIfPresent(String.self, forKey: .shortLabel) ?? ""
        self.coreCount = try c.decodeIfPresent(Int.self, forKey: .coreCount) ?? 0
        self.averageRatio = try c.decodeIfPresent(Double.self, forKey: .averageRatio) ?? 0
        self.coreIndices = try c.decodeIfPresent([Int].self, forKey: .coreIndices) ?? []
    }
}

public struct CPUSnapshot: Codable, Sendable, Equatable {
    public var totalRatio: Double
    public var userRatio: Double
    public var systemRatio: Double
    public var idleRatio: Double
    public var perCore: [Float]
    public var clusters: [CPUClusterMetric]
    public var eCoreAverage: Double?
    public var pCoreAverage: Double?
    public var load1: Double
    public var load5: Double
    public var load15: Double
    public var frequencyMHz: Double?
    public var powerWatts: Double?
    public var packagePowerWatts: Double?
    public var systemPowerWatts: Double?
    public var temperatureC: Double?
    public var uptimeSeconds: TimeInterval
    public var coreCount: Int
    public var physicalCoreCount: Int
    public var eCoreCount: Int
    public var pCoreCount: Int
    public var modelName: String
    public var topProcesses: [ProcessEntry]

    public init(
        totalRatio: Double = 0,
        userRatio: Double = 0,
        systemRatio: Double = 0,
        idleRatio: Double = 1,
        perCore: [Float] = [],
        clusters: [CPUClusterMetric] = [],
        eCoreAverage: Double? = nil,
        pCoreAverage: Double? = nil,
        load1: Double = 0,
        load5: Double = 0,
        load15: Double = 0,
        frequencyMHz: Double? = nil,
        powerWatts: Double? = nil,
        packagePowerWatts: Double? = nil,
        systemPowerWatts: Double? = nil,
        temperatureC: Double? = nil,
        uptimeSeconds: TimeInterval = 0,
        coreCount: Int = 0,
        physicalCoreCount: Int = 0,
        eCoreCount: Int = 0,
        pCoreCount: Int = 0,
        modelName: String = "",
        topProcesses: [ProcessEntry] = []
    ) {
        self.totalRatio = totalRatio
        self.userRatio = userRatio
        self.systemRatio = systemRatio
        self.idleRatio = idleRatio
        self.perCore = perCore
        self.clusters = clusters
        self.eCoreAverage = eCoreAverage
        self.pCoreAverage = pCoreAverage
        self.load1 = load1
        self.load5 = load5
        self.load15 = load15
        self.frequencyMHz = frequencyMHz
        self.powerWatts = powerWatts
        self.packagePowerWatts = packagePowerWatts
        self.systemPowerWatts = systemPowerWatts
        self.temperatureC = temperatureC
        self.uptimeSeconds = uptimeSeconds
        self.coreCount = coreCount
        self.physicalCoreCount = physicalCoreCount
        self.eCoreCount = eCoreCount
        self.pCoreCount = pCoreCount
        self.modelName = modelName
        self.topProcesses = topProcesses
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.totalRatio = try c.decodeIfPresent(Double.self, forKey: .totalRatio) ?? 0
        self.userRatio = try c.decodeIfPresent(Double.self, forKey: .userRatio) ?? 0
        self.systemRatio = try c.decodeIfPresent(Double.self, forKey: .systemRatio) ?? 0
        self.idleRatio = try c.decodeIfPresent(Double.self, forKey: .idleRatio) ?? 1
        self.perCore = try c.decodeIfPresent([Float].self, forKey: .perCore) ?? []
        self.clusters = try c.decodeIfPresent([CPUClusterMetric].self, forKey: .clusters) ?? []
        self.eCoreAverage = try c.decodeIfPresent(Double.self, forKey: .eCoreAverage)
        self.pCoreAverage = try c.decodeIfPresent(Double.self, forKey: .pCoreAverage)
        self.load1 = try c.decodeIfPresent(Double.self, forKey: .load1) ?? 0
        self.load5 = try c.decodeIfPresent(Double.self, forKey: .load5) ?? 0
        self.load15 = try c.decodeIfPresent(Double.self, forKey: .load15) ?? 0
        self.frequencyMHz = try c.decodeIfPresent(Double.self, forKey: .frequencyMHz)
        self.powerWatts = try c.decodeIfPresent(Double.self, forKey: .powerWatts)
        self.packagePowerWatts = try c.decodeIfPresent(Double.self, forKey: .packagePowerWatts)
        self.systemPowerWatts = try c.decodeIfPresent(Double.self, forKey: .systemPowerWatts)
        self.temperatureC = try c.decodeIfPresent(Double.self, forKey: .temperatureC)
        self.uptimeSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .uptimeSeconds) ?? 0
        self.coreCount = try c.decodeIfPresent(Int.self, forKey: .coreCount) ?? 0
        self.physicalCoreCount = try c.decodeIfPresent(Int.self, forKey: .physicalCoreCount) ?? 0
        self.eCoreCount = try c.decodeIfPresent(Int.self, forKey: .eCoreCount) ?? 0
        self.pCoreCount = try c.decodeIfPresent(Int.self, forKey: .pCoreCount) ?? 0
        self.modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? ""
        self.topProcesses = try c.decodeIfPresent([ProcessEntry].self, forKey: .topProcesses) ?? []
    }
}

public struct GPUSnapshot: Codable, Sendable, Equatable {
    public var name: String
    public var coreCount: Int?
    public var utilizationRatio: Double
    public var renderRatio: Double
    public var tilerRatio: Double
    public var memoryUsedBytes: UInt64
    public var memoryTotalBytes: UInt64
    public var temperatureC: Double?
    public var frequencyMHz: Double?
    public var powerWatts: Double?
    public var anePowerWatts: Double?
    public var dramPowerWatts: Double?
    public var packagePowerWatts: Double?
    public var topProcesses: [ProcessEntry]

    public init(
        name: String = "GPU",
        coreCount: Int? = nil,
        utilizationRatio: Double = 0,
        renderRatio: Double = 0,
        tilerRatio: Double = 0,
        memoryUsedBytes: UInt64 = 0,
        memoryTotalBytes: UInt64 = 0,
        temperatureC: Double? = nil,
        frequencyMHz: Double? = nil,
        powerWatts: Double? = nil,
        anePowerWatts: Double? = nil,
        dramPowerWatts: Double? = nil,
        packagePowerWatts: Double? = nil,
        topProcesses: [ProcessEntry] = []
    ) {
        self.name = name
        self.coreCount = coreCount
        self.utilizationRatio = utilizationRatio
        self.renderRatio = renderRatio
        self.tilerRatio = tilerRatio
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.temperatureC = temperatureC
        self.frequencyMHz = frequencyMHz
        self.powerWatts = powerWatts
        self.anePowerWatts = anePowerWatts
        self.dramPowerWatts = dramPowerWatts
        self.packagePowerWatts = packagePowerWatts
        self.topProcesses = topProcesses
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "GPU"
        self.coreCount = try c.decodeIfPresent(Int.self, forKey: .coreCount)
        self.utilizationRatio = try c.decodeIfPresent(Double.self, forKey: .utilizationRatio) ?? 0
        self.renderRatio = try c.decodeIfPresent(Double.self, forKey: .renderRatio) ?? 0
        self.tilerRatio = try c.decodeIfPresent(Double.self, forKey: .tilerRatio) ?? 0
        self.memoryUsedBytes = try c.decodeIfPresent(UInt64.self, forKey: .memoryUsedBytes) ?? 0
        self.memoryTotalBytes = try c.decodeIfPresent(UInt64.self, forKey: .memoryTotalBytes) ?? 0
        self.temperatureC = try c.decodeIfPresent(Double.self, forKey: .temperatureC)
        self.frequencyMHz = try c.decodeIfPresent(Double.self, forKey: .frequencyMHz)
        self.powerWatts = try c.decodeIfPresent(Double.self, forKey: .powerWatts)
        self.anePowerWatts = try c.decodeIfPresent(Double.self, forKey: .anePowerWatts)
        self.dramPowerWatts = try c.decodeIfPresent(Double.self, forKey: .dramPowerWatts)
        self.packagePowerWatts = try c.decodeIfPresent(Double.self, forKey: .packagePowerWatts)
        self.topProcesses = try c.decodeIfPresent([ProcessEntry].self, forKey: .topProcesses) ?? []
    }
}

public enum MemoryPressureLevel: String, Codable, Sendable, Equatable {
    case normal
    case warn
    case critical
}

public struct RAMSnapshot: Codable, Sendable, Equatable {
    public var usedBytes: UInt64
    public var activeBytes: UInt64
    public var inactiveBytes: UInt64
    public var wiredBytes: UInt64
    public var compressedBytes: UInt64
    public var purgeableBytes: UInt64
    public var freeBytes: UInt64
    public var totalBytes: UInt64
    public var appBytes: UInt64
    public var cacheBytes: UInt64
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    public var pageIns: UInt64
    public var pageOuts: UInt64
    public var pressureLevel: MemoryPressureLevel
    public var pressurePercent: Int?
    public var topProcesses: [ProcessEntry]

    public var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }

    public init(
        usedBytes: UInt64 = 0,
        activeBytes: UInt64 = 0,
        inactiveBytes: UInt64 = 0,
        wiredBytes: UInt64 = 0,
        compressedBytes: UInt64 = 0,
        purgeableBytes: UInt64 = 0,
        freeBytes: UInt64 = 0,
        totalBytes: UInt64 = 0,
        appBytes: UInt64 = 0,
        cacheBytes: UInt64 = 0,
        swapUsedBytes: UInt64 = 0,
        swapTotalBytes: UInt64 = 0,
        pageIns: UInt64 = 0,
        pageOuts: UInt64 = 0,
        pressureLevel: MemoryPressureLevel = .normal,
        pressurePercent: Int? = nil,
        topProcesses: [ProcessEntry] = []
    ) {
        self.usedBytes = usedBytes
        self.activeBytes = activeBytes
        self.inactiveBytes = inactiveBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.purgeableBytes = purgeableBytes
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
        self.appBytes = appBytes
        self.cacheBytes = cacheBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pageIns = pageIns
        self.pageOuts = pageOuts
        self.pressureLevel = pressureLevel
        self.pressurePercent = pressurePercent
        self.topProcesses = topProcesses
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.usedBytes = try c.decodeIfPresent(UInt64.self, forKey: .usedBytes) ?? 0
        self.activeBytes = try c.decodeIfPresent(UInt64.self, forKey: .activeBytes) ?? 0
        self.inactiveBytes = try c.decodeIfPresent(UInt64.self, forKey: .inactiveBytes) ?? 0
        self.wiredBytes = try c.decodeIfPresent(UInt64.self, forKey: .wiredBytes) ?? 0
        self.compressedBytes = try c.decodeIfPresent(UInt64.self, forKey: .compressedBytes) ?? 0
        self.purgeableBytes = try c.decodeIfPresent(UInt64.self, forKey: .purgeableBytes) ?? 0
        self.freeBytes = try c.decodeIfPresent(UInt64.self, forKey: .freeBytes) ?? 0
        self.totalBytes = try c.decodeIfPresent(UInt64.self, forKey: .totalBytes) ?? 0
        self.appBytes = try c.decodeIfPresent(UInt64.self, forKey: .appBytes) ?? 0
        self.cacheBytes = try c.decodeIfPresent(UInt64.self, forKey: .cacheBytes) ?? 0
        self.swapUsedBytes = try c.decodeIfPresent(UInt64.self, forKey: .swapUsedBytes) ?? 0
        self.swapTotalBytes = try c.decodeIfPresent(UInt64.self, forKey: .swapTotalBytes) ?? 0
        self.pageIns = try c.decodeIfPresent(UInt64.self, forKey: .pageIns) ?? 0
        self.pageOuts = try c.decodeIfPresent(UInt64.self, forKey: .pageOuts) ?? 0
        self.pressureLevel = try c.decodeIfPresent(MemoryPressureLevel.self, forKey: .pressureLevel) ?? .normal
        self.pressurePercent = try c.decodeIfPresent(Int.self, forKey: .pressurePercent)
        self.topProcesses = try c.decodeIfPresent([ProcessEntry].self, forKey: .topProcesses) ?? []
    }
}

public struct VolumeMetrics: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var mountPoint: String
    public var totalBytes: UInt64
    public var freeBytes: UInt64
    public var isExternal: Bool
    public var smartTemperatureC: Double?
    public var fileSystem: String?
    public var connectionType: String?
    public var deviceModel: String?
    public var readBytesPerSec: Double?
    public var writeBytesPerSec: Double?

    public var usedBytes: UInt64 {
        totalBytes >= freeBytes ? totalBytes - freeBytes : 0
    }

    public var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }

    public init(
        id: String,
        name: String,
        mountPoint: String,
        totalBytes: UInt64,
        freeBytes: UInt64,
        isExternal: Bool = false,
        smartTemperatureC: Double? = nil,
        fileSystem: String? = nil,
        connectionType: String? = nil,
        deviceModel: String? = nil,
        readBytesPerSec: Double? = nil,
        writeBytesPerSec: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.mountPoint = mountPoint
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.isExternal = isExternal
        self.smartTemperatureC = smartTemperatureC
        self.fileSystem = fileSystem
        self.connectionType = connectionType
        self.deviceModel = deviceModel
        self.readBytesPerSec = readBytesPerSec
        self.writeBytesPerSec = writeBytesPerSec
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.mountPoint = try c.decodeIfPresent(String.self, forKey: .mountPoint) ?? "/"
        self.totalBytes = try c.decodeIfPresent(UInt64.self, forKey: .totalBytes) ?? 0
        self.freeBytes = try c.decodeIfPresent(UInt64.self, forKey: .freeBytes) ?? 0
        self.isExternal = try c.decodeIfPresent(Bool.self, forKey: .isExternal) ?? false
        self.smartTemperatureC = try c.decodeIfPresent(Double.self, forKey: .smartTemperatureC)
        self.fileSystem = try c.decodeIfPresent(String.self, forKey: .fileSystem)
        self.connectionType = try c.decodeIfPresent(String.self, forKey: .connectionType)
        self.deviceModel = try c.decodeIfPresent(String.self, forKey: .deviceModel)
        self.readBytesPerSec = try c.decodeIfPresent(Double.self, forKey: .readBytesPerSec)
        self.writeBytesPerSec = try c.decodeIfPresent(Double.self, forKey: .writeBytesPerSec)
    }
}

public struct DiskSnapshot: Codable, Sendable, Equatable {
    public var volumes: [VolumeMetrics]
    public var readBytesPerSec: Double
    public var writeBytesPerSec: Double
    public var totalReadBytes: UInt64
    public var totalWriteBytes: UInt64
    public var readIOPS: Double
    public var writeIOPS: Double
    public var smartTemperatures: [String: Double]
    public var smartHealthPercent: Int?
    public var smartPowerCycles: Int?
    public var smartPowerOnHours: Int?
    public var smartAvailableSparePercent: Int?
    public var smartTotalReadBytes: UInt64?
    public var smartTotalWrittenBytes: UInt64?
    public var topProcesses: [ProcessEntry]

    public var primaryVolume: VolumeMetrics? {
        volumes.first(where: { $0.mountPoint == "/" }) ?? volumes.first
    }

    public init(
        volumes: [VolumeMetrics] = [],
        readBytesPerSec: Double = 0,
        writeBytesPerSec: Double = 0,
        totalReadBytes: UInt64 = 0,
        totalWriteBytes: UInt64 = 0,
        readIOPS: Double = 0,
        writeIOPS: Double = 0,
        smartTemperatures: [String: Double] = [:],
        smartHealthPercent: Int? = nil,
        smartPowerCycles: Int? = nil,
        smartPowerOnHours: Int? = nil,
        smartAvailableSparePercent: Int? = nil,
        smartTotalReadBytes: UInt64? = nil,
        smartTotalWrittenBytes: UInt64? = nil,
        topProcesses: [ProcessEntry] = []
    ) {
        self.volumes = volumes
        self.readBytesPerSec = readBytesPerSec
        self.writeBytesPerSec = writeBytesPerSec
        self.totalReadBytes = totalReadBytes
        self.totalWriteBytes = totalWriteBytes
        self.readIOPS = readIOPS
        self.writeIOPS = writeIOPS
        self.smartTemperatures = smartTemperatures
        self.smartHealthPercent = smartHealthPercent
        self.smartPowerCycles = smartPowerCycles
        self.smartPowerOnHours = smartPowerOnHours
        self.smartAvailableSparePercent = smartAvailableSparePercent
        self.smartTotalReadBytes = smartTotalReadBytes
        self.smartTotalWrittenBytes = smartTotalWrittenBytes
        self.topProcesses = topProcesses
    }
}

public struct NetworkProcessEntry: Codable, Sendable, Equatable {
    public let pid: Int32
    public let name: String
    public let rxBytesPerSec: Double
    public let txBytesPerSec: Double
    public let totalRxBytes: UInt64
    public let totalTxBytes: UInt64

    public init(
        pid: Int32,
        name: String,
        rxBytesPerSec: Double = 0,
        txBytesPerSec: Double = 0,
        totalRxBytes: UInt64 = 0,
        totalTxBytes: UInt64 = 0
    ) {
        self.pid = pid
        self.name = name
        self.rxBytesPerSec = rxBytesPerSec
        self.txBytesPerSec = txBytesPerSec
        self.totalRxBytes = totalRxBytes
        self.totalTxBytes = totalTxBytes
    }
}

public struct NetSnapshot: Codable, Sendable, Equatable {
    public var interfaceName: String
    public var displayName: String
    public var connectionType: String?
    public var macAddress: String?
    public var isUp: Bool
    public var isWiFi: Bool
    public var ssid: String?
    public var wifiStandard: String?
    public var wifiChannel: String?
    public var wifiRSSI: Int?
    public var wifiNoise: Int?
    public var wifiSecurity: String?
    public var wifiCountryCode: String?
    public var localIPv4: String?
    public var localIPv6: String?
    public var gatewayIPv4: String?
    public var dnsServers: [String]
    public var publicIPv4: String?
    public var publicIPv6: String?
    public var publicIPCountry: String?
    public var rxBytesPerSec: Double
    public var txBytesPerSec: Double
    public var peakRxBytesPerSec: Double
    public var peakTxBytesPerSec: Double
    public var totalRxBytes: UInt64
    public var totalTxBytes: UInt64
    public var linkSpeedMbps: Double?
    public var latencyMs: Double?
    public var jitterMs: Double?
    public var internetReachable: Bool?
    public var vpnActive: Bool
    public var topProcesses: [NetworkProcessEntry]

    public init(
        interfaceName: String = "",
        displayName: String = "",
        connectionType: String? = nil,
        macAddress: String? = nil,
        isUp: Bool = false,
        isWiFi: Bool = false,
        ssid: String? = nil,
        wifiStandard: String? = nil,
        wifiChannel: String? = nil,
        wifiRSSI: Int? = nil,
        wifiNoise: Int? = nil,
        wifiSecurity: String? = nil,
        wifiCountryCode: String? = nil,
        localIPv4: String? = nil,
        localIPv6: String? = nil,
        gatewayIPv4: String? = nil,
        dnsServers: [String] = [],
        publicIPv4: String? = nil,
        publicIPv6: String? = nil,
        publicIPCountry: String? = nil,
        rxBytesPerSec: Double = 0,
        txBytesPerSec: Double = 0,
        peakRxBytesPerSec: Double = 0,
        peakTxBytesPerSec: Double = 0,
        totalRxBytes: UInt64 = 0,
        totalTxBytes: UInt64 = 0,
        linkSpeedMbps: Double? = nil,
        latencyMs: Double? = nil,
        jitterMs: Double? = nil,
        internetReachable: Bool? = nil,
        vpnActive: Bool = false,
        topProcesses: [NetworkProcessEntry] = []
    ) {
        self.interfaceName = interfaceName
        self.displayName = displayName
        self.connectionType = connectionType
        self.macAddress = macAddress
        self.isUp = isUp
        self.isWiFi = isWiFi
        self.ssid = ssid
        self.wifiStandard = wifiStandard
        self.wifiChannel = wifiChannel
        self.wifiRSSI = wifiRSSI
        self.wifiNoise = wifiNoise
        self.wifiSecurity = wifiSecurity
        self.wifiCountryCode = wifiCountryCode
        self.localIPv4 = localIPv4
        self.localIPv6 = localIPv6
        self.gatewayIPv4 = gatewayIPv4
        self.dnsServers = dnsServers
        self.publicIPv4 = publicIPv4
        self.publicIPv6 = publicIPv6
        self.publicIPCountry = publicIPCountry
        self.rxBytesPerSec = rxBytesPerSec
        self.txBytesPerSec = txBytesPerSec
        self.peakRxBytesPerSec = peakRxBytesPerSec
        self.peakTxBytesPerSec = peakTxBytesPerSec
        self.totalRxBytes = totalRxBytes
        self.totalTxBytes = totalTxBytes
        self.linkSpeedMbps = linkSpeedMbps
        self.latencyMs = latencyMs
        self.jitterMs = jitterMs
        self.internetReachable = internetReachable
        self.vpnActive = vpnActive
        self.topProcesses = topProcesses
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.interfaceName = try c.decodeIfPresent(String.self, forKey: .interfaceName) ?? ""
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        self.connectionType = try c.decodeIfPresent(String.self, forKey: .connectionType)
        self.macAddress = try c.decodeIfPresent(String.self, forKey: .macAddress)
        self.isUp = try c.decodeIfPresent(Bool.self, forKey: .isUp) ?? false
        self.isWiFi = try c.decodeIfPresent(Bool.self, forKey: .isWiFi) ?? false
        self.ssid = try c.decodeIfPresent(String.self, forKey: .ssid)
        self.wifiStandard = try c.decodeIfPresent(String.self, forKey: .wifiStandard)
        self.wifiChannel = try c.decodeIfPresent(String.self, forKey: .wifiChannel)
        self.wifiRSSI = try c.decodeIfPresent(Int.self, forKey: .wifiRSSI)
        self.wifiNoise = try c.decodeIfPresent(Int.self, forKey: .wifiNoise)
        self.wifiSecurity = try c.decodeIfPresent(String.self, forKey: .wifiSecurity)
        self.wifiCountryCode = try c.decodeIfPresent(String.self, forKey: .wifiCountryCode)
        self.localIPv4 = try c.decodeIfPresent(String.self, forKey: .localIPv4)
        self.localIPv6 = try c.decodeIfPresent(String.self, forKey: .localIPv6)
        self.gatewayIPv4 = try c.decodeIfPresent(String.self, forKey: .gatewayIPv4)
        self.dnsServers = try c.decodeIfPresent([String].self, forKey: .dnsServers) ?? []
        self.publicIPv4 = try c.decodeIfPresent(String.self, forKey: .publicIPv4)
        self.publicIPv6 = try c.decodeIfPresent(String.self, forKey: .publicIPv6)
        self.publicIPCountry = try c.decodeIfPresent(String.self, forKey: .publicIPCountry)
        self.rxBytesPerSec = try c.decodeIfPresent(Double.self, forKey: .rxBytesPerSec) ?? 0
        self.txBytesPerSec = try c.decodeIfPresent(Double.self, forKey: .txBytesPerSec) ?? 0
        self.peakRxBytesPerSec = try c.decodeIfPresent(Double.self, forKey: .peakRxBytesPerSec) ?? 0
        self.peakTxBytesPerSec = try c.decodeIfPresent(Double.self, forKey: .peakTxBytesPerSec) ?? 0
        self.totalRxBytes = try c.decodeIfPresent(UInt64.self, forKey: .totalRxBytes) ?? 0
        self.totalTxBytes = try c.decodeIfPresent(UInt64.self, forKey: .totalTxBytes) ?? 0
        self.linkSpeedMbps = try c.decodeIfPresent(Double.self, forKey: .linkSpeedMbps)
        self.latencyMs = try c.decodeIfPresent(Double.self, forKey: .latencyMs)
        self.jitterMs = try c.decodeIfPresent(Double.self, forKey: .jitterMs)
        self.internetReachable = try c.decodeIfPresent(Bool.self, forKey: .internetReachable)
        self.vpnActive = try c.decodeIfPresent(Bool.self, forKey: .vpnActive) ?? false
        self.topProcesses = try c.decodeIfPresent([NetworkProcessEntry].self, forKey: .topProcesses) ?? []
    }
}

public struct BatterySnapshot: Codable, Sendable, Equatable {
    public var present: Bool
    public var chargeRatio: Double
    public var isCharging: Bool
    public var isPluggedIn: Bool
    public var isCharged: Bool
    public var optimizedChargingEngaged: Bool
    public var powerSource: String?
    public var timeRemainingMinutes: Int?
    public var healthRatio: Double?
    public var cycleCount: Int?
    public var currentCapacityMAh: Int?
    public var maxCapacityMAh: Int?
    public var designCapacityMAh: Int?
    public var temperatureC: Double?
    public var powerWatts: Double?
    public var voltageV: Double?
    public var amperageA: Double?
    public var adapterWatts: Int?
    public var adapterPowerWatts: Double?
    public var adapterVoltageV: Double?
    public var adapterCurrentMA: Int?
    public var topProcesses: [ProcessEntry]

    public init(
        present: Bool = false,
        chargeRatio: Double = 0,
        isCharging: Bool = false,
        isPluggedIn: Bool = false,
        isCharged: Bool = false,
        optimizedChargingEngaged: Bool = false,
        powerSource: String? = nil,
        timeRemainingMinutes: Int? = nil,
        healthRatio: Double? = nil,
        cycleCount: Int? = nil,
        currentCapacityMAh: Int? = nil,
        maxCapacityMAh: Int? = nil,
        designCapacityMAh: Int? = nil,
        temperatureC: Double? = nil,
        powerWatts: Double? = nil,
        voltageV: Double? = nil,
        amperageA: Double? = nil,
        adapterWatts: Int? = nil,
        adapterPowerWatts: Double? = nil,
        adapterVoltageV: Double? = nil,
        adapterCurrentMA: Int? = nil,
        topProcesses: [ProcessEntry] = []
    ) {
        self.present = present
        self.chargeRatio = chargeRatio
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.isCharged = isCharged
        self.optimizedChargingEngaged = optimizedChargingEngaged
        self.powerSource = powerSource
        self.timeRemainingMinutes = timeRemainingMinutes
        self.healthRatio = healthRatio
        self.cycleCount = cycleCount
        self.currentCapacityMAh = currentCapacityMAh
        self.maxCapacityMAh = maxCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.temperatureC = temperatureC
        self.powerWatts = powerWatts
        self.voltageV = voltageV
        self.amperageA = amperageA
        self.adapterWatts = adapterWatts
        self.adapterPowerWatts = adapterPowerWatts
        self.adapterVoltageV = adapterVoltageV
        self.adapterCurrentMA = adapterCurrentMA
        self.topProcesses = topProcesses
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.present = try c.decodeIfPresent(Bool.self, forKey: .present) ?? false
        self.chargeRatio = try c.decodeIfPresent(Double.self, forKey: .chargeRatio) ?? 0
        self.isCharging = try c.decodeIfPresent(Bool.self, forKey: .isCharging) ?? false
        self.isPluggedIn = try c.decodeIfPresent(Bool.self, forKey: .isPluggedIn) ?? false
        self.isCharged = try c.decodeIfPresent(Bool.self, forKey: .isCharged) ?? false
        self.optimizedChargingEngaged = try c.decodeIfPresent(Bool.self, forKey: .optimizedChargingEngaged) ?? false
        self.powerSource = try c.decodeIfPresent(String.self, forKey: .powerSource)
        self.timeRemainingMinutes = try c.decodeIfPresent(Int.self, forKey: .timeRemainingMinutes)
        self.healthRatio = try c.decodeIfPresent(Double.self, forKey: .healthRatio)
        self.cycleCount = try c.decodeIfPresent(Int.self, forKey: .cycleCount)
        self.currentCapacityMAh = try c.decodeIfPresent(Int.self, forKey: .currentCapacityMAh)
        self.maxCapacityMAh = try c.decodeIfPresent(Int.self, forKey: .maxCapacityMAh)
        self.designCapacityMAh = try c.decodeIfPresent(Int.self, forKey: .designCapacityMAh)
        self.temperatureC = try c.decodeIfPresent(Double.self, forKey: .temperatureC)
        self.powerWatts = try c.decodeIfPresent(Double.self, forKey: .powerWatts)
        self.voltageV = try c.decodeIfPresent(Double.self, forKey: .voltageV)
        self.amperageA = try c.decodeIfPresent(Double.self, forKey: .amperageA)
        self.adapterWatts = try c.decodeIfPresent(Int.self, forKey: .adapterWatts)
        self.adapterPowerWatts = try c.decodeIfPresent(Double.self, forKey: .adapterPowerWatts)
        self.adapterVoltageV = try c.decodeIfPresent(Double.self, forKey: .adapterVoltageV)
        self.adapterCurrentMA = try c.decodeIfPresent(Int.self, forKey: .adapterCurrentMA)
        self.topProcesses = try c.decodeIfPresent([ProcessEntry].self, forKey: .topProcesses) ?? []
    }
}

public struct SensorReading: Codable, Sendable, Equatable {
    public var key: String
    public var name: String
    public var value: Double
    public var unit: String

    public init(key: String, name: String, value: Double, unit: String) {
        self.key = key
        self.name = name
        self.value = value
        self.unit = unit
    }
}

public struct FanReading: Codable, Sendable, Equatable {
    public var id: Int
    public var name: String
    public var rpm: Double
    public var minRPM: Double
    public var maxRPM: Double
    public var mode: Int // 0 = auto, 1 = forced, -1 = unknown

    public init(id: Int, name: String, rpm: Double, minRPM: Double, maxRPM: Double, mode: Int = 0) {
        self.id = id
        self.name = name
        self.rpm = rpm
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.mode = mode
    }
}

public struct SensorsSnapshot: Codable, Sendable, Equatable {
    public var temperatures: [SensorReading]
    public var voltages: [SensorReading]
    public var currents: [SensorReading]
    public var powers: [SensorReading]
    public var fans: [FanReading]
    public var hottestCPUC: Double?
    public var sampledAtMonotonic: Double?
    public var selectedSensorKey: String?
    public var selectedSensorName: String?
    public var selectedSensorValue: Double?

    public init(
        temperatures: [SensorReading] = [],
        voltages: [SensorReading] = [],
        currents: [SensorReading] = [],
        powers: [SensorReading] = [],
        fans: [FanReading] = [],
        hottestCPUC: Double? = nil,
        sampledAtMonotonic: Double? = nil,
        selectedSensorKey: String? = nil,
        selectedSensorName: String? = nil,
        selectedSensorValue: Double? = nil
    ) {
        self.temperatures = temperatures
        self.voltages = voltages
        self.currents = currents
        self.powers = powers
        self.fans = fans
        self.hottestCPUC = hottestCPUC
        self.sampledAtMonotonic = sampledAtMonotonic
        self.selectedSensorKey = selectedSensorKey
        self.selectedSensorName = selectedSensorName
        self.selectedSensorValue = selectedSensorValue
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.temperatures = try c.decodeIfPresent([SensorReading].self, forKey: .temperatures) ?? []
        self.voltages = try c.decodeIfPresent([SensorReading].self, forKey: .voltages) ?? []
        self.currents = try c.decodeIfPresent([SensorReading].self, forKey: .currents) ?? []
        self.powers = try c.decodeIfPresent([SensorReading].self, forKey: .powers) ?? []
        self.fans = try c.decodeIfPresent([FanReading].self, forKey: .fans) ?? []
        self.hottestCPUC = try c.decodeIfPresent(Double.self, forKey: .hottestCPUC)
        self.sampledAtMonotonic = try c.decodeIfPresent(Double.self, forKey: .sampledAtMonotonic)
        self.selectedSensorKey = try c.decodeIfPresent(String.self, forKey: .selectedSensorKey)
        self.selectedSensorName = try c.decodeIfPresent(String.self, forKey: .selectedSensorName)
        self.selectedSensorValue = try c.decodeIfPresent(Double.self, forKey: .selectedSensorValue)
    }
}

public struct WorldClockEntry: Codable, Sendable, Equatable {
    public var id: String
    public var label: String
    public var timeZoneIdentifier: String
    public var calendarIdentifier: String
    public var enabled: Bool
    public var formattedValue: String
    public var formattedTime: String
    public var formattedDate: String
    public var utcOffsetSeconds: Int

    public init(
        id: String,
        label: String,
        timeZoneIdentifier: String,
        calendarIdentifier: String = "gregorian",
        enabled: Bool = true,
        formattedValue: String = "",
        formattedTime: String,
        formattedDate: String,
        utcOffsetSeconds: Int
    ) {
        self.id = id
        self.label = label
        self.timeZoneIdentifier = timeZoneIdentifier
        self.calendarIdentifier = calendarIdentifier
        self.enabled = enabled
        self.formattedValue = formattedValue.isEmpty ? formattedTime : formattedValue
        self.formattedTime = formattedTime
        self.formattedDate = formattedDate
        self.utcOffsetSeconds = utcOffsetSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.label = try c.decode(String.self, forKey: .label)
        self.timeZoneIdentifier = try c.decode(String.self, forKey: .timeZoneIdentifier)
        self.calendarIdentifier = try c.decodeIfPresent(String.self, forKey: .calendarIdentifier) ?? "gregorian"
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let ft = try c.decodeIfPresent(String.self, forKey: .formattedTime) ?? ""
        self.formattedTime = ft
        self.formattedValue = try c.decodeIfPresent(String.self, forKey: .formattedValue) ?? ft
        self.formattedDate = try c.decodeIfPresent(String.self, forKey: .formattedDate) ?? ""
        self.utcOffsetSeconds = try c.decodeIfPresent(Int.self, forKey: .utcOffsetSeconds) ?? 0
    }
}

public struct ClockSnapshot: Codable, Sendable, Equatable {
    public var timestamp: TimeInterval
    public var clocks: [WorldClockEntry]

    public init(timestamp: TimeInterval = Date().timeIntervalSince1970, clocks: [WorldClockEntry] = []) {
        self.timestamp = timestamp
        self.clocks = clocks
    }
}

public struct BluetoothDeviceEntry: Codable, Sendable, Equatable {
    public var address: String
    public var name: String
    public var isConnected: Bool
    public var batteryPercent: Int?

    public init(address: String, name: String, isConnected: Bool, batteryPercent: Int? = nil) {
        self.address = address
        self.name = name
        self.isConnected = isConnected
        self.batteryPercent = batteryPercent
    }
}

public struct BluetoothSnapshot: Codable, Sendable, Equatable {
    public var devices: [BluetoothDeviceEntry]

    public init(devices: [BluetoothDeviceEntry] = []) {
        self.devices = devices
    }
}

public struct TelemetrySnapshot: Codable, Sendable, Equatable {
    public var timestamp: TimeInterval
    public var hostname: String
    public var macModel: String
    public var osVersion: String
    public var architecture: String

    public var cpu: CPUSnapshot?
    public var gpu: GPUSnapshot?
    public var ram: RAMSnapshot?
    public var disk: DiskSnapshot?
    public var net: NetSnapshot?
    public var battery: BatterySnapshot?
    public var sensors: SensorsSnapshot?
    public var clock: ClockSnapshot?
    public var bluetooth: BluetoothSnapshot?

    public init(
        timestamp: TimeInterval = Date().timeIntervalSince1970,
        hostname: String = SystemMetadata.hostname,
        macModel: String = SystemMetadata.macModel,
        osVersion: String = SystemMetadata.osVersion,
        architecture: String = SystemMetadata.architecture,
        cpu: CPUSnapshot? = nil,
        gpu: GPUSnapshot? = nil,
        ram: RAMSnapshot? = nil,
        disk: DiskSnapshot? = nil,
        net: NetSnapshot? = nil,
        battery: BatterySnapshot? = nil,
        sensors: SensorsSnapshot? = nil,
        clock: ClockSnapshot? = nil,
        bluetooth: BluetoothSnapshot? = nil
    ) {
        self.timestamp = timestamp
        self.hostname = hostname
        self.macModel = macModel
        self.osVersion = osVersion
        self.architecture = architecture
        self.cpu = cpu
        self.gpu = gpu
        self.ram = ram
        self.disk = disk
        self.net = net
        self.battery = battery
        self.sensors = sensors
        self.clock = clock
        self.bluetooth = bluetooth
    }
}

public enum SystemMetadata {
    public static let hostname: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName

    public static let macModel: String = {
        var size: size_t = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        return String(cString: buf)
    }()

    public static let osVersion: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }()

    public static let architecture: String = {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }()

    public static let physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    public static let activeProcessorCount: Int = ProcessInfo.processInfo.activeProcessorCount
}

/// Thread-safe snapshot store with compact float ring buffers for menu bar & popover sparklines.
/// Replaces the legacy LevelDB + per-view duplicated ChartView buffers.
public final class TelemetrySnapshotStore: @unchecked Sendable {
    public static let shared = TelemetrySnapshotStore()

    public typealias Listener = @Sendable (TelemetrySnapshot) -> Void

    private let lock = NSLock()
    private var _snapshot = TelemetrySnapshot()
    private var _series: [String: RingBuffer<Float>] = [:]
    private var _listeners: [UUID: Listener] = [:]
    private let sparklineCapacity = 60

    public init() {}

    public var snapshot: TelemetrySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return _snapshot
    }

    public func update(_ mutate: (inout TelemetrySnapshot) -> Void) {
        update(mutate, series: [])
    }

    public func update(_ mutate: (inout TelemetrySnapshot) -> Void, series: [(String, Float)]) {
        lock.lock()
        _snapshot.timestamp = Date().timeIntervalSince1970
        mutate(&_snapshot)
        for (key, value) in series where value.isFinite {
            if var buf = _series[key] {
                buf.push(value)
                _series[key] = buf
            } else {
                var buf = RingBuffer<Float>(capacity: sparklineCapacity, repeating: 0)
                buf.push(value)
                _series[key] = buf
            }
        }
        let current = _snapshot
        let listeners = Array(_listeners.values)
        lock.unlock()

        for listener in listeners {
            listener(current)
        }
    }

    public func recordSeries(_ key: String, value: Float) {
        guard value.isFinite else { return }
        lock.lock()
        if var buf = _series[key] {
            buf.push(value)
            _series[key] = buf
        } else {
            var buf = RingBuffer<Float>(capacity: sparklineCapacity, repeating: 0)
            buf.push(value)
            _series[key] = buf
        }
        lock.unlock()
    }

    public func series(_ key: String) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return _series[key]?.toArray() ?? []
    }

    public func seriesStats(_ key: String) -> (min: Float, max: Float, mean: Float)? {
        lock.lock()
        defer { lock.unlock() }
        return _series[key]?.stats()
    }

    @discardableResult
    public func addListener(_ listener: @escaping Listener) -> UUID {
        let id = UUID()
        lock.lock()
        _listeners[id] = listener
        lock.unlock()
        return id
    }

    public func removeListener(_ id: UUID) {
        lock.lock()
        _listeners.removeValue(forKey: id)
        lock.unlock()
    }

    public func encodeModuleJSON(_ module: ModuleID, encoder: JSONEncoder = TelemetrySnapshotStore.defaultEncoder) -> Data? {
        let snap = snapshot
        switch module {
        case .cpu: return snap.cpu.flatMap { try? encoder.encode($0) }
        case .gpu: return snap.gpu.flatMap { try? encoder.encode($0) }
        case .ram: return snap.ram.flatMap { try? encoder.encode($0) }
        case .disk: return snap.disk.flatMap { try? encoder.encode($0) }
        case .net: return snap.net.flatMap { try? encoder.encode($0) }
        case .battery: return snap.battery.flatMap { try? encoder.encode($0) }
        case .sensors: return snap.sensors.flatMap { try? encoder.encode($0) }
        case .clock: return snap.clock.flatMap { try? encoder.encode($0) }
        case .bluetooth: return snap.bluetooth.flatMap { try? encoder.encode($0) }
        }
    }

    public static let defaultEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()
}
