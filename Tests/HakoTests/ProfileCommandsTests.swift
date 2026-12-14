import XCTest
@testable import Hako

final class ProfileCommandsTests: XCTestCase {
    private let res = ProfileResources(cpus: 4, memoryGiB: 8, diskGiB: 120)
    private func flags(_ r: ProfileResources) -> [String] {
        ["--cpu", "\(r.cpus)", "--memory", "\(r.memoryGiB)", "--disk", "\(r.diskGiB)"]
    }

    func testValidName() {
        XCTAssertTrue(ProfileCommands.isValidName("work"))
        XCTAssertTrue(ProfileCommands.isValidName("dev_2.x-a"))
        XCTAssertFalse(ProfileCommands.isValidName(""))
        XCTAssertFalse(ProfileCommands.isValidName("-x"))     // 引数として解釈される
        XCTAssertFalse(ProfileCommands.isValidName("my work"))
        XCTAssertFalse(ProfileCommands.isValidName("日本語"))
    }

    func testCreate() {
        XCTAssertEqual(ProfileCommands.create(name: "work", resources: res),
                       [["colima", "start", "--profile", "work", "--runtime", "docker"] + flags(res)])
    }

    func testUpdateRunningTargetRestartsAndKeepsContext() {
        let p = ColimaProfile(name: "default", running: true)
        XCTAssertEqual(ProfileCommands.update(p, to: res, isTarget: true), [
            ["colima", "stop", "--profile", "default"],
            ["colima", "start", "--profile", "default"] + flags(res),
        ])
    }

    /// 操作対象でないプロファイルは context を切り替えずに起動し、そのあと保存された autoActivate を true に戻す
    /// (colima は --activate を設定ファイルに保存する。実行中の start は設定の保存だけして何もしない)
    func testUpdateNonTargetDoesNotActivateAndRestoresSetting() {
        let restore = ["colima", "start", "--profile", "work", "--activate=true"]
        let running = ColimaProfile(name: "work", running: true)
        XCTAssertEqual(ProfileCommands.update(running, to: res, isTarget: false), [
            ["colima", "stop", "--profile", "work"],
            ["colima", "start", "--profile", "work"] + flags(res) + ["--activate=false"],
            restore,
        ])
        let stopped = ColimaProfile(name: "work", running: false)
        XCTAssertEqual(ProfileCommands.update(stopped, to: res, isTarget: false),
                       [["colima", "start", "--profile", "work"] + flags(res) + ["--activate=false"], restore])
    }

    /// colima は "colima" を default、"colima-x" を x として扱うので、別名で既存プロファイルを指せないようにする
    func testValidNameRejectsColimaAliases() {
        XCTAssertFalse(ProfileCommands.isValidName("colima"))
        XCTAssertFalse(ProfileCommands.isValidName("colima-work"))
        XCTAssertFalse(ProfileCommands.isValidName("Colima-work"))
        XCTAssertTrue(ProfileCommands.isValidName("colimax"))
    }

    /// 大文字小文字だけ違う名前も同じ名前とみなす(macOS のファイルシステムは既定で区別しない)
    func testIsTakenIgnoresCase() {
        XCTAssertTrue(ProfileCommands.isTaken("Work", existing: ["work"]))
        XCTAssertTrue(ProfileCommands.isTaken("DEFAULT", existing: ["default"]))
        XCTAssertFalse(ProfileCommands.isTaken("lab", existing: ["work"]))
    }

    func testDeleteNonTarget() {
        let snap = ColimaSnapshot(profile: "default", running: true, vmInfo: nil, containers: [], composeProjects: [],
                                  profiles: [ColimaProfile(name: "default", running: true), ColimaProfile(name: "work", running: false)])
        XCTAssertEqual(ProfileCommands.delete(snap.profiles[1], deleteData: true, in: snap),
                       [["colima", "delete", "--profile", "work", "--force", "--data"]])
        XCTAssertEqual(ProfileCommands.delete(snap.profiles[1], deleteData: false, in: snap),
                       [["colima", "delete", "--profile", "work", "--force"]])
    }

    func testDeleteTargetSwitchesToRunningProfileElseDefault() {
        let profiles = [ColimaProfile(name: "default", running: false), ColimaProfile(name: "lab", running: true),
                        ColimaProfile(name: "work", running: true)]
        let snap = ColimaSnapshot(profile: "work", running: true, vmInfo: nil, containers: [], composeProjects: [], profiles: profiles)
        XCTAssertEqual(ProfileCommands.delete(profiles[2], deleteData: false, in: snap).last,
                       ["docker", "context", "use", "colima-lab"])
        let alone = ColimaSnapshot(profile: "work", running: true, vmInfo: nil, containers: [], composeProjects: [],
                                   profiles: [ColimaProfile(name: "default", running: false), ColimaProfile(name: "work", running: true)])
        XCTAssertEqual(ProfileCommands.delete(alone.profiles[1], deleteData: false, in: alone).last,
                       ["docker", "context", "use", "colima"])
    }

    func testDeleteWhenContextIsNotColimaDoesNotSwitch() {
        let snap = ColimaSnapshot(profile: "default", running: false, vmInfo: nil, containers: [], composeProjects: [],
                                  profiles: [ColimaProfile(name: "default", running: false), ColimaProfile(name: "work", running: true)],
                                  isColimaContext: false)
        XCTAssertEqual(ProfileCommands.delete(snap.profiles[1], deleteData: true, in: snap).count, 1)
    }

    func testFailureNoteWhenStartFailsAfterStop() {
        let cmds = ProfileCommands.update(ColimaProfile(name: "work", running: true), to: res, isTarget: true)
        XCTAssertEqual(ProfileCommands.failureNote(commands: cmds, failedIndex: 1), "プロファイル work は停止したままです。")
        XCTAssertNil(ProfileCommands.failureNote(commands: cmds, failedIndex: 0))
    }

    /// 起動し直したあとの設定の戻し(3 つ目)だけ失敗したときは、動いているので「停止したまま」とは言わない
    func testFailureNoteNotShownWhenRestartSucceeded() {
        let cmds = ProfileCommands.update(ColimaProfile(name: "work", running: true), to: res, isTarget: false)
        XCTAssertEqual(ProfileCommands.failureNote(commands: cmds, failedIndex: 1), "プロファイル work は停止したままです。")
        XCTAssertNil(ProfileCommands.failureNote(commands: cmds, failedIndex: 2))
    }
}
