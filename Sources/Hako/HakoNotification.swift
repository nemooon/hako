import Foundation
import UserNotifications

/// 通知をクリックしたときに開くもの
enum NotificationTarget: Equatable {
    case containerLogs(containerID: String)

    /// 通知の userInfo に入れるときのキー
    static let userInfoKey = "target"
    private static let logsPrefix = "logs:"

    /// 通知の userInfo に入れる文字列
    var userInfoValue: String {
        switch self {
        case .containerLogs(let id): Self.logsPrefix + id
        }
    }

    /// userInfo の文字列から戻す。知らない形式(将来の版が出した通知など)なら nil
    init?(userInfoValue: String) {
        guard userInfoValue.hasPrefix(Self.logsPrefix) else { return nil }
        let id = String(userInfoValue.dropFirst(Self.logsPrefix.count))
        guard !id.isEmpty else { return nil }
        self = .containerLogs(containerID: id)
    }
}

/// Hako が出す通知の中身
struct HakoNotification: Equatable {
    let title: String
    let body: String
    let target: NotificationTarget?
}

/// 通知の許可の状態(Hako から見たもの)
enum NotificationAuthorization: Equatable {
    case notDetermined
    case authorized
    /// 本人が断った
    case denied
    /// 許可の確認がエラーで返った(置き場所のせいで使えない場合など)
    case unavailable
}

extension NotificationAuthorization {
    /// システム設定 › 通知 の状態から読み替える
    init(status: UNAuthorizationStatus) {
        switch status {
        case .authorized, .provisional: self = .authorized
        case .denied: self = .denied
        case .notDetermined: self = .notDetermined
        @unknown default: self = .denied
        }
    }
}

/// 通知の出し方
enum NotificationDelivery: Equatable {
    case userNotifications
    case osascript
    case none

    /// .app でなければ osascript。.app なら、本人の選択を尊重し、使えないときだけ osascript で出す
    static func choose(isBundled: Bool, authorization: NotificationAuthorization) -> NotificationDelivery {
        guard isBundled else { return .osascript }
        switch authorization {
        case .authorized: return .userNotifications
        case .denied, .notDetermined: return .none
        case .unavailable: return .osascript
        }
    }
}
