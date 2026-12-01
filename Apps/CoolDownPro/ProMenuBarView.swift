import SwiftUI
import CoolDownKit
import AppKit

/// The app's only window: a fixed-size panel under the menu bar icon.
struct ProMenuBarView: View {
    @EnvironmentObject private var model: ProAppModel
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var updateController = UpdateController.shared
    @Environment(\.dismiss) private var dismiss

    private static let size = CGSize(width: 400, height: 660)

    var body: some View {
        VStack(spacing: 10) {
            // First on the panel, so a new release cannot be missed.
            if let version = updateController.availableVersion {
                updateBanner(version)
            }
            TelemetryContent(updates: model.telemetryUpdates) { header }
            if model.isConfirmingHelperSetup {
                helperSetupCard
            } else if let status = model.statusMessage {
                statusBanner(status)
            }
            tabBar
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(14)
        .frame(width: Self.size.width, height: Self.size.height)
        // Opaque on purpose: the system's translucent panel material lets the
        // desktop show through and makes small text hard to read.
        .background(CoolDownTheme.panelBackground)
        .background(WindowVisibilityReader { visible in
            model.setPanelVisible(visible)
            if visible { updateController.probeForUpdate() }
        })
    }

    private var header: some View {
        PanelCard {
            VStack(spacing: 8) {
                SnapshotHeaderView(
                    maxTemp: model.snapshot.maxTemperatureC,
                    avgTemp: model.snapshot.displayTemperatureC,
                    modeLabel: "Fan control: \(model.helperStatusText)"
                )
                ModePickerView(
                    mode: Binding(
                        get: { settings.settings.mode },
                        set: { model.setMode($0) }
                    ),
                    enabledModes: ControlMode.allCases
                )
                if settings.settings.mode == .manual {
                    manualSpeed
                }
                if updateController.availableVersion == nil {
                    versionRow
                }
            }
        }
    }

    private var manualSpeed: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Slider(
                    value: Binding(
                        get: { settings.settings.manualPercent },
                        set: { model.setManualPercent($0) }
                    ),
                    in: 0...1
                )
                .accessibilityLabel("Manual fan speed")
                .disabled(!model.helperControlIsReady)
                Text(SensorFormatting.percent(settings.settings.manualPercent))
                    .font(.body.monospacedDigit().weight(.semibold))
                    .frame(width: 44, alignment: .trailing)
            }
            if !model.helperControlIsReady {
                PanelFootnote("Fan control must be enabled before manual speed can be changed.")
            }
        }
    }

    /// Confirmation stays inside the panel: a separate alert would close it.
    private var helperSetupCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.helperSetupTitle).font(.body.weight(.semibold))
                PanelFootnote(model.helperSetupMessage)
                HStack {
                    Spacer()
                    Button("Not Now") { model.isConfirmingHelperSetup = false }
                        .liquidGlassButtonStyle(prominent: false)
                    Button(model.helperSetupConfirmTitle) { model.performHelperSetup() }
                        .liquidGlassButtonStyle(prominent: true)
                }
            }
        }
    }

    private func statusBanner(_ status: String) -> some View {
        PanelCard {
            HStack(spacing: 8) {
                Image(systemName: model.helperControlIsReady ? "info.circle" : "exclamationmark.triangle.fill")
                    .foregroundStyle(model.helperControlIsReady ? CoolDownTheme.accent : CoolDownTheme.warning)
                Text(status)
                    .font(.body)
                    .foregroundStyle(CoolDownTheme.secondaryText)
                    .lineLimit(3)
                    .help(status)
                Spacer()
                if model.helperActionIsEnabled {
                    Button(model.helperActionTitle) { model.performHelperAction() }
                        .disabled(model.isBusy)
                        .liquidGlassButtonStyle(prominent: true)
                        .controlSize(.small)
                }
            }
        }
    }

    private var versionRow: some View {
        HStack {
            Text("Version \(AppMarketingVersion.string(from: .main))\(updateController.isUpToDate ? " · Up to date" : "")")
                .font(.body)
                .foregroundStyle(CoolDownTheme.secondaryText)
            Spacer()
            Button("Check for Updates") { showUpdater() }
                .buttonStyle(.plain)
                .font(.body.weight(.semibold))
                .foregroundStyle(CoolDownTheme.accent)
                .disabled(!updateController.canCheckForUpdates)
        }
    }

    private func updateBanner(_ version: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title2)
            Text("Version \(version) is available")
                .font(.body.weight(.semibold))
                .lineLimit(2)
            Spacer()
            Button { showUpdater() } label: {
                Text("Update")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(CoolDownTheme.accent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(CoolDownTheme.cardBackground, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        // Filled with the accent color so it stands apart from the cards.
        .foregroundStyle(CoolDownTheme.cardBackground)
        .padding(12)
        .background(CoolDownTheme.accent, in: RoundedRectangle(cornerRadius: 12))
    }

    private func showUpdater() {
        // Close the panel so Sparkle's window is not hidden behind it.
        dismiss()
        updateController.checkForUpdates()
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(PanelTab.allCases, id: \.self) { tab in
                let isSelected = model.panelTab == tab
                Button {
                    model.panelTab = tab
                } label: {
                    VStack(spacing: 4) {
                        Text(tab.title)
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.primary : CoolDownTheme.secondaryText)
                        Rectangle()
                            .fill(isSelected ? CoolDownTheme.accent : Color.clear)
                            .frame(height: 3)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch model.panelTab {
        case .status:
            StatusTabView()
        case .heat:
            HeatSourcesView(recorder: model.screenOffRecorder)
        case .curve:
            FanCurveEditorView()
        case .settings:
            ProSettingsView()
        }
    }
}
