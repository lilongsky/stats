import AppKit
import CoreLocation
import CoreWLAN
import Darwin
import Foundation
import Network
import StatCore
import SystemConfiguration

public final class NetProbe: @unchecked Sendable {
    private struct InterfaceMeta {
        var displayName: String
        var connectionType: String
        var isWiFi: Bool
        var macAddress: String?
    }

    private final class CallbackBox: @unchecked Sendable {
        weak var owner: NetProbe?
        init(owner: NetProbe) {
            self.owner = owner
        }
    }

    private final class WiFiEventBridge: NSObject, CWEventDelegate, @unchecked Sendable {
        weak var owner: NetProbe?
        init(owner: NetProbe) {
            self.owner = owner
        }
        func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
            owner?.invalidateConnectionCaches()
        }
    }

    private final class LocationAuthBridge: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
        weak var owner: NetProbe?
        var manager: CLLocationManager?

        init(owner: NetProbe) {
            self.owner = owner
        }

        func requestOrOpenSettings() {
            if manager == nil {
                let mgr = CLLocationManager()
                mgr.delegate = self
                manager = mgr
            }
            guard let mgr = manager else { return }
            switch mgr.authorizationStatus {
            case .notDetermined:
                NSApp.activate(ignoringOtherApps: true)
                mgr.requestWhenInUseAuthorization()
            case .denied, .restricted:
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                    NSWorkspace.shared.open(url)
                }
            case .authorizedAlways, .authorizedWhenInUse:
                owner?.invalidateConnectionCaches()
                owner?.onAsyncUpdate?()
            @unknown default:
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                    NSWorkspace.shared.open(url)
                }
            }
        }

        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            owner?.invalidateConnectionCaches()
            owner?.onAsyncUpdate?()
        }
    }

    private let lock = NSLock()
    private let scQueue = DispatchQueue(label: "eu.exelban.StatNext.net.sc", qos: .utility)
    private var dynamicStore: SCDynamicStore?
    private var callbackBox: Unmanaged<CallbackBox>?
    private var wifiEventBridge: WiFiEventBridge?
    private var locationAuthBridge: LocationAuthBridge?

    // Push-updated cached metadata (zero per-tick SCDynamicStore IPC).
    private var primaryInterface = "en0"
    private var physicalInterface = "en0"
    private var cachedVPNFromSC = false
    private var cachedGatewayIPv4: String?
    private var cachedDNSServers: [String] = []
    private var interfaceMetaMap: [String: InterfaceMeta] = [:]
    private var hardwareInterfaces: Set<String> = []
    private var lastTrackedLocalIPv4: String?

    // Byte counter delta state.
    private var trackedInterface = ""
    private var prevRawRx: UInt64 = 0
    private var prevRawTx: UInt64 = 0
    private var prevUsed64Bit = false
    private var totalRxBytes: UInt64 = 0
    private var totalTxBytes: UInt64 = 0
    private var peakRxBytesPerSec: Double = 0
    private var peakTxBytesPerSec: Double = 0
    private var lastSampleTime: Double = -1000
    private var hasCounterBaseline = false

    // Throttled CoreWLAN state.
    private var lastWiFiInterface = ""
    private var lastWiFiRefreshTime: Double = -1000
    private var cachedSSID: String?
    private var cachedWiFiStandard: String?
    private var cachedWiFiChannel: String?
    private var cachedWiFiRSSI: Int?
    private var cachedWiFiNoise: Int?
    private var cachedWiFiSecurity: String?
    private var cachedWiFiCountryCode: String?
    private var cachedLinkSpeedMbps: Double?

    // On-demand latency/jitter probe (NWConnection TCP connect RTT, zero subprocesses).
    private let netQueue = DispatchQueue(label: "eu.exelban.StatNext.net.probe", qos: .utility)
    private var latencyInFlight = false
    private var lastLatencyProbeTime: Double = -1000
    private var latencySamples: [Double] = []
    private var cachedLatencyMs: Double?
    private var cachedJitterMs: Double?
    private var cachedReachable: Bool?

    // On-demand per-app network traffic (zero overhead when popover/dashboard closed).
    private let netProcQueue = DispatchQueue(label: "eu.exelban.StatNext.net.proc", qos: .utility)
    private var netProcInFlight = false
    private var lastNetProcAttemptTime: Double = -1000
    private var lastNetProcSuccessTime: Double = -1000
    private var consecutiveNetProcFailures = 0
    private var hasNetProcDelta = false
    private var prevNetProcState: [Int32: (rx: UInt64, tx: UInt64, lastActive: Double)] = [:]
    private var cachedTopProcesses: [NetworkProcessEntry] = []

    // On-demand public IP lookup (ephemeral URLSession, cached 5 min on success, 15s retry on failure).
    private var publicIPInFlight = false
    private var lastPublicIPAttemptTime: Double = -1000
    private var lastPublicIPSuccessTime: Double = -1000
    private var cachedPublicIPv4: String?
    private var cachedPublicIPv6: String?
    private var cachedPublicIPCountry: String?
    private var _onAsyncUpdate: (@Sendable () -> Void)?

    public var onAsyncUpdate: (@Sendable () -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onAsyncUpdate
        }
        set {
            lock.lock()
            _onAsyncUpdate = newValue
            lock.unlock()
        }
    }
    private let ipSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 4.0
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    public init() {}

    deinit {
        stop()
    }

    public func start() {
        lock.lock()
        guard dynamicStore == nil else {
            lock.unlock()
            return
        }
        let box = CallbackBox(owner: self)
        let unmanaged = Unmanaged.passRetained(box)
        var context = SCDynamicStoreContext(
            version: 0,
            info: unmanaged.toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        guard let store = SCDynamicStoreCreate(
            kCFAllocatorDefault,
            "eu.exelban.StatNext.net" as CFString,
            NetProbe.dynamicStoreCallback,
            &context
        ) else {
            unmanaged.release()
            lock.unlock()
            return
        }
        dynamicStore = store
        callbackBox = unmanaged
        lock.unlock()

        // Initial seed once on start (thereafter strictly push-driven).
        refreshNetworkMetadata(store: store)

        let keys: [CFString] = [
            "State:/Network/Global/IPv4" as CFString,
            "Setup:/Network/Global/IPv4" as CFString,
            "State:/Network/Global/DNS" as CFString,
        ]
        let patterns: [CFString] = [
            "State:/Network/Service/.*/IPv4" as CFString,
        ]
        SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray)
        SCDynamicStoreSetDispatchQueue(store, scQueue)

        let bridge = WiFiEventBridge(owner: self)
        lock.lock()
        wifiEventBridge = bridge
        lock.unlock()
        let wifiClient = CWWiFiClient.shared()
        wifiClient.delegate = bridge
        try? wifiClient.startMonitoringEvent(with: .ssidDidChange)
    }

    public func stop() {
        lock.lock()
        let store = dynamicStore
        let unmanaged = callbackBox
        let bridge = wifiEventBridge
        let locBridge = locationAuthBridge
        dynamicStore = nil
        callbackBox = nil
        wifiEventBridge = nil
        locationAuthBridge = nil
        lock.unlock()

        if let locBridge {
            let cleanup = {
                locBridge.manager?.delegate = nil
                locBridge.manager = nil
                locBridge.owner = nil
            }
            if Thread.isMainThread {
                cleanup()
            } else {
                DispatchQueue.main.async(execute: cleanup)
            }
        }

        if bridge != nil {
            let wifiClient = CWWiFiClient.shared()
            try? wifiClient.stopMonitoringEvent(with: .ssidDidChange)
            if wifiClient.delegate === bridge {
                wifiClient.delegate = nil
            }
        }

        guard let store else {
            unmanaged?.release()
            return
        }

        SCDynamicStoreSetDispatchQueue(store, nil)
        SCDynamicStoreSetNotificationKeys(store, nil, nil)

        if let unmanaged {
            scQueue.async {
                unmanaged.takeUnretainedValue().owner = nil
                unmanaged.release()
            }
        }
    }

    public func resetCounterBaseline() {
        lock.lock()
        hasCounterBaseline = false
        prevUsed64Bit = false
        lock.unlock()
    }

    public func requestLocationPermission() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let bridge: LocationAuthBridge
            self.lock.lock()
            if let existing = self.locationAuthBridge {
                bridge = existing
            } else {
                bridge = LocationAuthBridge(owner: self)
                self.locationAuthBridge = bridge
            }
            self.lock.unlock()
            bridge.requestOrOpenSettings()
        }
    }

    public func invalidateConnectionCaches() {
        lock.lock()
        lastWiFiRefreshTime = -1000
        cachedSSID = nil
        cachedWiFiStandard = nil
        cachedWiFiChannel = nil
        cachedWiFiRSSI = nil
        cachedWiFiNoise = nil
        cachedWiFiSecurity = nil
        cachedWiFiCountryCode = nil
        cachedLinkSpeedMbps = nil
        cachedPublicIPv4 = nil
        cachedPublicIPv6 = nil
        cachedPublicIPCountry = nil
        lastPublicIPSuccessTime = -1000
        lastPublicIPAttemptTime = -1000
        cachedLatencyMs = nil
        cachedJitterMs = nil
        latencySamples.removeAll()
        lock.unlock()
    }

    public func mergeAsyncState(into snapshot: inout NetSnapshot, includeProcesses: Bool) {
        lock.lock()
        snapshot.latencyMs = cachedLatencyMs
        snapshot.jitterMs = cachedJitterMs
        snapshot.internetReachable = snapshot.isUp ? cachedReachable : false
        snapshot.publicIPv4 = cachedPublicIPv4
        snapshot.publicIPv6 = cachedPublicIPv6
        snapshot.publicIPCountry = cachedPublicIPCountry
        snapshot.topProcesses = includeProcesses ? cachedTopProcesses : []
        lock.unlock()
    }

    public func resetTotals() {
        lock.lock()
        totalRxBytes = 0
        totalTxBytes = 0
        peakRxBytesPerSec = 0
        peakTxBytesPerSec = 0
        lock.unlock()
    }

    public func forceRefreshPublicIP() {
        lock.lock()
        lastPublicIPAttemptTime = -1000
        lastPublicIPSuccessTime = -1000
        let hasV6 = cachedPublicIPv6 != nil
        lock.unlock()
        startPublicIPFetch(fetchIPv6: true || hasV6)
    }

    public func sample(demand: DemandFlags, combineProcesses: Bool = true) -> NetSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        let popoverOpen = demand.contains(.popoverOpen)
        let processesRequested = demand.contains(.processesRequested)

        lock.lock()
        let scPrimary = primaryInterface
        let scPhysical = physicalInterface
        let scVPN = cachedVPNFromSC
        let gatewayIP = cachedGatewayIPv4
        let dnsServers = cachedDNSServers
        let metaMap = interfaceMetaMap
        let hwIfaces = hardwareInterfaces
        lock.unlock()

        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else {
            return NetSnapshot(interfaceName: scPrimary, displayName: metaMap[scPrimary]?.displayName ?? scPrimary)
        }
        defer { freeifaddrs(ifap) }

        var rawRxByIface: [String: UInt64] = [:]
        var rawTxByIface: [String: UInt64] = [:]
        var baudByIface: [String: UInt64] = [:]
        var upByIface: [String: Bool] = [:]
        var p2pByIface: [String: Bool] = [:]
        var ipv4ByIface: [String: String] = [:]
        var ipv6ByIface: [String: String] = [:]
        var vpnTunnelWithIPv4 = false

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let addr = current.pointee
            let name = String(cString: addr.ifa_name)
            let flags = Int32(addr.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            let isP2P = (flags & IFF_POINTOPOINT) != 0

            if let sa = addr.ifa_addr {
                let family = Int32(sa.pointee.sa_family)
                if family == AF_LINK, let dataPtr = addr.ifa_data {
                    let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                    rawRxByIface[name] = UInt64(data.ifi_ibytes)
                    rawTxByIface[name] = UInt64(data.ifi_obytes)
                    baudByIface[name] = UInt64(data.ifi_baudrate)
                    upByIface[name] = isUp
                    p2pByIface[name] = isP2P
                } else if family == AF_INET, !isLoopback {
                    if let ip = Self.formatIPAddress(sa) {
                        ipv4ByIface[name] = ip
                        if Self.isVPNInterfaceName(name) && isUp {
                            vpnTunnelWithIPv4 = true
                        }
                    }
                } else if family == AF_INET6, !isLoopback {
                    if let ip = Self.formatIPAddress(sa) {
                        let isLinkLocal = ip.lowercased().hasPrefix("fe80:")
                        if ipv6ByIface[name] == nil || (!isLinkLocal && (ipv6ByIface[name]?.lowercased().hasPrefix("fe80:") == true)) {
                            ipv6ByIface[name] = ip
                        }
                    }
                }
            }

            ptr = addr.ifa_next
        }

        let activeInterface = Self.selectActiveInterface(
            scPrimary: scPrimary,
            scPhysical: scPhysical,
            upByIface: upByIface,
            ipv4ByIface: ipv4ByIface,
            pointToPointByIface: p2pByIface,
            hardwareInterfaces: hwIfaces
        )

        let meta = metaMap[activeInterface]
        let isWiFi = meta?.isWiFi ?? false
        let displayName = meta?.displayName ?? activeInterface
        let connType = meta?.connectionType ?? (Self.isVPNInterfaceName(activeInterface) ? "VPN" : nil)
        let macAddr = meta?.macAddress
        let isUp = upByIface[activeInterface] ?? false
        let counters64 = Self.read64BitInterfaceBytes(interfaceName: activeInterface)
        let used64Bit = (counters64 != nil)
        let currRx = counters64?.rx ?? rawRxByIface[activeInterface] ?? 0
        let currTx = counters64?.tx ?? rawTxByIface[activeInterface] ?? 0
        let vpnActive = scVPN || vpnTunnelWithIPv4 || Self.isVPNInterfaceName(scPrimary)
        let localIPv4 = ipv4ByIface[activeInterface]

        var rxRate = 0.0
        var txRate = 0.0
        var peakRx = 0.0
        var peakTx = 0.0
        var cumulativeRx: UInt64 = 0
        var cumulativeTx: UInt64 = 0

        lock.lock()
        let dt = now - lastSampleTime
        let ipChanged = (lastTrackedLocalIPv4 != nil && lastTrackedLocalIPv4 != localIPv4)
        let ifaceChanged = (trackedInterface != activeInterface)
        // Also ensure initial route/IP change check isn't duplicated:
        if ifaceChanged || ipChanged {
            lastTrackedLocalIPv4 = localIPv4
            lastWiFiRefreshTime = -1000
            cachedPublicIPv4 = nil
            cachedPublicIPv6 = nil
            cachedPublicIPCountry = nil
            lastPublicIPSuccessTime = -1000
            lastPublicIPAttemptTime = -1000
            cachedLatencyMs = nil
            cachedJitterMs = nil
            latencySamples.removeAll()
        } else if lastTrackedLocalIPv4 == nil && localIPv4 != nil {
            lastTrackedLocalIPv4 = localIPv4
        }

        if ifaceChanged || !hasCounterBaseline || used64Bit != prevUsed64Bit || dt <= 0 || dt > 3600.0 {
            trackedInterface = activeInterface
            prevRawRx = currRx
            prevRawTx = currTx
            prevUsed64Bit = used64Bit
            hasCounterBaseline = true
            lastSampleTime = now
            cumulativeRx = totalRxBytes
            cumulativeTx = totalTxBytes
            peakRx = peakRxBytesPerSec
            peakTx = peakTxBytesPerSec
        } else if dt > 0.05 {
            let dRx: UInt64
            let dTx: UInt64
            if used64Bit {
                dRx = currRx >= prevRawRx ? (currRx - prevRawRx) : 0
                dTx = currTx >= prevRawTx ? (currTx - prevRawTx) : 0
            } else {
                dRx = Self.u32CounterDelta(previous: prevRawRx, current: currRx)
                dTx = Self.u32CounterDelta(previous: prevRawTx, current: currTx)
            }
            let maxBytesPerSec = 10_000_000_000.0 // 10 GB/s sanity clamp on counter reset
            let candidateRx = Double(dRx) / dt
            let candidateTx = Double(dTx) / dt
            if candidateRx <= maxBytesPerSec && candidateTx <= maxBytesPerSec {
                rxRate = candidateRx
                txRate = candidateTx
                totalRxBytes &+= dRx
                totalTxBytes &+= dTx
                if rxRate > peakRxBytesPerSec { peakRxBytesPerSec = rxRate }
                if txRate > peakTxBytesPerSec { peakTxBytesPerSec = txRate }
            }
            prevRawRx = currRx
            prevRawTx = currTx
            prevUsed64Bit = used64Bit
            lastSampleTime = now
            cumulativeRx = totalRxBytes
            cumulativeTx = totalTxBytes
            peakRx = peakRxBytesPerSec
            peakTx = peakTxBytesPerSec
        } else {
            prevRawRx = currRx
            prevRawTx = currTx
            prevUsed64Bit = used64Bit
            hasCounterBaseline = true
            lastSampleTime = now
            cumulativeRx = totalRxBytes
            cumulativeTx = totalTxBytes
            peakRx = peakRxBytesPerSec
            peakTx = peakTxBytesPerSec
        }
        lock.unlock()

        let wifi = readWiFiDetailsIfDue(
            interfaceName: activeInterface,
            isWiFi: isWiFi,
            popoverOpen: popoverOpen,
            now: now
        )

        var linkSpeed = wifi.linkSpeedMbps
        if linkSpeed == nil, let baud = baudByIface[activeInterface], baud > 0 && baud < UInt64(UInt32.max) {
            linkSpeed = Double(baud) / 1_000_000.0
        }

        if popoverOpen && isUp {
            probeLatencyIfDue(now: now)
            let hasGlobalV6 = (ipv6ByIface[activeInterface]?.lowercased().hasPrefix("fe80:") == false)
            refreshPublicIPIfDue(now: now, fetchIPv6: hasGlobalV6)
        }

        if processesRequested {
            sampleNetProcessesIfDue(now: now, combineProcesses: combineProcesses)
        } else {
            lock.lock()
            if !prevNetProcState.isEmpty && (now - lastNetProcSuccessTime) > 15.0 {
                prevNetProcState.removeAll()
                hasNetProcDelta = false
                cachedTopProcesses.removeAll()
            }
            lock.unlock()
        }

        lock.lock()
        let lat = cachedLatencyMs
        let jit = cachedJitterMs
        let reach = isUp ? cachedReachable : false
        let pubV4 = cachedPublicIPv4
        let pubV6 = cachedPublicIPv6
        let pubCC = cachedPublicIPCountry
        let topProcs = processesRequested ? cachedTopProcesses : []
        lock.unlock()

        return NetSnapshot(
            interfaceName: activeInterface,
            displayName: displayName,
            connectionType: connType,
            macAddress: macAddr,
            isUp: isUp,
            isWiFi: isWiFi,
            ssid: wifi.ssid,
            wifiStandard: wifi.standard,
            wifiChannel: wifi.channel,
            wifiRSSI: wifi.rssi,
            wifiNoise: wifi.noise,
            wifiSecurity: wifi.security,
            wifiCountryCode: wifi.countryCode,
            localIPv4: ipv4ByIface[activeInterface],
            localIPv6: ipv6ByIface[activeInterface],
            gatewayIPv4: gatewayIP,
            dnsServers: dnsServers,
            publicIPv4: pubV4,
            publicIPv6: pubV6,
            publicIPCountry: pubCC,
            rxBytesPerSec: rxRate,
            txBytesPerSec: txRate,
            peakRxBytesPerSec: peakRx,
            peakTxBytesPerSec: peakTx,
            totalRxBytes: cumulativeRx,
            totalTxBytes: cumulativeTx,
            linkSpeedMbps: linkSpeed,
            latencyMs: lat,
            jitterMs: jit,
            internetReachable: reach,
            vpnActive: vpnActive,
            topProcesses: topProcs
        )
    }

    // MARK: - Push-Driven SCDynamicStore Metadata Refresh

    private func refreshNetworkMetadata(store: SCDynamicStore) {
        var newPrimary = "en0"
        var newPhysical = "en0"
        var vpn = false
        var gateway: String?
        var primaryServiceID: String?
        var physicalServiceID: String?

        if let globalState = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
            if let primary = globalState["PrimaryInterface"] as? String, !primary.isEmpty {
                newPrimary = primary
                newPhysical = primary
                if Self.isVPNInterfaceName(primary) {
                    vpn = true
                }
            }
            if let router = globalState["Router"] as? String, !router.isEmpty {
                gateway = router
            }
            if let sid = globalState["PrimaryService"] as? String, !sid.isEmpty {
                primaryServiceID = sid
            }
        }

        if Self.isVPNInterfaceName(newPrimary),
           let setupState = SCDynamicStoreCopyValue(store, "Setup:/Network/Global/IPv4" as CFString) as? [String: Any],
           let serviceOrder = setupState["ServiceOrder"] as? [String] {
            for serviceID in serviceOrder {
                let stateKey = "State:/Network/Service/\(serviceID)/IPv4" as CFString
                guard let sv4 = SCDynamicStoreCopyValue(store, stateKey) as? [String: Any],
                      sv4["Router"] != nil,
                      let ifaceName = sv4["InterfaceName"] as? String,
                      !ifaceName.isEmpty,
                      !Self.isVPNInterfaceName(ifaceName) else {
                    continue
                }
                newPhysical = ifaceName
                physicalServiceID = serviceID
                if let router = sv4["Router"] as? String, !router.isEmpty {
                    gateway = router
                }
                break
            }
        }

        var dns: [String] = []
        if let sid = physicalServiceID ?? primaryServiceID,
           let svcDNS = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(sid)/DNS" as CFString) as? [String: Any],
           let addrs = svcDNS["ServerAddresses"] as? [String] {
            dns = addrs
        } else if let globalDNS = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any],
                  let addrs = globalDNS["ServerAddresses"] as? [String] {
            dns = addrs
        }

        var map: [String: InterfaceMeta] = [:]
        var hwSet: Set<String> = []
        if let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for iface in interfaces {
                guard let bsd = SCNetworkInterfaceGetBSDName(iface) as String? else { continue }
                let display = (SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?) ?? bsd
                let type = SCNetworkInterfaceGetInterfaceType(iface)
                let isWiFi = (type == kSCNetworkInterfaceTypeIEEE80211)
                let connType: String
                if type == kSCNetworkInterfaceTypeIEEE80211 {
                    connType = "Wi-Fi"
                    hwSet.insert(bsd)
                } else if type == kSCNetworkInterfaceTypeEthernet {
                    connType = "Ethernet"
                    hwSet.insert(bsd)
                } else if type == kSCNetworkInterfaceTypeBluetooth {
                    connType = "Bluetooth"
                } else if type == kSCNetworkInterfaceTypeWWAN {
                    connType = "Cellular"
                } else {
                    connType = "Network"
                }
                let mac = SCNetworkInterfaceGetHardwareAddressString(iface) as String?
                map[bsd] = InterfaceMeta(displayName: display, connectionType: connType, isWiFi: isWiFi, macAddress: mac)
            }
        }

        lock.lock()
        let routeChanged = (primaryInterface != newPrimary || physicalInterface != newPhysical || cachedGatewayIPv4 != gateway)
        primaryInterface = newPrimary
        physicalInterface = newPhysical
        cachedVPNFromSC = vpn
        cachedGatewayIPv4 = gateway
        cachedDNSServers = dns
        interfaceMetaMap = map
        hardwareInterfaces = hwSet
        if routeChanged {
            lastWiFiRefreshTime = -1000
            cachedPublicIPv4 = nil
            cachedPublicIPv6 = nil
            cachedPublicIPCountry = nil
            lastPublicIPSuccessTime = -1000
            lastPublicIPAttemptTime = -1000
            cachedLatencyMs = nil
            cachedJitterMs = nil
            latencySamples.removeAll()
        }
        lock.unlock()
    }

    // MARK: - Throttled CoreWLAN Refresh

    private struct WiFiDetails {
        var ssid: String?
        var standard: String?
        var channel: String?
        var rssi: Int?
        var noise: Int?
        var security: String?
        var countryCode: String?
        var linkSpeedMbps: Double?
    }

    private func readWiFiDetailsIfDue(
        interfaceName: String,
        isWiFi: Bool,
        popoverOpen: Bool,
        now: Double
    ) -> WiFiDetails {
        lock.lock()
        let ifaceChanged = (interfaceName != lastWiFiInterface)
        let shouldRefresh = ifaceChanged || (popoverOpen && (now - lastWiFiRefreshTime) >= 10.0)
        if !shouldRefresh {
            let details = isWiFi
                ? WiFiDetails(
                    ssid: cachedSSID,
                    standard: cachedWiFiStandard,
                    channel: cachedWiFiChannel,
                    rssi: cachedWiFiRSSI,
                    noise: cachedWiFiNoise,
                    security: cachedWiFiSecurity,
                    countryCode: cachedWiFiCountryCode,
                    linkSpeedMbps: cachedLinkSpeedMbps
                )
                : WiFiDetails()
            lock.unlock()
            return details
        }
        lastWiFiInterface = interfaceName
        lastWiFiRefreshTime = now
        if !isWiFi {
            cachedSSID = nil
            cachedWiFiStandard = nil
            cachedWiFiChannel = nil
            cachedWiFiRSSI = nil
            cachedWiFiNoise = nil
            cachedWiFiSecurity = nil
            cachedWiFiCountryCode = nil
            cachedLinkSpeedMbps = nil
            lock.unlock()
            return WiFiDetails()
        }
        lock.unlock()

        let cwIface = CWWiFiClient.shared().interface(withName: interfaceName)
        let ssid = cwIface?.ssid()
        let rate = cwIface.map { $0.transmitRate() }
        let validSpeed: Double? = (rate != nil && rate! > 0) ? rate : nil
        let rssi = cwIface.map { $0.rssiValue() }.flatMap { $0 != 0 ? $0 : nil }
        let noise = cwIface.map { $0.noiseMeasurement() }.flatMap { $0 != 0 ? $0 : nil }
        let standard = cwIface.flatMap { Self.formatPHYMode($0.activePHYMode()) }
        let security = cwIface.flatMap { Self.formatSecurity($0.security()) }
        let cc = cwIface?.countryCode()
        var channelStr: String?
        if let ch = cwIface?.wlanChannel() {
            let band: String
            switch ch.channelBand {
            case .band2GHz: band = "2.4 GHz"
            case .band5GHz: band = "5 GHz"
            case .band6GHz: band = "6 GHz"
            default: band = ""
            }
            let width: String
            switch ch.channelWidth {
            case .width20MHz: width = "20 MHz"
            case .width40MHz: width = "40 MHz"
            case .width80MHz: width = "80 MHz"
            case .width160MHz: width = "160 MHz"
            default: width = ""
            }
            let parts = [band, width].filter { !$0.isEmpty }
            channelStr = parts.isEmpty ? "\(ch.channelNumber)" : "\(ch.channelNumber) (\(parts.joined(separator: ", ")))"
        }

        lock.lock()
        cachedSSID = ssid
        cachedWiFiStandard = standard
        cachedWiFiChannel = channelStr
        cachedWiFiRSSI = rssi
        cachedWiFiNoise = noise
        cachedWiFiSecurity = security
        cachedWiFiCountryCode = cc
        cachedLinkSpeedMbps = validSpeed
        lock.unlock()
        return WiFiDetails(
            ssid: ssid,
            standard: standard,
            channel: channelStr,
            rssi: rssi,
            noise: noise,
            security: security,
            countryCode: cc,
            linkSpeedMbps: validSpeed
        )
    }

    // MARK: - On-Demand TCP RTT Latency & Jitter (Zero Subprocesses)

    private func probeLatencyIfDue(now: Double) {
        lock.lock()
        if latencyInFlight || (now - lastLatencyProbeTime) < 3.0 {
            lock.unlock()
            return
        }
        latencyInFlight = true
        lastLatencyProbeTime = now
        lock.unlock()

        measureTCPConnect(host: "223.5.5.5", port: 443) { [weak self] rttMs in
            guard let self else { return }
            if let rttMs {
                self.recordLatencyResult(rttMs: rttMs, reachable: true)
            } else {
                self.measureTCPConnect(host: "1.1.1.1", port: 443) { [weak self] fallbackMs in
                    self?.recordLatencyResult(rttMs: fallbackMs, reachable: fallbackMs != nil)
                }
            }
        }
    }

    private func measureTCPConnect(host: String, port: UInt16, completion: @escaping @Sendable (Double?) -> Void) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            completion(nil)
            return
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let start = ProcessInfo.processInfo.systemUptime
        final class OnceFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func tryFire() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if done { return false }
                done = true
                return true
            }
        }
        let once = OnceFlag()
        let finish: @Sendable (Double?) -> Void = { ms in
            guard once.tryFire() else { return }
            conn.cancel()
            completion(ms)
        }
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000.0
                finish(max(0.1, ms))
            case .failed, .cancelled:
                finish(nil)
            default:
                break
            }
        }
        conn.start(queue: netQueue)
        netQueue.asyncAfter(deadline: .now() + 2.0) {
            finish(nil)
        }
    }

    private func recordLatencyResult(rttMs: Double?, reachable: Bool) {
        lock.lock()
        latencyInFlight = false
        cachedReachable = reachable
        if let rttMs {
            latencySamples.append(rttMs)
            if latencySamples.count > 6 {
                latencySamples.removeFirst(latencySamples.count - 6)
            }
            cachedLatencyMs = rttMs
            if latencySamples.count >= 2 {
                var sum = 0.0
                for i in 1..<latencySamples.count {
                    sum += abs(latencySamples[i] - latencySamples[i - 1])
                }
                cachedJitterMs = sum / Double(latencySamples.count - 1)
            } else {
                cachedJitterMs = 0
            }
        } else {
            cachedLatencyMs = nil
            cachedJitterMs = nil
        }
        let callback = _onAsyncUpdate
        lock.unlock()
        callback?()
    }

    // MARK: - On-Demand Public IP Lookup (Cached 5 min on success, 15s retry on failure)

    private func refreshPublicIPIfDue(now: Double, fetchIPv6: Bool) {
        lock.lock()
        let hasCachedIP = (cachedPublicIPv4 != nil || cachedPublicIPv6 != nil)
        let retryCooldownPassed = (now - lastPublicIPAttemptTime) >= 15.0
        let ttlExpired = !hasCachedIP || (now - lastPublicIPSuccessTime) >= 300.0
        if publicIPInFlight || !retryCooldownPassed || !ttlExpired {
            lock.unlock()
            return
        }
        lastPublicIPAttemptTime = now
        lock.unlock()
        startPublicIPFetch(fetchIPv6: fetchIPv6)
    }

    private func startPublicIPFetch(fetchIPv6: Bool) {
        lock.lock()
        if publicIPInFlight {
            lock.unlock()
            return
        }
        publicIPInFlight = true
        lock.unlock()

        let group = DispatchGroup()
        var foundV4: String?
        var foundCountry: String?
        var foundV6: String?
        let resLock = NSLock()

        // Primary: legacy Stats endpoint returning {"ipv4","ipv6","country"}.
        if let url = URL(string: "https://api.mac-stats.com/ip") {
            group.enter()
            ipSession.dataTask(with: url) { data, _, _ in
                defer { group.leave() }
                guard let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                let v4 = (obj["ipv4"] as? String).flatMap { !$0.isEmpty && !$0.contains(":") ? $0 : nil }
                let v6 = (obj["ipv6"] as? String).flatMap { !$0.isEmpty && $0.contains(":") ? $0 : nil }
                let cc = (obj["country"] as? String).flatMap { !$0.isEmpty ? $0 : nil }
                resLock.lock()
                if let v4 { foundV4 = v4 }
                if let v6 { foundV6 = v6 }
                if let cc { foundCountry = cc }
                resLock.unlock()
            }.resume()
        }

        // Parallel IPv4 lookup so IPv6-preferred links still display public IPv4.
        if let url4 = URL(string: "https://api4.ipify.org") {
            group.enter()
            ipSession.dataTask(with: url4) { data, _, _ in
                defer { group.leave() }
                guard let data,
                      let ip = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !ip.isEmpty, !ip.contains(":") else { return }
                resLock.lock()
                if foundV4 == nil { foundV4 = ip }
                resLock.unlock()
            }.resume()
        }

        if fetchIPv6, let url6 = URL(string: "https://api6.ipify.org") {
            group.enter()
            ipSession.dataTask(with: url6) { data, _, _ in
                defer { group.leave() }
                guard let data,
                      let ip = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      ip.contains(":") else { return }
                resLock.lock()
                if foundV6 == nil { foundV6 = ip }
                resLock.unlock()
            }.resume()
        }

        group.notify(queue: netQueue) { [weak self] in
            guard let self else { return }
            resLock.lock()
            let v4 = foundV4
            let v6 = foundV6
            let cc = foundCountry
            resLock.unlock()

            if v4 == nil && v6 == nil, let fallbackURL = URL(string: "https://ipinfo.io/json") {
                self.ipSession.dataTask(with: fallbackURL) { [weak self] data, _, _ in
                    guard let self else { return }
                    var fbV4: String?
                    var fbV6: String?
                    var fbCC: String?
                    if let data,
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let ip = obj["ip"] as? String, !ip.isEmpty {
                        if ip.contains(":") { fbV6 = ip } else { fbV4 = ip }
                        fbCC = obj["country"] as? String
                    }
                    let doneAt = ProcessInfo.processInfo.systemUptime
                    self.lock.lock()
                    self.publicIPInFlight = false
                    if let fbV4 { self.cachedPublicIPv4 = fbV4 }
                    if let fbV6 { self.cachedPublicIPv6 = fbV6 }
                    if let fbCC { self.cachedPublicIPCountry = fbCC }
                    if fbV4 != nil || fbV6 != nil { self.lastPublicIPSuccessTime = doneAt }
                    let callback = self._onAsyncUpdate
                    self.lock.unlock()
                    if fbV4 != nil || fbV6 != nil { callback?() }
                }.resume()
                return
            }

            let doneAt = ProcessInfo.processInfo.systemUptime
            self.lock.lock()
            self.publicIPInFlight = false
            if let v4 { self.cachedPublicIPv4 = v4 }
            if let v6 { self.cachedPublicIPv6 = v6 }
            if let cc { self.cachedPublicIPCountry = cc }
            if v4 != nil || v6 != nil { self.lastPublicIPSuccessTime = doneAt }
            let callback = self._onAsyncUpdate
            self.lock.unlock()
            if v4 != nil || v6 != nil { callback?() }
        }
    }

    private static func formatPHYMode(_ mode: CWPHYMode) -> String? {
        switch mode {
        case .mode11a: return "802.11a"
        case .mode11b: return "802.11b"
        case .mode11g: return "802.11g"
        case .mode11n: return "802.11n (Wi-Fi 4)"
        case .mode11ac: return "802.11ac (Wi-Fi 5)"
        case .mode11ax: return "802.11ax (Wi-Fi 6)"
        default: return nil
        }
    }

    private static func formatSecurity(_ sec: CWSecurity) -> String? {
        switch sec {
        case .none: return "Open"
        case .WEP: return "WEP"
        case .wpaPersonal: return "WPA"
        case .wpaPersonalMixed: return "WPA/WPA2"
        case .wpa2Personal: return "WPA2"
        case .personal: return "WPA2/WPA3"
        case .wpa3Personal: return "WPA3"
        case .wpa3Transition: return "WPA2/WPA3"
        case .wpaEnterprise: return "WPA Enterprise"
        case .wpa2Enterprise: return "WPA2 Enterprise"
        case .wpa3Enterprise: return "WPA3 Enterprise"
        default: return nil
        }
    }

    // MARK: - On-Demand Per-App Network Traffic (nettop, strictly demand-driven)

    internal struct RawNetProcessSample: Sendable {
        let pid: Int32
        let name: String
        let bytesIn: UInt64
        let bytesOut: UInt64
    }

    internal static func parseNettopCSV(_ output: String) -> [RawNetProcessSample] {
        var samples: [RawNetProcessSample] = []
        output.enumerateLines { rawLine, _ in
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            while line.hasSuffix(",") {
                line.removeLast()
            }
            guard !line.isEmpty else { return }
            if rawLine.hasPrefix(",") || line.contains("bytes_in") {
                return
            }

            let parts = line.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { return }

            guard let bytesOut = UInt64(parts[parts.count - 1].trimmingCharacters(in: .whitespaces)),
                  let bytesIn = UInt64(parts[parts.count - 2].trimmingCharacters(in: .whitespaces)) else {
                return
            }

            let procField = parts[0..<(parts.count - 2)].joined(separator: ",").trimmingCharacters(in: .whitespaces)
            guard let dotIdx = procField.lastIndex(of: ".") else { return }
            let pidStr = procField[procField.index(after: dotIdx)...]
            guard let pid = Int32(pidStr), pid > 0 else { return }
            let rawName = String(procField[..<dotIdx]).trimmingCharacters(in: .whitespaces)
            let name = rawName.isEmpty ? "pid \(pid)" : rawName
            samples.append(RawNetProcessSample(pid: pid, name: name, bytesIn: bytesIn, bytesOut: bytesOut))
        }
        return samples
    }

    internal static func aggregateNetworkProcesses(
        samples: [RawNetProcessSample],
        previous: [Int32: (rx: UInt64, tx: UInt64, lastActive: Double)],
        dt: Double,
        now: Double,
        owners: [Int32: (pid: Int32, name: String)],
        combineByApp: Bool
    ) -> (entries: [NetworkProcessEntry], nextPrevious: [Int32: (rx: UInt64, tx: UInt64, lastActive: Double)]) {
        let validDelta = (dt > 0.05 && dt <= 15.0)
        var nextPrev: [Int32: (rx: UInt64, tx: UInt64, lastActive: Double)] = Dictionary(minimumCapacity: samples.count)

        struct GroupAcc {
            var pid: Int32
            var name: String
            var rxRate: Double
            var txRate: Double
            var totalRx: UInt64
            var totalTx: UInt64
            var lastActive: Double
            var count: Int
        }

        var groups: [Int32: GroupAcc] = Dictionary(minimumCapacity: samples.count)

        for s in samples {
            var rxRate = 0.0
            var txRate = 0.0
            var lastActive = 0.0

            if let prev = previous[s.pid] {
                if validDelta {
                    let dRx = s.bytesIn >= prev.rx ? (s.bytesIn - prev.rx) : 0
                    let dTx = s.bytesOut >= prev.tx ? (s.bytesOut - prev.tx) : 0
                    rxRate = Double(dRx) / dt
                    txRate = Double(dTx) / dt
                    lastActive = (dRx > 0 || dTx > 0) ? now : prev.lastActive
                } else {
                    lastActive = prev.lastActive
                }
            }
            nextPrev[s.pid] = (rx: s.bytesIn, tx: s.bytesOut, lastActive: lastActive)

            let owner = combineByApp ? owners[s.pid] : nil
            let key = owner?.pid ?? s.pid
            let displayName = owner?.name ?? owners[s.pid]?.name ?? s.name

            if var g = groups[key] {
                g.rxRate += rxRate
                g.txRate += txRate
                g.totalRx &+= s.bytesIn
                g.totalTx &+= s.bytesOut
                if lastActive > g.lastActive { g.lastActive = lastActive }
                g.count += 1
                groups[key] = g
            } else {
                groups[key] = GroupAcc(
                    pid: key,
                    name: displayName,
                    rxRate: rxRate,
                    txRate: txRate,
                    totalRx: s.bytesIn,
                    totalTx: s.bytesOut,
                    lastActive: lastActive,
                    count: 1
                )
            }
        }

        let sortedGroups = groups.values
            .filter { $0.rxRate > 0 || $0.txRate > 0 || $0.totalRx > 0 || $0.totalTx > 0 }
            .sorted { lhs, rhs in
            let lSpeed = lhs.rxRate + lhs.txRate
            let rSpeed = rhs.rxRate + rhs.txRate
            if (lSpeed > 0 || rSpeed > 0) && lSpeed != rSpeed {
                return lSpeed > rSpeed
            }
            if lhs.lastActive != rhs.lastActive {
                return lhs.lastActive > rhs.lastActive
            }
            let lTotal = lhs.totalRx &+ lhs.totalTx
            let rTotal = rhs.totalRx &+ rhs.totalTx
            if lTotal != rTotal {
                return lTotal > rTotal
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        let entries = sortedGroups.prefix(15).map { g in
            let finalName = g.count > 1 ? "\(g.name) (\(g.count))" : g.name
            return NetworkProcessEntry(
                pid: g.pid,
                name: finalName,
                rxBytesPerSec: g.rxRate,
                txBytesPerSec: g.txRate,
                totalRxBytes: g.totalRx,
                totalTxBytes: g.totalTx
            )
        }
        return (entries, nextPrev)
    }

    private func sampleNetProcessesIfDue(now: Double, combineProcesses: Bool) {
        lock.lock()
        let minInterval: Double = hasNetProcDelta ? 1.5 : 0.8
        if netProcInFlight || (now - lastNetProcAttemptTime) < minInterval {
            lock.unlock()
            return
        }
        netProcInFlight = true
        lastNetProcAttemptTime = now
        lock.unlock()

        netProcQueue.async { [weak self] in
            guard let self else { return }
            let output = Self.runNettopOnce(timeout: 3.0)
            let sampleTime = ProcessInfo.processInfo.systemUptime

            guard let output, !output.isEmpty else {
                self.lock.lock()
                self.netProcInFlight = false
                self.consecutiveNetProcFailures += 1
                var notifyClear = false
                if self.consecutiveNetProcFailures >= 3 {
                    self.cachedTopProcesses.removeAll()
                    self.prevNetProcState.removeAll()
                    self.hasNetProcDelta = false
                    notifyClear = true
                }
                let callback = notifyClear ? self._onAsyncUpdate : nil
                self.lock.unlock()
                callback?()
                return
            }

            let rawSamples = Self.parseNettopCSV(output)
            let owners = ProcessSampler.shared.resolveProcessOwners(combineByApp: combineProcesses)

            self.lock.lock()
            let prev = self.prevNetProcState
            let hadPrev = !prev.isEmpty && self.lastNetProcSuccessTime > -100
            let dt = hadPrev ? (sampleTime - self.lastNetProcSuccessTime) : 0
            let agg = Self.aggregateNetworkProcesses(
                samples: rawSamples,
                previous: prev,
                dt: dt,
                now: sampleTime,
                owners: owners,
                combineByApp: combineProcesses
            )
            self.prevNetProcState = agg.nextPrevious
            self.lastNetProcSuccessTime = sampleTime
            self.consecutiveNetProcFailures = 0
            self.hasNetProcDelta = hadPrev
            self.cachedTopProcesses = agg.entries
            self.netProcInFlight = false
            let callback = self._onAsyncUpdate
            self.lock.unlock()

            callback?()
        }
    }

    internal static func runNettopOnce(timeout: TimeInterval) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        proc.arguments = ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"]
        proc.environment = [
            "NSUnbufferedIO": "YES",
            "LC_ALL": "en_US.UTF-8",
        ]

        let stdoutPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice

        final class DataAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            private var buffer = Data()
            func append(_ chunk: Data) {
                guard !chunk.isEmpty else { return }
                lock.lock()
                buffer.append(chunk)
                lock.unlock()
            }
            func snapshot() -> Data {
                lock.lock()
                defer { lock.unlock() }
                return buffer
            }
        }

        let accumulator = DataAccumulator()
        let readHandle = stdoutPipe.fileHandleForReading
        let exitSem = DispatchSemaphore(value: 0)

        readHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                accumulator.append(chunk)
            }
        }
        proc.terminationHandler = { _ in
            exitSem.signal()
        }

        do {
            try proc.run()
        } catch {
            readHandle.readabilityHandler = nil
            try? readHandle.close()
            return nil
        }

        var timedOut = false
        if exitSem.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            if proc.isRunning {
                proc.terminate()
            }
            if exitSem.wait(timeout: .now() + 0.25) == .timedOut {
                let pid = proc.processIdentifier
                if pid > 0 {
                    kill(pid, SIGKILL)
                }
                _ = exitSem.wait(timeout: .now() + 0.25)
            }
        }

        readHandle.readabilityHandler = nil
        if !timedOut {
            let trailing = readHandle.readDataToEndOfFile()
            accumulator.append(trailing)
        }
        try? readHandle.close()

        guard !timedOut,
              proc.terminationReason == .exit,
              proc.terminationStatus == 0 else {
            return nil
        }

        let data = accumulator.snapshot()
        guard !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Helpers

    private static func isVirtualInterfaceName(_ name: String) -> Bool {
        let prefixes = ["bridge", "vmenet", "awdl", "llw", "anpi", "ap", "lo"]
        return prefixes.contains { name.hasPrefix($0) }
    }

    internal static func selectActiveInterface(
        scPrimary: String,
        scPhysical: String,
        upByIface: [String: Bool],
        ipv4ByIface: [String: String],
        pointToPointByIface: [String: Bool],
        hardwareInterfaces: Set<String> = []
    ) -> String {
        if isVPNInterfaceName(scPrimary) {
            if upByIface[scPhysical] == true && !isVPNInterfaceName(scPhysical) {
                return scPhysical
            }
            let candidates = ipv4ByIface.keys.sorted().filter {
                upByIface[$0] == true && !isVPNInterfaceName($0) && pointToPointByIface[$0] != true
            }
            if let hw = candidates.first(where: { hardwareInterfaces.contains($0) }) {
                return hw
            }
            if let nonVirtual = candidates.first(where: { !isVirtualInterfaceName($0) }) {
                return nonVirtual
            }
            if let fallback = candidates.first {
                return fallback
            }
            return scPrimary
        }

        if upByIface[scPrimary] == true {
            return scPrimary
        }
        if upByIface[scPhysical] == true {
            return scPhysical
        }
        let candidates = ipv4ByIface.keys.sorted().filter {
            upByIface[$0] == true && !isVPNInterfaceName($0)
        }
        if let hw = candidates.first(where: { hardwareInterfaces.contains($0) }) {
            return hw
        }
        if let nonVirtual = candidates.first(where: { !isVirtualInterfaceName($0) }) {
            return nonVirtual
        }
        if let fallback = candidates.first {
            return fallback
        }
        return scPrimary
    }

    private static func read64BitInterfaceBytes(interfaceName: String) -> (rx: UInt64, tx: UInt64)? {
        let index = if_nametoindex(interfaceName)
        guard index != 0 else { return nil }

        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        var size: size_t = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }

        var offset = 0
        let hdrSize = MemoryLayout<if_msghdr>.size
        let hdr2Size = MemoryLayout<if_msghdr2>.size
        while offset + hdrSize <= size {
            var header = if_msghdr()
            buffer.withUnsafeBytes { src in
                guard let base = src.baseAddress else { return }
                _ = memcpy(&header, base.advanced(by: offset), hdrSize)
            }
            guard header.ifm_msglen > 0 else { return nil }

            if Int32(header.ifm_type) == RTM_IFINFO2, offset + hdr2Size <= size {
                var header2 = if_msghdr2()
                buffer.withUnsafeBytes { src in
                    guard let base = src.baseAddress else { return }
                    _ = memcpy(&header2, base.advanced(by: offset), hdr2Size)
                }
                if UInt32(header2.ifm_index) == index {
                    return (rx: header2.ifm_data.ifi_ibytes, tx: header2.ifm_data.ifi_obytes)
                }
            }
            offset += Int(header.ifm_msglen)
        }
        return nil
    }

    internal static func isVPNInterfaceName(_ name: String) -> Bool {
        let prefixes = ["utun", "ipsec", "ppp", "tun", "tap", "gif", "stf", "wg"]
        return prefixes.contains { name.hasPrefix($0) }
    }

    private static func u32CounterDelta(previous: UInt64, current: UInt64) -> UInt64 {
        if current >= previous {
            return current - previous
        }
        // Handle 32-bit if_data byte counter wraparound.
        let wrapBase = UInt64(UInt32.max) + 1
        return wrapBase >= previous ? (wrapBase - previous) + current : current
    }

    private static func formatIPAddress(_ sa: UnsafeMutablePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let saLen = socklen_t(sa.pointee.sa_len)
        guard getnameinfo(sa, saLen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else {
            return nil
        }
        let raw = String(cString: host)
        // Strip IPv6 zone suffix (e.g., "%en0") for cleaner display.
        if let pct = raw.firstIndex(of: "%") {
            return String(raw[..<pct])
        }
        return raw.isEmpty ? nil : raw
    }

    private static let dynamicStoreCallback: SCDynamicStoreCallBack = { store, _, context in
        guard let context else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
        box.owner?.refreshNetworkMetadata(store: store)
    }
}
