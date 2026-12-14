import Foundation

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
