import AppKit
import Observation
import Sparkle
import UserNotifications

/// Sparkle's updater. An update that a scheduled check finds is announced with a
/// notification and a menu item instead of Sparkle's window: Vutusi has no Dock icon or
/// main window, so that window would open unnoticed behind other apps.
@MainActor @Observable
final class Updater: NSObject {
    /// The version a scheduled check found, until the user opens Sparkle's window for it.
    private(set) var available: String?
    /// A development build stays off, or the latest release would replace it.
    let isEnabled = appVersion != "dev"
    var checksAutomatically = false {
        didSet { controller.updater.automaticallyChecksForUpdates = checksAutomatically }
    }

    // Sparkle needs `self` as its delegate, so the controller comes after super.init.
    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    private nonisolated static let notificationID = "update"

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: isEnabled, updaterDelegate: nil, userDriverDelegate: self)
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        // Set before launch finishes, or a click that launches Vutusi is lost.
        UNUserNotificationCenter.current().delegate = self
    }

    func checkForUpdates() {
        // An accessory app's windows open behind the frontmost app.
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    private func notify(_ version: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Vutusi \(version) is available"
        content.body = "Click to update."
        let center = UNUserNotificationCenter.current()
        // Asked only now, so nobody is prompted before there is something to announce.
        guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
        try? await center.add(UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: nil))
    }
}

extension Updater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        Task { @MainActor in
            available = version
            await notify(version)
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        Task { @MainActor in
            available = nil
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
        }
    }
}

extension Updater: UNUserNotificationCenterDelegate {
    // macOS hides an active app's own notifications unless asked to show them.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in checkForUpdates() }
        completionHandler()
    }
}
