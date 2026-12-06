import SwiftUI
import UserNotifications

struct AlertsPage: View {
    @Environment(Monitor.self) private var monitor
    @Binding var showRules: Bool

    var body: some View {
        HStack(spacing: 9) {
            Button { showRules = false } label: { Label("Alert history", systemImage: "bell") }
                .buttonStyle(WireButtonStyle(highlighted: !showRules))
            Button { showRules = true } label: { Label("Rules", systemImage: "slider.horizontal.3") }
                .buttonStyle(WireButtonStyle(highlighted: showRules))
        }
        if showRules { rules }
        else { inbox }
    }

    private var rules: some View {
        @Bindable var monitor = monitor
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 15) {
                PanelHeading(title: "Monthly data budget", subtitle: "Applies to combined Wi-Fi and Ethernet traffic in the calendar month.")
                SettingRow(title: "Budget size", detail: "Enter 0 to turn the budget off.") {
                    UnitField(value: $monitor.budgetGB, unit: "GB")
                        .accessibilityLabel("Monthly budget in gigabytes")
                }
                Divider()
                SettingRow(title: "Notify before the budget is reached",
                           detail: "Wiremark records a warning and a separate alert at 100%.") {
                    Picker("Warning point", selection: $monitor.warningPercent) {
                        ForEach([50, 65, 75, 80, 90, 95], id: \.self) { value in
                            Text("\(value)%").tag(value)
                        }
                    }
                    .labelsHidden().frame(width: 100)
                    .disabled(monitor.budgetBytes == 0)
                }
            }
            .panel()
            VStack(alignment: .leading, spacing: 15) {
                PanelHeading(title: "Throughput", subtitle: "Rate alerts use combined download and upload.")
                SettingRow(title: "Speed limit alert", detail: "Alert when combined throughput reaches this rate. Enter 0 to turn it off.") {
                    UnitField(value: $monitor.thresholdMB, unit: "MB/s")
                        .accessibilityLabel("Speed alert threshold in megabytes per second")
                }
                Divider()
                SettingRow(title: "Unusual traffic spikes",
                           detail: "After 30 samples, alert above 1 MB/s when the rate reaches six times the recent median.") {
                    Toggle("Unusual traffic spikes", isOn: $monitor.spikeAlerts)
                        .labelsHidden().toggleStyle(.switch)
                }
                Text("Each speed or spike rule can alert once every five minutes.")
                    .font(.system(size: 11)).foregroundStyle(Ink.dim)
            }
            .panel()
        }
    }

    private var inbox: some View {
        let alerts = monitor.preview ? [] : monitor.alerts
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                PanelHeading(title: "Recorded alerts", subtitle: "Budget warnings, speed thresholds, and traffic spikes")
                Spacer()
                Text("\(alerts.count) \(alerts.count == 1 ? "event" : "events")")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
            }
            if alerts.isEmpty {
                EmptyState(icon: "bell.badge", title: "No alerts yet",
                           message: "When a rule is triggered, Wiremark records the event here.")
                    .padding(.vertical, 20)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(alerts) { alert in
                        HStack(spacing: 11) {
                            Image(systemName: alert.type.icon).font(.system(size: 15))
                                .foregroundStyle(Ink.amber)
                                .frame(width: 34, height: 34)
                                .background(Ink.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(alert.title).font(.system(size: 13, weight: .semibold))
                                Text(alert.detail).font(.system(size: 11)).foregroundStyle(Ink.muted)
                            }
                            Spacer()
                            Text(alert.time.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
                        }
                        .padding(.vertical, 9)
                        Divider()
                    }
                }
            }
        }
        .panel()
    }
}

struct SettingsPage: View {
    @Environment(Monitor.self) private var monitor
    @AppStorage("menuBarVisible") private var menuBarVisible = true
    @AppStorage("menuBarIconOnly") private var menuBarIconOnly = false
    @State private var showClear = false

    private var loginEnabled: Bool {
        monitor.loginStatus == .enabled || monitor.loginStatus == .requiresApproval
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            collection
            energy
            macOS
            storage
        }
        .task { await monitor.refreshSystemSettings() }
        .confirmationDialog("Delete recorded traffic and alerts?", isPresented: $showClear, titleVisibility: .visible) {
            Button("Delete History", role: .destructive) { Task { await monitor.clearHistory() } }
        } message: {
            Text("Wiremark will remove local traffic records and alert history. Your settings will be kept.")
        }
    }

    private var collection: some View {
        @Bindable var monitor = monitor
        return VStack(alignment: .leading, spacing: 14) {
            PanelHeading(title: "Data collection", subtitle: "Traffic is measured on this Mac.")
            SettingRow(title: "App and endpoint recording",
                       detail: "Save process names, remote IP addresses, and observed socket totals.") {
                Toggle("App and endpoint recording", isOn: $monitor.recordDetails)
                    .toggleStyle(.switch).labelsHidden()
            }
            Divider()
            SettingRow(title: "Traffic sources", detail: "Device totals use Wi-Fi and Ethernet. Tunnels and loopback can be viewed individually.") {
                VStack(alignment: .trailing, spacing: 5) {
                    sourceBadge("Interfaces", status: monitor.interfaceStatus)
                    sourceBadge("Sockets", status: monitor.socketStatus)
                }
            }
            Divider()
            SettingRow(title: "Wi-Fi network names", detail: "Use the local Wi-Fi name when macOS grants Location Services access. Router tracking works with this setting off.") {
                Toggle("Wi-Fi network names", isOn: $monitor.enableWiFiNames)
                    .toggleStyle(.switch).labelsHidden()
            }
            Divider()
            SettingRow(title: "Preview data", detail: "Explore sample traffic in a temporary database.") {
                Toggle("Preview data", isOn: Binding(get: { monitor.preview }, set: { monitor.setPreview($0) }))
                    .toggleStyle(.switch).labelsHidden()
            }
        }
        .panel()
    }

    private var energy: some View {
        @Bindable var monitor = monitor
        return VStack(alignment: .leading, spacing: 14) {
            PanelHeading(title: "Energy and performance")
            SettingRow(title: "Sampling mode",
                       detail: "Automatic slows down on battery. Low impact samples less often. Battery Saver records app and endpoint detail only in Live Monitor.") {
                Picker("Sampling mode", selection: $monitor.energyMode) {
                    ForEach(EnergyMode.allCases) { option in Text(option.rawValue).tag(option) }
                }
                .labelsHidden().frame(width: 124)
            }
            Text(monitor.onBattery ? "Mac power source · Battery or UPS" : "Mac power source · Power adapter")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.muted)
        }
        .panel()
    }

    private var macOS: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeading(title: "macOS integration")
            SettingRow(title: "Menu bar", detail: "Show Wiremark in the macOS menu bar.") {
                Toggle("Menu bar", isOn: $menuBarVisible).toggleStyle(.switch).labelsHidden()
            }
            Divider()
            SettingRow(title: "Menu bar display", detail: "Open the menu for full download and upload rates.") {
                Picker("Menu bar display", selection: $menuBarIconOnly) {
                    Text("Compact rates").tag(false)
                    Text("Icon only").tag(true)
                }
                .labelsHidden().frame(width: 124)
                .disabled(!menuBarVisible)
            }
            Divider()
            SettingRow(title: "Open at login",
                       detail: monitor.loginStatus == .requiresApproval
                       ? "Waiting for permission in macOS Login Items."
                       : "Start collecting when you sign in to this Mac.") {
                if monitor.loginStatus == .requiresApproval {
                    Button("Open Login Items") { monitor.openLoginSettings() }
                        .buttonStyle(WireButtonStyle())
                }
                Toggle("Open at login", isOn: Binding(get: { loginEnabled }, set: { monitor.setLaunchAtLogin($0) }))
                    .toggleStyle(.switch).labelsHidden()
            }
            Divider()
            SettingRow(title: "System notifications", detail: monitor.notificationStatus == .denied
                       ? "Notifications are blocked in macOS System Settings."
                       : "Show an macOS notification when a traffic rule is triggered.") {
                Toggle("System notifications", isOn: Binding(
                    get: { monitor.notifications && monitor.notificationStatus != .denied },
                    set: { enabled in Task { await monitor.setNotifications(enabled) } }
                ))
                .toggleStyle(.switch).labelsHidden()
            }
        }
        .panel()
    }

    private var storage: some View {
        @Bindable var monitor = monitor
        return VStack(alignment: .leading, spacing: 14) {
            PanelHeading(title: "Local history")
            SettingRow(title: "History retention", detail: "Traffic older than this window is removed automatically.") {
                Picker("History retention", selection: $monitor.retentionDays) {
                    ForEach([45, 90, 180, 365], id: \.self) { value in Text("\(value) days").tag(value) }
                }
                .labelsHidden().frame(width: 112)
            }
            Divider()
            SettingRow(title: "Clear stored history", detail: "Remove recorded traffic and alert events from this Mac.") {
                Button("Delete History…", role: .destructive) { showClear = true }
                    .buttonStyle(WireButtonStyle())
                    .foregroundStyle(Ink.amber)
            }
        }
        .panel()
    }

    private func sourceBadge(_ name: String, status: Monitor.SourceStatus) -> some View {
        HStack(spacing: 4) {
            StatusDot(color: status == .active ? Ink.mint : (status == .unavailable ? Ink.amber : Ink.dim))
            Text("\(name) · \(status.label)")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
        }
    }
}

private struct SettingRow<Control: View>: View {
    var title: String
    var detail: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(Ink.muted)
            }
            Spacer(minLength: 0)
            control
        }
    }
}

private struct UnitField: View {
    @Binding var value: Double
    var unit: String
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 7) {
            TextField(unit, text: $text)
                .multilineTextAlignment(.trailing)
                .frame(width: 76)
                .textFieldStyle(.roundedBorder)
                .focused($editing)
                .onSubmit { commit() }
            Text(unit).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
                .frame(width: 34, alignment: .leading)
        }
        .onAppear { text = formatted(value) }
        .onChange(of: editing) { _, isEditing in if !isEditing { commit() } }
        .onChange(of: value) { _, newValue in if !editing { text = formatted(newValue) } }
    }

    private func formatted(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
    }

    private func commit() {
        if let candidate = try? Double(text, format: .number.locale(.current)),
           candidate.isFinite, candidate >= 0, candidate <= 1_000_000 {
            value = candidate
        }
        text = formatted(value)
    }
}
