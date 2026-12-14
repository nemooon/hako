import XCTest
@testable import Hako

@MainActor
final class StatusMenuProfileTests: XCTestCase {
    private func snapshot(_ profiles: [ColimaProfile], isColimaContext: Bool = true) -> ColimaSnapshot {
        ColimaSnapshot(profile: "default", running: true, vmInfo: nil, containers: [], composeProjects: [],
                       profiles: profiles, isColimaContext: isColimaContext)
    }

    private func postgres(running: Bool) -> Container {
        var c = Container(id: "db", name: "shop-db", image: "postgres:16", state: running ? "running" : "exited", status: "Up",
                          ports: [PortMapping(host: "15432", container: "5432")], composeProject: nil, composeService: nil)
        c.environment = ["POSTGRES_PASSWORD": "secret"]
        return c
    }

    func testIntegrationEntriesWithApp() {
        let entries = StatusMenuController.integrationEntries(for: postgres(running: true), appName: { _ in "TablePlus" })
        XCTAssertEqual(entries.map(\.title), ["TablePlus で開く", "接続 URL をコピー"])
        XCTAssertTrue(entries[0].isEnabled)
        XCTAssertEqual(entries[0].representedObject as? URL, URL(string: "postgres://postgres:secret@127.0.0.1:15432/postgres"))
        XCTAssertTrue(entries[1].isAlternate)
        XCTAssertEqual(entries[1].modifiers, .option)
        XCTAssertEqual(entries[1].representedObject as? String, "postgres://postgres:secret@127.0.0.1:15432/postgres")
        XCTAssertFalse(entries.contains { $0.title.contains("secret") || ($0.subtitle ?? "").contains("secret") })
    }

    func testIntegrationEntriesWithoutAppShowCopyOnly() {
        let entries = StatusMenuController.integrationEntries(for: postgres(running: true), appName: { _ in nil })
        XCTAssertEqual(entries.map(\.title), ["接続 URL をコピー"])
        XCTAssertFalse(entries[0].isAlternate)
    }

    func testIntegrationEntriesDisableOpenWhenStopped() {
        let entries = StatusMenuController.integrationEntries(for: postgres(running: false), appName: { _ in "TablePlus" })
        XCTAssertFalse(entries[0].isEnabled)
        XCTAssertTrue(entries[1].isEnabled)
    }

    /// default しかない(または一覧が取れない)ときは、一覧を出さず「プロファイルを管理…」だけ出す(新規作成の入口)
    func testProfileEntriesShowOnlyManageForSingleProfile() {
        for profiles in [[ColimaProfile(name: "default", running: true)], []] {
            let entries = StatusMenuController.profileEntries(for: snapshot(profiles))
            XCTAssertEqual(entries.count, 2)
            XCTAssertTrue(entries[0].isSeparator)
            XCTAssertEqual(entries[1].title, "プロファイルを管理…")
            XCTAssertNotNil(entries[1].action)
        }
    }

    func testProfileEntriesListProfilesWithCheckAndStatus() {
        let entries = StatusMenuController.profileEntries(for: snapshot([
            ColimaProfile(name: "default", running: true),
            ColimaProfile(name: "work", running: false),
        ]))
        XCTAssertEqual(entries.count, 5)
        XCTAssertEqual(entries[4].title, "プロファイルを管理…")
        XCTAssertNotNil(entries[4].action)
        XCTAssertTrue(entries[0].isSeparator)
        XCTAssertEqual(entries[1].title, "プロファイル")
        XCTAssertEqual(entries[2...3].map(\.title), ["default", "work"])
        XCTAssertEqual(entries[2...3].map(\.subtitle), ["実行中", "停止中"])
        XCTAssertEqual(entries[2...3].map(\.isChecked), [true, false])
        XCTAssertEqual(entries[3].representedObject as? String, "work")
        XCTAssertNotNil(entries[3].action)
    }

    /// Docker Desktop などを向いているときは、どのプロファイルも選ばれていない
    func testProfileEntriesUncheckedForNonColimaContext() {
        let entries = StatusMenuController.profileEntries(for: snapshot([
            ColimaProfile(name: "default", running: true),
            ColimaProfile(name: "work", running: false),
        ], isColimaContext: false))
        XCTAssertEqual(entries[2...3].map(\.isChecked), [false, false])
    }
}
