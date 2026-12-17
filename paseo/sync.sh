#!/usr/bin/env bash
# Paseo の config.json を、公開する部分(このリポジトリ)と非公開の部分に分けて管理する。
# Paseo アプリも config.json を書き換え、パスワードやレジストリの認証情報を同じファイルに入れるため。
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
public_file="$repo_dir/config.public.json"
private_file="${PASEO_PRIVATE_CONFIG:-$HOME/.config/dotfiles-private/paseo/config.private.json}"
live_file="${PASEO_HOME:-$HOME/.paseo}/config.json"

# 非公開側に置くキー。auth と pluginRegistries は秘密値、plugins はこのマシンでの導入先の絶対パスが入る。
private_paths='[["daemon","auth"],["pluginRegistries"],["plugins"]]'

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
    apply) apply ;;
    pull) pull ;;
    diff) show_diff ;;
    *)
      echo "usage: $0 apply|pull|diff" >&2
      exit 64
      ;;
  esac
}

apply() {
  local merged
  merged="$(merge)"
  if [[ -f "$live_file" ]]; then
    cp -p "$live_file" "$live_file.bak"
  else
    mkdir -p "$(dirname "$live_file")"
    install -m 600 /dev/null "$live_file"
  fi
  # Paseo が開いているファイルを差し替えないよう、中身だけを書き換える。
  printf '%s\n' "$merged" >"$live_file"
  echo "wrote $live_file (backup: $live_file.bak)"
  echo "next: paseo reload"
}

pull() {
  [[ -f "$live_file" ]] || { echo "not found: $live_file" >&2; exit 66; }
  mkdir -p "$(dirname "$private_file")"
  jq -S --argjson paths "$private_paths" "$split_defs"'
    delpaths($paths) | without_provider_env
  ' "$live_file" >"$public_file"
  jq -S --argjson paths "$private_paths" "$split_defs"'
    . as $live
    | reduce $paths[] as $p ({};
        ($live | getpath($p)) as $v | if $v == null then . else setpath($p; $v) end)
    | . * ($live | provider_env)
  ' "$live_file" >"$private_file"
  chmod 600 "$private_file"
  echo "wrote $public_file"
  echo "wrote $private_file"
}

show_diff() {
  diff -u <(jq -S . "$live_file") <(merge) && echo "in sync"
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
