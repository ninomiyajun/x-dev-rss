# x-dev-rss の規約

ハーネスの版: 1

この行は、このプロジェクトにハーネス（規約と検査の一式）を導入済みであることを示す印である。
`scripts/harness/check-docs.sh` が、この版で必須のファイルが揃っているかを確かめる。印の書式（「ハーネスの版: 」に
整数を続けた 1 行）は、ハーネスの規約が定めたものに合わせている。必須のファイルが増えても版の数は上げず、設定のファイル
`scripts/harness/harness.conf` の今の版の `required.<版>=<パス>` の行を足す。外すときは、その行を `# 外した: <パス>（<理由>）` にする。
`scripts/harness/` の検査の本体（冒頭に `harness-copy` の行があるファイル）は規約の正本の写しなので、手で変えない。
このプロジェクトだけの検査は `scripts/harness/checks.d/` に足す（決まりは同じ置き場の `README.md`）。

## このプロジェクト

X の対象のアカウント（`config/accounts.json` に書いたもの）のポストを 1 日 1 回取得し、Slack の決まった 1 つのチャンネルへ通知するコマンドラインのアプリ。
サーバーではなく、1 回動いて終わる。使うのはリポジトリの所有者 1 人で、所有者の Mac で日次に自動で実行し
（launchd の LaunchAgent が毎日起動する。登録は `scripts/launchd/daily.sh register`。ADR 0005）、結果を Slack で読む。
リポジトリは GitHub で公開している。

## コードから推測できない決定

- X のポストの取得には `@the-convocation/twitter-scraper` の 0.22.3 を使い、取得用の X のアカウントの Cookie（`auth_token` と
  `ct0`）でログインする。この版は、リポジトリの外での試験でポストを取得できた版で、版を固定して依存に入れた。X の公式 API は使わない。
- Slack への投稿は、Incoming Webhook の URL へ送る。
- 秘匿値は、リポジトリの外の `~/.config/x-dev-rss/secrets.env`（権限 600）に置く。変数は `X_USERNAME`、`X_AUTH_TOKEN`、
  `X_CT0`、`SLACK_WEBHOOK_URL` の 4 つで、値をリポジトリ・ログ・出力に出さない。エージェントは `secrets.env` を読まず、
  値を表示しない（変数の有無を確かめるときも値を出さない）。
- 費用は、所有者の既存の契約の範囲を超えて追加で発生させない（従量課金の有料のサービスや API を使わない）。ポストの翻訳には、
  所有者の Claude の契約の範囲で手元の Claude Code（`claude` コマンド）を使い、API の鍵での従量課金は使わない。契約の上限を超えた
  分を追加で支払う設定は有効にしない。
- 翻訳は `claude -p` を子プロセスとして起動して行う（呼び方・環境・隔離・認証の確かめは `ARCHITECTURE.md` の不変条件と
  `docs/adr/0004-translate-with-claude-code.md`）。
- 取得に使う X のアカウントが凍結されても、別のアカウントへ乗り換えない（所有者が決めたこと）。代わりに、Apify の無料プランなど、無料で使える取得のサービスへの切り替えを所有者に提案する。
- 通知するのは通常のポストだけ（返信・リポスト・引用は通知せずに通知済みとして記録する）。件数・文面・再試行は製品の仕様
  `docs/product-specs/x-post-to-slack.md`、層の分け方は `ARCHITECTURE.md`（ADR 0002）で決めた。
- 対象のアカウントは `config/accounts.json` に書く。通知済みの記録はリポジトリの外の `~/.local/state/x-dev-rss/`
  （`XDG_STATE_HOME` が絶対パスならその下。ADR 0003）に置く。
- `launchctl` を使う操作（登録・解除・試しの実行）は、所有者が会話の入力欄で、本番の clone の絶対パスの形
  （`! bash ~/src/x-dev-rss/scripts/launchd/daily.sh <下位のコマンド>`）で実行する。エージェントは `launchctl` を実行しない（ADR 0005）。

## 秘匿値と個人情報（必須）

- 秘匿値（API の鍵、トークン、Cookie、パスワード）をリポジトリのファイルに書かない。
- `.env` で始まるファイルは `.gitignore` で除外する。例外は、変数の名前だけを書く `.env.example` だけで、値は書かない。
- コミットするファイルに個人情報（アカウント名、姓名、メールアドレス）とホームの絶対パスを書かない。パスは `~/...` か
  プレースホルダーで書く。
- push の前に、`git fetch --prune origin` の後で `bash scripts/harness/check-secrets.sh --commits` を通す。手元のすべてのブランチと
  タグから辿れて、push 先のリモートの追跡ブランチから辿れないコミット（初回の push ではすべてのコミット）に記録された中身と
  コミットメッセージ、手元のすべての注釈付きのタグの注釈を調べる。push 先が `origin` でなければ `--remote <名前>` を足す。
  作業ツリーだけを調べる `bash scripts/harness/check-secrets.sh` では、途中のコミットに入れて後で消した値を見落とすためである。
- 秘匿値の検査を弱めない。`.secretlintignore` のファイルと secretlint の無効化のコメントは、検査が失敗にする。
  誤検出は `.secretlintrc.json` の設定で直し、理由を設計判断の記録に書く。

## 検査のコマンド

| 何を確かめるか | コマンド |
|---|---|
| 言語の検査の全部（lint・型・試験を、言語の CI と同じ順で。文書の検査とハーネスの試験は含まない） | `npm run check` |
| lint | `npm run lint` |
| 型 | `npm run typecheck` |
| 試験 | `npm run test` |
| 毎日の起動のスクリプトの試験（偽物の `launchctl` を使う） | `npm run test:launchd` |
| 文書（必須のファイル、CLAUDE.md、地図、リンク、目録、行数、ARCHITECTURE.md に書いたパス、計画の必須の節、受け入れ確認の記録、製品の仕様の目録と状態、古い計画、検査の由来の記録、写しの中身） | `bash scripts/harness/check-docs.sh` |
| プロジェクト専用の検査の試験（`scripts/harness/checks.d/` の `*.test.sh`。いまは 1 本も無い） | `bash scripts/harness/checks.d/<名前>.test.sh` |
| 写しの試験（`scripts/harness/` の直下の `check-docs`・`notify`・`drift-scan`・`stack-adapter` の `.test.sh` 4 本。写しを更新したときに `harness-copies.sh` の `update --apply` が流す。普段は流さない。`scripts/harness/harness.conf`・`docs/PLANS.md`・`docs/product-specs/README.md`・`docs/PRODUCT_SENSE.md` のどれかを変えたときは `check-docs`、`.claude/settings.json` か `.codex/hooks.json` を変えたときは `notify` を手で流す） | `bash scripts/harness/<名前>.test.sh` |
| 秘匿値（作業ツリーの、コミットする全ファイル） | `bash scripts/harness/check-secrets.sh` |
| 秘匿値（push する範囲の各コミットの中身） | `bash scripts/harness/check-secrets.sh --commits` |

ハーネスの CI（`.github/workflows/harness-docs.yml`）が流すのは、`check-docs.sh` と、`scripts/harness/checks.d/` のプロジェクト専用の検査の試験だけで、写しの試験と言語の検査は含まない。CI と同じ全部を手元で確かめるときは、言語の検査の全部に加えて、これらも流す。

リンクの検査が見るのは、インラインのリンクと画像（角括弧の文字の直後に、丸括弧で囲んだ先を続ける形）で、先に空白も
`)` も含まないものだけである。参照形式のリンク、山括弧で囲んだ先、タイトル付きの先、自動リンク、HTML の a 要素は検査しないので、
文書の中のリンクはインラインの形で書く。

## 文書の地図

| 種類 | パス | 読む条件 |
|---|---|---|
| 設計の正本（層、依存の向き、不変条件） | `ARCHITECTURE.md` | コードを変える前 |
| 設計判断の記録 | `docs/adr/README.md` | 設計を変える前、過去の判断の理由を知りたいとき |
| 製品の前提 | `docs/PRODUCT_SENSE.md` | 新しい機能を考えるとき、範囲から外すと決めるとき、計画を閉じるとき、会話の終わりの判断と引き継ぎの前 |
| 製品の仕様（書式と目録） | `docs/product-specs/README.md` | 新しい機能や画面の仕様を書くとき、仕様を引く計画を書くとき・確かめるとき |
| 計画の書式 | `docs/PLANS.md` | 計画を書くとき、計画を読むとき |
| アプリの起動の手順 | `.claude/skills/run-x-dev-rss/SKILL.md` | アプリを起動して画面を確かめるとき（受け入れ確認を含む） |
| 進行中の計画 | `docs/exec-plans/active/` | 作業を再開するとき |
| 完了した計画 | `docs/exec-plans/completed/` | 過去の作業の経緯を知りたいとき |
| 技術的負債の一覧 | `docs/exec-plans/tech-debt-tracker.md` | 作業の範囲外の問題を見つけたとき、文書を点検するとき |
| 検査の由来の記録 | `docs/harness-log.md` | 指摘を検査にするとき、検査の理由を知りたいとき |
| 品質目標 | `docs/QUALITY_SCORE.md` | 設計の品質を判断するとき |
| 検査 | `scripts/harness/` | 検査を足すか変えるとき（本体は写しなので手で変えない。専用の検査は同じ置き場の checks.d に置く） |
| 検査（CI の設定） | `.github/workflows/` | CI の検査を足すか変えるとき |
| モジュールのひな形 | `templates/module/` | 新しいモジュールを足すとき |
| 毎日の起動のスクリプト | `scripts/launchd/` | 毎日の起動（登録・解除・試しの実行、launchd が起動する包み）を変えるとき |
| 検査（定期の走査） | `.github/workflows/drift-scan.yml` | 定期の走査（`scripts/harness/drift-scan.sh`）を変えるとき。段の読み取りは `scripts/harness/stack-adapter.sh` |

## 落とし穴

- Claude Code は、`CLAUDE.md` があるとこのファイルを自分からは読まない。そのため `CLAUDE.md` に `@AGENTS.md` だけの行を
  置いている。この行を消さず、指示はこのファイルに書く（`bash scripts/harness/check-docs.sh` が、`@AGENTS.md` だけの行があることを確かめる）。
