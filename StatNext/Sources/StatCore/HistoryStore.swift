import Foundation
import SQLite3

public struct HistoryMetric: Sendable {
    public let id: String
    public let name: String
    public let unit: String
    public let value: Double

    public init(id: String, name: String, unit: String, value: Double) {
        self.id = id
        self.name = name
        self.unit = unit
        self.value = value
    }
}

public struct HistoryBucket: Codable, Sendable, Equatable {
    public let timestamp: Double
    public let mean: Double
    public let minimum: Double
    public let maximum: Double
    public let samples: Int

    public init(timestamp: Double, mean: Double, minimum: Double, maximum: Double, samples: Int) {
        self.timestamp = timestamp
        self.mean = mean
        self.minimum = minimum
        self.maximum = maximum
        self.samples = samples
    }
}

public struct HistorySeriesInfo: Codable, Sendable, Equatable {
    public let module: String
    public let id: String
    public let name: String
    public let unit: String

    public init(module: String, id: String, name: String, unit: String) {
        self.module = module
        self.id = id
        self.name = name
        self.unit = unit
    }
}

private struct HistoryBucketKey: Hashable {
    let module: String
    let id: String
    let resolution: Int
    let bucketTS: Int64
}

private struct PendingBucket {
    var sum: Double
    var minVal: Double
    var maxVal: Double
    var count: Int
}

/// Compact single-connection SQLite history archive with WAL + auto_vacuum=INCREMENTAL.
/// Zero LevelDB dependency; defaults to 7-day retention and hard 10 MB size cap.
public final class HistoryStore: @unchecked Sendable {
    public static let shared = HistoryStore()

    private static let resolutions: [(seconds: Int, maxAgeFactor: Double)] = [
        (5, 3600),       // 5s buckets kept for 1h
        (60, 86400),     // 1m buckets kept for 24h
        (300, 86400 * 7) // 5m buckets kept for up to retentionDays (default 7d)
    ]

    private let queue = DispatchQueue(label: "eu.exelban.StatNext.history", qos: .utility)
    private let databaseURL: URL
    private var db: OpaquePointer?
    private var metadataCache: [String: (String, String)] = [:]
    private var pending: [HistoryBucketKey: PendingBucket] = [:]
    private var lastFlushTS: TimeInterval = 0
    private var lastPruneTS: TimeInterval = 0
    private var retentionDays: Int = 7
    private var maxDatabaseBytes: Int64 = 10 * 1024 * 1024

    public init(databaseURL: URL? = nil) {
        if let url = databaseURL {
            self.databaseURL = url
        } else {
            self.databaseURL = AppConfigStore.defaultSupportDirectory().appendingPathComponent("history.sqlite")
        }
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public func configure(retentionDays: Int, maxDatabaseBytes: Int64) {
        queue.async { [weak self] in
            self?.retentionDays = max(1, retentionDays)
            self?.maxDatabaseBytes = max(1024 * 1024, maxDatabaseBytes)
        }
    }

    public static func resolution(for range: TimeInterval) -> Int {
        if range <= 3600 { return 5 }
        if range <= 86400 { return 60 }
        return 300
    }

    public func record(module: String, metrics: [HistoryMetric], at date: Date = Date()) {
        let ts = date.timeIntervalSince1970
        let valid = metrics.filter { $0.value.isFinite }
        guard ts.isFinite, !valid.isEmpty else { return }

        queue.async { [weak self] in
            guard let self else { return }
            self.recordLocked(module: module, metrics: valid, timestamp: ts)
            if ts - self.lastFlushTS >= 60 {
                self.flushLocked(now: ts)
            }
        }
    }

    public func flush() {
        queue.sync {
            flushLocked(now: Date().timeIntervalSince1970)
        }
    }

    public func availableSeries(module: String? = nil) -> [HistorySeriesInfo] {
        queue.sync {
            flushLocked(now: Date().timeIntervalSince1970)
            guard openLocked() else { return [] }
            let sql = module == nil
                ? "SELECT module, id, name, unit FROM metrics ORDER BY module, id"
                : "SELECT module, id, name, unit FROM metrics WHERE module = ? ORDER BY id"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            if let module {
                bindText(module, stmt, 1)
            }
            var result: [HistorySeriesInfo] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                result.append(HistorySeriesInfo(
                    module: columnText(stmt, 0),
                    id: columnText(stmt, 1),
                    name: columnText(stmt, 2),
                    unit: columnText(stmt, 3)
                ))
            }
            return result
        }
    }

    public func samples(module: String, metric: String, range: TimeInterval, endingAt date: Date = Date()) -> [HistoryBucket] {
        queue.sync {
            let end = date.timeIntervalSince1970
            flushLocked(now: end)
            guard openLocked() else { return [] }
            let res = Self.resolution(for: range)
            let start = end - range
            let sql = """
            SELECT ts, sum_val, min_val, max_val, sample_count
            FROM samples
            WHERE module = ? AND id = ? AND resolution = ? AND ts >= ? AND ts <= ?
            ORDER BY ts ASC
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            bindText(module, stmt, 1)
            bindText(metric, stmt, 2)
            sqlite3_bind_int(stmt, 3, Int32(res))
            sqlite3_bind_int64(stmt, 4, Int64(floor(start)))
            sqlite3_bind_int64(stmt, 5, Int64(ceil(end)))

            var out: [HistoryBucket] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let ts = Double(sqlite3_column_int64(stmt, 0))
                let sum = sqlite3_column_double(stmt, 1)
                let minV = sqlite3_column_double(stmt, 2)
                let maxV = sqlite3_column_double(stmt, 3)
                let count = Int(sqlite3_column_int64(stmt, 4))
                let mean = count > 0 ? sum / Double(count) : 0
                out.append(HistoryBucket(timestamp: ts, mean: mean, minimum: minV, maximum: maxV, samples: count))
            }
            return out
        }
    }

    public func exportCSV(module: String, metric: String, range: TimeInterval, endingAt date: Date = Date()) -> String {
        let rows = samples(module: module, metric: metric, range: range, endingAt: date)
        var lines = ["timestamp,mean,minimum,maximum,samples"]
        lines.reserveCapacity(rows.count + 1)
        for r in rows {
            lines.append("\(Int64(r.timestamp)),\(r.mean),\(r.minimum),\(r.maximum),\(r.samples)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public func databaseFileSizeBytes() -> Int64 {
        queue.sync {
            databaseFileSizeBytesLocked()
        }
    }

    private func databaseFileSizeBytesLocked() -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for suffix in ["", "-wal", "-shm"] {
            let path = databaseURL.path + suffix
            if let attrs = try? fm.attributesOfItem(atPath: path), let sz = attrs[.size] as? Int64 {
                total += sz
            }
        }
        return total
    }

    // MARK: - Private

    private func recordLocked(module: String, metrics: [HistoryMetric], timestamp: TimeInterval) {
        for m in metrics {
            let metaKey = "\(module):\(m.id)"
            if metadataCache[metaKey]?.0 != m.name || metadataCache[metaKey]?.1 != m.unit {
                if openLocked() {
                    var stmt: OpaquePointer?
                    let sql = "INSERT INTO metrics(module, id, name, unit) VALUES(?, ?, ?, ?) ON CONFLICT(module, id) DO UPDATE SET name = excluded.name, unit = excluded.unit"
                    if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                        bindText(module, stmt, 1)
                        bindText(m.id, stmt, 2)
                        bindText(m.name, stmt, 3)
                        bindText(m.unit, stmt, 4)
                        if sqlite3_step(stmt) == SQLITE_DONE {
                            metadataCache[metaKey] = (m.name, m.unit)
                        }
                        sqlite3_finalize(stmt)
                    }
                }
            }

            for res in Self.resolutions {
                let bucketTS = Int64(floor(timestamp / Double(res.seconds))) * Int64(res.seconds)
                let key = HistoryBucketKey(module: module, id: m.id, resolution: res.seconds, bucketTS: bucketTS)
                if var b = pending[key] {
                    b.sum += m.value
                    if m.value < b.minVal { b.minVal = m.value }
                    if m.value > b.maxVal { b.maxVal = m.value }
                    b.count += 1
                    pending[key] = b
                } else {
                    pending[key] = PendingBucket(sum: m.value, minVal: m.value, maxVal: m.value, count: 1)
                }
            }
        }
    }

    private func flushLocked(now: TimeInterval) {
        guard !pending.isEmpty else { return }
        guard openLocked() else { return }

        guard exec("BEGIN IMMEDIATE") else { return }
        let sql = """
        INSERT INTO samples(module, id, resolution, ts, sum_val, min_val, max_val, sample_count)
        VALUES(?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(module, id, resolution, ts) DO UPDATE SET
            sum_val = sum_val + excluded.sum_val,
            min_val = MIN(min_val, excluded.min_val),
            max_val = MAX(max_val, excluded.max_val),
            sample_count = sample_count + excluded.sample_count
        """
        var stmt: OpaquePointer?
        var succeeded = false
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            succeeded = true
            for (k, b) in pending {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                bindText(k.module, stmt, 1)
                bindText(k.id, stmt, 2)
                sqlite3_bind_int(stmt, 3, Int32(k.resolution))
                sqlite3_bind_int64(stmt, 4, k.bucketTS)
                sqlite3_bind_double(stmt, 5, b.sum)
                sqlite3_bind_double(stmt, 6, b.minVal)
                sqlite3_bind_double(stmt, 7, b.maxVal)
                sqlite3_bind_int64(stmt, 8, Int64(b.count))
                if sqlite3_step(stmt) != SQLITE_DONE {
                    succeeded = false
                    break
                }
            }
            sqlite3_finalize(stmt)
        }

        if succeeded && exec("COMMIT") {
            pending.removeAll(keepingCapacity: true)
            lastFlushTS = now
        } else {
            _ = exec("ROLLBACK")
        }

        if now - lastPruneTS >= 300 || databaseFileSizeBytesLocked() > maxDatabaseBytes {
            pruneLocked(now: now)
        }
    }

    private func pruneLocked(now: TimeInterval) {
        lastPruneTS = now
        let maxDaysSeconds = Double(max(1, retentionDays)) * 86400.0
        for res in Self.resolutions {
            let retention = res.seconds == 300 ? maxDaysSeconds : res.maxAgeFactor
            let cutoff = Int64(now - retention)
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM samples WHERE resolution = ? AND ts < ?", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Int32(res.seconds))
                sqlite3_bind_int64(stmt, 2, cutoff)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
        _ = exec("PRAGMA incremental_vacuum(64)")
        _ = exec("PRAGMA wal_checkpoint(TRUNCATE)")

        // Enforce hard cap across db + wal + shm using bounded delete + incremental vacuum + checkpoint passes.
        for _ in 0..<10 {
            guard databaseFileSizeBytesLocked() > maxDatabaseBytes else { break }
            var cutoffStmt: OpaquePointer?
            var cutoffTs: Int64?
            if sqlite3_prepare_v2(db, "SELECT ts FROM samples ORDER BY ts ASC LIMIT 1 OFFSET 1999", -1, &cutoffStmt, nil) == SQLITE_OK {
                if sqlite3_step(cutoffStmt) == SQLITE_ROW {
                    cutoffTs = sqlite3_column_int64(cutoffStmt, 0)
                }
                sqlite3_finalize(cutoffStmt)
            }
            if let cutoffTs {
                var delStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "DELETE FROM samples WHERE ts <= ?", -1, &delStmt, nil) == SQLITE_OK {
                    sqlite3_bind_int64(delStmt, 1, cutoffTs)
                    sqlite3_step(delStmt)
                    sqlite3_finalize(delStmt)
                }
            } else {
                _ = exec("DELETE FROM samples")
            }
            let deleted = sqlite3_changes(db)
            _ = exec("PRAGMA incremental_vacuum(512)")
            _ = exec("PRAGMA wal_checkpoint(TRUNCATE)")
            if deleted == 0 {
                break
            }
        }
    }

    private func openLocked() -> Bool {
        if db != nil { return true }
        try? FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let opened = handle else {
            if let handle { sqlite3_close(handle) }
            return false
        }
        db = opened
        exec("PRAGMA auto_vacuum = INCREMENTAL")
        exec("PRAGMA journal_mode = WAL")
        exec("PRAGMA synchronous = NORMAL")
        exec("PRAGMA temp_store = MEMORY")
        exec("""
        CREATE TABLE IF NOT EXISTS metrics (
            module TEXT NOT NULL,
            id TEXT NOT NULL,
            name TEXT NOT NULL,
            unit TEXT NOT NULL,
            PRIMARY KEY (module, id)
        )
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS samples (
            module TEXT NOT NULL,
            id TEXT NOT NULL,
            resolution INTEGER NOT NULL,
            ts INTEGER NOT NULL,
            sum_val REAL NOT NULL,
            min_val REAL NOT NULL,
            max_val REAL NOT NULL,
            sample_count INTEGER NOT NULL,
            PRIMARY KEY (module, id, resolution, ts)
        ) WITHOUT ROWID
        """)
        return true
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func bindText(_ value: String, _ stmt: OpaquePointer?, _ index: Int32) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, index, value, -1, transient)
    }

    private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }
}
