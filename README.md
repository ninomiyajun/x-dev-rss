# x-dev-rss

`config/accounts.json` に書いた X のアカウントのポストを取得し、まだ通知していない通常のポストを Slack の Incoming Webhook へ通知する
コマンドラインのアプリです。1 回動いて終わります。Mac の launchd から毎日決まった時刻に起動できます（下の「毎日の自動の実行」）。

```
npm ci
npm run check
```

## 使い方

1. 手元の Claude Code（`claude` コマンド。既定のパスは `/opt/homebrew/bin/claude`）を、所有者の契約でログインした状態にします。
   ポストの本文の翻訳に使うもので、通常の実行はポストごとに `claude` を呼び、契約の使用量を使います。
   上限を超えた分を追加で支払う設定（extra usage）は有効にしません。
2. `~/.config/x-dev-rss/secrets.env`（権限 600。所有者以外にも読める権限だと止まります）に、次の 4 つの変数を `KEY=VALUE` の形で書きます。値はリポジトリに書きません。
   - `X_USERNAME`: 取得用の X のアカウントのユーザー名
   - `X_AUTH_TOKEN`、`X_CT0`: 取得用の X のアカウントの Cookie（`auth_token` と `ct0`）
   - `SLACK_WEBHOOK_URL`: Slack の Incoming Webhook の URL（`https://hooks.slack.com/` で始まるもの）
3. 対象のアカウントの名前を `config/accounts.json` の `accounts` に並べて書きます（形は `{"accounts": ["AnthropicAI", "OpenAI"]}`。
   書いた順に取得します）。リポジトリの設定には、所有者が通知の対象にしているアカウントが入っています。
4. `node src/index.ts` を実行します。

```
node src/index.ts [--config <パス>] [--state-dir <パス>] [--secrets <パス>] [--claude <絶対パス>] [--dry-run [--show-text]]
node src/index.ts --try-translate [--claude <絶対パス>] < 本文のファイル
```

- 通知済みの記録は `$XDG_STATE_HOME/x-dev-rss/notified.json`（環境変数が無いか、絶対パスでなければ `~/.local/state/x-dev-rss/notified.json`）に置きます。
  `--state-dir` で置き場を替えられます。
- 2 つ目からのアカウントの取得の前には、前のアカウントの取得の終わりから 10 秒たつまで待ちます（X への要求が短い間に集中しないようにするため）。
  このため、1 回の実行は最大で 10 秒 ×（アカウントの数 − 1）だけ延びます。`--dry-run` でも同じだけ待ちます。
- `--dry-run` は、X から取得した結果を表示するだけで、Slack へ投稿せず、記録も読み書きしません。取得のやり直しはしません。
  取得の失敗が「対象のアカウントが見つからないか、凍結か非公開です」のほかの種類（ログインの拒否、要求の制限、通信の失敗など）なら、
  X への要求を続けないよう、残りのアカウントを取得せずに止め、止めたことと取得しなかったアカウントの名前を示す 1 行を出して
  終了コード 1 で終わります（失敗したのが最後のアカウントなら、この 1 行は出ません）。
- `--show-text` は `--dry-run` と一緒のときだけ使え、各ポストの行の次に、本文を 1 行の JSON の文字列の形で表示します。
- `--claude` は `claude` コマンドの絶対パスです（相対パスは使い方の 1 行を出して終了コード 2）。
- 通知するポストの本文は、日本語に訳して「（機械翻訳）」の印を付けて投稿します。日本語のポストと、訳す文の無いポストは、
  訳さずに原文のまま投稿します（印なし）。翻訳に失敗したポストは、原文のまま「（翻訳に失敗したため原文のまま）」の印を付けて
  投稿し、実行の出力に失敗した件数の行を出します。翻訳の失敗で終了コードは変わらず、通知も止まりません。
- `--try-translate` は、標準入力の本文（100,000 文字まで）だけを訳して表示します。X・Slack・秘匿値・通知済みの記録は使いません。
  1 行目に「訳した」「訳さなかった」「翻訳に失敗した」のどれかが出て、続けて本文、印、所要時間の行が出ます（終了コード 0）。
- 通知するのは通常のポストだけです（返信・リポスト・引用は通知せず、通知済みとして記録します）。1 回に候補にするのは、
  アカウントあたり新しいほうから 20 件の通常のポストです。記録がまだ無いアカウントでは、最も新しい 1 件だけを通知します。

## 毎日の自動の実行

所有者の Mac の launchd（ログインした利用者の LaunchAgent）が、毎日決まった時刻にアプリを 1 回起動します。リポジトリは `~/Documents` などの
macOS が保護する置き場の外（例: `~/src/x-dev-rss`）に置きます（launchd から起動した `/bin/bash` が保護された置き場を読めないため。`~/Documents`・`~/Desktop`・`~/Downloads` の下からの登録は、理由を出して断ります）。
先に `npm ci` を実行し、上の「使い方」の 1〜3 を済ませておきます。

```
bash scripts/launchd/daily.sh register [HH:MM] [--state-dir <絶対パス>]   # 登録（時刻の既定は 08:00。もう一度打つと置き換わる）
bash scripts/launchd/daily.sh try [--no-wait]                             # いますぐ 1 回、自動の実行と同じ仕組みで実行する
bash scripts/launchd/daily.sh unregister                                  # 解除（記録は消さない）
```

- 登録は、そのときのシェルで見つかる `node`（版 26 以上）と `claude` の絶対パス（`claude` が見つからなければ `/opt/homebrew/bin/claude`）と、通知済みの記録の置き場を plist
  （`~/Library/LaunchAgents/local.x-dev-rss.daily.plist`）に書きます。リポジトリを動かしたときや、`node`・`claude` の置き場が変わったときは、登録し直します。
- 登録の直後には実行しません。起動の時刻に Mac がスリープしていたときは、復帰したときに 1 回だけ実行します。電源オフ中とログアウト中は実行しません。
- 登録すると、macOS が「バックグラウンド項目が追加されました」の通知を出すことがあります。「システム設定」の「一般」の「ログイン項目と機能拡張」で、
  バックグラウンドでの実行を許可したままにします。
- 実行の記録は `~/Library/Logs/x-dev-rss/run.log` に書き足され、消えません。1 回の実行は `=== 開始 <日時> 実行 <識別子> ===` の行、アプリの出力、
  `=== 終了 <日時> 終了コード <数> 実行 <識別子> ===` の行の順です。実行が失敗すると（0 以外の終了コードで終わると）、Mac の通知が 1 回出ます。Mac の通知が出た日と、Slack の通知が来なかった日は、この記録で原因を確かめます。終わりの行の無い開始の行は、
  実行が途中で止められたことを示します。終了コードが「不明」の終わりの行は、止められたアプリが時間内に終わらなかったか、アプリの終了コードを受け取れなかったことを示し、その旨の行が直前にあります。その日の開始の行が無ければ、その日は実行していません（電源オフ・ログアウトなど）。
- `try` は、実行が終わるまで待ってから、その実行の記録の行を出します。前から動いていた実行に合流したときは、その旨を出して終了コード 3 で終わります。

設計は [ARCHITECTURE.md](ARCHITECTURE.md)、仕様は [docs/product-specs/x-post-to-slack.md](docs/product-specs/x-post-to-slack.md) と
[docs/product-specs/x-post-japanese.md](docs/product-specs/x-post-japanese.md) と
[docs/product-specs/daily-auto-run.md](docs/product-specs/daily-auto-run.md) にあります。
