#!/bin/sh
# rexco-watch.sh - サブタスクの完了・質問・停止を待ち、出たら状態を出力して exit 2 で終わる
# Claude Code の PostToolUse hook（async + asyncRewake）から起動され、exit 2 でコーディネータを呼び戻す。
# hook として呼ばれると stdin の JSON を読み、`rexco spawn` を実行した Bash 呼び出しだけを対象にする。
# `--here` を付けると、stdin を読まずカレントのリポジトリをそのまま監視する（手動実行・検証用）。
#   exit 2: 対応が必要なタスクがある（出力が呼び戻しの本文になる）
#   exit 0: 監視対象がない、または既に別の監視が動いている
set -u

SCRIPT_DIR=$(CDPATH="" cd -- "$(dirname -- "$0")" && pwd)
REXCO="$SCRIPT_DIR/rexco.sh"

if [ "${1:-}" != "--here" ]; then
  _in=$(cat)
  _cmd=$(printf '%s' "$_in" | jq -r '.tool_input.command // empty' 2>/dev/null)
  printf '%s' "$_cmd" | grep -Eq '(^|[[:space:];&|])(rexco|[^[:space:]]*/rexco\.sh)[[:space:]]+spawn[[:space:]]' || exit 0
  _cwd=$(printf '%s' "$_in" | jq -r '.cwd // empty' 2>/dev/null)
  [ -n "$_cwd" ] && cd "$_cwd" 2>/dev/null
fi

# 同じリポジトリで監視を二重に走らせない。ロックは pid で持ち、死んでいれば取り直す。
_common=$(git rev-parse --git-common-dir 2>/dev/null) || _common=.
_lock="$_common/rex-coordinator-watch.pid"
if [ -f "$_lock" ] && kill -0 "$(cat "$_lock" 2>/dev/null)" 2>/dev/null; then exit 0; fi
echo $$ > "$_lock"
trap 'rm -f "$_lock"' EXIT INT TERM

while :; do
  _out=$("$REXCO" wait)
  # 作業中・起動中・管理外以外の状態（DONE / NEEDS_DECISION / BLOCKED / UNREPORTED / EXITED / GONE など）
  if printf '%s\n' "$_out" | grep '^== ' | grep -qvE '  (WORKING|STARTING|FOREIGN)  '; then
    printf '%s\n' "$_out"
    exit 2
  fi
  # 作業中のタスクが残っていなければ、待つ相手がいない
  printf '%s\n' "$_out" | grep -qE '^== .*  (WORKING|STARTING)  ' || exit 0
done
