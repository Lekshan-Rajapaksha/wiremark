import CoreLocation
import CoreWLAN
import CryptoKit
import Foundation
import NetworkCounters
import SystemConfiguration

struct NetworkIdentity: Sendable, Equatable, Identifiable {
    var id: String
    var kind: Adapter.Kind
    var wifiName: String?
    var alias: String? = nil
    var lastSeen: Date

    static let unassigned = "-"
    var shortID: String { String(id.suffix(4)).uppercased() }
    var title: String {
        if let alias { return alias }
        if let wifiName { return wifiName }
        return "\(kind.rawValue) · \(shortID)"
    }

    static func fingerprint(_ hardwareAddress: [UInt8], salt: String) -> String {
        var data = Data(salt.utf8)
        data.append(contentsOf: hardwareAddress)
        return SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

struct NetworkUsage: Identifiable, Sendable {
    var id: String
    var bytes: Bytes
}

struct NetworkAssignments {
    private struct Association {
        var identity: NetworkIdentity
        var since: Date
    }

    private var current: [String: Association] = [:]

    mutating func replace(_ identities: [String: NetworkIdentity], at now: Date) {
        var updated: [String: Association] = [:]
        for (adapter, identity) in identities {
            let previous = current[adapter]
            let since = previous?.identity.id == identity.id ? (previous?.since ?? now) : now
            updated[adapter] = Association(identity: identity, since: since)
        }
        current = updated
    }

    func identity(on adapter: String, since start: Date) -> NetworkIdentity? {
        guard let association = current[adapter], association.since <= start else { return nil }
        return association.identity
    }

    mutating func invalidate(_ adapter: String) { current.removeValue(forKey: adapter) }
    mutating func reset() { current.removeAll() }
}

@MainActor
final class NetworkIdentitySource: NSObject, CLLocationManagerDelegate {
    private var store: SCDynamicStore?
    private var location: CLLocationManager?
    private let salt: String
    private let changed: ([String]) -> Void

    private static let global4 = "State:/Network/Global/IPv4"
    private static let global6 = "State:/Network/Global/IPv6"
    private static let servicePattern = "State:/Network/Service/[^/]+/IPv[46]"
    private static let interfacePattern = "State:/Network/Interface/[^/]+/(Link|AirPort|IPv4|IPv6)"

    init(defaults: UserDefaults, changed: @escaping ([String]) -> Void) {
        if let existing = defaults.string(forKey: "networkFingerprintSalt") {
            salt = existing
        } else {
            salt = UUID().uuidString
            defaults.set(salt, forKey: "networkFingerprintSalt")
        }
        self.changed = changed
        super.init()

        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        store = SCDynamicStoreCreate(nil, "Wiremark" as CFString, { _, keys, info in
            guard let info else { return }
            let changedInterfaces = (keys as? [String] ?? []).compactMap { key -> String? in
                let fields = key.split(separator: "/")
                guard fields.count == 5, fields[2] == "Interface", fields[4] == "Link" || fields[4] == "AirPort"
                else { return nil }
                return String(fields[3])
            }
            MainActor.assumeIsolated {
                Unmanaged<NetworkIdentitySource>.fromOpaque(info).takeUnretainedValue().changed(changedInterfaces)
            }
        }, &context)
        if let store {
            SCDynamicStoreSetNotificationKeys(store, [Self.global4, Self.global6] as CFArray,
                                              [Self.servicePattern, Self.interfacePattern] as CFArray)
            SCDynamicStoreSetDispatchQueue(store, .main)
        }
    }

    func stop() {
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
    }

    func requestWiFiNames() {
        if location == nil {
            let manager = CLLocationManager()
            manager.delegate = self
            location = manager
        }
        location?.requestWhenInUseAuthorization()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in self?.changed([]) }
    }

    func read(adapters: [Adapter], now: Date, wifiNames: Bool) -> [String: NetworkIdentity] {
        var routers: [String: [String]] = [:]
        let keys = [Self.global4, Self.global6]
        let values = SCDynamicStoreCopyMultiple(store, keys as CFArray, [Self.servicePattern] as CFArray)
            as? [String: [String: Any]] ?? [:]
        let orderedKeys = keys + values.keys.filter { !keys.contains($0) }.sorted()
        for key in orderedKeys {
            guard let entry = values[key], let router = entry["Router"] as? String,
                  let adapter = (entry["PrimaryInterface"] ?? entry["InterfaceName"]) as? String else { continue }
            let address = String(router.prefix { $0 != "%" })
            if routers[adapter]?.contains(address) != true { routers[adapter, default: []].append(address) }
        }
        var identities: [String: NetworkIdentity] = [:]
        for adapter in adapters where adapter.countsInTotal && adapter.active {
            guard let gateways = routers[adapter.id] else { continue }
            for gateway in gateways {
                var hardware = [UInt8](repeating: 0, count: 6)
                guard WMReadGatewayHardwareAddress(adapter.id, gateway, &hardware) == 1 else { continue }
                let id = NetworkIdentity.fingerprint(hardware, salt: salt)
                let name = wifiNames && adapter.kind == .wifi ? CWWiFiClient.shared().interface(withName: adapter.id)?.ssid() : nil
                identities[adapter.id] = NetworkIdentity(id: id, kind: adapter.kind, wifiName: name, lastSeen: now)
                break
            }
        }
        return identities
    }
}
