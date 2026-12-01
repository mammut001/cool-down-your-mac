import Foundation

/// One process's cumulative counters at a moment in time.
public struct ProcessCounter: Equatable, Sendable {
    public var pid: Int32
    public var cpuSeconds: Double
    public var path: String
    /// Cumulative joules, or nil when macOS does not expose them (typically
    /// processes owned by another user, including most system services).
    public var energyJoules: Double?

    public init(pid: Int32, cpuSeconds: Double, path: String, energyJoules: Double? = nil) {
        self.pid = pid
        self.cpuSeconds = cpuSeconds
        self.path = path
        self.energyJoules = energyJoules
    }
}

public struct ProcessSampleSet: Sendable {
    public var date: Date
    /// Seconds the Mac has been awake since boot; does not advance in sleep.
    public var awakeUptime: TimeInterval
    public var processes: [ProcessCounter]

    public init(date: Date, awakeUptime: TimeInterval, processes: [ProcessCounter]) {
        self.date = date
        self.awakeUptime = awakeUptime
        self.processes = processes
    }
}

/// Usage of one app (all of its processes) between two samples.
public struct EnergyConsumer: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public var name: String
    public var cpuSeconds: Double
    /// Percent of one core, averaged over the time the Mac was awake.
    public var cpuPercent: Double
    /// Nil when most of this app's CPU time has no energy reading.
    public var watts: Double?
    public var processCount: Int
}

public enum EnergyUsage {
    /// Parses `ps -o pid=,time=,comm=` output. The path may contain spaces.
    public static func parseProcessList(_ output: String) -> [ProcessCounter] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3,
                  let pid = Int32(fields[0]),
                  let seconds = cpuSeconds(fromPSTime: fields[1]) else { return nil }
            let path = fields[2].trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { return nil }
            return ProcessCounter(pid: pid, cpuSeconds: seconds, path: path)
        }
    }

    /// Accepts `MMM:SS.ss`, `HH:MM:SS` and a leading `D-` day count.
    public static func cpuSeconds<S: StringProtocol>(fromPSTime text: S) -> Double? {
        var rest = String(text)
        var days = 0.0
        if let dash = rest.firstIndex(of: "-") {
            guard let value = Double(rest[..<dash]) else { return nil }
            days = value
            rest = String(rest[rest.index(after: dash)...])
        }
        var total = 0.0
        for part in rest.split(separator: ":", omittingEmptySubsequences: false) {
            guard let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return days * 86_400 + total
    }

    /// Groups helper processes under the outermost app bundle, and everything
    /// belonging to a simulator under one entry.
    public static func appName(forPath path: String) -> String {
        if path.contains("CoreSimulator") || path.contains(".simruntime") {
            return "iOS Simulator"
        }
        let components = path.split(separator: "/")
        if path.hasPrefix("/"),
           let bundle = components.first(where: { $0.hasSuffix(".app") }) {
            return String(bundle.dropLast(4))
        }
        return components.last.map(String.init) ?? path
    }

    /// Per-app usage between two samples, busiest first. Processes that exited
    /// in between cannot be counted.
    public static func consumers(from start: ProcessSampleSet, to end: ProcessSampleSet) -> [EnergyConsumer] {
        let awake = end.awakeUptime - start.awakeUptime
        guard awake > 0 else { return [] }
        let earlier = Dictionary(start.processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })

        struct Total {
            var cpu = 0.0
            var measuredCPU = 0.0
            var joules = 0.0
            var count = 0
        }
        var totals: [String: Total] = [:]
        for process in end.processes {
            // A reused pid shows a different path or a counter that went back.
            let previous = earlier[process.pid].flatMap {
                $0.path == process.path && $0.cpuSeconds <= process.cpuSeconds ? $0 : nil
            }
            let cpu = process.cpuSeconds - (previous?.cpuSeconds ?? 0)
            guard cpu > 0 else { continue }
            var total = totals[appName(forPath: process.path), default: Total()]
            total.cpu += cpu
            total.count += 1
            if let joules = process.energyJoules, previous == nil || previous?.energyJoules != nil {
                total.joules += max(0, joules - (previous?.energyJoules ?? 0))
                total.measuredCPU += cpu
            }
            totals[appName(forPath: process.path)] = total
        }

        return totals.map { name, total in
            EnergyConsumer(
                name: name,
                cpuSeconds: total.cpu,
                cpuPercent: total.cpu / awake * 100,
                watts: total.measuredCPU >= total.cpu * 0.9 ? total.joules / awake : nil,
                processCount: total.count
            )
        }
        .sorted { $0.cpuSeconds == $1.cpuSeconds ? $0.name < $1.name : $0.cpuSeconds > $1.cpuSeconds }
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m" }
        if total < 86_400 { return "\(total / 3600)h \(total % 3600 / 60)m" }
        return "\(total / 86_400)d \(total % 86_400 / 3600)h"
    }
}

/// One live IOKit power assertion.
public struct PowerAssertion: Equatable, Sendable {
    public var pid: Int32
    /// Set when a system service (such as coreaudiod) holds it for another app.
    public var onBehalfOfPID: Int32?
    public var processName: String
    public var type: String
    public var name: String
    public var since: Date?

    public init(pid: Int32, onBehalfOfPID: Int32? = nil, processName: String, type: String, name: String, since: Date? = nil) {
        self.pid = pid
        self.onBehalfOfPID = onBehalfOfPID
        self.processName = processName
        self.type = type
        self.name = name
        self.since = since
    }
}

/// An app that is currently preventing idle sleep or display sleep.
public struct SleepBlocker: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case system
        case display
    }

    public var id: String { "\(kind.rawValue).\(owner)" }
    public var owner: String
    public var kind: Kind
    public var reason: String
    public var since: Date?

    public static func blockers(from assertions: [PowerAssertion], processes: [ProcessCounter]) -> [SleepBlocker] {
        let paths = Dictionary(processes.map { ($0.pid, $0.path) }, uniquingKeysWith: { first, _ in first })
        var result: [String: SleepBlocker] = [:]
        for assertion in assertions {
            let kind: Kind
            switch assertion.type {
            case "PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep":
                kind = .system
            case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion":
                kind = .display
            default:
                continue
            }
            // macOS holds this one simply because the display is on.
            if assertion.name == "Powerd - Prevent sleep while display is on" { continue }

            let ownerPID = assertion.onBehalfOfPID ?? assertion.pid
            let owner = paths[ownerPID].map(EnergyUsage.appName(forPath:)) ?? assertion.processName
            let reason = assertion.name.hasPrefix("com.apple.audio.") ? "Audio device in use" : assertion.name
            var blocker = SleepBlocker(owner: owner, kind: kind, reason: reason, since: assertion.since)
            if let existing = result[blocker.id],
               (existing.since ?? .distantFuture) <= (blocker.since ?? .distantFuture) {
                blocker = existing
            }
            result[blocker.id] = blocker
        }
        return result.values.sorted {
            if $0.kind != $1.kind { return $0.kind == .system }
            if $0.since != $1.since { return ($0.since ?? .distantFuture) < ($1.since ?? .distantFuture) }
            return $0.owner < $1.owner
        }
    }
}

/// What happened between the display turning off and turning back on.
public struct ScreenOffReport: Equatable, Sendable {
    /// Shorter periods say little and would replace a useful report.
    public static let minimumDuration: TimeInterval = 60

    public var start: Date
    public var end: Date
    public var awakeSeconds: TimeInterval
    public var consumers: [EnergyConsumer]
    /// Apps that were blocking sleep when the screen turned off.
    public var blockers: [SleepBlocker]

    public var duration: TimeInterval { end.timeIntervalSince(start) }
    public var awakeFraction: Double { duration > 0 ? awakeSeconds / duration : 0 }

    public init?(start: ProcessSampleSet, end: ProcessSampleSet, blockers: [SleepBlocker]) {
        let duration = end.date.timeIntervalSince(start.date)
        guard duration >= Self.minimumDuration else { return nil }
        self.start = start.date
        self.end = end.date
        self.awakeSeconds = min(max(0, end.awakeUptime - start.awakeUptime), duration)
        self.consumers = EnergyUsage.consumers(from: start, to: end)
        self.blockers = blockers.filter { $0.kind == .system }
    }
}
