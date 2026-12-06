import XCTest
@testable import Wiremark

final class HistoryAndChartTests: XCTestCase {
    func testAdjacentWindowsDoNotReuseBoundaryMinutes() async throws {
        let store = HistoryStore(path: ":memory:")
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        let boundary = start.addingTimeInterval(60)
        let key = SeriesKey(kind: .interface, adapter: "", name: "device")
        try await store.write([
            RecordedTraffic(time: start, key: key, bytes: Bytes(down: 190), peak: 1),
            RecordedTraffic(time: boundary, key: key, bytes: Bytes(down: 330), peak: 1)
        ])
        let left = try await store.report(.init(interval: .init(start: start, end: boundary),
                                                adapter: nil, kind: .interface))
        let right = try await store.report(.init(interval: .init(start: boundary, duration: 60),
                                                 adapter: nil, kind: .interface))
        XCTAssertEqual(left.totals.down, 190)
        XCTAssertEqual(right.totals.down, 330)
        XCTAssertEqual(left.points.map(\.time), [start])
        XCTAssertEqual(right.points.map(\.time), [boundary])
        let partial = HistoryWindow(DateInterval(start: start.addingTimeInterval(20), end: boundary.addingTimeInterval(12)))
        XCTAssertEqual(partial.interval, DateInterval(start: start, duration: 120))
    }

    func testReadOnlyReportsRefreshTheirRankingAfterASeparateWrite() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("history.sqlite3").path
        let writer = HistoryStore(path: path)
        let reader = HistoryStore(path: path, readOnly: true)
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        let interval = DateInterval(start: start, duration: 60)
        let key = SeriesKey(kind: .app, adapter: "en0", name: "Safari")

        try await writer.write([RecordedTraffic(time: start, key: key, bytes: Bytes(down: 12), peak: 1)])
        let original = try await reader.report(.init(interval: interval, adapter: nil, kind: .app))
        XCTAssertEqual(original.rows.first?.bytes.down, 12)
        try await writer.write([RecordedTraffic(time: start, key: key, bytes: Bytes(down: 18), peak: 2)])
        let focused = try await reader.report(.init(interval: interval, adapter: nil, kind: .app, focus: "Safari"))
        XCTAssertEqual(focused.rows.first?.bytes.down, 30)
        XCTAssertEqual(focused.totals.down, 30)
    }

    func testCancelledQueryDoesNotBreakSubsequentReads() async throws {
        let store = HistoryStore(path: ":memory:")
        let query = HistoryQuery(interval: DateInterval(start: .now, duration: 600), adapter: nil, kind: .interface)
        let abandoned = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.report(query)
        }

        do {
            _ = try await abandoned.value
            XCTFail("An abandoned selection should exit before querying")
        } catch is CancellationError {}
        let fresh = try await store.report(query)
        XCTAssertTrue(fresh.points.isEmpty)
    }

    func testCurvePassesThroughSamplesWithoutOvershooting() {
        let samples = [
            CurveSample(x: 0, y: 0),
            CurveSample(x: 1, y: 90),
            CurveSample(x: 5, y: 100),
            CurveSample(x: 7, y: 20),
            CurveSample(x: 12, y: 20)
        ]
        let spans = TrafficCurve.spans(samples)
        XCTAssertEqual(spans.map(\.start), Array(samples.dropLast()))
        XCTAssertEqual(spans.map(\.end), Array(samples.dropFirst()))
        for span in spans {
            let bound = min(span.start.y, span.end.y)...max(span.start.y, span.end.y)
            XCTAssertTrue(bound.contains(span.control1.y))
            XCTAssertTrue(bound.contains(span.control2.y))
        }
        XCTAssertEqual(spans[1].control2.y, samples[2].y)
        XCTAssertEqual(spans[2].control1.y, samples[2].y)
    }

    func testCurvesStopAtMissingSamplesAndExplicitBreaks() {
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        let points = [
            Point(time: start, bytes: Bytes(down: 4)),
            Point(time: start.addingTimeInterval(60), bytes: Bytes(down: 7)),
            Point(time: start.addingTimeInterval(120), bytes: Bytes(), observed: false),
            Point(time: start.addingTimeInterval(180), bytes: Bytes(down: 11)),
            Point(time: start.addingTimeInterval(240), bytes: Bytes(down: 12), breakBefore: true)
        ]
        XCTAssertEqual(TrafficCurve.runs(points, maximumGap: 105).map(\.count), [2, 1, 1])
        let recorded = points.filter(\.observed)
        XCTAssertNil(TrafficCurve.inspectedPoint(in: recorded, at: start.addingTimeInterval(132), width: 60, live: false))
        XCTAssertEqual(TrafficCurve.inspectedPoint(in: recorded, at: start.addingTimeInterval(58), width: 60, live: false), points[0])
        XCTAssertEqual(TrafficCurve.inspectedPoint(in: recorded, at: start.addingTimeInterval(58), width: 60, live: true), points[1])
    }
}
