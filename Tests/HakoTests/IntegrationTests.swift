import XCTest
@testable import Hako

final class IntegrationTests: XCTestCase {
    private func container(image: String, ports: [PortMapping] = []) -> Container {
        Container(id: "c", name: "c", image: image, state: "running", status: "Up", ports: ports,
                  composeProject: nil, composeService: nil)
    }

    func testImageBaseNameStripsRegistryNamespaceTagAndDigest() {
        XCTAssertEqual(container(image: "docker.io/library/postgres:16-alpine").imageBaseName, "postgres")
        XCTAssertEqual(container(image: "valkey/valkey:8").imageBaseName, "valkey")
        XCTAssertEqual(container(image: "postgres@sha256:abcd").imageBaseName, "postgres")
        XCTAssertEqual(container(image: "localhost:5000/mysql:8").imageBaseName, "mysql")
        XCTAssertEqual(container(image: "prometheuscommunity/postgres-exporter").imageBaseName, "postgres-exporter")
    }

    func testHostPortUsesFirstMatch() {
        let c = container(image: "postgres", ports: [PortMapping(host: "8080", container: "80"),
                                                    PortMapping(host: "15432", container: "5432"),
                                                    PortMapping(host: "25432", container: "5432")])
        XCTAssertEqual(c.hostPort(forContainerPort: "5432"), "15432")
        XCTAssertNil(c.hostPort(forContainerPort: "3306"))
    }

    /// 停止中で、ホスト側ポートを決めずに公開しているもの(compose の ports: ["5432"] など)は空になるので、公開していない扱いにする
    func testEmptyHostPortIsNotPublished() {
        let c = container(image: "postgres", ports: [PortMapping(host: "", container: "5432")])
        XCTAssertNil(c.hostPort(forContainerPort: "5432"))
        XCTAssertEqual(Integrations.actions(for: c), [])
    }

    func testConnectionURLEncodesAndMasks() {
        let made = ConnectionURL.make(scheme: "postgres", user: "app", password: "p@ss:w/rd%", port: "15432", database: "shop")
        XCTAssertEqual(made.url.absoluteString, "postgres://app:p%40ss%3Aw%2Frd%25@127.0.0.1:15432/shop")
        XCTAssertEqual(made.display, "postgres://app:••••@127.0.0.1:15432/shop")
    }

    func testConnectionURLEncodesNonASCII() {
        let made = ConnectionURL.make(scheme: "mysql", user: "root", password: "ぱす", port: "13306", database: nil)
        XCTAssertEqual(made.url.absoluteString, "mysql://root:%E3%81%B1%E3%81%99@127.0.0.1:13306")
    }

    func testConnectionURLOmitsEmptyParts() {
        XCTAssertEqual(ConnectionURL.make(scheme: "mysql", user: "root", password: "", port: "13306", database: "").url.absoluteString,
                       "mysql://root@127.0.0.1:13306")
        let redis = ConnectionURL.make(scheme: "redis", user: nil, password: nil, port: "16379", database: nil)
        XCTAssertEqual(redis.url.absoluteString, "redis://127.0.0.1:16379")
        XCTAssertEqual(redis.display, "redis://127.0.0.1:16379")
    }
}
