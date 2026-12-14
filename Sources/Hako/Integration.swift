import AppKit

/// 特定のイメージに対する便利機能。イメージごとにこれに沿った型を作り、Integrations.all に登録する。
/// メニューとインスペクタは、ここが返す IntegrationAction を描くだけにする(イメージ名を知らない)
protocol Integration {
    func matches(_ container: Container) -> Bool
    func actions(for container: Container) -> [IntegrationAction]
}

/// メニューやインスペクタに出す操作
enum IntegrationAction: Equatable {
    /// URL を開く(項目名は開くアプリの名前から決める)。コピーするのは url.absoluteString、
    /// 表示に使うのは display(パスワードを伏せたもの)
    case openURL(URL, display: String, copyTitle: String)
    case copy(title: String, text: String)
}

enum Integrations {
    static let all: [Integration] = [
        PostgresIntegration(), MySQLIntegration(flavor: .mysql), MySQLIntegration(flavor: .mariadb), RedisIntegration(),
    ]

    /// コンテナに当てはまるすべての Integration の操作
    static func actions(for container: Container) -> [IntegrationAction] {
        all.filter { $0.matches(container) }.flatMap { $0.actions(for: container) }
    }
}

extension Container {
    /// レジストリ・名前空間・タグ・ダイジェストを除いたイメージ名
    /// 例: "docker.io/library/postgres:16-alpine" → "postgres", "valkey/valkey:8" → "valkey"
    var imageBaseName: String {
        let withoutDigest = image.split(separator: "@", maxSplits: 1).first.map(String.init) ?? image
        let last = withoutDigest.split(separator: "/").last.map(String.init) ?? withoutDigest
        return last.split(separator: ":", maxSplits: 1).first.map(String.init) ?? last
    }

    /// コンテナ側ポート(例: "5432")が公開されているホスト側ポート。複数あれば先頭。
    /// 停止中でホスト側ポートが決まっていない(空の)ものは公開していない扱いにする
    func hostPort(forContainerPort port: String) -> String? {
        ports.first { $0.container == port && !$0.host.isEmpty }?.host
    }
}

/// DB などの接続 URL を組み立てる
enum ConnectionURL {
    /// RFC 3986 の unreserved。これ以外はパーセントエンコードする
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    /// 空文字のユーザー・パスワード・DB 名はないものとして扱う。display はパスワードを •••• に伏せたもの
    static func make(scheme: String, user: String?, password: String?, host: String = "127.0.0.1",
                     port: String, database: String?) -> (url: URL, display: String) {
        func build(password shown: String?) -> String {
            var text = "\(scheme)://"
            if let user, !user.isEmpty {
                text += encode(user)
                if let shown { text += ":\(shown)" }
                text += "@"
            }
            text += "\(host):\(port)"
            if let database, !database.isEmpty { text += "/\(encode(database))" }
            return text
        }
        let hasPassword = !(password ?? "").isEmpty
        let full = build(password: hasPassword ? encode(password!) : nil)
        let display = build(password: hasPassword ? "••••" : nil)
        return (URL(string: full)!, display)
    }
}

/// URL を開くアプリ(macOS の既定のアプリ)
enum OpeningApp {
    /// 例: postgres:// → "TablePlus"。開けるアプリがなければ nil
    static func name(forOpening url: URL) -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        let name = FileManager.default.displayName(atPath: app.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
