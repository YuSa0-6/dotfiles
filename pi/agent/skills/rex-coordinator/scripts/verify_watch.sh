#!/bin/sh
# verify_watch.sh - rexco-watch.sh の通知・重複抑止・排他・失敗時の挙動を、スタブの rexco で検証する
# Rex も実サブも使わない。レビューで見つかった競合・誤認・取りこぼしの再現を回帰テストにしたもの。
set -u

SCRIPT_DIR=$(CDPATH="" cd -- "$(dirname -- "$0")" && pwd)
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$1"; }
ng() { FAIL=$((FAIL + 1)); printf 'FAIL  %s: %s\n' "$1" "$2" >&2; }
eq() { if [ "$1" = "$2" ]; then ok "$3"; else ng "$3" "expected='$2' actual='$1'"; fi; }
has() { if printf '%s\n' "$1" | grep -Fq -- "$2"; then ok "$3"; else ng "$3" "missing='$2' in: $1"; fi; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"; kill $(jobs -p) 2>/dev/null' EXIT
# 強制終了の試験で他の監視を巻き込まないよう、固有のパスに写して実行する
cp "$SCRIPT_DIR/rexco-watch.sh" "$TMP/rexco-watch.sh"; WATCH="$TMP/rexco-watch.sh"

# rexco の代役: STUB_OUT の中身をそのまま返す。STUB_SLEEP で時間を使い、呼ばれた記録を残す。
cat > "$TMP/stub.sh" <<'EOF'
#!/bin/sh
echo "$$" >> "$STUB_LOG"
[ -n "${STUB_SLEEP:-}" ] && sleep "$STUB_SLEEP"
cat "$STUB_OUT" 2>/dev/null
[ -n "${STUB_ERR:-}" ] && echo "$STUB_ERR" >&2
exit 0
EOF
chmod +x "$TMP/stub.sh"

new_case() { # NAME -> 以後 CASE / ST / OUT を使う。ST は rexco の状態ディレクトリの代わり
  CASE="$TMP/$1"; ST="$CASE/state"; OUT="$CASE/out.txt"; mkdir -p "$ST/a" "$ST/b"
  : > "$OUT"; : > "$CASE/log"
  printf 'block=block:A\nparent=block:P\n' > "$ST/a/meta"
  printf 'block=block:B\nparent=block:P\n' > "$ST/b/meta"
}
watch() { # 環境を揃えて --here で実行。標準出力と終了コードを W_OUT / W_RC に入れる
  W_OUT=$(REXCO_STATE="$ST" REXCO_BIN="$TMP/stub.sh" STUB_OUT="$OUT" STUB_LOG="$CASE/log" \
    REXCO_WATCH_WAIT=1 REXCO_WATCH_RETRY_SLEEP=0 "$@" 2>/dev/null); W_RC=$?
}
run_here() { watch env REXCO_WATCH_FAILS=2 REXCO_WATCH_LIMIT=${LIMIT:-0} sh "$WATCH" --here; }
run_hook() { # 引数: REX_BLOCK
  W_OUT=$(printf '{"cwd":"%s"}' "$CASE" | REXCO_STATE="$ST" REXCO_BIN="$TMP/stub.sh" STUB_OUT="$OUT" \
    STUB_LOG="$CASE/log" REXCO_WATCH_WAIT=1 REXCO_WATCH_LIMIT=0 REX_BLOCK="$1" sh "$WATCH" 2>/dev/null); W_RC=$?
}

# 1. 完了を通知し、同じ報告では起こさず、片方だけ片付けても残りを再通知しない
new_case t1
printf '== a  DONE  rev=1  (ok)\n== b  DONE  rev=2  (ok)\n' > "$OUT"
run_here; eq "$W_RC" 2 "DONE を通知する（exit 2）"; has "$W_OUT" "== a  DONE" "状態を本文に出す"
run_here; eq "$W_RC" 0 "同じ DONE では起こさない"
printf '== b  DONE  rev=2  (ok)\n' > "$OUT"
run_here; eq "$W_RC" 0 "a だけ片付けても、変わっていない b を再通知しない"

# 2. 詳細欄だけの変更では起こさず、rev が変われば起こす
new_case t2
printf '== a  DONE  rev=1  (CLI 終了済み exit=0)\n' > "$OUT"; run_here
printf '== a  DONE  rev=1  (Window なし)\n' > "$OUT"; run_here; eq "$W_RC" 0 "詳細欄だけの変更では起こさない"
printf '== a  DONE  rev=9  (Window なし)\n' > "$OUT"; run_here; eq "$W_RC" 2 "rev が変われば起こす"

# 3. 詳細欄の WORKING を状態と誤認しない
new_case t3
printf '== a  BLOCKED  rev=3  (kind=permission: request  WORKING  marker)\n' > "$OUT"
run_here; eq "$W_RC" 2 "BLOCKED を通知する"; has "$W_OUT" "BLOCKED" "時間切れ通知ではなく BLOCKED を出す"
case "$W_OUT" in *打ち切った*) ng "詳細欄の WORKING を誤認" "時間切れ通知になった" ;; *) ok "詳細欄の WORKING を誤認しない" ;; esac

# 4. 作業中のままなら、上限で打ち切って呼び戻す
new_case t4
printf '== a  WORKING  rev=1  (x)\n' > "$OUT"
run_here; eq "$W_RC" 2 "上限で打ち切って呼び戻す（exit 2）"; has "$W_OUT" "打ち切った" "打ち切りの旨を出す"

# 5. 状態を取得できないときは、黙って終わらず知らせる
new_case t5
: > "$OUT"
W_OUT=$(REXCO_STATE="$ST" REXCO_BIN="$TMP/stub.sh" STUB_OUT="$OUT" STUB_LOG="$CASE/log" STUB_ERR="transport unavailable" \
  REXCO_WATCH_FAILS=2 REXCO_WATCH_RETRY_SLEEP=0 REXCO_WATCH_WAIT=1 sh "$WATCH" --here 2>/dev/null); W_RC=$?
eq "$W_RC" 2 "取得失敗が続けば exit 2"; has "$W_OUT" "transport unavailable" "失敗の理由を出す"

# 6. 同時に起動しても監視は1本だけ（残るのは1本）
new_case t6
printf '== a  WORKING  rev=1  (x)\n' > "$OUT"
for i in 1 2 3 4 5; do
  ( REXCO_STATE="$ST" REXCO_BIN="$TMP/stub.sh" STUB_OUT="$OUT" STUB_LOG="$CASE/log" STUB_SLEEP=3 \
    REXCO_WATCH_WAIT=3 REXCO_WATCH_LIMIT=2 sh "$WATCH" --here >/dev/null 2>&1 ) &
done
sleep 1
_n=$(ps -axo command | grep -c "[s]h $WATCH --here")
eq "$(( _n >= 1 ))" 1 "監視が動いている"
_calls=$(sort -u "$CASE/log" | wc -l | tr -d ' ')
eq "$_calls" 1 "rexco wait を呼んだのは1本の監視だけ"
wait

# 7. 持ち主でない呼び出し（サブ自身・別のコーディネータ）は監視しない。持ち主なら監視する
new_case t7
printf '== a  DONE  rev=1  (ok)\n' > "$OUT"
run_hook "block:A"; eq "$W_RC" 0 "サブ自身の hook は監視しない"; eq "$(wc -l < "$CASE/log" | tr -d ' ')" 0 "サブ自身は rexco を呼ばない"
run_hook "block:OTHER"; eq "$W_RC" 0 "別のコーディネータの hook は監視しない"
run_hook "block:P"; eq "$W_RC" 2 "タスクの持ち主の hook は通知する"

# 8. TERM で、子を待っている最中でもすぐ止まり、一時ファイルを残さない
new_case t8
printf '== a  WORKING  rev=1  (x)\n' > "$OUT"
( REXCO_WATCH_LOCKED=1 REXCO_STATE="$ST" REXCO_BIN="$TMP/stub.sh" STUB_OUT="$OUT" STUB_LOG="$CASE/log" STUB_SLEEP=30 \
  TMPDIR="$CASE" REXCO_WATCH_WAIT=30 sh "$WATCH" --here >/dev/null 2>&1; echo $? > "$CASE/rc" ) &
sleep 1; _p=$(ps -axo pid,command | awk -v w="$WATCH --here" 'index($0,w) && !/awk/ {print $1; exit}')
kill -TERM "$_p" 2>/dev/null; sleep 1
eq "$(cat "$CASE/rc" 2>/dev/null)" 143 "TERM で 1 秒以内に止まる（143）"
_sp=$(tail -1 "$CASE/log"); kill -0 "$_sp" 2>/dev/null && ng "TERM で子を止める" "rexco wait ($_sp) が残っている" || ok "TERM で子の rexco wait も止める"
eq "$(ls "$CASE" | grep -c '^rexco-watch\.')" 0 "一時ファイルを残さない"
wait

# 9. 強制終了しても、ロックが残って次の監視を止めない
new_case t9
printf '== a  WORKING  rev=1  (x)\n' > "$OUT"
( REXCO_STATE="$ST" REXCO_BIN="$TMP/stub.sh" STUB_OUT="$OUT" STUB_LOG="$CASE/log" STUB_SLEEP=30 REXCO_WATCH_WAIT=30 \
  sh "$WATCH" --here >/dev/null 2>&1 ) &
sleep 1
pkill -9 -f "$WATCH --here" 2>/dev/null; pkill -9 -f "$TMP/stub.sh" 2>/dev/null; sleep 1
printf '== a  DONE  rev=1  (ok)\n' > "$OUT"
run_here; eq "$W_RC" 2 "強制終了の後でも次の監視が動く（ロックが残らない）"
wait 2>/dev/null

# 10. 外側（hook）が強制終了された後の孤児は、通知を消費しない
new_case t10
printf '== a  DONE  rev=1  (ok)\n' > "$OUT"
( printf '{"cwd":"%s"}' "$CASE" | REX_BLOCK=block:P REXCO_STATE="$ST" REXCO_BIN="$TMP/stub.sh" STUB_OUT="$OUT" STUB_LOG="$CASE/log" \
  STUB_SLEEP=2 REXCO_WATCH_WAIT=2 sh "$WATCH" >/dev/null 2>&1 ) &
sleep 1
_o=$(ps -axo pid,command | awk -v w="sh $WATCH" 'index($0,w) && !index($0,"--here") && !/awk/ && !/lockf/ {print $1; exit}')
kill -9 "$_o" 2>/dev/null; sleep 3
eq "$(cat "$ST.watch.seen" 2>/dev/null)" "" "外側が消えた後の孤児は通知済みにしない"
wait 2>/dev/null
run_hook block:P; eq "$W_RC" 2 "孤児の後の次の hook が通知できる"

# 11. タスクが 0 件になったら履歴を捨て、同名タスクの再利用を通知する
new_case t11
printf '== a  GONE  rev=-\n' > "$OUT"
run_here; eq "$W_RC" 2 "GONE を通知する"
rm -rf "$ST"/a "$ST"/b
run_here
mkdir -p "$ST/a"; printf 'block=block:A\n' > "$ST/a/meta"
run_here; eq "$W_RC" 2 "タスクが 0 件を挟んだ同名の再利用を再通知する"

# 12. 外側がある内側は通知済みを自分で確定せず、外側の確定を待つ（ゾンビや判定後の KILL でも消費しない）
new_case t12
printf '== a  DONE  rev=1  (ok)\n' > "$OUT"
W_OUT=$(REXCO_WATCH_OWNER=$$ REXCO_WATCH_LOCKED=1 REXCO_STATE="$ST" REXCO_BIN="$TMP/stub.sh" STUB_OUT="$OUT" STUB_LOG="$CASE/log" \
  REXCO_WATCH_WAIT=1 sh "$WATCH" --here 2>/dev/null); W_RC=$?
eq "$W_RC" 2 "内側は通知を出して exit 2"
eq "$(cat "$ST.watch.seen" 2>/dev/null)" "" "内側は seen を直接書かない"
eq "$(cat "$ST.watch.seen.pending" 2>/dev/null)" "a DONE rev=1" "確定待ちの通知を pending に置く"
run_hook block:P; eq "$W_RC" 2 "外側が確定しなかった通知は、次の hook で再通知される"
run_hook block:P; eq "$W_RC" 0 "外側が確定した通知は、続けて起こさない"

printf '\nSUMMARY: pass=%s fail=%s\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
