import SwiftUI

struct NetworksPage: View {
    @Environment(Monitor.self) private var monitor
    var showActivity: (ActivityLink) -> Void
    @Binding var range: HistoryRange
    @State private var usage: [NetworkUsage] = []
    @State private var loadingError: String?
    @State private var loadedRange: HistoryRange?
    @State private var loadedPreview = false
    @State private var loadedGeneration = 0
    @State private var editing: NetworkIdentity?
    @State private var alias = ""

    private struct Request: Equatable {
        var interval: DateInterval
        var revision: Int
        var preview: Bool
        var range: HistoryRange
        var generation: Int
    }

    var body: some View {
        let interval = HistoryWindow(range.interval(now: monitor.reportTime)).interval
        let request = Request(interval: interval, revision: monitor.revision, preview: monitor.preview,
                              range: range, generation: monitor.clearGeneration)
        VStack(alignment: .leading, spacing: 14) {
            metrics
            networkList
        }
        .task(id: request) {
            do {
                try await Task.sleep(for: .milliseconds(55))
                let fetched = try await monitor.networkUsage(in: request.interval)
                try Task.checkCancellation()
                usage = fetched
                loadedRange = request.range
                loadedPreview = request.preview
                loadedGeneration = request.generation
                loadingError = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                loadingError = error.localizedDescription
                loadedRange = request.range
                loadedPreview = request.preview
                loadedGeneration = request.generation
                usage = []
            }
        }
        .sheet(item: $editing) { network in
            VStack(alignment: .leading, spacing: 14) {
                PanelHeading(title: "Rename network", subtitle: "Choose a label you’ll recognize on this Mac.")
                TextField("For example, Home or Office", text: $alias)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { save(network) }
                HStack {
                    Button("Use default name") { save(network, restore: true) }
                        .disabled(network.alias == nil)
                        .buttonStyle(WireButtonStyle())
                    Spacer()
                    Button("Cancel") { editing = nil }.keyboardShortcut(.cancelAction)
                    Button("Save") { save(network) }.keyboardShortcut(.defaultAction)
                        .disabled(alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(22)
            .frame(width: 410)
            .background(Ink.panel)
        }
    }

    private var ready: Bool {
        loadedRange == range && loadedPreview == monitor.preview && loadedGeneration == monitor.clearGeneration
    }

    private var metrics: some View {
        let identified = usage.filter { $0.id != NetworkIdentity.unassigned }
        let total = identified.map(\.bytes).sum
        let activeTitle = monitor.activeNetworkIDs.first.map(monitor.networkTitle) ?? "—"
        return HStack(spacing: 13) {
            Metric(title: "Current network", value: activeTitle,
                   icon: "wifi", color: Ink.blue, valueSize: 22)
                .panel(padding: 17)
                .help(monitor.activeNetworkIDs.isEmpty ? "Waiting to identify the connected router" : activeTitle)
            Metric(title: "Assigned traffic", value: ready ? Display.bytes(total.total) : "—", icon: "chart.bar.xaxis", valueSize: 23)
                .panel(padding: 17)
            Metric(title: "Active this period", value: ready ? String(identified.count) : "—",
                   icon: "point.3.connected.trianglepath.dotted", valueSize: 23)
                .panel(padding: 17)
        }
    }

    private var visibleIDs: [String] {
        let usageIDs = usage.map(\.id)
        let identified = usageIDs.filter { $0 != NetworkIdentity.unassigned }
        let seen = Set(identified)
        return identified + monitor.networks.map(\.id).filter { !seen.contains($0) } +
            (usageIDs.contains(NetworkIdentity.unassigned) ? [NetworkIdentity.unassigned] : [])
    }

    private var networkList: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                PanelHeading(title: "Network usage", subtitle: "Select a network for its timeline, apps, and endpoints.")
                Spacer()
                FilterTabs(title: "Usage period", values: [HistoryRange.today, .week, .thirtyDays, .month],
                           selection: range, label: { $0.rawValue }) { range = $0 }
            }
            if !ready {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Loading network usage")
                    .frame(maxWidth: .infinity).frame(height: 100)
            } else if let loadingError {
                EmptyState(icon: "exclamationmark.triangle", title: "Couldn’t read network usage", message: loadingError)
            } else if visibleIDs.isEmpty {
                EmptyState(icon: "wifi", title: "Waiting to identify a router",
                           message: "After your Mac connects and exchanges traffic, the router will appear here.")
            } else {
                let byID = Dictionary(uniqueKeysWithValues: usage.map { ($0.id, $0.bytes) })
                networkColumns
                VStack(spacing: 0) {
                    ForEach(visibleIDs, id: \.self) { id in
                        networkRow(id: id, bytes: byID[id] ?? .init())
                        Rectangle().fill(Ink.line.opacity(0.55)).frame(height: 1)
                    }
                }
                if visibleIDs.contains(NetworkIdentity.unassigned) {
                    Label("Unassigned includes history from before this upgrade and traffic recorded while a router couldn’t be identified.",
                          systemImage: "info.circle")
                        .font(.system(size: 11)).foregroundStyle(Ink.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .panel()
    }

    private var networkColumns: some View {
        HStack(spacing: 12) {
            Eyebrow("Network")
            Spacer()
            Eyebrow("Download").frame(width: 77, alignment: .trailing)
            Eyebrow("Upload").frame(width: 77, alignment: .trailing)
            Eyebrow("Total").frame(width: 78, alignment: .trailing)
            Color.clear.frame(width: 42)
        }
        .padding(.horizontal, 8)
    }

    private func networkRow(id: String, bytes: Bytes) -> some View {
        let item = monitor.networks.first { $0.id == id }
        let unassigned = id == NetworkIdentity.unassigned
        let connected = monitor.activeNetworkIDs.contains(id)
        return HStack(spacing: 10) {
            Button {
                showActivity(.init(kind: .interface, network: id, range: range))
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: item?.kind.icon ?? "questionmark")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .foregroundStyle(connected ? Ink.mint : Ink.blue)
                        .background((connected ? Ink.mint : Ink.blue).opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 7) {
                            Text(monitor.networkTitle(id)).font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            if connected {
                                Text("Connected").font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Ink.mint)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Ink.mint.opacity(0.12), in: Capsule())
                            }
                        }
                        Text(networkSubtitle(item, unassigned: unassigned))
                            .font(.system(size: 11)).foregroundStyle(Ink.muted).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    value(bytes.down, width: 77, color: Ink.mint)
                    value(bytes.up, width: 77, color: Ink.amber)
                    value(bytes.total, width: 78, color: Ink.text)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.dim).frame(width: 10)
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let item, !monitor.preview {
                Button {
                    alias = item.alias ?? ""
                    editing = item
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 22, height: 25)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Ink.muted)
                .help("Rename \(item.title)")
                .accessibilityLabel("Rename \(item.title)")
            } else {
                Color.clear.frame(width: 22)
            }
        }
        .padding(.horizontal, 8)
    }

    private func networkSubtitle(_ item: NetworkIdentity?, unassigned: Bool) -> String {
        if unassigned { return "Traffic without a router assignment" }
        guard let item else { return "Recorded router" }
        let medium = item.wifiName.map { "\(item.kind.rawValue) · \($0)" } ?? item.kind.rawValue
        return "\(medium) · ID \(item.shortID)"
    }

    private func value(_ bytes: Int64, width: CGFloat, color: Color) -> some View {
        Text(Display.bytes(bytes))
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(color).lineLimit(1)
            .frame(width: width, alignment: .trailing)
    }

    private func save(_ network: NetworkIdentity, restore: Bool = false) {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard restore || !trimmed.isEmpty else { return }
        let label = restore ? nil : String(trimmed.prefix(48))
        editing = nil
        Task { await monitor.renameNetwork(network.id, alias: label) }
    }
}
