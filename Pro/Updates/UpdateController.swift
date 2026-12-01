import Foundation
import AppKit
import Sparkle
import Combine
import UserNotifications
import CoolDownKit

/// Read from Sparkle's and UNUserNotificationCenter's nonisolated callbacks.
private let updateNotificationIdentifier = "com.cooldown.CoolDownPro.update-available"

/// Manages in-app software updates via Sparkle 2.
///
/// Cool Down Pro is a menu-bar-only (`LSUIElement`) app, and automatic
/// installation is off, so an update only lands when the user accepts
/// Sparkle's alert. Without the gentle-reminder delegate below, Sparkle shows
/// that alert for a scheduled check behind every other window and never
/// activates the app: a Mac ran 1.0.18 for a month with 1.0.21 published and
/// daily checks succeeding. Scheduled updates are surfaced at the top of the menu
/// bar panel and as a notification; either brings Sparkle's alert into focus.
/// Opening the panel also asks the feed quietly, so a new release shows up
/// there without waiting for the daily check.
@MainActor
public final class UpdateController: NSObject, ObservableObject {
    public static let shared = UpdateController()

    @Published public private(set) var canCheckForUpdates: Bool = false
    @Published public private(set) var isChecking: Bool = false
    @Published public var automaticallyChecksForUpdates: Bool = true {
        didSet {
            updaterController?.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }
    @Published public private(set) var lastUpdateCheckDate: Date? = nil
    /// Display version of a newer release that is not installed yet. Drives the
    /// banner at the top of the menu bar panel.
    @Published public private(set) var availableVersion: String? = nil
    /// True once a check in this run has found nothing newer.
    @Published public private(set) var isUpToDate = false

    private var updaterController: SPUStandardUpdaterController?
    private var cancellables = Set<AnyCancellable>()
    private var lastProbeAt: Date?
    private static let probeInterval: TimeInterval = 3600

    public init(startingUpdater: Bool = true) {
        super.init()
        guard startingUpdater else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: self
        )
        self.updaterController = controller
        UNUserNotificationCenter.current().delegate = self

        self.canCheckForUpdates = controller.updater.canCheckForUpdates
        self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        self.lastUpdateCheckDate = controller.updater.lastUpdateCheckDate

        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$canCheckForUpdates)

        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$automaticallyChecksForUpdates)

        controller.updater.publisher(for: \.lastUpdateCheckDate)
            .receive(on: RunLoop.main)
            .assign(to: &$lastUpdateCheckDate)
    }

    /// Opens Sparkle's update alert in focus. For an update a scheduled check
    /// already found, Sparkle brings that pending alert forward instead of
    /// checking again.
    public func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }

    /// Reads the update feed without showing any Sparkle window, at most once
    /// an hour. Respects "Check automatically".
    public func probeForUpdate() {
        guard let updater = updaterController?.updater,
              updater.automaticallyChecksForUpdates,
              !updater.sessionInProgress else { return }
        if let lastProbeAt, Date().timeIntervalSince(lastProbeAt) < Self.probeInterval { return }
        lastProbeAt = Date()
        updater.checkForUpdateInformation()
    }

    public var formattedCurrentVersion: String {
        let marketing = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return UpdateFormatting.versionString(marketing: marketing, build: build)
    }

    public var formattedLastCheckDate: String {
        UpdateFormatting.lastCheckDescription(date: lastUpdateCheckDate)
    }

    // MARK: Gentle reminders

    private func rememberPendingUpdate(_ update: SUAppcastItem) {
        let version = update.displayVersionString
        availableVersion = version
        NSApp.activate(ignoringOtherApps: false)

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            // Never raise the permission prompt for an update; the popover row
            // is the fallback when notifications are off.
            guard settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = "Cool Down Pro \(version) is available"
            content.body = "Open Cool Down Pro from the menu bar to install the update."
            let request = UNNotificationRequest(
                identifier: updateNotificationIdentifier,
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }

    /// The banner stays until the update is installed or skipped; only the
    /// notification is withdrawn once the user has seen Sparkle's alert.
    private func clearUpdateNotification() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [updateNotificationIdentifier])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [updateNotificationIdentifier])
    }
}

extension UpdateController: SPUUpdaterDelegate {
    nonisolated public func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated {
            availableVersion = version
            isUpToDate = false
        }
    }

    nonisolated public func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        MainActor.assumeIsolated {
            availableVersion = nil
            isUpToDate = true
        }
    }

    nonisolated public func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard choice == .skip else { return }
        MainActor.assumeIsolated { availableVersion = nil }
    }
}

extension UpdateController: SPUStandardUserDriverDelegate {
    nonisolated public var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated public func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // Right after launch (or after a long idle) Sparkle activates the app
        // and shows the alert as the key window: keep that. Any other scheduled
        // update would be shown behind other apps, so this controller shows it.
        immediateFocus
    }

    nonisolated public func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !state.userInitiated, !handleShowingUpdate else { return }
        MainActor.assumeIsolated { rememberPendingUpdate(update) }
    }

    nonisolated public func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { clearUpdateNotification() }
    }

    nonisolated public func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { clearUpdateNotification() }
    }
}

extension UpdateController: UNUserNotificationCenterDelegate {
    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // A menu-bar app counts as "foreground" whenever its popover is open;
        // temperature alerts and update reminders must still be visible then.
        completionHandler([.banner, .sound])
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let isUpdateNotification = response.notification.request.identifier == updateNotificationIdentifier
        Task { @MainActor in
            if isUpdateNotification {
                self.checkForUpdates()
            }
            completionHandler()
        }
    }
}
