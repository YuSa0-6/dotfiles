#!/bin/sh
# rexco-watch.sh - サブタスクの完了・質問・停止を待ち、出たら状態を出力して exit 2 で終わる
# Claude Code の PostToolUse hook（async + asyncRewake）から Bash 呼び出しのたびに起動され、
# exit 2 でコーディネータを呼び戻す。起動の条件は、カレントに rexco の状態ディレクトリがあり、
# 自分がそのタスクの持ち主（コーディネータ）であること。それ以外は何もせず exit 0。
# `--here` を付けると、stdin を読まず持ち主の判定もせず、カレントをそのまま監視する（手動実行・検証用）。
#   exit 2: 対応が必要なタスクがある / 状態を取得できない / 監視の時間切れ（出力が呼び戻しの本文になる）
#   exit 0: 監視対象がない、持ち主ではない、または既に別の監視が動いている
set -u

SCRIPT_DIR=$(CDPATH="" cd -- "$(dirname -- "$0")" && pwd)
REXCO=${REXCO_BIN:-$SCRIPT_DIR/rexco.sh}
# hook の timeout（3600 秒）で黙って殺される前に、こちらから呼び戻す
LIMIT=${REXCO_WATCH_LIMIT:-3300}
WAIT=${REXCO_WATCH_WAIT:-60}     # rexco wait 1 回の長さ（秒）
FAILS=${REXCO_WATCH_FAILS:-3}    # 状態を取得できない回数がこれに達したら呼び戻す
RETRY_SLEEP=${REXCO_WATCH_RETRY_SLEEP:-5}

# 2 周目: ロックを握った lockf / flock の配下で、本体が実行される
_hook=0
if [ "${REXCO_WATCH_LOCKED:-}" != 1 ] && [ "${1:-}" != "--here" ]; then
  _hook=1
  _cwd=$(jq -r '.cwd // empty' 2>/dev/null)
  [ -n "$_cwd" ] && cd "$_cwd" 2>/dev/null
fi

# rexco.sh の STATE_ROOT と同じ決め方（REXCO_STATE > git の共通 .git 配下 > カレント直下）
if _common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
  _state="$_common/rex-coordinator"
else
  _state="$PWD/.rex-coordinator"
fi
_state=${REXCO_STATE:-$_state}
_seen="$_state.watch.seen"
[ -d "$_state" ] || { rm -f "$_seen"; exit 0; }
ls -d "$_state"/*/ >/dev/null 2>&1 || { rm -f "$_seen"; exit 0; }   # タスクが1つも無い（同名の再利用を抑止しないよう履歴も捨てる）

if [ "${REXCO_WATCH_LOCKED:-}" != 1 ]; then
  # hook の呼び出し元が持ち主でなければ監視しない。サブ自身（REX_BLOCK がタスクの block）や、
  # 別のコーディネータ（タスクに記録された parent が自分ではない）に通知を取られないようにする。
  if [ "$_hook" = 1 ] && [ -n "${REX_BLOCK:-}" ]; then
    cat "$_state"/*/meta 2>/dev/null | grep -qxF "block=$REX_BLOCK" && exit 0
    _parents=$(cat "$_state"/*/meta 2>/dev/null | sed -n 's/^parent=//p' | grep -v '^$' | sort -u)
    if [ -n "$_parents" ] && ! printf '%s\n' "$_parents" | grep -qxF "$REX_BLOCK"; then exit 0; fi
  fi
  # 状態ディレクトリごとに監視は1本。ロックはカーネルが持つので、強制終了や PID の再利用で残らない。
  # 内側には外側の PID を渡す。外側が TERM / KILL で消えた後の孤児は、通知を消費せず終わる。
  _lockfile="$_state.watch.lock"
  _locker=""
  if command -v lockf >/dev/null 2>&1; then _locker="lockf -t 0"; _busy=75
  elif command -v flock >/dev/null 2>&1; then _locker="flock -n"; _busy=1; fi
  if [ -n "$_locker" ]; then
    _lk=""; rm -f "$_seen.pending"   # 前の孤児が残した未確定の通知は捨てる
    trap '[ -n "$_lk" ] && { pkill -TERM -P "$_lk" 2>/dev/null; kill "$_lk" 2>/dev/null; }; exit 143' INT TERM
    REXCO_WATCH_OWNER=$$ REXCO_WATCH_LOCKED=1 $_locker "$_lockfile" "$0" --here &
    _lk=$!; wait "$_lk"; _rc=$?
    # 内側が出した通知は、生きている外側がここで初めて通知済みにする（外側が消えていれば残らない）
    if [ "$_rc" = 2 ] && [ -f "$_seen.pending" ]; then mv -f "$_seen.pending" "$_seen"; fi
    rm -f "$_seen.pending"
    [ "$_rc" = "$_busy" ] && exit 0   # 既に別の監視が持っている
    exit "$_rc"
  fi
  # lockf も flock も無い環境では、ロック無しで続ける（二重に起こされる可能性がある）
fi

_tmp=$(mktemp "${TMPDIR:-/tmp}/rexco-watch.XXXXXX") || exit 1
_c=""
trap 'rm -f "$_tmp" "$_tmp.err"' EXIT
# 子（rexco wait とその配下）を待っている間でも、TERM / INT ですぐ止めて終わる
trap '[ -n "$_c" ] && { pkill -TERM -P "$_c" 2>/dev/null; kill "$_c" 2>/dev/null; }; exit 143' INT TERM
# 外側（hook）が消えていたら、通知を消費する前に黙って終わる
_orphan() { [ -n "${REXCO_WATCH_OWNER:-}" ] && ! kill -0 "$REXCO_WATCH_OWNER" 2>/dev/null; }

_start=$(date +%s); _fail=0
while :; do
  "$REXCO" wait "$WAIT" >"$_tmp" 2>"$_tmp.err" &
  _c=$!; wait "$_c"; _c=""
  _orphan && exit 0
  _out=$(cat "$_tmp")

  # 状態を取得できない（Rex との通信失敗など）。黙って終わらず、続くようなら監視不能を知らせる。
  if [ -z "$_out" ]; then
    _fail=$((_fail + 1))
    if [ "$_fail" -ge "$FAILS" ]; then
      echo "(rexco wait が ${_fail} 回続けて状態を返さなかった。監視を止める。rexco status を実行して確認する)"
      cat "$_tmp.err"
      exit 2
    fi
    sleep "$RETRY_SLEEP"; continue
  fi
  _fail=0

  # 状態は `== <task>  <STATE>  rev=<REV>  (<詳細>)` の2〜4列目だけを識別に使う（詳細欄は含めない）。
  # 作業中・起動中・管理外以外（DONE / NEEDS_DECISION / BLOCKED / UNREPORTED / EXITED / GONE など）が対象。
  _keys=$(printf '%s\n' "$_out" | awk '$1=="==" && $3!="WORKING" && $3!="STARTING" && $3!="FOREIGN" {print $2, $3, $4}' | sort)
  # 通知済みの（タスク・状態・rev）に無いものが出たときだけ起こす。DONE が finish まで残っても、
  # 別のタスクを片付けても、同じ報告では起こさない。
  if [ -f "$_seen" ]; then _new=$(printf '%s\n' "$_keys" | grep -vxFf "$_seen"); else _new=$_keys; fi
  if [ -n "$_new" ]; then
    # 外側がある場合は、外側が終了コード 2 を受けてから通知済みにする（孤児が先に消費しない）
    if [ -n "${REXCO_WATCH_OWNER:-}" ]; then printf '%s\n' "$_keys" > "$_seen.pending"; else printf '%s\n' "$_keys" > "$_seen"; fi
    printf '%s\n' "$_out"
    exit 2
  fi
  [ -n "$_keys" ] && printf '%s\n' "$_keys" > "$_seen"

  # 作業中のタスクが残っていなければ、待つ相手がいない
  if ! printf '%s\n' "$_out" | awk '$1=="==" && ($3=="WORKING" || $3=="STARTING") {f=1} END{exit !f}'; then
    [ -n "$_keys" ] || rm -f "$_seen"
    exit 0
  fi
  if [ $(( $(date +%s) - _start )) -ge "$LIMIT" ]; then
    printf '%s\n' "$_out"
    echo "(監視を ${LIMIT} 秒で打ち切った。作業中のタスクが残っている。続けるなら rexco wait を run_in_background: true で呼ぶ)"
    exit 2
  fi
  # 通知済みの状態だけが返ってきたとき、wait が即座に戻って空回りしないようにする
  [ -n "$_keys" ] && sleep 5
done
