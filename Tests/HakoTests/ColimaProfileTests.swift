import XCTest
@testable import Hako

final class ColimaProfileTests: XCTestCase {
    /// `colima ls --json` の各行から名前と実行状態を読む(Running 以外は停止中扱い)
    func testAnonymizeClearsEnvironment() {
        var db = Container(id: "db", name: "shop-db", image: "postgres", state: "running", status: "Up",
                           ports: [], composeProject: "shop", composeService: "db")
        db.environment = ["POSTGRES_PASSWORD": "secret"]
        let snapshot = ColimaSnapshot(profile: "default", running: true, vmInfo: nil, containers: [db], composeProjects: [])
        XCTAssertEqual(ColimaService.anonymize(snapshot).containers.first?.environment, [:])
    }

    func testParseProfiles() {
        let json = """
        {"name":"default","status":"Running","arch":"aarch64","cpus":2}
        {"name":"work","status":"Stopped"}
        {"name":"old","status":"Broken"}
        """
        XCTAssertEqual(ColimaService.parseProfiles(json), [
            ColimaProfile(name: "default", running: true, cpus: 2),
            ColimaProfile(name: "work", running: false),
            ColimaProfile(name: "old", running: false),
        ])
        XCTAssertEqual(ColimaService.parseProfiles(""), [])
    }

    /// docker 以外のランタイム(containerd など)のプロファイルは docker context が無く切り替えられないので出さない
    func testParseProfilesSkipsNonDockerRuntime() {
        let json = """
        {"name":"default","status":"Running","runtime":"docker"}
        {"name":"k8s","status":"Running","runtime":"containerd"}
        {"name":"old","status":"Stopped"}
        {"name":"kube","status":"Running","runtime":"docker+k3s"}
        {"name":"ck","status":"Running","runtime":"containerd+k3s"}
        """
        // Kubernetes を有効にした docker プロファイル(docker+k3s)は docker context があるので残す
        XCTAssertEqual(ColimaService.parseProfiles(json).map(\.name), ["default", "old", "kube"])
    }

    func testDockerContextName() {
        XCTAssertEqual(ColimaProfile(name: "default", running: true).dockerContext, "colima")
        XCTAssertEqual(ColimaProfile(name: "work", running: true).dockerContext, "colima-work")
    }

    /// Colima 以外の context(Docker Desktop など)はどのプロファイルにも対応しない
    func testProfileForContext() {
        XCTAssertEqual(ColimaService.profile(forContext: "colima"), "default")
        XCTAssertEqual(ColimaService.profile(forContext: "colima-work"), "work")
        XCTAssertNil(ColimaService.profile(forContext: "desktop-linux"))
        XCTAssertNil(ColimaService.profile(forContext: ""))
    }

    /// デモモードでは、案件名などが入りうるプロファイル名も置き換える(default はそのまま)
    func testAnonymizeReplacesProfileNames() {
        let snapshot = ColimaSnapshot(profile: "acme-corp", running: true, vmInfo: "プロファイル acme-corp ・ CPU 2",
                                      containers: [], composeProjects: [],
                                      profiles: [ColimaProfile(name: "default", running: true),
                                                 ColimaProfile(name: "acme-corp", running: true),
                                                 ColimaProfile(name: "beta-inc", running: false)])
        let demo = ColimaService.anonymize(snapshot)
        XCTAssertEqual(demo.profiles.map(\.name), ["default", "profile-1", "profile-2"])
        XCTAssertEqual(demo.profiles.map(\.running), [true, true, false])
        XCTAssertEqual(demo.profile, "profile-1")
        XCTAssertEqual(demo.vmInfo, "プロファイル profile-1 ・ CPU 2")
    }

    /// 短いプロファイル名でも、CPU やメモリの数字まで書き換えない
    func testAnonymizeKeepsVMNumbersForShortProfileName() {
        let snapshot = ColimaSnapshot(profile: "2", running: true, vmInfo: "プロファイル 2 ・ CPU 2 ・ メモリ 2GB",
                                      containers: [], composeProjects: [],
                                      profiles: [ColimaProfile(name: "default", running: true),
                                                 ColimaProfile(name: "2", running: true)])
        XCTAssertEqual(ColimaService.anonymize(snapshot).vmInfo, "プロファイル profile-1 ・ CPU 2 ・ メモリ 2GB")
    }

    func testParseProfilesReadsResources() {
        let json = """
        {"name":"default","status":"Running","cpus":2,"memory":12884901888,"disk":107374182400,"runtime":"docker"}
        {"name":"work","status":"Stopped"}
        """
        let profiles = ColimaService.parseProfiles(json)
        XCTAssertEqual(profiles[0].resources, ProfileResources(cpus: 2, memoryGiB: 12, diskGiB: 100))
        XCTAssertNil(profiles[1].resources) // 値が無ければ nil(変更不可の判定に使う)
    }

    func testParseAllProfileNamesIncludesOtherRuntimes() {
        let json = """
        {"name":"default","status":"Running","runtime":"docker"}
        {"name":"k8s","status":"Running","runtime":"containerd"}
        """
        XCTAssertEqual(ColimaService.parseAllProfileNames(json), ["default", "k8s"])
    }

    /// デモモードでも割り当ての数字はそのまま、全プロファイル名は置き換える
    func testAnonymizeKeepsResourcesAndMapsAllNames() {
        var work = ColimaProfile(name: "acme", running: true)
        work.cpus = 4; work.memoryGiB = 8; work.diskGiB = 60
        var snapshot = ColimaSnapshot(profile: "default", running: true, vmInfo: nil, containers: [], composeProjects: [],
                                      profiles: [ColimaProfile(name: "default", running: true), work])
        snapshot.allProfileNames = ["default", "acme", "k8s"]
        let demo = ColimaService.anonymize(snapshot)
        XCTAssertEqual(demo.profiles[1].resources, ProfileResources(cpus: 4, memoryGiB: 8, diskGiB: 60))
        XCTAssertEqual(demo.allProfileNames, ["default", "profile-1", "profile-2"])
    }
}
