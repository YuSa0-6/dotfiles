#!/bin/bash
# git/config と git/hooks/pre-push-betterleaks を、使い捨てのリポジトリからの本物の git push で確かめる。
#   GIT_BIN=/path/to/git   使う git（2.54 以上）。既定は PATH の git
#   WITHOUT_HOOK=1         フックを外して流す。「止まる」テストが失敗すれば、テストがフックを見ている
set -uo pipefail

dotfiles=$(cd "$(dirname "$0")/../.." && pwd -P)
git_bin=$(command -v "${GIT_BIN:-git}")
export MISE_DATA_DIR=${MISE_DATA_DIR:-$HOME/.local/share/mise}

work=$(mktemp -d "${TMPDIR:-/tmp}/pre-push-test.XXXXXX")
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT

# 出荷する git/config を、実機と同じ symlink の形で読ませる。本物の HOME は使わない。
export HOME=$work/home
mkdir -p "$HOME/.config/git"
ln -s "$dotfiles/git/config" "$HOME/.config/git/config"
export GIT_CONFIG_GLOBAL=$HOME/.config/git/config GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
if [[ -n ${WITHOUT_HOOK:-} ]]; then
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=hook.betterleaks.enabled GIT_CONFIG_VALUE_0=false
fi

git() { "$git_bin" "$@"; }

git init -q "$work/probe"
if [[ -z ${WITHOUT_HOOK:-} && $(git -C "$work/probe" hook list pre-push 2>/dev/null) != *betterleaks* ]]; then
  echo "この git は設定ファイルのフックを読みません: $git_bin ($(git --version))" >&2
  exit 2
fi

ok() { echo "ok   - $1"; }
not_ok() { echo "FAIL - $1"; sed 's/^/       /' <<<"${output:-}"; }

# 形の合う偽の GitHub トークンを実行時に作る。固定の文字列をリポジトリに置かないため。
fake_secret() { printf 'gh%s_%s' p "$(LC_ALL=C tr -dc A-Za-z0-9 </dev/urandom | head -c 36)"; }

# 使い捨てのリポジトリと push 先を作り、最初のコミットを push しておく。
new_repo() {
  repo=$work/$1 remote=$work/$1.git
  git init -q --bare "$remote"
  git init -q "$repo"
  cd "$repo" || exit 1
  git remote add origin "$remote"
  commit_file README.md hello
  git push -q origin main 2>/dev/null || { echo "準備の push に失敗: $1" >&2; exit 1; }
}
commit_file() { echo "$2" >"$1" && git add "$1" && git commit -qm "add $1"; }
secret=unused
commit_secret() { secret=$(fake_secret); commit_file "$1" "token = \"$secret\""; }

push() { output=$(git push "$@" 2>&1); status=$?; }
remote_id() { git --git-dir="$remote" rev-parse -q --verify "$1"; }

# 止まる: 終了コードが 0 でなく、push 先に ref が届かず、理由が出て、値は出ない。
expect_stopped() {
  local name=$1 ref=$2 reason=$3
  if ((status != 0)) && [[ $(remote_id "$ref") != "$(git rev-parse HEAD)" && $output == *"$reason"* && $output != *"$secret"* ]]; then
    ok "$name"
  else
    not_ok "$name"
  fi
}
expect_pushed() {
  if ((status == 0)) && [[ $(remote_id "$2") == "$(git rev-parse HEAD)" ]]; then ok "$1"; else not_ok "$1"; fi
}

# 元のフックは、受け取った引数と標準入力を書き残す。
recording_hook() {
  mkdir -p "$1"
  printf '#!/bin/sh\n{ echo "$@"; cat; } >"%s"\n' "$repo.received" >"$1/pre-push"
  chmod +x "$1/pre-push"
  rm -f "$repo.received"
}
expect_received() {
  local expected
  expected="origin $remote
refs/heads/main $(git rev-parse main) refs/heads/main $before"
  if ((status == 0)) && [[ $(cat "$repo.received" 2>/dev/null) == "$expected" ]]; then ok "$1"; else not_ok "$1"; fi
}
case_clean() {
  new_repo clean
  commit_file a.txt safe
  push origin main
  expect_pushed "検出なしで通る" refs/heads/main
}

case_leak() {
  new_repo leak
  commit_secret config.txt
  push origin main
  expect_stopped "検出で止まる" refs/heads/main "秘密情報を検出しました"
  if [[ $output == *"$(git rev-parse HEAD | cut -c1-12)"* && $output == *"config.txt:1"* && $output == *github-pat* ]]; then
    ok "コミット、ファイル、規則を表示する"
  else
    not_ok "コミット、ファイル、規則を表示する"
  fi
  git rm -q config.txt && git commit -qm remove
  push origin main
  expect_stopped "後のコミットで消しても、履歴にあれば止まる" refs/heads/main "秘密情報を検出しました"

  fingerprint=$(awk '$1 == "fingerprint" { print $2; exit }' <<<"$output")
  echo "$fingerprint" >.betterleaksignore
  push origin main
  expect_pushed "表示した fingerprint を .betterleaksignore に足すと通る" refs/heads/main
}

case_config() {
  new_repo config
  commit_secret config.txt
  printf '[extend]\nuseDefault = true\ndisabledRules = ["github-pat", "generic-api-key"]\n' >.betterleaks.toml
  push origin main
  expect_pushed "リポジトリの .betterleaks.toml を使う" refs/heads/main
}

case_old_config() {
  new_repo old-config
  printf '[allowlist]\npaths = ["x"]\n' >.betterleaks.toml
  commit_file a.txt safe
  push origin main
  expect_stopped "読めない .betterleaks.toml（1 系の形式）で止まる" refs/heads/main "検査が失敗しました"
}

# 古い検出が push 先にある状態を、フックを通さずに作る。
case_old_leak() {
  new_repo old-leak
  commit_secret old.txt
  git push -q --no-verify origin main 2>/dev/null
  commit_file b.txt safe
  push origin main
  expect_pushed "push 済みの古い検出では止まらない" refs/heads/main
  git switch -qc feature
  commit_file c.txt safe
  push origin feature
  expect_pushed "push 済みの古い検出から切った新しいブランチも通る" refs/heads/feature
  push "$remote" feature:by-url
  expect_pushed "push 先を URL で書いても、push 済みの検出では止まらない" refs/heads/by-url
}

case_merge() {
  new_repo merge
  git switch -qc feature
  commit_file f.txt safe
  git switch -q main
  commit_secret old.txt
  git push -q --no-verify origin main 2>/dev/null
  git switch -q feature
  git merge -q --no-edit main >/dev/null
  push origin feature
  expect_pushed "push 済みの古い検出を含む main を取り込んだマージも通る" refs/heads/feature
}

# 別の場所で履歴から消したあと、手元の追跡 ref だけが古い。
case_rewritten() {
  new_repo rewritten
  clean_id=$(git rev-parse HEAD)
  commit_secret old.txt
  git push -q --no-verify origin main 2>/dev/null
  git --git-dir="$remote" update-ref refs/heads/main "$clean_id"
  push origin main:refs/heads/again
  expect_stopped "push 先の履歴から消した検出を、もう一度 push すると止まる" refs/heads/again "秘密情報を検出しました"
}

case_branch() {
  new_repo branch
  git switch -qc feature
  commit_secret new.txt
  push origin feature
  expect_stopped "新しいブランチで止まる" refs/heads/feature "秘密情報を検出しました"
}

case_first() {
  new_repo first
  rm -rf "$remote" && git init -q --bare "$remote"
  commit_secret new.txt
  push origin main
  expect_stopped "空の push 先への最初の push で止まる" refs/heads/main "秘密情報を検出しました"
}

case_refs() {
  new_repo refs
  git switch -qc bad
  commit_secret new.txt
  git switch -q main
  commit_file a.txt safe
  push origin main bad
  if ((status != 0)) && [[ $output == *"秘密情報を検出しました"* && $(remote_id refs/heads/main) != "$(git rev-parse main)" && -z $(remote_id refs/heads/bad) ]]; then
    ok "複数の ref の 1 つに検出があれば、すべて止まる"
  else
    not_ok "複数の ref の 1 つに検出があれば、すべて止まる"
  fi
}

case_tag() {
  new_repo tag
  git switch -q --detach
  commit_secret new.txt
  git tag -a v1 -m v1
  push origin v1
  if ((status != 0)) && [[ $output == *"秘密情報を検出しました"* && -z $(remote_id refs/tags/v1) ]]; then ok "注釈つきタグで止まる"; else not_ok "注釈つきタグで止まる"; fi
}

case_blob_tag() {
  new_repo blob-tag
  git tag blob "$(git hash-object -w README.md)"
  push origin blob
  if ((status != 0)) && [[ $output == *"検査できません"* && -z $(remote_id refs/tags/blob) ]]; then ok "コミットを指さないタグで止まる"; else not_ok "コミットを指さないタグで止まる"; fi
}

# push 先だけにあるコミットを上書きする。push 先の ID は手元にない。
case_force() {
  new_repo force
  git clone -q "$remote" "$work/other" 2>/dev/null
  (cd "$work/other" && commit_file other.txt safe && git push -q origin main 2>/dev/null)
  commit_file mine.txt safe
  push --force origin main
  expect_pushed "手元にないコミットを上書きする force push が通る" refs/heads/main
  commit_secret new.txt
  git commit -q --amend -m amended
  push --force origin main
  expect_stopped "force push で止まる" refs/heads/main "秘密情報を検出しました"
}

case_delete() {
  new_repo delete
  git push -q origin main:gone 2>/dev/null
  commit_secret unpushed.txt
  MISE_DATA_DIR=$work/none push origin --delete gone
  if ((status == 0)) && [[ -z $(remote_id refs/heads/gone) ]]; then ok "ブランチの削除は検査しない"; else not_ok "ブランチの削除は検査しない"; fi
}

case_tree() {
  new_repo tree
  git worktree add -q "$work/tree-wt" -b wt
  cd "$work/tree-wt" || exit 1
  commit_file a.txt safe
  push origin wt
  expect_pushed "worktree で、検出なしなら通る" refs/heads/wt
  commit_secret new.txt
  push origin wt
  expect_stopped "worktree で止まる" refs/heads/wt "秘密情報を検出しました"
}

case_hook_fails() {
  new_repo hook-fails
  mkdir -p .git/hooks
  printf '#!/bin/sh\necho repo-hook-says-no >&2\nexit 1\n' >.git/hooks/pre-push
  chmod +x .git/hooks/pre-push
  commit_file a.txt safe
  push origin main
  expect_stopped "リポジトリのフックの失敗は、そのまま push を止める" refs/heads/main "repo-hook-says-no"
}

case_missing() {
  new_repo missing
  commit_file a.txt safe
  MISE_DATA_DIR=$work/none push origin main
  expect_stopped "betterleaks がなければ止まる" refs/heads/main "betterleaks がありません"
}

case_bare_path() {
  new_repo bare-path
  commit_secret new.txt
  PATH=/usr/bin:/bin push origin main
  expect_stopped "PATH に betterleaks がなくても検査する" refs/heads/main "秘密情報を検出しました"
}

case_repo_hook() {
  layout=$1
  new_repo "hooks${layout//\//-}"
  recording_hook "$layout"
  [[ $layout == .git/hooks ]] || git config core.hooksPath "$layout"
  before=$(git rev-parse HEAD)
  commit_file a.txt safe
  push origin main
  expect_received "$layout/pre-push に、同じ引数と標準入力が届く"
  commit_secret new.txt
  push origin main
  expect_stopped "$layout/pre-push があっても止まる" refs/heads/main "秘密情報を検出しました"
}

case_lfs() {
  if command -v git-lfs >/dev/null; then
    new_repo lfs
    git lfs install --local >/dev/null
    git lfs track '*.bin' >/dev/null
    git add .gitattributes
    commit_file big.bin "lfs content"
    push origin main
    object=$(shasum -a 256 big.bin | cut -d' ' -f1)
    if ((status == 0)) && [[ -f $remote/lfs/objects/${object:0:2}/${object:2:2}/$object ]]; then
      ok "Git LFS の pre-push が、実体を push 先に送る"
    else
      not_ok "Git LFS の pre-push が、実体を push 先に送る"
    fi
  else
    echo "skip - Git LFS（git-lfs がない）"
  fi
}

cases=(
  case_clean
  case_leak
  case_config
  case_old_config
  case_old_leak
  case_merge
  case_rewritten
  case_branch
  case_first
  case_refs
  case_tag
  case_blob_tag
  case_force
  case_delete
  case_tree
  case_hook_fails
  case_missing
  case_bare_path
  "case_repo_hook .git/hooks"
  "case_repo_hook .githooks"
  "case_repo_hook .husky"
  case_lfs
)

# ケースごとにリポジトリが別なので、同時に流す。CPU を使い切らないよう 6 本までにする。
for i in "${!cases[@]}"; do
  while (($(jobs -rp | wc -l) >= 6)); do sleep 0.05; done
  # shellcheck disable=SC2086
  (${cases[i]} && echo "$i" >"$work/finished.$i") >"$work/result.$(printf %02d "$i")" 2>&1 &
done
wait
for i in "${!cases[@]}"; do
  [[ -e $work/finished.$i ]] || echo "FAIL - ${cases[i]} が途中で終わった" >>"$work/result.$(printf %02d "$i")"
done
cat "$work"/result.*

passed=$(cat "$work"/result.* | grep -c '^ok ')
failed=$(cat "$work"/result.* | grep -c '^FAIL ')
echo
echo "${passed} 件成功、${failed} 件失敗（$(git --version)、betterleaks $("$MISE_DATA_DIR/installs/betterleaks/latest/betterleaks" version 2>&1 | tail -1)）"
((failed == 0 && passed > 0))
