import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", live = "Live Monitor", activity = "Activity", networks = "Networks", alerts = "Alerts", settings = "Settings"
    var id: Self { self }
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .live: "waveform.path.ecg"
        case .activity: "clock.arrow.circlepath"
        case .networks: "point.3.connected.trianglepath.dotted"
        case .alerts: "bell"
        case .settings: "slider.horizontal.3"
        }
    }

    var subtitle: String {
        switch self {
        case .overview: "Traffic and data usage on this Mac."
        case .live: "Download and upload as they happen."
        case .activity: "Explore recorded traffic by time, app, or remote address."
        case .networks: "See how much data this Mac used on each router."
        case .alerts: "Review traffic events and manage alert rules."
        case .settings: "Manage collection, storage, and how Wiremark runs."
        }
    }

    var header: String { self == .overview ? "Network overview" : rawValue }
}

struct ActivityLink: Equatable {
    var kind: TrafficKind
    var focus: String? = nil
    var adapter: String? = nil
    var network: String? = nil
    var range: HistoryRange = .month
}

struct DashboardWindow: View {
    @Environment(Monitor.self) private var monitor
    @State private var page = Page.overview
    @State private var activity = ActivityState()
    @State private var networkRange = HistoryRange.month
    @State private var showRules = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Ink.line.opacity(0.7)).frame(width: 1)
            VStack(spacing: 0) {
                header
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            Color.clear.frame(height: 0).id("page-top").accessibilityHidden(true)
                            if let error = monitor.storeError {
                                Label("History storage issue · \(error)", systemImage: "exclamationmark.triangle")
                                    .font(.system(size: 12)).foregroundStyle(Ink.amber).panel(padding: 12)
                            }
                            switch page {
                            case .overview:
                                OverviewPage(
                                    openLive: { page = .live },
                                    openNetworks: { page = .networks },
                                    openBudget: { showRules = true; page = .alerts },
                                    openActivity: openActivity
                                )
                            case .live:
                                LivePage()
                            case .activity:
                                ActivityPage(state: activity)
                            case .networks:
                                NetworksPage(showActivity: openActivity, range: $networkRange)
                            case .alerts:
                                AlertsPage(showRules: $showRules)
                            case .settings:
                                SettingsPage()
                            }
                        }
                        .frame(maxWidth: 1260)
                        .padding(.horizontal, 27)
                        .padding(.top, 3)
                        .padding(.bottom, 24)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: page) { _, _ in reader.scrollTo("page-top", anchor: .top) }
                }
            }
            .background(Ink.canvas)
        }
        .background(Ink.canvas)
        .foregroundStyle(Ink.text)
        .tint(Ink.blue)
        .safeAreaPadding(.top, 0)
        .ignoresSafeArea(edges: .top)
        .onAppear { monitor.showPage(page) }
        .onChange(of: page) { _, selection in monitor.showPage(selection) }
        .onDisappear { monitor.showPage(nil) }
        .onChange(of: monitor.preview) { _, _ in activity.resetSource() }
        .onChange(of: monitor.clearGeneration) { _, _ in activity.clearSnapshots() }
        .alert("Wiremark", isPresented: Binding(
            get: { monitor.settingsError != nil },
            set: { if !$0 { monitor.settingsError = nil } }
        )) {
            Button("OK", role: .cancel) { monitor.settingsError = nil }
        } message: {
            Text(monitor.settingsError ?? "")
        }
    }

    private func openActivity(_ link: ActivityLink) {
        activity.apply(link)
        page = .activity
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().scaledToFit()
                    .frame(width: 37, height: 37)
                    .accessibilityHidden(true)
                Text("Wiremark")
                    .font(.system(size: 18, weight: .semibold)).tracking(-0.55)
            }
            .padding(.horizontal, 17)
            .padding(.top, 49)
            .padding(.bottom, 24)

            VStack(spacing: 4) {
                navButton(.overview)
                navButton(.live)
                navButton(.activity)
                navButton(.networks)
                navButton(.alerts)
            }
            .padding(.horizontal, 11)

            Spacer()
            navButton(.settings)
                .padding(.horizontal, 11)
                .padding(.bottom, 12)

            Rectangle().fill(Ink.line).frame(height: 1).padding(.horizontal, 16)
            HStack(spacing: 6) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.dim)
                Text("On-device storage")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.muted)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 17)
        }
        .frame(width: 185)
        .background {
            LinearGradient(colors: [Color(white: 0.057), Ink.sidebar, Ink.canvas],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    private func navButton(_ item: Page) -> some View {
        let selected = page == item
        return Button {
            if item == .alerts, page != .alerts { showRules = false }
            page = item
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.icon).font(.system(size: 13, weight: .medium))
                    .frame(width: 17)
                Text(item.rawValue).font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer(minLength: 1)
                if item == .alerts, !monitor.preview,
                   monitor.alerts.first.map({ Date.now.timeIntervalSince($0.time) < 3_600 }) == true {
                    Circle().fill(Ink.amber).frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(selected ? Ink.text : Ink.muted)
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(selected ? Color.white.opacity(0.085) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.105)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(page.header)
                    .font(.system(size: 32, weight: .semibold)).tracking(-1.1)
                    .accessibilityAddTraits(.isHeader)
                Text(page.subtitle)
                    .font(.system(size: 12)).foregroundStyle(Ink.muted)
            }
            Spacer()
            monitoringToolbar

        }
        .frame(maxWidth: 1250)
        .padding(.top, 41)
        .padding(.horizontal, 28)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) { Rectangle().fill(Ink.line.opacity(0.7)).frame(height: 1) }
    }

    private var monitoringToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                StatusDot(color: statusColor)
                Text(statusText).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(statusColor)
            }
            .padding(.leading, 5)
            Rectangle().fill(Color.white.opacity(0.15)).frame(width: 1, height: 14)
            Button {
                if monitor.preview { monitor.setPreview(false) }
                else { monitor.setPaused(!monitor.paused) }
            } label: {
                if monitor.preview {
                    Text("Exit preview").font(.system(size: 11, weight: .semibold))
                } else {
                    Image(systemName: monitor.paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10, weight: .semibold)).frame(width: 15)
                }
            }
            .buttonStyle(.plain)
            .padding(.trailing, 7)
            .accessibilityLabel(monitor.preview ? "Exit preview" : (monitor.paused ? "Resume monitoring" : "Pause monitoring"))
        }
        .padding(5)
        .modifier(GlassSurface(radius: 13))
    }

    private var statusText: String {
        if monitor.preview { return "Preview data" }
        if monitor.interfaceStatus == .unavailable { return "Counters unavailable" }
        return monitor.interfaceStatus == .active ? "Monitoring" : monitor.interfaceStatus.label
    }

    private var statusColor: Color {
        monitor.preview ? Ink.blue : (monitor.interfaceStatus == .active ? Ink.mint : Ink.amber)
    }
}
