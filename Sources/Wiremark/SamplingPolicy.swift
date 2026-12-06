import Foundation

enum EnergyMode: String, CaseIterable, Identifiable {
    case automatic = "Automatic"
    case lowImpact = "Low impact"
    case batterySaver = "Battery Saver"

    var id: Self { self }
}

enum SamplingView: Equatable {
    case live, liveCovered, dashboard, background

    init(liveOpen: Bool, dashboardVisible: Bool, appActive: Bool) {
        if liveOpen {
            self = dashboardVisible ? .live : .liveCovered
        } else {
            self = dashboardVisible && appActive ? .dashboard : .background
        }
    }

    var isLive: Bool { self == .live || self == .liveCovered }
}

struct SamplingPolicy: Equatable {
    var interfaceSeconds: Int
    var socketSeconds: Int?
    var flushSeconds: Int

    static func choose(mode: EnergyMode, view: SamplingView, onBattery: Bool,
                       lowPower: Bool, quiet: Bool) -> Self {
        if mode == .batterySaver {
            switch view {
            case .live: return Self(interfaceSeconds: 5, socketSeconds: 15, flushSeconds: 30)
            case .liveCovered: return Self(interfaceSeconds: 10, socketSeconds: 30, flushSeconds: 90)
            case .dashboard: return Self(interfaceSeconds: 15, socketSeconds: nil, flushSeconds: 45)
            case .background: return Self(interfaceSeconds: 60, socketSeconds: nil, flushSeconds: 300)
            }
        }

        let conserving = mode == .lowImpact || lowPower
        switch view {
        case .live:
            let seconds = conserving ? 3 : (onBattery ? 2 : 1)
            return Self(interfaceSeconds: seconds, socketSeconds: seconds, flushSeconds: 15)
        case .liveCovered:
            let seconds = conserving ? 8 : (onBattery ? 5 : 3)
            return Self(interfaceSeconds: seconds, socketSeconds: seconds * 2, flushSeconds: 60)
        case .dashboard:
            if conserving { return Self(interfaceSeconds: 12, socketSeconds: 36, flushSeconds: 36) }
            if onBattery { return Self(interfaceSeconds: 8, socketSeconds: 24, flushSeconds: 24) }
            return Self(interfaceSeconds: 3, socketSeconds: 12, flushSeconds: 15)
        case .background:
            if conserving { return Self(interfaceSeconds: quiet ? 60 : 45, socketSeconds: quiet ? 300 : 180, flushSeconds: 240) }
            if onBattery { return Self(interfaceSeconds: quiet ? 60 : 30, socketSeconds: quiet ? 240 : 120, flushSeconds: 180) }
            return Self(interfaceSeconds: quiet ? 48 : 24, socketSeconds: quiet ? 192 : 72, flushSeconds: 144)
        }
    }

    func nextInterfaceSample(at now: Date, keeping scheduled: Date?) -> Date {
        let next = now.addingTimeInterval(Double(interfaceSeconds))
        guard let scheduled, scheduled > now else { return next }
        return min(next, scheduled)
    }

    static func isDiscontinuity(elapsed: Double, previousSeconds: Int, currentSeconds: Int) -> Bool {
        elapsed <= 0 || elapsed > max(50, Double(max(previousSeconds, currentSeconds)) * 2.5)
    }
}

struct TrafficSlice {
    var time: Date
    var from: Double
    var until: Double

    // The counters give an exact interval total. Apportion it across minute
    // boundaries by overlap, keeping the integer remainder in the last minute.
    static func minutes(from start: Date, to end: Date) -> [Self] {
        let duration = end.timeIntervalSince(start)
        guard duration > 0 else { return [] }
        var bucket = RecordedTraffic.bucket(start)
        var from = 0.0
        var slices: [Self] = []
        while from < 1 {
            let boundary = Date(timeIntervalSince1970: Double(bucket + 60))
            let until = min(1, boundary.timeIntervalSince(start) / duration)
            slices.append(Self(time: Date(timeIntervalSince1970: Double(bucket)), from: from, until: until))
            from = until
            bucket += 60
        }
        return slices
    }

    func portion(of bytes: Bytes) -> Bytes {
        func cumulative(_ value: Int64, through fraction: Double) -> Int64 {
            if fraction >= 1 { return value }
            if fraction <= 0 { return 0 }
            return Int64(clamping: UInt64(Double(value) * fraction))
        }
        return Bytes(down: cumulative(bytes.down, through: until) - cumulative(bytes.down, through: from),
                     up: cumulative(bytes.up, through: until) - cumulative(bytes.up, through: from))
    }
}
