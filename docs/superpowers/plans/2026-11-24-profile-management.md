# Colima プロファイル管理 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 「プロファイル管理」ウィンドウから、Colima のプロファイルを新規作成・変更（CPU・メモリ・ディスク）・削除できるようにする。

**Architecture:** 実行するコマンドの組み立ては、副作用のない `ProfileCommands`（新規ファイル）に集めてテストする。
実行は `CommandCenter` の3つのメソッドから、新しく足す `StatusStore.run(message:commands:)`（複数コマンドを順に実行し、失敗したところで止める）に乗せる。
ウィンドウ（SwiftUI + NSWindowController）は `StatusStore` を読むだけにし、確認ダイアログを出してから `CommandCenter` を呼ぶ。

**Tech Stack:** Swift 5.9 / SwiftPM、AppKit（NSAlert・NSMenu・NSToolbar・NSWindowController）、SwiftUI、XCTest

**Spec:** `docs/superpowers/specs/2026-11-24-profile-management-design.md`

## Global Constraints
- macOS 14.4 以上（Package.swift のまま）。依存は追加しない
- 設定の反映は colima の CLI 引数だけで行う。`colima.yaml` を読み書きしない
- 新規作成のランタイムは docker 固定（`--runtime docker`）。初期値は CPU 2・メモリ 2・ディスク 100（GB）
- default プロファイルは削除できない
- 削除の確認ダイアログに「イメージとボリュームも削除する」チェック（初期値オン）。オンなら `--data` を付ける
- 操作対象 = `snapshot.isColimaContext && name == snapshot.profile`。操作対象でないプロファイルの `colima start` には `--activate=false` を付ける
- 既存の `ColimaProfile(name:running:)`・`ColimaSnapshot(profile:running:vmInfo:containers:composeProjects:)` 呼び出しを壊さない（新しいプロパティには既定値をつける）
- UI の文言は日本語。「プロファイルを管理…」「新規作成」「変更」「変更して起動」「削除」

## Review Focus
1. **停止中のプロファイルで `colima ls` に cpus / memory / disk が出ない**: 変更ボタンを無効にし、縮小の恐れがある値を送らない → Task 5 のテスト
2. **docker 以外のランタイムのプロファイル（一覧に出ない）と同じ名前で作成**: 作成ボタンを無効にする → Task 1・5 のテスト（`allProfileNames`）
3. **`-x` や空白入りの名前**: 引数として解釈される名前を受け付けない → Task 2 のテスト
4. **実行中プロファイルの変更で stop は成功し start が失敗**: エラーに「停止したまま」を添える → Task 2 のテスト（`failureNote`）
5. **別の操作の処理中に作成・変更・削除を押す**: 何も実行しない → Task 4 のテスト

---

### Task 1: プロファイルの割り当てを読む

**Files:**
- Modify: `Sources/Hako/ColimaService.swift`（`ColimaProfile`・`ColimaSnapshot`・`parseProfiles`・`fetchSnapshot`・`anonymize`）
- Test: `Tests/HakoTests/ColimaProfileTests.swift`

**Interfaces:**
- Produces:
  - `ColimaProfile` に `var cpus: Int? = nil`、`var memoryGiB: Int? = nil`、`var diskGiB: Int? = nil`
  - `ColimaProfile.resources: ProfileResources?`（3つ揃っているときだけ非 nil。`ProfileResources` は Task 2 で定義するので、このタスクで `ProfileCommands.swift` に構造体だけ先に作る: `struct ProfileResources: Equatable { var cpus: Int; var memoryGiB: Int; var diskGiB: Int; static let colimaDefault = ProfileResources(cpus: 2, memoryGiB: 2, diskGiB: 100) }`）
  - `ColimaSnapshot.allProfileNames: [String] = []`（ランタイムで絞る前の、`colima ls` の全プロファイル名）
  - `ColimaService.parseAllProfileNames(_ json: String) -> [String]`

- [ ] **Step 1: 失敗するテストを書く**

```swift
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
```

既存の `testParseProfiles` の期待値は、値の無い行なので `ColimaProfile(name:running:)` のままで通ること。`testAnonymizeReplacesProfileNames` に「割り当ては置き換えずに残る」アサーションを1行足す。

- [ ] **Step 2: 失敗を確かめる**

Run: `swift test --filter ColimaProfileTests`
Expected: FAIL（`resources` / `parseAllProfileNames` が無い）

- [ ] **Step 3: 実装する**

メモリ・ディスクはバイトを `1 << 30` で割り、四捨五入して整数 GB にする。`fetchSnapshot` で `allProfileNames` を埋める（停止中のスナップショットにも入れる）。`anonymize` は `allProfileNames` も `profileMapping` で置き換え、割り当てはそのまま渡す。

- [ ] **Step 4: 通ることを確かめる**

Run: `swift test --filter ColimaProfileTests`
Expected: PASS

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/ColimaService.swift Sources/Hako/ProfileCommands.swift Tests/HakoTests/ColimaProfileTests.swift
git commit -m "プロファイルごとの CPU・メモリ・ディスクを読む"
```

---

### Task 2: 実行するコマンドを組み立てる

**Files:**
- Modify: `Sources/Hako/ProfileCommands.swift`
- Test: `Tests/HakoTests/ProfileCommandsTests.swift`（新規）

**Interfaces:**
- Consumes: `ColimaProfile`、`ColimaSnapshot`、`ProfileResources`（Task 1）
- Produces（すべて `enum ProfileCommands` の static）:
  - `isValidName(_ name: String) -> Bool` — `^[A-Za-z0-9][A-Za-z0-9_.-]*$` に一致するもの
  - `create(name: String, resources: ProfileResources) -> [[String]]`
  - `update(_ profile: ColimaProfile, to resources: ProfileResources, isTarget: Bool) -> [[String]]`
  - `delete(_ profile: ColimaProfile, deleteData: Bool, in snapshot: ColimaSnapshot) -> [[String]]`
  - `failureNote(commands: [[String]], failedIndex: Int) -> String?`

- [ ] **Step 1: 失敗するテストを書く**

```swift
private let res = ProfileResources(cpus: 4, memoryGiB: 8, diskGiB: 120)
private func flags(_ r: ProfileResources) -> [String] { ["--cpu", "\(r.cpus)", "--memory", "\(r.memoryGiB)", "--disk", "\(r.diskGiB)"] }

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

func testUpdateNonTargetDoesNotActivate() {
    let running = ColimaProfile(name: "work", running: true)
    XCTAssertEqual(ProfileCommands.update(running, to: res, isTarget: false).last,
                   ["colima", "start", "--profile", "work"] + flags(res) + ["--activate=false"])
    let stopped = ColimaProfile(name: "work", running: false)
    XCTAssertEqual(ProfileCommands.update(stopped, to: res, isTarget: false),
                   [["colima", "start", "--profile", "work"] + flags(res) + ["--activate=false"]])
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
```

- [ ] **Step 2: 失敗を確かめる**

Run: `swift test --filter ProfileCommandsTests`
Expected: FAIL（`ProfileCommands` が無い）

- [ ] **Step 3: 実装する**

削除後の切り替え先は `snapshot.profiles` の並び順で、消すもの以外の最初の実行中プロファイル。`failureNote` は、`failedIndex > 0` かつ直前までに `colima stop --profile X` が成功しているとき、その X を使って文言を返す。

- [ ] **Step 4: 通ることを確かめる**

Run: `swift test --filter ProfileCommandsTests`
Expected: PASS

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/ProfileCommands.swift Tests/HakoTests/ProfileCommandsTests.swift
git commit -m "プロファイルの作成・変更・削除のコマンドを組み立てる"
```

---

### Task 3: 複数のコマンドを順に実行する

**Files:**
- Modify: `Sources/Hako/StatusStore.swift`（`run(message:arguments:)` の周り）
- Test: `Tests/HakoTests/StatusStoreTests.swift`

**Interfaces:**
- Produces:
  - `struct StatusStore.SequenceResult { let result: Shell.Result; let failedIndex: Int? }`（`result` は最後に実行したコマンドの結果）
  - `@discardableResult func run(message: String, commands: [[String]]) async -> SequenceResult?` — 失敗（status != 0）したところで止める。busy なら nil。終わったら今までどおり1回だけ `refresh()`
  - 既存の `run(message:arguments:)` は `run(message:commands: [arguments])?.result` を返すだけにする

- [ ] **Step 1: 失敗するテストを書く**

`testRunCommandsStopsAtFirstFailure`: backend の `run` が `["colima", "stop", …]` に 0、`["colima", "start", …]` に 1 を返し、3つ目の `["docker", …]` を渡す。`failedIndex == 1`、記録されたコマンドが2件、`isBusy == false` を確かめる。
`testRunCommandsAllSucceed`: 2件とも 0 で `failedIndex == nil`。

- [ ] **Step 2: 失敗を確かめる**

Run: `swift test --filter StatusStoreTests`
Expected: FAIL（`run(message:commands:)` が無い）

- [ ] **Step 3: 実装する**

- [ ] **Step 4: 通ることを確かめる**

Run: `swift test --filter "StatusStoreTests|CommandCenterTests"`
Expected: PASS（既存の run を使うテストも通る）

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/StatusStore.swift Tests/HakoTests/StatusStoreTests.swift
git commit -m "複数のコマンドを順に実行し、失敗したところで止める"
```

---

### Task 4: CommandCenter に作成・変更・削除を足す

**Files:**
- Modify: `Sources/Hako/CommandCenter.swift`、`Sources/Hako/MainWindow.swift:5-12`（`MainWindowAction`）
- Test: `Tests/HakoTests/CommandCenterTests.swift`

**Interfaces:**
- Consumes: `ProfileCommands`（Task 2）、`StatusStore.run(message:commands:)`（Task 3）
- Produces:
  - `var openProfiles: () -> Void = {}`（`openCleanup` と同じく AppDelegate が差し込む）
  - `MainWindowAction.manageProfiles` → `perform` で `openProfiles()`
  - `@discardableResult func createProfile(name: String, resources: ProfileResources) -> Bool`
  - `@discardableResult func updateProfile(_ name: String, to resources: ProfileResources) -> Bool`
  - `@discardableResult func deleteProfile(_ name: String, deleteData: Bool) -> Bool`
  - いずれも確認ダイアログは出さない（ウィンドウ側の役目）。busy・該当なし・default の削除・無効な名前・既存名（`allProfileNames`）なら何もせず false

- [ ] **Step 1: 失敗するテストを書く**

既存の `makeCenter` を使う。
- `testCreateProfileRunsColimaStart`: `createProfile(name: "new", resources: .colimaDefault)` → 最後のコマンドが `ProfileCommands.create(...)` の1件目と等しい
- `testCreateProfileRejectsExistingOrInvalidName`: `"work"`・`"-x"` は false、コマンドが増えない
- `testUpdateNonTargetProfileUsesNoActivate`: `updateProfile("work", …)` の最後のコマンドが `--activate=false` で終わる
- `testDeleteDefaultIsRefused`: `deleteProfile("default", deleteData: true)` が false
- `testProfileOperationsDoNothingWhileBusy`: `testRestartColimaReportsWhenBusy` と同じ手順で busy にし、3つとも false

- [ ] **Step 2: 失敗を確かめる**

Run: `swift test --filter CommandCenterTests`
Expected: FAIL

- [ ] **Step 3: 実装する**

busy 中の文言: 「プロファイル X を作成中…」「プロファイル X を変更中…」「プロファイル X を削除中…」。失敗時は `showError(command: Shell.display(失敗したコマンド), detail: stderr + failureNote)`。

- [ ] **Step 4: 通ることを確かめる**

Run: `swift test --filter CommandCenterTests`
Expected: PASS

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/CommandCenter.swift Sources/Hako/MainWindow.swift Tests/HakoTests/CommandCenterTests.swift
git commit -m "プロファイルの作成・変更・削除を CommandCenter に足す"
```

---

### Task 5: プロファイル管理ウィンドウ

**Files:**
- Create: `Sources/Hako/ProfileWindow.swift`
- Test: `Tests/HakoTests/ProfileWindowTests.swift`（新規）

**Interfaces:**
- Consumes: `StatusStore`（読むだけ）、`CommandCenter` の3メソッド（Task 4）
- Produces:
  - `struct ProfileForm`（入力の検証。ビューから切り離してテストする）
    - `static func canCreate(name: String, resources: ProfileResources, existing: [String]) -> Bool`（有効な名前、既存名と重ならない、各値 ≥ 1）
    - `static func canUpdate(_ profile: ColimaProfile, to resources: ProfileResources) -> Bool`（`profile.resources` が非 nil、値が変わった、`diskGiB >=` 今の値、各値 ≥ 1）
    - `static func canDelete(_ profile: ColimaProfile) -> Bool`（default 以外）
  - `final class ProfileWindowController: NSWindowController, NSWindowDelegate` — `init(store: StatusStore, commands: CommandCenter)`、`func open()`

- [ ] **Step 1: 失敗するテストを書く**

```swift
func testCanCreate() {
    XCTAssertTrue(ProfileForm.canCreate(name: "new", resources: .colimaDefault, existing: ["default"]))
    XCTAssertFalse(ProfileForm.canCreate(name: "k8s", resources: .colimaDefault, existing: ["default", "k8s"]))
    XCTAssertFalse(ProfileForm.canCreate(name: "", resources: .colimaDefault, existing: []))
    XCTAssertFalse(ProfileForm.canCreate(name: "new", resources: ProfileResources(cpus: 0, memoryGiB: 2, diskGiB: 100), existing: []))
}

func testCanUpdate() {
    var p = ColimaProfile(name: "work", running: true)
    p.cpus = 2; p.memoryGiB = 4; p.diskGiB = 60
    XCTAssertFalse(ProfileForm.canUpdate(p, to: ProfileResources(cpus: 2, memoryGiB: 4, diskGiB: 60))) // 変わっていない
    XCTAssertTrue(ProfileForm.canUpdate(p, to: ProfileResources(cpus: 4, memoryGiB: 4, diskGiB: 60)))
    XCTAssertFalse(ProfileForm.canUpdate(p, to: ProfileResources(cpus: 2, memoryGiB: 4, diskGiB: 50)))  // 縮小
    XCTAssertFalse(ProfileForm.canUpdate(ColimaProfile(name: "x", running: false),
                                         to: ProfileResources(cpus: 4, memoryGiB: 4, diskGiB: 60)))   // 値が取れていない
}

func testCanDelete() {
    XCTAssertFalse(ProfileForm.canDelete(ColimaProfile(name: "default", running: false)))
    XCTAssertTrue(ProfileForm.canDelete(ColimaProfile(name: "work", running: true)))
}
```

- [ ] **Step 2: 失敗を確かめる**

Run: `swift test --filter ProfileWindowTests`
Expected: FAIL

- [ ] **Step 3: `ProfileForm` を実装し、テストを通す**

Run: `swift test --filter ProfileWindowTests`
Expected: PASS

- [ ] **Step 4: ウィンドウを実装する**

見た目・ウィンドウの作り（素材の背景、ボタンのスタイル、位置の保存 `HakoProfileWindow`、`windowShouldClose` で busy 中とシート表示中は閉じない）は `CleanupWindow.swift` に揃える。タイトルは「プロファイル管理」。
- 一覧: 行ごとに状態の丸・名前・「実行中／停止中」・「CPU N・メモリ NGB・ディスク NGB」（値が無ければ「割り当て不明」）・[変更]・[削除]。操作対象の行にチェック
- [変更] は `canUpdate` 用の値が無ければ無効（ツールチップ「割り当てを取得できませんでした」）。[削除] は default で無効（ツールチップ「default プロファイルは削除できません」）
- 新規作成シート: 名前・CPU・メモリ（GB）・ディスク（GB）のステッパー付き入力。説明文「作成すると起動し、操作対象がこのプロファイルに切り替わります」。[作成] は `canCreate(existing: snapshot.allProfileNames)`
- 変更シート: ディスクの下限を今の値にし、「ディスクは増やせますが、減らせません」。ボタン名は実行中なら「変更」、停止中なら「変更して起動」
- 実行中のプロファイルの変更は、シートを閉じたあと警告の NSAlert（シートモーダル）で「プロファイル X を再起動します」「動いているコンテナは止まります。」[再起動して変更]／[キャンセル] を出してから `updateProfile`
- 削除: 警告の NSAlert（シートモーダル）で「プロファイル X を削除しますか？」「元に戻せません。」、`accessoryView` に NSButton チェックボックス「イメージとボリュームも削除する」（初期値オン）。[削除]／[キャンセル]
- 処理中は全ボタンを無効にし、`store.busyMessage` を下部に表示

- [ ] **Step 5: ビルドとテスト**

Run: `swift build && swift test`
Expected: Build complete、全テスト PASS

- [ ] **Step 6: コミット**

```bash
git add Sources/Hako/ProfileWindow.swift Tests/HakoTests/ProfileWindowTests.swift
git commit -m "プロファイル管理ウィンドウを追加する"
```

---

### Task 6: 入口をつなぐ

**Files:**
- Modify: `Sources/Hako/StatusMenuController.swift:277-290`（`profileEntries`）と `@objc` 群、`Sources/Hako/MainWindowToolbar.swift:146-172`・`245-248`、`Sources/Hako/MainWindow.swift:161-180`（停止中画面）、`Sources/Hako/AppDelegate.swift`（`openProfiles` と `ProfileWindowController` の保持）
- Test: `Tests/HakoTests/StatusMenuProfileTests.swift`

**Interfaces:**
- Consumes: `CommandCenter.openProfiles`・`MainWindowAction.manageProfiles`（Task 4）、`ProfileWindowController`（Task 5）

- [ ] **Step 1: テストを書き換える**

- `testProfileEntriesHiddenForSingleProfile` → `testProfileEntriesShowOnlyManageForSingleProfile`: default だけのとき `[separator, "プロファイルを管理…"]` の2件。空のときも同じ
- `testProfileEntriesListProfilesWithCheckAndStatus`: 末尾に `"プロファイルを管理…"`（action 付き）が足されて5件。既存の index 0〜3 のアサーションはそのまま

- [ ] **Step 2: 失敗を確かめる**

Run: `swift test --filter StatusMenuProfileTests`
Expected: FAIL

- [ ] **Step 3: 実装する**

- メニュー: `profileEntries` を上のとおりに。項目は `commands.openProfiles()` を呼ぶ
- ツールバー: ポップアップ末尾に区切り線と「プロファイルを管理…」（`perform(.manageProfiles)`）。ポップアップの表示条件は変えない。処理中でも開けてよい（ウィンドウ側でボタンが無効になる）
- 停止中画面: プロファイル選択メニューの末尾に `Divider()` と「プロファイルを管理…」
- AppDelegate: `commands.openProfiles = { [weak self] in self?.openProfiles() }`。`openCleanup` と同じく、コントローラを1つ持って使い回す

- [ ] **Step 4: 通ることを確かめる**

Run: `swift test`
Expected: 全テスト PASS

- [ ] **Step 5: 実機で確かめる**

`swift run` で起動し、手元の colima で次を確かめる（default のデータは触らない）。
1. メニューの Colima サブメニューに「プロファイルを管理…」があり、ウィンドウが開く
2. 新規作成で `hako-test`（CPU 1・メモリ 1・ディスク 10）を作る → 起動し、操作対象が切り替わる。停止したあと `colima ls --json` に cpus / memory / disk が出るか記録する（Review Focus 1）
3. 操作対象を default に戻し、`hako-test` の CPU を 2 に変更する → `docker context show` が `colima` のまま
4. `hako-test` を「イメージとボリュームも削除する」オンで削除する → 一覧から消え、`~/.colima/_lima/_disks` に残っていない
5. default の削除ボタンが無効

- [ ] **Step 6: コミット**

```bash
git add Sources/Hako/StatusMenuController.swift Sources/Hako/MainWindowToolbar.swift Sources/Hako/MainWindow.swift Sources/Hako/AppDelegate.swift Tests/HakoTests/StatusMenuProfileTests.swift
git commit -m "メニューとメインウィンドウからプロファイル管理を開けるようにする"
```
