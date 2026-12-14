# 通知を UserNotifications で出す（#13）

## 目的
今の通知は `osascript` の `display notification` で出している（`StatusStore.postNotification`）。このやり方には次の不便がある。

- 送り主が「スクリプトエディタ」になり、クリックするとスクリプトエディタが開く
- クリックしたときの動作を、Hako が受け取れない
- システム設定 › 通知 に Hako の項目ができない

`.app` で起動しているときは macOS 標準の UserNotifications で通知を出し、クリックに反応できるようにする。あとで Mailpit の新着通知（#14）が、この仕組みを使って通知からリンクを開く。

## 決めたこと（ユーザー）
- 通知の仕組みの入れ替えを、Mailpit（#14）とは別のイシューにして先に進める
- `.app` のときは UserNotifications、`swift run` のときは今の osascript を使う

## 試作で確かめたこと（2026-12-14）
試作したアプリは、アドホック署名（`codesign --sign -`）で、バンドル ID を `com.nemooon.hako.spike` にしたもの。

- `~/Applications` から起動すると許可ダイアログが出た。許可すると通知が出て、クリックが `userInfo` 付きで delegate に届いた
- 作り直して CDHash が変わっても、許可は残った（起動時点で `authorized`）
- 作業用フォルダ（`/private/tmp/…`）から起動すると、ダイアログは出なかった。`requestAuthorization` が `UNErrorDomain Code=1`「Notifications are not allowed for this application」ですぐ失敗した

## 検討した作り方
| 案 | 内容 | トレードオフ | 結果 |
|---|---|---|---|
| `.app` なら UserNotifications、それ以外は osascript | 起動のしかたで出し方を切り替える | 出し方が 2 通りになる。そのぶん `swift run` でも通知を確かめられる | **採用** |
| UserNotifications だけにする | osascript を消す | 仕組みは 1 つで済む。`swift run` では通知が一切出なくなる | 不採用 |
| `terminal-notifier` などの外部ツールを使う | クリックで URL を開ける | 依存が増える。クリックを Hako 自身では受け取れない | 不採用 |

## やること
- **通知の中身**: タイトルと本文に加えて「クリックしたら開くもの」（以下、行き先）を持たせる。`StatusStore.Backend.notify` もこれを受け取るように変える
  - 今の行き先は「そのコンテナのログウィンドウ」だけ。停止と unhealthy、どちらの通知も同じ行き先にする
  - 行き先は、通知の `userInfo` に文字列で入れて、クリックされたら読み戻す。コンテナはコンテナ ID で指す
- **出し方の切り替え**: `Bundle.main.bundleURL.pathExtension == "app"` で判定する（ログイン時起動の判定と同じやり方）
  - `.app` で、許可されている（`authorized` / `provisional`）: UserNotifications で出す
  - `.app` で、本人が断った（`denied`）: 通知を出さない。osascript に切り替えて出すことはしない
  - `.app` だが、許可の確認がエラーで返った（置き場所のせいで使えない場合など）: osascript で出す
  - `.app` でない: osascript で出す（今と同じ）
- **許可ダイアログ**: Hako の起動時に `requestAuthorization`（アラートのみ。今と同じく音は鳴らさない）を呼ぶ。コンテナが落ちた瞬間に、初めてダイアログが出るのを避けるため
- **delegate**: `applicationWillFinishLaunching` で `UNUserNotificationCenter.current().delegate` を設定する。Hako が終了しているときに通知をクリックして起動された場合も、クリックを受け取るため
  - `willPresent`: `[.banner, .list]` を返す。メインウィンドウを開いていて Hako が前面にあるときも、通知を出すため
  - `didReceive`: 行き先を読み、`CommandCenter` に `.container(id, .logs)` を渡す。コンテナがもう一覧にない場合は何もしない
- **テスト**:
  - `StatusStore.notifications(from:to:)` が、正しい行き先を返すこと
  - 行き先を `userInfo` の文字列にして読み戻すと、元と同じになること
  - 出し方の切り替え（`.app` かどうか × 許可の状態 → UserNotifications / osascript / 出さない）を、純粋な関数として確かめる
  - UserNotifications の呼び出しそのものは、単体テストの対象にしない
- **README**: 「常駐まわり」の通知の項目に、次の 2 つを書き足す
  - 通知をクリックするとログを開く
  - 初回起動時に通知の許可を求める

## やらないこと
- 通知のボタン（アクション）。仕組みは #14 で足す
- Mailpit の新着通知（#14）
- 通知の種類の追加や、通知する条件の変更
- 通知のオン・オフを Hako 側に設けること（システム設定 › 通知 で行う）

## 作る人に任せること
- 型や関数の名前、ファイルの分け方
- 行き先の文字列の形式
