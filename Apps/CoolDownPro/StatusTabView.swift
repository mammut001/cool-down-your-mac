import SwiftUI
import CoolDownKit
import AppKit

/// Fans, temperatures by component, and the full sensor list on demand.
struct StatusTabView: View {
    @EnvironmentObject private var model: ProAppModel
    @EnvironmentObject private var settings: SettingsStore
    @State private var showsSensorList = false
    @State private var sensorSearchText = ""

    var body: some View {
        TelemetryContent(updates: model.telemetryUpdates) {
            ScrollView {
                VStack(spacing: 10) {
                    fansCard
                    temperatureCard
                    sensorsCard
                }
            }
        }
    }

    private var fansCard: some View {
        PanelSection("Fans", icon: "fanblades") {
            if model.snapshot.fans.isEmpty {
                PanelFootnote(model.fanControlUnavailableOnThisMac
                    ? "Fan controller not supported yet"
                    : "No fans detected")
            } else {
                ForEach(model.snapshot.fans) { fan in
                    FanRowView(fan: fan)
                }
            }
            PanelFootnote("Target \(fanTargetLabel) · CPU load \(String(format: "%.0f%%", model.loadMonitor.cpuLoadPercent))")
                .monospacedDigit()
        }
    }

    private var fanTargetLabel: String {
        if settings.settings.mode == .systemAuto { return "Auto" }
        if !model.helperControlIsReady { return "—" }
        return SensorFormatting.percent(model.targetFanPercent)
    }

    private var temperatureCard: some View {
        PanelSection("Temperature by component", icon: "thermometer.medium") {
            let groups = temperatureGroups
            if groups.isEmpty {
                PanelFootnote("No temperature sensors are available.")
            } else {
                // Not lazy: with at most six cells there is nothing to defer, and
                // a lazy grid can come up blank after a tab switch.
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                    ForEach(Array(stride(from: 0, to: groups.count, by: 3)), id: \.self) { start in
                        GridRow {
                            ForEach(groups[start..<min(start + 3, groups.count)], id: \.group) { item in
                                temperatureCell(item.group, average: item.average, peak: item.peak)
                            }
                        }
                    }
                }
            }
        }
    }

    private func temperatureCell(_ group: SensorGroup, average: Double, peak: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(group.displayName).font(.body).foregroundStyle(CoolDownTheme.secondaryText)
            Text(SensorFormatting.temperature(average))
                .font(.title2.weight(.semibold)).monospacedDigit()
                .foregroundStyle(CoolDownTheme.temperatureColor(average))
            Text("peak \(SensorFormatting.temperature(peak))")
                .font(.body).foregroundStyle(CoolDownTheme.secondaryText).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sensorsCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    setSensorList(visible: !showsSensorList)
                } label: {
                    HStack {
                        Text("All \(model.snapshot.temperatures.count) sensors")
                        Spacer()
                        Image(systemName: showsSensorList ? "chevron.up" : "chevron.down")
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(CoolDownTheme.secondaryText)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showsSensorList {
                    HStack {
                        TextField("Filter sensors", text: $sensorSearchText)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Filter sensors")
                        Toggle("Raw", isOn: Binding(get: { model.showAllSensors }, set: setRawSensors))
                            .toggleStyle(.switch)
                            .help("Show every raw sensor")
                    }
                    .controlSize(.small)

                    if groupedSensors.isEmpty {
                        PanelFootnote("No matching sensors.")
                    } else {
                        NativeSensorTable(sections: groupedSensors)
                            .frame(height: 300)
                    }
                }
            }
        }
        // Leaving the tab collapses the list, so raw sampling stops with it.
        .onDisappear { setSensorList(visible: false) }
    }

    private func setSensorList(visible: Bool) {
        showsSensorList = visible
        if !visible, model.showAllSensors {
            setRawSensors(false)
        }
    }

    private func setRawSensors(_ value: Bool) {
        model.showAllSensors = value
        Task { await model.refreshSnapshot() }
    }

    private var temperatureGroups: [(group: SensorGroup, average: Double, peak: Double)] {
        let readings = Dictionary(grouping: model.snapshot.temperatures, by: \.group)
        return SensorGroup.allCases.sorted { $0.sortOrder < $1.sortOrder }.compactMap { group in
            guard let values = readings[group]?.map(\.celsius), let peak = values.max() else { return nil }
            return (group, values.reduce(0, +) / Double(values.count), peak)
        }
    }

    private var groupedSensors: [(group: SensorGroup, items: [TemperatureReading])] {
        SensorGroup.allCases.sorted { $0.sortOrder < $1.sortOrder }.compactMap { group in
            let items = model.snapshot.temperatures.filter {
                guard $0.group == group else { return false }
                guard !sensorSearchText.isEmpty else { return true }
                return $0.name.localizedCaseInsensitiveContains(sensorSearchText)
                    || $0.key.localizedCaseInsensitiveContains(sensorSearchText)
            }
            guard !items.isEmpty else { return nil }
            return (group, items)
        }
    }
}

/// Native cell reuse keeps the full sensor view cheap even with hundreds of keys.
/// Only changed, visible cells receive text/color updates; telemetry stays full precision.
private struct NativeSensorTable: NSViewRepresentable {
    let sections: [(group: SensorGroup, items: [TemperatureReading])]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.headerView = nil
        table.rowHeight = 30
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.autoresizingMask = [.width]
        table.setAccessibilityLabel("Temperature sensors")
        let name = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        name.title = "Sensor"
        name.width = 190
        name.minWidth = 120
        let value = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("value"))
        value.title = "Temperature"
        value.width = 60
        value.minWidth = 60
        value.maxWidth = 60
        // Cell-based drawing avoids an Auto Layout view tree for every value.
        for column in [name, value] {
            let cell = NSTextFieldCell(textCell: "")
            cell.isEditable = false
            cell.lineBreakMode = .byTruncatingTail
            cell.alignment = column === value ? .right : .left
            column.dataCell = cell
        }
        table.addTableColumn(name)
        table.addTableColumn(value)
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.update(sections: sections, table: table)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        struct Row {
            let id: String
            let name: String
            let value: String
            let color: NSColor
            let isGroup: Bool
        }
        private var rows: [Row] = []
        private let groupFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        private let nameFont = NSFont.systemFont(ofSize: 13)
        private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)

        func update(sections: [(group: SensorGroup, items: [TemperatureReading])], table: NSTableView) {
            var next: [Row] = []
            for section in sections {
                next.append(Row(id: "group.\(section.group.rawValue)", name: section.group.displayName,
                                value: "\(section.items.count)", color: NSColor(CoolDownTheme.secondaryText), isGroup: true))
                for item in section.items {
                    next.append(Row(id: "sensor.\(item.key)", name: item.name,
                                    value: SensorFormatting.temperature(item.celsius),
                                    color: NSColor(CoolDownTheme.temperatureColor(item.celsius)), isGroup: false))
                }
            }
            let structureChanged = rows.map(\.id) != next.map(\.id)
            let previous = rows
            rows = next
            if structureChanged {
                table.reloadData()
                return
            }
            let visible = table.rows(in: table.visibleRect)
            guard visible.location != NSNotFound else { return }
            var changed = IndexSet()
            for index in visible.location..<min(NSMaxRange(visible), rows.count) {
                let old = previous[index], new = rows[index]
                if old.name != new.name || old.value != new.value || old.color != new.color {
                    changed.insert(index)
                }
            }
            if !changed.isEmpty {
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<2))
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
            guard rows.indices.contains(row) else { return nil }
            return tableColumn?.identifier.rawValue == "value" ? rows[row].value : rows[row].name
        }

        func tableView(_ tableView: NSTableView, willDisplayCell cell: Any, for tableColumn: NSTableColumn?, row: Int) {
            guard rows.indices.contains(row), let cell = cell as? NSTextFieldCell else { return }
            let item = rows[row]
            let isValue = tableColumn?.identifier.rawValue == "value"
            cell.font = item.isGroup ? groupFont : (isValue ? valueFont : nameFont)
            cell.textColor = item.isGroup ? NSColor(CoolDownTheme.secondaryText) : (isValue ? item.color : .labelColor)
        }
    }
}
