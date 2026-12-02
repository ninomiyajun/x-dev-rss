#!/bin/bash
# 毎日の自動の実行の登録・解除・試しの実行（計画 docs/exec-plans/active/2026-11-11-daily-auto-run.md の手順 3。ADR 0005）。
# 所有者が会話の入力欄で `! bash <リポジトリ>/scripts/launchd/daily.sh <下位のコマンド>` の形で打つ（エージェントは launchctl を実行しない）。
# 実行の記録のファイルの置き場は、このファイルの 1 か所だけで決める。秘匿値のファイルは開かない（有無だけを -f で確かめる）。
# set -x を使わない。macOS の /bin/bash（3.2）でも動く書き方にする。
#
# 試験用の差し替え（scripts/launchd/daily.test.sh）: X_DEV_RSS_LAUNCHCTL（launchctl）、X_DEV_RSS_AGENTS_DIR（plist の置き場）、
# X_DEV_RSS_LOG_DIR（実行の記録のディレクトリ）。

set -u

LABEL="local.x-dev-rss.daily"
LAUNCHCTL=${X_DEV_RSS_LAUNCHCTL:-/bin/launchctl}
AGENTS_DIR=${X_DEV_RSS_AGENTS_DIR:-$HOME/Library/LaunchAgents}
LOG_DIR=${X_DEV_RSS_LOG_DIR:-$HOME/Library/Logs/x-dev-rss}
LOG_FILE="$LOG_DIR/run.log"
PLIST="$AGENTS_DIR/$LABEL.plist"
NEW_TMP="$AGENTS_DIR/$LABEL.new.tmp"
OLD_TMP="$AGENTS_DIR/$LABEL.old.tmp"
DOMAIN="gui/$(id -u)"
SERVICE="$DOMAIN/$LABEL"
DEFAULT_TIME="08:00"
DEFAULT_CLAUDE="/opt/homebrew/bin/claude"
SECRETS_FILE="$HOME/.config/x-dev-rss/secrets.env"
# 外れるのを待つ回数（1 秒ごと）と、試しの実行の終わりを待つ回数（1 秒ごと）。
UNLOAD_TRIES=70
TRY_TRIES=600
# try が合流と決めるまでに見る回数と、開始の行の無いまま記録が増えたときに失敗と決めるまでに見る回数（1 秒ごと）。
MERGE_CHECKS=3
NO_START_CHECKS=5

USAGE="使い方: daily.sh register [HH:MM] [--state-dir <絶対パス>] | unregister | try [--no-wait] | plist [HH:MM] [--state-dir <絶対パス>] | state-dir | defaults"

REPO=$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)

usage_exit() {
  echo "$USAGE" >&2
  exit 2
}

# ホームの下のパスを ~ で始まる形にする。
tilde() {
  case "$1" in
    "$HOME") printf '%s\n' "~" ;;
    "$HOME"/*) printf '~%s\n' "${1#"$HOME"}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# XML の特殊な文字を置き換える。
xml_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' -e "s/'/\\&apos;/g"
}

# 権限の 8 進の 3 桁（GNU と BSD の stat の両方）。
mode_of() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null
}

# 記録の置き場の既定（src/index.ts の defaultOptions と同じ決め。daily.test.sh が一致を確かめる）。
default_state_dir() {
  local xdg=${XDG_STATE_HOME:-}
  case "$xdg" in
    /*) printf '%s\n' "$xdg/x-dev-rss" ;;
    *) printf '%s\n' "$HOME/.local/state/x-dev-rss" ;;
  esac
}

is_loaded() {
  "$LAUNCHCTL" print "$SERVICE" >/dev/null 2>&1
}

# 外れるのを待つ（print が 0 以外で終わるまで、1 秒ごとに最大 UNLOAD_TRIES 回）。外れたら 0。
wait_unloaded() {
  local i
  for ((i = 0; i < UNLOAD_TRIES; i++)); do
    if ! is_loaded; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# plist の起動の時刻を HH:MM で出す（このファイルが生成した形の plist だけを読む）。
plist_time() {
  awk '
    /<key>Hour<\/key>/ { getline; gsub(/[^0-9]/, ""); h = $0 }
    /<key>Minute<\/key>/ { getline; gsub(/[^0-9]/, ""); m = $0 }
    END { if (h != "" && m != "") printf "%02d:%02d\n", h, m }
  ' "$1" 2>/dev/null
}

# 解決（register と plist で共通）。結果は R_HOUR・R_MINUTE・R_TIME・R_NODE・R_CLAUDE・R_STATE に置く。
# 形の誤りは使い方の 1 行で終了コード 2、使えない環境はその旨の 1 行で終了コード 1。
resolve() {
  local time="" state="" seen_time=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --state-dir)
        [ $# -ge 2 ] || usage_exit
        state=$2
        shift 2
        ;;
      -*) usage_exit ;;
      *)
        [ -z "$seen_time" ] || usage_exit
        time=$1
        seen_time=1
        shift
        ;;
    esac
  done
  [ -n "$seen_time" ] || time=$DEFAULT_TIME
  local re='^([0-9]|[01][0-9]|2[0-3]):([0-5][0-9])$'
  if ! [[ "$time" =~ $re ]]; then
    usage_exit
  fi
  R_HOUR=$((10#${BASH_REMATCH[1]}))
  R_MINUTE=$((10#${BASH_REMATCH[2]}))
  R_TIME=$(printf '%02d:%02d' "$R_HOUR" "$R_MINUTE")
  if [ -n "$state" ]; then
    case "$state" in
      /*) ;;
      *) usage_exit ;;
    esac
    R_STATE=$state
  else
    R_STATE=$(default_state_dir)
  fi

  R_NODE=$(command -v node 2>/dev/null || true)
  case "$R_NODE" in
    /*) ;;
    *)
      echo "node が見つかりません（PATH に node の版 26 以上を入れてから登録してください）" >&2
      exit 1
      ;;
  esac
  local version major
  version=$("$R_NODE" --version 2>/dev/null || true)
  major=${version#v}
  major=${major%%.*}
  case "$major" in
    '' | *[!0-9]*) major=0 ;;
  esac
  if [ "$major" -lt 26 ]; then
    echo "node の版が 26 より古いか、版を読めません（見つかった node: $(tilde "$R_NODE")）" >&2
    exit 1
  fi

  R_CLAUDE=$(command -v claude 2>/dev/null || true)
  case "$R_CLAUDE" in
    /*) ;;
    *)
      if [ -x "$DEFAULT_CLAUDE" ]; then
        R_CLAUDE=$DEFAULT_CLAUDE
      else
        echo "claude が見つかりません（PATH にも $DEFAULT_CLAUDE にもありません）" >&2
        exit 1
      fi
      ;;
  esac

  # 依存の名前に依らずに見る: npm ci が作る node_modules/.package-lock.json があるか、node_modules が空でないか。
  if [ ! -f "$REPO/node_modules/.package-lock.json" ] && [ -z "$(ls -A "$REPO/node_modules" 2>/dev/null)" ]; then
    echo "依存が入っていません。先に npm ci を実行してください（リポジトリ: $(tilde "$REPO")）" >&2
    exit 1
  fi
  if [ ! -f "$SECRETS_FILE" ]; then
    echo "注意: 秘匿値のファイル $(tilde "$SECRETS_FILE") がありません。自動の実行は、置くまで失敗します（登録は続けます）" >&2
  fi
}

print_plist() {
  local run log node claude state
  run=$(xml_escape "$REPO/scripts/launchd/run.sh")
  log=$(xml_escape "$LOG_FILE")
  node=$(xml_escape "$R_NODE")
  claude=$(xml_escape "$R_CLAUDE")
  state=$(xml_escape "$R_STATE")
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>$run</string>
		<string>--node</string>
		<string>$node</string>
		<string>--claude</string>
		<string>$claude</string>
		<string>--state-dir</string>
		<string>$state</string>
		<string>--log</string>
		<string>$log</string>
	</array>
	<key>StartCalendarInterval</key>
	<dict>
		<key>Hour</key>
		<integer>$R_HOUR</integer>
		<key>Minute</key>
		<integer>$R_MINUTE</integer>
	</dict>
	<key>RunAtLoad</key>
	<false/>
	<key>ExitTimeOut</key>
	<integer>60</integer>
	<key>Umask</key>
	<integer>63</integer>
	<key>StandardOutPath</key>
	<string>$log</string>
	<key>StandardErrorPath</key>
	<string>$log</string>
</dict>
</plist>
EOF
}


# 外部のコマンドを動かし、その標準エラーのホームの下のパスを ~ で始まる形にして出す（終了コードはそのまま返す）。
quiet() {
  local err rc t='~'
  err=$("$@" 2>&1 >/dev/null)
  rc=$?
  if [ -n "$err" ]; then
    printf '%s\n' "${err//"$HOME"/$t}" >&2
  fi
  return "$rc"
}

make_log_dir() {
  (umask 077 && mkdir -p "$LOG_DIR")
}

make_log_file() {
  (umask 077 && : >>"$LOG_FILE")
}

# 実行の記録の準備（D20）。ディレクトリは 700、run.log は 600。あれば中身に触れず、権限だけを直す。
prepare_log() {
  local mode
  if [ ! -d "$LOG_DIR" ]; then
    if ! quiet make_log_dir; then
      echo "実行の記録のディレクトリ $(tilde "$LOG_DIR") を作れませんでした" >&2
      return 1
    fi
  else
    mode=$(mode_of "$LOG_DIR")
    if [ "$mode" != "700" ]; then
      if ! quiet chmod 700 "$LOG_DIR"; then
        echo "実行の記録のディレクトリ $(tilde "$LOG_DIR") の権限を 700 に直せませんでした" >&2
        return 1
      fi
      echo "実行の記録のディレクトリ $(tilde "$LOG_DIR") の権限を 700 に直しました（${mode:-不明} だった）"
    fi
  fi
  if [ ! -e "$LOG_FILE" ]; then
    if ! quiet make_log_file; then
      echo "実行の記録のファイル $(tilde "$LOG_FILE") を作れませんでした" >&2
      return 1
    fi
  else
    mode=$(mode_of "$LOG_FILE")
    if [ "$mode" != "600" ]; then
      if ! quiet chmod 600 "$LOG_FILE"; then
        echo "実行の記録のファイル $(tilde "$LOG_FILE") の権限を 600 に直せませんでした" >&2
        return 1
      fi
      echo "実行の記録のファイル $(tilde "$LOG_FILE") の権限を 600 に直しました（${mode:-不明} だった）"
    fi
  fi
  return 0
}

# リポジトリが macOS の保護する置き場（~/Documents・~/Desktop・~/Downloads）の下にあれば 0。リンクを解決した実体のパスで判定する。
in_protected_place() {
  local repo_real home_real place
  repo_real=$(cd "$REPO" 2>/dev/null && pwd -P) || return 1
  home_real=$(cd "$HOME" 2>/dev/null && pwd -P) || return 1
  for place in Documents Desktop Downloads; do
    case "$repo_real/" in
      "$home_real/$place/"*) return 0 ;;
    esac
  done
  return 1
}

# 登録の置き換えの途中の状態（cmd_register と restore_and_exit が使う）。
WAS_LOADED=""
OLD_TIME=""
SAVED=""
PLACED=""

# 前の登録を外した後の失敗をすべてここで扱う（D26）。新しい登録が読み込まれていれば外し、前の plist を戻し、前に読み込まれていたなら
# 読み込み直す。出す文言は、戻した後の実際の状態に合わせる。$1: 失敗の理由（句点なし）。必ず終了コード 1 で終わる。
restore_and_exit() {
  local reason=$1 rc
  quiet rm -f "$NEW_TMP"
  if is_loaded; then
    rc=0
    "$LAUNCHCTL" bootout "$SERVICE" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 0 ] || ! wait_unloaded; then
      echo "${reason}。新しい plist が読み込まれたまま外せません。daily.sh unregister を打ってから、登録し直してください" >&2
      exit 1
    fi
  fi
  if [ -n "$PLACED" ]; then
    quiet rm -f "$PLIST"
  fi
  if [ -n "$SAVED" ]; then
    if ! quiet mv -f "$OLD_TMP" "$PLIST"; then
      echo "${reason}。前の plist を戻せませんでした（$(tilde "$OLD_TMP") に残っています）。いまは登録されていません" >&2
      exit 1
    fi
  fi
  local old_label="${OLD_TIME:-時刻は不明}"
  if [ ! -f "$PLIST" ]; then
    echo "${reason}。いまは登録されていません" >&2
    exit 1
  fi
  if [ -z "$WAS_LOADED" ]; then
    echo "${reason}。前の plist（${old_label}）はそのままで、前と同じく読み込まれていません" >&2
    exit 1
  fi
  rc=0
  "$LAUNCHCTL" bootstrap "$DOMAIN" "$PLIST" >/dev/null 2>&1 || rc=$?
  if is_loaded; then
    echo "${reason}。前の登録（${old_label}）に戻しました" >&2
    exit 1
  fi
  echo "${reason}。いまは読み込まれていません。前の plist（${old_label}）は残したので、次のログインで読み込まれます。止めるときは daily.sh unregister を打ってください" >&2
  exit 1
}

cmd_register() {
  resolve "$@"
  if in_protected_place; then
    echo "リポジトリ $(tilde "$REPO") は macOS が保護する置き場（~/Documents・~/Desktop・~/Downloads）の下にあります。launchd から起動した /bin/bash はそこを読めないので、保護されない置き場（例: ~/src）の clone から登録してください" >&2
    exit 1
  fi
  prepare_log || exit 1
  if ! quiet mkdir -p "$AGENTS_DIR"; then
    echo "$(tilde "$AGENTS_DIR") を作れませんでした" >&2
    exit 1
  fi
  if ! print_plist >"$NEW_TMP"; then
    quiet rm -f "$NEW_TMP"
    echo "plist を書けませんでした" >&2
    exit 1
  fi
  if command -v plutil >/dev/null 2>&1; then
    if ! plutil -lint "$NEW_TMP" >/dev/null 2>&1; then
      quiet rm -f "$NEW_TMP"
      echo "生成した plist が plutil -lint を通りませんでした" >&2
      exit 1
    fi
  fi

  if [ -f "$PLIST" ]; then
    OLD_TIME=$(plist_time "$PLIST")
  fi
  if is_loaded; then
    WAS_LOADED=1
    local rc=0
    "$LAUNCHCTL" bootout "$SERVICE" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
      quiet rm -f "$NEW_TMP"
      echo "登録を置き換えられませんでした（launchctl の終了コード ${rc}）。前の登録はそのままです" >&2
      exit 1
    fi
    if ! wait_unloaded; then
      quiet rm -f "$NEW_TMP"
      echo "前の登録が外れません。いまの状態は daily.sh try か次の時刻の記録で確かめてください" >&2
      exit 1
    fi
  fi

  # ここから後の失敗は、すべて restore_and_exit を通る。
  if [ -f "$PLIST" ]; then
    quiet mv -f "$PLIST" "$OLD_TMP" || restore_and_exit "前の plist を退避できませんでした"
    SAVED=1
  fi
  quiet mv -f "$NEW_TMP" "$PLIST" || restore_and_exit "plist を置けませんでした"
  PLACED=1

  local brc=0
  "$LAUNCHCTL" bootstrap "$DOMAIN" "$PLIST" >/dev/null 2>&1 || brc=$?
  if [ "$brc" -ne 0 ]; then
    restore_and_exit "登録できませんでした（launchctl の終了コード ${brc}）"
  fi
  if ! is_loaded; then
    restore_and_exit "登録できませんでした（launchctl は成功を返しましたが、読み込まれていません）"
  fi
  quiet rm -f "$OLD_TMP"
  echo "登録しました。起動の時刻: ${R_TIME}（毎日）。実行の記録: $(tilde "$LOG_FILE")"
  echo "使うリポジトリ: $(tilde "$REPO")。通知済みの記録の置き場: $(tilde "$R_STATE")"
  echo "登録の直後には実行しません。いますぐ試すときは daily.sh try を打ってください"
  echo "macOS が「バックグラウンド項目が追加されました」の通知を出すことがあります。「システム設定」の「一般」の「ログイン項目と機能拡張」で、バックグラウンドでの実行を許可したままにしてください"
  exit 0
}

cmd_unregister() {
  [ $# -eq 0 ] || usage_exit
  if is_loaded; then
    local rc=0
    "$LAUNCHCTL" bootout "$SERVICE" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "解除できませんでした（launchctl の終了コード ${rc}）。登録は残っています" >&2
      exit 1
    fi
    if ! wait_unloaded; then
      echo "解除できませんでした（登録が外れません）。登録は残っています" >&2
      exit 1
    fi
  elif [ ! -e "$PLIST" ]; then
    echo "登録されていませんでした（何も変えていません）"
    exit 0
  fi
  if [ -e "$PLIST" ] && ! quiet rm -f "$PLIST"; then
    echo "登録は外しましたが、$(tilde "$PLIST") を消せませんでした" >&2
    exit 1
  fi
  echo "解除しました。実行の記録（$(tilde "$LOG_FILE")）と通知済みの記録は消していません"
  exit 0
}

# 実行の記録の、控えたバイト数（$1）より後の様子を 1 行で出す。開始の行と終わりの行は、末尾の「実行 <識別子> ===」で対応させる。
#   done <開始の行の番号> <終わりの行の番号>: 控えより後に始まった実行が終わった
#   started: 控えより後に始まった実行が、まだ終わっていない
#   merged <開始の行の番号> <終わりの行の番号>: 控えより前から動いていた実行が控えより後に終わり、その後に始まった実行は無い
#   none [<控えより前に終わっていない実行の識別子> ...]: 控えより後に開始の行も、前からの実行の終わりの行も無い
find_run() {
  LC_ALL=C awk -v off="$1" '
    function run_id() { return ($(NF - 2) == "実行") ? $(NF - 1) : "" }
    { at = pos; pos += length($0) + 1 }
    /^=== 開始 / {
      id = run_id()
      if (at < off) { if (id != "") opened[id] = NR }
      else if (newstart == "") { newstart = NR; newid = id }
    }
    /^=== 終了 [0-9]/ {
      id = run_id()
      if (at < off) { if (id != "") delete opened[id] }
      else if (newstart != "" && id != "" && id == newid) { finished = NR; exit }
      else if (newstart == "" && id != "" && (id in opened)) { ms = opened[id]; me = NR }
    }
    END {
      if (finished != "") print "done", newstart, finished
      else if (newstart != "") print "started"
      else if (ms != "") print "merged", ms, me
      else { u = "none"; for (k in opened) u = u " " k; print u }
    }
  ' "$LOG_FILE" 2>/dev/null
}

cmd_try() {
  local wait_for=1
  while [ $# -gt 0 ]; do
    case "$1" in
      --no-wait) wait_for="" ;;
      *) usage_exit ;;
    esac
    shift
  done
  if ! is_loaded; then
    echo "登録されていません。先に登録してください" >&2
    exit 1
  fi
  local size=0
  if [ -f "$LOG_FILE" ]; then
    size=$(wc -c <"$LOG_FILE" | tr -d ' ')
  fi
  local rc=0
  "$LAUNCHCTL" kickstart "$SERVICE" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "試しの実行を始められませんでした（launchctl の終了コード ${rc}）" >&2
    exit 1
  fi
  if [ -z "$wait_for" ]; then
    echo "試しの実行を始めました。結果は $(tilde "$LOG_FILE") で確かめてください"
    exit 0
  fi
  local i state rest a b id unfinished now_size no_start=0 merged_seen=0 t='~'
  for ((i = 0; i < TRY_TRIES; i++)); do
    read -r state rest <<EOF
$(find_run "$size")
EOF
    a=${rest%% *}
    b=${rest#* }
    case "$state" in
      done)
        sed -n "${a},${b}p" "$LOG_FILE"
        exit 0
        ;;
      merged)
        # 前からの実行の終わりの後に、今回の実行が始まることがある（控えた直後に前の実行が終わった場合）。数秒見てから合流と決める。
        merged_seen=$((merged_seen + 1))
        if [ "$merged_seen" -ge "$MERGE_CHECKS" ]; then
          echo "試しの実行の前から動いていた実行に合流しました。新しい実行は始まっていません"
          sed -n "${a},${b}p" "$LOG_FILE"
          exit 3
        fi
        ;;
      none)
        # 終わっていない実行のうち、包みのプロセスがまだ動いているものがあるときだけ、前から動いている実行があるとみなす
        # （包みごと止められた古い開始の行で、開始の行の無い失敗の判定が効かなくならないように。pid の使い回しで誤ると上限まで待つだけ）。
        unfinished=0
        for id in $rest; do
          case "$id" in
            "" | *[!0-9]*) ;;
            *) if kill -0 "$id" 2>/dev/null; then unfinished=1; fi ;;
          esac
        done
        now_size=$(wc -c <"$LOG_FILE" 2>/dev/null | tr -d ' ')
        # 前から動いている実行が無いのに、開始の行の無いまま記録が増えたら、包みが動く前の失敗（bash が run.sh を開けないなど）とみなす。
        if [ "$unfinished" = 0 ] && [ "${now_size:-0}" -gt "$size" ]; then
          no_start=$((no_start + 1))
          if [ "$no_start" -ge "$NO_START_CHECKS" ]; then
            local added
            added=$(tail -c +"$((size + 1))" "$LOG_FILE")
            echo "試しの実行は、実行の記録に開始の行を書く前に失敗しました。書き足された行:" >&2
            printf '%s\n' "${added//"$HOME"/$t}" >&2
            exit 1
          fi
        fi
        ;;
    esac
    sleep 1
  done
  echo "まだ終わっていません。実行の記録 $(tilde "$LOG_FILE") を見てください" >&2
  exit 1
}

cmd_plist() {
  resolve "$@"
  print_plist
}

[ $# -ge 1 ] || usage_exit
sub=$1
shift
case "$sub" in
  register) cmd_register "$@" ;;
  unregister) cmd_unregister "$@" ;;
  try) cmd_try "$@" ;;
  plist) cmd_plist "$@" ;;
  state-dir)
    [ $# -eq 0 ] || usage_exit
    default_state_dir
    ;;
  defaults)
    # 試験用: アプリの既定値と比べる 3 つ（記録の置き場、claude のパス、秘匿値のファイル）を出す。
    [ $# -eq 0 ] || usage_exit
    echo "state-dir=$(default_state_dir)"
    echo "claude=$DEFAULT_CLAUDE"
    echo "secrets=$SECRETS_FILE"
    ;;
  *) usage_exit ;;
esac
