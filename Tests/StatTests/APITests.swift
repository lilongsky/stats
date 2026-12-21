import Foundation
import Testing
@testable import StatAPI
@testable import StatCore

@Suite("API Tests")
struct APITests {
    private func sampleSnapshot() -> TelemetrySnapshot {
        TelemetrySnapshot(
            timestamp: 1_760_000_000,
            hostname: "test-mac",
            macModel: "Mac16,12",
            osVersion: "27.3.0",
            architecture: "arm64",
            cpu: CPUSnapshot(
                totalRatio: 0.25, userRatio: 0.15, systemRatio: 0.10, idleRatio: 0.75,
                perCore: [0.2, 0.3],
                clusters: [
                    CPUClusterMetric(id: "E", name: "Efficiency", shortLabel: "E", coreCount: 6, averageRatio: 0.15, coreIndices: [0, 1, 2, 3, 4, 5]),
                    CPUClusterMetric(id: "P", name: "Performance", shortLabel: "P", coreCount: 4, averageRatio: 0.25, coreIndices: [8, 9, 10, 11]),
                    CPUClusterMetric(id: "S", name: "Super", shortLabel: "S", coreCount: 2, averageRatio: 0.45, coreIndices: [6, 7]),
                ],
                eCoreAverage: 0.15, pCoreAverage: 0.31,
                load1: 1.5, load5: 1.2, load15: 1.0, frequencyMHz: 2400, powerWatts: 4.5, uptimeSeconds: 3600, coreCount: 12
            ),
            gpu: GPUSnapshot(name: "Apple M4", utilizationRatio: 0.12, renderRatio: 0.10, tilerRatio: 0.05, memoryUsedBytes: 1_000_000, memoryTotalBytes: 8_000_000, powerWatts: 1.2, anePowerWatts: 0.1),
            ram: RAMSnapshot(usedBytes: 8_000_000_000, activeBytes: 4_000_000_000, wiredBytes: 2_000_000_000, compressedBytes: 2_000_000_000, freeBytes: 8_000_000_000, totalBytes: 16_000_000_000, appBytes: 4_000_000_000, cacheBytes: 1_000_000_000, swapUsedBytes: 0, swapTotalBytes: 0, pressureLevel: .normal, pressurePercent: 35),
            disk: DiskSnapshot(volumes: [VolumeMetrics(id: "root", name: "Macintosh HD", mountPoint: "/", totalBytes: 500_000_000_000, freeBytes: 200_000_000_000)], readBytesPerSec: 1024, writeBytesPerSec: 2048),
            net: NetSnapshot(interfaceName: "en0", displayName: "Wi-Fi", isUp: true, isWiFi: true, ssid: "TestNet", localIPv4: "192.168.1.2", rxBytesPerSec: 4096, txBytesPerSec: 2048, totalRxBytes: 100_000, totalTxBytes: 50_000),
            battery: BatterySnapshot(present: true, chargeRatio: 0.85, isCharging: false, isPluggedIn: true, healthRatio: 0.96, cycleCount: 42, temperatureC: 31.2, powerWatts: 5.0),
            sensors: SensorsSnapshot(temperatures: [SensorReading(key: "TC0P", name: "CPU Die", value: 48.5, unit: "C")], fans: [FanReading(id: 0, name: "Fan 1", rpm: 1200, minRPM: 1000, maxRPM: 5000, mode: 0)], hottestCPUC: 48.5),
            clock: ClockSnapshot(timestamp: 1_760_000_000, clocks: [WorldClockEntry(id: "local", label: "Local", timeZoneIdentifier: "UTC", formattedTime: "12:00", formattedDate: "Dec 19", utcOffsetSeconds: 0)]),
            bluetooth: BluetoothSnapshot(devices: [BluetoothDeviceEntry(address: "AA:BB", name: "Trackpad", isConnected: true, batteryPercent: 80)])
        )
    }

    @Test("Prometheus and OpenMetrics 1.0 formatting")
    func prometheusAndOpenMetricsFormat() {
        let snap = sampleSnapshot()
        let prom = PrometheusExporter.render(snapshot: snap, openMetrics: false)
        #expect(prom.contains("# HELP"))
        #expect(prom.contains("# TYPE"))
        #expect(prom.contains("stat_host_info"))
        #expect(prom.contains("stat_cpu_"))
        #expect(prom.contains("stat_ram_pressure_ratio 0.35"))
        #expect(prom.contains("stat_cpu_cluster_usage_ratio{cluster=\"e\",name=\"Efficiency\"} 0.15"))
        #expect(prom.contains("stat_cpu_cluster_usage_ratio{cluster=\"p\",name=\"Performance\"} 0.25"))
        #expect(prom.contains("stat_cpu_cluster_usage_ratio{cluster=\"s\",name=\"Super\"} 0.45"))
        #expect(!prom.hasSuffix("# EOF\n"))

        let om = PrometheusExporter.render(snapshot: snap, openMetrics: true)
        #expect(om.hasSuffix("# EOF\n"))
    }

    @Test("OTLP/HTTP JSON ExportMetricsServiceRequest validity")
    func otlpJSONValid() throws {
        let data = OTLPExporter.encodeMetricsJSON(snapshot: sampleSnapshot())
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let rm = obj?["resourceMetrics"] as? [[String: Any]]
        #expect(rm?.count == 1)
        let sm = rm?.first?["scopeMetrics"] as? [[String: Any]]
        let metrics = sm?.first?["metrics"] as? [[String: Any]]
        #expect((metrics?.count ?? 0) > 10)
        #expect(metrics?.contains(where: { ($0["name"] as? String) == "stat.cpu.cluster.usage.ratio" }) == true)
    }

    @Test("OpenAPI 3.1.0 specification validity")
    func openAPISpecValid31() throws {
        let data = OpenAPISpec.jsonData()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["openapi"] as? String == "3.1.0")
        let paths = obj?["paths"] as? [String: Any]
        #expect(paths?["/metrics"] != nil)
        #expect(paths?["/v1/snapshot"] != nil)
        #expect(paths?["/v1/otlp/metrics"] != nil)
        #expect(paths?["/v1/stream"] != nil)
    }

    @Test("LocalAPIServer HTTP Bearer auth and OpenMetrics negotiation")
    func localAPIServerHTTPAuthAndEndpoints() async throws {
        let store = TelemetrySnapshotStore()
        store.update { $0 = sampleSnapshot() }
        let tmpDB = FileManager.default.temporaryDirectory.appendingPathComponent("stat-api-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpDB) }
        let history = HistoryStore(databaseURL: tmpDB)
        let server = LocalAPIServer(snapshotStore: store, historyStore: history)
        try server.startHTTP(port: 0, bearerToken: "secret-tok")
        defer { server.stop() }

        var port: UInt16?
        for _ in 0..<40 {
            if let p = server.activeHTTPPort, p > 0 { port = p; break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let boundPort = try #require(port)

        let (_, healthResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(boundPort)/v1/health")!)
        #expect((healthResp as? HTTPURLResponse)?.statusCode == 200)

        let (_, unauthResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(boundPort)/v1/snapshot")!)
        #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(boundPort)/metrics")!)
        req.setValue("Bearer secret-tok", forHTTPHeaderField: "Authorization")
        req.setValue("application/openmetrics-text; version=1.0.0", forHTTPHeaderField: "Accept")
        let (metricsData, metricsResp) = try await URLSession.shared.data(for: req)
        #expect((metricsResp as? HTTPURLResponse)?.statusCode == 200)
        let body = String(data: metricsData, encoding: .utf8) ?? ""
        #expect(body.hasSuffix("# EOF\n"))
    }
}
