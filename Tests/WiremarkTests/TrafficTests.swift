import XCTest
@testable import Wiremark

final class TrafficTests: XCTestCase {
    func testCounterResetDoesNotSubtractTraffic() {
        XCTAssertEqual(Bytes(down: 3, up: 110).since(.init(down: 99, up: 100)), .init(down: 0, up: 10))
    }

    func testStreamingParserAndCounterBaseline() {
        var parser = NetTopParser()
        var differ = SocketDiffer()
        let first = """
        ,bytes_out,interface,bytes_in,
        Sample.Browser.123,,,
        tcp4 192.0.2.1:1234<->203.0.113.24:443,10,en0,100,
        udp6 fe80::1%lo0.5353<->ff02::fb%lo0.5353,20,lo0,200,

        """
        let second = """
        ,interface,bytes_in,bytes_out,
        Sample.Browser.123,,,
        tcp4 192.0.2.1:1234<->203.0.113.24:443,en0,165,19,
        tcp4 192.0.2.1:1234<->203.0.113.24:443,en0,163,19,
        udp6 fe80::1%en0.5353<->ff02::fb%en0.5353,en0,7,2,
        udp4 *:1299<->*:*,en0,0,5,
        ,interface,bytes_in,bytes_out,

        """
        XCTAssertTrue(parser.consume(Data(first.utf8)).isEmpty)
        let next = Data(second.utf8)
        XCTAssertTrue(parser.consume(next.prefix(17)).isEmpty)
        let snapshots = parser.consume(next.dropFirst(17))
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.first?.count, 1)
        guard snapshots.count == 2 else { return }
        XCTAssertTrue(differ.diff(snapshots[0]).isEmpty)
        let result = differ.diff(snapshots[1])
        XCTAssertEqual(result[.init(kind: .app, adapter: "en0", name: "Sample.Browser")], .init(down: 72, up: 16))
        XCTAssertEqual(result[.init(kind: .destination, adapter: "en0", name: "203.0.113.24")], .init(down: 65, up: 9))
        XCTAssertEqual(result[.init(kind: .destination, adapter: "en0", name: "ff02::fb%en0")], .init(down: 7, up: 2))
        XCTAssertNil(result[.init(kind: .destination, adapter: "en0", name: "*")])
    }

    func testDatabaseMergesCountersAndSeparatesInterfaces() async throws {
        let store = HistoryStore(path: ":memory:")
        let time = Date(timeIntervalSince1970: 1_770_000_008)
        let interval = DateInterval(start: time.addingTimeInterval(-180), end: time.addingTimeInterval(180))
        let device = SeriesKey(kind: .interface, adapter: "", name: "device")
        let wifi = SeriesKey(kind: .interface, adapter: "en0", name: "en0")
        let tunnel = SeriesKey(kind: .interface, adapter: "utun0", name: "utun0")
        let app = SeriesKey(kind: .app, adapter: "en0", name: "Browser")
        let secondApp = SeriesKey(kind: .app, adapter: "utun0", name: "Other")
        func row(_ key: SeriesKey, _ down: Int64, _ peak: Int64) -> RecordedTraffic {
            .init(time: time, key: key, bytes: .init(down: down, up: 7), peak: peak)
        }
        try await store.write([row(device, 100, 50), row(wifi, 100, 50), row(tunnel, 100, 50),
                               row(app, 10, 3), row(secondApp, 30, 4)])
        try await store.write([row(device, 50, 21), row(wifi, 50, 21), row(app, 40, 6)])

        let overall = try await store.report(.init(interval: interval, adapter: nil, kind: .interface))
        XCTAssertEqual(overall.totals, .init(down: 150, up: 14))
        XCTAssertEqual(overall.rows.first?.peak, 50)
        let allApps = try await store.report(.init(interval: interval, adapter: nil, kind: .app, focus: "Other"))
        XCTAssertEqual(allApps.totals, .init(down: 30, up: 7))
        XCTAssertEqual(allApps.rows.count, 2)
        let filtered = try await store.report(.init(interval: interval, adapter: "en0", kind: .app))
        XCTAssertEqual(filtered.totals, .init(down: 50, up: 14))
        XCTAssertEqual(filtered.rows.first?.peak, 6)

        try await store.write([], pruneBefore: interval.end)
        let pruned = try await store.report(.init(interval: interval, adapter: nil, kind: .app))
        XCTAssertTrue(pruned.rows.isEmpty)
        let afterPrune = try await store.report(.init(interval: interval, adapter: nil, kind: .interface))
        XCTAssertTrue(afterPrune.points.isEmpty)
    }

    func testBudgetWarningAndCapAreRecordedOncePerMonth() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 19_800))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5)))
        let engine = AlertEngine()
        let rules = RuleOptions(budget: 100, warningPercent: 80, spike: false, threshold: 0)
        XCTAssertTrue(engine.budgetAlerts(now: now, monthly: 79, rules: rules, history: [], calendar: calendar).isEmpty)
        let warning = engine.budgetAlerts(now: now, monthly: 80, rules: rules, history: [], calendar: calendar)
        XCTAssertEqual(warning.first?.type, .capWarning)
        XCTAssertTrue(engine.budgetAlerts(now: now, monthly: 85, rules: rules, history: warning, calendar: calendar).isEmpty)
        let reached = engine.budgetAlerts(now: now, monthly: 110, rules: rules, history: warning, calendar: calendar)
        XCTAssertEqual(reached.first?.type, .capReached)
        XCTAssertTrue(engine.budgetAlerts(now: now, monthly: 110, rules: rules, history: warning + reached, calendar: calendar).isEmpty)
    }

    func testRateAlertUsesRecentBaselineAndCooldown() {
        var engine = AlertEngine()
        let now = Date(timeIntervalSince1970: 1_770_000_008)
        let rules = RuleOptions(budget: 0, warningPercent: 80, spike: true, threshold: 2_000_000)
        for index in 0..<30 {
            XCTAssertTrue(engine.rateAlerts(now: now.addingTimeInterval(Double(index)), rate: 100_000,
                                            rules: rules, history: []).isEmpty)
        }
        let fired = engine.rateAlerts(now: now.addingTimeInterval(30), rate: 3_000_000, rules: rules, history: [])
        XCTAssertEqual(fired.map(\.type), [.threshold, .spike])
        XCTAssertTrue(engine.rateAlerts(now: now.addingTimeInterval(31), rate: 3_000_000,
                                        rules: rules, history: fired).isEmpty)
    }
}
