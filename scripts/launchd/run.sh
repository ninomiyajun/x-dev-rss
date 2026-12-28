#!/bin/bash
# launchd が起動する薄い包み（計画 docs/exec-plans/active/2026-11-11-daily-auto-run.md の手順 2、D2・D5・D19。ADR 0005）。
# 引数で受け取った実行の記録のファイルへ、始まりの行・アプリの出力・終わりの行（日時と終了コード）を書き足す。
# 環境変数を読まない。秘匿値のファイルを開かない。作業ディレクトリを変えない。set -x を使わない。
# macOS の /bin/bash（3.2）でも動く書き方にする。
#
# 使い方: run.sh --node <絶対パス> --claude <絶対パス> --state-dir <絶対パス> --log <絶対パス> [--stop-wait <秒>]
#   --stop-wait は試験用（正の 10 進の整数。終了要求を送り直した後に子を待つ上限の秒数。既定は 50）。
#
# 終了要求（D19）: 包みが受けた TERM・INT は同じ信号を、HUP は TERM を、子（アプリ）へ 1 回だけ送り直す。
# 2 回目以降に受けた信号は送り直さない（アプリは 2 回目の終了要求で待たずに終わるため）。送り直した後は、子の終了を
# 1 秒ごとに確かめて最大 50 秒待つ（launchd の ExitTimeOut の 60 秒より短く、アプリの後始末の最悪の約 29 秒より長い）。
#
# 失敗の通知: 0 以外で終わるときは、どの経路でも、終わりの行を書いた後に Mac の通知を 1 回出す。文は固定で、変わるのは終了コードだけ
# （アプリの出力・渡された引数・ホームの絶対パスを入れない）。通知を待つのは最大 5 秒で、出せなくても終了コードと記録は変えない。

set -u
umask 077

USAGE="使い方: run.sh --node <絶対パス> --claude <絶対パス> --state-dir <絶対パス> --log <絶対パス>"

node=""
claude=""
state=""
log=""
stop_wait=50
bad=""

while [ $# -gt 0 ]; do
  case "$1" in
    --node | --claude | --state-dir | --log | --stop-wait)
      if [ $# -lt 2 ]; then
        bad=1
        break
      fi
      case "$1" in
        --node) node=$2 ;;
        --claude) claude=$2 ;;
        --state-dir) state=$2 ;;
        --log) log=$2 ;;
        --stop-wait) stop_wait=$2 ;;
      esac
      shift 2
      ;;
    *)
      bad=1
      shift
      ;;
  esac
done

now() {
  date '+%Y-%m-%d %H:%M:%S %z'
}

end_line() {
  echo "=== 終了 $(now) 終了コード $1 実行 $$ ==="
}

# $1: この包みの終了コード。EXIT の trap から呼ぶ（trap の中で exit しないので、終了コードは変わらない）。
notify_failure() {
  local pid tick
  if [ "$1" -eq 0 ]; then
    return 0
  fi
  # 終わりの行の後に届いた終了要求で、記録に行を足したり終了コードを変えたりしない。
  trap '' TERM INT HUP
  osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title (item 2 of argv)' -e 'end run' \
    "毎日の実行が失敗しました（終了コード $1）。記録: ~/Library/Logs/x-dev-rss/run.log" "x-dev-rss" </dev/null >/dev/null 2>&1 &
  pid=$!
  # 0.2 秒ごとに 25 回で、最大 5 秒待つ。過ぎたら止める。
  for ((tick = 0; tick < 25; tick++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
    sleep 0.2
  done
  kill -KILL "$pid" 2>/dev/null
  # 止めた子についての bash の「Killed: 9」の行を、記録へ出さない。
  wait "$pid" 2>/dev/null
}
trap 'notify_failure $?' EXIT

# --log が欠けるか絶対パスでなければ、記録のファイルが決まらないので、標準エラー（plist の StandardErrorPath）へ出す。
case "$log" in
  /*) ;;
  *)
    echo "$USAGE" >&2
    exit 2
    ;;
esac

log_dir=$(dirname "$log")
if [ ! -d "$log_dir" ]; then
  if ! mkdir -p "$log_dir"; then
    echo "実行の記録のディレクトリを作れませんでした" >&2
    exit 2
  fi
fi
if ! exec >>"$log" 2>&1; then
  echo "実行の記録のファイルを開けませんでした" >&2
  exit 2
fi

# 開始の行と終わりの行の末尾に、実行の識別子（包みのプロセスの番号）を書き、daily.sh try が 2 つを対応させる。
echo "=== 開始 $(now) 実行 $$ ==="

for value in "$node" "$claude" "$state"; do
  case "$value" in
    /*) ;;
    *) bad=1 ;;
  esac
done
case "$stop_wait" in
  [1-9] | [1-9]*[0-9]) case "$stop_wait" in *[!0-9]*) bad=1 ;; esac ;;
  *) bad=1 ;;
esac
if [ -n "$bad" ]; then
  echo "$USAGE"
  end_line 2
  exit 2
fi

if [ ! -f "$node" ] || [ ! -x "$node" ]; then
  echo "node が見つからないか実行できません（登録した後に node の置き場が変わったときは、登録し直してください）"
  end_line 127
  exit 127
fi

# リポジトリの根は、この包みの置き場（scripts/launchd）の 2 つ上。
repo=$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)
if [ -z "$repo" ]; then
  echo "リポジトリの置き場を読めません"
  end_line 1
  exit 1
fi

child=""
forwarded=""
signals=0

forward() {
  if [ -n "$forwarded" ] || [ -z "$child" ]; then
    return 0
  fi
  forwarded=$1
  kill -s "$1" "$child" 2>/dev/null
}

on_signal() {
  # $1: 受けた信号の名前。$2: 子へ送り直す信号の名前。
  signals=$((signals + 1))
  echo "=== 終了要求 $1 を受けた ==="
  if [ -z "$pending" ]; then
    pending=$2
  fi
  forward "$pending"
}

pending=""
trap 'on_signal TERM TERM' TERM
trap 'on_signal INT INT' INT
trap 'on_signal HUP TERM' HUP

"$node" "$repo/src/index.ts" --claude "$claude" --state-dir "$state" &
child=$!
# 子を起動する前に終了要求を受けていたら、ここで送り直す。
if [ -n "$pending" ]; then
  forward "$pending"
fi

code=""
# 終了要求が無いときは、子が終わるまで待つ。信号で戻ったときはやり直す（上限 100 回）。
for ((attempt = 0; attempt < 100; attempt++)); do
  if [ -n "$pending" ]; then
    break
  fi
  before=$signals
  wait "$child"
  status=$?
  if [ "$signals" = "$before" ]; then
    code=$status
    break
  fi
done

if [ -z "$code" ] && [ -n "$pending" ]; then
  # 送り直した後は、子の終了を 1 秒ごとに確かめて、上限の秒数まで待つ。
  for ((waited = 0; waited < stop_wait; waited++)); do
    if ! kill -0 "$child" 2>/dev/null; then
      break
    fi
    sleep 1
  done
  if kill -0 "$child" 2>/dev/null; then
    echo "=== アプリが ${stop_wait} 秒で終わらなかった ==="
    end_line "不明"
    exit 143
  fi
  # 子は終わっている。bash は終わった子の終了コードを覚えているので、もう一度 wait して受け取る（2 回目以降の信号で戻ったときはやり直す）。
  for ((attempt = 0; attempt < 100; attempt++)); do
    before=$signals
    wait "$child"
    status=$?
    if [ "$signals" = "$before" ]; then
      code=$status
      break
    fi
  done
fi

if [ -z "$code" ]; then
  echo "=== アプリの終了コードを受け取れなかった ==="
  end_line "不明"
  exit 1
fi

end_line "$code"
exit "$code"
