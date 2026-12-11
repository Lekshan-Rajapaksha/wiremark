import Foundation

struct Bytes: Equatable, Sendable {
    var down: Int64 = 0
    var up: Int64 = 0
    var total: Int64 { down + up }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(down: lhs.down + rhs.down, up: lhs.up + rhs.up)
    }

    static func += (lhs: inout Self, rhs: Self) { lhs = lhs + rhs }

    func rate(over seconds: Double) -> Self {
        guard seconds > 0 else { return .init() }
        return Self(down: Int64(Double(down) / seconds), up: Int64(Double(up) / seconds))
    }

    func since(_ previous: Self) -> Self {
        Self(down: max(0, down - previous.down), up: max(0, up - previous.up))
    }
}

extension Sequence where Element == Bytes {
    var sum: Bytes { reduce(.init(), +) }
}

enum Display {
    static func bytes(_ value: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var number = Double(value)
        var index = 0
        while number >= 1_000 && index < units.count - 1 {
            number /= 1_000
            index += 1
        }
        let precision = index == 0 || number >= 100 ? 0 : 1
        return "\(number.formatted(.number.precision(.fractionLength(precision)))) \(units[index])"
    }

    static func rate(_ value: Int64) -> String { "\(bytes(value))/s" }
    static func compactRate(_ value: Int64) -> String {
        let units = ["", "K", "M", "G", "T", "P"]
        var scaled = Double(value)
        var unit = 0
        while scaled >= 999.5, unit < units.count - 1 {
            scaled /= 1_000
            unit += 1
        }
        let precision = unit > 0 && scaled < 9.95 ? 1 : 0
        let number = scaled.formatted(.number.grouping(.never).precision(.fractionLength(0...precision)))
        return number + units[unit]
    }
}

struct Adapter: Identifiable, Sendable, Equatable {
    var id: String
    var name: String
    var kind: Kind
    var active: Bool
    var countsInTotal: Bool { kind == .wifi || kind == .ethernet }
    var title: String { name == id ? id : "\(name) · \(id)" }

    enum Kind: String, Sendable {
        case wifi = "Wi-Fi", ethernet = "Ethernet", tunnel = "Tunnel", other = "Other"
        var icon: String {
            switch self {
            case .wifi: "wifi"
            case .ethernet: "network"
            case .tunnel: "lock.shield"
            case .other: "point.3.connected.trianglepath.dotted"
            }
        }
    }
}

enum TrafficKind: Int, CaseIterable, Sendable {
    case interface, app, destination
}

struct SeriesKey: Hashable, Sendable {
    var kind: TrafficKind
    var adapter: String
    var name: String
    var network: String = ""
}

struct TrafficRow: Identifiable, Sendable {
    var id: String { name }
    var name: String
    var displayName: String { AppIdentity(stored: name).processName }
    var bytes: Bytes
    var peak: Int64 = 0
}

struct Point: Identifiable, Equatable, Sendable {
    var id: Date { time }
    var time: Date
    var bytes: Bytes
    var observed = true
    var breakBefore = false
    var measuredDuration: TimeInterval? = nil
}

struct LiveFrame: Sendable {
    var time: Date
    var adapters: [String: Bytes]
    var total: Bytes
    var apps: [String: Bytes]
    var detail: [SeriesKey: Bytes]
    var breakBefore = false
    var socketsObserved = true
    var measuredDuration: TimeInterval? = nil
}

enum LiveReadingState: Equatable {
    case recording, paused, waiting, stale, unavailable, preview

    init(paused: Bool, preview: Bool, unavailable: Bool, deadline: Date?, now: Date) {
        if preview { self = .preview }
        else if paused { self = .paused }
        else if unavailable { self = .unavailable }
        else if let deadline { self = now < deadline ? .recording : .stale }
        else { self = .waiting }
    }

    var isCurrent: Bool { self == .recording || self == .preview }

    var label: String {
        switch self {
        case .recording: "Recording"
        case .paused: "Paused"
        case .waiting: "Waiting for samples"
        case .stale: "Waiting for a fresh sample"
        case .unavailable: "Source unavailable"
        case .preview: "Preview data"
        }
    }
}

enum HistoryRange: String, CaseIterable, Identifiable {
    case tenMinutes = "10 min", hour = "1 hour", today = "Today", week = "7 days"
    case thirtyDays = "30 days", month = "Month", custom = "Custom"
    var id: Self { self }

    func interval(now: Date, calendar: Calendar = .current) -> DateInterval {
        let start: Date
        switch self {
        case .tenMinutes: start = now.addingTimeInterval(-600)
        case .hour: start = now.addingTimeInterval(-3600)
        case .today, .custom: start = calendar.startOfDay(for: now)
        case .week: start = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
        case .thirtyDays: start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)) ?? now
        case .month: start = calendar.dateInterval(of: .month, for: now)?.start ?? now
        }
        return DateInterval(start: start, end: max(start, now))
    }
}

enum RowSort: String, CaseIterable, Identifiable {
    case total = "Total traffic", download = "Download", upload = "Upload", peak = "Peak rate", name = "Name"
    var id: Self { self }
    func rows(_ rows: [TrafficRow]) -> [TrafficRow] {
        rows.sorted { a, b in
            let values: (Int64, Int64)
            switch self {
            case .total: values = (a.bytes.total, b.bytes.total)
            case .download: values = (a.bytes.down, b.bytes.down)
            case .upload: values = (a.bytes.up, b.bytes.up)
            case .peak: values = (a.peak, b.peak)
            case .name: values = (0, 0)
            }
            return values.0 == values.1
                ? (a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending)
                : (values.0 > values.1)
        }
    }
}

enum AlertType: String, Codable, Sendable {
    case capWarning, capReached, spike, threshold

    var icon: String {
        switch self {
        case .capWarning, .capReached: "gauge.with.dots.needle.67percent"
        case .spike: "waveform.path"
        case .threshold: "speedometer"
        }
    }
}

struct TrafficAlert: Identifiable, Codable, Sendable {
    var id = UUID()
    var time: Date
    var type: AlertType
    var title: String
    var detail: String
}

struct RuleOptions: Sendable {
    var budget: Int64
    var warningPercent: Int
    var spike: Bool
    var threshold: Int64
}

struct AlertEngine {
    private var recent: [Int64] = []

    mutating func reset() { recent.removeAll() }

    func budgetAlerts(now: Date, monthly: Int64, rules: RuleOptions, history: [TrafficAlert],
                      calendar: Calendar = .current) -> [TrafficAlert] {
        guard rules.budget > 0,
              let month = calendar.dateInterval(of: .month, for: now) else { return [] }
        let ratio = Double(monthly) / Double(rules.budget)
        let current = history.filter { month.contains($0.time) }
        if ratio >= 1, !current.contains(where: { $0.type == .capReached }) {
            return [TrafficAlert(time: now, type: .capReached, title: "Monthly budget reached",
                                 detail: "\(Display.bytes(monthly)) of \(Display.bytes(rules.budget)) used")]
        }
        if ratio >= Double(rules.warningPercent) / 100, ratio < 1,
           !current.contains(where: { $0.type == .capWarning || $0.type == .capReached }) {
            return [TrafficAlert(time: now, type: .capWarning, title: "Monthly budget warning",
                                 detail: "\(Display.bytes(monthly)) used · \(rules.warningPercent)% warning point")]
        }
        return []
    }

    mutating func rateAlerts(now: Date, rate: Int64, rules: RuleOptions, history: [TrafficAlert]) -> [TrafficAlert] {
        defer {
            recent.append(rate)
            if recent.count > 180 { recent.removeFirst() }
        }
        func ready(_ type: AlertType) -> Bool {
            !history.contains { $0.type == type && now.timeIntervalSince($0.time) < 300 }
        }
        var alerts: [TrafficAlert] = []
        if rules.threshold > 0, rate >= rules.threshold, ready(.threshold) {
            alerts.append(.init(time: now, type: .threshold, title: "Speed limit alert",
                                detail: "\(Display.rate(rate)) combined download and upload"))
        }
        if rules.spike, rate >= 1_000_000, recent.count >= 30, ready(.spike) {
            let ordered = recent.sorted()
            let median = ordered[ordered.count / 2]
            if rate >= max(1_000_000, median * 6) {
                alerts.append(.init(time: now, type: .spike, title: "Unusual traffic spike",
                                    detail: "\(Display.rate(rate)) · recent median \(Display.rate(median))"))
            }
        }
        return alerts
    }
}
