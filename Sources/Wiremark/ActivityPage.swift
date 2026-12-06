import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum HistoryChartMode: String, CaseIterable, Identifiable {
    case timeline = "Timeline", heatmap = "Heatmap"
    var id: Self { self }
}

struct HistorySelection: Equatable, Hashable {
    var kind = TrafficKind.interface
    var range = HistoryRange.today
    var adapter: String?
    var network: String?
    var focus: String?
    var zoom: DateInterval?
    var custom: DateInterval?

    func interval(at now: Date) -> DateInterval {
        zoom ?? (range == .custom ? custom : nil) ?? range.interval(now: now)
    }

    func query(for dates: DateInterval) -> HistoryQuery {
        return HistoryQuery(interval: HistoryWindow(dates).interval, adapter: adapter, kind: kind,
                            focus: focus, network: network)
    }
}

@MainActor
@Observable
final class ActivityState {
    struct Key: Hashable {
        var selection: HistorySelection
        var preview: Bool
        var clearGeneration: Int
        var calendarStart: Date?
    }

    struct Snapshot {
        var query: HistoryQuery
        var displayEnd: Date
        var revision: Int
        var report: HistoryReport
    }

    var selection = HistorySelection()
    var customStart = Calendar.current.startOfDay(for: .now)
    var customEnd = Date.now
    var mode = HistoryChartMode.timeline
    var search = ""
    var sort = RowSort.total
    var resolved: [String: String] = [:]
    private(set) var snapshots: [Key: Snapshot] = [:]
    private var snapshotOrder: [Key] = []

    func remember(_ snapshot: Snapshot, for key: Key) {
        snapshotOrder.removeAll { $0 == key }
        snapshotOrder.append(key)
        snapshots[key] = snapshot
        var rowCount = snapshots.values.reduce(0) { $0 + $1.report.rows.count }
        while snapshotOrder.count > 1 && (snapshotOrder.count > 8 || rowCount > 24_000) {
            let evicted = snapshots.removeValue(forKey: snapshotOrder.removeFirst())
            rowCount -= evicted?.report.rows.count ?? 0
        }
    }

    func apply(_ link: ActivityLink) {
        selection = HistorySelection(kind: link.kind, range: link.range, adapter: link.adapter,
                                     network: link.network, focus: link.focus)
        search = ""
    }

    func resetSource() {
        selection.adapter = nil
        selection.network = nil
        selection.focus = nil
        selection.zoom = nil
        resolved = [:]
    }

    func clearSnapshots() {
        snapshots.removeAll()
        snapshotOrder.removeAll()
        resolved = [:]
    }

    func updateCustomDates() {
        selection.custom = DateInterval(start: customStart, end: max(customEnd, customStart.addingTimeInterval(60)))
        selection.zoom = nil
    }
}

struct ActivityPage: View {
    @Environment(Monitor.self) private var monitor
    @Bindable var state: ActivityState
    @State private var failedRequest: Request?
    @State private var reportError: String?
    @State private var selectedEndpoint: TrafficRow?
    @State private var visibleRows = 60

    private struct Request: Equatable {
        var key: ActivityState.Key
        var query: HistoryQuery
        var displayEnd: Date
        var revision: Int
    }

    private var request: Request {
        let dates = state.selection.interval(at: monitor.reportTime)
        let query = state.selection.query(for: dates)
        let calendarStart: Date? = switch state.selection.range {
        case .today, .week, .thirtyDays, .month: query.interval.start
        default: nil
        }
        let key = ActivityState.Key(selection: state.selection, preview: monitor.preview,
                                    clearGeneration: monitor.clearGeneration, calendarStart: calendarStart)
        return Request(key: key, query: query, displayEnd: dates.end, revision: monitor.revision)
    }

    private var snapshot: ActivityState.Snapshot? { state.snapshots[request.key] }
    private var report: HistoryReport { snapshot?.report ?? .init() }
    private var interval: DateInterval { snapshot?.query.interval ?? request.query.interval }
    private var timelineInterval: DateInterval {
        DateInterval(start: interval.start, end: snapshot?.displayEnd ?? request.displayEnd)
    }
    private var activeError: String? { failedRequest == request ? reportError : nil }
    private var loading: Bool { snapshot == nil && activeError == nil }

    var body: some View {
        let request = request
        VStack(alignment: .leading, spacing: 15) {
            controls
            metrics
            chart
            breakdown
        }
        .onChange(of: request.key) { _, _ in visibleRows = 60 }
        .onChange(of: state.search) { _, _ in visibleRows = 60 }
        .task(id: request) {
            if let existing = state.snapshots[request.key],
               existing.query == request.query, existing.revision == request.revision { return }
            do {
                // Rapid clicks only start the final disk read.
                try await Task.sleep(for: .milliseconds(55))
                let fetched = try await monitor.report(request.query)
                try Task.checkCancellation()
                state.remember(.init(query: request.query, displayEnd: request.displayEnd, revision: request.revision,
                                     report: fetched), for: request.key)
                failedRequest = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                failedRequest = request
                reportError = error.localizedDescription
            }
        }
        .sheet(item: $selectedEndpoint) { row in
            EndpointDetails(row: row, preview: monitor.preview, initialName: state.resolved[row.name]) { name in
                state.resolved[row.name] = name
            }
            .preferredColorScheme(.dark)
        }
    }

    private var controls: some View {
        GlassCluster {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 9) {
                    FilterTabs(title: "Traffic source", values: TrafficKind.allCases, selection: state.selection.kind,
                               label: sourceLabel, symbol: sourceSymbol) { kind in
                        if kind != state.selection.kind {
                            state.selection.focus = nil
                            state.search = ""
                            state.selection.kind = kind
                        }
                    }
                    Spacer(minLength: 4)
                    Menu {
                        Button("All networks") { state.selection.network = nil }
                        Button("Unassigned traffic") { state.selection.network = NetworkIdentity.unassigned }
                        if !monitor.networks.isEmpty { Divider() }
                        ForEach(monitor.networks) { item in Button(item.title) { state.selection.network = item.id } }
                    } label: {
                        Label(state.selection.network.map(monitor.networkTitle) ?? "All networks", systemImage: "point.3.connected.trianglepath.dotted")
                            .lineLimit(1)
                    }
                    .help(state.selection.network.map(monitor.networkTitle) ?? "Filter by network")
                    Menu {
                        Button("All interfaces") { state.selection.adapter = nil }
                        Divider()
                        ForEach(adapterIDs, id: \.self) { id in
                            Button(adapterName(id)) { state.selection.adapter = id }
                        }
                    } label: {
                        Label(state.selection.adapter.map(adapterName) ?? "All interfaces", systemImage: "network")
                    }
                    .fixedSize()
                    Menu {
                        Button("Export timeline CSV") { export(timeline: true) }
                        Button("Export breakdown CSV") { export(timeline: false) }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .fixedSize()
                    .disabled(report.points.isEmpty && report.rows.isEmpty)
                    .help("Save the selected time range as CSV")
                }
                HStack(spacing: 9) {
                    FilterTabs(title: "Time range", values: HistoryRange.allCases, selection: state.selection.range,
                               label: { $0.rawValue }) { range in
                        guard range != state.selection.range else { return }
                        if range == .custom { state.updateCustomDates() }
                        state.selection.zoom = nil
                        state.selection.range = range
                    }
                    Spacer(minLength: 6)
                    FilterTabs(title: "Chart style", values: HistoryChartMode.allCases, selection: state.mode,
                               label: { $0.rawValue }) { state.mode = $0 }
                }
                if state.selection.range == .custom {
                    HStack(spacing: 16) {
                        DatePicker("From", selection: $state.customStart, in: ...Date.now)
                            .fixedSize()
                        DatePicker("To", selection: $state.customEnd, in: state.customStart...max(state.customStart, Date.now))
                            .fixedSize()
                        Spacer()
                    }
                    .onChange(of: state.customStart) { _, selection in
                        if selection > state.customEnd { state.customEnd = selection }
                        state.updateCustomDates()
                    }
                    .onChange(of: state.customEnd) { _, _ in state.updateCustomDates() }
                }
                if state.selection.zoom != nil || state.selection.focus != nil {
                    HStack(spacing: 8) {
                        if state.selection.zoom != nil {
                            Button("Reset zoom") { state.selection.zoom = nil }.buttonStyle(WireButtonStyle())
                        }
                        if let focus = state.selection.focus {
                            Text("Focused on").foregroundStyle(Ink.muted)
                            Button {
                                state.selection.focus = nil
                            } label: {
                                Label(state.resolved[focus] ?? AppIdentity(stored: focus).processName, systemImage: "xmark.circle")
                                    .lineLimit(1)
                            }
                            .buttonStyle(WireButtonStyle(highlighted: true))
                            .help("Clear focus")
                        }
                    }
                    .font(.system(size: 12))
                }
            }
        }
    }

    private func sourceLabel(_ kind: TrafficKind) -> String {
        switch kind {
        case .interface: "Device"
        case .app: "Apps"
        case .destination: "Endpoints"
        }
    }

    private func sourceSymbol(_ kind: TrafficKind) -> String {
        switch kind {
        case .interface: "laptopcomputer"
        case .app: "square.grid.2x2"
        case .destination: "globe"
        }
    }

    private var adapterIDs: [String] {
        Set(monitor.adapters.map(\.id)).union(monitor.dashboard.adapterUsage.keys).sorted()
    }

    private func adapterName(_ id: String) -> String {
        monitor.adapters.first(where: { $0.id == id })?.title ?? id
    }

    private var metrics: some View {
        HStack(spacing: 12) {
            Metric(title: "Downloaded", value: snapshot == nil ? "—" : Display.bytes(report.totals.down),
                   icon: "arrow.down", color: Ink.mint).panel(padding: 15)
            Metric(title: "Uploaded", value: snapshot == nil ? "—" : Display.bytes(report.totals.up),
                   icon: "arrow.up", color: Ink.amber).panel(padding: 15)
            Metric(title: "Total traffic", value: snapshot == nil ? "—" : Display.bytes(report.totals.total),
                   icon: "arrow.down.arrow.up", color: Ink.text).panel(padding: 15)
        }
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                PanelHeading(title: state.mode == .timeline ? "Traffic over time" : "Traffic intensity",
                             subtitle: chartSubtitle)
                Spacer()
                if state.mode == .timeline { TrafficLegend() }
            }
            if let reportError = activeError {
                EmptyState(icon: "exclamationmark.triangle", title: "History could not load",
                           message: reportError)
                    .frame(height: 213)
            } else if loading {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Loading traffic history")
                    .frame(maxWidth: .infinity)
                    .frame(height: 213)
            } else if report.points.isEmpty {
                EmptyState(icon: "chart.xyaxis.line", title: "No traffic in this range",
                           message: "Try a different time range or interface.")
                    .frame(height: 213)
            } else if state.mode == .timeline {
                TrafficChart(points: report.points, interval: timelineInterval,
                             bucketWidth: Double(snapshot?.query.bucketWidth ?? request.query.bucketWidth),
                             markers: monitor.preview ? [] : monitor.alerts,
                             select: { state.selection.zoom = $0 })
                    .frame(height: 213)
            } else {
                Heatmap(points: report.points, interval: interval, width: snapshot?.query.bucketWidth ?? request.query.bucketWidth) { state.selection.zoom = $0 }
                    .padding(.vertical, 4)
            }
        }
        .panel()
    }

    private var chartSubtitle: String {
        if state.mode == .heatmap { return "Combined bytes per block · Select a block to zoom" }
        let minutes = (snapshot?.query.bucketWidth ?? request.query.bucketWidth) / 60
        let resolution: String
        switch minutes {
        case 1: resolution = "1-minute totals"
        case ...59: resolution = "\(minutes)-minute totals"
        case ...1_439: resolution = "\(minutes / 60)-hour totals"
        case 1_440: resolution = "Daily totals"
        default: resolution = "\(minutes / 1_440)-day totals"
        }
        return resolution + " · Drag to zoom"
    }

    private var breakdown: some View {
        let rows = state.search.isEmpty ? report.rows : report.rows.filter { row in
            row.displayName.localizedCaseInsensitiveContains(state.search) ||
                state.resolved[row.name]?.localizedCaseInsensitiveContains(state.search) == true
        }
        let ordered = state.sort == .total ? rows : state.sort.rows(rows)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                PanelHeading(title: breakdownTitle, subtitle: breakdownSubtitle)
                Spacer()
                if !report.rows.isEmpty {
                    TextField("Search", text: $state.search)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 130)
                    Picker("Sort", selection: $state.sort) {
                        ForEach(RowSort.allCases) { item in Text(item.rawValue).tag(item) }
                    }
                    .labelsHidden().fixedSize()
                    .accessibilityLabel("Sort by")
                }
            }
            if snapshot == nil {
                Color.clear.frame(height: 57).accessibilityHidden(true)
            } else if rows.isEmpty {
                EmptyState(icon: state.selection.kind == .destination ? "globe" : "list.bullet",
                           title: state.search.isEmpty ? "No entries" : "No matching entries",
                           message: state.search.isEmpty ? emptyMessage : "Try a different search.")
            } else {
                columnHeaders
                LazyVStack(spacing: 0) {
                    ForEach(ordered.prefix(visibleRows)) { row in
                        historyRow(row)
                    }
                }
                if visibleRows < ordered.count {
                    Button("Show more") { visibleRows += 60 }
                        .buttonStyle(WireButtonStyle())
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .panel()
    }

    private var columnHeaders: some View {
        HStack(spacing: 9) {
            Eyebrow(state.selection.kind == .destination ? "Remote address" : "Name")
            Spacer()
            Eyebrow("Download").frame(width: 83, alignment: .trailing)
            Eyebrow("Upload").frame(width: 83, alignment: .trailing)
            Eyebrow("Peak rate").frame(width: 90, alignment: .trailing)
                .help("Highest observed rate on any single interface")
            Eyebrow("Total").frame(width: 82, alignment: .trailing)
            Color.clear.frame(width: 15)
        }
        .padding(.horizontal, 7).padding(.bottom, 4)
    }

    private func historyRow(_ row: TrafficRow) -> some View {
        let kind = state.selection.kind
        let title = kind == .interface
            ? (row.name == "device" ? "Wi-Fi and Ethernet" : adapterName(row.name))
            : (state.resolved[row.name] ?? row.displayName)
        return VStack(spacing: 0) {
            Button {
                if state.selection.kind == .destination {
                    if state.selection.focus == row.name { selectedEndpoint = row }
                    else { state.selection.focus = row.name; selectedEndpoint = row }
                } else if state.selection.kind == .app {
                    state.selection.focus = state.selection.focus == row.name ? nil : row.name
                }
            } label: {
                HStack(spacing: 9) {
                    if kind == .interface {
                        Image(systemName: "network").font(.system(size: 13))
                            .foregroundStyle(Ink.blue).frame(width: 30, height: 30)
                            .accessibilityHidden(true)
                    } else {
                        AppGlyph(name: row.name, endpoint: kind == .destination,
                                 pid: kind == .app ? monitor.activePID(for: row.name) : nil)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            .help(AppIdentity(stored: row.name).bundleIdentifier ?? title)
                        if title != row.name, state.selection.kind == .destination {
                            Text(row.name).font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                        }
                    }
                    Spacer(minLength: 2)
                    rowValue(Display.bytes(row.bytes.down), width: 83, color: Ink.mint)
                    rowValue(Display.bytes(row.bytes.up), width: 83, color: Ink.amber)
                    rowValue(Display.rate(row.peak), width: 90, color: Ink.muted)
                    rowValue(Display.bytes(row.bytes.total), width: 82, color: Ink.text)
                    Image(systemName: state.selection.kind == .destination ? "info.circle" : "chevron.right")
                        .frame(width: 15).foregroundStyle(state.selection.kind == .interface ? Color.clear : Ink.dim)
                }
                .padding(.horizontal, 7).padding(.vertical, 6)
                .background(state.selection.focus == row.name ? Ink.blue.opacity(0.10) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(state.selection.kind != .interface)
            .accessibilityRemoveTraits(state.selection.kind == .interface ? .isButton : [])
            Rectangle().fill(Ink.line.opacity(0.55)).frame(height: 1)
        }
    }

    private func rowValue(_ text: String, width: CGFloat, color: Color) -> some View {
        Text(text).font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: width, alignment: .trailing)
    }

    private var breakdownTitle: String {
        switch state.selection.kind {
        case .interface: "Device traffic"
        case .app: "Apps in this range"
        case .destination: "Endpoints in this range"
        }
    }

    private var breakdownSubtitle: String {
        switch state.selection.kind {
        case .interface:
            if let network = state.selection.network { return monitor.networkTitle(network) + " · Interface counters" }
            return state.selection.adapter == nil ? "Wi-Fi and Ethernet counters" : "Selected interface counters"
        case .app: return "Traffic observed for individual processes"
        case .destination: return "Remote IPs from observed sockets"
        }
    }

    private var emptyMessage: String {
        if state.selection.kind != .interface && !monitor.recordDetails && !monitor.preview {
            return "Enable app and endpoint recording in Settings to collect new entries."
        }
        return "Entries appear when Wiremark records traffic in the selected range."
    }

    private func export(timeline: Bool) {
        let current = report
        let rows = state.sort == .total ? current.rows : state.sort.rows(current.rows)
        let save = NSSavePanel()
        save.allowedContentTypes = [.commaSeparatedText]
        save.nameFieldStringValue = "wiremark-\(timeline ? "timeline" : "traffic")\(monitor.preview ? "-preview" : "").csv"
        save.begin { response in
            guard response == .OK, let destination = save.url else { return }
            do {
                let csv: String
                if timeline {
                    csv = "timestamp,download_bytes,upload_bytes\r\n" + current.points.map {
                        "\($0.time.ISO8601Format()),\($0.bytes.down),\($0.bytes.up)"
                    }.joined(separator: "\r\n")
                } else {
                    csv = "name,download_bytes,upload_bytes,total_bytes,peak_interface_bytes_per_second\r\n" + rows.map {
                        "\(Self.csvField($0.displayName)),\($0.bytes.down),\($0.bytes.up),\($0.bytes.total),\($0.peak)"
                    }.joined(separator: "\r\n")
                }
                try csv.write(to: destination, atomically: true, encoding: .utf8)
            } catch {
                monitor.settingsError = "Couldn’t export traffic. \(error.localizedDescription)"
            }
        }
    }

    static func csvField(_ name: String) -> String {
        let startsWithFormula = name.first.map { "=+-@\t\r\n".contains($0) } ?? false
        return "\"" + (startsWithFormula ? "'" : "") + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

private struct Heatmap: View {
    var points: [Point]
    var interval: DateInterval
    var width: Int64
    var select: (DateInterval) -> Void

    private var blockWidth: Double {
        let group = max(1, ceil(interval.duration / Double(width) / 168))
        return group * Double(width)
    }

    var body: some View {
        let blockWidth = blockWidth
        let plotStart = Date(timeIntervalSince1970: Double(RecordedTraffic.bucket(interval.start)))
        let count = max(1, Int(ceil(interval.end.timeIntervalSince(plotStart) / blockWidth)))
        let grouped = points.reduce(into: [Int: Int64]()) {
            let index = max(0, Int($1.time.timeIntervalSince(plotStart) / blockWidth))
            $0[index, default: 0] += $1.bytes.total
        }
        let maxBytes = max(1, grouped.values.max() ?? 0)
        let columns = min(24, count)
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
                ForEach(0..<count, id: \.self) { index in
                    let start = plotStart.addingTimeInterval(Double(index) * blockWidth)
                    let amount = grouped[index]
                    let intensity = Double(amount ?? 0) / Double(maxBytes)
                    Button {
                        let end = min(interval.end, start.addingTimeInterval(blockWidth))
                        if end > start { select(DateInterval(start: start, end: end)) }
                    } label: {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(amount == nil ? Ink.inset : Ink.mint.opacity(0.12 + 0.85 * sqrt(intensity)))
                            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Ink.line.opacity(0.8)) }
                            .frame(height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled(amount == nil)
                    .help("\(start.formatted()) · \(amount.map(Display.bytes) ?? "No sample")")
                    .accessibilityLabel("\(start.formatted()) · \(amount.map(Display.bytes) ?? "No sample")")
                }
            }
            HStack {
                Text(interval.start.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                Spacer()
                HStack(spacing: 5) {
                    Text("Low")
                    ForEach(0..<5) { index in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Ink.mint.opacity(0.12 + Double(index) * 0.21))
                            .frame(width: 10, height: 10)
                            .accessibilityHidden(true)
                    }
                    Text("High")
                }
                Spacer()
                Text(interval.end.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
            }
            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
        }
    }
}

private struct EndpointDetails: View {
    @Environment(\.dismiss) private var dismiss
    var row: TrafficRow
    var preview: Bool
    var initialName: String?
    var save: (String) -> Void
    @State private var hostname: String?
    @State private var lookupRunning = false
    @State private var lookupFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            PanelHeading(title: "Remote endpoint", subtitle: row.name)
            HStack {
                Metric(title: "Download", value: Display.bytes(row.bytes.down), color: Ink.mint, valueSize: 20)
                Metric(title: "Upload", value: Display.bytes(row.bytes.up), color: Ink.amber, valueSize: 20)
            }
            Rectangle().fill(Ink.line).frame(height: 1)
            if let hostname {
                Eyebrow("Reverse DNS hostname")
                Text(hostname).textSelection(.enabled)
            } else if lookupFailed {
                Text("The system resolver did not return a hostname.").foregroundStyle(Ink.muted)
            }
            Text("A reverse DNS hostname identifies the remote address as reported by DNS. Several services may share that address.")
                .font(.system(size: 12)).foregroundStyle(Ink.muted)
            HStack {
                Button(lookupRunning ? "Resolving…" : "Resolve hostname") {
                    lookupRunning = true
                    Task {
                        let name = await EndpointLookup.hostname(for: row.name)
                        hostname = name
                        lookupFailed = name == nil
                        lookupRunning = false
                        if let name { save(name) }
                    }
                }
                .buttonStyle(WireButtonStyle(highlighted: true))
                .disabled(preview || lookupRunning || hostname != nil)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(23).frame(width: 430).background(Ink.panel)
        .onAppear { hostname = initialName }
    }
}
