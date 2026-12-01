import SwiftUI

public struct SnapshotHeaderView: View {
    public let maxTemp: Double?
    public let avgTemp: Double?
    public let modeLabel: String

    public init(maxTemp: Double?, avgTemp: Double? = nil, modeLabel: String) {
        self.maxTemp = maxTemp
        self.avgTemp = avgTemp
        self.modeLabel = modeLabel
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Cool Down Pro")
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                Text(modeLabel)
                    .font(.body)
                    .foregroundStyle(CoolDownTheme.secondaryText)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                let displayTemp = avgTemp ?? maxTemp
                Text(SensorFormatting.temperature(displayTemp))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(CoolDownTheme.temperatureColor(displayTemp))
                    .contentTransition(.numericText())
                if let maxTemp, let displayTemp, maxTemp - displayTemp >= 8.0 {
                    Text("Avg · Peak \(SensorFormatting.temperature(maxTemp))")
                        .font(.body)
                        .foregroundStyle(CoolDownTheme.secondaryText)
                } else if displayTemp == nil {
                    Text("No Data")
                        .font(.body)
                        .foregroundStyle(CoolDownTheme.secondaryText)
                } else {
                    Text(avgTemp != nil ? "Average" : "Hottest")
                        .font(.body)
                        .foregroundStyle(CoolDownTheme.secondaryText)
                }
            }
        }
        .padding(.bottom, 4)
    }
}

public struct FanRowView: View {
    public let fan: FanInfo
    public let onManualChange: ((Double) -> Void)?

    public init(fan: FanInfo, onManualChange: ((Double) -> Void)? = nil) {
        self.fan = fan
        self.onManualChange = onManualChange
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(fan.name)
                    .font(.body.weight(.medium))
                Spacer()
                Text(SensorFormatting.rpm(fan.currentRPM))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(CoolDownTheme.secondaryText)
            }
            ProgressView(value: fan.percent)
                .tint(CoolDownTheme.accent)
                .accessibilityLabel("\(fan.name) speed")
                .accessibilityValue(SensorFormatting.rpm(fan.currentRPM))
            if let onManualChange {
                Slider(
                    value: Binding(
                        get: { fan.targetRPM.map { rpm in
                            guard fan.maxRPM > fan.minRPM else { return fan.percent }
                            return ((rpm - fan.minRPM) / (fan.maxRPM - fan.minRPM)).clamped(to: 0...1)
                        } ?? fan.percent },
                        set: { onManualChange($0) }
                    ),
                    in: 0...1
                )
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

public struct ModePickerView: View {
    @Binding public var mode: ControlMode
    public let enabledModes: [ControlMode]

    public init(mode: Binding<ControlMode>, enabledModes: [ControlMode] = ControlMode.allCases) {
        self._mode = mode
        self.enabledModes = enabledModes
    }

    public var body: some View {
        Picker("Mode", selection: $mode) {
            ForEach(enabledModes) { item in
                Text(item.displayName).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}
