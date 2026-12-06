import AppKit
import Darwin
import Foundation
import NetworkCounters
import SystemConfiguration

struct InterfaceReading: Sendable {
    var adapter: Adapter
    var index: UInt32
    var bytes: Bytes
}

struct InterfaceSampler {
    private var names: [String: (String, Adapter.Kind)] = [:]
    private var lastRefresh = Date.distantPast
    private var buffer = [WMInterfaceCounter](repeating: .init(), count: 256)

    mutating func read(now: Date) -> [InterfaceReading]? {
        if now.timeIntervalSince(lastRefresh) >= 180 {
            lastRefresh = now
            let devices = (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? []
            names = devices.reduce(into: [:]) { result, device in
                guard let id = SCNetworkInterfaceGetBSDName(device) as String? else { return }
                let type = SCNetworkInterfaceGetInterfaceType(device)
                let kind: Adapter.Kind
                if type == kSCNetworkInterfaceTypeIEEE80211 { kind = .wifi }
                else if type == kSCNetworkInterfaceTypeEthernet { kind = .ethernet }
                else { return }
                result[id] = (kind.rawValue, kind)
            }
        }

        let count = WMReadInterfaces(&buffer, buffer.count)
        guard count >= 0 else { return nil }
        return buffer.prefix(Int(count)).compactMap { counter in
            var nameBytes = counter.name
            let id = withUnsafeBytes(of: &nameBytes) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            let kind: Adapter.Kind
            let name: String
            if let known = names[id] {
                (name, kind) = known
            } else if id.hasPrefix("utun") || id.hasPrefix("ipsec") || id.hasPrefix("ppp") {
                (name, kind) = ("Tunnel", .tunnel)
            } else if id == "lo0" {
                (name, kind) = ("Loopback", .other)
            } else if id.hasPrefix("en") {
                (name, kind) = ("Ethernet", .ethernet)
            } else {
                return nil
            }
            let adapter = Adapter(id: id, name: name, kind: kind, active: counter.up != 0)
            let bytes = Bytes(down: Int64(clamping: counter.received), up: Int64(clamping: counter.sent))
            return InterfaceReading(adapter: adapter, index: counter.index, bytes: bytes)
        }
    }
}

struct SocketKey: Hashable, Sendable {
    var process: String
    var connection: String
    var adapter: String
}

struct SocketSample: Sendable {
    var processName: String
    var pid: Int32
    var endpoint: String?
    var bytes: Bytes
}

struct NetTopParser {
    typealias Snapshot = [SocketKey: SocketSample]
    private var buffer = Data()
    private var frame: Snapshot = [:]
    private var columns: (adapter: Int, down: Int, up: Int)?
    private var process: (id: String, name: String, pid: Int32)?

    mutating func consume(_ data: Data) -> [Snapshot] {
        buffer.append(data)
        var completed: [Snapshot] = []
        var offset = buffer.startIndex
        while let end = buffer[offset...].firstIndex(of: 10) {
            let line = String(decoding: buffer[offset..<end], as: UTF8.self)
            if let snapshot = parse(line) { completed.append(snapshot) }
            offset = buffer.index(after: end)
        }
        buffer.removeSubrange(buffer.startIndex..<offset)
        if buffer.count > 256 * 1024 { buffer.removeAll() }
        return completed
    }

    mutating func finish() -> Snapshot? {
        if !buffer.isEmpty {
            _ = parse(String(decoding: buffer, as: UTF8.self))
            buffer.removeAll()
        }
        return columns == nil ? nil : frame
    }

    private mutating func parse(_ line: String) -> Snapshot? {
        let fields = line.trimmingCharacters(in: .newlines).split(separator: ",", omittingEmptySubsequences: false)
        guard let first = fields.first else { return nil }
        if first.isEmpty, let adapter = fields.firstIndex(of: "interface"),
           let down = fields.firstIndex(of: "bytes_in"), let up = fields.firstIndex(of: "bytes_out") {
            let previous = columns == nil ? nil : frame
            frame = [:]
            process = nil
            columns = (adapter, down, up)
            return previous
        }
        guard let columns, fields.count > max(columns.adapter, columns.down, columns.up) else { return nil }
        if !first.contains("<->") {
            if let dot = first.lastIndex(of: "."), let pid = Int32(first[first.index(after: dot)...]) {
                process = (String(first), String(first[..<dot]), pid)
            } else {
                process = nil
            }
            return nil
        }
        guard let process, let down = Int64(fields[columns.down]), let up = Int64(fields[columns.up]),
              down >= 0, up >= 0 else { return nil }
        let adapter = String(fields[columns.adapter])
        guard adapter != "lo0" else { return nil }
        let endpoints = first.components(separatedBy: "<->")
        guard endpoints.count == 2 else { return nil }
        let key = SocketKey(process: process.id, connection: String(first), adapter: adapter)
        let candidate = Bytes(down: down, up: up)
        if let existing = frame[key] {
            frame[key]?.bytes = .init(down: max(candidate.down, existing.bytes.down),
                                      up: max(candidate.up, existing.bytes.up))
        } else {
            frame[key] = SocketSample(processName: process.name, pid: process.pid, endpoint: Self.host(of: endpoints[1]), bytes: candidate)
        }
        return nil
    }

    static func host(of destination: String) -> String? {
        guard !destination.isEmpty else { return nil }
        let host: Substring
        if destination.first == "[", let close = destination.firstIndex(of: "]") {
            host = destination[destination.index(after: destination.startIndex)..<close]
        } else if destination.filter({ $0 == ":" }).count > 1, let port = destination.lastIndex(of: ".") {
            host = destination[..<port]
        } else if let port = destination.lastIndex(of: ":") {
            host = destination[..<port]
        } else if let port = destination.lastIndex(of: ".") {
            host = destination[..<port]
        } else {
            host = Substring(destination)
        }
        guard !host.isEmpty, host != "*", host != "0.0.0.0", host != "::" else { return nil }
        return String(host)
    }
}

struct SocketDiffer: Sendable {
    private var previous: NetTopParser.Snapshot?
    private var resolver = ProcessAppResolver()
    private(set) var activePIDs: [String: Int32] = [:]
    private(set) var appLocations: [String: ProcessAppLocation] = [:]

    mutating func diff(_ snapshot: NetTopParser.Snapshot,
                       resolveApplications: Bool = false, at now: Date = .now) -> [SeriesKey: Bytes] {
        defer { previous = snapshot }
        activePIDs.removeAll(keepingCapacity: true)
        appLocations.removeAll(keepingCapacity: true)
        guard let previous else { return [:] }
        var result: [SeriesKey: Bytes] = [:]
        var appKeys: [String: String] = [:]
        for (key, sample) in snapshot {
            let delta = sample.bytes.since(previous[key]?.bytes ?? .init())
            guard delta.total > 0 else { continue }
            let appName: String
            if let cached = appKeys[key.process] {
                appName = cached
            } else {
                let location = resolveApplications ? resolver.location(for: key.process, pid: sample.pid, now: now) : nil
                appName = AppIdentity(processName: sample.processName, bundleIdentifier: location?.identifier).stored
                appKeys[key.process] = appName
                if let location { appLocations[appName] = location }
            }
            activePIDs[appName] = sample.pid
            let app = SeriesKey(kind: .app, adapter: key.adapter, name: appName)
            result[app, default: .init()] += delta
            if let host = sample.endpoint {
                let destination = SeriesKey(kind: .destination, adapter: key.adapter, name: host)
                result[destination, default: .init()] += delta
            }
        }
        return result
    }
}

struct SocketReadResult: Sendable {
    let capturedAt: Date
    let differ: SocketDiffer
    let deltas: [SeriesKey: Bytes]
}

// A one-shot read avoids keeping nettop running between samples.
final class NetTopRead: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "Wiremark.nettop", qos: .utility)
    private var parser = NetTopParser()
    private let process = Process()
    private let pipe = Pipe()

    init(previous: SocketDiffer, receive: @escaping @Sendable (SocketReadResult?) -> Void) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-n", "-L", "1", "-J", "interface,bytes_in,bytes_out"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            Self.queue.async { [weak self] in
                guard let self else { return }
                if data.isEmpty {
                    guard let snapshot = self.parser.finish() else { receive(nil); return }
                    let now = Date()
                    var differ = previous
                    let delta = differ.diff(snapshot, resolveApplications: true, at: now)
                    receive(SocketReadResult(capturedAt: now, differ: differ, deltas: delta))
                } else {
                    _ = self.parser.consume(data)
                }
            }
        }
        do {
            try process.run()
            try? pipe.fileHandleForWriting.close()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    deinit {
        pipe.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }
}

enum EndpointLookup {
    static func hostname(for address: String) async -> String? {
        await Task.detached(priority: .utility) {
            var hints = addrinfo()
            hints.ai_flags = AI_NUMERICHOST
            var result: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(address, nil, &hints, &result) == 0, let result else { return nil }
            defer { freeaddrinfo(result) }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let info = result.pointee
            guard getnameinfo(info.ai_addr, info.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) == 0
            else { return nil }
            return String(cString: host)
        }.value
    }
}
