#!/bin/bash
# scripts/launchd/run.sh と scripts/launchd/daily.sh の試験（計画 docs/exec-plans/active/2026-11-11-daily-auto-run.md の V2・DAILY-4・DAILY-6・
# DAILY-7・DAILY-12・DAILY-13 の自動テストの部分）。本物の launchctl・~/Library の下・秘匿値のファイルに触れず、本物の Mac の通知も出さない。
# launchctl は呼ばれた引数をファイルへ書く偽物を X_DEV_RSS_LAUNCHCTL で渡し、~/Library の下の代わりに一時ディレクトリを
# X_DEV_RSS_AGENTS_DIR と X_DEV_RSS_LOG_DIR で渡し、HOME も一時ディレクトリにする。アプリの代わりに偽物の node を --node で渡す。
# macOS の /bin/bash（3.2）と CI の Linux の bash の両方で動く書き方にする。
#
# 使い方: bash scripts/launchd/daily.test.sh

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
RUN="$HERE/run.sh"
DAILY="$HERE/daily.sh"
REAL_NODE=$(command -v node || true)
ORIG_PATH=$PATH

TMP=$(mktemp -d "${TMPDIR:-/tmp}/x-dev-rss-launchd-test.XXXXXX")
TMP=$(cd "$TMP" && pwd)
LEFTOVER_PIDS=""
cleanup() {
  local p
  for p in $LEFTOVER_PIDS; do
    kill -KILL "$p" 2>/dev/null
  done
  rm -rf "$TMP"
}
trap cleanup EXIT

passes=0
failures=0
current=""

begin() {
  current=$1
}
pass() {
  passes=$((passes + 1))
}
fail() {
  failures=$((failures + 1))
  echo "不合格: [$current] $1" >&2
}
assert_eq() {
  # $1: 期待, $2: 実際, $3: 説明
  if [ "$1" = "$2" ]; then pass; else fail "$3（期待: $1、実際: $2）"; fi
}
assert_file_has() {
  if [ -f "$1" ] && grep -qF -- "$2" "$1"; then pass; else fail "$3（$2 が無い）"; fi
}
assert_file_lacks() {
  if [ -f "$1" ] && grep -qF -- "$2" "$1"; then fail "$3（$2 がある）"; else pass; fi
}
assert_text_has() {
  case "$1" in
    *"$2"*) pass ;;
    *) fail "$3（$2 が無い。出力: $1）" ;;
  esac
}
mode_of() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null
}
sha_of() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi
}

# 秘匿値の 4 つの変数に、架空の目立つ値を入れる（DAILY-6）。最後に一時ディレクトリの全体に出ていないことを確かめる。
export X_USERNAME="FAKE-USERNAME-5678"
export X_AUTH_TOKEN="FAKE-AUTH-TOKEN-1234"
export X_CT0="FAKE-CT0-9012"
export SLACK_WEBHOOK_URL="https://hooks.example.invalid/FAKE-WEBHOOK-3456"
FAKE_VALUES="FAKE-USERNAME-5678 FAKE-AUTH-TOKEN-1234 FAKE-CT0-9012 FAKE-WEBHOOK-3456"

# 偽物のコマンドの置き場。bin は全試験、fastbin は daily.sh の試験だけ（sleep をすぐに戻す）。
mkdir -p "$TMP/bin" "$TMP/fastbin" "$TMP/oldnode" "$TMP/fakes" "$TMP/mvbin"
cat >"$TMP/bin/launchctl" <<'EOF'
#!/bin/sh
# 偽物の launchctl。状態は FAKE_LC_DIR の下のファイルで持つ。
d=${FAKE_LC_DIR:?}
echo "$*" >>"$d/calls"
case "$1" in
  print)
    [ -f "$d/loaded" ] && exit 0
    exit 113
    ;;
  bootout)
    if [ -f "$d/fail_bootout" ]; then exit 5; fi
    [ -f "$d/stuck" ] || rm -f "$d/loaded"
    exit 0
    ;;
  bootstrap)
    if [ -f "$d/fail_but_load" ]; then
      rm -f "$d/fail_but_load"
      touch "$d/loaded"
      exit 38
    fi
    if [ -f "$d/fail_bootstrap" ]; then
      n=$(cat "$d/fail_bootstrap")
      if [ "$n" -gt 0 ]; then
        echo $((n - 1)) >"$d/fail_bootstrap"
        exit 37
      fi
    fi
    touch "$d/loaded"
    exit 0
    ;;
  kickstart)
    if [ -f "$d/kick" ]; then sh "$d/kick"; fi
    exit 0
    ;;
esac
exit 64
EOF
cat >"$TMP/bin/claude" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$TMP/bin/osascript" <<'EOF'
#!/bin/sh
# 偽物の osascript。呼ばれるたびに osascript-calls へ 1 行足し、最後に受けた引数の全部を osascript-args に、番号を osascript-pid に置く。
# osascript-mode が fail なら失敗し、hang なら固まる。
d=$(dirname "$0")
printf '%s\n' "$@" >"$d/osascript-args"
echo call >>"$d/osascript-calls"
echo "$$" >"$d/osascript-pid"
case "$(cat "$d/osascript-mode" 2>/dev/null)" in
  fail) exit 1 ;;
  hang) exec sleep 30 ;;
esac
EOF
cat >"$TMP/fastbin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$TMP/oldnode/node" <<'EOF'
#!/bin/sh
echo v20.11.0
EOF
# 偽物の mv（daily.sh の試験で DAILY_PATH_PREFIX に置く）。FAKE_MV_FAIL が「<語>」なら、行き先が <語> で終わる 1 回目の mv を、
# 「restore:<語>」なら 2 回目の mv を、行き先のパスを含む標準エラーを出して失敗させる。ほかは本物の mv に任せる。
REAL_MV=$(command -v mv)
cat >"$TMP/mvbin/mv" <<EOF
#!/bin/sh
for last in "\$@"; do :; done
spec=\${FAKE_MV_FAIL:-}
want=1
case "\$spec" in restore:*) spec=\${spec#restore:}; want=2 ;; esac
if [ -n "\$spec" ]; then
  case "\$last" in
    *"\$spec")
      n=\$(cat "\$FAKE_LC_DIR/mvcount" 2>/dev/null || echo 0)
      n=\$((n + 1))
      echo "\$n" >"\$FAKE_LC_DIR/mvcount"
      if [ "\$n" -eq "\$want" ]; then
        echo "mv: \$last: 偽物の失敗" >&2
        exit 1
      fi
      ;;
  esac
fi
exec "$REAL_MV" "\$@"
EOF
chmod 700 "$TMP/bin/launchctl" "$TMP/bin/claude" "$TMP/bin/osascript" "$TMP/fastbin/sleep" "$TMP/oldnode/node"
chmod 700 "$TMP/mvbin/mv"
# 失敗の試験で本物の Mac の通知を出さないように、試験の全体で偽物を先に引く。
export PATH="$TMP/bin:$ORIG_PATH"
if [ "$(command -v osascript)" != "$TMP/bin/osascript" ]; then
  echo "偽物の osascript を用意できないため、試験を中止します" >&2
  exit 1
fi

reset_notify() {
  rm -f "$TMP/bin/osascript-calls" "$TMP/bin/osascript-args" "$TMP/bin/osascript-pid" "$TMP/bin/osascript-mode"
}
# 偽物の osascript が呼ばれた回数。
notify_count() {
  if [ -f "$TMP/bin/osascript-calls" ]; then wc -l <"$TMP/bin/osascript-calls" | tr -d ' '; else echo 0; fi
}
# 通知が 1 回だけで、osascript へ渡した引数の全部（表示の命令・本文・題）が決まった形であること。$1: 文に出る終了コード、$2: 説明
assert_notified() {
  assert_eq 1 "$(notify_count)" "$2: 通知の回数"
  assert_eq "$(printf '%s\n' -e 'on run argv' -e 'display notification (item 1 of argv) with title (item 2 of argv)' -e 'end run' \
    "毎日の実行が失敗しました（終了コード $1）。記録: ~/Library/Logs/x-dev-rss/run.log" "x-dev-rss")" \
    "$(cat "$TMP/bin/osascript-args" 2>/dev/null)" "$2: osascript の引数の全部"
}

H="$TMP/home"
AGENTS="$H/Library/LaunchAgents"
LOGS="$H/Library/Logs/x-dev-rss"
LC="$TMP/lc"

reset_daily() {
  rm -rf "$H" "$LC"
  mkdir -p "$H" "$LC"
}

# daily.sh を、偽物の launchctl と一時ディレクトリで動かす。出力は OUT、終了コードは RC に置く。
daily() {
  local path_prefix="$TMP/fastbin:$TMP/bin"
  if [ -n "${DAILY_PATH_PREFIX:-}" ]; then path_prefix="$DAILY_PATH_PREFIX:$path_prefix"; fi
  OUT=$(env HOME="$H" XDG_STATE_HOME= FAKE_LC_DIR="$LC" X_DEV_RSS_LAUNCHCTL="$TMP/bin/launchctl" \
    X_DEV_RSS_AGENTS_DIR="$AGENTS" X_DEV_RSS_LOG_DIR="$LOGS" PATH="$path_prefix:$ORIG_PATH" \
    bash "${DAILY_SCRIPT:-$DAILY}" "$@" 2>&1)
  RC=$?
  printf '%s\n' "$OUT" >>"$TMP/all-output"
}

# 偽物の launchctl が受けた下位のコマンドの並び（空白区切り）。
verbs() {
  if [ -f "$LC/calls" ]; then cut -d' ' -f1 "$LC/calls" | tr '\n' ' ' | sed 's/ $//'; fi
}
agents_listing() {
  if [ -d "$AGENTS" ]; then ls -A "$AGENTS" | tr '\n' ' ' | sed 's/ $//'; fi
}

# ---------------------------------------------------------------- run.sh

# 偽物の node を作る。$1: 名前、$2: 本体（sh）。受け取った引数を args-<名前> へ 1 行ずつ書く。
make_fake() {
  local f="$TMP/fakes/$1"
  {
    echo '#!/bin/sh'
    echo 'printf "%s\n" "$@" >"$(dirname "$0")/args-$(basename "$0")"'
    printf '%s\n' "$2"
  } >"$f"
  chmod 700 "$f"
}

# run.sh を動かす。$1: 偽物の node のパス、$2: 記録のファイル。終了コードは RC。
run_wrapper() {
  env PATH="$TMP/bin:$ORIG_PATH" bash "$RUN" --node "$1" --claude /opt/fake/bin/claude --state-dir "$TMP/state" --log "$2" \
    >>"$TMP/all-output" 2>&1
  RC=$?
}

begin "DAILY-4 アプリの出力と終了コードをそのまま記録へ渡し、書き足す"
make_fake fetch-fail 'echo "X からの取得に失敗しました: @AnthropicAI（取得の失敗）"; exit 1'
L="$TMP/logs4/run.log"
run_wrapper "$TMP/fakes/fetch-fail" "$L"
assert_eq 1 "$RC" "run.sh の終了コード"
assert_eq 700 "$(mode_of "$TMP/logs4")" "記録のディレクトリの権限"
assert_eq 600 "$(mode_of "$L")" "記録のファイルの権限"
assert_eq 3 "$(wc -l <"$L" | tr -d ' ')" "1 回目の行数"
first=$(sed -n 1p "$L")
assert_text_has "$first" "=== 開始 " "開始の行"
assert_eq "X からの取得に失敗しました: @AnthropicAI（取得の失敗）" "$(sed -n 2p "$L")" "アプリの出力の行"
if sed -n 3p "$L" | grep -Eq '^=== 終了 [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} [+-][0-9]{4} 終了コード 1 実行 [0-9]+ ===$'; then pass; else fail "終わりの行の形: $(sed -n 3p "$L")"; fi
if echo "$first" | grep -Eq '^=== 開始 [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} [+-][0-9]{4} 実行 [0-9]+ ===$'; then pass; else fail "開始の行の形: $first"; fi
expected_args=$(printf '%s\n' "$REPO/src/index.ts" --claude /opt/fake/bin/claude --state-dir "$TMP/state")
assert_eq "$expected_args" "$(cat "$TMP/fakes/args-fetch-fail")" "アプリへ渡した引数"
cp "$L" "$TMP/run4-first"
run_wrapper "$TMP/fakes/fetch-fail" "$L"
assert_eq 1 "$RC" "2 回目の終了コード"
assert_eq 6 "$(wc -l <"$L" | tr -d ' ')" "2 回目の後の行数"
if head -n 3 "$L" | cmp -s - "$TMP/run4-first"; then pass; else fail "1 回目の記録が書き換わった"; fi
assert_text_has "$(sed -n 6p "$L")" "終了コード 1 実行 " "2 回目の終わりの行"

begin "DAILY-7 Slack へ投稿できない失敗と、行を出さずに異常に終わる場合と、node が無い場合"
make_fake post-fail 'echo "Slack への投稿に失敗しました"; exit 1'
make_fake secrets-missing 'echo "秘匿値のファイルが無いため止めました"; exit 1'
make_fake self-kill 'kill -KILL $$'
L="$TMP/logs7/run.log"
reset_notify
run_wrapper "$TMP/fakes/post-fail" "$L"
assert_eq 1 "$RC" "(1) 終了コード"
assert_eq "Slack への投稿に失敗しました" "$(sed -n 2p "$L")" "(1) 失敗の行"
assert_text_has "$(sed -n 3p "$L")" "終了コード 1 実行 " "(1) 終わりの行"
run_wrapper "$TMP/fakes/secrets-missing" "$L"
assert_eq 1 "$RC" "(2) 終了コード"
assert_eq "秘匿値のファイルが無いため止めました" "$(sed -n 5p "$L")" "(2) 失敗の行"
assert_text_has "$(sed -n 6p "$L")" "終了コード 1 実行 " "(2) 終わりの行"
run_wrapper "$TMP/fakes/self-kill" "$L"
assert_eq 137 "$RC" "(3) 終了コード"
assert_text_has "$(sed -n 7p "$L")" "=== 開始 " "(3) 開始の行"
# bash は、信号で終わった子について「Killed: 9」の形の 1 行を標準エラー（記録）へ出すことがあるので、終わりの行は最後の行で見る。
assert_text_has "$(tail -n 1 "$L")" "終了コード 137 実行 " "(3) 終わりの行（行を出さずに異常に終わった）"
assert_eq 0 "$(sed -n '8,$p' "$L" | grep -c '^=== 開始 ')" "(3) 開始の行は 1 つ"
n=$(wc -l <"$L" | tr -d ' ')
run_wrapper "$TMP/fakes/no-such-node" "$L"
assert_eq 127 "$RC" "(4) 終了コード"
assert_text_has "$(sed -n "$((n + 1))p" "$L")" "=== 開始 " "(4) 開始の行"
assert_text_has "$(sed -n "$((n + 2))p" "$L")" "node が見つからないか実行できません" "(4) node が無い旨の行"
assert_text_has "$(sed -n "$((n + 3))p" "$L")" "終了コード 127 実行 " "(4) 終わりの行"
assert_eq $((n + 3)) "$(wc -l <"$L" | tr -d ' ')" "(4) の後の行数"
assert_eq 4 "$(notify_count)" "4 回の失敗で通知は 1 回ずつ"

begin "失敗の通知: 0 以外で終わると 1 回、成功では 0 回で、文は固定"
make_fake ok 'echo "通知した件数: 1"; exit 0'
L="$TMP/logs-notify/run.log"
reset_notify
run_wrapper "$TMP/fakes/ok" "$L"
assert_eq 0 "$RC" "成功の終了コード"
assert_eq 0 "$(notify_count)" "成功では通知しない"
run_wrapper "$TMP/fakes/post-fail" "$L"
assert_notified 1 "アプリの失敗"
for v in $FAKE_VALUES "$HOME" "$TMP" "Slack への投稿に失敗しました"; do
  assert_file_lacks "$TMP/bin/osascript-args" "$v" "通知に渡した引数"
done
reset_notify
run_wrapper "$TMP/fakes/no-such-node" "$L"
assert_notified 127 "node が無い"
reset_notify
bash "$RUN" --node "$TMP/fakes/ok" --claude /c --state-dir /s >>"$TMP/all-output" 2>&1
assert_eq 2 "$?" "--log が無いときの終了コード"
assert_notified 2 "--log が無い"
: >"$TMP/plain-file"
reset_notify
run_wrapper "$TMP/fakes/ok" "$TMP/plain-file/run.log"
assert_eq 2 "$RC" "記録のディレクトリを作れないときの終了コード"
assert_notified 2 "記録のディレクトリを作れない"
mkdir "$TMP/log-is-dir"
reset_notify
run_wrapper "$TMP/fakes/ok" "$TMP/log-is-dir"
assert_eq 2 "$RC" "記録のファイルを開けないときの終了コード"
assert_notified 2 "記録のファイルを開けない"

begin "失敗の通知を出せなくても、終了コードと記録は変わらない"
# $1: 記録のファイル、$2: 説明。記録が、開始の行・アプリの行・終わりの行の 3 行だけであること。
assert_plain_record() {
  assert_eq 3 "$(wc -l <"$1" | tr -d ' ')" "$2: 記録の行数"
  assert_text_has "$(tail -n 1 "$1")" "終了コード 1 実行 " "$2: 終わりの行"
}
reset_notify
echo fail >"$TMP/bin/osascript-mode"
L="$TMP/logs-notify-fail/run.log"
run_wrapper "$TMP/fakes/post-fail" "$L"
assert_eq 1 "$RC" "osascript の失敗: 終了コード"
assert_eq 1 "$(notify_count)" "osascript の失敗: 呼んだ回数"
assert_plain_record "$L" "osascript の失敗"

# osascript だけが無い PATH を作る。
mkdir "$TMP/no-osascript"
for c in bash basename date dirname mkdir sleep; do
  ln -s "$(command -v "$c")" "$TMP/no-osascript/$c"
done
reset_notify
L="$TMP/logs-notify-missing/run.log"
env PATH="$TMP/no-osascript" bash "$RUN" --node "$TMP/fakes/post-fail" --claude /c --state-dir /s --log "$L" >>"$TMP/all-output" 2>&1
assert_eq 1 "$?" "osascript が無い: 終了コード"
assert_eq 0 "$(notify_count)" "osascript が無い: 偽物は呼ばれていない"
assert_plain_record "$L" "osascript が無い"

reset_notify
echo hang >"$TMP/bin/osascript-mode"
L="$TMP/logs-notify-hang/run.log"
started=$SECONDS
run_wrapper "$TMP/fakes/post-fail" "$L"
elapsed=$((SECONDS - started))
assert_eq 1 "$RC" "osascript が固まる: 終了コード"
assert_eq 1 "$(notify_count)" "osascript が固まる: 呼んだ回数"
assert_plain_record "$L" "osascript が固まる"
if [ "$elapsed" -ge 4 ] && [ "$elapsed" -le 9 ]; then pass; else fail "osascript が固まる: 待ちが約 5 秒でない（${elapsed} 秒）"; fi
if kill -0 "$(cat "$TMP/bin/osascript-pid")" 2>/dev/null; then fail "固まった osascript が残っている"; else pass; fi

# 通知を待つ間に終了要求が届いても、記録と終了コードは決まった後のまま。
reset_notify
echo hang >"$TMP/bin/osascript-mode"
L="$TMP/logs-notify-signal/run.log"
bash "$RUN" --node "$TMP/fakes/post-fail" --claude /c --state-dir /s --log "$L" >>"$TMP/all-output" 2>&1 &
notify_wrapper=$!
for ((i = 0; i < 100; i++)); do
  [ -s "$TMP/bin/osascript-pid" ] && break
  sleep 0.1
done
kill -s TERM "$notify_wrapper" 2>/dev/null
wait "$notify_wrapper"
assert_eq 1 "$?" "通知の間の終了要求: 終了コード"
assert_plain_record "$L" "通知の間の終了要求"
reset_notify

begin "DAILY-6 XPOST-10 の各場面の行を記録へ流しても、秘匿値は出ない"
make_fake scenes 'printf "%s\n" "通知した件数: 1" "新しいポストはありません" "X からの取得に失敗しました: @AnthropicAI（取得の失敗）" "Slack への投稿に失敗しました" "秘匿値のファイルが無いため止めました" "通知済みの記録が読めないため、ポストを投稿しませんでした（記録はそのまま残しています）" "ほかの実行が動いているため、何もせずに終わります"; exit 0'
L="$TMP/logs6/run.log"
run_wrapper "$TMP/fakes/scenes" "$L"
assert_eq 0 "$RC" "終了コード"
assert_file_has "$L" "ほかの実行が動いているため、何もせずに終わります" "アプリの行"
assert_text_has "$(tail -n 1 "$L")" "終了コード 0 実行 " "終わりの行"
for f in "$RUN" "$DAILY"; do
  if grep -Eq '^[[:space:]]*set[[:space:]]+(-[a-wyz]*x|-o[[:space:]]+xtrace)' "$f"; then fail "$(basename "$f") が set -x を使う"; else pass; fi
done
if grep -q 'secrets' "$RUN"; then fail "run.sh が秘匿値のファイルに触れる"; else pass; fi
if grep -E 'SECRETS_FILE' "$DAILY" | grep -Ev 'SECRETS_FILE=|secrets=\$SECRETS_FILE|\[ ! -f "\$SECRETS_FILE" \]|tilde "\$SECRETS_FILE"' | grep -q .; then
  fail "daily.sh が秘匿値のファイルを有無の確かめと表示のほかに使う"
else
  pass
fi

begin "run.sh の使い方の誤り"
OUT=$(env PATH="$TMP/bin:$ORIG_PATH" bash "$RUN" --node "$TMP/fakes/scenes" --claude /c --state-dir /s 2>&1)
RC=$?
assert_eq 2 "$RC" "--log が無いときの終了コード"
assert_text_has "$OUT" "使い方: run.sh" "--log が無いときは標準エラーへ使い方"
OUT=$(env PATH="$TMP/bin:$ORIG_PATH" bash "$RUN" --node "$TMP/fakes/scenes" --claude /c --state-dir /s --log rel/run.log 2>&1)
RC=$?
assert_eq 2 "$RC" "--log が絶対パスでないときの終了コード"
if [ -e rel/run.log ]; then fail "相対の --log にファイルを作った"; else pass; fi
L="$TMP/logs-usage/run.log"
OUT=$(env PATH="$TMP/bin:$ORIG_PATH" bash "$RUN" --node relative/node --claude /c --state-dir /s --log "$L" 2>&1)
RC=$?
assert_eq 2 "$RC" "--node が絶対パスでないときの終了コード"
assert_text_has "$(sed -n 2p "$L")" "使い方: run.sh" "記録に使い方の行"
assert_text_has "$(sed -n 3p "$L")" "終了コード 2 実行 " "記録に終わりの行"
OUT=$(env PATH="$TMP/bin:$ORIG_PATH" bash "$RUN" --node "$TMP/fakes/scenes" --state-dir /s --log "$L" 2>&1)
RC=$?
assert_eq 2 "$RC" "--claude が無いときの終了コード"
for bad_wait in 0 05 abc -1 ""; do
  OUT=$(env PATH="$TMP/bin:$ORIG_PATH" bash "$RUN" --node "$TMP/fakes/scenes" --claude /c --state-dir /s --log "$L" --stop-wait "$bad_wait" 2>&1)
  RC=$?
  assert_eq 2 "$RC" "--stop-wait 「${bad_wait}」の終了コード"
done
if [ -e "$TMP/fakes/args-scenes" ]; then rm -f "$TMP/fakes/args-scenes"; fi
OUT=$(env PATH="$TMP/bin:$ORIG_PATH" bash "$RUN" --node "$TMP/fakes/scenes" --claude /c --state-dir /s --log "$L" --stop-wait 10 2>&1)
RC=$?
assert_eq 0 "$RC" "--stop-wait 10 は受け付ける"

# 終了要求の試験。偽物の node は本物の node で動き（sh は起動のときに無視された INT を受けられないため）、受けた信号を 1 行ずつ書く。
# $1 = exit なら、信号を受けて 1.5 秒後に終わる（INT は 130、ほかは 143）。ignore なら、信号を受けても 60 秒まで終わらない。
if [ -n "$REAL_NODE" ]; then
  cat >"$TMP/fakes/signal-node.js" <<'EOF'
const fs = require("node:fs");
const [dir, mode] = process.argv.slice(2);
fs.writeFileSync(`${dir}/pid`, String(process.pid));
for (const s of ["SIGINT", "SIGTERM", "SIGHUP"]) {
  process.on(s, () => {
    fs.appendFileSync(`${dir}/signals`, `${s}\n`);
    if (mode === "exit") setTimeout(() => process.exit(s === "SIGINT" ? 130 : 143), 1500);
  });
}
fs.writeFileSync(`${dir}/ready`, "");
setTimeout(() => process.exit(0), 60000);
EOF
  for mode in exit ignore; do
    cat >"$TMP/fakes/signal-$mode" <<EOF
#!/bin/sh
exec "$REAL_NODE" "$TMP/fakes/signal-node.js" "\$SIGNAL_DIR" $mode
EOF
    chmod 700 "$TMP/fakes/signal-$mode"
  done

  # $1: 送る信号、$2: 偽物の node の種類、$3: 試験の名前、$4 以降: run.sh に足す引数。SIG_RC・SIG_LOG・SIG_DIR を置く。
  signal_case() {
    local sig=$1 mode=$2 name=$3 i pid
    shift 3
    SIG_DIR="$TMP/sig-$name"
    SIG_LOG="$SIG_DIR/log/run.log"
    mkdir -p "$SIG_DIR"
    # 試験の bash の背景の処理は INT を無視した状態で始まるので、ジョブ制御を有効にしてから起動する。
    set -m
    env PATH="$TMP/bin:$ORIG_PATH" SIGNAL_DIR="$SIG_DIR" bash "$RUN" --node "$TMP/fakes/signal-$mode" --claude /opt/fake/bin/claude \
      --state-dir "$TMP/state" --log "$SIG_LOG" "$@" >>"$TMP/all-output" 2>&1 &
    pid=$!
    set +m
    for ((i = 0; i < 240; i++)); do
      [ -f "$SIG_DIR/ready" ] && break
      sleep 0.5
    done
    if [ ! -f "$SIG_DIR/ready" ]; then
      fail "偽物の node が 120 秒で起動しなかった"
    fi
    LEFTOVER_PIDS="$LEFTOVER_PIDS $(cat "$SIG_DIR/pid" 2>/dev/null)"
    kill -s "$sig" "$pid" 2>/dev/null
    sleep 0.3
    # 2 回目の終了要求は送り直されない。
    kill -s "$sig" "$pid" 2>/dev/null
    wait "$pid"
    SIG_RC=$?
  }

  for pair in TERM:SIGTERM:143 INT:SIGINT:130 HUP:SIGTERM:143; do
    sig=${pair%%:*}
    rest=${pair#*:}
    expected_sig=${rest%%:*}
    expected_code=${rest#*:}
    begin "D19 終了要求 $sig を子へ 1 回だけ送り直す"
    signal_case "$sig" exit "$sig"
    assert_eq "$expected_sig" "$(cat "$SIG_DIR/signals" 2>/dev/null)" "子が受けた信号（1 回だけ）"
    assert_eq "$expected_code" "$SIG_RC" "run.sh の終了コード"
    assert_file_has "$SIG_LOG" "=== 終了要求 $sig を受けた ===" "終了要求の行"
    assert_text_has "$(tail -n 1 "$SIG_LOG")" "終了コード $expected_code 実行 " "終わりの行"
  done

  begin "D19 送り直した後、上限の秒数で子が終わらなければ、その旨と終了コード不明の終わりの行を書いて 143"
  reset_notify
  signal_case TERM ignore timeout --stop-wait 2
  assert_eq 143 "$SIG_RC" "run.sh の終了コード"
  assert_notified 143 "アプリが終わらない"
  assert_eq "SIGTERM" "$(cat "$SIG_DIR/signals" 2>/dev/null)" "子が受けた信号（1 回だけ）"
  assert_file_has "$SIG_LOG" "=== アプリが 2 秒で終わらなかった ===" "上限を超えた旨の行"
  assert_text_has "$(tail -n 1 "$SIG_LOG")" "終了コード 不明 実行 " "終わりの行"
  kill -KILL "$(cat "$SIG_DIR/pid")" 2>/dev/null
else
  begin "D19 終了要求"
  fail "node が見つからないため、終了要求の試験を流せない"
fi

# ---------------------------------------------------------------- daily.sh

begin "記録の置き場の既定が、src/index.ts の defaultOptions と一致する（D7）"
reset_daily
if [ -n "$REAL_NODE" ]; then
  index_url="file://$REPO/src/index.ts"
  for xdg in "" "relative/state" "$TMP/xdg-state"; do
    from_sh=$(env HOME="$H" XDG_STATE_HOME="$xdg" bash "$DAILY" state-dir)
    from_app=$(env HOME="$H" XDG_STATE_HOME="$xdg" "$REAL_NODE" --input-type=module \
      -e "const m = await import(process.argv[1]); console.log(m.defaultOptions(process.env).stateDir);" "$index_url" 2>/dev/null)
    assert_eq "$from_app" "$from_sh" "XDG_STATE_HOME=「${xdg}」"
  done
  from_sh=$(env -u XDG_STATE_HOME HOME="$H" bash "$DAILY" state-dir)
  from_app=$(env -u XDG_STATE_HOME HOME="$H" "$REAL_NODE" --input-type=module \
    -e "const m = await import(process.argv[1]); console.log(m.defaultOptions(process.env).stateDir);" "$index_url" 2>/dev/null)
  assert_eq "$from_app" "$from_sh" "XDG_STATE_HOME が無い"
else
  fail "node が見つからない"
fi

begin "claude の既定のパスと秘匿値のファイルの置き場が、src/index.ts の defaultOptions と一致する"
if [ -n "$REAL_NODE" ]; then
  defaults_sh=$(env HOME="$H" bash "$DAILY" defaults)
  defaults_app=$(env HOME="$H" "$REAL_NODE" --input-type=module \
    -e "const m = await import(process.argv[1]); const o = m.defaultOptions(process.env); console.log('claude=' + o.claude); console.log('secrets=' + o.secrets);" \
    "$index_url" 2>/dev/null)
  assert_eq "$(printf '%s\n' "$defaults_app" | sed -n 1p)" "$(printf '%s\n' "$defaults_sh" | grep '^claude=')" "claude の既定のパス"
  assert_eq "$(printf '%s\n' "$defaults_app" | sed -n 2p)" "$(printf '%s\n' "$defaults_sh" | grep '^secrets=')" "秘匿値のファイル"
  assert_eq "state-dir=$(env HOME="$H" bash "$DAILY" state-dir)" "$(printf '%s\n' "$defaults_sh" | grep '^state-dir=')" "defaults の記録の置き場は state-dir と同じ"
else
  fail "node が見つからない"
fi

begin "時刻の形の誤りは使い方の 1 行で終了コード 2、launchctl を呼ばない"
for bad in 25:00 8:60 abc 24:00 "08:5" ""; do
  reset_daily
  daily register "$bad"
  assert_eq 2 "$RC" "register 「${bad}」の終了コード"
  assert_eq 1 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "register 「${bad}」の出力の行数"
  assert_text_has "$OUT" "使い方: daily.sh" "register 「${bad}」の使い方"
  if [ -f "$LC/calls" ]; then fail "register 「${bad}」で launchctl を呼んだ"; else pass; fi
  daily plist "$bad"
  assert_eq 2 "$RC" "plist 「${bad}」の終了コード"
done
reset_daily
daily register 08:00 --state-dir relative/dir
assert_eq 2 "$RC" "絶対パスでない --state-dir"
daily frobnicate
assert_eq 2 "$RC" "知らない下位のコマンド"
if [ -f "$LC/calls" ]; then fail "launchctl を呼んだ"; else pass; fi

begin "plist の中身"
reset_daily
odd="$TMP/st&a<t>e\"x'y"
daily plist 7:05 --state-dir "$odd"
assert_eq 0 "$RC" "終了コード"
printf '%s\n' "$OUT" | grep -v '^注意:' >"$TMP/plist.xml"
P="$TMP/plist.xml"
assert_file_has "$P" "<string>local.x-dev-rss.daily</string>" "ラベル"
if tr -d '\n\t' <"$P" | grep -qF "<key>RunAtLoad</key><false/>"; then pass; else fail "RunAtLoad が false でない"; fi
if tr -d '\n\t' <"$P" | grep -qF "<key>ExitTimeOut</key><integer>60</integer>"; then pass; else fail "ExitTimeOut が 60 でない"; fi
if tr -d '\n\t' <"$P" | grep -qF "<key>Umask</key><integer>63</integer>"; then pass; else fail "Umask が 63 でない"; fi
if tr -d '\n\t' <"$P" | grep -qF "<key>Hour</key><integer>7</integer><key>Minute</key><integer>5</integer>"; then pass; else fail "時刻が 7 時 5 分でない"; fi
if tr -d '\n\t' <"$P" | grep -qF "<string>--log</string><string>$LOGS/run.log</string>"; then pass; else fail "--log の値"; fi
if tr -d '\n\t' <"$P" | grep -qF "<key>StandardOutPath</key><string>$LOGS/run.log</string><key>StandardErrorPath</key><string>$LOGS/run.log</string>"; then pass; else fail "StandardOutPath と StandardErrorPath"; fi
if tr -d '\n\t' <"$P" | grep -qF "<string>/bin/bash</string><string>$REPO/scripts/launchd/run.sh</string><string>--node</string><string>$REAL_NODE</string><string>--claude</string><string>$TMP/bin/claude</string>"; then pass; else fail "ProgramArguments の前半"; fi
assert_file_has "$P" "<string>$TMP/st&amp;a&lt;t&gt;e&quot;x&apos;y</string>" "XML の特殊な文字の置き換え"
assert_file_lacks "$P" "EnvironmentVariables" "EnvironmentVariables が無い"
if command -v plutil >/dev/null 2>&1; then
  if plutil -lint "$P" >/dev/null 2>&1; then pass; else fail "plutil -lint が通らない"; fi
fi
daily plist
tr -d '\n\t' <<<"$OUT" | grep -qF "<key>Hour</key><integer>8</integer><key>Minute</key><integer>0</integer>" && pass || fail "既定の時刻が 8 時 0 分でない"
if tr -d '\n\t' <<<"$OUT" | grep -qF "<string>--state-dir</string><string>$H/.local/state/x-dev-rss</string>"; then pass; else fail "既定の記録の置き場"; fi
if [ -f "$LC/calls" ] || [ -d "$AGENTS" ] || [ -d "$LOGS" ]; then fail "plist が launchctl かファイルに触れた"; else pass; fi

begin "解決の失敗（node の版、依存）"
reset_daily
DAILY_PATH_PREFIX="$TMP/oldnode" daily register
assert_eq 1 "$RC" "node の版が古いときの終了コード"
assert_text_has "$OUT" "node の版が 26 より古い" "node の版の旨"
if [ -f "$LC/calls" ]; then fail "launchctl を呼んだ"; else pass; fi
mkdir -p "$TMP/norepo/scripts/launchd"
cp "$DAILY" "$TMP/norepo/scripts/launchd/daily.sh"
DAILY_SCRIPT="$TMP/norepo/scripts/launchd/daily.sh" daily register
assert_eq 1 "$RC" "依存が無いときの終了コード"
assert_text_has "$OUT" "先に npm ci を実行してください" "依存が無い旨"
if [ -f "$LC/calls" ] || [ -d "$AGENTS" ]; then fail "依存が無いのに launchctl かファイルに触れた"; else pass; fi

begin "macOS が保護する置き場の下のリポジトリからは登録しない（リンクを解決した実体のパスで判定）"
for place in Documents Desktop Downloads; do
  reset_daily
  prot="$H/$place/x-dev-rss"
  mkdir -p "$prot/scripts/launchd" "$prot/node_modules"
  : >"$prot/node_modules/.package-lock.json"
  cp "$DAILY" "$prot/scripts/launchd/daily.sh"
  DAILY_SCRIPT="$prot/scripts/launchd/daily.sh" daily register
  assert_eq 1 "$RC" "~/${place} の下からの登録の終了コード"
  assert_text_has "$OUT" "macOS が保護する置き場" "~/${place} の下からの登録の理由"
  assert_text_has "$OUT" "~/${place}/x-dev-rss" "リポジトリを ~ の形で出す"
  if [ -f "$LC/calls" ] || [ -d "$AGENTS" ] || [ -d "$LOGS" ]; then fail "~/${place} の下からの登録で launchctl かファイルに触れた"; else pass; fi
done
reset_daily
mkdir -p "$H/Documents/real/scripts/launchd" "$H/Documents/real/node_modules"
: >"$H/Documents/real/node_modules/.package-lock.json"
cp "$DAILY" "$H/Documents/real/scripts/launchd/daily.sh"
ln -s "$H/Documents/real" "$TMP/link-to-documents"
DAILY_SCRIPT="$TMP/link-to-documents/scripts/launchd/daily.sh" daily register
assert_eq 1 "$RC" "保護された置き場を指すリンクからの登録の終了コード"
assert_text_has "$OUT" "macOS が保護する置き場" "リンクからの登録の理由"
rm -f "$TMP/link-to-documents"
reset_daily
mkdir -p "$H/src/x-dev-rss/scripts/launchd" "$H/src/x-dev-rss/node_modules"
: >"$H/src/x-dev-rss/node_modules/.package-lock.json"
cp "$DAILY" "$H/src/x-dev-rss/scripts/launchd/daily.sh"
DAILY_SCRIPT="$H/src/x-dev-rss/scripts/launchd/daily.sh" daily register
assert_eq 0 "$RC" "~/src の下からの登録は通る"
assert_text_has "$OUT" "使うリポジトリ: ~/src/x-dev-rss" "~/src の下のリポジトリを ~ の形で出す"

begin "依存の判定: node_modules/.package-lock.json が無くても、node_modules が空でなければ通る（空なら断る）"
reset_daily
mkdir -p "$H/src/dep-check/scripts/launchd" "$H/src/dep-check/node_modules"
cp "$DAILY" "$H/src/dep-check/scripts/launchd/daily.sh"
DAILY_SCRIPT="$H/src/dep-check/scripts/launchd/daily.sh" daily register
assert_eq 1 "$RC" "空の node_modules の終了コード"
assert_text_has "$OUT" "先に npm ci を実行してください" "空の node_modules の旨"
mkdir -p "$H/src/dep-check/node_modules/some-package"
DAILY_SCRIPT="$H/src/dep-check/scripts/launchd/daily.sh" daily register
assert_eq 0 "$RC" "空でない node_modules の終了コード"

begin "実行の記録の準備（D20）"
reset_daily
daily register 09:30
assert_eq 0 "$RC" "無いときの登録"
assert_eq 700 "$(mode_of "$LOGS")" "作ったディレクトリの権限"
assert_eq 600 "$(mode_of "$LOGS/run.log")" "作ったファイルの権限"
assert_eq 0 "$(wc -c <"$LOGS/run.log" | tr -d ' ')" "作ったファイルは空"
assert_text_has "$OUT" "注意: 秘匿値のファイル ~/.config/x-dev-rss/secrets.env がありません" "秘匿値のファイルが無い旨"
reset_daily
mkdir -p "$LOGS"
chmod 700 "$LOGS"
printf 'old line\n' >"$LOGS/run.log"
chmod 600 "$LOGS/run.log"
daily register 09:30
assert_eq 0 "$RC" "権限が正しいときの登録"
assert_eq "old line" "$(cat "$LOGS/run.log")" "既にある記録の中身"
case "$OUT" in *"直しました"*) fail "権限が正しいのに直した旨を出した" ;; *) pass ;; esac
reset_daily
mkdir -p "$LOGS"
chmod 755 "$LOGS"
printf 'old line\n' >"$LOGS/run.log"
chmod 644 "$LOGS/run.log"
daily register 09:30
assert_eq 0 "$RC" "権限が広いときの登録"
assert_eq 700 "$(mode_of "$LOGS")" "直したディレクトリの権限"
assert_eq 600 "$(mode_of "$LOGS/run.log")" "直したファイルの権限"
assert_eq "old line" "$(cat "$LOGS/run.log")" "権限を直しても中身は変えない"
assert_text_has "$OUT" "実行の記録のディレクトリ ~/Library/Logs/x-dev-rss の権限を 700 に直しました" "ディレクトリを直した旨"
assert_text_has "$OUT" "実行の記録のファイル ~/Library/Logs/x-dev-rss/run.log の権限を 600 に直しました" "ファイルを直した旨"
reset_daily
mkdir -p "$LOGS"
chmod 755 "$LOGS"
daily register 09:30
assert_eq 0 "$RC" "ディレクトリだけがあるときの登録"
assert_eq 600 "$(mode_of "$LOGS/run.log")" "作ったファイルの権限"

begin "DAILY-12・DAILY-14 登録（未登録から、登録済みから、時刻の置き換え）"
reset_daily
daily register
assert_eq 0 "$RC" "未登録からの登録の終了コード"
assert_text_has "$OUT" "登録しました。起動の時刻: 08:00（毎日）。実行の記録: ~/Library/Logs/x-dev-rss/run.log" "登録の出力"
assert_text_has "$OUT" "通知済みの記録の置き場: ~/.local/state/x-dev-rss" "記録の置き場を ~ の形で出す"
assert_eq "print bootstrap print" "$(verbs)" "未登録の登録の launchctl の呼び出し"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "LaunchAgents の中身"
assert_eq "bootstrap gui/$(id -u) $AGENTS/local.x-dev-rss.daily.plist" "$(sed -n 2p "$LC/calls")" "bootstrap の引数"
assert_eq "print gui/$(id -u)/local.x-dev-rss.daily" "$(sed -n 1p "$LC/calls")" "print の引数"
if [ -d "$H/.local/state/x-dev-rss" ]; then fail "記録の置き場のディレクトリを作った"; else pass; fi
rm -f "$LC/calls"
daily register
assert_eq 0 "$RC" "同じ時刻の 2 回目の登録の終了コード"
assert_text_has "$OUT" "起動の時刻: 08:00" "2 回目の登録の出力"
assert_eq "print bootout print bootstrap print" "$(verbs)" "登録済みの登録の launchctl の呼び出し"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "2 回目の後の LaunchAgents の中身"
rm -f "$LC/calls"
daily register 21:00
assert_eq 0 "$RC" "時刻の置き換えの終了コード"
assert_text_has "$OUT" "起動の時刻: 21:00" "置き換えの出力"
if tr -d '\n\t' <"$AGENTS/local.x-dev-rss.daily.plist" | grep -qF "<key>Hour</key><integer>21</integer><key>Minute</key><integer>0</integer>"; then pass; else fail "plist の時刻が置き換わっていない"; fi
assert_eq 1 "$(grep -c '<key>Hour</key>' "$AGENTS/local.x-dev-rss.daily.plist")" "時刻の組は 1 つ"

begin "登録の置き換えの失敗（bootout の失敗、外れない）は、前の登録をそのままにする"
reset_daily
daily register 06:00
before=$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")
touch "$LC/fail_bootout"
rm -f "$LC/calls"
daily register 07:00
assert_eq 1 "$RC" "bootout の失敗の終了コード"
assert_text_has "$OUT" "登録を置き換えられませんでした（launchctl の終了コード 5）。前の登録はそのままです" "bootout の失敗の出力"
assert_eq "$before" "$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")" "bootout の失敗で plist は変わらない"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "bootout の失敗で一時ファイルが残らない"
assert_eq "print bootout" "$(verbs)" "bootout の失敗の呼び出し"
rm -f "$LC/fail_bootout"
touch "$LC/stuck"
rm -f "$LC/calls"
daily register 07:00
assert_eq 1 "$RC" "外れないときの終了コード"
assert_text_has "$OUT" "前の登録が外れません" "外れないときの出力"
assert_eq "$before" "$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")" "外れないときは plist は変わらない"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "外れないときに一時ファイルが残らない"
assert_eq 71 "$(grep -c '^print' "$LC/calls")" "外れるのを待つ print の回数（最初の 1 回と 70 回）"
rm -f "$LC/stuck"

begin "前の登録を外した後の失敗は、1 つの戻しの処理を通る（D26）"
# 前の登録（06:00）が読み込まれた状態から始める。
setup_registered() {
  reset_daily
  daily register 06:00
  before=$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")
  rm -f "$LC/calls"
}
setup_registered
echo 1 >"$LC/fail_bootstrap"
daily register 07:00
assert_eq 1 "$RC" "bootstrap の失敗（戻せた）の終了コード"
assert_text_has "$OUT" "登録できませんでした（launchctl の終了コード 37）。前の登録（06:00）に戻しました" "戻せたときの出力"
assert_eq "$before" "$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")" "前の plist に戻った"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "戻せたときに退避のファイルが残らない"
assert_eq "print bootout print bootstrap print bootstrap print" "$(verbs)" "戻せたときの呼び出し"
if [ -f "$LC/loaded" ]; then pass; else fail "戻せたのに読み込まれていない"; fi

setup_registered
echo 2 >"$LC/fail_bootstrap"
daily register 07:00
assert_eq 1 "$RC" "bootstrap の失敗（読み込み直しも失敗）の終了コード"
assert_text_has "$OUT" "登録できませんでした（launchctl の終了コード 37）。いまは読み込まれていません。前の plist（06:00）は残したので、次のログインで読み込まれます。止めるときは daily.sh unregister を打ってください" "読み込み直しも失敗したときの出力"
assert_eq "$before" "$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")" "読み込み直しに失敗しても前の plist は残す"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "読み込み直しに失敗しても一時ファイルが残らない"
if [ -f "$LC/loaded" ]; then fail "読み込まれていないはずが読み込まれている"; else pass; fi

setup_registered
touch "$LC/fail_but_load"
daily register 07:00
assert_eq 1 "$RC" "bootstrap が 0 以外で読み込まれたときの終了コード"
assert_text_has "$OUT" "登録できませんでした（launchctl の終了コード 38）。前の登録（06:00）に戻しました" "読み込まれた新しい登録を外して戻したときの出力"
assert_eq "print bootout print bootstrap print bootout print bootstrap print" "$(verbs)" "新しい登録を外してから戻す呼び出し"
assert_eq "$before" "$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")" "新しい登録を外した後に前の plist に戻った"

setup_registered
DAILY_PATH_PREFIX="$TMP/mvbin" FAKE_MV_FAIL=".old.tmp" daily register 07:00
assert_eq 1 "$RC" "退避の失敗の終了コード"
assert_text_has "$OUT" "前の plist を退避できませんでした。前の登録（06:00）に戻しました" "退避の失敗の出力"
assert_text_has "$OUT" "mv: ~/Library/LaunchAgents/local.x-dev-rss.daily.old.tmp: 偽物の失敗" "外部コマンドの標準エラーのホームを ~ にする"
case "$OUT" in *"$H"*) fail "出力にホームの絶対パスがある" ;; *) pass ;; esac
assert_eq "$before" "$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")" "退避の失敗で前の plist のまま"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "退避の失敗で一時ファイルが残らない"
assert_eq "print bootout print print bootstrap print" "$(verbs)" "退避の失敗の後に前の登録を読み込み直す"

setup_registered
DAILY_PATH_PREFIX="$TMP/mvbin" FAKE_MV_FAIL="daily.plist" daily register 07:00
assert_eq 1 "$RC" "配置の失敗の終了コード"
assert_text_has "$OUT" "plist を置けませんでした。前の登録（06:00）に戻しました" "配置の失敗の出力"
assert_eq "$before" "$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")" "配置の失敗で前の plist に戻った"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "配置の失敗で一時ファイルが残らない"

setup_registered
echo 1 >"$LC/fail_bootstrap"
DAILY_PATH_PREFIX="$TMP/mvbin" FAKE_MV_FAIL="restore:daily.plist" daily register 07:00
assert_eq 1 "$RC" "前の plist を戻せないときの終了コード"
assert_text_has "$OUT" "前の plist を戻せませんでした（~/Library/LaunchAgents/local.x-dev-rss.daily.old.tmp に残っています）。いまは登録されていません" "前の plist を戻せないときの出力"

reset_daily
echo 1 >"$LC/fail_bootstrap"
daily register 07:00
assert_eq 1 "$RC" "前の登録が無いときの bootstrap の失敗の終了コード"
assert_text_has "$OUT" "登録できませんでした（launchctl の終了コード 37）。いまは登録されていません" "前の登録が無いときの出力"
assert_eq "" "$(agents_listing)" "前の登録が無いときは plist を残さない"

reset_daily
mkdir -p "$AGENTS"
daily plist 05:00
printf '%s\n' "$OUT" | grep -v '^注意:' >"$AGENTS/local.x-dev-rss.daily.plist"
unloaded_before=$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")
echo 1 >"$LC/fail_bootstrap"
rm -f "$LC/calls"
daily register 07:00
assert_eq 1 "$RC" "読み込まれていない前の plist があるときの失敗の終了コード"
assert_text_has "$OUT" "前の plist（05:00）はそのままで、前と同じく読み込まれていません" "読み込まれていない前の plist の出力"
assert_eq "$unloaded_before" "$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")" "読み込まれていない前の plist を戻した"
assert_eq "print bootstrap print" "$(verbs)" "読み込まれていなかった前の plist は読み込まない"

begin "DAILY-12 解除（未登録、登録済み、失敗）"
reset_daily
mkdir -p "$AGENTS" "$LOGS"
printf 'keep\n' >"$LOGS/run.log"
before_logs=$(ls -lA "$LOGS")
daily unregister
assert_eq 0 "$RC" "未登録の解除の終了コード"
assert_text_has "$OUT" "登録されていませんでした" "未登録の解除の出力"
assert_eq "print" "$(verbs)" "未登録の解除の呼び出し"
assert_eq "$before_logs" "$(ls -lA "$LOGS")" "未登録の解除で記録は変わらない"
assert_eq "" "$(agents_listing)" "未登録の解除で LaunchAgents は変わらない"
daily register 06:00
log_sha=$(sha_of "$LOGS/run.log")
rm -f "$LC/calls"
daily unregister
assert_eq 0 "$RC" "登録済みの解除の終了コード"
assert_text_has "$OUT" "解除しました" "解除の出力"
assert_eq "print bootout print" "$(verbs)" "解除の呼び出し"
assert_eq "" "$(agents_listing)" "解除で plist が消える"
assert_eq "$log_sha" "$(sha_of "$LOGS/run.log")" "解除で記録は変わらない"
daily register 06:00
touch "$LC/fail_bootout"
daily unregister
assert_eq 1 "$RC" "bootout の失敗の解除の終了コード"
assert_text_has "$OUT" "解除できませんでした（launchctl の終了コード 5）。登録は残っています" "解除の失敗の出力"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "解除の失敗で plist は消さない"
rm -f "$LC/fail_bootout"
touch "$LC/stuck"
daily unregister
assert_eq 1 "$RC" "外れないときの解除の終了コード"
assert_eq "local.x-dev-rss.daily.plist" "$(agents_listing)" "外れないときは plist を消さない"
rm -f "$LC/stuck"

begin "DAILY-13 試しの実行"
reset_daily
daily try
assert_eq 1 "$RC" "未登録の試しの実行の終了コード"
assert_text_has "$OUT" "登録されていません。先に登録してください" "未登録の試しの実行の出力"
daily register 06:00
printf '=== 開始 2026-11-11 08:00:00 +0900 実行 100 ===\n通知した件数: 0\n=== 終了 2026-11-11 08:00:09 +0900 終了コード 0 実行 100 ===\n' >>"$LOGS/run.log"
plist_sha=$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")
cat >"$LC/kick" <<EOF
printf '=== 開始 2026-11-12 10:00:00 +0900 実行 111 ===\n通知した件数: 1\n=== 終了 2026-11-12 10:00:30 +0900 終了コード 0 実行 111 ===\n' >>"$LOGS/run.log"
EOF
rm -f "$LC/calls"
daily try
assert_eq 0 "$RC" "試しの実行の終了コード"
assert_eq "$(printf '=== 開始 2026-11-12 10:00:00 +0900 実行 111 ===\n通知した件数: 1\n=== 終了 2026-11-12 10:00:30 +0900 終了コード 0 実行 111 ===')" "$OUT" "試しの実行はこの実行の行だけを出す"
assert_eq "print kickstart" "$(verbs)" "試しの実行の呼び出し"
assert_eq "kickstart gui/$(id -u)/local.x-dev-rss.daily" "$(sed -n 2p "$LC/calls")" "kickstart の引数（-k なし）"
assert_eq "$plist_sha" "$(sha_of "$AGENTS/local.x-dev-rss.daily.plist")" "試しの実行は plist を変えない"
rm -f "$LC/kick"
daily try --no-wait
assert_eq 0 "$RC" "--no-wait の終了コード"
assert_text_has "$OUT" "試しの実行を始めました" "--no-wait の出力"

begin "試しの実行が、動いている実行に合流したとき（D10）"
printf '=== 開始 2026-11-12 11:00:00 +0900 実行 222 ===\n' >>"$LOGS/run.log"
cat >"$LC/kick" <<EOF
printf '通知した件数: 2\n=== 終了 2026-11-12 11:00:40 +0900 終了コード 0 実行 222 ===\n' >>"$LOGS/run.log"
EOF
daily try
assert_eq 3 "$RC" "動いている実行に合流したときの終了コード"
assert_eq "試しの実行の前から動いていた実行に合流しました。新しい実行は始まっていません" "$(printf '%s\n' "$OUT" | sed -n 1p)" "合流した旨の行"
assert_eq "=== 開始 2026-11-12 11:00:00 +0900 実行 222 ===" "$(printf '%s\n' "$OUT" | sed -n 2p)" "合流した実行の開始の行"
assert_eq "=== 終了 2026-11-12 11:00:40 +0900 終了コード 0 実行 222 ===" "$(printf '%s\n' "$OUT" | sed -n 4p)" "合流した実行の終わりの行"

begin "控えた直後に終わった前の実行の終わりの行を、今回の実行と取り違えない"
printf '=== 開始 2026-11-12 12:00:00 +0900 実行 333 ===\n通知した件数: 0\n' >>"$LOGS/run.log"
cat >"$LC/kick" <<EOF
printf '=== 終了 2026-11-12 12:00:20 +0900 終了コード 0 実行 333 ===\n=== 開始 2026-11-12 12:00:21 +0900 実行 444 ===\n通知した件数: 1\n=== 終了 2026-11-12 12:00:50 +0900 終了コード 0 実行 444 ===\n' >>"$LOGS/run.log"
EOF
daily try
assert_eq 0 "$RC" "今回の実行の終了コード"
assert_eq "$(printf '=== 開始 2026-11-12 12:00:21 +0900 実行 444 ===\n通知した件数: 1\n=== 終了 2026-11-12 12:00:50 +0900 終了コード 0 実行 444 ===')" "$OUT" "今回の実行の行だけを出す"

begin "今回の実行の終わりの行は、識別子が同じものだけを数える"
cat >"$LC/kick" <<EOF
printf '=== 開始 2026-11-12 13:00:00 +0900 実行 555 ===\n=== 終了 2026-11-12 13:00:01 +0900 終了コード 0 実行 999 ===\n通知した件数: 0\n=== 終了 2026-11-12 13:00:30 +0900 終了コード 0 実行 555 ===\n' >>"$LOGS/run.log"
EOF
daily try
assert_eq 0 "$RC" "識別子で対応させたときの終了コード"
assert_eq "=== 終了 2026-11-12 13:00:30 +0900 終了コード 0 実行 555 ===" "$(printf '%s\n' "$OUT" | tail -n 1)" "識別子の同じ終わりの行まで出す"

begin "包みが開始の行を書く前の失敗（bash が run.sh を開けないなど）"
cat >"$LC/kick" <<EOF
printf '/bin/bash: $H/src/x-dev-rss/scripts/launchd/run.sh: Operation not permitted\n' >>"$LOGS/run.log"
EOF
daily try
assert_eq 1 "$RC" "開始の行の無い失敗の終了コード"
assert_text_has "$OUT" "試しの実行は、実行の記録に開始の行を書く前に失敗しました" "開始の行の無い失敗の旨"
assert_text_has "$OUT" "/bin/bash: ~/src/x-dev-rss/scripts/launchd/run.sh: Operation not permitted" "書き足された行をホームを ~ にして出す"
rm -f "$LC/kick"

begin "終わりの行の無い古い開始の行があっても、その包みが動いていなければ、開始の行の無い失敗を検知する"
sh -c 'exit 0' &
dead_pid=$!
wait "$dead_pid"
printf '=== 開始 2026-11-12 14:00:00 +0900 実行 %s ===\n通知した件数: 0\n' "$dead_pid" >>"$LOGS/run.log"
cat >"$LC/kick" <<EOF
printf '/bin/bash: $H/src/x-dev-rss/scripts/launchd/run.sh: Operation not permitted\n' >>"$LOGS/run.log"
EOF
daily try
assert_eq 1 "$RC" "古い未完了の開始の行があるときの、開始の行の無い失敗の終了コード"
assert_text_has "$OUT" "試しの実行は、実行の記録に開始の行を書く前に失敗しました" "古い未完了の開始の行があっても失敗を検知する"
rm -f "$LC/kick"

# ---------------------------------------------------------------- 秘匿値と、本物に触れていないこと

begin "DAILY-6 一時ディレクトリの全体（記録・plist・各コマンドの出力）に秘匿値の架空の値が無い"
for v in $FAKE_VALUES; do
  if grep -rqF -- "$v" "$TMP"; then fail "$v が出ている"; else pass; fi
done

begin "偽物が使われた（本物の launchctl を呼んでいない）"
if [ -s "$LC/calls" ]; then pass; else fail "偽物の launchctl が呼ばれていない"; fi

echo "daily.test.sh: 合格 $passes 件、不合格 $failures 件"
[ "$failures" -eq 0 ]
