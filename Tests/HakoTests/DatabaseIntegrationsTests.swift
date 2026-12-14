import XCTest
@testable import Hako

final class DatabaseIntegrationsTests: XCTestCase {
    private func container(_ image: String, port: PortMapping?, env: [String: String]) -> Container {
        var c = Container(id: "c", name: "c", image: image, state: "running", status: "Up",
                          ports: port.map { [$0] } ?? [], composeProject: nil, composeService: nil)
        c.environment = env
        return c
    }
    private func urls(_ c: Container) -> [String] {
        Integrations.actions(for: c).compactMap { if case .openURL(let url, _, _) = $0 { url.absoluteString } else { nil } }
    }

    func testPostgresDefaults() {
        let c = container("postgres:16", port: PortMapping(host: "15432", container: "5432"), env: ["POSTGRES_PASSWORD": "secret"])
        XCTAssertEqual(urls(c), ["postgres://postgres:secret@127.0.0.1:15432/postgres"])
        XCTAssertEqual(Integrations.actions(for: c).first,
                       .openURL(URL(string: "postgres://postgres:secret@127.0.0.1:15432/postgres")!,
                                display: "postgres://postgres:••••@127.0.0.1:15432/postgres", copyTitle: "接続 URL をコピー"))
    }

    func testPostgresCustomUserAndPasswordFile() {
        let c = container("postgres", port: PortMapping(host: "15432", container: "5432"),
                          env: ["POSTGRES_USER": "app", "POSTGRES_PASSWORD_FILE": "/run/secrets/pw", "POSTGRES_DB": "shop"])
        XCTAssertEqual(urls(c), ["postgres://app@127.0.0.1:15432/shop"])
    }

    func testMySQLPrefersAppUser() {
        let c = container("mysql:8", port: PortMapping(host: "13306", container: "3306"),
                          env: ["MYSQL_ROOT_PASSWORD": "rootpw", "MYSQL_USER": "app", "MYSQL_PASSWORD": "apppw", "MYSQL_DATABASE": "shop"])
        XCTAssertEqual(urls(c), ["mysql://app:apppw@127.0.0.1:13306/shop"])
    }

    func testMySQLFallsBackToRootWhenAppUserIncomplete() {
        let c = container("mysql", port: PortMapping(host: "13306", container: "3306"),
                          env: ["MYSQL_ROOT_PASSWORD": "rootpw", "MYSQL_USER": "app"])
        XCTAssertEqual(urls(c), ["mysql://root:rootpw@127.0.0.1:13306"])
    }

    func testMySQLEmptyRootPassword() {
        let c = container("mysql", port: PortMapping(host: "13306", container: "3306"),
                          env: ["MYSQL_ALLOW_EMPTY_PASSWORD": "yes", "MYSQL_ROOT_PASSWORD": ""])
        XCTAssertEqual(urls(c), ["mysql://root@127.0.0.1:13306"])
    }

    func testMariaDBPrefersMariaDBVariables() {
        let c = container("mariadb:11", port: PortMapping(host: "13306", container: "3306"),
                          env: ["MARIADB_ROOT_PASSWORD": "new", "MYSQL_ROOT_PASSWORD": "old", "MYSQL_DATABASE": "shop"])
        XCTAssertEqual(urls(c), ["mariadb://root:new@127.0.0.1:13306/shop"])
    }

    func testRedisAndValkey() {
        XCTAssertEqual(urls(container("redis:7", port: PortMapping(host: "16379", container: "6379"), env: [:])),
                       ["redis://127.0.0.1:16379"])
        XCTAssertEqual(urls(container("valkey/valkey:8", port: PortMapping(host: "16380", container: "6379"), env: [:])),
                       ["redis://127.0.0.1:16380"])
    }

    /// compose の build: で作ったイメージ(名前は「プロジェクト-サービス」)も、公式イメージ由来の環境変数で見分ける
    func testRecognizesDerivedImagesByImageEnvironment() {
        let postgres = container("deep_politics-postgres", port: PortMapping(host: "5432", container: "5432"),
                                 env: ["PG_VERSION": "18.1", "POSTGRES_PASSWORD": "pw", "POSTGRES_DB": "app"])
        XCTAssertEqual(urls(postgres), ["postgres://postgres:pw@127.0.0.1:5432/app"])
        let mysql = container("shop-db", port: PortMapping(host: "13306", container: "3306"),
                              env: ["MYSQL_VERSION": "8.4.3", "MYSQL_ROOT_PASSWORD": "rootpw"])
        XCTAssertEqual(urls(mysql), ["mysql://root:rootpw@127.0.0.1:13306"])
        let mariadb = container("shop-mariadb", port: PortMapping(host: "13307", container: "3306"),
                                env: ["MARIADB_VERSION": "1:10.11.10", "MARIADB_ROOT_PASSWORD": "pw"])
        XCTAssertEqual(urls(mariadb), ["mariadb://root:pw@127.0.0.1:13307"])
        let both = container("shop-mariadb", port: PortMapping(host: "13308", container: "3306"),
                             env: ["MARIADB_VERSION": "11.4", "MYSQL_VERSION": "8.0", "MARIADB_ROOT_PASSWORD": "pw"])
        XCTAssertEqual(urls(both), ["mariadb://root:pw@127.0.0.1:13308"]) // mysql と二重に出さない
        let redis = container("shop-cache", port: PortMapping(host: "16379", container: "6379"), env: ["REDIS_VERSION": "7.4.1"])
        XCTAssertEqual(urls(redis), ["redis://127.0.0.1:16379"])
    }

    func testNoActionsWithoutStandardPortOrForOtherImages() {
        XCTAssertEqual(Integrations.actions(for: container("postgres", port: PortMapping(host: "8080", container: "80"), env: [:])), [])
        XCTAssertEqual(Integrations.actions(for: container("prometheuscommunity/postgres-exporter",
                                                           port: PortMapping(host: "15432", container: "5432"), env: [:])), [])
        XCTAssertEqual(Integrations.actions(for: container("nginx", port: PortMapping(host: "8080", container: "80"), env: [:])), [])
    }
}
