import AppKit
@preconcurrency import UserNotifications

/// §66.2 answers to notifications: "Copy Unban Message" copies the message; a tap brings the app forward and opens
/// the server details (nothing is copied). Foreground presentation is unchanged (no `willPresent`).
final class NotificationResponder: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    /// Registers the action category and becomes the notification center's delegate (live app only).
    @MainActor
    func install() {
        let center = UNUserNotificationCenter.current()
        let copy = UNNotificationAction(identifier: NotificationActions.copyAction, title: L10n.text(.fixCopyAppeal),
                                        options: [])
        // §89.4 the slot notification: Join (brings the app forward), Keep Waiting, End.
        let join = UNNotificationAction(identifier: NotificationActions.waitJoinAction, title: L10n.text(.waitActionJoin),
                                        options: [.foreground])
        let keep = UNNotificationAction(identifier: NotificationActions.waitContinueAction, title: L10n.text(.waitActionContinue),
                                        options: [])
        let end = UNNotificationAction(identifier: NotificationActions.waitEndAction, title: L10n.text(.waitActionEnd), options: [])
        // §90.4 map rule: Join; while the server is full also "Notify When a Slot Opens" (opens the §89 sheet).
        let ruleJoin = UNNotificationAction(identifier: NotificationActions.mapRuleJoinAction, title: L10n.text(.waitActionJoin),
                                            options: [.foreground])
        let ruleWait = UNNotificationAction(identifier: NotificationActions.mapRuleWaitAction, title: L10n.text(.waitStart),
                                            options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: NotificationActions.mapRuleCategory, actions: [ruleJoin], intentIdentifiers: [],
                                   options: []),
            UNNotificationCategory(identifier: NotificationActions.mapRuleFullCategory, actions: [ruleJoin, ruleWait],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: NotificationActions.copyCategory, actions: [copy], intentIdentifiers: [],
                                   options: []),
            UNNotificationCategory(identifier: NotificationActions.waitCategory, actions: [join, keep, end],
                                   intentIdentifiers: [], options: []),
        ])
        center.delegate = self
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let route = NotificationActions.route(actionIdentifier: response.actionIdentifier,
                                              userInfo: response.notification.request.content.userInfo)
        let model = model
        await MainActor.run {
            let handled = model.handleNotificationRoute(route)
            var bringForward = false
            if case .openServer = route { bringForward = handled }
            if case .slotWait(.join, _, _) = route { bringForward = handled }
            if case .mapRule = route { bringForward = handled }      // the join confirmations are in the window
            if bringForward {
                NSApp.activate()
                NSApp.windows.first { $0.identifier?.rawValue == "main" }?.makeKeyAndOrderFront(nil)
            }
        }
    }
}
