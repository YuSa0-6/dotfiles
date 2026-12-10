#!/bin/sh
# rexco-watch.sh - サブタスクの完了・質問・停止を待ち、出たら状態を出力して exit 2 で終わる
# Claude Code の PostToolUse hook（async + asyncRewake）から Bash 呼び出しのたびに起動され、
# exit 2 でコーディネータを呼び戻す。起動の条件は、カレントに rexco の状態ディレクトリがあること
# （spawn の書き方に依らない）。無ければ何もせず exit 0。
# `--here` を付けると、stdin を読まずカレントをそのまま監視する（手動実行・検証用）。
#   exit 2: 対応が必要なタスクがある、または監視の時間切れ（出力が呼び戻しの本文になる）
#   exit 0: 監視対象がない、または既に別の監視が動いている
set -u

SCRIPT_DIR=$(CDPATH="" cd -- "$(dirname -- "$0")" && pwd)
REXCO="$SCRIPT_DIR/rexco.sh"
# hook の timeout（3600 秒）で黙って殺される前に、こちらから呼び戻す
LIMIT=${REXCO_WATCH_LIMIT:-3300}

if [ "${1:-}" != "--here" ]; then
  _cwd=$(jq -r '.cwd // empty' 2>/dev/null)
  [ -n "$_cwd" ] && cd "$_cwd" 2>/dev/null
fi

# rexco.sh の STATE_ROOT と同じ決め方（git 内は共通 .git 配下、外はカレント直下）
if _common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
  _state="$_common/rex-coordinator"
else
  _state="$PWD/.rex-coordinator"
fi
[ -d "$_state" ] || { rm -f "$_state.watch.seen"; exit 0; }

# 同じ状態ディレクトリを二重に監視しない。ロックは pid で持ち、作成は noclobber で原子的に行う
# （hook が同時に複数起動しても1本だけが取れる）。持ち主が死んでいれば取り直す。
_lock="$_state.watch.pid"
_take() { ( set -C; echo $$ > "$_lock" ) 2>/dev/null; }
if ! _take; then
  kill -0 "$(cat "$_lock" 2>/dev/null)" 2>/dev/null && exit 0
  rm -f "$_lock"; _take || exit 0
fi
trap 'rm -f "$_lock"' EXIT INT TERM

# 通知済みの状態（タスク・状態・rev）を覚え、同じものでは呼び戻さない。DONE は finish されるまで残るので、
# 人間の判断待ちなどで残っていても、以後の Bash 呼び出しのたびに同じ報告で起こされないようにする。
_seen="$_state.watch.seen"
_start=$(date +%s)
while :; do
  _out=$("$REXCO" wait 60)
  # 作業中・起動中・管理外以外の状態（DONE / NEEDS_DECISION / BLOCKED / UNREPORTED / EXITED / GONE など）
  _act=$(printf '%s\n' "$_out" | grep '^== ' | grep -vE '  (WORKING|STARTING|FOREIGN)  ' | sort)
  if [ -n "$_act" ] && [ "$_act" != "$(cat "$_seen" 2>/dev/null)" ]; then
    printf '%s\n' "$_act" > "$_seen"
    printf '%s\n' "$_out"
    exit 2
  fi
  # 作業中のタスクが残っていなければ、待つ相手がいない
  if ! printf '%s\n' "$_out" | grep -qE '^== .*  (WORKING|STARTING)  '; then
    [ -n "$_act" ] || rm -f "$_seen"
    exit 0
  fi
  if [ $(( $(date +%s) - _start )) -ge "$LIMIT" ]; then
    printf '%s\n' "$_out"
    echo "(監視を ${LIMIT} 秒で打ち切った。作業中のタスクが残っている。続けるなら rexco wait を run_in_background: true で呼ぶ)"
    exit 2
  fi
  # 通知済みの状態だけが返ってきたとき、wait が即座に戻って空回りしないようにする
  [ -n "$_act" ] && sleep 5
done
