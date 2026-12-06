import Foundation

enum PreviewData {
    static let home = NetworkIdentity(id: "preview142a", kind: .wifi, wifiName: "Home Wi-Fi", alias: "Home", lastSeen: .now)
    static let office = NetworkIdentity(id: "preview27db", kind: .wifi, wifiName: "Office Wi-Fi", alias: "Office",
                                        lastSeen: Date.now.addingTimeInterval(-86_400))
    static let networks = [home, office]

    static let adapters: [Adapter] = [
        Adapter(id: "en0", name: "Wi-Fi", kind: .wifi, active: true),
        Adapter(id: "en5", name: "Ethernet", kind: .ethernet, active: false),
        Adapter(id: "utun2", name: "Tunnel", kind: .tunnel, active: false)
    ]

    private static let apps = ["Safari", "Music", "Mail", "Xcode", "Photos", "Terminal", "Messages"]
    private static let endpoints = ["203.0.113.24", "198.51.100.42", "192.0.2.100", "203.0.113.80",
                                    "192.0.2.10", "198.51.100.7", "203.0.113.81"]

    static func frame(at date: Date) -> LiveFrame {
        let seconds = floor(date.timeIntervalSince1970)
        let activity = (sin(seconds / 6) + 1) / 2 + 1.8 * pow((sin(seconds / 16) + 1) / 2, 7)
        let down = Int64((0.18 + activity) * 540_000)
        let up = Int64((0.12 + pow((sin(seconds / 4.7) + 1) / 2, 3) + activity / 5) * 180_000)
        let total = Bytes(down: down, up: up)
        let items = breakdown(total, phase: Int(seconds) % apps.count, adapter: "en0")
        let appRates = items.reduce(into: [String: Bytes]()) {
            if $1.key.kind == .app { $0[$1.key.name] = $1.value }
        }
        return LiveFrame(time: date, adapters: ["en0": total], total: total, apps: appRates, detail: items)
    }

    static func history(now: Date) -> [RecordedTraffic] {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        var records: [RecordedTraffic] = []
        let pattern = [2.0, 1.55, 2.72, 2.35, 3.53, 2.71, 4.81]
        guard let firstDate = calendar.date(byAdding: .day, value: -34, to: startOfToday) else { return [] }
        var date = firstDate
        var index = 0
        while date < now {
            let age = now.timeIntervalSince(date)
            let step: Double = age < 7_200 ? 60 : (age < 172_800 ? 900 : 3_600)
            let hour = Double(calendar.component(.hour, from: date))
            let dayOffset = calendar.dateComponents([.day], from: firstDate, to: date).day ?? 0
            let sway = step / 3_600 * pattern[max(0, dayOffset) % pattern.count]
            let weight = 0.12 + pow(max(0, sin((hour - 5) * .pi / 23)), 1.4) + abs(sin(Double(index) / 3.8)) * 0.25
            let down = Int64(74_000_000 * sway * weight)
            let up = Int64(27_000_000 * sway * (weight * 0.6 + abs(sin(Double(index) / 7)) * 0.25))
            let bytes = Bytes(down: down, up: up)
            let adapter = dayOffset % 5 == 1 && age > 172_800 ? "en5" : "en0"
            let network = !calendar.isDate(date, inSameDayAs: now) && (8..<18).contains(hour) && dayOffset % 7 < 5
                ? office.id : home.id
            var values = breakdown(bytes, phase: dayOffset % apps.count, adapter: adapter)
            values[SeriesKey(kind: .interface, adapter: "", name: "device")] = bytes
            values[SeriesKey(kind: .interface, adapter: adapter, name: adapter)] = bytes
            records.append(contentsOf: values.map { key, value in
                var stored = key
                if !key.adapter.isEmpty { stored.network = network }
                return RecordedTraffic(time: date, key: stored, bytes: value, peak: value.rate(over: step).total * 3)
            })
            index += 1
            date = date.addingTimeInterval(step)
        }
        return records
    }

    private static func breakdown(_ bytes: Bytes, phase: Int, adapter: String) -> [SeriesKey: Bytes] {
        let weights: [Double] = [0.37, 0.22, 0.12, 0.1, 0.08, 0.05, 0.03]
        var values: [SeriesKey: Bytes] = [:]
        for index in apps.indices {
            let weight = weights[(index + phase) % weights.count]
            let portion = Bytes(down: Int64(Double(bytes.down) * weight), up: Int64(Double(bytes.up) * weight))
            values[SeriesKey(kind: .app, adapter: adapter, name: apps[index])] = portion
            values[SeriesKey(kind: .destination, adapter: adapter, name: endpoints[index])] = portion
        }
        return values
    }
}
