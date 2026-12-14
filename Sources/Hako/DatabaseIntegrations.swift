import Foundation

/// 接続 URL を開く・コピーする操作(TablePlus などは postgres:// や mysql:// を自分で開くアプリとして登録している)
private func connectionAction(scheme: String, container: Container, containerPort: String,
                              user: String?, password: String?, database: String?) -> [IntegrationAction] {
    guard let port = container.hostPort(forContainerPort: containerPort) else { return [] }
    let made = ConnectionURL.make(scheme: scheme, user: user, password: password, port: port, database: database)
    return [.openURL(made.url, display: made.display, copyTitle: "接続 URL をコピー")]
}

/// 公式 postgres イメージ。POSTGRES_USER の既定は postgres、POSTGRES_DB の既定はユーザー名
struct PostgresIntegration: Integration {
    func matches(_ container: Container) -> Bool { container.imageBaseName == "postgres" }

    func actions(for container: Container) -> [IntegrationAction] {
        let env = container.environment
        let user = env["POSTGRES_USER"].flatMap { $0.isEmpty ? nil : $0 } ?? "postgres"
        // *_FILE で渡されたパスワードは Hako から読めないので、URL に入れない(接続するアプリで入力してもらう)
        return connectionAction(scheme: "postgres", container: container, containerPort: "5432",
                                user: user, password: env["POSTGRES_PASSWORD"],
                                database: env["POSTGRES_DB"].flatMap { $0.isEmpty ? nil : $0 } ?? user)
    }
}

/// 公式 mysql / mariadb イメージ。アプリ用ユーザー(USER と PASSWORD の両方)があればそれを、なければ root を使う
struct MySQLIntegration: Integration {
    enum Flavor { case mysql, mariadb }
    let flavor: Flavor

    init(flavor: Flavor) { self.flavor = flavor }

    private var name: String { flavor == .mysql ? "mysql" : "mariadb" }

    func matches(_ container: Container) -> Bool { container.imageBaseName == name }

    func actions(for container: Container) -> [IntegrationAction] {
        let env = container.environment
        /// mariadb は MARIADB_X を先に読み、なければ MYSQL_X を読む
        func value(_ key: String) -> String? {
            let keys = flavor == .mariadb ? ["MARIADB_\(key)", "MYSQL_\(key)"] : ["MYSQL_\(key)"]
            return keys.lazy.compactMap { env[$0] }.first { !$0.isEmpty }
        }
        let user: String
        let password: String?
        if let appUser = value("USER"), let appPassword = value("PASSWORD") {
            (user, password) = (appUser, appPassword)
        } else {
            (user, password) = ("root", value("ROOT_PASSWORD"))
        }
        return connectionAction(scheme: name, container: container, containerPort: "3306",
                                user: user, password: password, database: value("DATABASE"))
    }
}

/// 公式 redis / valkey イメージ。パスワードは環境変数では設定できないので、ホストとポートだけ
struct RedisIntegration: Integration {
    func matches(_ container: Container) -> Bool { ["redis", "valkey"].contains(container.imageBaseName) }

    func actions(for container: Container) -> [IntegrationAction] {
        connectionAction(scheme: "redis", container: container, containerPort: "6379",
                         user: nil, password: nil, database: nil)
    }
}
