import AppKit
import Observation
import UserNotifications
import Core
import AppFeature

/// Reminder switches and the "already looked at" mark. Plain user defaults, read on demand.
@MainActor
enum ReminderSettings {
    static var defaults = UserDefaults.standard
    private static let seenKey = "eventsSeen"

    static func isOn(_ kind: ReminderKind) -> Bool { defaults.object(forKey: key(kind)) as? Bool ?? kind.isOnByDefault }
    static func set(_ kind: ReminderKind, _ isOn: Bool) { defaults.set(isOn, forKey: key(kind)) }
    private static func key(_ kind: ReminderKind) -> String { "reminder.\(kind.rawValue)" }

    /// Folding the event log away marks everything in it as seen.
    static var seen: Int {
        get { defaults.object(forKey: seenKey) as? Int ?? -1 }
        set { defaults.set(newValue, forKey: seenKey) }
    }
}

struct ReminderMessage: Sendable, Equatable {
    var title: String
    var body: String
    /// Goes to Notification Center without a banner.
    var isQuiet = false
    /// Clicking filters the activity page to this app.
    var app = ""
}

enum NotificationPermission: Sendable { case unknown, allowed, denied }

/// Seam to the system, so tests never post anything.
protocol NotificationPosting: Sendable {
    func permission() async -> NotificationPermission
    func requestPermission() async -> NotificationPermission
    func post(_ message: ReminderMessage) async
}

/// Turns events into system notifications. Only ever informs: nothing here changes a rule.
@MainActor
@Observable
final class Reminders {
    static let shared = Reminders(center: SystemNotifications())

    private(set) var permission = NotificationPermission.unknown
    /// Clicking a notification; the argument is the app to filter by.
    @ObservationIgnored var onOpen: ((String) -> Void)?
    @ObservationIgnored private let center: any NotificationPosting
    @ObservationIgnored private var limiter = ReminderLimiter()

    init(center: any NotificationPosting) { self.center = center }

    func refreshPermission() async { permission = await center.permission() }
    func requestPermission() async { permission = await center.requestPermission() }

    func deliver(_ event: JournalEvent, in state: AppState, now: Date = Date()) async {
        guard let kind = event.reminder, ReminderSettings.isOn(kind), limiter.allow(kind, now: now) else { return }
        await center.post(ReminderText.message(event, state))
    }

    /// The system keeps notification texts, so in incognito this one names nothing.
    func deliverUnnamedProxyDown(now: Date = Date()) async {
        guard ReminderSettings.isOn(.proxyDown), limiter.allow(.proxyDown, now: now) else { return }
        await center.post(ReminderMessage(title: String(localized: "代理连不上"), body: String(localized: "走代理的连接会断开，不会改成直连。")))
    }

    func sendSample() async {
        await center.post(ReminderMessage(title: String(localized: "提醒会这样出现"), body: String(localized: "点开会回到「活动」页，看是哪条连接。")))
    }
}

@MainActor
enum ReminderText {
    static func message(_ event: JournalEvent, _ state: AppState) -> ReminderMessage {
        var app = EventText.appName(event, state)
        if let launcher = event.launcher { app = "\(launcher) › \(app)" }
        var message = ReminderMessage(title: app, body: EventText.detail(event), isQuiet: event.kind == .firstSeen, app: event.processID.value)
        if event.kind == .proxyDown { message.body += String(localized: "走代理的连接会断开，不会改成直连。") }
        return message
    }
}

private struct SystemNotifications: NotificationPosting {
    func permission() async -> NotificationPermission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .unknown
        case .denied: .denied
        default: .allowed
        }
    }

    func requestPermission() async -> NotificationPermission {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        return await permission()
    }

    func post(_ message: ReminderMessage) async {
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        content.interruptionLevel = message.isQuiet ? .passive : .active
        content.userInfo = ["app": message.app]
        // Without permission the system drops it, which is what we want.
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        notification.request.content.interruptionLevel == .passive ? [.list] : [.list, .banner]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let app = response.notification.request.content.userInfo["app"] as? String ?? ""
        await MainActor.run { Reminders.shared.onOpen?(app) }
    }
}
