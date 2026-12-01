import Foundation
import CoolDownKit
import Darwin
import IOKit.pwr_mgt

/// Read-only, unprivileged collection of per-process usage and power
/// assertions. Call off the main thread: it spawns `ps`.
enum EnergySampler {
    static func sampleProcesses() -> ProcessSampleSet? {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        // `ps` is setuid root, so it reports CPU time for system services that
        // libproc hides from an unprivileged app.
        ps.arguments = ["-Axww", "-o", "pid=,time=,comm="]
        ps.environment = ["LC_ALL": "en_US.UTF-8"]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        do { try ps.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        guard ps.terminationStatus == 0 else { return nil }

        var processes = EnergyUsage.parseProcessList(String(decoding: data, as: UTF8.self))
            .filter { $0.pid != ps.processIdentifier }
        for index in processes.indices {
            processes[index].energyJoules = energyJoules(pid: processes[index].pid)
        }
        return ProcessSampleSet(
            date: Date(),
            awakeUptime: ProcessInfo.processInfo.systemUptime,
            processes: processes
        )
    }

    private static func energyJoules(pid: Int32) -> Double? {
        var usage = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        // Intel Macs leave the counter at zero.
        guard status == 0, usage.ri_energy_nj > 0 else { return nil }
        return Double(usage.ri_energy_nj) / 1e9
    }

    static func powerAssertions() -> [PowerAssertion] {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let byProcess = unmanaged?.takeRetainedValue() as NSDictionary? else { return [] }
        return byProcess.allValues.flatMap { value -> [PowerAssertion] in
            guard let entries = value as? [[String: Any]] else { return [] }
            return entries.compactMap { entry in
                // Level 0 means the assertion exists but is switched off.
                guard (entry["AssertLevel"] as? Int ?? 0) > 0,
                      let pid = entry["AssertPID"] as? Int,
                      let type = entry["AssertType"] as? String else { return nil }
                return PowerAssertion(
                    pid: Int32(pid),
                    onBehalfOfPID: (entry["AssertionOnBehalfOfPID"] as? Int).map(Int32.init),
                    processName: entry["Process Name"] as? String ?? "pid \(pid)",
                    type: type,
                    name: entry["AssertName"] as? String ?? type,
                    since: entry["AssertStartWhen"] as? Date
                )
            }
        }
    }
}

/// Compares usage at display sleep and display wake. It does no work while the
/// screen is off, so it cannot add to the heat it reports on.
@MainActor
final class ScreenOffRecorder: ObservableObject {
    @Published private(set) var lastReport: ScreenOffReport?

    private struct Baseline: Sendable {
        let samples: ProcessSampleSet
        let blockers: [SleepBlocker]
    }

    private var baseline: Task<Baseline?, Never>?

    func screenDidSleep() {
        guard baseline == nil else { return }
        baseline = Task.detached(priority: .utility) {
            guard let samples = EnergySampler.sampleProcesses() else { return nil }
            let blockers = SleepBlocker.blockers(
                from: EnergySampler.powerAssertions(),
                processes: samples.processes
            )
            return Baseline(samples: samples, blockers: blockers)
        }
    }

    func screenDidWake() {
        guard let pending = baseline else { return }
        baseline = nil
        let wokeAt = Date()
        Task {
            guard let start = await pending.value,
                  wokeAt.timeIntervalSince(start.samples.date) >= ScreenOffReport.minimumDuration,
                  let end = await Task.detached(priority: .utility, operation: {
                      EnergySampler.sampleProcesses()
                  }).value,
                  let report = ScreenOffReport(start: start.samples, end: end, blockers: start.blockers)
            else { return }
            lastReport = report
        }
    }
}
