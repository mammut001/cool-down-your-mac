import SwiftUI
import CoolDownKit

/// Live power and usage readings, sampled only while the Heat tab is on screen.
@MainActor
final class HeatSourcesModel: ObservableObject {
    struct Reading {
        var systemWatts: Double?
        var consumers: [EnergyConsumer]
        /// CPU power of every process macOS lets us measure.
        var measuredWatts: Double?
    }

    @Published private(set) var reading: Reading?
    @Published private(set) var blockers: [SleepBlocker]?
    @Published private(set) var samplingFailed = false

    /// Seconds before the first usage figures; later ones average `interval`.
    private static let firstInterval = 2
    private static let interval = 5

    /// Drops readings that would be stale by the next time they are shown.
    func clear() {
        reading = nil
        blockers = nil
        samplingFailed = false
    }

    /// Samples until the surrounding task is cancelled.
    func run() async {
        var previous: ProcessSampleSet?
        var watts: [Double] = []
        var secondsLeft = 0
        while !Task.isCancelled {
            if let value = await Task.detached(priority: .utility, operation: {
                DirectSMCReader.readSystemPowerWatts()
            }).value {
                watts.append(value)
            }
            if secondsLeft <= 0 {
                let result = await Task.detached(priority: .utility) {
                    EnergySampler.sampleProcesses().map { samples in
                        (samples, SleepBlocker.blockers(
                            from: EnergySampler.powerAssertions(),
                            processes: samples.processes
                        ))
                    }
                }.value
                guard !Task.isCancelled else { return }
                samplingFailed = result == nil
                if let (samples, current) = result {
                    blockers = current
                    if let previous {
                        let consumers = EnergyUsage.consumers(from: previous, to: samples)
                        let measured = consumers.compactMap(\.watts)
                        reading = Reading(
                            systemWatts: watts.isEmpty ? nil : watts.reduce(0, +) / Double(watts.count),
                            consumers: consumers,
                            measuredWatts: measured.isEmpty ? nil : measured.reduce(0, +)
                        )
                    }
                    secondsLeft = previous == nil ? Self.firstInterval : Self.interval
                    previous = samples
                    watts = []
                } else {
                    secondsLeft = Self.interval
                }
            }
            secondsLeft -= 1
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

struct HeatSourcesView: View {
    @EnvironmentObject private var model: ProAppModel
    @ObservedObject var recorder: ScreenOffRecorder
    @StateObject private var heat = HeatSourcesModel()

    private static let rowLimit = 10

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                powerCard
                blockersCard
                screenOffCard
                consumersCard
            }
        }
        .task(id: model.isPanelVisible) {
            guard model.isPanelVisible else {
                heat.clear()
                return
            }
            await heat.run()
        }
    }

    private var powerCard: some View {
        PanelSection("Power right now", icon: "bolt.fill") {
            if let reading = heat.reading {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    figure(watts(reading.systemWatts), caption: "whole Mac", large: true)
                    Spacer()
                    figure(watts(reading.measuredWatts), caption: "your apps’ CPU")
                    figure(watts(otherWatts(reading)), caption: "everything else")
                }
                PanelFootnote("Nearly all of this ends up as heat. “Everything else” includes system services, GPU, memory and display.")
            } else {
                measuring
            }
        }
    }

    private var blockersCard: some View {
        PanelSection("Keeping this Mac awake", icon: "moon.zzz") {
            if let blockers = heat.blockers {
                if blockers.isEmpty {
                    PanelFootnote("No app is blocking sleep right now.")
                } else {
                    ForEach(blockers) { blocker in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(blocker.owner).font(.body.weight(.medium)).lineLimit(1)
                                Text(blocker.reason).font(.body).foregroundStyle(CoolDownTheme.secondaryText)
                                    .lineLimit(1).truncationMode(.middle).help(blocker.reason)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(blocker.kind == .system ? "blocks sleep" : "keeps screen on")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(blocker.kind == .system ? CoolDownTheme.warning : CoolDownTheme.secondaryText)
                                if let since = blocker.since {
                                    Text("for \(EnergyUsage.duration(Date().timeIntervalSince(since)))")
                                        .font(.body).foregroundStyle(CoolDownTheme.secondaryText).monospacedDigit()
                                }
                            }
                            .fixedSize()
                        }
                    }
                    PanelFootnote("A Mac that cannot sleep keeps producing heat with the screen off. Quit apps you do not need.")
                }
            } else {
                measuring
            }
        }
    }

    private var screenOffCard: some View {
        PanelSection("Last time the screen was off", icon: "display") {
            if let report = recorder.lastReport {
                Text("\(report.start.formatted(date: .omitted, time: .shortened)) – \(report.end.formatted(date: .omitted, time: .shortened)): off for \(EnergyUsage.duration(report.duration)), Mac awake for \(EnergyUsage.duration(report.awakeSeconds)) (\(Int((report.awakeFraction * 100).rounded()))%)")
                    .font(.body.weight(.medium))
                ForEach(report.consumers.prefix(5)) { consumer in
                    HStack {
                        Text(consumer.name).lineLimit(1)
                        Spacer()
                        Text("\(EnergyUsage.duration(consumer.cpuSeconds)) CPU time")
                            .foregroundStyle(CoolDownTheme.secondaryText).monospacedDigit()
                    }
                    .font(.body)
                }
                if !report.blockers.isEmpty {
                    PanelFootnote("Blocking sleep when the screen turned off: \(report.blockers.map(\.owner).joined(separator: ", ")).")
                }
                PanelFootnote("Apps that quit while the screen was off are not counted.")
            } else {
                PanelFootnote("Leave Cool Down Pro running, then turn the screen off or close the lid for at least a minute. A summary appears here when the screen comes back on.")
            }
        }
    }

    private var consumersCard: some View {
        PanelSection("Busiest apps right now", icon: "cpu") {
            if let reading = heat.reading {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 7) {
                    GridRow {
                        Text("App").gridColumnAlignment(.leading)
                        Text("CPU")
                        Text("CPU power").fixedSize()
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(CoolDownTheme.secondaryText)
                    Divider()
                    ForEach(reading.consumers.prefix(Self.rowLimit)) { consumer in
                        GridRow {
                            Text(consumer.processCount > 1 ? "\(consumer.name) (\(consumer.processCount))" : consumer.name)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(String(format: "%.1f%%", consumer.cpuPercent))
                            Text(consumer.watts.map { String(format: "%.2f W", $0) } ?? "—")
                                .foregroundStyle(CoolDownTheme.secondaryText)
                        }
                        .font(.body)
                        .monospacedDigit()
                    }
                }
                PanelFootnote("CPU is a share of one core; (n) counts active processes. Power covers processor cores only, and macOS hides it for system services (“—”).")
            } else {
                measuring
            }
        }
    }

    private var measuring: some View {
        PanelFootnote(heat.samplingFailed ? "Could not read the process list. Retrying…" : "Measuring…")
    }

    private func otherWatts(_ reading: HeatSourcesModel.Reading) -> Double? {
        guard let system = reading.systemWatts, let measured = reading.measuredWatts else { return nil }
        return max(0, system - measured)
    }

    private func watts(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: value < 10 ? "%.1f W" : "%.0f W", value)
    }

    private func figure(_ value: String, caption: String, large: Bool = false) -> some View {
        VStack(alignment: large ? .leading : .trailing, spacing: 2) {
            Text(value)
                .font(.system(size: large ? 30 : 17, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(caption).font(.body).foregroundStyle(CoolDownTheme.secondaryText)
        }
        .fixedSize()
    }
}
