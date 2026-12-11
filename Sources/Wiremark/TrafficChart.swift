import SwiftUI

struct TrafficChart: View {
    var points: [Point]
    var interval: DateInterval
    var isRate = false
    var rateEndsNow = true
    var bucketWidth: Double = 60
    var daily = false
    var markers: [TrafficAlert] = []
    var select: ((DateInterval) -> Void)? = nil

    @FocusState private var keyboardFocused: Bool
    @State private var keyboardTime: Date?
    @State private var rangeStart: Date?

    var body: some View {
        let observed = points.filter(\.observed)
        let activePoint = keyboardTime.flatMap { time in observed.first { $0.time == time } }
        let plot = chart(observed: observed, high: ceiling(for: observed), keyboardTime: activePoint?.time)
        return keyboardControls(plot, observed: observed)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isRate ? "Live download and upload chart" : "Recorded download and upload chart")
            .accessibilityValue(activePoint.map(sampleSummary) ?? summary(observed))
            .accessibilityHint(select == nil ? "Use the arrow keys to inspect samples." :
                "Use the arrow keys to inspect samples. Press Space to mark the start of a range and Return to zoom.")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: _ = move(by: 1, in: observed)
                case .decrement: _ = move(by: -1, in: observed)
                @unknown default: break
                }
            }
            .accessibilityActions {
                if select != nil {
                    Button("Mark range start") { _ = markRangeStart(in: observed) }
                    Button("Zoom to selected range") { _ = applyRange() }
                        .disabled(keyboardRange == nil)
                }
            }
    }

    private func chart(observed: [Point], high: Double, keyboardTime: Date?) -> some View {
        let dates = tickDates
        return VStack(spacing: 6) {
            HStack(spacing: 9) {
                GeometryReader { geometry in
                    ForEach(0...4, id: \.self) { index in
                        let tick = Int64(Double(4 - index) / 4 * high)
                        let y = PlotScale.inset + PlotScale.height(in: geometry.size) * CGFloat(index) / 4
                        Text(label(tick))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .position(x: geometry.size.width / 2, y: y)
                    }
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(Ink.muted)
                .frame(width: isRate ? 78 : 67)
                .accessibilityHidden(true)

                ZStack {
                    PlotCanvas(points: points, interval: interval, high: high, markers: markers.map(\.time),
                               gap: bucketWidth * 1.8, measuredBucketWidth: isRate || daily ? nil : bucketWidth)
                        .equatable()
                    PlotInteraction(points: observed, interval: interval, high: high,
                                    bucketWidth: bucketWidth, isRate: isRate, daily: daily,
                                    keyboardTime: keyboardTime, keyboardRange: keyboardRange, select: select)
                }
            }
            GeometryReader { geometry in
                ForEach(Array(dates.enumerated()), id: \.offset) { index, date in
                    Text(axisLabel(date))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(width: 85, alignment: index == 0 ? .leading : (index == dates.count - 1 ? .trailing : .center))
                        .position(x: PlotScale.x(for: date, in: interval, width: geometry.size.width)
                                  + (index == 0 ? 42.5 : (index == dates.count - 1 ? -42.5 : 0)),
                                  y: geometry.size.height / 2)
                }
            }
            .frame(height: 14)
            .padding(.leading, isRate ? 87 : 76)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(Ink.dim)
            .accessibilityHidden(true)
        }
    }

    private func keyboardControls(_ plot: some View, observed: [Point]) -> some View {
        plot.focusable(!observed.isEmpty)
        .focused($keyboardFocused)
        .onKeyPress(.leftArrow) { move(by: -1, in: observed) ? .handled : .ignored }
        .onKeyPress(.rightArrow) { move(by: 1, in: observed) ? .handled : .ignored }
        .onKeyPress(.space, phases: .down) { _ in markRangeStart(in: observed) ? .handled : .ignored }
        .onKeyPress(.return, phases: .down) { _ in applyRange() ? .handled : .ignored }
        .onKeyPress(.escape) {
            guard keyboardTime != nil || rangeStart != nil else { return .ignored }
            resetKeyboardSelection()
            return .handled
        }
        .onChange(of: keyboardFocused) { _, focused in
            if !focused { resetKeyboardSelection() }
        }
        .onChange(of: interval) { previous, current in
            if !isRate, previous.start != current.start { resetKeyboardSelection() }
            if let keyboardTime, !current.contains(keyboardTime) { resetKeyboardSelection() }
        }
    }

    private var keyboardRange: DateInterval? {
        guard let rangeStart, let keyboardTime else { return nil }
        return TrafficCurve.keyboardRange(from: rangeStart, to: keyboardTime, width: bucketWidth, in: interval)
    }

    private func move(by step: Int, in observed: [Point]) -> Bool {
        guard let point = TrafficCurve.adjacentPoint(in: observed, from: keyboardTime, by: step) else { return false }
        keyboardTime = point.time
        return true
    }

    private func markRangeStart(in observed: [Point]) -> Bool {
        guard select != nil, let time = keyboardTime ?? observed.first?.time else { return false }
        keyboardTime = time
        rangeStart = time
        return true
    }

    private func applyRange() -> Bool {
        guard let select, let keyboardRange else { return false }
        resetKeyboardSelection()
        select(keyboardRange)
        return true
    }

    private func resetKeyboardSelection() {
        keyboardTime = nil
        rangeStart = nil
    }

    private func ceiling(for points: [Point]) -> Double {
        let top = Double(points.reduce(Int64(0)) { max($0, $1.bytes.down, $1.bytes.up) })
        guard top > 0 else { return isRate ? 4_000 : 4_000_000 }
        let magnitude = pow(10.0, floor(log10(top / 4)))
        let step = [1.0, 2.0, 2.5, 5.0, 10.0].first { $0 * magnitude * 4 >= top } ?? 10
        return max(4, step * magnitude * 4)
    }

    private var tickDates: [Date] {
        if daily { return points.map(\.time) }
        return (0...4).map { interval.start.addingTimeInterval(interval.duration * Double($0) / 4) }
    }

    private func summary(_ observed: [Point]) -> String {
        guard let latest = observed.last else { return "No samples" }
        if isRate { return "Latest download \(label(latest.bytes.down)), upload \(label(latest.bytes.up))" }
        let total = observed.reduce(into: Bytes()) { $0 += $1.bytes }
        return "Download \(label(total.down)), upload \(label(total.up))"
    }

    private func label(_ number: Int64) -> String { isRate ? Display.rate(number) : Display.bytes(number) }

    private func sampleSummary(_ point: Point) -> String {
        let time = point.time.formatted(.dateTime.month(.abbreviated).day().hour().minute().second())
        let selection = rangeStart == nil ? "" : " · Range start marked"
        return "\(time) · Download \(label(point.bytes.down)), upload \(label(point.bytes.up))\(selection)"
    }

    private func axisLabel(_ date: Date) -> String {
        if daily { return date.formatted(.dateTime.weekday(.abbreviated)) }
        if isRate {
            let seconds = Int(interval.end.timeIntervalSince(date).rounded())
            if seconds == 0 { return rateEndsNow ? "Now" : date.formatted(.dateTime.hour().minute().second()) }
            if seconds < 60 { return "−\(seconds)s" }
            let remainder = seconds % 60
            return "−\(seconds / 60)m" + (remainder == 0 ? "" : " \(remainder)s")
        }
        return interval.duration <= 86_400
            ? date.formatted(.dateTime.hour().minute())
            : date.formatted(.dateTime.month(.abbreviated).day())
    }
}

private enum PlotScale {
    static let inset: CGFloat = 7

    static func height(in size: CGSize) -> CGFloat { max(1, size.height - inset * 2) }

    static func x(for date: Date, in interval: DateInterval, width: CGFloat) -> CGFloat {
        x(for: date.timeIntervalSince(interval.start), duration: interval.duration, width: width)
    }

    static func x(for offset: Double, duration: Double, width: CGFloat) -> CGFloat {
        let fraction = min(1, max(0, offset / max(duration, 1)))
        return inset + fraction * max(1, width - inset * 2)
    }

    static func y(for value: Double, high: Double, size: CGSize) -> CGFloat {
        inset + height(in: size) * (1 - value / high)
    }

    static func date(at x: CGFloat, in interval: DateInterval, width: CGFloat) -> Date {
        let fraction = min(1, max(0, (x - inset) / max(1, width - inset * 2)))
        return interval.start.addingTimeInterval(fraction * interval.duration)
    }
}

private struct PlotCanvas: View, Equatable {
    var points: [Point]
    var interval: DateInterval
    var high: Double
    var markers: [Date]
    var gap: Double
    var measuredBucketWidth: Double?

    var body: some View {
        Canvas { context, size in
            let height = PlotScale.height(in: size)
            let left = PlotScale.inset
            let right = max(left, size.width - left)
            for index in 0...4 {
                let y = left + height * CGFloat(index) / 4
                let line = Path { path in
                    path.move(to: CGPoint(x: left, y: y))
                    path.addLine(to: CGPoint(x: right, y: y))
                }
                context.stroke(line, with: .color(Ink.line),
                               style: StrokeStyle(lineWidth: 1, dash: index == 4 ? [] : [3, 5]))
            }

            let runs = TrafficCurve.runs(points, maximumGap: gap).map {
                TrafficCurve.plottedPoints(for: $0, in: interval, bucketWidth: measuredBucketWidth)
            }
            draw(runs, using: \.up, color: Ink.amber, in: context, size: size)
            draw(runs, using: \.down, color: Ink.mint, in: context, size: size)

            for date in markers where interval.contains(date) {
                let x = PlotScale.x(for: date, in: interval, width: size.width)
                let rectangle = CGRect(x: x - 2.5, y: 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: rectangle), with: .color(Ink.amber))
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ runs: [[Point]], using key: KeyPath<Bytes, Int64>, color: Color,
                      in context: GraphicsContext, size: CGSize) {
        let bottom = PlotScale.inset + PlotScale.height(in: size)
        let fill = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [color.opacity(0.24), color.opacity(0.025)]),
            startPoint: CGPoint(x: 0, y: PlotScale.inset), endPoint: CGPoint(x: 0, y: bottom)
        )
        func plot(_ sample: CurveSample) -> CGPoint {
            CGPoint(x: PlotScale.x(for: sample.x, duration: interval.duration, width: size.width),
                    y: PlotScale.y(for: sample.y, high: high, size: size))
        }
        func sample(_ point: Point) -> CurveSample {
            CurveSample(x: point.time.timeIntervalSince(interval.start), y: Double(point.bytes[keyPath: key]))
        }
        let bridges = Path { path in
            for (earlier, later) in zip(runs, runs.dropFirst()) {
                guard let end = earlier.last, let start = later.first, end.time < start.time else { continue }
                path.move(to: plot(sample(end)))
                path.addLine(to: plot(sample(start)))
            }
        }
        context.stroke(bridges, with: .color(color.opacity(0.6)),
                       style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [3, 4]))
        for run in runs {
            let samples = run.map(sample)
            guard let first = samples.first, let last = samples.last else { continue }
            let start = plot(first)
            if samples.count == 1 {
                let rectangle = CGRect(x: start.x - 2, y: start.y - 2, width: 4, height: 4)
                context.fill(Path(ellipseIn: rectangle), with: .color(color))
                continue
            }
            let spans = TrafficCurve.spans(samples)
            let line = Path { path in
                path.move(to: start)
                for span in spans {
                    path.addCurve(to: plot(span.end), control1: plot(span.control1), control2: plot(span.control2))
                }
            }
            var area = line
            area.addLine(to: CGPoint(x: plot(last).x, y: bottom))
            area.addLine(to: CGPoint(x: start.x, y: bottom))
            area.closeSubpath()
            context.fill(area, with: fill)
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
        }
    }
}

private struct PlotInteraction: View {
    var points: [Point]
    var interval: DateInterval
    var high: Double
    var bucketWidth: Double
    var isRate: Bool
    var daily: Bool
    var keyboardTime: Date?
    var keyboardRange: DateInterval?
    var select: ((DateInterval) -> Void)?

    @State private var inspectedTime: Date?
    @State private var drag: ClosedRange<CGFloat>?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let plotHeight = PlotScale.height(in: size)
            let inspected = (keyboardTime ?? inspectedTime).flatMap {
                TrafficCurve.inspectedPoint(in: points, at: $0, width: bucketWidth, live: isRate)
            }
            ZStack(alignment: .topLeading) {
                if let drag {
                    Rectangle().fill(Ink.blue.opacity(0.12))
                        .overlay { Rectangle().strokeBorder(Ink.blue.opacity(0.58)) }
                        .frame(width: max(1, drag.upperBound - drag.lowerBound), height: plotHeight)
                        .offset(x: drag.lowerBound, y: PlotScale.inset)
                } else if let keyboardRange {
                    let left = PlotScale.x(for: keyboardRange.start, in: interval, width: size.width)
                    let right = PlotScale.x(for: keyboardRange.end, in: interval, width: size.width)
                    Rectangle().fill(Ink.blue.opacity(0.12))
                        .overlay { Rectangle().strokeBorder(Ink.blue.opacity(0.58)) }
                        .frame(width: max(1, right - left), height: plotHeight)
                        .offset(x: left, y: PlotScale.inset)
                }
                if drag == nil, let inspected {
                    let x = PlotScale.x(for: inspected.time, in: interval, width: size.width)
                    Path { path in
                        path.move(to: CGPoint(x: x, y: PlotScale.inset))
                        path.addLine(to: CGPoint(x: x, y: plotHeight + PlotScale.inset))
                    }
                    .stroke(Ink.muted.opacity(0.42), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .allowsHitTesting(false)
                    dot(inspected.bytes.down, x: x, size: size, color: Ink.mint)
                    dot(inspected.bytes.up, x: x, size: size, color: Ink.amber)
                    inspection(inspected)
                        .offset(x: x > size.width - 198 ? max(0, x - 190) : x + 11, y: 11)
                        .allowsHitTesting(false)
                }
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            let date = PlotScale.date(at: location.x, in: interval, width: size.width)
                            let next = TrafficCurve.inspectedPoint(in: points, at: date, width: bucketWidth, live: isRate)?.time
                            if inspectedTime != next { inspectedTime = next }
                        case .ended:
                            inspectedTime = nil
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 5)
                            .onChanged { value in
                                guard select != nil else { return }
                                let first = clamp(value.startLocation.x, in: size.width)
                                let last = clamp(value.location.x, in: size.width)
                                drag = min(first, last)...max(first, last)
                            }
                            .onEnded { _ in
                                defer { drag = nil; inspectedTime = nil }
                                guard let drag, let select, drag.upperBound - drag.lowerBound >= 8 else { return }
                                let start = PlotScale.date(at: drag.lowerBound, in: interval, width: size.width)
                                let end = PlotScale.date(at: drag.upperBound, in: interval, width: size.width)
                                guard end.timeIntervalSince(start) >= 60 else { return }
                                select(DateInterval(start: start, end: end))
                            }
                    )
            }
        }
        .accessibilityHidden(true)
    }

    private func clamp(_ x: CGFloat, in width: CGFloat) -> CGFloat {
        min(max(PlotScale.inset, width - PlotScale.inset), max(PlotScale.inset, x))
    }

    private func dot(_ value: Int64, x: CGFloat, size: CGSize, color: Color) -> some View {
        Circle().fill(color).overlay { Circle().strokeBorder(Ink.canvas, lineWidth: 1.5) }
            .frame(width: 7, height: 7)
            .position(x: x, y: PlotScale.y(for: Double(value), high: high, size: size))
            .allowsHitTesting(false)
    }

    private func inspection(_ point: Point) -> some View {
        let format = isRate ? Date.FormatStyle.dateTime.hour().minute().second() : .dateTime.month(.abbreviated).day().hour().minute()
        return VStack(alignment: .leading, spacing: 5) {
            Text(daily ? point.time.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) : point.time.formatted(format))
                .foregroundStyle(Ink.text)
            Text("↓  \(isRate ? Display.rate(point.bytes.down) : Display.bytes(point.bytes.down))").foregroundStyle(Ink.mint)
            Text("↑  \(isRate ? Display.rate(point.bytes.up) : Display.bytes(point.bytes.up))").foregroundStyle(Ink.amber)
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .padding(10)
        .background(Ink.inset, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.line) }
    }
}
