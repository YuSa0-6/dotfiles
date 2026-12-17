#!/bin/sh
# verify_rexco.sh - rexco.sh の状態機械・不変条件・境界条件をモック rex で網羅検証する
set -eu

SCRIPT_DIR=$(CDPATH="" cd -- "$(dirname -- "$0")" && pwd)
REXCO="$SCRIPT_DIR/rexco.sh"

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$1"; }
ng() { FAIL=$((FAIL + 1)); printf 'FAIL  %s: %s\n' "$1" "$2" >&2; }

assert_eq() {
  if [ "$1" = "$2" ]; then ok "$3"; else ng "$3" "expected='$2' actual='$1'"; fi
}

assert_contains() {
  if printf '%s\n' "$1" | grep -Fq -- "$2"; then ok "$3"; else ng "$3" "missing='$2' in: $1"; fi
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

MOCK_BIN="$TMP/bin"
MOCK_STATE="$TMP/mock"
mkdir -p "$MOCK_BIN" "$MOCK_STATE"

# テスト用 git リポジトリ
REPO="$TMP/work/demo"
mkdir -p "$REPO"
git -C "$REPO" init -q -b main
git -C "$REPO" config user.email test@example.com
git -C "$REPO" config user.name test
printf 'base\n' > "$REPO/file.txt"
git -C "$REPO" add file.txt
git -C "$REPO" commit -q -m init

STATE_ROOT="$REPO/.git/rex-coordinator"

# モック rex コマンド（状態ファイルから応答し、副作用コマンドをログ記録）
cat > "$MOCK_BIN/rex" <<'EOF'
#!/bin/sh
set -eu
M="${REX_MOCK_DIR:?}"
LOG="$M/calls.log"
sub=${1:-}; shift || true

case "$sub" in
  window)
    act=${1:-}; shift || true
    case "$act" in
      ls)
        cat "$M/windows.json"
        ;;
      new)
        label=${1:-}; shift || true
        printf 'window_new %s\n' "$label" >> "$LOG"
        wid="window:w-${label}"
        bid="block:b-${label}"
        jq --arg l "$label" --arg w "$wid" --arg b "$bid" \
          '.windows += [{"window_id":$w,"label":$l,"layers":[{"blocks":[{"block_id":$b}]}]}]' \
          "$M/windows.json" > "$M/windows.json.tmp" && mv "$M/windows.json.tmp" "$M/windows.json"
        printf '{"child":{"pid":99999}}\n' > "$M/proc_${bid}.json"
        printf '{"records":[{"id":"","state":"working","updated_at":"t0","kind":"","msg":"boot"}]}\n' > "$M/stat_${bid}.json"
        printf '{"window_id":"%s","block_ids":["%s"]}\n' "$wid" "$bid"
        ;;
      close)
        wid=${1:-}
        printf 'window_close %s\n' "$wid" >> "$LOG"
        jq --arg w "$wid" '.windows |= map(select(.window_id != $w))' \
          "$M/windows.json" > "$M/windows.json.tmp" && mv "$M/windows.json.tmp" "$M/windows.json"
        ;;
    esac
    ;;
  block)
    act=${1:-}; shift || true
    if [ "$act" = call ]; then
      bid=""
      while [ $# -gt 0 ]; do
        case "$1" in
          -b) bid=$2; shift 2 ;;
          *) break ;;
        esac
      done
      method=${1:-}
      case "$method" in
        process)
          if [ -f "$M/proc_${bid}.json" ]; then cat "$M/proc_${bid}.json"; else printf '{"child":null,"last_exit":{"exit_code":1}}\n'; fi
          ;;
        program_status)
          if [ -f "$M/stat_${bid}.json" ]; then cat "$M/stat_${bid}.json"; else printf '{"records":[]}\n'; fi
          ;;
      esac
    fi
    ;;
  capture)
    bid=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -b) bid=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    if [ -f "$M/cap_${bid}.txt" ]; then cat "$M/cap_${bid}.txt"; fi
    ;;
  send)
    bid=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -b) bid=$2; shift 2 ;;
        *) break ;;
      esac
    done
    printf 'send %s %s\n' "$bid" "$*" >> "$LOG"
    # 送信受理シミュレーション: updated_at を進めて working に遷移
    printf '{"records":[{"id":"","state":"working","updated_at":"t_sent","kind":"","msg":"running"}]}\n' > "$M/stat_${bid}.json"
    ;;
  send-key)
    bid=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -b) bid=$2; shift 2 ;;
        *) break ;;
      esac
    done
    printf 'send_key %s %s\n' "$bid" "$*" >> "$LOG"
    ;;
  *)
    echo "mock rex: unsupported $sub" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$MOCK_BIN/rex"

export PATH="$MOCK_BIN:$PATH"
export REX_MOCK_DIR="$MOCK_STATE"

reset_mock() {
  printf '{"windows":[]}\n' > "$MOCK_STATE/windows.json"
  : > "$MOCK_STATE/calls.log"
  rm -f "$MOCK_STATE"/proc_*.json "$MOCK_STATE"/stat_*.json "$MOCK_STATE"/cap_*.txt
}

set_window() {
  _l=$1; _w=$2; _b=$3
  jq --arg l "$_l" --arg w "$_w" --arg b "$_b" \
    '.windows += [{"window_id":$w,"label":$l,"layers":[{"blocks":[{"block_id":$b}]}]}]' \
    "$MOCK_STATE/windows.json" > "$MOCK_STATE/windows.json.tmp" && mv "$MOCK_STATE/windows.json.tmp" "$MOCK_STATE/windows.json"
}

set_proc() { printf '%s\n' "$2" > "$MOCK_STATE/proc_${1}.json"; }
set_stat() { printf '%s\n' "$2" > "$MOCK_STATE/stat_${1}.json"; }

run_rexco() {
  (cd "$REPO" && "$REXCO" "$@")
}

# =====================================================================
# I-1: 入力バリデーション境界（不正なタスク名は全拒否）
# =====================================================================
reset_mock
for bad in "" "-bad" "../evil" "a/b" "UPPER" "bad name" "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"; do
  rc=0
  run_rexco status >/dev/null 2>&1 || true
  run_rexco finish "$bad" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then ok "I-1 reject invalid task '$bad'"; else ng "I-1 reject invalid task '$bad'" "unexpected rc=0"; fi
done

# =====================================================================
# I-2: 状態機械の全状態写像（12 状態 + FOREIGN + ORPHAN_WT）
# =====================================================================
reset_mock
mkdir -p "$STATE_ROOT"

make_task() {
  _t=$1; _w=$2; _b=$3
  mkdir -p "$STATE_ROOT/$_t"
  printf 'window=%s\nblock=%s\ncwd=%s\nwt=0\ncmd=pi\n' "$_w" "$_b" "$REPO" > "$STATE_ROOT/$_t/meta"
}

# 1. WORKING
make_task t-work w1 b1; set_window sub-t-work w1 b1
set_proc b1 '{"child":{"pid":1}}'; set_stat b1 '{"records":[{"id":"","state":"working","updated_at":"u1","msg":"busy"}]}'

# 2. BLOCKED
make_task t-blk w2 b2; set_window sub-t-blk w2 b2
set_proc b2 '{"child":{"pid":2}}'; set_stat b2 '{"records":[{"id":"","state":"blocked","updated_at":"u2","kind":"permission","msg":"allow bash?"}]}'

# 3. DONE (live idle)
make_task t-done w3 b3; set_window sub-t-done w3 b3
set_proc b3 '{"child":{"pid":3}}'; set_stat b3 '{"records":[{"id":"","state":"idle","updated_at":"u3"}]}'
printf 'DONE\nall good\n' > "$STATE_ROOT/t-done/result.md"

# 4. NEEDS_DECISION
make_task t-dec w4 b4; set_window sub-t-dec w4 b4
set_proc b4 '{"child":{"pid":4}}'; set_stat b4 '{"records":[{"id":"","state":"idle","updated_at":"u4"}]}'
printf 'NEEDS_DECISION\nQ: pick?\n1) A\n2) B\n' > "$STATE_ROOT/t-dec/result.md"

printf 'parent=p1\norigin=%s\n' "$(cd "$REPO" && pwd -P)" >> "$STATE_ROOT/t-dec/meta"
mkdir -p "$REPO/sub"
if (cd "$REPO/sub" && REX_BLOCK=p1 "$REXCO" observe t-dec b4 >/dev/null 2>&1); then ng observe 'wrong origin'; fi
observed=$(REX_BLOCK=p1 run_rexco observe t-dec b4)
assert_eq "${observed%% *}" NEEDS_DECISION 'observe: decision'
[ ! -e "$STATE_ROOT/t-dec/seen" ] || ng observe 'seen changed'
if REX_BLOCK=p2 run_rexco observe t-dec b4 >/dev/null 2>&1; then ng observe 'wrong parent'; fi
if REX_BLOCK=p1 run_rexco observe t-dec b5 >/dev/null 2>&1; then ng observe 'wrong block'; fi
mkdir "$STATE_ROOT/t-dec/pending"
assert_eq "$(REX_BLOCK=p1 run_rexco observe t-dec b4)" 'UNKNOWN -' 'observe: pending overrides report'
rmdir "$STATE_ROOT/t-dec/pending"

# 5. STARTING (meta < 30s, idle, no result)
make_task t-start w5 b5; set_window sub-t-start w5 b5
set_proc b5 '{"child":{"pid":5}}'; set_stat b5 '{"records":[{"id":"","state":"idle","updated_at":"u5"}]}'
# 全担当の status 取得だけで 30 秒を超える環境でも、起動直後を検証する。
printf 'parent=p1\norigin=%s\n' "$(cd "$REPO" && pwd -P)" >> "$STATE_ROOT/t-start/meta"
starting=$(REX_BLOCK=p1 run_rexco observe t-start b5)
assert_eq "${starting%% *}" STARTING "I-2 state STARTING"

# 6. UNREPORTED (meta > 30s, idle, no result)
make_task t-unrep w6 b6; set_window sub-t-unrep w6 b6
touch -t 202001010000 "$STATE_ROOT/t-unrep/meta"
set_proc b6 '{"child":{"pid":6}}'; set_stat b6 '{"records":[{"id":"","state":"idle","updated_at":"u6"}]}'

# 7. UNREPORTED (invalid first line)
make_task t-badres w7 b7; set_window sub-t-badres w7 b7
set_proc b7 '{"child":{"pid":7}}'; set_stat b7 '{"records":[{"id":"","state":"idle","updated_at":"u7"}]}'
printf 'MAYBE\nfoo\n' > "$STATE_ROOT/t-badres/result.md"

# 8. EXITED (process dead, no result)
make_task t-exit w8 b8; set_window sub-t-exit w8 b8
set_proc b8 '{"child":null,"last_exit":{"exit_code":42}}'

# 9. DONE (process dead, result=DONE)
make_task t-exdone w9 b9; set_window sub-t-exdone w9 b9
set_proc b9 '{"child":null,"last_exit":{"exit_code":0}}'
printf 'DONE\nfinished cleanly\n' > "$STATE_ROOT/t-exdone/result.md"

# 10. GONE (no window, no result)
make_task t-gone w10 b10

# 11. DONE (no window, result=DONE)
make_task t-gonedone w11 b11
printf 'DONE\nclosed after done\n' > "$STATE_ROOT/t-gonedone/result.md"

# 12. FOREIGN (unmanaged sub-* window)
set_window sub-manual w99 b99

# 13. ORPHAN_WT (rex/* worktree without state)
git -C "$REPO" worktree add -q -b rex/orphan "$TMP/work/.worktrees/demo-orphan"

ST_OUT=$(run_rexco status)
assert_contains "$ST_OUT" "== t-work  WORKING  " "I-2 state WORKING"
assert_contains "$ST_OUT" "== t-blk  BLOCKED  " "I-2 state BLOCKED"
assert_contains "$ST_OUT" "== t-done  DONE  " "I-2 state DONE (idle)"
assert_contains "$ST_OUT" "== t-dec  NEEDS_DECISION  " "I-2 state NEEDS_DECISION"
assert_contains "$ST_OUT" "== t-unrep  UNREPORTED  " "I-2 state UNREPORTED (no result)"
assert_contains "$ST_OUT" "== t-badres  UNREPORTED  " "I-2 state UNREPORTED (bad header)"
assert_contains "$ST_OUT" "== t-exit  EXITED  " "I-2 state EXITED"
assert_contains "$ST_OUT" "== t-exdone  DONE  " "I-2 state DONE (exited)"
assert_contains "$ST_OUT" "== t-gone  GONE  " "I-2 state GONE"
assert_contains "$ST_OUT" "== t-gonedone  DONE  " "I-2 state DONE (gone)"
assert_contains "$ST_OUT" "== manual  FOREIGN  " "I-2 state FOREIGN"
assert_contains "$ST_OUT" "== orphan  ORPHAN_WT  " "I-2 state ORPHAN_WT"

# 14. 前ターンの result.md のまま updated_at だけ進む -> UNREPORTED（直接介入検知）
set_stat b4 '{"records":[{"id":"","state":"idle","updated_at":"u4_next"}]}'
ST_OUT2=$(run_rexco status)
assert_contains "$ST_OUT2" "== t-dec  UNREPORTED  " "I-2 stale result after turn advance -> UNREPORTED"

# FOREIGN は管理対象外として拒否される
rc=0; run_rexco peek manual >/dev/null 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then ok "I-2 FOREIGN rejected by peek"; else ng "I-2 FOREIGN rejected by peek" "rc=0"; fi

# ORPHAN_WT は finish で片付けられる
run_rexco finish orphan >/dev/null
assert_eq "$(test -d "$TMP/work/.worktrees/demo-orphan" && echo yes || echo no)" "no" "I-2 ORPHAN_WT cleaned by finish"

# =====================================================================
# I-3: 楽観ロック (STALE=3) と下書き保護 (DRAFT=4) と薄字サジェスト除外
# =====================================================================
rm -rf "$STATE_ROOT"
reset_mock
make_task t-send w20 b20; set_window sub-t-send w20 b20
set_proc b20 '{"child":{"pid":20}}'
set_stat b20 '{"records":[{"id":"","state":"idle","updated_at":"u20"}]}'
printf 'NEEDS_DECISION\nQ: ok?\n1) yes\n2) no\n' > "$STATE_ROOT/t-send/result.md"
REV20=$(run_rexco status | sed -n 's/^== t-send  NEEDS_DECISION  rev=\([^ ]*\).*/\1/p')

# STALE: REV 不一致 -> EXIT=3 かつ rex send 未呼出
: > "$MOCK_STATE/calls.log"
rc=0; run_rexco send t-send "wrongrev" "1" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "I-3 send with wrong rev exits 3 (STALE)"
assert_eq "$(wc -l < "$MOCK_STATE/calls.log" | tr -d ' ')" "0" "I-3 STALE makes zero rex send calls"

rc=0; run_rexco send t-send "$REV20" "1" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "6" "I-3 unsupported receiver exits 6"
assert_eq "$(wc -l < "$MOCK_STATE/calls.log" | tr -d ' ')" "0" "I-3 unsupported receiver makes zero rex input calls"
assert_eq "$(test -f "$STATE_ROOT/t-send/result.md" && echo yes || echo no)" "yes" "I-3 unsupported receiver preserves report"
rc=0; run_rexco nudge t-send "$REV20" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "6" "I-3 nudge fails closed without receiver"

mkdir "$STATE_ROOT/t-send/pending"
PENDING_STATUS=$(run_rexco status)
assert_contains "$PENDING_STATUS" "t-send  NEEDS_DECISION  rev=-" "I-3 interrupted pending setup retains decision"
assert_contains "$PENDING_STATUS" "Q: ok?" "I-3 interrupted pending setup displays original report"
assert_contains "$PENDING_STATUS" "受理不明" "I-3 interrupted pending setup remains unknown"
printf 'DONE\n%s\n' "$REV20" > "$STATE_ROOT/t-send/pending/state"
rc=0; run_rexco finish t-send >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "5" "I-3 finish refuses an unresolved send from DONE"
rm "$STATE_ROOT/t-send/pending/state"
rmdir "$STATE_ROOT/t-send/pending"

# key: BLOCKED + 一致 REV のみ許可
make_task t-key w21 b21; set_window sub-t-key w21 b21
set_proc b21 '{"child":{"pid":21}}'
set_stat b21 '{"records":[{"id":"","state":"blocked","updated_at":"u21","kind":"permission","msg":"run?"}]}'
REV21=$(run_rexco status | sed -n 's/^== t-key  BLOCKED  rev=\([^ ]*\).*/\1/p')
rc=0; run_rexco key t-key "badrev" enter >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "3" "I-3 key with bad rev exits 3 (STALE)"
rc=0; run_rexco key t-key "$REV21" enter >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "I-3 key on BLOCKED with valid rev succeeds"

# =====================================================================
# I-4: worktree の冪等性と非破壊不変条件 (DIRTY=7 / MERGE_FAILED=8 / merge / discard)
# =====================================================================
rm -rf "$STATE_ROOT"
reset_mock

# spawn --wt: .worktrees 未存在でも作成して起動
printf 'テスト依頼\n' | REX_BLOCK=p1 run_rexco spawn --wt feat-a -- pi --no-session >/dev/null
WT_A="$TMP/work/.worktrees/demo-feat-a"
assert_eq "$(test -d "$WT_A" && echo yes || echo no)" "yes" "I-4 spawn --wt creates worktree"
assert_eq "$(git -C "$WT_A" symbolic-ref --short HEAD)" "rex/feat-a" "I-4 branch is rex/feat-a"
tree_a() { REX_BLOCK=p1 run_rexco worktree feat-a block:b-sub-feat-a; }
assert_eq "$(tree_a)" "$(cd "$WT_A" && pwd -P)" 'leaf: owned worktree'
if REX_BLOCK=p2 run_rexco worktree feat-a block:b-sub-feat-a >/dev/null 2>&1; then ng leaf 'wrong parent'; fi
if REX_BLOCK=p1 run_rexco worktree feat-a b4 >/dev/null 2>&1; then ng leaf 'wrong block'; fi
mv "$WT_A" "$WT_A-old"
ln -s "$WT_A-old" "$WT_A"
if tree_a >/dev/null 2>&1; then ng leaf 'symlink'; fi
unlink "$WT_A"
mkdir "$WT_A"
cp "$WT_A-old/.git" "$WT_A/.git"
if tree_a >/dev/null 2>&1; then ng leaf 'replacement'; fi
rm "$WT_A/.git"; rmdir "$WT_A"; mv "$WT_A-old" "$WT_A"
git -C "$WT_A" checkout --detach -q
if tree_a >/dev/null 2>&1; then ng leaf 'detached'; fi
git -C "$WT_A" checkout -q rex/feat-a
assert_eq "$(test -f "$STATE_ROOT/feat-a/brief.md" && echo yes || echo no)" "yes" "I-4 brief.md generated"

# 未完了タスクへの finish（--abort なし）は拒否され何も消えない
rc=0; run_rexco finish feat-a >/dev/null 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then ok "I-4 finish without --abort rejects WORKING"; else ng "I-4 finish without --abort rejects WORKING" "rc=0"; fi
assert_eq "$(test -d "$WT_A" && echo yes || echo no)" "yes" "I-4 rejected finish preserves worktree"

# 完了にして DIRTY=7 を検証
set_stat block:b-sub-feat-a '{"records":[{"id":"","state":"idle","updated_at":"u_done"}]}'
printf 'DONE\nedited\n' > "$STATE_ROOT/feat-a/result.md"
printf 'uncommitted\n' > "$WT_A/dirty.txt"
rc=0; run_rexco finish --merge feat-a >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "7" "I-4 finish on dirty worktree exits 7 (DIRTY)"
assert_eq "$(test -f "$WT_A/dirty.txt" && echo yes || echo no)" "yes" "I-4 DIRTY preserves worktree & file"
assert_eq "$(test -d "$STATE_ROOT/feat-a" && echo yes || echo no)" "yes" "I-4 DIRTY preserves state dir"

# コミットして親と競合 -> MERGE_FAILED=8 かつ親の未コミット変更が無傷
rm -f "$WT_A/dirty.txt"
printf 'sub-change\n' > "$WT_A/file.txt"
git -C "$WT_A" add file.txt && git -C "$WT_A" commit -q -m "sub edit"
printf 'parent-dirty\n' > "$REPO/file.txt"
rc=0; run_rexco finish --merge feat-a >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "8" "I-4 conflicting merge exits 8 (MERGE_FAILED)"
assert_eq "$(cat "$REPO/file.txt")" "parent-dirty" "I-4 MERGE_FAILED preserves parent dirty file"
assert_eq "$(test -d "$WT_A" && echo yes || echo no)" "yes" "I-4 MERGE_FAILED preserves worktree"
assert_eq "$(test -d "$STATE_ROOT/feat-a" && echo yes || echo no)" "yes" "I-4 MERGE_FAILED preserves state dir"

# 親をクリーンに戻して finish --merge -> 完全クリーンアップ
git -C "$REPO" checkout -q -- file.txt
run_rexco finish --merge feat-a >/dev/null
assert_eq "$(cat "$REPO/file.txt")" "sub-change" "I-4 finish --merge applies sub commit"
assert_eq "$(test -d "$WT_A" && echo yes || echo no)" "no" "I-4 finish --merge removes worktree"
assert_eq "$(git -C "$REPO" branch --list rex/feat-a | tr -d ' ')" "" "I-4 finish --merge deletes merged branch"
if tree_a >/dev/null 2>&1; then ng leaf 'finished'; fi
assert_eq "$(test -d "$STATE_ROOT/feat-a" && echo yes || echo no)" "no" "I-4 finish --merge removes state dir"

# 無関係な既存ディレクトリが WT パスにある場合は破壊せず失敗
WT_BAD="$TMP/work/.worktrees/demo-collide"
mkdir -p "$WT_BAD"
printf 'precious\n' > "$WT_BAD/keep.txt"
rc=0; printf 'x\n' | run_rexco spawn --wt collide -- pi >/dev/null 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then ok "I-4 non-worktree dir collision rejected"; else ng "I-4 non-worktree dir collision rejected" "rc=0"; fi
assert_eq "$(cat "$WT_BAD/keep.txt")" "precious" "I-4 collision does not destroy existing files"

# finish --discard は dirty + 未マージでも完全片付け
printf '捨てタスク\n' | run_rexco spawn --wt throwaway -- pi --no-session >/dev/null
WT_TH="$TMP/work/.worktrees/demo-throwaway"
printf 'junk\n' > "$WT_TH/junk.txt"
run_rexco finish --discard --abort throwaway >/dev/null
assert_eq "$(test -d "$WT_TH" && echo yes || echo no)" "no" "I-4 finish --discard removes dirty worktree"
assert_eq "$(git -C "$REPO" branch --list rex/throwaway | tr -d ' ')" "" "I-4 finish --discard deletes branch"
assert_eq "$(test -d "$STATE_ROOT/throwaway" && echo yes || echo no)" "no" "I-4 finish --discard removes state dir"

# =====================================================================
# I-5: 新規起動・再起動でサブに渡す依頼文
# =====================================================================
for cli in pi claude; do
  task="brief-$cli"
  dir="$STATE_ROOT/$task"
  brief="$dir/brief.md"
  request='目的: テスト用の資料を確認する'
  printf '%s\n' "$request" | run_rexco spawn "$task" -- "$cli" >/dev/null
  assert_eq "$(grep -cFx '## 着手前の確認（必須）' "$brief" || :)" 1 "I-5 $cli kickoff has one preflight section"
  preflight=$(awk '/^## 報告規約/{exit} /^## 着手前の確認/{p=1} p' "$brief")
  assert_contains "$preflight" 'どう確かめるか' "I-5 $cli kickoff asks worker to plan verification"
  assert_contains "$preflight" 'NEEDS_DECISION' "I-5 $cli kickoff routes scope changes to parent"
  assert_contains "$(cat "$brief")" "$request" "I-5 $cli kickoff includes the original request"
  original=$(cat "$brief")
  set_proc "block:b-sub-$task" '{"child":null,"last_exit":{"exit_code":1}}'
  run_rexco spawn "$task" -- "$cli" </dev/null >/dev/null
  assert_eq "$(cat "$brief")" "$original" "I-5 $cli restart regenerates the same brief without repeating preflight"
  assert_eq "$(cat "$dir/task.md")" "$request" "I-5 $cli restart preserves the raw request"
done

printf '\nSUMMARY: pass=%d fail=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
