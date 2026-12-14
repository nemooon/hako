# 通知を UserNotifications で出す 実装計画

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `.app` で起動しているときは UserNotifications で通知を出し、クリックでそのコンテナのログウィンドウを開く。

**Architecture:** 通知を `HakoNotification`（タイトル・本文・行き先）という値にし、`StatusStore.Backend.notify` で受け渡す。どの出し方にするかは純粋関数 `NotificationDelivery.choose` で決め、実際に出すのは `UserNotifier`（UNUserNotificationCenter の delegate を兼ねる）が担う。クリックされた行き先は `AppDelegate` で `CommandCenter.perform(.container(id, .logs))` に渡す。

**Tech Stack:** Swift 5.9 / AppKit / UserNotifications / XCTest、`swift test --build-system native`

**Spec:** `docs/superpowers/specs/2026-12-14-user-notifications-design.md`

## Global Constraints

- 実行環境は macOS 14.4 以降（`Package.swift` の `.macOS("14.4")`）。外部の依存は足さない
- `.app` かどうかの判定は `Bundle.main.bundleURL.pathExtension == "app"`
- 本人が断った（`denied`）ときは通知を出さず、osascript に切り替えない
- 許可を確かめた結果がエラーだったとき、または `.app` でないときは、osascript（今の `StatusStore.postNotification`）で出す
- 許可を求めるのはアラートのみ（`[.alert]`）。音は鳴らさない
- `willPresent` では `[.banner, .list]` を返す
- delegate は `applicationWillFinishLaunching` で設定する
- 通知の文言（「コンテナが停止しました」「コンテナが unhealthy です」、本文「shop の web」形式）は変えない
- テストは `swift test --build-system native`。開始時点で 129 件がすべて通る

## Review Focus

1. **通知をクリックした時点で、そのコンテナが消えている**（`docker rm` 済みなど）: 何も起きないのが期待どおり。Task 3 で `CommandCenter` のテストを足して固定する
2. **Hako が終了しているときに通知をクリックして起動した**: 起動後にログウィンドウが開く。delegate を `applicationWillFinishLaunching` で設定することで満たす。単体テストはできないので、Task 3 の手動確認で見る
3. **許可ダイアログに答える前に通知が起きた**（`notDetermined`）: 通知を出さない（osascript にも切り替えない）。Task 2 のテストで固定する
4. **`swift run` で起動した**: 今と同じく osascript で出る。Task 2 のテストで固定する
5. **`userInfo` の値が壊れている、または知らない形式**（将来の版が出した通知を古い版がクリックした場合など）: 何も起きない。Task 1 のテストで固定する

---

### Task 1: 通知を「タイトル・本文・行き先」の値にする

**Files:**
- Create: `Sources/Hako/HakoNotification.swift`
- Modify: `Sources/Hako/StatusStore.swift`（`Backend.notify` の型、`Backend.real`、`apply(_:)`、`notifications(from:to:)`）
- Test: `Tests/HakoTests/StatusStoreTests.swift`（`FakeColima.notifications` の型と既存の assert）、`Tests/HakoTests/CommandCenterTests.swift`（`notify: { _, _ in }` 4 か所を `notify: { _ in }` に）

**Interfaces:**
- Produces:
  - `enum NotificationTarget: Equatable { case containerLogs(containerID: String) }`
    - `var userInfoValue: String`
    - `init?(userInfoValue: String)`
    - `static let userInfoKey = "target"`
  - `struct HakoNotification: Equatable { let title: String; let body: String; let target: NotificationTarget? }`
  - `StatusStore.Backend.notify: @MainActor (HakoNotification) -> Void`
  - `static func StatusStore.notifications(from: ColimaSnapshot, to: ColimaSnapshot) -> [HakoNotification]`
  - `StatusStore.postNotification(title:body:)` は残す（Task 3 で osascript の出し方として使う）

- [ ] **Step 1: 失敗するテストを書く**

`Tests/HakoTests/StatusStoreTests.swift` に追加する。`FakeColima.notifications` は `[HakoNotification]` に変え、既存の `.map(\.0)` は `.map(\.title)`、`.first?.1` は `.first?.body`、`.first?.0` は `.first?.title` に直す。

```swift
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
```

- [ ] **Step 2: テストが失敗するのを確かめる**

Run: `swift test --build-system native --filter StatusStoreTests`
Expected: `HakoNotification` / `NotificationTarget` が見つからずビルドに失敗する

- [ ] **Step 3: `HakoNotification.swift` を作り、`StatusStore` を書き換える**

`userInfoValue` の形式は `"logs:<コンテナ ID>"`。`init?` は接頭辞が `logs:` で、ID が空でないときだけ成功する。`notifications(from:to:)` は今の条件のまま、`target: .containerLogs(containerID: container.id)` を付けて返す。`Backend.real` の `notify` は、この時点では `{ StatusStore.postNotification(title: $0.title, body: $0.body) }` にしておく（Task 3 で差し替える）。

- [ ] **Step 4: テストが通るのを確かめる**

Run: `swift test --build-system native`
Expected: すべて PASS（132 件）

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/HakoNotification.swift Sources/Hako/StatusStore.swift Tests/HakoTests/StatusStoreTests.swift Tests/HakoTests/CommandCenterTests.swift
git commit -m "通知に行き先を持たせる"
```

---

### Task 2: 出し方を決める純粋関数

**Files:**
- Modify: `Sources/Hako/HakoNotification.swift`
- Create: `Tests/HakoTests/NotificationDeliveryTests.swift`

**Interfaces:**
- Produces:
  - `enum NotificationAuthorization: Equatable { case notDetermined, authorized, denied, unavailable }`（`unavailable` は、許可を確かめた結果がエラーだった場合）
  - `enum NotificationDelivery: Equatable { case userNotifications, osascript, none }`
    - `static func choose(isBundled: Bool, authorization: NotificationAuthorization) -> NotificationDelivery`

- [ ] **Step 1: 失敗するテストを書く**

```swift
import XCTest
@testable import Hako

final class NotificationDeliveryTests: XCTestCase {
    func testUnbundledAlwaysUsesOsascript() {
        for auth: NotificationAuthorization in [.notDetermined, .authorized, .denied, .unavailable] {
            XCTAssertEqual(NotificationDelivery.choose(isBundled: false, authorization: auth), .osascript)
        }
    }

    func testBundledFollowsAuthorization() {
        XCTAssertEqual(NotificationDelivery.choose(isBundled: true, authorization: .authorized), .userNotifications)
        XCTAssertEqual(NotificationDelivery.choose(isBundled: true, authorization: .denied), .none)
        XCTAssertEqual(NotificationDelivery.choose(isBundled: true, authorization: .notDetermined), .none)
        XCTAssertEqual(NotificationDelivery.choose(isBundled: true, authorization: .unavailable), .osascript)
    }
}
```

- [ ] **Step 2: テストが失敗するのを確かめる**

Run: `swift test --build-system native --filter NotificationDeliveryTests`
Expected: 型が見つからずビルドに失敗する

- [ ] **Step 3: `NotificationAuthorization` と `NotificationDelivery.choose` を `HakoNotification.swift` に実装する**

- [ ] **Step 4: テストが通るのを確かめる**

Run: `swift test --build-system native`
Expected: すべて PASS（134 件）

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/HakoNotification.swift Tests/HakoTests/NotificationDeliveryTests.swift
git commit -m "通知の出し方を起動のしかたと許可の状態で決める"
```

---

### Task 3: UserNotifier を作り、クリックでログを開く

**Files:**
- Create: `Sources/Hako/UserNotifier.swift`
- Modify: `Sources/Hako/StatusStore.swift`（`Backend.real` の `notify`）
- Modify: `Sources/Hako/AppDelegate.swift`（`applicationWillFinishLaunching` を追加）
- Test: `Tests/HakoTests/CommandCenterTests.swift`

**Interfaces:**
- Consumes: `HakoNotification`、`NotificationTarget`（`userInfoKey` / `userInfoValue` / `init?(userInfoValue:)`）、`NotificationAuthorization`、`NotificationDelivery.choose`、`StatusStore.postNotification(title:body:)`
- Produces:
  - `@MainActor final class UserNotifier: NSObject, UNUserNotificationCenterDelegate`
    - `static let shared: UserNotifier`
    - `var onOpen: ((NotificationTarget) -> Void)?`
    - `func start()` — delegate を設定する。`.app` なら `requestAuthorization(options: [.alert])` を呼び、結果を `NotificationAuthorization` として覚える（成功して許可 → `.authorized`、成功して不許可 → `.denied`、エラー → `.unavailable`）
    - `func post(_ notification: HakoNotification)` — `NotificationDelivery.choose(isBundled:authorization:)` に従う。`.userNotifications` なら `UNNotificationRequest`（`trigger: nil`、`userInfo` に行き先）を追加する。`.osascript` なら `StatusStore.postNotification` を呼ぶ。`.none` なら何もしない
    - delegate の `willPresent` は `[.banner, .list]`。`didReceive` は `userInfo[NotificationTarget.userInfoKey]` を `NotificationTarget` に戻して `onOpen` を呼ぶ（delegate メソッドは nonisolated で受け、MainActor に移して呼ぶ）

- [ ] **Step 1: 消えたコンテナへのログ要求で何も開かないことのテストを書く**

`CommandCenterTests` に追加する。既存テストと同じ形で Backend を作る（`fetchSnapshot` は `containers: []` を返す）。

```swift
func testLogsForMissingContainerOpensNothing() async {
    // backend / store は既存テストと同じ形で作り、store.refresh() の後 snapshot が入るまで待つ
    let center = CommandCenter(store: store, editors: EditorPreferences(isInstalled: { _ in false }))
    var opened: [String] = []
    center.openLogs = { opened.append($0) }
    center.perform(.container("gone", .logs))
    XCTAssertEqual(opened, [])
}
```

- [ ] **Step 2: テストを実行する**

Run: `swift test --build-system native --filter CommandCenterTests`
Expected: PASS（今の `CommandCenter` で既に満たしている挙動を固定するテスト）

- [ ] **Step 3: `UserNotifier.swift` を実装し、つなぐ**

- `Backend.real` の `notify` を `{ UserNotifier.shared.post($0) }` にする
- `AppDelegate.applicationWillFinishLaunching(_:)` を追加する。その中で `UserNotifier.shared.onOpen` に「`.containerLogs(let id)` なら `commands.perform(.container(id, .logs))`」を設定し、`UserNotifier.shared.start()` を呼ぶ
- `StatusStore.postNotification` のコメントを「`.app` でないとき、または UserNotifications が使えないときの出し方」に直す

- [ ] **Step 4: テストとビルドを確かめる**

Run: `swift test --build-system native`
Expected: すべて PASS（135 件）

Run: `./scripts/bundle.sh`
Expected: `Created: dist/Hako.app`

- [ ] **Step 5: 手動で確かめる（ユーザーに依頼）**

`dist/Hako.app` を `/Applications` に置き換えて起動し、次を確かめる。
- 初回起動で、Hako の通知許可ダイアログが出る
- ポートを公開しているコンテナを `docker stop` 以外の方法で落とす（例: `docker kill <名前>`）と、Hako のアイコンで「コンテナが停止しました」が出る
- その通知をクリックすると、そのコンテナのログウィンドウが開く
- メインウィンドウを前面にした状態でも通知が出る
- Hako を終了した状態で、通知センターに残っている通知をクリックすると、Hako が起動してログウィンドウが開く

- [ ] **Step 6: コミット**

```bash
git add Sources/Hako/UserNotifier.swift Sources/Hako/StatusStore.swift Sources/Hako/AppDelegate.swift Tests/HakoTests/CommandCenterTests.swift
git commit -m ".app では UserNotifications で通知し、クリックでログを開く"
```

---

### Task 4: README を更新する

**Files:**
- Modify: `README.md`（「常駐まわり」の通知の項目）

- [ ] **Step 1: 通知の項目を書き換える**

今の 2 行（「ポート公開コンテナが勝手に停止 / unhealthy になったら macOS 通知」と、その下の括弧書き）は残し、その下に次の 2 行を足す。

```markdown
  - 通知をクリックすると、そのコンテナのログを開く(.app で起動しているとき)
  - 初回起動時に通知の許可を求める。オン・オフはシステム設定 › 通知 から
```

- [ ] **Step 2: コミット**

```bash
git add README.md
git commit -m "README に通知のクリックと許可について書く"
```
