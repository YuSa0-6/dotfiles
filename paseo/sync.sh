#!/usr/bin/env bash
# Paseo の config.json を、公開する部分(このリポジトリ)と非公開の部分に分けて管理する。
# Paseo アプリも config.json を書き換え、パスワードやレジストリの認証情報を同じファイルに入れるため。
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
public_file="$repo_dir/config.public.json"
private_file="${PASEO_PRIVATE_CONFIG:-$HOME/.config/dotfiles-private/paseo/config.private.json}"
live_file="${PASEO_HOME:-$HOME/.paseo}/config.json"
# 最後に apply か pull をした時点の実機の内容。アプリでの変更を apply が消さないよう、これと比べる。
seen_file="$live_file.seen"

# 非公開側に置くキー。auth と pluginRegistries は秘密値、plugins はこのマシンでの導入先の絶対パスが入る。
# mcpServer はこのマシンを Paseo の外のクライアントに開く設定で、公開用の URL も入る。ほかのマシンには配らない。
private_paths='[["daemon","auth"],["daemon","mcpServer"],["pluginRegistries"],["plugins"]]'

# Paseo は ACP 接続のプロバイダーに appendSystemPrompt もプロファイルの systemPrompt も渡さない。
# Devin が毎回読むファイルに、共通の指示と Devin のプロファイルの役割を書く。
rule_files=("${DEVIN_RULES_FILE:-$HOME/.config/devin/AGENTS.md}")

# プロバイダーの env には API キーが入りうるので、中身は非公開側に回す。
split_defs='
  def provider_env:
    [(.agents.providers // {}) | to_entries[] | select((.value.env // {}) != {})
      | {key, value: {env: .value.env}}]
    | if length == 0 then {} else {agents: {providers: from_entries}} end;
  def without_provider_env:
    if .agents.providers then
      .agents.providers |= map_values(if has("env") then .env = {} else . end)
    else . end;
'

main() {
  case "${1:-}" in
    apply) apply "${2:-}" ;;
    pull) pull ;;
    diff) show_diff ;;
    *)
      echo "usage: $0 apply [--force]|pull|diff" >&2
      exit 64
      ;;
  esac
}

apply() {
  local merged
  merged="$(merge)"
  if [[ -f "$live_file" ]]; then
    [[ "$1" == --force ]] || refuse_unseen_changes "$merged"
    cp -p "$live_file" "$live_file.bak"
  else
    mkdir -p "$(dirname "$live_file")"
    install -m 600 /dev/null "$live_file"
  fi
  # Paseo が開いているファイルを差し替えないよう、中身だけを書き換える。
  printf '%s\n' "$merged" >"$live_file"
  remember_live
  echo "wrote $live_file (backup: $live_file.bak)"
  write_rule_files "$merged"
  echo "next: paseo reload"
}

pull() {
  local public private
  [[ -f "$live_file" ]] || { echo "not found: $live_file" >&2; exit 66; }
  # 実機の設定が壊れているときに2つのファイルを空にしないよう、両方を作り終えてから書く。
  public="$(jq -S --argjson paths "$private_paths" "$split_defs"'
    delpaths($paths) | without_provider_env
  ' "$live_file")"
  private="$(jq -S --argjson paths "$private_paths" "$split_defs"'
    . as $live
    | reduce $paths[] as $p ({};
        ($live | getpath($p)) as $v | if $v == null then . else setpath($p; $v) end)
    | . * ($live | provider_env)
  ' "$live_file")"
  mkdir -p "$(dirname "$private_file")"
  printf '%s\n' "$public" >"$public_file"
  printf '%s\n' "$private" >"$private_file"
  chmod 600 "$private_file"
  remember_live
  echo "wrote $public_file"
  echo "wrote $private_file"
}

refuse_unseen_changes() {
  local live
  live="$(live_digest)"
  if [[ -f "$seen_file" ]]; then
    [[ "$live" == "$(cat "$seen_file")" ]] && return
  elif [[ "$live" == "$(jq -cS . <<<"$1" | shasum -a 256)" ]]; then
    return
  fi
  echo "$live_file が前回の apply か pull のあとで変わっています。" >&2
  echo "アプリでの変更を残すなら先に pull、捨てるなら apply --force。" >&2
  exit 65
}

remember_live() {
  live_digest >"$seen_file"
}

live_digest() {
  jq -cS . "$live_file" | shasum -a 256
}

show_diff() {
  local merged status=0 file
  merged="$(merge)"
  diff -u <(jq -S . "$live_file") <(printf '%s\n' "$merged") || status=1
  for file in "${rule_files[@]}"; do
    diff -u "$file" <(devin_rules "$merged") || status=1
  done
  [[ $status -eq 0 ]] && echo "in sync"
  return $status
}

write_rule_files() {
  local file
  for file in "${rule_files[@]}"; do
    mkdir -p "$(dirname "$file")"
    [[ -f "$file" ]] && cp -p "$file" "$file.bak"
    devin_rules "$1" >"$file"
    echo "wrote $file"
  done
}

devin_rules() {
  jq -r '
    [(.daemon.appendSystemPrompt // ""),
     ((.daemon.agentProfiles // []) | map(select(.provider == "devin") | .systemPrompt // empty) | unique
       | map("次の段落は、依頼文が役割を指定したときだけ適用する。指定がなければ無視する。\n\n" + .))[]]
    | map(select(length > 0)) | join("\n\n")
  ' <<<"$1"
}

merge() {
  local private='{}'
  if [[ -f "$private_file" ]]; then
    private="$(cat "$private_file")"
  else
    echo "note: $private_file がないので公開部分だけを使います" >&2
  fi
  jq -S --argjson private "$private" '. * $private' "$public_file"
}

main "$@"
