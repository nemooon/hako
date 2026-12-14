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
    /// 許可の確認がエラーで返った(置き場所のせいで使えない場合など)。このときは osascript で出す
    private var isUnavailable = false

    /// applicationWillFinishLaunching で呼ぶ(通知のクリックで起動されたときも、そのクリックを受け取るため)
    func start() {
        guard isBundled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // コンテナが落ちた瞬間に初めてダイアログが出るのを避けるため、起動時に許可を求める。音は鳴らさない
        center.requestAuthorization(options: [.alert]) { _, error in
            guard error != nil else { return }
            Task { @MainActor in self.isUnavailable = true }
        }
    }

    func post(_ notification: HakoNotification) {
        guard isBundled, !isUnavailable else {
            deliver(notification, by: NotificationDelivery.choose(isBundled: isBundled, authorization: .unavailable))
            return
        }
        // システム設定で後からオン・オフされても再起動なしで従うよう、毎回いまの状態を読む
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let authorization = NotificationAuthorization(status: settings.authorizationStatus)
            Task { @MainActor in
                self.deliver(notification, by: NotificationDelivery.choose(isBundled: true, authorization: authorization))
            }
        }
    }

    private func deliver(_ notification: HakoNotification, by delivery: NotificationDelivery) {
        switch delivery {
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
