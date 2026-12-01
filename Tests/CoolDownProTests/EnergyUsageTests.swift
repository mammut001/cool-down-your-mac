import XCTest
import CoolDownKit

final class EnergyUsageTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func samples(after seconds: TimeInterval, awake: TimeInterval, _ processes: [ProcessCounter]) -> ProcessSampleSet {
        ProcessSampleSet(date: t0.addingTimeInterval(seconds), awakeUptime: 500 + awake, processes: processes)
    }

    func testParsesProcessListWithSpacesInPaths() {
        let parsed = EnergyUsage.parseProcessList("""
            1   0:12.50 /sbin/launchd
          109 4215:16.64 /System/Library/fseventsd
        25901  24:37.23 /Applications/Claude.app/Contents/MacOS/Claude Helper (Renderer)
        garbage line
        """)
        XCTAssertEqual(parsed.map(\.pid), [1, 109, 25901])
        XCTAssertEqual(parsed[0].cpuSeconds, 12.5, accuracy: 0.001)
        XCTAssertEqual(parsed[1].cpuSeconds, 4215 * 60 + 16.64, accuracy: 0.001)
        XCTAssertEqual(parsed[2].path, "/Applications/Claude.app/Contents/MacOS/Claude Helper (Renderer)")
    }

    func testParsesLongCPUTimes() {
        XCTAssertEqual(EnergyUsage.cpuSeconds(fromPSTime: "1:02:03"), 3723)
        XCTAssertEqual(EnergyUsage.cpuSeconds(fromPSTime: "2-01:00:00"), 176_400)
        XCTAssertNil(EnergyUsage.cpuSeconds(fromPSTime: "??"))
    }

    func testGroupsHelpersAndSimulators() {
        XCTAssertEqual(EnergyUsage.appName(forPath: "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"), "Claude")
        XCTAssertEqual(EnergyUsage.appName(forPath: "/Library/Developer/CoreSimulator/Volumes/iOS/x.simruntime/usr/libexec/backboardd"), "iOS Simulator")
        XCTAssertEqual(EnergyUsage.appName(forPath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator"), "Xcode")
        XCTAssertEqual(EnergyUsage.appName(forPath: "/usr/sbin/coreaudiod"), "coreaudiod")
        XCTAssertEqual(EnergyUsage.appName(forPath: "opencode"), "opencode")
    }

    func testConsumersUseDeltasAndAwakeTime() {
        let start = samples(after: 0, awake: 0, [
            ProcessCounter(pid: 10, cpuSeconds: 100, path: "/A.app/Contents/MacOS/A", energyJoules: 50),
            ProcessCounter(pid: 11, cpuSeconds: 5, path: "/A.app/Contents/MacOS/helper", energyJoules: 1),
            ProcessCounter(pid: 12, cpuSeconds: 9, path: "/usr/sbin/idle")
        ])
        // Ten seconds of wall time, but only five awake.
        let end = samples(after: 10, awake: 5, [
            ProcessCounter(pid: 10, cpuSeconds: 102, path: "/A.app/Contents/MacOS/A", energyJoules: 60),
            ProcessCounter(pid: 11, cpuSeconds: 6, path: "/A.app/Contents/MacOS/helper", energyJoules: 6),
            ProcessCounter(pid: 12, cpuSeconds: 9, path: "/usr/sbin/idle")
        ])
        let result = EnergyUsage.consumers(from: start, to: end)
        XCTAssertEqual(result.map(\.name), ["A"])
        XCTAssertEqual(result[0].cpuSeconds, 3, accuracy: 0.001)
        XCTAssertEqual(result[0].cpuPercent, 60, accuracy: 0.001)
        XCTAssertEqual(result[0].watts ?? -1, 3, accuracy: 0.001)
        XCTAssertEqual(result[0].processCount, 2)
    }

    func testReusedPIDCountsOnlyTheNewProcess() {
        let start = samples(after: 0, awake: 0, [
            ProcessCounter(pid: 10, cpuSeconds: 100, path: "/usr/bin/old", energyJoules: 80),
            ProcessCounter(pid: 11, cpuSeconds: 100, path: "/usr/bin/same")
        ])
        let end = samples(after: 10, awake: 10, [
            ProcessCounter(pid: 10, cpuSeconds: 2, path: "/usr/bin/new", energyJoules: 4),
            ProcessCounter(pid: 11, cpuSeconds: 1, path: "/usr/bin/same")
        ])
        let result = EnergyUsage.consumers(from: start, to: end)
        XCTAssertEqual(result.map(\.cpuSeconds), [2, 1])
        XCTAssertEqual(result[0].watts ?? -1, 0.4, accuracy: 0.001)
        XCTAssertNil(result[1].watts)
    }

    func testPowerIsUnknownWhenMostCPUIsUnmeasured() {
        let start = samples(after: 0, awake: 0, [])
        let end = samples(after: 10, awake: 10, [
            ProcessCounter(pid: 10, cpuSeconds: 8, path: "/A.app/Contents/MacOS/rootpart"),
            ProcessCounter(pid: 11, cpuSeconds: 1, path: "/A.app/Contents/MacOS/A", energyJoules: 2)
        ])
        XCTAssertNil(EnergyUsage.consumers(from: start, to: end).first?.watts)
    }

    func testBlockersResolveOwnersAndSkipExpectedAssertions() {
        let processes = [
            ProcessCounter(pid: 315, cpuSeconds: 1, path: "/usr/sbin/coreaudiod"),
            ProcessCounter(pid: 900, cpuSeconds: 1, path: "/Library/Developer/CoreSimulator/x.simruntime/audio")
        ]
        let blockers = SleepBlocker.blockers(from: [
            PowerAssertion(pid: 315, onBehalfOfPID: 900, processName: "coreaudiod", type: "PreventUserIdleSystemSleep", name: "com.apple.audio.x.preventuseridlesleep", since: t0.addingTimeInterval(10)),
            PowerAssertion(pid: 315, onBehalfOfPID: 900, processName: "coreaudiod", type: "PreventUserIdleSystemSleep", name: "com.apple.audio.y.preventuseridlesleep", since: t0),
            PowerAssertion(pid: 120, processName: "powerd", type: "PreventUserIdleSystemSleep", name: "Powerd - Prevent sleep while display is on"),
            PowerAssertion(pid: 176, processName: "WindowServer", type: "UserIsActive", name: "tickle"),
            PowerAssertion(pid: 50, processName: "Player", type: "PreventUserIdleDisplaySleep", name: "Playing video")
        ], processes: processes)
        XCTAssertEqual(blockers.map(\.owner), ["iOS Simulator", "Player"])
        XCTAssertEqual(blockers.map(\.kind), [.system, .display])
        XCTAssertEqual(blockers[0].since, t0)
        XCTAssertEqual(blockers[0].reason, "Audio device in use")
    }

    func testScreenOffReportSeparatesAwakeFromAsleep() throws {
        let start = samples(after: 0, awake: 0, [])
        let end = samples(after: 3600, awake: 900, [ProcessCounter(pid: 1, cpuSeconds: 90, path: "/usr/bin/busy")])
        let display = SleepBlocker.blockers(from: [
            PowerAssertion(pid: 50, processName: "Player", type: "PreventUserIdleDisplaySleep", name: "video")
        ], processes: [])
        let report = try XCTUnwrap(ScreenOffReport(start: start, end: end, blockers: display))
        XCTAssertEqual(report.duration, 3600)
        XCTAssertEqual(report.awakeSeconds, 900)
        XCTAssertEqual(report.awakeFraction, 0.25)
        XCTAssertEqual(report.consumers.first?.cpuPercent ?? 0, 10, accuracy: 0.001)
        XCTAssertTrue(report.blockers.isEmpty)
    }

    func testShortScreenOffPeriodIsIgnored() {
        XCTAssertNil(ScreenOffReport(start: samples(after: 0, awake: 0, []), end: samples(after: 59, awake: 59, []), blockers: []))
    }

    func testDurationText() {
        XCTAssertEqual(EnergyUsage.duration(45), "45s")
        XCTAssertEqual(EnergyUsage.duration(720), "12m")
        XCTAssertEqual(EnergyUsage.duration(7500), "2h 5m")
        XCTAssertEqual(EnergyUsage.duration(273_600), "3d 4h")
    }
}
