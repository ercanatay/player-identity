import Foundation
@preconcurrency import UserNotifications

// MARK: - Notification center (DI, §23)

enum NotificationAuthorization: Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
}

protocol UserNotifying: Sendable {
    func authorization() async -> NotificationAuthorization
    /// Shows the system permission prompt; returns whether notifications are allowed.
    func requestAuthorization() async -> Bool
    /// Throws when the notification center refused the request (nothing was shown).
    func post(_ content: NotificationContent) async throws
}

struct NotificationContent: Sendable, Equatable {
    /// Dedupe key: kind + server + new value.
    let key: String
    let title: String
    let body: String
    /// §45 which switch gates this notification.
    var category: NotificationCategory = .general
    /// §56 override of the server the notification is about (`nil` = general settings only).
    var server: ServerNotificationSettings? = nil
    /// §66.2 server the notification is about: tapping it opens the server details.
    var serverID: UUID? = nil
    /// §66.2 text of the "Copy Unban Message" action; `nil` = no action button.
    var copyText: String? = nil
    /// §89.4 the wait this notification is about: it gets the Join / Keep Waiting / End actions and is time sensitive.
    var slotWaitID: UUID? = nil
    var timeSensitive = false
    /// Same identifier = the shown notification is replaced (§89.4 "the slot filled again").
    var identifier: String? = nil
    /// §90.4 a map rule matched: the Join action (and "Notify When a Slot Opens" when `serverFull`).
    var mapRuleMatch = false
    var serverFull = false
}

/// §66.2 notification actions: category/action identifiers, the `userInfo` payload and what a response does.
enum NotificationActions {
    static let copyCategory = "tr.ercanatay.playeridentity.copyAppeal"
    static let copyAction = "copyAppeal"
    static let serverKey = "serverID"
    static let copyTextKey = "copyText"
    /// §89.4 wait notification: category, actions and the wait id in `userInfo`.
    static let waitCategory = "tr.ercanatay.playeridentity.slotWait"
    static let waitJoinAction = "slotWaitJoin"
    static let waitContinueAction = "slotWaitContinue"
    static let waitEndAction = "slotWaitEnd"
    static let waitKey = "slotWaitID"
    /// §90.4 map rule notification: Join, and Notify When a Slot Opens while the server is full.
    static let mapRuleCategory = "tr.ercanatay.playeridentity.mapRule"
    static let mapRuleFullCategory = "tr.ercanatay.playeridentity.mapRuleFull"
    static let mapRuleJoinAction = "mapRuleJoin"
    static let mapRuleWaitAction = "mapRuleWait"
    static let mapRuleKey = "mapRule"

    /// What answering a notification does.
    enum Route: Equatable, Sendable {
        /// The "Copy Unban Message" button: the text goes to the clipboard.
        case copy(String)
        /// A tap on the notification: the server details open (nothing is copied).
        case openServer(UUID)
        /// §89.4 an answer to the slot notification (`join` is the only one that opens the game flow, and only because
        /// the user pressed it).
        case slotWait(SlotWaitAnswer, waitID: UUID, serverID: UUID)
        /// §90.4 an answer to a map rule notification (Join is the user's own press; the wait only opens its sheet).
        case mapRule(MapRuleAnswer, serverID: UUID)
        case none
    }

    enum SlotWaitAnswer: Sendable, Equatable { case join, keepWaiting, end }
    enum MapRuleAnswer: Sendable, Equatable { case join, notifyWhenFree }

    static func userInfo(_ content: NotificationContent) -> [String: String] {
        var info: [String: String] = [:]
        if let id = content.serverID { info[serverKey] = id.uuidString }
        if let id = content.slotWaitID { info[waitKey] = id.uuidString }
        if content.mapRuleMatch { info[mapRuleKey] = "1" }
        if let text = content.copyText { info[copyTextKey] = text }
        return info
    }

    static func categoryIdentifier(_ content: NotificationContent) -> String? {
        if content.slotWaitID != nil { return waitCategory }
        if content.mapRuleMatch { return content.serverFull ? mapRuleFullCategory : mapRuleCategory }
        return content.copyText == nil ? nil : copyCategory
    }

    static func route(actionIdentifier: String, userInfo: [AnyHashable: Any]) -> Route {
        if let waitID = (userInfo[waitKey] as? String).flatMap(UUID.init(uuidString:)),
           let serverID = (userInfo[serverKey] as? String).flatMap(UUID.init(uuidString:)) {
            switch actionIdentifier {
            case waitJoinAction: return .slotWait(.join, waitID: waitID, serverID: serverID)
            case waitContinueAction: return .slotWait(.keepWaiting, waitID: waitID, serverID: serverID)
            case waitEndAction: return .slotWait(.end, waitID: waitID, serverID: serverID)
            default: break
            }
        }
        if let serverID = (userInfo[serverKey] as? String).flatMap(UUID.init(uuidString:)), userInfo[mapRuleKey] != nil {
            switch actionIdentifier {
            case mapRuleJoinAction: return .mapRule(.join, serverID: serverID)
            case mapRuleWaitAction: return .mapRule(.notifyWhenFree, serverID: serverID)
            default: break
            }
        }
        if actionIdentifier == copyAction {
            guard let text = userInfo[copyTextKey] as? String, !text.isEmpty else { return .none }
            return .copy(text)
        }
        guard actionIdentifier == UNNotificationDefaultActionIdentifier,
              let id = (userInfo[serverKey] as? String).flatMap(UUID.init(uuidString:)) else { return .none }
        return .openServer(id)
    }
}

/// Does nothing (default in tests and when notifications are unavailable).
struct NoopNotifier: UserNotifying {
    init() {}
    func authorization() async -> NotificationAuthorization { .denied }
    func requestAuthorization() async -> Bool { false }
    func post(_ content: NotificationContent) async throws {}
}

struct SystemNotifier: UserNotifying {
    init() {}

    func authorization() async -> NotificationAuthorization {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .authorized
        }
    }

    func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(_ content: NotificationContent) async throws {
        let message = UNMutableNotificationContent()
        message.title = content.title
        message.body = content.body
        message.userInfo = NotificationActions.userInfo(content)
        if let category = NotificationActions.categoryIdentifier(content) { message.categoryIdentifier = category }
        if content.timeSensitive { message.interruptionLevel = .timeSensitive }
        let request = UNNotificationRequest(identifier: content.identifier ?? UUID().uuidString, content: message, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }
}

// MARK: - Planning

enum NotificationPlanner {
    static let notifyingKinds: Set<HistoryKind> = [.banAppeared, .banLifted, .ipChanged, .identityChanged, .fixAttempt]

    /// Notification for a history entry; `nil` for other kinds and for first observations (`old == nil`,
    /// i.e. the first run). `fixMessage` is the localized outcome of a fix attempt.
    static func content(for entry: HistoryEntry, serverLabel: String?, fixMessage: String? = nil) -> NotificationContent? {
        guard notifyingKinds.contains(entry.kind) else { return nil }
        if entry.kind != .fixAttempt, entry.old == nil { return nil }
        let server = serverLabel ?? entry.host ?? ""
        let key = [entry.kind.rawValue, entry.serverID?.uuidString ?? "", entry.new ?? "", entry.note ?? ""]
            .joined(separator: "|")
        let old = entry.old ?? ""
        let new = entry.new ?? ""
        switch entry.kind {
        case .banAppeared:
            let label = entry.new.flatMap(BanStatus.init(rawValue:))?.label ?? new
            return NotificationContent(key: key, title: L10n.text(.notifyBanAppearedTitle),
                                       body: L10n.format(.notifyServerBody, server, label), category: .ban)
        case .banLifted:
            return NotificationContent(key: key, title: L10n.text(.notifyBanLiftedTitle),
                                       body: L10n.format(.notifyServerBody, server, L10n.text(.banStatusNoBlock)),
                                       category: .ban)
        case .ipChanged:
            return NotificationContent(key: key, title: L10n.text(.notifyIPChangedTitle),
                                       body: L10n.format(.notifyChangeBody, old, new))
        case .identityChanged:
            return NotificationContent(key: key, title: L10n.text(.notifyIdentityChangedTitle),
                                       body: L10n.format(.notifyChangeBody, old, new))
        case .fixAttempt:
            return NotificationContent(key: key, title: L10n.text(.notifyFixAttemptTitle),
                                       body: L10n.format(.notifyServerBody, server, fixMessage ?? entry.note ?? ""))
        case .refresh, .nameChanged, .modelChanged, .apply, .appUpdateAvailable, .appeal, .note, .watchBanAppeared,
             .watchBanLifted, .watchOffline, .watchOnline, .watchMapChanged, .configOverrideRemoved, .diagnose, .qualityTest, .routeTest, .waitEnded, .mapRuleMatched, .cfgRestored:
            return nil
        }
    }
}

/// Posts notifications for history transitions: setting gate, 10-minute dedupe per event, permission asked
/// only right before the first notification.
///
/// The dedupe time of a notification is recorded only once it was actually posted: a refused permission or a
/// failed post leaves it eligible for the next attempt. Notifications being posted are held back from a parallel
/// `handle` call, so the same event is never posted twice at once.
actor NotificationDispatcher {
    static let dedupeInterval: TimeInterval = 10 * 60

    private let notifier: any UserNotifying
    private let now: @Sendable () -> Date
    private var lastSent: [String: Date] = [:]
    private var inFlight: Set<String> = []
    /// Permission seen by the last `handle` call that had something to post (`nil` before that).
    private(set) var lastAuthorization: NotificationAuthorization?

    init(notifier: any UserNotifying, now: @escaping @Sendable () -> Date) {
        self.notifier = notifier
        self.now = now
    }

    /// Returns the notifications actually posted (not the ones held back, refused or failed).
    @discardableResult
    func handle(_ contents: [NotificationContent], enabled: Bool,
                policy: NotificationPolicy? = nil) async -> [NotificationContent] {
        guard enabled else { return [] }
        let time = now()
        let fresh = contents.filter { content in
            // §56: the server's override (mode, quiet hours) on top of the general policy.
            if let policy = policy ?? content.server.map({ _ in NotificationPolicy() }),
               !policy.applying(content.server).allows(content.category, at: time) { return false }
            guard !inFlight.contains(content.key) else { return false }
            guard let last = lastSent[content.key] else { return true }
            return time.timeIntervalSince(last) >= Self.dedupeInterval
        }
        guard !fresh.isEmpty else { return [] }
        let keys = Set(fresh.map(\.key))
        inFlight.formUnion(keys)
        defer { inFlight.subtract(keys) }
        let authorization: NotificationAuthorization
        switch await notifier.authorization() {
        case .denied: authorization = .denied
        case .notDetermined: authorization = await notifier.requestAuthorization() ? .authorized : .denied
        case .authorized: authorization = .authorized
        }
        lastAuthorization = authorization
        guard authorization == .authorized else { return [] }
        var posted: [NotificationContent] = []
        for content in fresh {
            do {
                try await notifier.post(content)
            } catch {
                continue   // not recorded: the next attempt may post it
            }
            lastSent[content.key] = time
            posted.append(content)
        }
        return posted
    }

    /// §89.4 a notification the user asked for (a slot opened). The category switches and the 10-minute dedupe do not
    /// apply; quiet hours do only when `quiet` is given (the "waits follow quiet hours" setting). Never throws.
    enum Delivery: Sendable, Equatable { case posted, suppressedByQuietHours, notificationsOff, denied, failed }

    func deliver(_ content: NotificationContent, enabled: Bool, quiet: QuietHours? = nil) async -> Delivery {
        guard enabled else { return .notificationsOff }
        if let quiet, quiet.contains(now()) { return .suppressedByQuietHours }
        let authorization: NotificationAuthorization
        switch await notifier.authorization() {
        case .denied: authorization = .denied
        case .notDetermined: authorization = await notifier.requestAuthorization() ? .authorized : .denied
        case .authorized: authorization = .authorized
        }
        lastAuthorization = authorization
        guard authorization == .authorized else { return .denied }
        do { try await notifier.post(content) } catch { return .failed }
        return .posted
    }

    /// Current permission (Settings shows a warning when it was refused); also updates `lastAuthorization`.
    func currentAuthorization() async -> NotificationAuthorization {
        let status = await notifier.authorization()
        lastAuthorization = status
        return status
    }
}
