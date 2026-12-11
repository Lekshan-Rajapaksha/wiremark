import AppKit
import Foundation
import Observation
import ServiceManagement
import UserNotifications

@MainActor
@Observable
final class Monitor {
    static let shared = Monitor()

    private(set) var dashboard = Dashboard()
    private(set) var networks: [NetworkIdentity] = []
    private(set) var activeNetworkIDs: [String] = []
    private(set) var menuRates: CompactMenuRates?
    private(set) var latestDeviceRate: Bytes?
    private(set) var sampleInterval: Int = 24
    private(set) var onBattery = false
    var enableWiFiNames: Bool {
        didSet {
            defaults.set(enableWiFiNames, forKey: "enableWiFiNames")
            networkDirty = true
            if enableWiFiNames { networkSource.requestWiFiNames() }
        }
    }
    var energyMode: EnergyMode {
        didSet {
            defaults.set(energyMode.rawValue, forKey: "energyMode")
            updateCadence()
        }
    }
    private(set) var adapters: [Adapter] = []
    private(set) var frames: [LiveFrame] = []
    private(set) var socketStatus = SourceStatus.starting
    private(set) var interfaceStatus = SourceStatus.starting
    private(set) var storeError: String?
    private(set) var revision = 0
    private(set) var clearGeneration = 0
    private(set) var reportTime = Date()
    private(set) var alerts: [TrafficAlert]
    private(set) var preview = false
    private(set) var paused = false
    private(set) var loginStatus = SMAppService.mainApp.status
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    var settingsError: String?
    var budgetGB: Double { didSet { defaults.set(budgetGB, forKey: "budgetGB"); reevaluateBudget() } }
    var warningPercent: Int { didSet { defaults.set(warningPercent, forKey: "warningPercent"); reevaluateBudget() } }
    var spikeAlerts: Bool { didSet { defaults.set(spikeAlerts, forKey: "spikeAlerts") } }
    var thresholdMB: Double { didSet { defaults.set(thresholdMB, forKey: "thresholdMB") } }
    var notifications: Bool { didSet { defaults.set(notifications, forKey: "notifications") } }
    var recordDetails: Bool {
        didSet {
            defaults.set(recordDetails, forKey: "recordDetails")
            if !recordDetails {
                disconnectSockets()
                if !paused && !preview { socketStatus = .off }
            } else if !paused && !preview && started {
                socketStatus = cadence.socketSeconds == nil ? .deferred : .starting
                startSockets(at: .now)
            }
        }
    }
    var retentionDays: Int {
        didSet {
            defaults.set(retentionDays, forKey: "retentionDays")
            lastPrune = .distantPast
            requestSave()
        }
    }

    struct CompactMenuRates: Equatable {
        var download: String
        var upload: String
        init(_ bytes: Bytes) {
            download = Display.compactRate(bytes.down)
            upload = Display.compactRate(bytes.up)
        }
    }

    enum SourceStatus: Equatable {
        case starting, active, unavailable, paused, off, deferred, preview
        var label: String {
            switch self {
            case .starting: "Starting"
            case .active: "Recording"
            case .unavailable: "Unavailable"
            case .paused: "Paused"
            case .off: "Off"
            case .deferred: "Live Monitor only"
            case .preview: "Preview data"
            }
        }
    }

    private struct RecordID: Hashable {
        var bucket: Int64
        var key: SeriesKey
    }

    private let defaults = UserDefaults.standard
    private let store: HistoryStore
    private let historyReader: HistoryStore
    @ObservationIgnored private var historyPrepared = false
    @ObservationIgnored private var previewStore: HistoryStore?
    @ObservationIgnored private var previewReady = false
    @ObservationIgnored private var previewSeed: Task<Void, Never>?
    @ObservationIgnored private var sampler = InterfaceSampler()
    @ObservationIgnored private var previousInterfaces: [String: InterfaceReading] = [:]
    @ObservationIgnored private var previousTime: Date?
    @ObservationIgnored private var previousInterval = 24
    @ObservationIgnored private var breakBeforeFrame = false
    @ObservationIgnored private var socketRead: NetTopRead?
    @ObservationIgnored private var socketGeneration = UUID()
    @ObservationIgnored private var socketDiffer = SocketDiffer()
    @ObservationIgnored private var socketRates: [SeriesKey: Bytes] = [:]
    @ObservationIgnored private var appRates: [String: Bytes] = [:]
    @ObservationIgnored private var activeProcessIDs: [String: Int32] = [:]
    @ObservationIgnored private var latestSocketSample: Date?
    @ObservationIgnored private var lastMeasuredSocketSample: Date?
    @ObservationIgnored private var socketRetry = Date.distantPast
    @ObservationIgnored private var lastDetailActivity = Date.distantPast
    @ObservationIgnored private var lastSocketRequest = Date.distantPast
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pending: [RecordID: RecordedTraffic] = [:]
    @ObservationIgnored private var pendingNetworks: [String: NetworkIdentity] = [:]
    @ObservationIgnored private var recentlySeenNetworks: [String: NetworkIdentity] = [:]
    @ObservationIgnored private var assignments = NetworkAssignments()
    @ObservationIgnored private var networkDirty = true
    @ObservationIgnored private var unsettledLinks: [String: Date] = [:]
    @ObservationIgnored private var lastNetworkRead = Date.distantPast
    @ObservationIgnored private var started = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var shownPage: Page?
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var samplingView = SamplingView.background
    @ObservationIgnored private var lowPower = false
    @ObservationIgnored private var cadence = SamplingPolicy(interfaceSeconds: 24, socketSeconds: 72, flushSeconds: 144)
    @ObservationIgnored private var lastActiveTraffic = Date()
    @ObservationIgnored private var latestPublishedMenuRate: Bytes?
    @ObservationIgnored private lazy var powerSource = PowerSourceObserver { [weak self] onBattery in
        guard let self, self.onBattery != onBattery else { return }
        self.onBattery = onBattery
        self.updateCadence()
    }
    @ObservationIgnored private var currentMonthUsage: Int64 = 0
    @ObservationIgnored private var networkNamesLoaded = false
    @ObservationIgnored private lazy var networkSource = NetworkIdentitySource(defaults: defaults) { [weak self] links in
        self?.networkChanged(links: links)
    }
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var resetInProgress = false
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var lastDashboardRefresh = Date.distantPast
    @ObservationIgnored private var lastPrune = Date.distantPast
    @ObservationIgnored private var engine = AlertEngine()
    @ObservationIgnored private var localDashboard = Dashboard()

    var latest: LiveFrame? { frames.last }
    var latestSocketMeasurement: Date? { lastMeasuredSocketSample }
    var socketSampleInterval: Int? { cadence.socketSeconds }
    func activePID(for name: String) -> Int32? { activeProcessIDs[name] }
    func networkTitle(_ id: String) -> String {
        if id == NetworkIdentity.unassigned { return "Unassigned traffic" }
        return networks.first { $0.id == id }?.title ?? "Network · " + String(id.suffix(4)).uppercased()
    }

    private func updateVisibility() {
        let dashboardVisible = shownPage != nil && !NSApp.isHidden && NSApp.windows.contains { window in
            window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }
        foreground = dashboardVisible && NSApp.isActive
        samplingView = SamplingView(liveOpen: shownPage == .live, dashboardVisible: dashboardVisible, appActive: NSApp.isActive)
    }

    var budgetBytes: Int64 { convert(budgetGB, scale: 1_000_000_000) }
    private var rules: RuleOptions {
        RuleOptions(budget: budgetBytes, warningPercent: warningPercent, spike: spikeAlerts,
                    threshold: convert(thresholdMB, scale: 1_000_000))
    }

    private init() {
        let directory = URL.applicationSupportDirectory.appending(path: "Wiremark")
        let databasePath = directory.appending(path: "traffic.sqlite3").path
        store = HistoryStore(path: databasePath)
        historyReader = HistoryStore(path: databasePath, readOnly: true)
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["warningPercent": 80, "spikeAlerts": true, "retentionDays": 90,
                                     "recordDetails": true])
        budgetGB = defaults.double(forKey: "budgetGB")
        warningPercent = defaults.integer(forKey: "warningPercent")
        spikeAlerts = defaults.bool(forKey: "spikeAlerts")
        thresholdMB = defaults.double(forKey: "thresholdMB")
        notifications = defaults.bool(forKey: "notifications")
        recordDetails = defaults.bool(forKey: "recordDetails")
        retentionDays = defaults.integer(forKey: "retentionDays")
        enableWiFiNames = defaults.bool(forKey: "enableWiFiNames")
        energyMode = defaults.string(forKey: "energyMode").flatMap(EnergyMode.init(rawValue:)) ?? .automatic
        alerts = defaults.data(forKey: "alerts").flatMap { try? JSONDecoder().decode([TrafficAlert].self, from: $0) } ?? []
    }

    func start() {
        guard !started else { return }
        started = true
        onBattery = powerSource.start()
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        updateVisibility()
        _ = networkSource
        if ProcessInfo.processInfo.arguments.contains("--preview") {
            setPreview(true)
        } else {
            updateCadence()
            tick()
        }
        Task { await refreshSystemSettings() }
    }

    func showPage(_ page: Page?) {
        let oldPage = shownPage
        shownPage = page
        updateVisibility()
        updateCadence()
        if foreground && !preview && oldPage != page,
           oldPage == nil || page == .overview && Date.now.timeIntervalSince(lastDashboardRefresh) > 10 {
            requestSave(showDashboard: true)
        }
    }

    func presentationChanged() {
        guard started else { return }
        updateVisibility()
        updateCadence()
        if foreground && !preview && Date.now.timeIntervalSince(lastSave) >= 15 {
            requestSave(showDashboard: true)
        }
    }

    func powerSettingsChanged() {
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        updateCadence()
    }

    func sleep() {
        guard started else { return }
        sleeping = true
        resetSampling()
        updateCadence()
        requestSave(showDashboard: false)
    }

    func wake() {
        guard started else { return }
        sleeping = false
        resetSampling()
        updateCadence()
        tick()
    }

    func setPaused(_ value: Bool) {
        guard paused != value, !preview else { return }
        paused = value
        resetSampling()
        interfaceStatus = value ? .paused : .starting
        socketStatus = value ? .paused : (recordDetails ? .starting : .off)
        updateCadence()
        if value { requestSave(showDashboard: foreground) }
        else { tick() }
    }

    private func updateCadence() {
        guard started, !sleeping, (!paused || preview), !preview || foreground else {
            timer?.invalidate()
            timer = nil
            return
        }
        let idle = Date.now.timeIntervalSince(lastActiveTraffic) > 90
        let policy = SamplingPolicy.choose(mode: energyMode, view: samplingView, onBattery: onBattery,
                                           lowPower: lowPower, quiet: idle)
        let previousSockets = cadence.socketSeconds
        cadence = policy

        if !preview && recordDetails {
            if policy.socketSeconds == nil {
                if socketStatus != .deferred {
                    disconnectSockets()
                    socketStatus = .deferred
                }
            } else if previousSockets == nil || socketStatus == .deferred {
                socketStatus = .starting
                startSockets(at: .now)
            } else if samplingView.isLive && previousSockets != policy.socketSeconds {
                startSockets(at: .now)
            }
        }

        guard timer == nil || sampleInterval != policy.interfaceSeconds else { return }
        let interval = policy.interfaceSeconds
        let nextSample = policy.nextInterfaceSample(at: .now, keeping: timer?.fireDate)
        sampleInterval = interval
        timer?.invalidate()
        let newTimer = Timer(timeInterval: Double(interval), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        newTimer.fireDate = nextSample
        newTimer.tolerance = Double(interval) * (samplingView == .live ? 0.1 : 0.25)
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    func setPreview(_ value: Bool) {
        guard value != preview else { return }
        preview = value
        frames = []
        resetSampling()
        updateCadence()
        if value {
            requestSave()
            dashboard = Dashboard()
            adapters = PreviewData.adapters
            networks = PreviewData.networks
            activeNetworkIDs = [PreviewData.home.id]
            interfaceStatus = .preview
            socketStatus = .preview
            reportTime = Date()
            if previewStore == nil {
                let memory = HistoryStore(path: ":memory:")
                previewStore = memory
                let now = reportTime
                previewSeed = Task {
                    do {
                        let records = await Task.detached(priority: .utility) { PreviewData.history(now: now) }.value
                        try await memory.write(records, networks: PreviewData.networks)
                        let sampleDashboard = try await memory.dashboard(now: now)
                        previewReady = true
                        if preview { dashboard = sampleDashboard; revision += 1 }
                    } catch {
                        settingsError = "Couldn’t load preview data. \(error.localizedDescription)"
                    }
                }
            } else if let previewStore {
                let time = reportTime
                Task {
                    await previewSeed?.value
                    guard preview else { return }
                    if let result = try? await previewStore.dashboard(now: time) { dashboard = result; revision += 1 }
                }
            }
            frames = (0..<180).reversed().map { PreviewData.frame(at: reportTime.addingTimeInterval(Double(-$0))) }
            revision += 1
        } else {
            adapters = []
            networks = networkNamesLoaded ? Array(recentlySeenNetworks.values) : []
            activeNetworkIDs = []
            dashboard = localDashboard
            interfaceStatus = paused ? .paused : .starting
            socketStatus = paused ? .paused : (recordDetails ? .starting : .off)
            reportTime = Date()
            revision += 1
            tick()
            requestSave(showDashboard: true)
        }
    }

    func networkUsage(in interval: DateInterval) async throws -> [NetworkUsage] {
        if preview {
            await previewSeed?.value
            return try await previewStore?.networkUsage(in: interval) ?? []
        }
        try await prepareHistory()
        return try await historyReader.networkUsage(in: interval)
    }

    private func prepareHistory() async throws {
        guard !historyPrepared else { return }
        try Task.checkCancellation()
        try await store.prepare()
        historyPrepared = true
    }

    func renameNetwork(_ id: String, alias: String?) async {
        guard !preview, id != NetworkIdentity.unassigned else { return }
        await saveTask?.value
        requestSave(showDashboard: false)
        await saveTask?.value
        do {
            try await store.renameNetwork(id: id, alias: alias)
            if var entry = recentlySeenNetworks[id] {
                entry.alias = alias
                recentlySeenNetworks[id] = entry
                updateNetworkList()
            }
        } catch {
            settingsError = "Couldn’t rename the network. \(error.localizedDescription)"
        }
    }

    func report(_ query: HistoryQuery) async throws -> HistoryReport {
        if preview {
            guard let previewStore else { return .init() }
            if !previewReady { await previewSeed?.value }
            return try await previewStore.report(query)
        }
        try await prepareHistory()
        return try await historyReader.report(query)
    }

    func refresh() {
        if preview {
            reportTime = Date()
            revision += 1
        } else {
            if socketRead == nil { socketRetry = .distantPast }
            requestSave(showDashboard: true)
        }
    }

    func refreshSystemSettings() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        loginStatus = SMAppService.mainApp.status
    }

    func setNotifications(_ enabled: Bool) async {
        if !enabled { notifications = false; return }
        do {
            notifications = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            await refreshSystemSettings()
        } catch {
            settingsError = error.localizedDescription
        }
    }

    func setLaunchAtLogin(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            settingsError = "Couldn’t change Open at Login. \(error.localizedDescription)"
        }
        loginStatus = SMAppService.mainApp.status
    }

    func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    func clearHistory() async {
        guard !resetInProgress else { return }
        resetInProgress = true
        await saveTask?.value
        do {
            try await store.clear()
            clearGeneration += 1
            pending.removeAll()
            pendingNetworks.removeAll()
            recentlySeenNetworks.removeAll()
            localDashboard = Dashboard()
            currentMonthUsage = 0
            if !preview {
                dashboard = localDashboard
                frames = []
                networks = []
                activeNetworkIDs = []
            }
            alerts.removeAll()
            persistAlerts()
            resetSampling()
            storeError = nil
            revision += 1
        } catch {
            settingsError = "Couldn’t clear history. \(error.localizedDescription)"
        }
        resetInProgress = false
    }

    func finish() async {
        started = false
        powerSource.stop()
        networkSource.stop()
        timer?.invalidate()
        timer = nil
        resetSampling()
        await saveTask?.value
        requestSave(showDashboard: false)
        await saveTask?.value
    }

    private func resetSampling() {
        previousInterfaces.removeAll()
        previousTime = nil
        breakBeforeFrame = true
        networkDirty = true
        assignments.reset()
        unsettledLinks.removeAll()
        latestDeviceRate = nil
        menuRates = nil
        engine.reset()
        disconnectSockets()
        socketRetry = .distantPast
    }

    private func disconnectSockets() {
        socketGeneration = UUID()
        socketRead = nil
        socketRates.removeAll()
        appRates.removeAll()
        activeProcessIDs.removeAll()
        socketDiffer = SocketDiffer()
        latestSocketSample = nil
        lastMeasuredSocketSample = nil
        lastSocketRequest = .distantPast
    }

    private func startSockets(at now: Date) {
        guard started, !sleeping, !paused, !preview, recordDetails,
              let socketSeconds = cadence.socketSeconds, socketRead == nil, now >= socketRetry else { return }
        let elapsed = now.timeIntervalSince(lastSocketRequest)
        guard elapsed + 0.15 >= Double(socketSeconds) else { return }
        if samplingView == .background && now.timeIntervalSince(lastDetailActivity) > 90 &&
            elapsed < Double(max(300, socketSeconds)) {
            return
        }
        let generation = UUID()
        socketGeneration = generation
        lastSocketRequest = now
        do {
            socketRead = try NetTopRead(previous: socketDiffer) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.socketGeneration == generation else { return }
                    self.socketRead = nil
                    if let result {
                        self.recordSockets(result)
                    } else {
                        self.socketFailed(at: .now)
                    }
                }
            }
        } catch {
            socketFailed(at: now)
        }
    }

    private func recordSockets(_ result: SocketReadResult) {
        if socketStatus != .active { socketStatus = .active }
        let end = result.capturedAt
        let start = latestSocketSample
        latestSocketSample = end
        socketDiffer = result.differ
        activeProcessIDs = socketDiffer.activePIDs
        if !socketDiffer.appLocations.isEmpty { AppIconCatalog.shared.observe(socketDiffer.appLocations) }
        guard let start else { return }
        let elapsed = end.timeIntervalSince(start)
        guard elapsed > 0 else { return }
        let slices = TrafficSlice.minutes(from: start, to: end)
        lastMeasuredSocketSample = end
        if networkDirty { refreshNetworks(now: end) }

        appRates.removeAll(keepingCapacity: true)
        socketRates.removeAll(keepingCapacity: true)
        for (key, bytes) in result.deltas {
            var attributed = key
            attributed.network = assignments.identity(on: key.adapter, since: start)?.id ?? NetworkIdentity.unassigned
            let rate = bytes.rate(over: elapsed)
            for slice in slices {
                let portion = slice.portion(of: bytes)
                if portion.total > 0 { record(slice.time, attributed, portion, peak: rate.total) }
            }
            if key.kind == .app {
                socketRates[key] = rate
                appRates[key.name, default: .init()] += rate
            }
        }
    }

    private func socketFailed(at date: Date) {
        disconnectSockets()
        socketStatus = .unavailable
        socketRetry = date.addingTimeInterval(60)
    }

    private func tick() {
        let now = Date()
        if preview {
            if foreground { append(PreviewData.frame(at: now)) }
            return
        }
        guard !paused, !sleeping, !resetInProgress else { return }
        let elapsed = previousTime.map { now.timeIntervalSince($0) }
        let gap = elapsed.map {
            SamplingPolicy.isDiscontinuity(elapsed: $0, previousSeconds: previousInterval, currentSeconds: sampleInterval)
        } ?? false
        if gap {
            resetSampling()
            if recordDetails && cadence.socketSeconds != nil { socketStatus = .starting }
        }
        if let readings = sampler.read(now: now) {
            previousTime = now
            previousInterval = sampleInterval
            if interfaceStatus != .active { interfaceStatus = .active }
            updateInterfaces(readings, now: now, elapsed: gap ? nil : elapsed)
        } else {
            if interfaceStatus != .unavailable { interfaceStatus = .unavailable }
            menuRates = nil
            latestDeviceRate = nil
        }

        if recordDetails {
            if cadence.socketSeconds != nil {
                if socketRead != nil && now.timeIntervalSince(lastSocketRequest) > 8 {
                    socketFailed(at: now)
                }
                startSockets(at: now)
            } else if socketStatus != .deferred {
                socketStatus = .deferred
            }
        } else if socketStatus != .off {
            socketStatus = .off
        }

        if now.timeIntervalSince(lastSave) >= Double(cadence.flushSeconds) {
            requestSave(showDashboard: foreground)
        }
        updateCadence()
    }

    private func networkChanged(links: [String]) {
        networkDirty = true
        let deadline = Date.now.addingTimeInterval(2)
        let physicalLinks = links.filter { name in adapters.contains { $0.id == name && $0.countsInTotal } }
        for adapter in physicalLinks {
            assignments.invalidate(adapter)
            unsettledLinks[adapter] = deadline
        }
        if !preview && !physicalLinks.isEmpty {
            if let timer, timer.fireDate > deadline { timer.fireDate = deadline }
        }
    }

    private func refreshNetworks(now: Date) {
        let refreshInterval: Double = activeNetworkIDs.isEmpty ? 30 : (foreground ? 90 : 300)
        guard networkDirty || now.timeIntervalSince(lastNetworkRead) >= refreshInterval else { return }
        networkDirty = false
        lastNetworkRead = now
        unsettledLinks = unsettledLinks.filter { $0.value > now }
        let eligible = adapters.filter { unsettledLinks[$0.id] == nil }
        let found = networkSource.read(adapters: eligible, now: now, wifiNames: enableWiFiNames)
        if !unsettledLinks.isEmpty { networkDirty = true }
        assignments.replace(found, at: now)
        let ids = Set(found.values.map(\.id)).sorted()
        if activeNetworkIDs != ids { activeNetworkIDs = ids }
        var listChanged = false
        for var network in found.values {
            let previous = recentlySeenNetworks[network.id]
            network.alias = previous?.alias
            network.wifiName = network.wifiName ?? previous?.wifiName
            if previous == nil || previous?.wifiName != network.wifiName ||
                now.timeIntervalSince(previous?.lastSeen ?? .distantPast) >= 300 {
                pendingNetworks[network.id] = network
                recentlySeenNetworks[network.id] = network
                listChanged = true
            }
        }
        if listChanged { updateNetworkList() }
    }

    private func updateNetworkList() {
        let sorted = recentlySeenNetworks.values.sorted { $0.lastSeen > $1.lastSeen }
        if !preview && sorted != networks { networks = sorted }
    }

    private func updateInterfaces(_ readings: [InterfaceReading], now: Date, elapsed: Double?) {
        let current = Dictionary(uniqueKeysWithValues: readings.map { ($0.adapter.id, $0) })
        if current.count != previousInterfaces.count ||
            current.values.contains(where: { previousInterfaces[$0.adapter.id]?.adapter != $0.adapter }) {
            var displayed = Dictionary(uniqueKeysWithValues: adapters.map { adapter in
                var inactive = adapter
                inactive.active = false
                return (adapter.id, inactive)
            })
            for reading in readings { displayed[reading.adapter.id] = reading.adapter }
            let list = displayed.values.sorted {
                if $0.active != $1.active { return $0.active }
                if $0.countsInTotal != $1.countsInTotal { return $0.countsInTotal }
                return $0.id.localizedStandardCompare($1.id) == .orderedAscending
            }
            if list != adapters {
                adapters = list
                networkDirty = true
            }
        }
        refreshNetworks(now: now)
        let previous = previousInterfaces
        previousInterfaces = current
        guard let elapsed else { return }
        let start = now.addingTimeInterval(-elapsed)
        let slices = TrafficSlice.minutes(from: start, to: now)

        var rates: [String: Bytes] = [:]
        var device = Bytes()
        var deviceSlices = [Bytes](repeating: .init(), count: slices.count)
        for (id, reading) in current {
            guard let last = previous[id], last.index == reading.index else { continue }
            let bytes = reading.bytes.since(last.bytes)
            let rate = bytes.rate(over: elapsed)
            rates[id] = rate
            if reading.adapter.countsInTotal { device += bytes }
            if id != "lo0", bytes.total > 0 { lastDetailActivity = now }
            let network = reading.adapter.countsInTotal
                ? (assignments.identity(on: id, since: start)?.id ?? NetworkIdentity.unassigned) : ""
            if bytes.total > 0 || (reading.adapter.active && !network.isEmpty && network != NetworkIdentity.unassigned) {
                let key = SeriesKey(kind: .interface, adapter: id, name: id, network: network)
                for (index, slice) in slices.enumerated() {
                    let portion = slice.portion(of: bytes)
                    record(slice.time, key, portion, peak: rate.total)
                    if reading.adapter.countsInTotal { deviceSlices[index] += portion }
                }
            }
        }

        let rate = device.rate(over: elapsed)
        let hasActiveInterface = current.values.contains { $0.adapter.countsInTotal && $0.adapter.active }
        if interfaceStatus == .active, hasActiveInterface || device.total > 0 {
            let key = SeriesKey(kind: .interface, adapter: "", name: "device")
            for (slice, portion) in zip(slices, deviceSlices) {
                record(slice.time, key, portion, peak: rate.total)
            }
            addAlerts(engine.rateAlerts(now: now, rate: rate.total, rules: rules, history: alerts))
        }
        if rate.total >= 2_000 { lastActiveTraffic = now }
        if latestDeviceRate != rate { latestDeviceRate = rate }
        if (defaults.object(forKey: "menuBarVisible") == nil || defaults.bool(forKey: "menuBarVisible")),
           !defaults.bool(forKey: "menuBarIconOnly") {
            if menuRates == nil || latestPublishedMenuRate != rate {
                latestPublishedMenuRate = rate
                let compact = CompactMenuRates(rate)
                if menuRates != compact { menuRates = compact }
            }
        } else if menuRates != nil {
            menuRates = nil
        }
        let detailFreshness = Double(cadence.socketSeconds ?? 0) * 1.4
        let hasDetail = cadence.socketSeconds != nil && lastMeasuredSocketSample.map {
            now.timeIntervalSince($0) <= detailFreshness
        } == true
        append(LiveFrame(time: now, adapters: rates, total: rate,
                         apps: hasDetail ? appRates : [:], detail: hasDetail ? socketRates : [:],
                         breakBefore: breakBeforeFrame, socketsObserved: hasDetail, measuredDuration: elapsed))
        breakBeforeFrame = false
    }

    private func append(_ frame: LiveFrame) {
        frames.append(frame)
        let cutoff = frame.time.addingTimeInterval(-900)
        if frames.count >= 960 {
            frames.removeFirst(max(30, frames.prefix { $0.time < cutoff }.count))
        } else if let oldest = frames.first, oldest.time < cutoff.addingTimeInterval(-60) {
            frames.removeFirst(frames.prefix { $0.time < cutoff }.count)
        }
    }

    private func record(_ time: Date, _ key: SeriesKey, _ bytes: Bytes, peak: Int64) {
        let row = RecordedTraffic(time: time, key: key, bytes: bytes, peak: peak)
        let identity = RecordID(bucket: row.bucket, key: key)
        if var accumulated = pending[identity] {
            accumulated.bytes += bytes
            accumulated.peak = max(accumulated.peak, peak)
            pending[identity] = accumulated
        } else {
            pending[identity] = row
        }
    }

    private func requestSave(showDashboard: Bool = false) {
        guard saveTask == nil, !resetInProgress else { return }
        let now = Date()
        lastSave = now
        let prune = now.timeIntervalSince(lastPrune) >= 3600
        guard showDashboard || prune || !networkNamesLoaded || !pending.isEmpty || !pendingNetworks.isEmpty else { return }
        let payload = pending
        let metadata = pendingNetworks
        pending.removeAll(keepingCapacity: true)
        pendingNetworks.removeAll(keepingCapacity: true)
        let before = prune ? Calendar.current.date(byAdding: .day, value: -retentionDays, to: now) : nil
        saveTask = Task(priority: showDashboard ? .userInitiated : .utility) {
            defer { saveTask = nil }
            do {
                try await store.write(Array(payload.values), networks: Array(metadata.values), pruneBefore: before)
                if prune { lastPrune = now }
            } catch {
                for (id, item) in payload {
                    var restored = pending[id] ?? .init(time: Date(timeIntervalSince1970: Double(item.bucket)),
                                                        key: item.key, bytes: .init(), peak: 0)
                    restored.bytes += item.bytes
                    restored.peak = max(restored.peak, item.peak)
                    pending[id] = restored
                }
                pendingNetworks.merge(metadata) { current, _ in current }
                storeError = error.localizedDescription
                return
            }
            do {
                if !networkNamesLoaded {
                    let stored = try await store.knownNetworks()
                    historyPrepared = true
                    for var entry in stored {
                        if var current = recentlySeenNetworks[entry.id] {
                            current.alias = entry.alias
                            current.wifiName = current.wifiName ?? entry.wifiName
                            entry = current
                        }
                        recentlySeenNetworks[entry.id] = entry
                    }
                    networkNamesLoaded = true
                    updateNetworkList()
                }
                if showDashboard && !preview {
                    reportTime = now
                    revision += 1
                }
                if showDashboard && !preview && shownPage == .overview {
                    localDashboard = try await store.dashboard(now: now)
                    lastDashboardRefresh = now
                    currentMonthUsage = localDashboard.month.total
                    if !preview { dashboard = localDashboard }
                } else if budgetBytes > 0 {
                    currentMonthUsage = try await store.monthlyUsage(now: now)
                }
                if storeError != nil { storeError = nil }
                reevaluateBudget()
            } catch {
                storeError = error.localizedDescription
            }
        }
    }

    private func reevaluateBudget() {
        guard !preview else { return }
        addAlerts(engine.budgetAlerts(now: Date(), monthly: currentMonthUsage, rules: rules, history: alerts))
    }

    private func addAlerts(_ new: [TrafficAlert]) {
        guard !new.isEmpty else { return }
        alerts.insert(contentsOf: new.reversed(), at: 0)
        if alerts.count > 250 {
            let month = Calendar.current.dateInterval(of: .month, for: Date())
            let retained = alerts.dropFirst(250).filter {
                ($0.type == .capWarning || $0.type == .capReached) && month?.contains($0.time) == true
            }
            alerts = Array(alerts.prefix(250)) + retained
        }
        persistAlerts()
        guard notifications else { return }
        for alert in new {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.detail
            content.sound = .default
            let request = UNNotificationRequest(identifier: alert.id.uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    private func persistAlerts() { defaults.set(try? JSONEncoder().encode(alerts), forKey: "alerts") }

    private func convert(_ value: Double, scale: Double) -> Int64 {
        guard value.isFinite, value > 0 else { return 0 }
        return Int64(min(value * scale, Double(Int64.max) / 2))
    }
}
