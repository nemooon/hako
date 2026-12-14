# イメージごとの便利機能の枠組み 実装計画

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** postgres / mysql / mariadb / redis / valkey のコンテナに、「〈アプリ名〉で開く」と「接続 URL をコピー」を、メニューとインスペクタから出す。その土台として、イメージごとの機能を足せる枠組みを作る。

**Architecture:** 環境変数を `docker inspect` で取り、`Container.environment` に入れる。`Integration` プロトコルに沿ったイメージごとの型が `IntegrationAction` を返し、`Integrations.actions(for:)` がそれを集める。メニュー（`StatusMenuController.integrationEntries`）とインスペクタ（「接続」欄）は、その結果を描くだけにする。

**Tech Stack:** Swift 5.9 / AppKit / SwiftUI / XCTest、`swift test --build-system native`

**Spec:** `docs/superpowers/specs/2026-12-14-integrations-design.md`

## Global Constraints

- 外部の依存は足さない。実行環境は macOS 14.4 以降
- 接続先ホストは `127.0.0.1`。ユーザー名・パスワード・DB 名は、RFC 3986 の unreserved（英数字と `-._~`）以外をすべてパーセントエンコードする
- パスワードを、メニューやインスペクタにそのまま表示しない。表示用の URL では、パスワードを `••••` に置き換える
- 文言:
  - 開く: 「\(アプリ名) で開く」
  - コピー: 「接続 URL をコピー」
  - インスペクタの欄の見出し: 「接続」
- 停止中のコンテナでは「開く」を無効にし、コピーは使えるままにする（今のポートの項目と同じ）
- 監視（watcher）、S3 互換、MongoDB、Elasticsearch、Redis のパスワード、非公式イメージは扱わない
- テストは `swift test --build-system native`。開始時点で 137 件がすべて通る

## Review Focus

1. **パスワードに `=` を含む**（`POSTGRES_PASSWORD=a=b`）: 最初の `=` で分けて、値は `a=b` になる。Task 1 でテストする
2. **パスワードが空文字**（`MYSQL_ALLOW_EMPTY_PASSWORD` を使い、`MYSQL_ROOT_PASSWORD=` とした場合）: パスワードなしの URL（`root@`）になり、`root:@` にはならない。Task 3 でテストする
3. **パスワードに日本語などの ASCII 以外の文字を含む**: UTF-8 でパーセントエンコードされる。Task 2 でテストする
4. **同じコンテナ側ポートが、2 つのホスト側ポートに公開されている**: 先頭のものを使う。Task 2 でテストする
5. **`MYSQL_USER` だけあって `MYSQL_PASSWORD` がない**: アプリ用ユーザーは作られないので、root で接続する。Task 3 でテストする

---

### Task 1: 環境変数を取得して Container に持たせる

**Files:**
- Modify: `Sources/Hako/ColimaService.swift`
  - `Container` に `environment` を足し、`==` にも含める
  - `fillInspectDetails` の書式と読み取り
  - `anonymize`
- Test: `Tests/HakoTests/ContainerTests.swift`、`Tests/HakoTests/ColimaProfileTests.swift`（anonymize）

**Interfaces:**
- Produces:
  - `Container.environment: [String: String]`（`var`、既定値 `[:]`。memberwise init の引数は `finishedAt` の後、`composeProject` の前）
  - `static func Container.parseEnvironment(_ entries: [String]) -> [String: String]`
  - `static func ColimaService.parseInspectLine(_ line: Substring) -> InspectLine?`
  - `struct InspectLine { let id: String; let startedAt: Date?; let finishedAt: Date?; let portBindingsJSON: Substring; let environment: [String: String] }`
  - inspect の書式は `{{.Id}}|{{.State.StartedAt}}|{{.State.FinishedAt}}|{{json .HostConfig.PortBindings}}|{{json .Config.Env}}`。`split(separator: "|", maxSplits: 4)` で 5 つに分ける

- [ ] **Step 1: 失敗するテストを書く**

```swift
// ContainerTests
func testParseEnvironmentSplitsAtFirstEquals() {
    XCTAssertEqual(Container.parseEnvironment(["POSTGRES_PASSWORD=a=b", "EMPTY=", "NOEQUALS", "PATH=/usr/bin"]),
                   ["POSTGRES_PASSWORD": "a=b", "EMPTY": "", "PATH": "/usr/bin"])
}

func testInspectLineReadsEnvironmentEvenWithPipe() {
    let line: Substring = #"abc123|2026-12-14T08:00:00.000000000Z|0001-01-01T00:00:00Z|{}|["A=1","B=x|y"]"#
    let parsed = ColimaService.parseInspectLine(line)
    XCTAssertEqual(parsed?.id, "abc123")
    XCTAssertEqual(parsed?.environment, ["A": "1", "B": "x|y"])
    XCTAssertNotNil(parsed?.startedAt)
}

// ColimaProfileTests（既存の anonymize テストの近く）
func testAnonymizeClearsEnvironment() {
    var db = Container(id: "db", name: "shop-db", image: "postgres", state: "running", status: "Up",
                       ports: [], composeProject: "shop", composeService: "db")
    db.environment = ["POSTGRES_PASSWORD": "secret"]
    let snapshot = ColimaSnapshot(profile: "default", running: true, vmInfo: nil, containers: [db], composeProjects: [])
    XCTAssertEqual(ColimaService.anonymize(snapshot).containers.first?.environment, [:])
}
```

- [ ] **Step 2: テストが失敗するのを確かめる**

Run: `swift test --build-system native --filter "ContainerTests|ColimaProfileTests"`
Expected: `parseEnvironment` / `parseInspectLine` / `environment` が見つからずビルドに失敗する

- [ ] **Step 3: 実装する**

- `fillInspectDetails` のループ本体は `parseInspectLine` を使う形に書き換える。日時は既存の `parseDockerDate` を使う
- 既存のポート補完（停止中でポートが空のときに `portBindingsJSON` から読む）はそのまま残す
- `environment = parsed.environment` を入れる。`Env` の JSON が読めない場合（`null` など）は `[:]` にする
- `anonymize` では `environment` を渡さない（既定値の `[:]` になる）

- [ ] **Step 4: テストが通るのを確かめる**

Run: `swift test --build-system native`
Expected: すべて PASS（140 件）

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/ColimaService.swift Tests/HakoTests/ContainerTests.swift Tests/HakoTests/ColimaProfileTests.swift
git commit -m "コンテナの環境変数を docker inspect で取得する"
```

---

### Task 2: 枠組みの型と共通の部品

**Files:**
- Create: `Sources/Hako/Integration.swift`
- Create: `Tests/HakoTests/IntegrationTests.swift`

**Interfaces:**
- Consumes: `Container.environment`、`Container.ports`（`PortMapping.container` はプロトコルなしの番号。例: `"5432"`）
- Produces:
  - `protocol Integration { func matches(_ container: Container) -> Bool; func actions(for container: Container) -> [IntegrationAction] }`
  - `enum IntegrationAction: Equatable`
    - `case openURL(URL, display: String, copyTitle: String)`: URL を開く。コピーするのは `url.absoluteString`、表示に使うのは `display`（パスワードを伏せたもの）
    - `case copy(title: String, text: String)`
  - `enum Integrations { static var all: [Integration]; static func actions(for container: Container) -> [IntegrationAction] }`。`all` は Task 3 で中身を入れる。この Task では空配列にしておく
  - `extension Container`
    - `var imageBaseName: String`: レジストリ・名前空間・タグ・ダイジェストを除いた名前
    - `func hostPort(forContainerPort port: String) -> String?`: 当てはまる先頭のものを返す
  - `struct ConnectionURL { static func make(scheme: String, user: String?, password: String?, host: String = "127.0.0.1", port: String, database: String?) -> (url: URL, display: String) }`
    - 空文字のユーザー・パスワード・DB 名は、ないものとして扱う
    - DB 名があれば `/db` を付ける
  - `enum OpeningApp { static func name(forOpening url: URL) -> String? }`
    - `NSWorkspace.shared.urlForApplication(toOpen:)` で調べ、`FileManager.default.displayName(atPath:)` から `.app` を除いた名前を返す
    - メニューとインスペクタには、`(URL) -> String?` として渡す

- [ ] **Step 1: 失敗するテストを書く**

```swift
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
```

- [ ] **Step 2: テストが失敗するのを確かめる**

Run: `swift test --build-system native --filter IntegrationTests`
Expected: 型が見つからずビルドに失敗する

- [ ] **Step 3: `Integration.swift` に、Interfaces の型と部品を実装する**

URL は文字列を組み立ててから `URL(string:)` で作る。エンコードは、Global Constraints の unreserved 集合で `addingPercentEncoding(withAllowedCharacters:)` を使う。

- [ ] **Step 4: テストが通るのを確かめる**

Run: `swift test --build-system native`
Expected: すべて PASS（145 件）

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/Integration.swift Tests/HakoTests/IntegrationTests.swift
git commit -m "イメージごとの便利機能の枠組みを足す"
```

---

### Task 3: RDB と Redis への対応

**Files:**
- Create: `Sources/Hako/DatabaseIntegrations.swift`
- Modify: `Sources/Hako/Integration.swift`（`Integrations.all` に登録）
- Test: `Tests/HakoTests/DatabaseIntegrationsTests.swift`

**Interfaces:**
- Consumes: `Integration`、`IntegrationAction.openURL`、`Container.imageBaseName`、`Container.hostPort(forContainerPort:)`、`ConnectionURL.make`
- Produces:
  - `struct PostgresIntegration: Integration`（`postgres`、5432、スキーム `postgres`）
  - `struct MySQLIntegration: Integration`（`init(flavor: Flavor)`、`enum Flavor { case mysql, mariadb }`。mysql は `mysql`、mariadb は `mariadb` イメージとスキーム。どちらも 3306）
  - `struct RedisIntegration: Integration`（`redis` または `valkey`、6379、スキーム `redis`）
  - `Integrations.all = [PostgresIntegration(), MySQLIntegration(flavor: .mysql), MySQLIntegration(flavor: .mariadb), RedisIntegration()]`
  - 返す操作は 1 つ: `.openURL(url, display: display, copyTitle: "接続 URL をコピー")`。標準ポートが公開されていなければ `[]`

接続情報の規則は spec の表のとおり。mysql と mariadb のキーの読み方は次のとおり。
- mariadb は、`MARIADB_X` を読み、なければ `MYSQL_X` を読む（X = `USER` / `PASSWORD` / `ROOT_PASSWORD` / `DATABASE`）
- mysql は `MYSQL_X` だけを読む
- アプリ用ユーザーは、USER と PASSWORD の両方が空でないときだけ使う。そうでなければ root と ROOT_PASSWORD を使う

- [ ] **Step 1: 失敗するテストを書く**

```swift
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

    func testNoActionsWithoutStandardPortOrForOtherImages() {
        XCTAssertEqual(Integrations.actions(for: container("postgres", port: PortMapping(host: "8080", container: "80"), env: [:])), [])
        XCTAssertEqual(Integrations.actions(for: container("prometheuscommunity/postgres-exporter",
                                                           port: PortMapping(host: "15432", container: "5432"), env: [:])), [])
        XCTAssertEqual(Integrations.actions(for: container("nginx", port: PortMapping(host: "8080", container: "80"), env: [:])), [])
    }
}
```

- [ ] **Step 2: テストが失敗するのを確かめる**

Run: `swift test --build-system native --filter DatabaseIntegrationsTests`
Expected: `Integrations.all` が空、または型がないため FAIL かビルド失敗

- [ ] **Step 3: `DatabaseIntegrations.swift` を実装し、`Integrations.all` に登録する**

- [ ] **Step 4: テストが通るのを確かめる**

Run: `swift test --build-system native`
Expected: すべて PASS（153 件）

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/DatabaseIntegrations.swift Sources/Hako/Integration.swift Tests/HakoTests/DatabaseIntegrationsTests.swift
git commit -m "PostgreSQL・MySQL・MariaDB・Redis の接続 URL を出す"
```

---

### Task 4: メニューに出す

**Files:**
- Modify: `Sources/Hako/StatusMenuController.swift`（`containerActionChildren` から呼ぶ）
- Test: `Tests/HakoTests/StatusMenuProfileTests.swift`

**Interfaces:**
- Consumes: `Integrations.actions(for:)`、`IntegrationAction`、`OpeningApp.name(forOpening:)`
- Produces: `static func StatusMenuController.integrationEntries(for container: Container, appName: (URL) -> String?) -> [MenuEntry]`
  - `.openURL(url, _, copyTitle)` で `appName(url)` がある場合
    - `MenuEntry.action("\(name) で開く", #selector(openURL(_:)), icon: "cylinder.split.1x2", enabled: container.isRunning, represented: url)`
    - その直後に `copyTitle` のコピー項目を置く（`#selector(copyText(_:))`、represented は `url.absoluteString`、`isAlternate = true`、`modifiers = .option`）
  - `appName(url)` が nil の場合は、コピー項目だけを置く（`isAlternate = false`）
  - `.copy(title, text)` はコピー項目にする
  - 区切り線は含めない。`containerActionChildren` では、公開ポートのブロックの直後、結果が空でなければ並べ、その後に `.separator` を足す

- [ ] **Step 1: 失敗するテストを書く**

```swift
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
```

- [ ] **Step 2: テストが失敗するのを確かめる**

Run: `swift test --build-system native --filter StatusMenuProfileTests`
Expected: `integrationEntries` が見つからずビルドに失敗する

- [ ] **Step 3: `integrationEntries` を実装し、`containerActionChildren` から `appName: OpeningApp.name(forOpening:)` で呼ぶ**

- [ ] **Step 4: テストが通るのを確かめる**

Run: `swift test --build-system native`
Expected: すべて PASS（156 件）

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/StatusMenuController.swift Tests/HakoTests/StatusMenuProfileTests.swift
git commit -m "メニューに DB クライアントで開く操作と接続 URL のコピーを出す"
```

---

### Task 5: インスペクタの「接続」欄と README

**Files:**
- Modify: `Sources/Hako/MainWindow.swift`（`ContainerDetailView` の「公開ポート」Section の後）
- Modify: `README.md`（「操作」の欄）

**Interfaces:**
- Consumes: `Integrations.actions(for:)`、`IntegrationAction`、`OpeningApp.name(forOpening:)`

- [ ] **Step 1: 「接続」欄を足す**

`Integrations.actions(for: container)` が空でないときだけ、`Section("接続")` を出す。`.openURL` の各行の中身は次のとおり。
- `display` を `Text`（`.textSelection(.enabled)`、1 行で中央を省略）で出す
- アプリ名があれば、`Button("\(name) で開く")` で `NSWorkspace.shared.open(url)` を呼ぶ。停止中は無効にする
- コピーボタンは、今の「公開ポート」欄の「URL をコピー」と同じ見た目（アイコンのみ、borderless、`.help(copyTitle)`）にする。コピーするのは `url.absoluteString`

`.copy` は、タイトルとコピーボタンの行にする。

- [ ] **Step 2: README の「操作」の欄に追記する**

「公開ポートをブラウザで開く」の行の下に、次を足す。

```markdown
- データベースのコンテナを TablePlus などで開く / 接続 URL をコピー(⌥)
  - 対応イメージ: postgres / mysql / mariadb / redis / valkey(公式イメージの環境変数から接続情報を組み立てる)
  - パスワードは画面に表示しない。環境変数から分からない場合(`*_FILE` など)は URL に含めない
```

- [ ] **Step 3: テストとビルドを確かめる**

Run: `swift test --build-system native`
Expected: すべて PASS（156 件）

Run: `./scripts/bundle.sh`
Expected: `Created: dist/Hako.app`

- [ ] **Step 4: 手動で確かめる（ユーザーに依頼）**

試験用のコンテナを使う: `postgres:16-alpine`（`-e POSTGRES_PASSWORD='p@ss:w/rd' -p 15432:5432`）と `redis:7-alpine`（`-p 16379:6379`）。
- メニュー: サブメニューに「TablePlus で開く」が出る。⌥ で「接続 URL をコピー」に変わる
- クリックすると TablePlus が開き、パスワードの入力なしで接続できる
- インスペクタ: 「接続」欄に、パスワードを伏せた URL と、開くボタン・コピーボタンが出る
- 停止すると、「開く」が無効になる

- [ ] **Step 5: コミット**

```bash
git add Sources/Hako/MainWindow.swift README.md
git commit -m "インスペクタに接続欄を足し、README に追記する"
```
