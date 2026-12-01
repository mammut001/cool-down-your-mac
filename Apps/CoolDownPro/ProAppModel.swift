import Foundation
import Combine
import SwiftUI
import CoolDownKit
import ServiceManagement
import UserNotifications
import os

/// Scope telemetry invalidation to visible live content, not the scene, tabs,
/// settings, or closed popover. On reappearance, read the latest model values.
struct TelemetryContent<Content: View>: View {
    let updates: PassthroughSubject<Void, Never>
    @ViewBuilder let content: () -> Content
    @State private var isVisible = false
    @State private var revision = 0

    var body: some View {
        let _ = revision
        content()
            .onReceive(updates) { _ in
                if isVisible { revision &+= 1 }
            }
            .onAppear { isVisible = true; revision &+= 1 }
            .onDisappear { isVisible = false }
    }
}

@MainActor
final class MenuBarTitleModel: ObservableObject {
    @Published private(set) var title: String
    private var lastRecordedTitle: String

    init(initialTitle: String = "") {
        self.title = initialTitle
        self.lastRecordedTitle = initialTitle
    }

    func update(title newTitle: String) {
        guard newTitle != lastRecordedTitle else { return }
        lastRecordedTitle = newTitle
        title = newTitle
    }
}

@MainActor
final class ProAppModel: ObservableObject {
    #if DEBUG
    private let smartCurveLogger = Logger(subsystem: "com.cooldown.CoolDownPro", category: "SmartCurve")
    private let smartCurveCSV = SmartCurveCSVWriter()
    #endif
    static var sharedOnTerminate: (() async -> Void)?
    static weak var sharedInstance: ProAppModel?
    static func performSyncRestoreIfNeeded() {
        sharedInstance?.prepareForQuit()
    }

    var snapshot = SensorSnapshot() {
        willSet {
            if newValue.helperAvailable != snapshot.helperAvailable
                || newValue.canControlFans != snapshot.canControlFans
                || newValue.fans.isEmpty != snapshot.fans.isEmpty {
                objectWillChange.send()
            }
            telemetryWillChange()
        }
    }
    @Published var showAllSensors = false
    @Published private(set) var isPanelVisible = false
    /// Kept here so the panel reopens on the tab it was left on.
    @Published var panelTab: PanelTab = .status
    var statusMessage: String? {
        willSet { if newValue != statusMessage { objectWillChange.send() } }
    }
    @Published var isBusy = false
    var targetFanPercent: Double = 0 {
        willSet { if newValue != targetFanPercent { telemetryWillChange() } }
    }
    var loadBoostPercent: Double = 0 {
        willSet { if newValue != loadBoostPercent { telemetryWillChange() } }
    }
    var controlTemperatureC: Double? {
        willSet { if newValue != controlTemperatureC { telemetryWillChange() } }
    }
    /// Shows the "Enable/Repair fan control?" card in the menu bar panel.
    @Published var isConfirmingHelperSetup = false
    @Published private(set) var helperLaunchFailed = false
    @Published private(set) var hasCompletedInitialHelperProbe = false

    let menuBarTitleModel = MenuBarTitleModel()
    let telemetryUpdates = PassthroughSubject<Void, Never>()
    let settings = SettingsStore()
    let helper = HelperClient.shared
    let loadMonitor = LoadMonitor()
    let screenOffRecorder = ScreenOffRecorder()
    private let curveEngine = SmartCurveEngine()
    private var timer: Timer?
    private var lastAlertAt: Date?
    private let helperSetupPromptShownKey = "hasShownHelperSetupPrompt"
    /// Avoid re-prompting admin auth / rewriting the same fan command every poll tick.
    private var lastAppliedFanCommand: String?
    private var controlGeneration = 0
    private var manualOverrideLatch = ThermalOverrideLatch()
    private var controlActivity: NSObjectProtocol?
    private var lastTickUptime: TimeInterval?
    private let controlLogger = Logger(subsystem: "com.cooldown.CoolDownPro", category: "FanControl")
    private var isTicking = false
    private var hasPendingTelemetryChange = false
    private var cancellables = Set<AnyCancellable>()
    private let helperInstallationSigningIssue = HelperClient.blessingSignatureIssue()

    var menuBarTitle: String {
        SensorFormatting.menuBarTitle(
            temp: snapshot.displayTemperatureC,
            mode: settings.settings.mode,
            showTemp: settings.settings.showTemperatureInMenuBar
        )
    }

    /// An XPC connection can be briefly unavailable while launchd starts an
    /// already-installed helper, so installation and readiness are kept as two
    /// separate states.
    var helperIsRegistered: Bool {
        helper.isHelperInstalled
    }

    var helperControlIsReady: Bool {
        helper.isConnected && helper.supportsFanLease && snapshot.helperAvailable && snapshot.canControlFans && !snapshot.fans.isEmpty
    }

    var helperPresentationState: HelperPresentationState {
        HelperPresentationResolver.resolve(
            hasCompletedInitialProbe: hasCompletedInitialHelperProbe,
            isRegistered: helperIsRegistered,
            isConnected: helper.isConnected,
            snapshotHelperAvailable: snapshot.helperAvailable,
            canControlFans: snapshot.canControlFans,
            hasFans: !snapshot.fans.isEmpty,
            helperLaunchFailed: helperLaunchFailed,
            appSigningValid: helperInstallationSigningIssue == nil
        )
    }

    var helperNeedsSetup: Bool {
        hasCompletedInitialHelperProbe && (!helperIsRegistered || helperLaunchFailed || (helper.isConnected && !snapshot.helperAvailable) || helperNeedsLeaseUpgrade)
    }

    private var helperNeedsLeaseUpgrade: Bool {
        helper.isConnected && helperIsRegistered && helper.hasCheckedFanLease && !helper.supportsFanLease
    }

    var helperActionTitle: String {
        if helperInstallationSigningIssue != nil { return "Signed Build Required" }
        if isBusy {
            if !helperIsRegistered { return "Enabling Fan Control…" }
            if helperLaunchFailed { return "Repairing Fan Control…" }
            return "Connecting Fan Control…"
        }
        if !hasCompletedInitialHelperProbe { return "Checking Helper…" }
        if !helperIsRegistered { return "Enable Fan Control…" }
        if helperNeedsLeaseUpgrade { return "Repair Fan Control…" }
        if helperLaunchFailed { return "Repair Fan Control…" }
        if !helperControlIsReady { return "Reconnect Fan Control" }
        return "Fan Control Enabled"
    }

    var helperActionIsEnabled: Bool {
        !isBusy
            && helperInstallationSigningIssue == nil
            && hasCompletedInitialHelperProbe
            && !helperControlIsReady
            && !fanControlUnavailableOnThisMac
    }

    var helperStatusText: String {
        if helperNeedsLeaseUpgrade { return "Installed fan-control helper needs an update" }
        return helperPresentationState.rawValue
    }

    var helperSetupTitle: String {
        helperIsRegistered ? "Repair fan control?" : "Enable fan control?"
    }

    var helperSetupConfirmTitle: String {
        helperIsRegistered ? "Repair" : "Continue"
    }

    var helperSetupMessage: String {
        if helperIsRegistered {
            return "Cool Down Pro will replace its fan-control helper with the copy bundled in this app. macOS will ask for an administrator password. Repair it if fan control fails or the bundled helper has changed."
        }
        return "Cool Down Pro needs your approval once to install its fan-control helper. macOS will ask for an administrator password next."
    }

    var fanControlUnavailableOnThisMac: Bool {
        helper.isConnected && snapshot.helperAvailable && (!snapshot.canControlFans || snapshot.fans.isEmpty)
    }

    init() {
        Self.sharedInstance = self
        Self.sharedOnTerminate = { [weak self] in
            await self?.restoreAutoOnExit()
        }
        helper.reconnect()
        applyLaunchAtLogin()
        menuBarTitleModel.update(title: menuBarTitle)
        startPolling()
        helper.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if !self.helper.isConnected {
                    self.lastAppliedFanCommand = nil
                }
                self.objectWillChange.send()
            }
            .store(in: &cancellables)
        settings.$settings
            .map(\.sampleIntervalSeconds)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.startPolling() }
            .store(in: &cancellables)
        settings.$settings
            .map(\.mode)
            .removeDuplicates()
            .sink { [weak self] mode in self?.updateControlActivity(mode: mode) }
            .store(in: &cancellables)
        settings.$settings
            .map(\.launchAtLogin)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.applyLaunchAtLogin() }
            .store(in: &cancellables)

        let ws = NSWorkspace.shared.notificationCenter
        ws.publisher(for: NSWorkspace.screensDidSleepNotification)
            .sink { [weak self] _ in self?.handleDisplaySleep(true) }
            .store(in: &cancellables)
        ws.publisher(for: NSWorkspace.screensDidWakeNotification)
            .sink { [weak self] _ in self?.handleDisplaySleep(false) }
            .store(in: &cancellables)
        ws.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in self?.handleSystemSleep() }
            .store(in: &cancellables)
        ws.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.handleSystemWake() }
            .store(in: &cancellables)
    }

    private var isDisplayAsleep = false
    private var isSystemSleeping = false

    deinit {
        timer?.invalidate()
    }

    /// A menu-bar app with no visible window is eligible for App Nap, which can
    /// defer its timer past the helper's 45 s lease. Fans would then drop to
    /// system auto and back. Opt out only while this app may own the fans.
    private func updateControlActivity(mode: ControlMode) {
        let needsTimelyTicks = mode != .systemAuto
        if needsTimelyTicks, controlActivity == nil {
            controlActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Renewing the fan-control safety lease"
            )
        } else if !needsTimelyTicks, let activity = controlActivity {
            ProcessInfo.processInfo.endActivity(activity)
            controlActivity = nil
        }
    }

    private func handleDisplaySleep(_ asleep: Bool) {
        guard isDisplayAsleep != asleep else { return }
        isDisplayAsleep = asleep
        if asleep {
            screenOffRecorder.screenDidSleep()
        } else {
            screenOffRecorder.screenDidWake()
        }
        startPolling()
    }

    private func handleSystemSleep() {
        isSystemSleeping = true
        controlGeneration += 1
        manualOverrideLatch.reset()
        lastTickUptime = nil
        stopPolling()
        CoolDownHIDPrepareForSleep()
        if helper.isHelperInstalled {
            helper.setFansAutoForSleepBlocking()
        }
        helper.disconnect()
        lastAppliedFanCommand = nil
        // After the fan restore, which must not wait. A no-op if the display
        // already went to sleep.
        screenOffRecorder.screenDidSleep()
    }

    private func handleSystemWake() {
        isSystemSleeping = false
        controlGeneration += 1
        lastAppliedFanCommand = nil
        curveEngine.reset()
        loadMonitor.resetFanBoost()
        DirectSMCReader.invalidateReadConnection()
        CoolDownHIDResumeAfterWake()
        helper.reconnect()
        startPolling()
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        // Show fresh readings on opening, and drop raw sampling on closing.
        Task { await tick() }
    }

    func startPolling() {
        timer?.invalidate()
        let baseInterval = max(1.0, settings.settings.sampleIntervalSeconds)
        let interval = isDisplayAsleep ? max(5.0, baseInterval * 2.5) : baseInterval
        let pollingTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.tick()
            }
        }
        // Let the OS coalesce timer wakeups without changing the sampling cadence.
        pollingTimer.tolerance = min(0.2, interval * 0.1)
        RunLoop.main.add(pollingTimer, forMode: .common)
        timer = pollingTimer
        if !isDisplayAsleep {
            Task { await tick() }
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    /// Stop timers, restore system-auto fans, and drop XPC so the process can
    /// exit and the .app can be moved to Trash without "it's still open".
    func prepareForQuit() {
        stopPolling()
        isTicking = false
        cancellables.removeAll()
        settings.flush()
        restoreAutoOnExitSync()
        helper.disconnect()
    }

    func tick() async {
        guard !isSystemSleeping else { return }
        guard !isTicking else { return }
        isTicking = true
        let tickUptime = ProcessInfo.processInfo.systemUptime
        if let lastTickUptime, settings.settings.mode != .systemAuto, tickUptime - lastTickUptime > 36 {
            controlLogger.warning("control tick delayed \(tickUptime - lastTickUptime, format: .fixed(precision: 1))s; helper lease is 45s")
        }
        lastTickUptime = tickUptime
        defer {
            isTicking = false
            if hasPendingTelemetryChange {
                hasPendingTelemetryChange = false
                if hasVisibleTelemetryUI { telemetryUpdates.send(()) }
            }
        }
        if shouldSampleCPULoad {
            loadMonitor.refresh()
        }
        await refreshSnapshot()
        guard !isSystemSleeping else { return }
        await applyControlPolicy()
        evaluateAlerts()
        menuBarTitleModel.update(title: menuBarTitle)
    }

    private var shouldSampleCPULoad: Bool {
        if settings.settings.mode == .smartCurve && settings.settings.loadBoostMax > 0 {
            return true
        }
        return hasVisibleTelemetryUI
    }

    var hasVisibleTelemetryUI: Bool {
        !NSApp.isHidden && NSApp.windows.contains {
            $0.isVisible && !$0.isMiniaturized && $0.canBecomeKey
        }
    }

    private func telemetryWillChange() {
        // A tick updates sensors, control temperature, boost and target, with
        // possible XPC suspension between them. Publish that transaction once.
        // The independent menu-bar title model continues updating when closed.
        if isTicking {
            hasPendingTelemetryChange = true
        } else if hasVisibleTelemetryUI {
            telemetryUpdates.send(())
        }
    }

    func refreshSnapshot() async {
        let showAll = showAllSensors && isPanelVisible
        let (localSMC, displayTemps, controlTemps) = await Task.detached(priority: .utility) {
            let hidTemps = IOHIDTemperatureReader.readAll()
            let localSMC = DirectSMCReader.readSnapshot(includeAllTemperatures: showAll)
            let smcTemps = (localSMC?.temperatures ?? []).map(SensorMerge.annotateSMC)
            let displayTemps = showAll
                ? SensorCatalog.allMerged(smc: smcTemps, hid: hidTemps)
                : SensorCatalog.curated(smc: smcTemps, hid: hidTemps)
            let controlTemps = SensorCatalog.controlReadings(smc: smcTemps, hid: hidTemps)
            return (localSMC, displayTemps, controlTemps)
        }.value

        // Fan RPM is readable without the helper; prefer a healthy local SMC read
        // to avoid waking up the root helper process on every tick (which caused
        // duplicate SMC reads, IPC context switching, and 10% root helper CPU churn).
        let localFans = localSMC?.fans ?? []

        if !localFans.isEmpty, var local = localSMC {
            local.temperatures = displayTemps
            local.helperAvailable = helper.isHelperInstalled
            snapshot = local
            if helper.isHelperInstalled {
                if helperLaunchFailed { helperLaunchFailed = false }
                if fanControlUnavailableOnThisMac {
                    targetFanPercent = 0
                    loadBoostPercent = 0
                    lastAppliedFanCommand = nil
                    statusMessage = "Fan telemetry is unavailable on this Mac. Manual speed was not applied."
                } else {
                    if statusMessage != nil { statusMessage = nil }
                }
                if !hasCompletedInitialHelperProbe || !helper.isConnected {
                    helper.ping()
                }
            } else {
                statusMessage = "Read-only (install helper to control fans)"
            }
        } else if helper.isConnected || helper.isHelperInstalled {
            // Fallback: only call helper.fetchSnapshot() if local SMC failed to read fans
            do {
                var remote = try await helper.fetchSnapshot()
                remote.temperatures = displayTemps
                remote.fans = preferredFans(remote: remote.fans, local: localFans)
                snapshot = remote
                if helperLaunchFailed { helperLaunchFailed = false }
                if fanControlUnavailableOnThisMac {
                    targetFanPercent = 0
                    loadBoostPercent = 0
                    lastAppliedFanCommand = nil
                    statusMessage = "Fan telemetry is unavailable on this Mac. Manual speed was not applied."
                } else {
                    if statusMessage != nil { statusMessage = nil }
                }
            } catch {
                helperLaunchFailed = helperIsRegistered
                applyLocalSnapshot(localSMC: localSMC, temperatures: displayTemps, helperError: error)
            }
        } else {
            applyLocalSnapshot(localSMC: localSMC, temperatures: displayTemps, helperError: nil)
        }
        if !hasCompletedInitialHelperProbe { hasCompletedInitialHelperProbe = true }
        presentInitialHelperSetupIfNeeded()

        // `controlReadings` already rejected impossible and uncorroborated values.
        let newControlTemp = controlTemps.map(\.celsius).max()
        if controlTemperatureC != newControlTemp {
            controlTemperatureC = newControlTemp
        }
    }

    private func presentInitialHelperSetupIfNeeded() {
        guard helperInstallationSigningIssue == nil else { return }
        guard InitialHelperSetupResolver.shouldPresent(
            probeCompleted: hasCompletedInitialHelperProbe,
            isRegistered: helperIsRegistered,
            alreadyShown: UserDefaults.standard.bool(forKey: helperSetupPromptShownKey)
        ) else { return }

        UserDefaults.standard.set(true, forKey: helperSetupPromptShownKey)
        isConfirmingHelperSetup = true
    }

    private func preferredFans(remote: [FanInfo], local: [FanInfo]) -> [FanInfo] {
        let remoteAlive = remote.contains { $0.currentRPM > 1 }
        let localAlive = local.contains { $0.currentRPM > 1 }
        if localAlive && !remoteAlive { return local }
        if remote.isEmpty { return local }
        return remote
    }

    private func applyLocalSnapshot(
        localSMC: SensorSnapshot?,
        temperatures: [TemperatureReading],
        helperError: Error?
    ) {
        if var local = localSMC {
            local.temperatures = temperatures
            snapshot = local
            statusMessage = "Read-only (install helper to control fans)"
        } else if !temperatures.isEmpty {
            snapshot = SensorSnapshot(
                fans: [],
                temperatures: temperatures,
                canControlFans: false,
                helperAvailable: false
            )
            statusMessage = "Sensors available — install helper to control fans"
        } else if let helperError {
            snapshot = SensorSnapshot()
            lastAppliedFanCommand = nil
            statusMessage = helperError.localizedDescription
        } else {
            snapshot = SensorSnapshot()
        }
    }

    /// Battery safe operating threshold:
    /// Lithium-ion battery health degrades rapidly above 40°C, and temperatures
    /// above 45°C pose swelling / thermal runaway risks during fast charging.
    /// When battery sensors exceed safe bounds, enforce a cooling floor.
    var batterySafetyFloorPercent: Double? {
        guard let battTemp = TemperatureSanity.trustedControlReadings(
            snapshot.temperatures.filter { $0.group == .battery }
        ).map(\.celsius).max() else { return nil }
        if battTemp >= 48 {
            return 1.0 // Emergency battery cooling
        } else if battTemp >= 43 {
            return 0.50 // Active airflow to dissipate battery/charging heat
        }
        return nil
    }

    /// High-temperature safety override for Manual mode.
    /// Prevents silent hardware damage / battery baking if the user leaves fans
    /// at low manual RPM while system temperatures or battery reach dangerous levels.
    /// The stronger of the battery and chip protections wins; the chip level
    /// uses hysteresis so a temperature at a threshold cannot flap the fans.
    private func thermalSafetyOverridePercent(now: TimeInterval) -> Double? {
        let chip = manualOverrideLatch.update(temperatureC: controlTemperatureC, now: now)
        return [batterySafetyFloorPercent, chip].compactMap { $0 }.max()
    }

    func applyControlPolicy() async {
        guard !isSystemSleeping else { return }
        controlGeneration += 1
        let generation = controlGeneration
        let mode = fanControlUnavailableOnThisMac ? .systemAuto : settings.settings.mode
        // Fan writes are deliberately helper-only. Falling back to an
        // administrator AppleScript here makes a timer look like repeated user
        // authorization requests, which is both surprising and disruptive.
        guard helperControlIsReady else {
            if helperNeedsLeaseUpgrade && snapshot.fans.contains(where: \.isManual) {
                try? await helper.setFansAuto()
            }
            if settings.settings.mode != .systemAuto {
                statusMessage = helperNeedsLeaseUpgrade
                    ? "Repair the installed fan-control helper before using Manual or Smart Curve."
                    : (fanControlUnavailableOnThisMac
                        ? "Manual fan control is unavailable on this Mac."
                        : "Enable fan control once to use Manual or Smart Curve.")
            }
            return
        }
        do {
            switch mode {
            case .systemAuto:
                manualOverrideLatch.reset()
                if targetFanPercent != 0 { targetFanPercent = 0 }
                if loadBoostPercent != 0 { loadBoostPercent = 0 }
                curveEngine.reset()
                loadMonitor.resetFanBoost()
                try await applyFanWrite(
                    commandKey: "auto",
                    generation: generation,
                    remote: { try await helper.setFansAuto() }
                )
            case .manual:
                if loadBoostPercent != 0 { loadBoostPercent = 0 }
                guard controlTemperatureC != nil else {
                    if targetFanPercent != 0 { targetFanPercent = 0 }
                    try await applyFanWrite(
                        commandKey: "auto-no-temperature",
                        generation: generation,
                        remote: { try await helper.setFansAuto() }
                    )
                    if generation == controlGeneration, controlTemperatureC == nil {
                        statusMessage = "Temperature sensors unavailable — fans returned to System Auto"
                    }
                    return
                }
                var percent = settings.settings.manualPercent
                curveEngine.reset()
                loadMonitor.resetFanBoost()
                if let override = thermalSafetyOverridePercent(now: ProcessInfo.processInfo.systemUptime) {
                    percent = max(percent, override)
                }
                if abs(targetFanPercent - percent) > 0.001 { targetFanPercent = percent }
                try await applyFanWrite(
                    commandKey: String(format: "manual-%.3f", percent),
                    manualPercent: percent,
                    generation: generation,
                    remote: { try await helper.setFansPercent(percent) }
                )
            case .smartCurve:
                manualOverrideLatch.reset()
                guard let temp = controlTemperatureC, temp.isFinite else {
                    if targetFanPercent != 0 { targetFanPercent = 0 }
                    if loadBoostPercent != 0 { loadBoostPercent = 0 }
                    curveEngine.reset()
                    loadMonitor.resetFanBoost()
                    try await applyFanWrite(
                        commandKey: "auto-failsafe",
                        generation: generation,
                        remote: { try await helper.setFansAuto() }
                    )
                    if generation == controlGeneration, controlTemperatureC == nil {
                        statusMessage = "Temperature sensors unavailable — fans returned to System Auto"
                    }
                    return
                }
                let boost = loadMonitor.fanBoost(
                    threshold: settings.settings.loadBoostThreshold,
                    boostMax: settings.settings.loadBoostMax
                )
                if abs(loadBoostPercent - boost) > 0.001 {
                    loadBoostPercent = boost
                }
                var percent = curveEngine.targetPercent(
                    temperatureC: temp,
                    profile: settings.settings.curve,
                    loadBoost: boost
                )
                if let battFloor = batterySafetyFloorPercent {
                    percent = max(percent, battFloor)
                }
                if abs(targetFanPercent - percent) > 0.001 {
                    targetFanPercent = percent
                }
                try await applyFanWrite(
                    commandKey: String(format: "smart-%.3f", percent),
                    manualPercent: percent,
                    generation: generation,
                    remote: { try await helper.setFansPercent(percent) }
                )
                #if DEBUG
                let diagnostics = curveEngine.diagnostics
                smartCurveLogger.info(
                    "[SmartCurve] rawTemp=\(diagnostics.rawTemperatureC, format: .fixed(precision: 1)) filteredTemp=\((diagnostics.filteredTemperatureC ?? temp), format: .fixed(precision: 1)) curve=\(diagnostics.curvePercent * 100, format: .fixed(precision: 1))% cpuLoad=\(self.loadMonitor.cpuLoadPercent, format: .fixed(precision: 1))% boost=\(diagnostics.loadBoostPercent * 100, format: .fixed(precision: 1))% desired=\(diagnostics.desiredPercent * 100, format: .fixed(precision: 1))% final=\(diagnostics.finalPercent * 100, format: .fixed(precision: 1))% hold=\(diagnostics.cooldownRemainingSeconds, format: .fixed(precision: 1))s hot=\(diagnostics.isHotResponse) emergency=\(diagnostics.isEmergency) mode=\(mode.rawValue)"
                )
                let fans = snapshot.fans.isEmpty ? [FanInfo(index: -1, name: "unknown", minRPM: 0, maxRPM: 0, currentRPM: 0)] : snapshot.fans
                let rows = fans.map { fan in
                    SmartCurveCSVRow(
                        timestamp: Date(),
                        uptimeSeconds: ProcessInfo.processInfo.systemUptime,
                        mode: mode.rawValue,
                        rawTemperatureC: diagnostics.rawTemperatureC,
                        filteredTemperatureC: diagnostics.filteredTemperatureC ?? temp,
                        cpuLoadPercent: loadMonitor.cpuLoadPercent,
                        curvePercent: diagnostics.curvePercent,
                        loadBoostPercent: diagnostics.loadBoostPercent,
                        desiredPercent: diagnostics.desiredPercent,
                        finalPercent: diagnostics.finalPercent,
                        targetRPM: fan.targetRPM,
                        actualRPM: fan.currentRPM,
                        holdRemainingSeconds: diagnostics.cooldownRemainingSeconds,
                        emergencyState: diagnostics.isEmergency ? "emergency" : (diagnostics.isHotResponse ? "hot" : "normal"),
                        sampleIntervalSeconds: settings.settings.sampleIntervalSeconds,
                        hottestProcessName: loadMonitor.hottestProcessName,
                        hottestProcessPercent: loadMonitor.hottestProcessPercent,
                        fanIndex: fan.index
                    )
                }
                smartCurveCSV.append(rows)
                #endif
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    /// The registered helper owns all fan writes after the one-time macOS approval.
    private func applyFanWrite(
        commandKey: String,
        manualPercent: Double? = nil,
        generation: Int,
        remote: () async throws -> Void
    ) async throws {
        guard !isSystemSleeping, generation == controlGeneration else { return }
        var reapplyingAfterDrift = false
        if lastAppliedFanCommand == commandKey {
            if let manualPercent {
                // Renewal does not touch the SMC. If firmware or another
                // fan-control app changed the mode or target, write it again.
                if FanCommandVerification.manualCommandHasDrifted(percent: manualPercent, fans: snapshot.fans) {
                    controlLogger.warning("fan state differs from \(commandKey, privacy: .public); reapplying")
                    lastAppliedFanCommand = nil
                    reapplyingAfterDrift = true
                } else {
                    do {
                        try await helper.renewFanControlLease()
                        return
                    } catch {
                        // The helper lost the old lease. Reapply the current target.
                        lastAppliedFanCommand = nil
                    }
                }
            } else {
                return
            }
        }
        guard !isSystemSleeping, generation == controlGeneration else { return }
        try await remote()
        guard generation == controlGeneration else { return }
        lastAppliedFanCommand = commandKey
        statusMessage = reapplyingAfterDrift
            ? "Fan speed was changed outside Cool Down Pro and has been reapplied. Quit other fan-control apps."
            : nil
    }

    func installHelper() {
        isBusy = true
        defer { isBusy = false }
        do {
            // Never acquire administrator rights merely because an installed
            // helper is still starting. Repair is a separate, explicit action.
            guard !helper.isHelperInstalled else {
                helper.reconnect()
                statusMessage = "Fan control helper is already installed"
                Task { await refreshSnapshot() }
                return
            }
            try helper.installHelper()
            helperLaunchFailed = false
            statusMessage = "Fan control helper installed"
            helper.reconnect()
            Task {
                // launchd may need a moment before the first XPC request.
                try? await Task.sleep(for: .milliseconds(600))
                await refreshSnapshot()
                if !helperIsRegistered {
                    statusMessage = "Fan control helper was not installed. Try again and check the administrator password."
                }
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func requestHelperSetup() {
        if let helperInstallationSigningIssue {
            statusMessage = helperInstallationSigningIssue
            return
        }
        isConfirmingHelperSetup = true
    }

    func performHelperSetup() {
        isConfirmingHelperSetup = false
        guard !isBusy else { return }
        guard let helperInstallationSigningIssue = helperInstallationSigningIssue else {
            // Brings the administrator password dialog to the front.
            NSApp.activate(ignoringOtherApps: true)
            beginHelperSetup()
            return
        }
        statusMessage = helperInstallationSigningIssue
    }

    private func beginHelperSetup() {
        isBusy = true
        let repairing = helperIsRegistered
        statusMessage = repairing
            ? "Preparing fan control repair…"
            : "Preparing fan control installation…"

        // Let the confirmation card disappear before SMJobBless presents the
        // macOS administrator authorization UI.
        Task {
            try? await Task.sleep(for: .milliseconds(180))
            if repairing {
                reinstallHelper()
            } else {
                installHelper()
            }
        }
    }

    func performHelperAction() {
        guard !isBusy else { return }
        if let helperInstallationSigningIssue {
            statusMessage = helperInstallationSigningIssue
            return
        }
        if !helperIsRegistered || helperLaunchFailed || helperNeedsLeaseUpgrade {
            requestHelperSetup()
        } else {
            isBusy = true
            helper.reconnect()
            statusMessage = "Reconnecting to fan control…"
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                await refreshSnapshot()
                isBusy = false
            }
        }
    }

    /// Explicitly replace the installed helper so launchd loads the bundled copy.
    func reinstallHelper() {
        isBusy = true
        defer { isBusy = false }
        do {
            helper.disconnect()
            try helper.installHelper(replacingExisting: true)
            helperLaunchFailed = false
            statusMessage = "Fan control helper repaired"
            helper.reconnect()
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                await refreshSnapshot()
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func setMode(_ mode: ControlMode) {
        settings.settings.mode = mode
        lastAppliedFanCommand = nil
        if mode != .smartCurve {
            curveEngine.reset()
            loadMonitor.resetFanBoost()
        }
        Task { await applyControlPolicy() }
    }

    func setManualPercent(_ percent: Double) {
        settings.settings.manualPercent = percent
        settings.settings.mode = .manual
        curveEngine.reset()
        loadMonitor.resetFanBoost()
        lastAppliedFanCommand = nil // force write on slider changes
        Task { await applyControlPolicy() }
    }

    func restoreAutoOnExit() async {
        guard settings.settings.mode != .systemAuto || snapshot.fans.contains(where: \.isManual) else { return }
        try? await helper.setFansAuto()
    }

    /// Synchronous restore for applicationWillTerminate. Must not wait on a
    /// MainActor Task — that deadlocks the terminate callback.
    func restoreAutoOnExitSync(timeoutSeconds: TimeInterval = 1.2) {
        guard settings.settings.mode != .systemAuto || snapshot.fans.contains(where: \.isManual) else { return }
        HelperClient.setFansAutoBlocking(timeout: timeoutSeconds)
    }

    func applyLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if settings.settings.launchAtLogin {
                try service.register()
            } else if service.status == .enabled {
                try service.unregister()
            }
        } catch {
            statusMessage = "Launch at login: \(error.localizedDescription)"
        }
    }

    func requestNotificationPermission() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] notificationSettings in
            switch notificationSettings.authorizationStatus {
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    guard !granted else { return }
                    Task { @MainActor [weak self] in
                        self?.statusMessage = "Temperature alerts need notification permission."
                    }
                }
            case .denied:
                Task { @MainActor [weak self] in
                    self?.statusMessage = "Temperature alerts are enabled, but notifications are blocked in System Settings."
                }
            default:
                break
            }
        }
    }

    private func evaluateAlerts() {
        guard settings.settings.alertsEnabled,
              let temp = snapshot.maxTemperatureC,
              temp >= settings.settings.alertTemperatureC else { return }
        if let last = lastAlertAt, Date().timeIntervalSince(last) < 120 { return }
        lastAlertAt = Date()
        let content = UNMutableNotificationContent()
        content.title = "Cool Down Pro"
        content.body = String(format: "Temperature reached %.0f°C", temp)
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

#if DEBUG
private struct SmartCurveCSVRow: Sendable {
    let timestamp: Date
    let uptimeSeconds: TimeInterval
    let mode: String
    let rawTemperatureC: Double
    let filteredTemperatureC: Double
    let cpuLoadPercent: Double
    let curvePercent: Double
    let loadBoostPercent: Double
    let desiredPercent: Double
    let finalPercent: Double
    let targetRPM: Double?
    let actualRPM: Double
    let holdRemainingSeconds: TimeInterval
    let emergencyState: String
    let sampleIntervalSeconds: Double
    let hottestProcessName: String
    let hottestProcessPercent: Double
    let fanIndex: Int
}

private final class SmartCurveCSVWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.cooldown.CoolDownPro.smartcurve-csv", qos: .utility)
    private let url = URL(fileURLWithPath: "/tmp/cooldown-smartcurve.csv")
    private let header = "timestamp,uptime_seconds,mode,raw_temp_c,filtered_temp_c,cpu_load_percent,curve_percent,load_boost_percent,desired_percent,final_percent,target_rpm,actual_rpm,hold_remaining_seconds,emergency_state,sample_interval_seconds,hottest_process_name,hottest_process_percent,fan_index\n"

    init() {}

    func append(_ rows: [SmartCurveCSVRow]) {
        guard !rows.isEmpty else { return }
        queue.async { [url, header] in
            do {
                let formatter = ISO8601DateFormatter()
                let manager = FileManager.default
                let fileSize = (try? manager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
                if !manager.fileExists(atPath: url.path) || fileSize == 0 {
                    try header.data(using: .utf8)?.write(to: url, options: .atomic)
                }
                guard let handle = try? FileHandle(forWritingTo: url) else { return }
                defer { try? handle.close() }
                try handle.seekToEnd()
                let lines = rows.map { row in
                    [
                        formatter.string(from: row.timestamp),
                        self.format(row.uptimeSeconds),
                        self.csv(row.mode),
                        self.format(row.rawTemperatureC),
                        self.format(row.filteredTemperatureC),
                        self.format(row.cpuLoadPercent),
                        self.format(row.curvePercent * 100),
                        self.format(row.loadBoostPercent * 100),
                        self.format(row.desiredPercent * 100),
                        self.format(row.finalPercent * 100),
                        row.targetRPM.map { self.format($0) } ?? "",
                        self.format(row.actualRPM),
                        self.format(row.holdRemainingSeconds),
                        self.csv(row.emergencyState),
                        self.format(row.sampleIntervalSeconds),
                        self.csv(row.hottestProcessName),
                        self.format(row.hottestProcessPercent),
                        String(row.fanIndex)
                    ].joined(separator: ",")
                }.joined(separator: "\n") + "\n"
                try handle.write(contentsOf: Data(lines.utf8))
            } catch {
                // Telemetry must never affect fan-control behavior.
            }
        }
    }

    private func format(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    private func csv(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
#endif

/// Windows that can host the helper setup alert.
enum PanelTab: CaseIterable {
    case status
    case heat
    case curve
    case settings

    var title: String {
        switch self {
        case .status: return "Status"
        case .heat: return "Heat"
        case .curve: return "Curve"
        case .settings: return "Settings"
        }
    }
}
