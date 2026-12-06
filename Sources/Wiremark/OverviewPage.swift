import SwiftUI

struct OverviewPage: View {
    @Environment(Monitor.self) private var monitor
    var openLive: () -> Void
    var openNetworks: () -> Void
    var openBudget: () -> Void
    var openActivity: (ActivityLink) -> Void

    private var data: Dashboard { monitor.dashboard }
    private var cap: Int64 { monitor.budgetBytes }
    private var budgetFraction: Double { cap > 0 ? min(1, Double(data.month.total) / Double(cap)) : 0 }
    private let calendar = Calendar.current

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                monthly.frame(maxWidth: .infinity)
                currentRates.frame(width: 272)
            }
            HStack(alignment: .top, spacing: 16) {
                week.frame(maxWidth: .infinity)
                interfaces.frame(width: 272)
            }
            topApps
        }
    }

    private var monthly: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Eyebrow("Monthly data usage", color: Ink.blue)
                Spacer()
                Text(monitor.reportTime.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Ink.muted)
            }
            Text(Display.bytes(data.month.total))
                .font(.system(size: 43, weight: .medium, design: .monospaced)).tracking(-2.8)
                .lineLimit(1).minimumScaleFactor(0.55)
                .padding(.top, 5)
                .accessibilityLabel("Monthly usage \(Display.bytes(data.month.total))")
            HStack {
                if cap > 0 {
                    Text("\(Display.bytes(max(0, cap - data.month.total))) left of \(Display.bytes(cap))")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.muted)
                } else {
                    Text(data.firstSample == nil ? "Waiting for the first traffic sample" : "Wi-Fi and Ethernet combined")
                        .font(.system(size: 11)).foregroundStyle(Ink.muted)
                }
                Spacer()
                Button(action: openBudget) {
                    HStack(spacing: 5) {
                        Text(cap > 0 ? "Edit budget" : "Set budget")
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.mint)
                }
                .buttonStyle(.plain)
            }
            if cap > 0 {
                ProgressView(value: budgetFraction)
                    .tint(budgetFraction >= 1 ? Ink.amber : Ink.blue)
                    .accessibilityLabel("Monthly budget used")
                    .accessibilityValue("\(Int(budgetFraction * 100)) percent")
                    .padding(.top, 9)
            } else {
                monthlyTrafficSplit
                    .padding(.top, 10)
            }
            Rectangle().fill(Ink.line).frame(height: 1).padding(.vertical, 11)
            HStack(spacing: 13) {
                Metric(title: "Today", value: Display.bytes(data.today.total), valueSize: 18)
                Metric(title: "Month-end estimate", value: projection, valueSize: 18)
                    .help("Based on elapsed time since the first recorded sample this month. At least one day is required.")
                Metric(title: "Days remaining", value: daysRemaining, valueSize: 18)
            }
        }
        .frame(minHeight: 162)
        .panel(tint: Color(red: 0.075, green: 0.083, blue: 0.113))
    }

    private var monthlyTrafficSplit: some View {
        let total = data.month.total
        let fraction = total > 0 ? Double(data.month.down) / Double(total) : 0
        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(total > 0 ? Ink.amber.opacity(0.8) : Ink.line)
                if total > 0 {
                    Capsule().fill(Ink.mint).frame(width: geometry.size.width * fraction)
                }
            }
        }
        .frame(height: 4)
        .accessibilityLabel("Monthly traffic split")
        .accessibilityValue("Download \(Display.bytes(data.month.down)), upload \(Display.bytes(data.month.up))")
        .help("Download \(Display.bytes(data.month.down)) · Upload \(Display.bytes(data.month.up))")
    }

    private var projection: String {
        let now = monitor.reportTime
        guard let first = data.monthFirstSample, let month = calendar.dateInterval(of: .month, for: now) else { return "—" }
        let elapsed = now.timeIntervalSince(max(first, month.start))
        guard elapsed >= 86_400 else { return "—" }
        let forecast = Double(data.month.total) * (1 + month.end.timeIntervalSince(now) / elapsed)
        return Display.bytes(Int64(min(forecast, Double(Int64.max) / 2)))
    }

    private var daysRemaining: String {
        let now = monitor.reportTime
        guard let month = calendar.dateInterval(of: .month, for: now) else { return "—" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: month.end).day ?? 1
        return String(max(0, days - 1))
    }

    private var currentRates: some View {
        let rate = monitor.preview ? monitor.latest?.total : monitor.latestDeviceRate
        let available = monitor.preview || (monitor.interfaceStatus == .active && rate != nil)
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Eyebrow("Current throughput")
                Spacer()
                Image(systemName: "waveform.path").foregroundStyle(Ink.mint).font(.system(size: 13))
            }
            Metric(title: "Download", value: available ? Display.rate(rate?.down ?? 0) : "—",
                   icon: "arrow.down", color: Ink.mint, valueSize: 21)
            Metric(title: "Upload", value: available ? Display.rate(rate?.up ?? 0) : "—",
                   icon: "arrow.up", color: Ink.amber, valueSize: 21)
            Button(action: openLive) {
                Label("Open Live Monitor", systemImage: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.muted)
            }
            .buttonStyle(.plain)
        }
        .frame(minHeight: 162)
        .panel()
    }

    private var week: some View {
        let total = data.days.map(\.bytes).sum
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                PanelHeading(title: "Last 7 days", subtitle: "\(Display.bytes(total.total)) recorded")
                Spacer()
                TrafficLegend()
            }
            if let first = data.days.first, let last = data.days.last, data.days.contains(where: \.observed) {
                TrafficChart(points: data.days, interval: DateInterval(start: first.time, end: last.time),
                             bucketWidth: 86_400, daily: true)
                    .frame(height: 139)
            } else {
                EmptyState(icon: "chart.xyaxis.line", title: "Waiting for traffic",
                           message: "Your daily download and upload totals will appear here.")
                    .frame(height: 139)
            }
        }
        .frame(height: 190)
        .panel()
    }

    private var interfaces: some View {
        let connected = monitor.adapters.filter { $0.active || data.adapterUsage[$0.id]?.total ?? 0 > 0 }
        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                PanelHeading(title: "Connections", subtitle: "Recorded this month")
                Spacer()
                Button(action: openNetworks) {
                    Image(systemName: "arrow.up.right").frame(width: 10)
                }
                .buttonStyle(WireButtonStyle())
                .help("View usage by network")
                .accessibilityLabel("View usage by network")
            }
            if let current = monitor.activeNetworkIDs.first {
                Button(action: openNetworks) {
                    HStack(spacing: 5) {
                        StatusDot(color: Ink.mint)
                        Text(monitor.networkTitle(current)).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 8))
                    }
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.blue)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Ink.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
            if connected.isEmpty {
                Text("Waiting for an active interface.").font(.system(size: 12)).foregroundStyle(Ink.muted)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            ForEach(connected.prefix(monitor.activeNetworkIDs.isEmpty ? 3 : 2)) { adapter in
                Button {
                    openActivity(.init(kind: .interface, adapter: adapter.id))
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: adapter.kind.icon).foregroundStyle(adapter.active ? Ink.mint : Ink.dim)
                            .frame(width: 21, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(adapter.name).foregroundStyle(Ink.text).font(.system(size: 12, weight: .medium))
                            Text(adapter.id + (adapter.active ? " · Active" : "")).foregroundStyle(Ink.dim)
                                .font(.system(size: 10, design: .monospaced))
                        }
                        Spacer(minLength: 5)
                        Text(Display.bytes(data.adapterUsage[adapter.id]?.total ?? 0)).foregroundStyle(Ink.muted)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                        Image(systemName: "chevron.right").foregroundStyle(Ink.dim).font(.system(size: 8))
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 190)
        .panel()
    }

    private var topApps: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                PanelHeading(title: "Top apps this month", subtitle: "Ranked by observed socket traffic")
                Spacer()
                Button { openActivity(.init(kind: .app)) } label: {
                    Label("View activity", systemImage: "arrow.up.right")
                }
                .buttonStyle(WireButtonStyle())
            }
            if data.topApps.isEmpty {
                EmptyState(icon: "app.dashed", title: "No app traffic recorded",
                           message: "Apps appear here after Wiremark observes their network activity.")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 8) {
                    ForEach(data.topApps) { app in
                        Button { openActivity(.init(kind: .app, focus: app.name)) } label: {
                            HStack(spacing: 8) {
                                AppGlyph(name: app.name, pid: monitor.activePID(for: app.name))
                                Text(app.displayName).lineLimit(1)
                                    .help(AppIdentity(stored: app.name).bundleIdentifier ?? app.displayName)
                                    .font(.system(size: 12, weight: .medium))
                                Spacer(minLength: 4)
                                Text(Display.bytes(app.bytes.total))
                                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
                            }
                            .padding(.horizontal, 9).padding(.vertical, 8)
                            .background(Ink.inset, in: RoundedRectangle(cornerRadius: 8))
                            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.line.opacity(0.65)) }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .panel()
    }
}
