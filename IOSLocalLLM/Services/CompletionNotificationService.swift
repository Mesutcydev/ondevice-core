import Foundation
import UserNotifications

// MARK: - CompletionNotificationService
//
// Posts opt-in local completion notifications for long background model
// downloads or continued background generations. Uses `.timeSensitive`
// interruption level when `com.apple.developer.usernotifications.time-sensitive`
// is granted, degrading cleanly to `.active` on builds without the entitlement.

enum CompletionNotificationService {

    static var interruptionLevel: UNNotificationInterruptionLevel {
        EntitlementsProbe.isTimeSensitiveNotificationsUsable ? .timeSensitive : .active
    }

    static func makeContent(
        title: String,
        body: String,
        timeSensitivePreferred: Bool = true
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = timeSensitivePreferred ? interruptionLevel : .active
        return content
    }

    /// Post a local notification if the user has already granted notification
    /// permission (never prompts unsolicited).
    static func postIfAuthorized(
        identifier: String,
        title: String,
        body: String,
        timeSensitivePreferred: Bool = true
    ) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            break
        default:
            return
        }
        let content = makeContent(
            title: title,
            body: body,
            timeSensitivePreferred: timeSensitivePreferred
        )
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await center.add(request)
    }
}
