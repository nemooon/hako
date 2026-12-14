import AppKit
import UserNotifications

/// 通知を出し、クリックを受け取る。
/// .app で起動しているときは UserNotifications、そうでなければ osascript で出す(NotificationDelivery.choose)
@MainActor
final class UserNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UserNotifier()

    /// 通知がクリックされたときに呼ぶ
    var onOpen: ((NotificationTarget) -> Void)?

    private let isBundled = Bundle.main.bundleURL.pathExtension == "app"
    private var authorization: NotificationAuthorization = .notDetermined

    /// applicationWillFinishLaunching で呼ぶ(通知のクリックで起動されたときも、そのクリックを受け取るため)
    func start() {
        guard isBundled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // コンテナが落ちた瞬間に初めてダイアログが出るのを避けるため、起動時に許可を求める。音は鳴らさない
        center.requestAuthorization(options: [.alert]) { granted, error in
            let result: NotificationAuthorization = error != nil ? .unavailable : (granted ? .authorized : .denied)
            Task { @MainActor in self.authorization = result }
        }
    }

    func post(_ notification: HakoNotification) {
        switch NotificationDelivery.choose(isBundled: isBundled, authorization: authorization) {
        case .userNotifications:
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            if let target = notification.target {
                content.userInfo = [NotificationTarget.userInfoKey: target.userInfoValue]
            }
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        case .osascript:
            StatusStore.postNotification(title: notification.title, body: notification.body)
        case .none:
            break
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Hako が前面にある(メインウィンドウを開いている)ときも通知を出す
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let value = response.notification.request.content.userInfo[NotificationTarget.userInfoKey] as? String
        completionHandler()
        guard let value, let target = NotificationTarget(userInfoValue: value) else { return }
        Task { @MainActor in self.onOpen?(target) }
    }
}
