import XCTest
@testable import Wiremark

final class AppIdentityTests: XCTestCase {
    func testApplicationBundleSeparatesSameNamedHelpers() {
        let first = AppIdentity(processName: "Chromium Helper", bundleIdentifier: "org.example.first")
        let second = AppIdentity(processName: "Chromium Helper", bundleIdentifier: "org.example.second")
        XCTAssertNotEqual(first.stored, second.stored)
        XCTAssertEqual(AppIdentity(stored: first.stored), first)
        XCTAssertEqual(AppIdentity(stored: second.stored).processName, first.processName)
        XCTAssertEqual(AppIdentity(stored: "Chromium Helper"), AppIdentity(processName: "Chromium Helper"))
        let decorated = AppIdentity(processName: "Helper | GPU", bundleIdentifier: "org.example.first")
        XCTAssertEqual(AppIdentity(stored: decorated.stored), decorated)
    }

    func testNestedHelperUsesOuterAppButSystemDaemonDoesNot() {
        let helper = URL(fileURLWithPath: "/Applications/Example.app/Contents/Frameworks/Chromium Helper.app/Contents/MacOS/Chromium Helper")
        let extensionExecutable = URL(fileURLWithPath: "/System/Applications/News.app/Contents/PlugIns/NewsToday.appex/Contents/MacOS/NewsToday")
        XCTAssertEqual(ProcessAppResolver.ownerApp(containing: helper)?.path, "/Applications/Example.app")
        XCTAssertEqual(ProcessAppResolver.ownerApp(containing: extensionExecutable)?.path, "/System/Applications/News.app")
        XCTAssertNil(ProcessAppResolver.ownerApp(containing: URL(fileURLWithPath: "/usr/sbin/mDNSResponder")))
    }

    func testPrefixMatchingAllowsTruncatedProcessNames() {
        XCTAssertTrue(AppIconCatalog.matches("Antigravity IDE", "Antigravity IDE Helper"))
        XCTAssertTrue(AppIconCatalog.matches("codex", "Codex"))
        XCTAssertFalse(AppIconCatalog.matches("codex", "Codex Helper"))
        XCTAssertFalse(AppIconCatalog.matches("Electron", "Electronic"))
    }

    func testHistoryKeepsOwnerIdentityAndReadableLabel() async throws {
        let store = HistoryStore(path: ":memory:")
        let date = Date(timeIntervalSince1970: 1_770_000_000)
        let first = AppIdentity(processName: "Electron", bundleIdentifier: "org.example.first")
        let second = AppIdentity(processName: "Electron", bundleIdentifier: "org.example.second")
        try await store.write([
            .init(time: date, key: .init(kind: .app, adapter: "en0", name: first.stored), bytes: .init(down: 6), peak: 2),
            .init(time: date, key: .init(kind: .app, adapter: "en0", name: second.stored), bytes: .init(down: 4), peak: 1)
        ])
        let selection = HistoryQuery(interval: DateInterval(start: date, duration: 60),
                                     adapter: nil, kind: .app, focus: second.stored)
        let report = try await store.report(selection)
        XCTAssertEqual(report.rows.map(\.displayName), ["Electron", "Electron"])
        XCTAssertEqual(report.rows.map(\.id), [first.stored, second.stored])
        XCTAssertEqual(report.totals.down, 4)
    }
}
