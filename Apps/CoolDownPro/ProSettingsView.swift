import SwiftUI
import CoolDownKit
import AppKit

struct ProSettingsView: View {
    @EnvironmentObject private var model: ProAppModel
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var updateController = UpdateController.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                generalSettings
                alertSettings
                fanControlSettings
                updateSettings
                about
            }
        }
        .toggleStyle(.switch)
        .onChange(of: settings.settings.alertsEnabled) { _, enabled in
            if enabled {
                model.requestNotificationPermission()
            }
        }
    }

    private var generalSettings: some View {
        PanelSection("General", icon: "gearshape") {
            row("Show temperature in menu bar", isOn: $settings.settings.showTemperatureInMenuBar)
            row("Launch at login", isOn: $settings.settings.launchAtLogin)
            HStack {
                Text("Sample interval")
                Slider(value: $settings.settings.sampleIntervalSeconds, in: 1...10, step: 0.5)
                    .accessibilityLabel("Sample interval")
                Text("\(settings.settings.sampleIntervalSeconds, specifier: "%.1f")s")
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }
        }
    }

    private var alertSettings: some View {
        PanelSection("Alerts", icon: "bell") {
            row("Temperature alerts", isOn: $settings.settings.alertsEnabled)
            HStack {
                Text("Alert at")
                Slider(value: $settings.settings.alertTemperatureC, in: 70...105, step: 1)
                    .accessibilityLabel("Alert temperature")
                Text("\(Int(settings.settings.alertTemperatureC))°C")
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }
            .disabled(!settings.settings.alertsEnabled)
        }
    }

    private var fanControlSettings: some View {
        PanelSection("Fan control", icon: "fanblades") {
            Label(model.helperStatusText, systemImage: helperStatusIcon)
                .foregroundStyle(model.helperControlIsReady ? CoolDownTheme.calm : CoolDownTheme.warning)
            if !model.helperControlIsReady {
                Button(model.helperActionTitle) { model.performHelperAction() }
                    .disabled(!model.helperActionIsEnabled)
                    .liquidGlassButtonStyle(prominent: true)
            } else if model.helperIsRegistered {
                Button("Repair Fan Control…") { model.requestHelperSetup() }
                    .disabled(model.isBusy)
                    .liquidGlassButtonStyle(prominent: false)
                    .help("Replace the installed helper with the copy bundled in this app.")
            }
            PanelFootnote("macOS asks for an administrator password on first install and explicit repairs only.")
        }
    }

    private var updateSettings: some View {
        PanelSection("Software update", icon: "arrow.triangle.2.circlepath") {
            row("Installed version", value: updateController.formattedCurrentVersion)
            row("Last checked", value: updateController.formattedLastCheckDate)
            if let pendingVersion = updateController.pendingUpdateVersion {
                row("Available", value: pendingVersion)
            }
            row("Check automatically", isOn: $updateController.automaticallyChecksForUpdates)
            Button("Check for Updates…") {
                // Close the panel so Sparkle's window is not hidden behind it.
                dismiss()
                updateController.checkForUpdates()
            }
            .disabled(!updateController.canCheckForUpdates)
            .liquidGlassButtonStyle(prominent: false)
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelFootnote("Cool Down Pro \(AppMarketingVersion.string(from: .main)). Independent build with SMC fan control. Not affiliated with Apple.")
            Button("Quit Cool Down Pro") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
            .liquidGlassButtonStyle(prominent: false)
            .help("Stops monitoring and returns the fans to macOS.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private func row(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden()
        }
    }

    private func row(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(CoolDownTheme.secondaryText)
        }
    }

    private var helperStatusIcon: String {
        model.helperControlIsReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }
}
