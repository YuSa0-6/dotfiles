#!/bin/sh
# rexco.sh - rexco スキルのヘルパー。使い方は SKILL.md を参照。
#   spawn [--wt] TASK -- CLI [ARGS...]   依頼内容は標準入力（空なら前回の依頼を再利用）
#   status                               全タスクの状態と結果を表示
#   observe TASK BLOCK                   起動元専用。状態と rev だけを読み取る
#   wait [SECONDS]                       対応が必要なタスクが出るまで待って status を表示（既定 300 秒）
#   peek TASK [LINES]                    サブの画面末尾を表示（診断用）
#   send TASK REV TEXT...                入力待ちのサブへ1行送信（REV 不一致・未送信の下書きがあれば送らない）
#   nudge TASK REV                       報告規約どおり result.md を書くよう促す
#   key TASK REV KEY...                  BLOCKED のサブへキーを送る（enter=承認 / escape=拒否）
#   interrupt TASK                       作業中のサブを escape で中断する
#   finish [--merge|--discard] [--abort] TASK   Window・worktree・ブランチ・状態を片付ける
set -u
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

die() { echo "rexco: $*" >&2; exit "${RC:-1}"; }
for c in rex jq git; do command -v "$c" >/dev/null 2>&1 || die "$c が必要です"; done

if git rev-parse --git-dir >/dev/null 2>&1; then
  ROOT=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
  TOP=$(git rev-parse --show-toplevel)
  STATE_ROOT="$(git rev-parse --path-format=absolute --git-common-dir)/rex-coordinator"
else
  ROOT=""; TOP=""; STATE_ROOT="$PWD/.rex-coordinator"
fi
STATE_ROOT=${REXCO_STATE:-$STATE_ROOT}
WJSON=""

valid_task() { case "$1" in ""|-*|*[!abcdefghijklmnopqrstuvwxyz0123456789-]*) return 1 ;; esac; [ "${#1}" -le 40 ]; }
need_task() { valid_task "${1:-}" || die "TASK は英小文字・数字・ハイフンのみ（40 文字以内）: '${1:-}'"; }
meta() { sed -n "s/^$2=//p" "$STATE_ROOT/$1/meta" 2>/dev/null | head -n 1; }
mtime() { date -r "$1" +%s 2>/dev/null || echo 0; }
wt_path() { echo "$(dirname "$ROOT")/.worktrees/$(basename "$ROOT")-$1"; }
load_windows() { WJSON=$(rex window ls --json) || die "rex window ls に失敗しました（Rex セッション内で実行してください）"; }

# TASK -> WIN BLK（Window が無ければ空）
find_block() {
  WIN=""; BLK=""
  _b=$(meta "$1" block); [ -n "$_b" ] || return 0
  WIN=$(printf '%s' "$WJSON" | jq -r --arg b "$_b" '.windows[] | select(any(.layers[].blocks[]; .block_id == $b)) | .window_id' | head -n 1)
  [ -n "$WIN" ] && BLK=$_b
  return 0
}

alive() { [ "$(rex block call -b "$1" process 2>/dev/null | jq -r 'if .child then 1 else 0 end' 2>/dev/null)" = 1 ]; }
record() { rex block call -b "$1" program_status 2>/dev/null | jq -c '(.records // []) | (map(select((.id // "") == ""))[0] // .[0] // {})' 2>/dev/null; }

# TASK -> ST DETAIL REV WIN BLK STATE UPD
probe() {
  find_block "$1"
  _dir="$STATE_ROOT/$1"; _res="$_dir/result.md"; DETAIL=""; REV="-"; STATE=""; UPD=""
  _head=""; [ -f "$_res" ] && _head=$(sed -n '1{s/[[:space:]]*$//;p;}' "$_res")
  if [ -d "$_dir/pending" ]; then
    ST=$(sed -n 1p "$_dir/pending/state" 2>/dev/null); REV=$(sed -n 2p "$_dir/pending/state" 2>/dev/null)
    case "$ST" in NEEDS_DECISION|DONE|UNREPORTED) ;; *)
      _report="$_dir/result.md"
      [ ! -f "$_dir/pending/result.md" ] || _report="$_dir/pending/result.md"
      [ -f "$_report" ] || _report="$_dir/result.prev"
      ST=$(sed -n 1p "$_report" 2>/dev/null)
      case "$ST" in NEEDS_DECISION|DONE) ;; *) ST=UNREPORTED ;; esac ;;
    esac
    [ -n "$REV" ] || REV="-"
    if [ "${2:-}" = observe ]; then ST=UNKNOWN; REV=-; fi
    DETAIL="送信の受理不明。再送せず確認してください"; return 0
  fi
  if [ -z "$BLK" ]; then
    if [ "$_head" = DONE ]; then ST=DONE; DETAIL="Window なし"; else ST=GONE; DETAIL="Window なし result=${_head:-none}"; fi
    return 0
  fi
  _proc=$(rex block call -b "$BLK" process 2>/dev/null)
  if [ "${2:-}" = observe ]; then
    printf '%s' "$_proc" | jq -e 'type == "object"' >/dev/null || die "process の確認に失敗しました"
  fi
  if [ "$(printf '%s' "$_proc" | jq -r 'if .child then 1 else 0 end' 2>/dev/null)" != 1 ]; then
    _code=$(printf '%s' "$_proc" | jq -r '.last_exit.exit_code // "?"' 2>/dev/null)
    if [ "$_head" = DONE ]; then ST=DONE; DETAIL="CLI 終了済み exit=$_code"; else ST=EXITED; DETAIL="CLI 終了 exit=$_code result=${_head:-none}"; fi
    return 0
  fi
  _rec=$(record "$BLK")
  if [ "${2:-}" = observe ] && [ -z "$_rec" ]; then die "program_status の確認に失敗しました"; fi
  [ -n "$_rec" ] || _rec='{}'
  STATE=$(printf '%s' "$_rec" | jq -r '.state // "none"')
  UPD=$(printf '%s' "$_rec" | jq -r '.updated_at // ""')
  _kind=$(printf '%s' "$_rec" | jq -r '.kind // ""')
  _msg=$(printf '%s' "$_rec" | jq -r '.msg // ""' | tr '\n\r' '  ')   # 詳細が状態行を偽装できないよう1行にする
  _age=$(( $(date +%s) - $(mtime "$_dir/meta") ))
  case "$STATE" in
    working) ST=WORKING; DETAIL=$_msg ;;
    blocked) ST=BLOCKED; DETAIL="kind=${_kind:-?}: $_msg" ;;
    *)
      if [ -n "$_head" ]; then
        _m=$(mtime "$_res"); _su=$(sed -n 1p "$_dir/seen" 2>/dev/null); _sm=$(sed -n 2p "$_dir/seen" 2>/dev/null)
        if [ -n "$_sm" ] && [ "$_sm" = "$_m" ] && [ "$_su" != "$UPD" ]; then
          ST=UNREPORTED; DETAIL="result.md が前のターンのまま（人間が直接対応した可能性）"
        else
          [ "${2:-}" = observe ] || printf '%s\n%s\n' "$UPD" "$_m" > "$_dir/seen"
          case "$_head" in
            DONE|NEEDS_DECISION) ST=$_head ;;
            *) ST=UNREPORTED; DETAIL="result.md の1行目が不正: $_head" ;;
          esac
        fi
      elif [ "$_age" -lt 30 ]; then ST=STARTING
      elif [ "$STATE" = none ]; then ST=WORKING; DETAIL="状態通知なし（result.md 待ち）"
      else ST=UNREPORTED; DETAIL="state=$STATE で停止中だが result.md がない"
      fi ;;
  esac
  REV=$( { printf '%s|%s|%s|%s|' "$STATE" "$UPD" "$_kind" "$_msg"; cat "$_res" 2>/dev/null; } | cksum | cut -d' ' -f1)
  return 0
}

tasks() { [ -d "$STATE_ROOT" ] && for _d in "$STATE_ROOT"/*/; do [ -d "$_d" ] && basename "$_d"; done; return 0; }

owned() {
  need_task "${1:-}"
  [ -n "${REX_BLOCK:-}" ] && [ -n "${2:-}" ] &&
    [ ! -L "$STATE_ROOT/$1" ] && [ ! -L "$STATE_ROOT/$1/meta" ] &&
    [ "$(meta "$1" origin)" = "$(pwd -P)" ] &&
    [ "$(meta "$1" parent)" = "$REX_BLOCK" ] && [ "$(meta "$1" block)" = "$2" ] ||
    RC=4 die '起動元または担当が一致しません'
}

cmd_observe() {
  owned "$@"
  load_windows
  probe "$1" observe
  owned "$@"
  if [ -d "$STATE_ROOT/$1/pending" ]; then ST=UNKNOWN; REV=-; fi
  printf '%s %s\n' "$ST" "$REV"
}

tree_id() {
  _path=$(wt_path "$1")
  [ -n "$ROOT" ] && [ -d "$_path" ] && [ "$(cd "$_path" && pwd -P)" = "$_path" ] &&
    [ -f "$_path/.git" ] && [ ! -L "$_path/.git" ] || return 1
  _common=$(git rev-parse --path-format=absolute --git-common-dir) || return 1
  _git=$(git -C "$_path" rev-parse --absolute-git-dir) || return 1
  [ "$(dirname "$_git")" = "$_common/worktrees" ] && [ ! -L "$_git" ] &&
    [ "$(cat "$_git/gitdir")" = "$_path/.git" ] &&
    [ "$(git -C "$_path" rev-parse --show-toplevel)" = "$_path" ] &&
    [ "$(git -C "$_path" rev-parse --path-format=absolute --git-common-dir)" = "$_common" ] &&
    [ "$(git -C "$_path" symbolic-ref -q HEAD)" = "refs/heads/rex/$1" ] || return 1
  # Bind the checkout to this launch, even if Git later reuses the path and branch.
  if [ "$(uname)" = Darwin ]; then
    stat -f '%d:%i:%B' "$_path" "$_path/.git" "$_git"
  else
    stat -c '%d:%i:%W' "$_path" "$_path/.git" "$_git"
  fi
}

cmd_worktree() {
  owned "$@"
  [ "$(meta "$1" wt)" = 1 ] && [ "$(meta "$1" cwd)" = "$(wt_path "$1")" ] || exit 1
  _id=$(tree_id "$1") || exit 1
  [ "$(meta "$1" tree)" = "$(printf '%s' "$_id" | tr '\n' ',')" ] || exit 1
  owned "$@"
  wt_path "$1"
}

cmd_status() {
  load_windows; _known=""
  for _t in $(tasks); do
    probe "$_t"; _known="$_known $(meta "$_t" block)"
    echo "== $_t  $ST  rev=$REV${DETAIL:+  ($DETAIL)}"
    echo "   block=${BLK:--} window=${WIN:--} cwd=$(meta "$_t" cwd)"
    case "$ST" in DONE|NEEDS_DECISION)
      _report="$STATE_ROOT/$_t/result.md"
      [ ! -f "$STATE_ROOT/$_t/pending/result.md" ] || _report="$STATE_ROOT/$_t/pending/result.md"
      if [ ! -f "$_report" ] && [ -d "$STATE_ROOT/$_t/pending" ]; then _report="$STATE_ROOT/$_t/result.prev"; fi
      [ ! -f "$_report" ] || sed -e '1d' -e 's/^/   | /' "$_report" ;;
    esac
  done
  printf '%s' "$WJSON" | jq -r '.windows[] | select(.label | startswith("sub-")) | "\(.label)\t\(.window_id)\t\([.layers[].blocks[].block_id] | join(" "))"' |
    while IFS="$(printf '\t')" read -r _l _w _bs; do
      _own=0; for _b in $_bs; do case " $_known " in *" $_b "*) _own=1 ;; esac; done
      [ "$_own" = 1 ] || echo "== ${_l#sub-}  FOREIGN  window=$_w  (このスキルの管理外。操作しない)"
    done
  if [ -n "$ROOT" ]; then
    git worktree list --porcelain | sed -n 's|^branch refs/heads/rex/||p' | while read -r _t; do
      [ -d "$STATE_ROOT/$_t" ] || echo "== $_t  ORPHAN_WT  path=$(wt_path "$_t")  (状態なしの worktree。finish で片付けられる)"
    done
  fi
  return 0
}

cmd_wait() {
  _limit=${1:-300}; _start=$(date +%s)
  while :; do
    _out=$(cmd_status)
    # 状態は `== <task>  <STATE>  ...` の3列目だけを見る（詳細欄に WORKING などが含まれても誤認しない）
    printf '%s\n' "$_out" | awk '$1=="==" && $3!="WORKING" && $3!="STARTING" && $3!="FOREIGN" {f=1} END{exit !f}' && break
    printf '%s\n' "$_out" | awk '$1=="==" && ($3=="WORKING" || $3=="STARTING") {f=1} END{exit !f}' || break
    if [ $(( $(date +%s) - _start )) -ge "$_limit" ]; then echo "(${_limit} 秒待ったが全タスク作業中)"; break; fi
    sleep 5
  done
  [ -n "$_out" ] && printf '%s\n' "$_out"
  return 0
}

ensure_worktree() { # TASK -> WT
  [ -n "$ROOT" ] || die "--wt は git リポジトリ内でのみ使えます"
  WT=$(wt_path "$1"); _br="rex/$1"
  git worktree prune
  if [ "$(git -C "$WT" symbolic-ref --short HEAD 2>/dev/null)" = "$_br" ]; then :
  elif [ -e "$WT" ]; then die "$WT が既にあり、$_br の worktree ではありません。人間に確認してください"
  elif git show-ref --verify --quiet "refs/heads/$_br"; then git worktree add -q "$WT" "$_br" || die "既存ブランチ $_br を worktree にできません"
  else git worktree add -q -b "$_br" "$WT" || die "worktree を作成できません"
  fi
}

write_brief() { # TASK CWD WT_FLAG
  _d="$STATE_ROOT/$1"
  {
    echo "# サブタスク: $1"; echo; cat "$_d/task.md"; echo
    echo "## 作業場所"
    echo "- 作業ディレクトリ: $2"
    [ "$3" = 1 ] && echo "- ここは専用の git worktree（ブランチ rex/$1）。変更はこのブランチにコミットしてから完了を報告する。push、他ブランチの操作、この worktree の外の編集はしない。"
    cat <<EOF

## 着手前の確認（必須）
- 関連箇所を読み、担当内で何をするか、どう確かめるかを具体化してから進める。担当内で解消できる曖昧さは自分で解消する。
- 目的・担当範囲・完了条件を変える必要がある場合や、解釈次第で成果物が変わる場合は、該当する作業に着手しない。変更案と理由を下の報告規約に従って NEEDS_DECISION で返す。

## 報告規約（必須）
作業を止めるときは、必ずその直前に次のファイルを上書きしてから止まる:
$_d/result.md

完了したとき:
DONE
<結果の要約。数行以内>

人間の判断が必要なとき（ツールで質問せず、推測でも進めない）:
NEEDS_DECISION
Q: <質問>
1) <選択肢>
2) <選択肢>

- 1行目は DONE か NEEDS_DECISION だけにする。選択肢は2〜4個。
- 書いたら同じ内容を画面にも出力して止まり、次の指示を待つ。
- 返答や追加指示を受けて作業を再開するときは、最初に result.md を削除する。
EOF
  } > "$_d/brief.md"
}

cmd_spawn() {
  _wt=0; [ "${1:-}" = --wt ] && { _wt=1; shift; }
  _task=${1:-}; need_task "$_task"; shift
  [ "${1:-}" = -- ] && shift
  [ $# -ge 1 ] || die "usage: rexco.sh spawn [--wt] TASK -- CLI [ARGS...] <<'EOF' ... EOF"
  _dir="$STATE_ROOT/$_task"; _body=""
  [ ! -d "$_dir/pending" ] || RC=5 die "UNKNOWN: $_task の受理が未確認です。再起動せず確認してください"
  [ -t 0 ] || _body=$(cat)
  load_windows
  if [ -d "$_dir" ]; then
    find_block "$_task"
    if [ -n "$BLK" ]; then
      alive "$BLK" && die "sub-$_task は既に稼働中です（status で確認）"
      rex window close "$WIN" >/dev/null 2>&1
    fi
  fi
  mkdir -p "$_dir"
  if [ -n "$_body" ]; then printf '%s\n' "$_body" > "$_dir/task.md"
  elif [ ! -s "$_dir/task.md" ]; then rmdir "$_dir" 2>/dev/null; die "依頼内容を標準入力で渡してください"; fi
  _cwd=$PWD
  _tree=""
  if [ "$_wt" = 1 ]; then
    ensure_worktree "$_task"; _cwd=$WT
    _id=$(tree_id "$_task") || die "worktree を確認できません: $WT"
    _tree=$(printf '%s' "$_id" | tr '\n' ',')
  fi
  write_brief "$_task" "$_cwd" "$_wt"
  rm -f "$_dir/result.md" "$_dir/seen" "$_dir/receipt-endpoint.json"
  case "$(basename "$1")" in
    pi) set -- env "REXCO_RECEIPT_DIR=$_dir" "$@" -e "$SCRIPT_DIR/receipt.ts" ;;
  esac
  _out=$(rex window new "sub-$_task" --focus=false --keep-open -c "$_cwd" --interactive --json -- "$@" "$_dir/brief.md を読み、書かれた指示に従ってください。") || die "rex window new に失敗しました"
  _win=$(printf '%s' "$_out" | jq -r '.window_id'); _blk=$(printf '%s' "$_out" | jq -r '.block_ids[0]')
  printf 'window=%s\nblock=%s\norigin=%s\ncwd=%s\nwt=%s\ntree=%s\nparent=%s\ncmd=%s\n' \
    "$_win" "$_blk" "$(pwd -P)" "$_cwd" "$_wt" "$_tree" "${REX_BLOCK:-}" "$*" > "$_dir/meta"
  sleep 3
  if ! alive "$_blk"; then
    echo "rexco: sub-$_task の CLI が起動直後に終了しました:" >&2
    rex capture -b "$_blk" --trim 2>/dev/null | grep -v '^[[:space:]]*$' | tail -n 10 >&2
    exit 1
  fi
  echo "spawned $_task window=$_win block=$_blk cwd=$_cwd"
}

need_managed() { # TASK -> probe 済み、Window あり
  need_task "${1:-}"; [ -d "$STATE_ROOT/$1" ] || die "$1 はこのスキルの管理下にありません"
  load_windows; probe "$1"; [ -n "$BLK" ] || die "$1 の Window がありません (state=$ST)"
}

cmd_peek() { need_managed "${1:-}"; rex capture -b "$BLK" --trim | grep -v '^[[:space:]]*$' | tail -n "${2:-30}"; }

send_line() { # TASK REV TEXT -> 送信して受理を確認
  _task=$1; _rev=$2; _text=$(printf '%s' "$3" | tr '\n' ' ')
  need_managed "$_task"
  [ "$REV" = "$_rev" ] || RC=3 die "STALE: $_task の状況が変わりました (state=$ST rev=$REV)。送信していません。status を取り直してください"
  case "$ST" in NEEDS_DECISION|UNREPORTED|DONE) ;; *) RC=3 die "STALE: $_task は入力待ちではありません (state=$ST)。送信していません" ;; esac
  _dir="$STATE_ROOT/$_task"
  command -v python3 >/dev/null 2>&1 || RC=6 die "UNSUPPORTED: python3 が必要です。入力していません"
  [ -f "$_dir/receipt-endpoint.json" ] || RC=6 die "UNSUPPORTED: $_task に Pi の受領経路がありません。入力していません"
  mkdir "$_dir/pending" 2>/dev/null || RC=5 die "UNKNOWN: $_task は送信中または受理不明です。再送しないでください"
  printf '%s\n%s\n' "$ST" "$REV" > "$_dir/pending/state" || { rm -f "$_dir/pending/state"; rmdir "$_dir/pending"; RC=6 die "送信状態を保存できません。入力していません"; }
  if [ -f "$_dir/result.md" ]; then mv "$_dir/result.md" "$_dir/pending/result.md" || RC=5 die "報告を保全できません"; fi
  _rc=0; python3 "$SCRIPT_DIR/receipt-client.py" "$_dir" "$_text" || _rc=$?
  case "$_rc" in
    0) if [ -f "$_dir/pending/result.md" ]; then cp -f "$_dir/pending/result.md" "$_dir/result.prev" || RC=5 die "受領済みですが報告を退避できません。再送しないでください"; fi
       rm -f "$_dir/seen" "$_dir/pending/state" "$_dir/pending/result.md"; rmdir "$_dir/pending" || RC=5 die "受領済みですが送信状態を片付けられません。再送しないでください"; echo "sent $_task" ;;
    3|4|6) if [ -f "$_dir/pending/result.md" ] && [ ! -e "$_dir/result.md" ]; then mv "$_dir/pending/result.md" "$_dir/result.md"; fi
       if [ -f "$_dir/pending/result.md" ]; then RC=5 die "報告が更新されたため確認が必要です"; fi
       rm -f "$_dir/pending/state"; rmdir "$_dir/pending"; exit "$_rc" ;;
    *) exit 5 ;;
  esac
}

cmd_send() { [ $# -ge 3 ] || die "usage: rexco.sh send TASK REV TEXT..."; _t=$1; _r=$2; shift 2; send_line "$_t" "$_r" "$*"; }
cmd_nudge() { [ $# -eq 2 ] || die "usage: rexco.sh nudge TASK REV"; send_line "$1" "$2" "報告規約どおり $STATE_ROOT/$1/result.md を書いてから停止してください（完了なら DONE、判断が必要なら NEEDS_DECISION）。"; }

cmd_key() {
  [ $# -ge 3 ] || die "usage: rexco.sh key TASK REV KEY..."
  _task=$1; _rev=$2; shift 2; need_managed "$_task"
  [ "$ST" = BLOCKED ] && [ "$REV" = "$_rev" ] || RC=3 die "STALE: $_task の状況が変わりました (state=$ST rev=$REV)。キーを送っていません"
  rex send-key -b "$BLK" "$@" && echo "key sent $_task: $*"
}

cmd_interrupt() {
  need_managed "${1:-}"
  case "$ST" in WORKING|BLOCKED|STARTING) rex send-key -b "$BLK" escape && echo "interrupted $1" ;; *) die "$1 は作業中ではありません (state=$ST)" ;; esac
}

cmd_finish() {
  _mode=keep; _abort=0
  while :; do case "${1:-}" in --merge) _mode=merge ;; --discard) _mode=discard ;; --abort) _abort=1 ;; *) break ;; esac; shift; done
  _task=${1:-}; need_task "$_task"
  if [ -d "$STATE_ROOT/$_task/pending" ] && [ "$_abort" != 1 ]; then RC=5 die "UNKNOWN: $_task の受理が未確認です。片付けず人間に確認してください"; fi
  load_windows; WIN=""; BLK=""; ST=NONE
  if [ -d "$STATE_ROOT/$_task" ]; then
    probe "$_task"
    case "$ST" in DONE|EXITED|GONE) ;; *) [ "$_abort" = 1 ] || die "$_task は未完了です (state=$ST)。中止して片付けるなら --abort を付けてください" ;; esac
  fi
  _br="rex/$_task"; WT=""; _has_br=0
  if [ -n "$ROOT" ]; then
    WT=$(wt_path "$_task"); git show-ref --verify --quiet "refs/heads/$_br" && _has_br=1
    if [ -d "$WT" ] && [ "$_mode" != discard ]; then
      _dirty=$(git -C "$WT" status --porcelain 2>/dev/null)
      [ -z "$_dirty" ] || RC=7 die "DIRTY: $WT に未コミットの変更があります。何も片付けていません。サブにコミットさせるか、人間の了承を得て --discard を付けてください:
$_dirty"
    fi
    if [ "$_mode" = merge ] && [ "$_has_br" = 1 ]; then
      git -C "$TOP" merge --no-edit "$_br" >/dev/null 2>&1 || { git -C "$TOP" merge --abort 2>/dev/null; RC=8 die "MERGE_FAILED: $_br を現ブランチへマージできません。何も片付けていません"; }
      echo "merged $_br"
    fi
  fi
  [ -n "$WIN" ] && rex window close "$WIN" >/dev/null 2>&1 && echo "closed window sub-$_task"
  if [ -n "$ROOT" ]; then
    if [ -d "$WT" ]; then
      if [ "$_mode" = discard ]; then git worktree remove --force "$WT"; else git worktree remove "$WT"; fi || die "worktree を削除できません: $WT"
      echo "removed worktree $WT"
    fi
    git worktree prune
    if [ "$_has_br" = 1 ]; then
      if [ "$_mode" = discard ]; then git branch -q -D "$_br" && echo "deleted branch $_br (破棄)"
      elif git -C "$TOP" branch -q -d "$_br" 2>/dev/null; then echo "deleted branch $_br (マージ済み)"
      else echo "kept branch $_br (未マージのコミットあり)"; fi
    fi
    rmdir "$(dirname "$WT")" 2>/dev/null
  fi
  rm -rf "${STATE_ROOT:?}/${_task:?}"; rmdir "$STATE_ROOT" 2>/dev/null
  echo "finished $_task"
}

_cmd=${1:-}; [ $# -gt 0 ] && shift
case "$_cmd" in
  spawn) cmd_spawn "$@" ;;
  status) cmd_status ;;
  observe) cmd_observe "$@" ;;
  worktree) cmd_worktree "$@" ;;
  wait) cmd_wait "$@" ;;
  peek) cmd_peek "$@" ;;
  send) cmd_send "$@" ;;
  nudge) cmd_nudge "$@" ;;
  key) cmd_key "$@" ;;
  interrupt) cmd_interrupt "$@" ;;
  finish) cmd_finish "$@" ;;
  *) sed -n '2,12s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
