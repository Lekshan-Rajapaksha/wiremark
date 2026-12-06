import CSQLite
import XCTest
@testable import Wiremark

final class NetworkTests: XCTestCase {
    func testRouterFingerprintAndHandoff() {
        let salt = "installation"
        let first = NetworkIdentity.fingerprint([1, 2, 3, 4, 5, 6], salt: salt)
        let second = NetworkIdentity.fingerprint([1, 2, 3, 4, 5, 7], salt: salt)
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first, NetworkIdentity.fingerprint([1, 2, 3, 4, 5, 6], salt: "other-installation"))
        XCTAssertEqual(first, NetworkIdentity.fingerprint([1, 2, 3, 4, 5, 6], salt: salt))

        let now = Date(timeIntervalSince1970: 1_770_000_008)
        let home = NetworkIdentity(id: first, kind: .wifi, wifiName: "Network", lastSeen: now)
        let office = NetworkIdentity(id: second, kind: .wifi, wifiName: "Network", lastSeen: now)
        var tracker = NetworkAssignments()
        tracker.replace(["en0": home], at: now)
        XCTAssertEqual(tracker.identity(on: "en0", since: now)?.id, first)
        tracker.replace(["en0": home], at: now.addingTimeInterval(1))
        XCTAssertEqual(tracker.identity(on: "en0", since: now)?.id, first)
        tracker.replace(["en0": office], at: now.addingTimeInterval(2))
        XCTAssertNil(tracker.identity(on: "en0", since: now))
        XCTAssertEqual(tracker.identity(on: "en0", since: now.addingTimeInterval(2))?.id, second)
    }

    func testNetworkFiltersKeepRouterSwitchesInTheSameMinuteSeparate() async throws {
        let store = HistoryStore(path: ":memory:")
        let now = Date(timeIntervalSince1970: 1_770_000_008)
        let interval = DateInterval(start: now.addingTimeInterval(-60), end: now.addingTimeInterval(60))
        let home = NetworkIdentity(id: "111a", kind: .wifi, wifiName: "Shared name", lastSeen: now)
        let office = NetworkIdentity(id: "111b", kind: .wifi, wifiName: "Shared name", lastSeen: now)
        func recorded(kind: TrafficKind, adapter: String, name: String, id: String = "", bytes: Int64) -> RecordedTraffic {
            RecordedTraffic(time: now, key: SeriesKey(kind: kind, adapter: adapter, name: name, network: id),
                            bytes: .init(down: bytes), peak: 1)
        }
        try await store.write([
            recorded(kind: .interface, adapter: "", name: "device", bytes: 150),
            recorded(kind: .interface, adapter: "en0", name: "en0", id: home.id, bytes: 100),
            recorded(kind: .interface, adapter: "en0", name: "en0", id: office.id, bytes: 50),
            recorded(kind: .interface, adapter: "utun2", name: "utun2", bytes: 150),
            recorded(kind: .app, adapter: "en0", name: "Safari", id: home.id, bytes: 70),
            recorded(kind: .app, adapter: "en0", name: "Safari", id: office.id, bytes: 30)
        ], networks: [home, office])
        let usage = try await store.networkUsage(in: interval)
        XCTAssertEqual(usage.map(\.id), [home.id, office.id])
        XCTAssertEqual(usage.map { $0.bytes.down }, [100, 50])
        let device = try await store.report(.init(interval: interval, adapter: nil, kind: .interface))
        XCTAssertEqual(device.totals.down, 150)
        let officeDevice = try await store.report(.init(interval: interval, adapter: nil, kind: .interface, network: office.id))
        XCTAssertEqual(officeDevice.totals.down, 50)
        let homeApps = try await store.report(.init(interval: interval, adapter: "en0", kind: .app, network: home.id))
        XCTAssertEqual(homeApps.totals.down, 70)

        try await store.renameNetwork(id: home.id, alias: "Home")
        try await store.write([], networks: [home])
        let names = try await store.knownNetworks()
        XCTAssertEqual(names.first(where: { $0.id == home.id })?.alias, "Home")
        try await store.clear()
        let cleared = try await store.knownNetworks()
        XCTAssertTrue(cleared.isEmpty)
    }

    func testUpgradeKeepsLegacyHistoryAndLeavesItUnassigned() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("history.sqlite3").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE traffic (kind INTEGER, bucket INTEGER, adapter TEXT, name TEXT, down INTEGER, up INTEGER, peak INTEGER,
                PRIMARY KEY (kind, bucket, adapter, name)) WITHOUT ROWID;
            INSERT INTO traffic VALUES(0, 1770000000, '', 'device', 123, 34, 12);
            INSERT INTO traffic VALUES(0, 1770000000, 'en0', 'en0', 123, 34, 12);
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let store = HistoryStore(path: path)
        let interval = DateInterval(start: Date(timeIntervalSince1970: 1_770_000_000), duration: 120)
        let all = try await store.report(.init(interval: interval, adapter: nil, kind: .interface))
        XCTAssertEqual(all.totals, .init(down: 123, up: 34))
        let usage = try await store.networkUsage(in: interval)
        XCTAssertEqual(usage.first?.id, NetworkIdentity.unassigned)
        XCTAssertEqual(usage.first?.bytes, all.totals)
    }

    func testCompactMenuRatesKeepValuesShort() {
        XCTAssertEqual(Display.compactRate(0), "0")
        XCTAssertEqual(Display.compactRate(834), "834")
        XCTAssertEqual(Display.compactRate(15_849), "16K")
        XCTAssertEqual(Display.compactRate(999_950), "1M")
        XCTAssertTrue(Display.compactRate(1_420_000).hasSuffix("M"))
        XCTAssertLessThanOrEqual(Display.compactRate(1_420_000).count, 4)
    }
}
