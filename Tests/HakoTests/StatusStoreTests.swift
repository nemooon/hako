import XCTest
@testable import Hako

/// テストから取得結果を 1 件ずつ流し込める偽の Colima
@MainActor
private final class FakeColima {
    private var queued: [ColimaSnapshot] = []
    private var pending: CheckedContinuation<ColimaSnapshot, Never>?
    private(set) var fetchCount = 0
    var notifications: [HakoNotification] = []
    var commands: [[String]] = []

    func nextSnapshot() async -> ColimaSnapshot {
        fetchCount += 1
        if !queued.isEmpty { return queued.removeFirst() }
        return await withCheckedContinuation { pending = $0 }
    }

    func feed(_ snapshot: ColimaSnapshot) {
        if let pending {
            self.pending = nil
            pending.resume(returning: snapshot)
        } else {
            queued.append(snapshot)
        }
    }

    var isWaiting: Bool { pending != nil }

    func backend() -> StatusStore.Backend {
        StatusStore.Backend(
            fetchSnapshot: { await self.nextSnapshot() },
            fetchStats: { [:] },
            fetchDiskUsage: { [] },
            colimaVersion: { nil },
            latestRelease: { _, _ in nil },
            run: { arguments in
                await MainActor.run { self.commands.append(arguments) }
                return Shell.Result(status: 0, stdout: "", stderr: "")
            },
            notify: { self.notifications.append($0) }
        )
    }
}

@MainActor
final class StatusStoreTests: XCTestCase {
    private func web(running: Bool, status: String = "Up 1 minute") -> Container {
        Container(id: "web", name: "shop-web", image: "nginx", state: running ? "running" : "exited", status: status,
                  ports: [PortMapping(host: "8080", container: "80")], composeProject: "shop", composeService: "web")
    }

    private func snapshot(_ containers: [Container]) -> ColimaSnapshot {
        ColimaSnapshot(profile: "default", running: true, vmInfo: nil, containers: containers, composeProjects: [])
    }

    /// 非同期の処理が進んで条件を満たすまで待つ
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #file, line: UInt = #line) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(condition(), "条件を満たさないまま時間切れ", file: file, line: line)
    }

    func testRefreshAppliesSnapshot() async {
        let fake = FakeColima()
        let store = StatusStore(backend: fake.backend())
        store.refresh()
        fake.feed(snapshot([web(running: true)]))
        await waitUntil { store.snapshot != nil }
        XCTAssertEqual(store.snapshot?.containers.map(\.id), ["web"])
    }

    /// プロファイルが変わったら、前の VM のディスク使用量を捨てて取り直す(実行中のまま切り替わっても残さない)
    func testProfileChangeReloadsDiskUsage() async {
        let fake = FakeColima()
        var backend = fake.backend()
        let usage = DiskUsageSource()
        backend.fetchDiskUsage = { await usage.current() }
        let store = StatusStore(backend: backend)

        store.refresh()
        fake.feed(ColimaSnapshot(profile: "default", running: true, vmInfo: nil, containers: [], composeProjects: []))
        await waitUntil { store.snapshot != nil }
        store.refreshDiskUsage()
        await waitUntil { store.diskUsage.first?.size == "22.6GB" }

        await usage.set("0B")
        store.refresh()
        fake.feed(ColimaSnapshot(profile: "work", running: true, vmInfo: nil, containers: [], composeProjects: []))
        await waitUntil { store.snapshot?.profile == "work" }
        await waitUntil { store.diskUsage.first?.size == "0B" }
    }

    /// 切り替えの時点で前の VM のディスク使用量を取得中でも、その結果を新しい VM の値として出さない
    func testProfileChangeDiscardsInFlightDiskUsage() async {
        let fake = FakeColima()
        var backend = fake.backend()
        let usage = SlowFirstDiskUsage()
        backend.fetchDiskUsage = { await usage.next() }
        let store = StatusStore(backend: backend)

        store.refresh()
        fake.feed(ColimaSnapshot(profile: "default", running: true, vmInfo: nil, containers: [], composeProjects: []))
        await waitUntil { store.snapshot != nil }
        store.refreshDiskUsage()
        await waitUntil { usage.isWaitingSync }

        // ターミナルで docker context use したのと同じ(Hako の操作を経ない切り替え)
        store.refresh()
        fake.feed(ColimaSnapshot(profile: "work", running: true, vmInfo: nil, containers: [], composeProjects: []))
        await waitUntil { store.snapshot?.profile == "work" }
        await usage.releaseFirst()
        await waitUntil { store.diskUsage.first?.size == "0B" }
        for _ in 0..<20 { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(store.diskUsage.first?.size, "0B")
    }

    /// 操作前に始まった取得の結果で、操作後の状態を上書きしない
    func testSnapshotStartedBeforeOperationIsDiscarded() async {
        let fake = FakeColima()
        let store = StatusStore(backend: fake.backend())
        store.refresh()
        await waitUntil { fake.isWaiting }

        await store.run(message: "停止中…", arguments: ["docker", "stop", "shop-web"])
        XCTAssertEqual(fake.commands, [["docker", "stop", "shop-web"]])

        fake.feed(snapshot([web(running: true)]))   // 操作前に始まった取得(古い)
        await waitUntil { fake.fetchCount == 2 && fake.isWaiting }
        XCTAssertNil(store.snapshot)

        fake.feed(snapshot([web(running: false)]))  // 操作後の取得
        await waitUntil { store.snapshot != nil }
        XCTAssertEqual(store.snapshot?.containers.first?.isRunning, false)
    }

    func testUnexpectedStopAndUnhealthyAreNotified() async {
        let fake = FakeColima()
        let store = StatusStore(backend: fake.backend())
        fake.feed(snapshot([web(running: true)]))
        store.refresh()
        await waitUntil { store.snapshot != nil }

        fake.feed(snapshot([web(running: true, status: "Up 2 minutes (unhealthy)")]))
        store.refresh()
        await waitUntil { fake.notifications.count == 1 }

        fake.feed(snapshot([web(running: false)]))
        store.refresh()
        await waitUntil { fake.notifications.count == 2 }
        XCTAssertEqual(fake.notifications.map(\.title), ["コンテナが unhealthy です", "コンテナが停止しました"])
        XCTAssertEqual(fake.notifications.first?.body, "shop の web")
    }

    /// 自分の操作による変化は通知しないが、変化が無かった場合もその抑止を次へ持ち越さない
    func testOwnOperationSuppressesOnlyTheNextSnapshot() async {
        let fake = FakeColima()
        let store = StatusStore(backend: fake.backend())
        fake.feed(snapshot([web(running: true)]))
        store.refresh()
        await waitUntil { store.snapshot != nil }

        fake.feed(snapshot([web(running: true)]))  // 操作しても状態が変わらなかった
        await store.run(message: "削除中…", arguments: ["docker", "volume", "prune", "-f"])
        await waitUntil { fake.fetchCount == 2 }

        fake.feed(snapshot([web(running: false)])) // その後に勝手に落ちた
        // 操作後の取得が終わるまで refresh は無視されるので、3 回目の取得が始まるまで呼び続ける
        await waitUntil { store.refresh(); return fake.fetchCount >= 3 }
        await waitUntil { fake.notifications.count == 1 }
        XCTAssertEqual(fake.notifications.first?.title, "コンテナが停止しました")
    }

    func testRunIsIgnoredWhileBusy() async {
        let fake = FakeColima()
        let store = StatusStore(backend: fake.backend())
        async let first = store.run(message: "1", arguments: ["one"])
        async let second = store.run(message: "2", arguments: ["two"])
        let results = await [first, second]
        XCTAssertEqual(results.compactMap { $0 }.count, 1)
        XCTAssertEqual(fake.commands.count, 1)
    }

    /// メニューバー側の更新確認は、Backend の Hako バージョンを使う(プレビューで差し替えられるように)
    func testCheckForUpdatesUsesBackendHakoVersion() async {
        var backend = FakeColima().backend()
        backend.hakoVersion = "0.6"
        backend.latestRelease = { repo, current in repo == "nemooon/hako" && current == "0.6" ? "0.7" : nil }
        let store = StatusStore(backend: backend)
        await store.checkForUpdates()
        XCTAssertEqual(store.availableUpdate, "0.7")
    }

    func testColimaStartAndStopDoNotNotify() {
        let stopped = ColimaSnapshot(profile: "default", running: false, vmInfo: nil, containers: [], composeProjects: [])
        XCTAssertTrue(StatusStore.notifications(from: snapshot([web(running: true)]), to: stopped).isEmpty)
    }

    /// 通知のクリックで起動された直後(まだ取得前)の要求は、最初の取得が終わってから 1 回だけ実行する
    func testWhenSnapshotLoadedWaitsForFirstSnapshot() async {
        let fake = FakeColima()
        let store = StatusStore(backend: fake.backend())
        var runs: [Bool] = []
        store.whenSnapshotLoaded { runs.append(store.snapshot != nil) }
        XCTAssertEqual(runs, [])
        store.refresh()
        fake.feed(snapshot([web(running: true)]))
        await waitUntil { runs.count == 1 }
        XCTAssertEqual(runs, [true])

        store.whenSnapshotLoaded { runs.append(true) } // 取得済みならすぐ実行する
        XCTAssertEqual(runs.count, 2)
        fake.feed(snapshot([web(running: false)]))
        store.refresh()
        await waitUntil { store.snapshot?.containers.first?.isRunning == false }
        XCTAssertEqual(runs.count, 2) // 一度実行したものは繰り返さない
    }

    func testNotificationTargetsContainerLogs() {
        let unhealthy = StatusStore.notifications(
            from: snapshot([web(running: true)]),
            to: snapshot([web(running: true, status: "Up 2 minutes (unhealthy)")]))
        XCTAssertEqual(unhealthy, [HakoNotification(title: "コンテナが unhealthy です", body: "shop の web",
                                                    target: .containerLogs(containerID: "web"))])
        let stopped = StatusStore.notifications(from: snapshot([web(running: true)]), to: snapshot([web(running: false)]))
        XCTAssertEqual(stopped.first?.target, .containerLogs(containerID: "web"))
    }

    func testNotificationTargetRoundTripsThroughUserInfo() {
        let target = NotificationTarget.containerLogs(containerID: "abc123")
        XCTAssertEqual(NotificationTarget(userInfoValue: target.userInfoValue), target)
    }

    func testUnknownUserInfoValueIsIgnored() {
        XCTAssertNil(NotificationTarget(userInfoValue: ""))
        XCTAssertNil(NotificationTarget(userInfoValue: "mailpit:xyz"))
        XCTAssertNil(NotificationTarget(userInfoValue: "logs:"))
    }

    func testStoppedPublishedServiceWarning() {
        let initJob = Container(id: "init", name: "shop-init", image: "busybox", state: "exited", status: "Exited",
                                ports: [], composeProject: "shop", composeService: "init")
        XCTAssertFalse(snapshot([web(running: true), initJob]).hasStoppedPublishedService)
        let db = Container(id: "db", name: "shop-db", image: "postgres", state: "running", status: "Up",
                           ports: [], composeProject: "shop", composeService: "db")
        XCTAssertTrue(snapshot([web(running: false), db]).hasStoppedPublishedService)
        XCTAssertFalse(snapshot([web(running: false)]).hasStoppedPublishedService) // 全停止は警告しない
    }

    // MARK: - 複数コマンドの実行

    /// start だけ失敗させる backend と、実行されたコマンドの記録
    @MainActor private func sequenceStore(failing failingVerb: String?) -> (StatusStore, CommandRecorder) {
        let recorder = CommandRecorder()
        let backend = StatusStore.Backend(
            fetchSnapshot: { ColimaSnapshot(profile: "default", running: true, vmInfo: nil, containers: [], composeProjects: []) },
            fetchStats: { [:] },
            fetchDiskUsage: { [] },
            colimaVersion: { nil },
            latestRelease: { _, _ in nil },
            run: { arguments in
                await recorder.append(arguments)
                let failed = arguments.count > 1 && arguments[1] == failingVerb
                return Shell.Result(status: failed ? 1 : 0, stdout: "", stderr: failed ? "boom" : "")
            },
            notify: { _ in }
        )
        return (StatusStore(backend: backend), recorder)
    }

    func testRunCommandsStopsAtFirstFailure() async {
        let (store, recorder) = sequenceStore(failing: "start")
        let result = await store.run(message: "変更中", commands: [
            ["colima", "stop", "--profile", "work"],
            ["colima", "start", "--profile", "work"],
            ["docker", "context", "use", "colima"],
        ])
        XCTAssertEqual(result?.failedIndex, 1)
        XCTAssertEqual(result?.result.stderr, "boom")
        let recorded = await recorder.commands
        XCTAssertEqual(recorded.count, 2)
        XCTAssertFalse(store.isBusy)
    }

    func testRunCommandsAllSucceed() async {
        let (store, recorder) = sequenceStore(failing: nil)
        let result = await store.run(message: "変更中", commands: [["colima", "stop"], ["colima", "start"]])
        XCTAssertNil(result?.failedIndex)
        XCTAssertEqual(result?.result.status, 0)
        let recorded = await recorder.commands
        XCTAssertEqual(recorded.count, 2)
    }
}

@MainActor
final class EditorPreferencesTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "HakoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testFallsBackToFirstInstalledEditor() {
        let editors = EditorPreferences(defaults: defaults(), isInstalled: { $0 == "com.microsoft.VSCode" })
        XCTAssertEqual(editors.installed.map(\.name), ["Visual Studio Code"])
        XCTAssertEqual(editors.selected.name, "Visual Studio Code")
    }

    func testSelectionSurvivesAndFallsBackWhenUninstalled() {
        var installed: Set<String> = ["dev.zed.Zed", "com.panic.Nova"]
        let editors = EditorPreferences(defaults: defaults(), isInstalled: { installed.contains($0) })
        editors.select(bundleID: "com.panic.Nova")
        XCTAssertEqual(editors.selected.name, "Nova")

        installed.remove("com.panic.Nova")
        XCTAssertTrue(editors.reload())
        XCTAssertEqual(editors.selected.name, "Zed")
        XCTAssertFalse(editors.reload()) // 変化が無ければ false
    }
}

/// 今の VM のディスク使用量を返す偽物(テストから切り替える)
private actor DiskUsageSource {
    private var size = "22.6GB"
    func set(_ size: String) { self.size = size }
    func current() -> [DiskUsage] { [DiskUsage(type: "Images", size: size, reclaimable: "0B (0%)")] }
}

/// 1 回目の取得だけテストが離すまで止まる(前の VM の値 22.6GB)。2 回目以降は新しい VM の値 0B
private final class SlowFirstDiskUsage: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var first: CheckedContinuation<Void, Never>?
    private var waiting = false

    var isWaitingSync: Bool { lock.withLock { waiting } }

    func next() async -> [DiskUsage] {
        let call = lock.withLock { calls += 1; return calls }
        if call == 1 {
            await withCheckedContinuation { c in lock.withLock { first = c; waiting = true } }
            return [DiskUsage(type: "Images", size: "22.6GB", reclaimable: "0B (0%)")]
        }
        return [DiskUsage(type: "Images", size: "0B", reclaimable: "0B (0%)")]
    }

    func releaseFirst() async {
        let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in waiting = false; defer { first = nil }; return first }
        c?.resume()
    }
}
