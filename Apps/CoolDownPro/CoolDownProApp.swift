import SwiftUI
import CoolDownKit
import AppKit

@main
struct CoolDownProApp: App {
    // StateObject lazily creates one owner. The owner does not forward telemetry
    // notifications, so Scene invalidation cannot create another polling model.
    @StateObject private var modelOwner = AppModelOwner()
    private var appModel: ProAppModel { modelOwner.model }
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// The app lives entirely in the menu bar: no Dock icon and no windows of
    /// its own. Only Sparkle and macOS dialogs open outside the panel.
    var body: some Scene {
        MenuBarExtra {
            ProMenuBarView()
                .environmentObject(appModel)
                .environmentObject(appModel.settings)
        } label: {
            MenuBarLabel(menuBarModel: appModel.menuBarTitleModel)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
private final class AppModelOwner: ObservableObject {
    let model = ProAppModel()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Start scheduled update checks now, not on the panel's first opening.
        Task { @MainActor in
            let updates = UpdateController.shared
            // Let Sparkle finish starting before asking it anything.
            try? await Task.sleep(for: .seconds(5))
            updates.probeForUpdate()
        }
    }

    /// Fan control keeps running after an update or system dialog closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ProAppModel.performSyncRestoreIfNeeded()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProAppModel.performSyncRestoreIfNeeded()
    }
}

struct ProMenuBarLabel: View, Equatable {
    let title: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "fanblades")
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
    }
}

/// Observes only the isolated MenuBarTitleModel to avoid re-rendering on internal telemetry changes.
private struct MenuBarLabel: View {
    @ObservedObject var menuBarModel: MenuBarTitleModel

    var body: some View {
        ProMenuBarLabel(title: menuBarModel.title)
            .equatable()
    }
}
