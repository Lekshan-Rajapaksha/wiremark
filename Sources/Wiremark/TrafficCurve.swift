import Foundation

struct CurveSample: Equatable {
    var x: Double
    var y: Double
}

struct CurveSpan: Equatable {
    var start: CurveSample
    var control1: CurveSample
    var control2: CurveSample
    var end: CurveSample
}

enum TrafficCurve {
    static func runs(_ points: [Point], maximumGap: Double) -> [[Point]] {
        var runs: [[Point]] = []
        var run: [Point] = []
        var missing = false
        for point in points {
            guard point.observed else {
                missing = true
                continue
            }
            let coveredGap = max(maximumGap, point.measuredDuration ?? 0)
            if let previous = run.last, missing || point.breakBefore ||
                point.time.timeIntervalSince(previous.time) > coveredGap + 0.001 {
                runs.append(run)
                run = []
            }
            run.append(point)
            missing = false
        }
        if !run.isEmpty { runs.append(run) }
        return runs
    }

    static func plottedPoints(for run: [Point], in interval: DateInterval, bucketWidth: Double?) -> [Point] {
        guard let first = run.first, var last = run.last else { return run }
        if let bucketWidth {
            let end = min(interval.end, last.time.addingTimeInterval(bucketWidth))
            guard end > last.time else { return run }
            last.time = end
            return run + [last]
        }
        // A single live rate is the average over its measured interval.
        if run.count == 1, let duration = first.measuredDuration {
            var start = first
            start.time = max(interval.start, first.time.addingTimeInterval(-duration))
            if start.time < first.time { return [start, first] }
        }
        return run
    }

    // A shared tangent keeps adjacent spans smooth. Its magnitude is limited to
    // the smaller neighboring slope so each cubic stays inside its sample range.
    static func spans(_ samples: [CurveSample]) -> [CurveSpan] {
        guard samples.count >= 2 else { return [] }
        let slopes = zip(samples, samples.dropFirst()).map { left, right in
            right.x > left.x ? (right.y - left.y) / (right.x - left.x) : 0
        }
        let tangents = samples.indices.map { index in
            if index == 0 { return slopes[0] }
            if index == samples.count - 1 { return slopes[index - 1] }
            let incoming = slopes[index - 1]
            let outgoing = slopes[index]
            guard incoming != 0, outgoing != 0, incoming.sign == outgoing.sign else { return 0 }
            return abs(incoming) < abs(outgoing) ? incoming : outgoing
        }
        return slopes.indices.compactMap { index in
            let start = samples[index]
            let end = samples[index + 1]
            let third = (end.x - start.x) / 3
            guard third > 0 else { return nil }
            return CurveSpan(
                start: start,
                control1: CurveSample(x: start.x + third, y: start.y + tangents[index] * third),
                control2: CurveSample(x: end.x - third, y: end.y - tangents[index + 1] * third),
                end: end
            )
        }
    }

    static func inspectedPoint(in points: [Point], at time: Date, width: Double, live: Bool) -> Point? {
        let lower = insertionIndex(in: points, for: time)
        if lower < points.count, points[lower].time == time { return points[lower] }
        let previous = lower > 0 ? points[lower - 1] : nil
        if !live {
            guard let previous, time.timeIntervalSince(previous.time) < width else { return nil }
            return previous
        }
        let next = lower < points.count ? points[lower] : nil
        let previousDistance = previous.map { time.timeIntervalSince($0.time) } ?? .infinity
        let nextDistance = next.map { $0.time.timeIntervalSince(time) } ?? .infinity
        guard min(previousDistance, nextDistance) <= width / 2 else { return nil }
        return previousDistance <= nextDistance ? previous : next
    }

    static func adjacentPoint(in points: [Point], from time: Date?, by step: Int) -> Point? {
        guard !points.isEmpty else { return nil }
        guard let time else { return step > 0 ? points.first : points.last }
        let index = insertionIndex(in: points, for: time)
        let exact = points.indices.contains(index) && points[index].time == time
        let next = exact || step < 0 ? index + step : index
        return points[min(max(next, 0), points.count - 1)]
    }

    static func keyboardRange(from anchor: Date, to end: Date, width: Double, in interval: DateInterval) -> DateInterval? {
        let start = max(interval.start, min(anchor, end))
        let finish = min(interval.end, max(anchor, end).addingTimeInterval(width))
        guard finish.timeIntervalSince(start) >= 60 else { return nil }
        return DateInterval(start: start, end: finish)
    }

    private static func insertionIndex(in points: [Point], for time: Date) -> Int {
        var lower = 0
        var upper = points.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if points[middle].time < time { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }
}
