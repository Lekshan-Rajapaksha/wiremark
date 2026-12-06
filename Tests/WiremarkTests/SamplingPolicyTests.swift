import XCTest
@testable import Wiremark

final class SamplingPolicyTests: XCTestCase {
    func testAutomaticSlowsOnBatteryAndWhileQuiet() throws {
        let pluggedIn = SamplingPolicy.choose(mode: .automatic, view: .background, onBattery: false,
                                              lowPower: false, quiet: false)
        let onBattery = SamplingPolicy.choose(mode: .automatic, view: .background, onBattery: true,
                                              lowPower: false, quiet: false)
        let quiet = SamplingPolicy.choose(mode: .automatic, view: .background, onBattery: true,
                                          lowPower: false, quiet: true)
        XCTAssertLessThan(pluggedIn.interfaceSeconds, onBattery.interfaceSeconds)
        XCTAssertLessThan(onBattery.interfaceSeconds, quiet.interfaceSeconds)
        XCTAssertLessThan(try XCTUnwrap(pluggedIn.socketSeconds), try XCTUnwrap(onBattery.socketSeconds))
        XCTAssertGreaterThanOrEqual(quiet.flushSeconds, 180)
    }

    func testBatterySaverKeepsCountersWithoutBackgroundSocketReads() {
        let background = SamplingPolicy.choose(mode: .batterySaver, view: .background, onBattery: true,
                                               lowPower: true, quiet: false)
        let dashboard = SamplingPolicy.choose(mode: .batterySaver, view: .dashboard, onBattery: true,
                                              lowPower: true, quiet: false)
        let live = SamplingPolicy.choose(mode: .batterySaver, view: .live, onBattery: true,
                                         lowPower: true, quiet: false)
        XCTAssertEqual(background.interfaceSeconds, 60)
        XCTAssertEqual(background.flushSeconds, 300)
        XCTAssertNil(background.socketSeconds)
        XCTAssertNil(dashboard.socketSeconds)
        XCTAssertEqual(live.interfaceSeconds, 5)
        XCTAssertEqual(live.socketSeconds, 15)
    }

    func testLiveMonitorKeepsItsCadenceWhenAnotherAppTakesFocus() {
        XCTAssertEqual(SamplingView(liveOpen: true, dashboardVisible: true, appActive: true), .live)
        XCTAssertEqual(SamplingView(liveOpen: true, dashboardVisible: true, appActive: false), .live)
        XCTAssertEqual(SamplingView(liveOpen: true, dashboardVisible: false, appActive: false), .liveCovered)
        XCTAssertEqual(SamplingView(liveOpen: false, dashboardVisible: true, appActive: true), .dashboard)
        XCTAssertEqual(SamplingView(liveOpen: false, dashboardVisible: false, appActive: false), .background)
    }

    func testCoveredLiveMonitorUsesAMiddleCadenceAndContinuesSocketSampling() {
        for mode in EnergyMode.allCases {
            let visible = SamplingPolicy.choose(mode: mode, view: .live, onBattery: true,
                                                lowPower: false, quiet: true)
            let covered = SamplingPolicy.choose(mode: mode, view: .liveCovered, onBattery: true,
                                                lowPower: false, quiet: true)
            let closed = SamplingPolicy.choose(mode: mode, view: .background, onBattery: true,
                                               lowPower: false, quiet: true)
            XCTAssertGreaterThan(covered.interfaceSeconds, visible.interfaceSeconds)
            XCTAssertLessThan(covered.interfaceSeconds, closed.interfaceSeconds)
            XCTAssertLessThan(covered.flushSeconds, closed.flushSeconds)
            XCTAssertNotNil(covered.socketSeconds)
        }
    }

    func testSwitchingAppsDoesNotDelayScheduledSample() {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
        let quick = SamplingPolicy(interfaceSeconds: 2, socketSeconds: 2, flushSeconds: 15)
        let covered = SamplingPolicy(interfaceSeconds: 5, socketSeconds: 10, flushSeconds: 60)
        let scheduled = now.addingTimeInterval(1)

        XCTAssertEqual(covered.nextInterfaceSample(at: now, keeping: scheduled), scheduled)
        XCTAssertEqual(quick.nextInterfaceSample(at: now, keeping: now.addingTimeInterval(5)), now.addingTimeInterval(2))
        XCTAssertEqual(quick.nextInterfaceSample(at: now, keeping: now), now.addingTimeInterval(2))
    }

    func testLongIntervalsAreNotTreatedAsSleepGaps() {
        XCTAssertFalse(SamplingPolicy.isDiscontinuity(elapsed: 70, previousSeconds: 60, currentSeconds: 60))
        XCTAssertFalse(SamplingPolicy.isDiscontinuity(elapsed: 64, previousSeconds: 60, currentSeconds: 2))
        XCTAssertTrue(SamplingPolicy.isDiscontinuity(elapsed: 180, previousSeconds: 60, currentSeconds: 1))
        XCTAssertTrue(SamplingPolicy.isDiscontinuity(elapsed: -1, previousSeconds: 1, currentSeconds: 1))
    }

    func testCounterSplitsRetainAllBytesAcrossMinutes() {
        let minute = Date(timeIntervalSince1970: 1_770_000_000)
        let start = minute.addingTimeInterval(45)
        let end = minute.addingTimeInterval(111)
        let bytes = Bytes(down: 101, up: 17)
        let slices = TrafficSlice.minutes(from: start, to: end)
        XCTAssertEqual(slices.map(\.time), [minute, minute.addingTimeInterval(60)])
        XCTAssertEqual(slices.map { $0.portion(of: bytes) }.sum, bytes)
        XCTAssertEqual(slices.first?.portion(of: bytes), Bytes(down: 22, up: 3))
    }

    func testExactMinuteBoundaryDoesNotCreateFutureTraffic() {
        let minute = Date(timeIntervalSince1970: 1_770_000_000)
        let bytes = Bytes(down: 93, up: 11)
        let slices = TrafficSlice.minutes(from: minute, to: minute.addingTimeInterval(60))
        XCTAssertEqual(slices.map(\.time), [minute])
        XCTAssertEqual(slices.first?.portion(of: bytes), bytes)
    }
}
