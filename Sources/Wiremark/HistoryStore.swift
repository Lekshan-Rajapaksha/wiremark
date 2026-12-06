import CSQLite
import Foundation

struct RecordedTraffic: Sendable {
    var bucket: Int64
    var key: SeriesKey
    var bytes: Bytes
    var peak: Int64

    init(time: Date, key: SeriesKey, bytes: Bytes, peak: Int64) {
        bucket = Self.bucket(time)
        self.key = key
        self.bytes = bytes
        self.peak = peak
    }

    static func bucket(_ date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970 / 60)) * 60
    }
}

struct HistoryWindow: Equatable, Hashable, Sendable {
    let lower: Int64
    let upper: Int64

    init(_ interval: DateInterval) {
        lower = RecordedTraffic.bucket(interval.start)
        let end = Int64(ceil(interval.end.timeIntervalSince1970 / 60)) * 60
        upper = interval.duration > 0 ? end : lower
    }

    var interval: DateInterval {
        DateInterval(start: Date(timeIntervalSince1970: Double(lower)), duration: Double(upper - lower))
    }
}

struct HistoryQuery: Equatable, Hashable, Sendable {
    var interval: DateInterval
    var adapter: String?
    var kind: TrafficKind
    var focus: String? = nil
    var network: String? = nil

    var window: HistoryWindow { HistoryWindow(interval) }
    var bucketWidth: Int64 {
        let duration = window.upper - window.lower
        switch duration {
        case ...7_200: return 60
        case ...172_800: return 900
        case ...691_200: return 3_600
        case ...3_888_000: return 14_400
        default:
            // Widen long-range buckets to keep the amount of rendered data bounded.
            return max(86_400, ((duration / 240 + 86_399) / 86_400) * 86_400)
        }
    }
}

struct HistoryReport: Sendable {
    var points: [Point] = []
    var totals = Bytes()
    var rows: [TrafficRow] = []
}

struct Dashboard: Sendable {
    var month = Bytes()
    var today = Bytes()
    var days: [Point] = []
    var topApps: [TrafficRow] = []
    var adapterUsage: [String: Bytes] = [:]
    var firstSample: Date?
    var monthFirstSample: Date?
}

private enum SQLValue {
    case int(Int64)
    case text(String)
    case null
}

struct DatabaseError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

actor HistoryStore {
    private let path: String
    private let readOnly: Bool
    private var db: OpaquePointer?
    private var lastRanking: (query: HistoryQuery, version: Int64, rows: [TrafficRow])?

    init(path: String, readOnly: Bool = false) {
        self.path = path
        self.readOnly = readOnly
    }

    deinit { sqlite3_close_v2(db) }

    func prepare() throws { try open() }

    private func open() throws {
        guard db == nil else { return }
        if !readOnly && path != ":memory:" {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        }

        let mode = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, mode | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let error = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open history."
            sqlite3_close_v2(handle)
            throw DatabaseError(message: error)
        }
        db = handle
        sqlite3_busy_timeout(handle, 2000)
        if !readOnly {
            do {
                try execute("PRAGMA journal_mode = WAL")
                try migrate()
            } catch {
                sqlite3_close_v2(handle)
                db = nil
                throw error
            }
        }
    }

    private func interactiveRead<T>(_ read: () throws -> T) throws -> T {
        try Task.checkCancellation()
        try open()
        sqlite3_progress_handler(db, 2_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        return try read()
    }

    private func migrate() throws {
        let version = try query("PRAGMA user_version") { sqlite3_column_int64($0, 0) }.first ?? 0
        guard version < 2 else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            let lockedVersion = try query("PRAGMA user_version") { sqlite3_column_int64($0, 0) }.first ?? 0
            if lockedVersion >= 2 {
                try execute("COMMIT")
                return
            }
            let legacy = try query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'traffic'") {
                String(cString: sqlite3_column_text($0, 0))
            }
            if !legacy.isEmpty {
                try execute("ALTER TABLE traffic RENAME TO traffic_before_networks")
            }
            try execute("""
                CREATE TABLE traffic (
                    kind INTEGER NOT NULL,
                    bucket INTEGER NOT NULL,
                    adapter TEXT NOT NULL,
                    name TEXT NOT NULL,
                    network TEXT NOT NULL,
                    down INTEGER NOT NULL,
                    up INTEGER NOT NULL,
                    peak INTEGER NOT NULL,
                    PRIMARY KEY (kind, bucket, adapter, name, network)
                ) WITHOUT ROWID
                """)
            if !legacy.isEmpty {
                try execute("INSERT INTO traffic SELECT kind, bucket, adapter, name, '', down, up, peak FROM traffic_before_networks")
                try execute("DROP TABLE traffic_before_networks")
            }
            try execute("CREATE INDEX traffic_network ON traffic (network, kind, bucket) WHERE network > '-'")
            try execute("""
                CREATE TABLE networks (
                    id TEXT PRIMARY KEY, kind TEXT NOT NULL, wifiName TEXT, alias TEXT, lastSeen INTEGER NOT NULL
                ) WITHOUT ROWID
                """)
            try execute("PRAGMA user_version = 2")
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func failure() -> DatabaseError {
        DatabaseError(message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "History is unavailable.")
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        return statement
    }

    private func bind(_ values: [SQLValue], to statement: OpaquePointer) throws {
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let status: Int32
            switch value {
            case .int(let number): status = sqlite3_bind_int64(statement, position, number)
            case .null: status = sqlite3_bind_null(statement, position)
            case .text(let string):
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                status = sqlite3_bind_text(statement, position, string, -1, transient)
            }
            guard status == SQLITE_OK else { throw failure() }
        }
    }

    private func query<T>(_ sql: String, _ values: [SQLValue] = [],
                          read: (OpaquePointer) -> T) throws -> [T] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        var result: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append(read(statement))
            case SQLITE_DONE: return result
            case SQLITE_INTERRUPT: throw CancellationError()
            default: throw failure()
            }
        }
    }

    func write(_ records: [RecordedTraffic], networks: [NetworkIdentity] = [], pruneBefore: Date? = nil) throws {
        guard !records.isEmpty || !networks.isEmpty || pruneBefore != nil else { return }
        lastRanking = nil
        try open()
        try execute("BEGIN IMMEDIATE")
        do {
            let statement = try prepare("""
                INSERT INTO traffic (kind, bucket, adapter, name, network, down, up, peak)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT DO UPDATE SET down = down + excluded.down,
                    up = up + excluded.up, peak = max(peak, excluded.peak)
                """)
            defer { sqlite3_finalize(statement) }
            for row in records {
                try bind([.int(Int64(row.key.kind.rawValue)), .int(row.bucket), .text(row.key.adapter),
                          .text(row.key.name), .text(row.key.network), .int(row.bytes.down),
                          .int(row.bytes.up), .int(row.peak)], to: statement)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
                sqlite3_reset(statement)
            }
            if !networks.isEmpty {
                let merge = try prepare("""
                    INSERT INTO networks (id, kind, wifiName, lastSeen)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT DO UPDATE SET wifiName = coalesce(excluded.wifiName, wifiName),
                        lastSeen = max(lastSeen, excluded.lastSeen)
                    """)
                defer { sqlite3_finalize(merge) }
                for network in networks {
                    try bind([.text(network.id), .text(network.kind.rawValue), network.wifiName.map(SQLValue.text) ?? .null,
                              .int(Int64(network.lastSeen.timeIntervalSince1970))], to: merge)
                    guard sqlite3_step(merge) == SQLITE_DONE else { throw failure() }
                    sqlite3_reset(merge)
                }
            }
            if let pruneBefore {
                let remove = try prepare("DELETE FROM traffic WHERE kind = ? AND bucket < ?")
                defer { sqlite3_finalize(remove) }
                for kind in TrafficKind.allCases {
                    try bind([.int(Int64(kind.rawValue)), .int(RecordedTraffic.bucket(pruneBefore))], to: remove)
                    guard sqlite3_step(remove) == SQLITE_DONE else { throw failure() }
                    sqlite3_reset(remove)
                }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func clear() throws {
        lastRanking = nil
        try open()
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("DELETE FROM traffic")
            try execute("DELETE FROM networks")
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func knownNetworks() throws -> [NetworkIdentity] {
        try open()
        return try query("SELECT id, kind, wifiName, alias, lastSeen FROM networks ORDER BY lastSeen DESC") { row in
            NetworkIdentity(id: string(row, 0) ?? "",
                            kind: string(row, 1).flatMap(Adapter.Kind.init(rawValue:)) ?? .other,
                            wifiName: string(row, 2), alias: string(row, 3),
                            lastSeen: Date(timeIntervalSince1970: Double(sqlite3_column_int64(row, 4))))
        }
    }

    func networkUsage(in interval: DateInterval) throws -> [NetworkUsage] {
        let window = HistoryWindow(interval)
        return try interactiveRead {
            try query("""
                SELECT CASE network WHEN '' THEN '-' ELSE network END AS identity, SUM(down), SUM(up)
                FROM traffic WHERE kind = 0 AND bucket >= ? AND bucket < ?
                    AND (network != '' OR adapter GLOB 'en[0-9]*')
                GROUP BY identity HAVING SUM(down) + SUM(up) > 0
                ORDER BY SUM(down) + SUM(up) DESC
                """, [.int(window.lower), .int(window.upper)]) { row in
                    NetworkUsage(id: string(row, 0) ?? NetworkIdentity.unassigned,
                                 bytes: Bytes(down: sqlite3_column_int64(row, 1), up: sqlite3_column_int64(row, 2)))
                }
        }
    }

    func renameNetwork(id: String, alias: String?) throws {
        try open()
        _ = try query("UPDATE networks SET alias = ? WHERE id = ?",
                      [alias.map(SQLValue.text) ?? .null, .text(id)]) { _ in () }
    }

    func monthlyUsage(now: Date) throws -> Int64 {
        try open()
        let interval = HistoryRange.month.interval(now: now)
        let (condition, values) = selection(interval: interval, kind: .interface, adapter: nil)
        return try total(where: condition, values: values).total
    }

    private func string(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(row, column).map { String(cString: $0) }
    }

    func report(_ request: HistoryQuery) throws -> HistoryReport {
        try interactiveRead {
            try execute("BEGIN")
            do {
                // The first table read pins the WAL snapshot before a cached ranking is considered.
                _ = try query("SELECT kind FROM traffic LIMIT 1") { sqlite3_column_int($0, 0) }
                let result = try buildReport(request)
                try Task.checkCancellation()
                try execute("COMMIT")
                return result
            } catch {
                sqlite3_progress_handler(db, 0, nil, nil)
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    private func buildReport(_ request: HistoryQuery) throws -> HistoryReport {
        let window = request.window
        let width = request.bucketWidth
        var (condition, values) = selection(interval: window.interval, kind: request.kind,
                                            adapter: request.adapter, network: request.network)
        var rankingQuery = request
        rankingQuery.interval = window.interval
        rankingQuery.focus = nil
        let version = try query("PRAGMA data_version") { sqlite3_column_int64($0, 0) }.first ?? 0
        let rows: [TrafficRow]
        if let cached = lastRanking, cached.query == rankingQuery, cached.version == version {
            rows = cached.rows
        } else {
            rows = try ranked(where: condition, values: values)
            lastRanking = (rankingQuery, version, rows)
        }
        try Task.checkCancellation()
        if let name = request.focus {
            condition += " AND name = ?"
            values.append(.text(name))
        }
        let lower = window.lower
        let grouped = try query("""
            SELECT \(lower) + ((bucket - \(lower)) / \(width)) * \(width) AS period, SUM(down), SUM(up)
            FROM traffic WHERE \(condition) GROUP BY period ORDER BY period
            """, values) { row in
                let time = Date(timeIntervalSince1970: Double(sqlite3_column_int64(row, 0)))
                return Point(time: time, bytes: Bytes(down: sqlite3_column_int64(row, 1), up: sqlite3_column_int64(row, 2)))
            }
        return HistoryReport(points: grouped, totals: grouped.reduce(into: Bytes()) { $0 += $1.bytes }, rows: rows)
    }

    func dashboard(now: Date, calendar: Calendar = .current) throws -> Dashboard {
        try open()
        let month = HistoryRange.month.interval(now: now, calendar: calendar)
        let (deviceCondition, deviceValues) = selection(interval: month, kind: .interface, adapter: nil)
        let included = deviceCondition + " AND name = 'device'"
        let monthly = try total(where: included, values: deviceValues)
        let monthFirstSample = try firstRecordedSample(where: included, values: deviceValues)
        let (appCondition, appValues) = selection(interval: month, kind: .app, adapter: nil)
        let rankedApps = try ranked(where: appCondition, values: appValues, limit: 6)
        let (adapterCondition, adapterValues) = selection(interval: month, kind: .interface, adapter: "*")
        let adapters = try query("""
            SELECT adapter, SUM(down), SUM(up) FROM traffic WHERE \(adapterCondition) GROUP BY adapter
            """, adapterValues) { row in
                (String(cString: sqlite3_column_text(row, 0)), Bytes(down: sqlite3_column_int64(row, 1),
                                                                     up: sqlite3_column_int64(row, 2)))
            }
        let today = calendar.startOfDay(for: now)
        var days: [Point] = []
        for offset in -6...0 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            let end = min(now, nextDay)
            let (condition, values) = selection(interval: DateInterval(start: day, end: end), kind: .interface, adapter: nil)
            let daySample = try query("SELECT SUM(down), SUM(up), COUNT(*) FROM traffic WHERE \(condition)", values) { row in
                Point(time: day, bytes: Bytes(down: sqlite3_column_int64(row, 0), up: sqlite3_column_int64(row, 1)),
                      observed: sqlite3_column_int64(row, 2) > 0)
            }.first
            if let daySample { days.append(daySample) }
        }
        let first = try firstRecordedSample(where: "kind = 0 AND adapter = ''")
        return Dashboard(month: monthly, today: days.last?.bytes ?? .init(), days: days,
                         topApps: rankedApps, adapterUsage: Dictionary(uniqueKeysWithValues: adapters),
                         firstSample: first, monthFirstSample: monthFirstSample)
    }

    private func firstRecordedSample(where condition: String, values: [SQLValue] = []) throws -> Date? {
        try query("SELECT MIN(bucket) FROM traffic WHERE \(condition)", values) { row in
            sqlite3_column_type(row, 0) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: Double(sqlite3_column_int64(row, 0)))
        }.first ?? nil
    }

    private func selection(interval: DateInterval, kind: TrafficKind, adapter: String?,
                           network: String? = nil) -> (String, [SQLValue]) {
        let window = HistoryWindow(interval)
        var condition = "kind = ? AND bucket >= ? AND bucket < ?"
        var values: [SQLValue] = [.int(Int64(kind.rawValue)), .int(window.lower), .int(window.upper)]
        if adapter == "*" {
            condition += " AND adapter != ''"
        } else if let adapter {
            condition += " AND adapter = ?"
            values.append(.text(adapter))
        } else if kind == .interface {
            condition += network == nil ? " AND adapter = ''" : " AND adapter != ''"
        }
        if network == NetworkIdentity.unassigned {
            condition += kind == .interface
                ? " AND (network = '-' OR (network = '' AND adapter GLOB 'en[0-9]*'))"
                : " AND network IN ('', '-')"
        } else if let network {
            condition += " AND network = ? AND network > '-'"
            values.append(.text(network))
        }
        return (condition, values)
    }

    private func total(where condition: String, values: [SQLValue]) throws -> Bytes {
        try query("SELECT SUM(down), SUM(up) FROM traffic WHERE \(condition)", values) { row in
            Bytes(down: sqlite3_column_int64(row, 0), up: sqlite3_column_int64(row, 1))
        }.first ?? .init()
    }

    private func ranked(where condition: String, values: [SQLValue], limit: Int? = nil) throws -> [TrafficRow] {
        let suffix = limit.map { " LIMIT \($0)" } ?? ""
        return try query("""
            SELECT name, SUM(down), SUM(up), MAX(peak)
            FROM traffic WHERE \(condition) GROUP BY name ORDER BY SUM(down) + SUM(up) DESC, name\(suffix)
            """, values) { row in
                TrafficRow(name: String(cString: sqlite3_column_text(row, 0)),
                           bytes: Bytes(down: sqlite3_column_int64(row, 1), up: sqlite3_column_int64(row, 2)),
                           peak: sqlite3_column_int64(row, 3))
            }
    }
}
