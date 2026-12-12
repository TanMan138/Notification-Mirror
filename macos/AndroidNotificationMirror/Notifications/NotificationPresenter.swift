import Foundation
import OSLog
import UserNotifications

private let log = Logger(subsystem: "com.tanman138.AndroidNotificationMirror", category: "Presenter")

private let dismissActionIdentifier = "DISMISS_ACTION"
private let replyActionIdentifier = "REPLY_ACTION"
private let muteActionIdentifier = "MUTE_APP_ACTION"
private let mirrorCategoryIdentifier = "MIRROR_NOTIFICATION"
private let repliableCategoryIdentifier = "MIRROR_REPLIABLE"
private let failureCategoryIdentifier = "MIRROR_REPLY_FAILED"

/// Copy for a reply the phone could not deliver. Pure so it can be tested; the
/// delegate callback that triggers it cannot be.
enum ReplyFailureNotice {
    static func title(appName: String?) -> String {
        guard let appName, !appName.isEmpty else { return "Reply not delivered" }
        return "Reply to \(appName) not delivered"
    }

    static func body(text: String) -> String {
        "The notification is no longer on your phone. Your message: \(text)"
    }
}

/// Copy for a mute or unmute that did not reach the database.
enum MuteFailureNotice {
    static func title(apps: [String], mirrored: Bool) -> String {
        let verb = mirrored ? "unmute" : "mute"
        let what = apps.count == 1 ? apps[0] : "\(apps.count) apps"
        return "Could not \(verb) \(what)"
    }

    static let body = "Check your connection and try again from the menu bar."
}

/// Owns everything UNUserNotificationCenter. Reports dismissals through a closure
/// rather than writing to Supabase itself.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {

    private let center = UNUserNotificationCenter.current()
    private let onDismissRequested: (String?, String) -> Void
    private let onReplyRequested: (String?, String, String) -> Void
    private let onMuteRequested: (String) -> Void

    init(
        onDismissRequested: @escaping (String?, String) -> Void,
        onReplyRequested: @escaping (String?, String, String) -> Void,
        onMuteRequested: @escaping (String) -> Void
    ) {
        self.onDismissRequested = onDismissRequested
        self.onReplyRequested = onReplyRequested
        self.onMuteRequested = onMuteRequested
        super.init()
        center.delegate = self
        registerCategories()
    }

    private func registerCategories() {
        let dismiss = UNNotificationAction(
            identifier: dismissActionIdentifier,
            title: "Clear on Phone",
            options: []
        )
        let reply = UNTextInputNotificationAction(
            identifier: replyActionIdentifier,
            title: "Reply",
            options: [],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Reply"
        )
        let mute = UNNotificationAction(
            identifier: muteActionIdentifier,
            title: "Mute This App",
            options: [.destructive]
        )
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: mirrorCategoryIdentifier,
                actions: [dismiss, mute],
                intentIdentifiers: [],
                options: []
            ),
            // Only notifications the phone flagged repliable get this one, so a
            // reply field never appears where the reply would have nowhere to go.
            UNNotificationCategory(
                identifier: repliableCategoryIdentifier,
                actions: [reply, dismiss, mute],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: failureCategoryIdentifier,
                actions: [],
                intentIdentifiers: [],
                options: []
            )
        ])
    }

    func requestAuthorization() async {
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            log.error("Notification authorization failed: \(error.localizedDescription)")
        }
    }

    func present(_ notification: MirroredNotification) async {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.bodyText ?? ""
        content.sound = .default
        content.categoryIdentifier = notification.isRepliable
            ? repliableCategoryIdentifier
            : mirrorCategoryIdentifier
        content.userInfo = [
            "notificationKey": notification.notificationKey,
            // Replies address the row, not the key: one key covers a whole
            // conversation, so filtering on it replies to every past message.
            "rowID": notification.id ?? "",
            // The key, not the raw name, so muting matches what the database compares.
            "appName": MenuBarViewModel.appKey(notification.appName)
        ]

        if let appName = notification.appName {
            content.subtitle = appName
        }

        if let base64 = notification.base64Icon {
            do {
                let url = try IconCodec.pngFileURL(fromBase64: base64)
                content.attachments = [
                    try UNNotificationAttachment(
                        identifier: "appIcon",
                        url: url,
                        options: [UNNotificationAttachmentOptionsTypeHintKey: "public.png"]
                    )
                ]
            } catch {
                // Deliver without the icon rather than dropping the notification.
                log.error("Icon attachment failed: \(error.localizedDescription)")
            }
        }

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        do {
            try await center.add(request)
        } catch {
            log.error("Could not post notification: \(error.localizedDescription)")
        }
    }

    /// Announces a reply the phone could not deliver, carrying the text so it
    /// is not lost.
    func presentReplyFailure(_ result: ReplyResult) async {
        let content = UNMutableNotificationContent()
        content.title = ReplyFailureNotice.title(appName: result.appName)
        content.body = ReplyFailureNotice.body(text: result.text)
        content.sound = .default
        content.categoryIdentifier = failureCategoryIdentifier

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        do {
            try await center.add(request)
        } catch {
            log.error("Could not post the reply failure: \(error.localizedDescription)")
        }
    }

    func presentMuteFailure(apps: [String], mirrored: Bool) async {
        let content = UNMutableNotificationContent()
        content.title = MuteFailureNotice.title(apps: apps, mirrored: mirrored)
        content.body = MuteFailureNotice.body
        content.sound = .default
        content.categoryIdentifier = failureCategoryIdentifier

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        do {
            try await center.add(request)
        } catch {
            log.error("Could not post the mute failure: \(error.localizedDescription)")
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }

        guard let key = response.notification.request.content.userInfo["notificationKey"] as? String else {
            // The reply-failure notification carries no key and needs no action.
            return
        }

        let storedRowID = response.notification.request.content.userInfo["rowID"] as? String
        let rowID = storedRowID?.isEmpty == false ? storedRowID : nil

        if let textResponse = response as? UNTextInputNotificationResponse,
           textResponse.actionIdentifier == replyActionIdentifier {
            let text = textResponse.userText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            onReplyRequested(rowID, key, text)
            return
        }

        if response.actionIdentifier == muteActionIdentifier {
            let appName = response.notification.request.content.userInfo["appName"] as? String
            onMuteRequested(MenuBarViewModel.appKey(appName))
            return
        }

        guard response.actionIdentifier == dismissActionIdentifier else { return }
        onDismissRequested(rowID, key)
    }
}
