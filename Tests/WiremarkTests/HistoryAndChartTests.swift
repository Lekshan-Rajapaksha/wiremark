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

    func testMeasuredBackgroundIntervalConnectsToFasterLiveSamples() {
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        let points = [
            Point(time: start, bytes: Bytes(down: 4)),
            Point(time: start.addingTimeInterval(45), bytes: Bytes(down: 7), measuredDuration: 45),
            Point(time: start.addingTimeInterval(47), bytes: Bytes(down: 8), measuredDuration: 2),
            Point(time: start.addingTimeInterval(49), bytes: .init(), observed: false),
            Point(time: start.addingTimeInterval(51), bytes: Bytes(down: 9), measuredDuration: 2)
        ]
        XCTAssertEqual(TrafficCurve.runs(points, maximumGap: 16).map(\.count), [3, 1])
    }

    func testHistoryPlotEndsAtCurrentTimeOrEndOfLastObservedBucket() {
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        let end = start.addingTimeInterval(625)
        let selection = HistorySelection(range: .tenMinutes)
        let dates = selection.interval(at: end)
        let window = selection.query(for: dates).interval
        let plot = DateInterval(start: window.start, end: dates.end)
        let current = Point(time: start.addingTimeInterval(600), bytes: Bytes(down: 28, up: 12))
        let older = Point(time: start.addingTimeInterval(480), bytes: Bytes(down: 52, up: 61))

        XCTAssertEqual(dates.duration, 600)
        XCTAssertGreaterThan(window.end, plot.end)
        let currentLine = TrafficCurve.plottedPoints(for: [current], in: plot, bucketWidth: 60)
        XCTAssertEqual(currentLine.map(\.time), [current.time, end])
        XCTAssertEqual(currentLine.map(\.bytes), [current.bytes, current.bytes])
        let olderLine = TrafficCurve.plottedPoints(for: [older], in: plot, bucketWidth: 60)
        XCTAssertEqual(olderLine.map(\.time), [older.time, older.time.addingTimeInterval(60)])
    }

    func testIsolatedLiveSampleDrawsItsMeasuredIntervalWithoutExtendingOutsidePlot() {
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        let point = Point(time: start.addingTimeInterval(12), bytes: Bytes(down: 34), measuredDuration: 30)
        let visible = DateInterval(start: start, duration: 30)
        let line = TrafficCurve.plottedPoints(for: [point], in: visible, bucketWidth: nil)

        XCTAssertEqual(line.map(\.time), [start, point.time])
        XCTAssertEqual(line.map(\.bytes), [point.bytes, point.bytes])
    }

    func testSocketHistorySpanningAMinutePreservesBytesAcrossAdjacentReports() async throws {
        let store = HistoryStore(path: ":memory:")
        let boundary = Date(timeIntervalSince1970: 1_770_000_000)
        let start = boundary.addingTimeInterval(-20)
        let end = boundary.addingTimeInterval(40)
        let key = SeriesKey(kind: .app, adapter: "en0", name: "Safari", network: "home")
        let bytes = Bytes(down: 90, up: 21)
        let rows = TrafficSlice.minutes(from: start, to: end).map { slice in
            RecordedTraffic(time: slice.time, key: key, bytes: slice.portion(of: bytes), peak: 10)
        }
        try await store.write(rows)
        let earlier = try await store.report(.init(interval: DateInterval(start: start, end: boundary),
                                                   adapter: nil, kind: .app, network: "home"))
        let later = try await store.report(.init(interval: DateInterval(start: boundary, end: end),
                                                 adapter: nil, kind: .app, network: "home"))
        XCTAssertEqual(earlier.totals, Bytes(down: 30, up: 7))
        XCTAssertEqual(earlier.totals + later.totals, bytes)
    }

    func testKeyboardMovesBetweenObservedSamplesAndClipsRangeToView() {
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        let next = start.addingTimeInterval(180)
        let end = next.addingTimeInterval(12)
        let observed = [Point(time: start, bytes: .init()), Point(time: next, bytes: .init())]
        XCTAssertEqual(TrafficCurve.adjacentPoint(in: observed, from: nil, by: 1)?.time, start)
        XCTAssertEqual(TrafficCurve.adjacentPoint(in: observed, from: start, by: 1)?.time, next)
        XCTAssertEqual(TrafficCurve.adjacentPoint(in: observed, from: next, by: -1)?.time, start)
        XCTAssertEqual(TrafficCurve.keyboardRange(from: next, to: start, width: 60,
                                                   in: DateInterval(start: start, end: end)),
                       DateInterval(start: start, end: end))
    }

    func testLiveReadingDistinguishesFreshStaleAndPausedSamples() {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
        func state(_ deadline: Date?, paused: Bool = false, unavailable: Bool = false) -> LiveReadingState {
            LiveReadingState(paused: paused, preview: false, unavailable: unavailable, deadline: deadline, now: now)
        }
        XCTAssertEqual(state(now.addingTimeInterval(1)), .recording)
        XCTAssertEqual(state(now), .stale)
        XCTAssertEqual(state(nil), .waiting)
        XCTAssertEqual(state(now, paused: true), .paused)
        XCTAssertEqual(state(now, unavailable: true), .unavailable)
    }
}
