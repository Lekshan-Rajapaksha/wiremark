import SwiftUI

struct LivePage: View {
    @Environment(Monitor.self) private var monitor
    @State private var window = WindowLength.minute
    @State private var adapter: String?
    @State private var focus: String?
    @State private var search = ""

    private enum WindowLength: Int, CaseIterable, Identifiable {
        case minute = 60, five = 300, fifteen = 900
        var id: Self { self }
        var label: String {
            switch self {
            case .minute: "60 sec"
            case .five: "5 min"
            case .fifteen: "15 min"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            filters
            readings
            activeApps
        }
        .onChange(of: monitor.preview) { _, _ in
            adapter = nil
            focus = nil
        }
    }

    private var filters: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Wi-Fi and Ethernet") { adapter = nil }
                Divider()
                ForEach(monitor.adapters) { item in
                    Button(item.title) { adapter = item.id }
                }
            } label: {
                Label(adapterName, systemImage: "network")
            }
            .fixedSize()
            if let focus {
                Button { self.focus = nil } label: {
                    Label(AppIdentity(stored: focus).processName, systemImage: "xmark.circle").lineLimit(1)
                }
                .buttonStyle(WireButtonStyle(highlighted: true))
                .help("Clear app focus")
            }
            Spacer()
            FilterTabs(title: "Live chart duration", values: WindowLength.allCases, selection: window,
                       label: { $0.label }) { window = $0 }
        }
    }

    private var adapterName: String {
        if let adapter { return monitor.adapters.first(where: { $0.id == adapter })?.title ?? adapter }
        return "Wi-Fi and Ethernet"
    }

    @ViewBuilder private var readings: some View {
        let sample = monitor.frames.last(where: isObserved)
        let sampledAt = focus != nil && !monitor.preview ? monitor.latestSocketMeasurement : sample?.time
        let seconds = focus == nil ? monitor.sampleInterval : (monitor.socketSampleInterval ?? monitor.sampleInterval)
        let source = focus == nil ? monitor.interfaceStatus : monitor.socketStatus
        let hasBaseline = source != .starting && (focus != nil || monitor.latestDeviceRate != nil)
        let deadline = hasBaseline ? sampledAt.map { $0.addingTimeInterval(Double(max(5, seconds * 3))) } : nil
        let now = Date.now
        let updates = [now] + (deadline.flatMap { $0 > now ? [$0] : nil } ?? [])
        TimelineView(.explicit(updates)) { context in
            let state = LiveReadingState(paused: monitor.paused, preview: monitor.preview,
                                         unavailable: source == .unavailable || source == .off || source == .deferred,
                                         deadline: deadline, now: max(context.date, .now))
            summary(state.isCurrent && monitor.latest.map(isObserved) == true)
            chart(state: state, sampledAt: sampledAt)
        }
    }

    private func summary(_ available: Bool) -> some View {
        let sample = monitor.latest.map(traffic) ?? .init()
        return HStack(spacing: 12) {
            Metric(title: "Download", value: available ? Display.rate(sample.down) : "—",
                   icon: "arrow.down", color: Ink.mint).panel(padding: 16)
            Metric(title: "Upload", value: available ? Display.rate(sample.up) : "—",
                   icon: "arrow.up", color: Ink.amber).panel(padding: 16)
            Metric(title: "Combined", value: available ? Display.rate(sample.total) : "—",
                   icon: "arrow.down.arrow.up").panel(padding: 16)
        }
    }

    private func chart(state: LiveReadingState, sampledAt: Date?) -> some View {
        let end = monitor.latest?.time ?? .now
        let start = end.addingTimeInterval(-Double(window.rawValue))
        let points = monitor.frames.filter { $0.time >= start }.map {
            Point(time: $0.time, bytes: traffic($0), observed: isObserved($0), breakBefore: $0.breakBefore,
                  measuredDuration: focus == nil ? $0.measuredDuration : nil)
        }
        let hasSamples = points.contains(where: \.observed)
        return VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    PanelHeading(title: "Throughput", subtitle: focus.map { "Socket activity for \(AppIdentity(stored: $0).processName)" } ?? (monitor.sampleInterval == 1 ? "Sampled every second" : "Sampled about every \(monitor.sampleInterval) seconds"))
                    if hasSamples || sampledAt != nil {
                        Text(sampledAt.map { "\(state.label) · Last sample \($0.formatted(.dateTime.hour().minute().second()))" } ?? state.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(state.isCurrent ? Ink.muted : Ink.amber)
                            .monospacedDigit()
                    }
                }
                Spacer()
                TrafficLegend()
            }
            if !hasSamples {
                EmptyState(icon: "waveform.path", title: state.label,
                           message: "Live download and upload rates will appear here.")
                    .frame(height: 215)
            } else {
                TrafficChart(points: points, interval: DateInterval(start: start, end: end),
                             isRate: true, rateEndsNow: state.isCurrent, bucketWidth: Double(max(9, monitor.sampleInterval)))
                    .frame(height: 226)
            }
        }
        .panel()
    }

    private var activeApps: some View {
        let entries = applications
        let visible = entries.filter { search.isEmpty || $0.displayName.localizedCaseInsensitiveContains(search) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                PanelHeading(title: "Active processes", subtitle: "Recent throughput · Select a process to focus")
                Spacer()
                if !entries.isEmpty {
                    TextField("Search apps", text: $search)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 145)
                }
            }
            if visible.isEmpty {
                EmptyState(icon: "list.bullet.rectangle", title: search.isEmpty ? "No active processes" : "No matching processes",
                           message: emptyMessage)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { entry in
                        Button {
                            focus = focus == entry.name ? nil : entry.name
                        } label: {
                            HStack(spacing: 10) {
                                AppGlyph(name: entry.name, pid: monitor.activePID(for: entry.name))
                                Text(entry.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    .help(AppIdentity(stored: entry.name).bundleIdentifier ?? entry.displayName)
                                Spacer()
                                rateText(entry.bytes.down, arrow: "↓", color: Ink.mint)
                                rateText(entry.bytes.up, arrow: "↑", color: Ink.amber)
                                Image(systemName: focus == entry.name ? "checkmark.circle.fill" : "chevron.right")
                                    .foregroundStyle(focus == entry.name ? Ink.mint : Ink.dim)
                                    .font(.system(size: 11)).frame(width: 13)
                            }
                            .padding(.vertical, 5).padding(.horizontal, 7)
                            .background(focus == entry.name ? Ink.mint.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(focus == entry.name ? .isSelected : [])
                        Rectangle().fill(Ink.line.opacity(0.5)).frame(height: 1)
                    }
                }
            }
        }
        .panel()
    }

    private var emptyMessage: String {
        if !search.isEmpty { return "Try a different search." }
        switch monitor.socketStatus {
        case .off: return "Enable app and endpoint recording in Settings to track processes."
        case .unavailable: return "macOS socket counters are currently unavailable."
        case .paused: return "Resume monitoring to see active processes."
        case .deferred: return "Battery Saver collects process details while Live Monitor is open."
        default: return "Observed process activity will appear here as connections transfer data."
        }
    }

    private var applications: [TrafficRow] {
        guard !monitor.paused || monitor.preview, let newest = monitor.latest?.time else { return [] }
        let recent = monitor.frames.suffix(8).filter {
            $0.socketsObserved && newest.timeIntervalSince($0.time) < Double(max(5, monitor.sampleInterval * 2))
        }
        var sum: [String: Bytes] = [:]
        for frame in recent {
            if let adapter {
                for (key, value) in frame.detail where key.kind == .app && key.adapter == adapter {
                    sum[key.name, default: .init()] += value
                }
            } else {
                for (app, value) in frame.apps { sum[app, default: .init()] += value }
            }
        }
        let rows = sum.map { TrafficRow(name: $0.key, bytes: $0.value.rate(over: Double(recent.count))) }
        return RowSort.total.rows(rows)
    }

    private func isObserved(_ frame: LiveFrame) -> Bool {
        if focus != nil { return frame.socketsObserved }
        return adapter.map { frame.adapters[$0] != nil } ?? true
    }

    private func traffic(_ frame: LiveFrame) -> Bytes {
        if let focus {
            if let adapter { return frame.detail[SeriesKey(kind: .app, adapter: adapter, name: focus)] ?? .init() }
            return frame.apps[focus] ?? .init()
        }
        if let adapter { return frame.adapters[adapter] ?? .init() }
        return frame.total
    }

    private func rateText(_ value: Int64, arrow: String, color: Color) -> some View {
        Text("\(arrow) \(Display.rate(value))")
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(color).lineLimit(1).frame(width: 103, alignment: .trailing)
    }
}
