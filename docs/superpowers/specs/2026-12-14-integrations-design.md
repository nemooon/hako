# イメージごとの便利機能の枠組み（#15）

## 目的
コンテナに付く機能は、今は全コンテナ共通で、`StatusMenuController.containerActionChildren` に直接書かれている。そのため、イメージに合わせた便利機能を足す場所がない。

特定のイメージに対する便利機能を、共通の層を通して足せる枠組みを作る。最初の対象は RDB と Redis で、TablePlus などのアプリで開く操作と、接続 URL のコピーを出す。

## 決めたこと（ユーザー）
- 対応はアプリに組み込む（Swift で書く）。設定ファイルで足す形は、決まった操作が増えてから検討する
- 作り方は「共通の型（プロトコル）で書き、メニューとインスペクタはその結果を描くだけ」にする
- 最初に作る範囲は、枠組みと、RDB・Redis への対応まで。監視（`watcher`）の仕組みは、実際に使う Mailpit（#14）で足す。S3 互換ストレージは対象外

## 調べたこと（2026-12-14）
- TablePlus は `CFBundleURLTypes` で、`mysql`、`mariadb`、`postgres`、`postgresql`、`redis`、`mongodb`、`elasticsearch` などのスキームを登録している。そのため、`postgres://…` を `NSWorkspace` で開けば TablePlus が起動する。アプリ専用の「アプリで開く」操作は要らない
- 公式イメージの環境変数（Docker Hub の各ページ）
  - postgres
    - `POSTGRES_PASSWORD` は必須（`POSTGRES_HOST_AUTH_METHOD=trust` のときを除く）
    - `POSTGRES_USER` の既定値は `postgres`
    - `POSTGRES_DB` の既定値は `POSTGRES_USER` の値
    - `_FILE` 版（例: `POSTGRES_PASSWORD_FILE`）もある
  - mysql
    - `MYSQL_ROOT_PASSWORD` は必須。代わりに `MYSQL_ALLOW_EMPTY_PASSWORD` か `MYSQL_RANDOM_ROOT_PASSWORD` でもよい
    - `MYSQL_USER` と `MYSQL_PASSWORD` を両方指定すると、そのユーザーが作られる
    - `MYSQL_DATABASE` も指定できる。`_FILE` 版もある
  - mariadb
    - `MARIADB_ROOT_PASSWORD`、`MARIADB_ALLOW_EMPTY_ROOT_PASSWORD`、`MARIADB_RANDOM_ROOT_PASSWORD`、`MARIADB_ROOT_PASSWORD_HASH` のどれか 1 つが必須
    - `MARIADB_USER`、`MARIADB_PASSWORD`、`MARIADB_DATABASE` も指定できる
    - `MYSQL_*` の名前がまだ使えるかは、ページに明記がない
  - redis
    - パスワードを設定する環境変数はない（設定ファイルかコマンドの引数で設定する）
- インスペクタは SwiftUI の `ContainerDetailView` で、「公開ポート」欄に「開く」と「URL をコピー」がある。メニューは、ポートごとに「開く」と、⌥ を押している間の「コピー」を出している

## 検討した作り方
| 案 | 内容 | トレードオフ | 結果 |
|---|---|---|---|
| 共通の型で書く | `Integration` プロトコルに沿ってイメージごとに書く。UI は `IntegrationAction` を描くだけ | 中身が変わる機能（Mailpit）も同じ形で足せる。決まった操作でも数行のコードは要る | **採用** |
| 定義の表で書く | イメージのパターン・ポート・環境変数名・URL のひな形を表データで並べる | 決まった操作は最短で書ける。監視を書けず、抜け道と仕組みが 2 つになる | 不採用 |
| UI に分岐を足す | `containerActionChildren` にイメージ名で分岐を足す | 早い。インスペクタにも同じ分岐が要り、枠組みにならない | 不採用 |

## やること

### 枠組み
- `Integration` プロトコル
  - コンテナがそのイメージかを見分ける
  - そのコンテナで出す操作（`IntegrationAction` の配列）を返す
  - 監視（`watcher`）は今回は持たない
- `IntegrationAction` は「URL を開く」と「文字列をコピー」の 2 種類にする
  - URL を開く操作には、コピーするときの文字列と項目名も持たせる。接続 URL は、開くのとコピーするのとが組になるため
- 登録済みの `Integration` の一覧を 1 か所に置き、コンテナに当てはまるものの操作を集める関数を用意する
- 項目名は描くときに決める
  - その URL を開くアプリを `NSWorkspace.shared.urlForApplication(toOpen:)` で調べ、あれば「〈アプリ名〉で開く」と出す
  - 開けるアプリがない場合は「開く」を出さず、コピーだけを出す
  - この判定はテストで差し替えられるようにする
- 各 `Integration` が短く書けるよう、共通の部品を用意する
  - イメージ名を見分ける部品: レジストリと名前空間、タグ、ダイジェストを除いた最後の名前で比べる。例: `docker.io/library/postgres:16-alpine` → `postgres`、`valkey/valkey:8` → `valkey`
  - コンテナ側のポート（例: `5432`）から、ホスト側の公開ポートを引く部品
  - 環境変数を読む部品

### 環境変数の取得
- 15 秒ごとの `docker inspect`（`ColimaService.fillInspectDetails`）の書式に、`{{json .Config.Env}}` を最後の項目として足す。コマンドは増やさない
  - 値に `|` が含まれても壊れないよう、最後の項目として分割する
- `Container` に `environment: [String: String]` を足す
  - `KEY=VALUE` は最初の `=` で分ける
  - `==` の比較にも含める
- スクリーンショット用の `ColimaService.anonymize` では、`environment` を空にする。その結果、デモ表示ではパスワードなしの URL になる

### 最初に対応するイメージ

**見分け方（2026-12-14 追記）**: イメージ名が一致するか、公式イメージが設定する環境変数があれば当てはまるとする。この環境変数は、元のイメージから引き継がれる。

- 目印にする環境変数
  - postgres: `PG_VERSION`
  - mysql: `MYSQL_VERSION`（`MARIADB_VERSION` があれば mysql とは見なさない）
  - mariadb: `MARIADB_VERSION`
  - redis: `REDIS_VERSION`
  - valkey: 環境変数は未確認なので、イメージ名だけで見分ける
- 手元のイメージ（postgres:16-alpine、pgvector/pgvector:pg18、mysql:8.4、mysql:8.0、mariadb:10.11、redis:7-alpine）で、環境変数を確かめた
- これで、compose の `build:` で作ったイメージ（例: `deep_politics-postgres`）も見分けられる。pgvector のような、公式イメージを元にした派生イメージも同じく見分けられる
- 手動確認で、`deep_politics-postgres` が認識されなかったことを受けて足した
接続先のホストは `127.0.0.1`、ポートはホスト側の公開ポートにする。そのイメージ標準のコンテナ側ポートが公開されていない場合は、操作を出さない。ユーザー名とパスワードは URL 用にパーセントエンコードする（`URLComponents` を使う）。

| イメージ | スキーム | コンテナ側ポート | ユーザー | パスワード | DB |
|---|---|---|---|---|---|
| `postgres` | `postgres` | 5432 | `POSTGRES_USER`、なければ `postgres` | `POSTGRES_PASSWORD`。なければ URL に入れない | `POSTGRES_DB`、なければユーザー名 |
| `mysql` | `mysql` | 3306 | `MYSQL_USER` と `MYSQL_PASSWORD` が両方あればそのユーザー、なければ `root` | アプリ用ユーザーなら `MYSQL_PASSWORD`、root なら `MYSQL_ROOT_PASSWORD`。なければ URL に入れない | `MYSQL_DATABASE`。なければ入れない |
| `mariadb` | `mariadb` | 3306 | mysql と同じ規則で、`MARIADB_*` を先に読み、なければ `MYSQL_*` を読む | 同上 | 同上 |
| `redis`、`valkey` | `redis` | 6379 | なし | なし | なし |

- `_FILE` 版（`POSTGRES_PASSWORD_FILE` など）や、パスワードがランダム生成の場合は、パスワードを Hako から知ることができない。この場合は URL にパスワードを入れず、接続するアプリ側で入力してもらう
- 出す操作は、どのイメージも同じ 2 つにする
  - 「〈アプリ名〉で開く」
  - 「接続 URL をコピー」

### UI
- **メニュー**: コンテナのサブメニューで、公開ポートの項目のすぐ下に出す。今のポートの項目と同じく、「〈アプリ名〉で開く」と、⌥ を押している間の「接続 URL をコピー」の組にする。開けるアプリがなければ「接続 URL をコピー」だけを出す。停止中のコンテナでは「開く」を無効にし、コピーは使えるままにする（ポートの項目と同じ）
- **インスペクタ**: 「公開ポート」の下に「接続」欄を足す。行ごとに次を出す
  - パスワードを `••••` に伏せた接続 URL
  - 開くボタン（アプリ名入り）
  - コピーボタン。コピーされるのは、パスワード入りの URL
- メニューにもインスペクタにも、パスワードをそのまま表示しない

### テスト
- 環境変数の読み取り
  - `KEY=VALUE` を分ける
  - 値に `=` を含む場合
  - `=` がない項目
- イメージ名を見分ける部品
  - タグ付き、レジストリ付き、名前空間付き（`valkey/valkey`）、ダイジェスト付き
  - 似た名前は当てはまらないこと（例: `postgres-exporter`、`mysql-router`）
- イメージごとの接続 URL
  - 既定値（postgres のユーザーと DB）
  - mysql のアプリ用ユーザーと root の切り替え
  - mariadb の `MARIADB_*` が `MYSQL_*` より優先されること
  - パスワードの記号（`@`、`:`、`/`、`%`）がパーセントエンコードされること
  - パスワードなし（`_FILE` やランダム生成）の場合
  - 標準ポートが公開されていない場合は、操作を出さないこと
- `docker inspect` の 1 行を読み取ると、環境変数が入ること。`Env` の値に `|` を含む場合も壊れないこと
- `anonymize` で環境変数が消えること
- メニューの組み立て
  - 開けるアプリがある場合: 「〈アプリ名〉で開く」と、⌥ の「接続 URL をコピー」が並ぶこと
  - 開けるアプリがない場合: コピーだけが出ること
  - 停止中は「開く」が無効になること

### README
- 「操作」の欄に、DB と Redis のコンテナについて次を書く
  - 「TablePlus などで開く」と「接続 URL をコピー」ができる
  - 対応しているイメージの一覧

## やらないこと
- 監視（`watcher`）の仕組み。#14 で足す
- S3 互換ストレージ、MongoDB、Elasticsearch などへの対応
- Redis のパスワード（コマンドの引数や設定ファイル）を読むこと
- 開くアプリを Hako の設定で選ぶこと（macOS の既定のアプリに従う）
- Bitnami などの非公式イメージ（環境変数の名前が違い、公式イメージの目印もない）

## 作る人に任せること
- 型や関数の名前、ファイルの分け方
- 「接続」欄とメニュー項目のアイコン（SF Symbols）
