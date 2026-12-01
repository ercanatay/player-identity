import BackgroundTasks
import SwiftUI
import UserNotifications
import WidgetKit

// §95 iPhone companion (read only). It shows what the Mac wrote into the sync folder; it never checks a ban, never
// writes into that folder, never changes an identity, and has no telemetry.

@main
struct CompanionApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let model: CompanionModel

    init() {
        model = CompanionModel(deps: .live(reloadWidgets: { WidgetCenter.shared.reloadAllTimelines() }))
    }

    var body: some Scene {
        let model = model
        WindowGroup {
            RootView(model: model)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { BackgroundRefresh.schedule() }
        }
        .backgroundTask(.appRefresh(BackgroundRefresh.identifier)) {
            BackgroundRefresh.schedule()
            let notifications = await model.backgroundRefresh()
            await LocalNotifier.post(notifications)
        }
    }
}

/// §95.5 `BGAppRefreshTask`: iOS decides when it runs (not instant; the Mac's notifications are the instant ones).
enum BackgroundRefresh {
    static let identifier = "tr.ercanatay.playeridentity.companion.refresh"
    /// The earliest next run; iOS usually waits longer.
    static let interval: TimeInterval = 15 * 60

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// Local notifications only (no push, no server).
enum LocalNotifier {
    @discardableResult
    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func post(_ notifications: [CompanionNotification]) async {
        let center = UNUserNotificationCenter.current()
        for notification in notifications {
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil))
        }
    }
}
