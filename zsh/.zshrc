# Oh My Zsh
export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="agnoster"
plugins=(git bundler rails ruby brew z)

# extra completions must be on fpath before oh-my-zsh runs compinit
fpath=(~/.grok/completions/zsh $fpath)
source $ZSH/oh-my-zsh.sh

# Rex
command -v rex >/dev/null && source <(rex completion zsh)

[[ "$TERM_PROGRAM" == "kiro" ]] && . "$(kiro --locate-shell-integration-path zsh)"

# ghq list without linked worktrees (a worktree has a .git file, a main checkout a .git directory)
function ghq-repos() {
  local root=$(ghq root) p
  ghq list -p | while read -r p; do
    [[ -d $p/.git ]] && print -r -- "${p#$root/}"
  done
}

# ghq + fzf: Ctrl-G to jump to a ghq-managed repo
function ghq-fzf() {
  local dir
  dir=$(ghq-repos | fzf) && cd "$(ghq root)/$dir"
  zle reset-prompt
}
zle -N ghq-fzf
bindkey '^G' ghq-fzf

# Grok keeps folder trust per folder (a parent entry is not inherited), so record a repo opened via rexp
function grok-trust() {
  local f=~/.grok/trusted_folders.toml
  [[ -d ~/.grok ]] || return 0
  grep -qF "[folders.\"$1\"]" "$f" 2>/dev/null && return 0
  printf '\n[folders."%s"]\ntrusted = true\ndecided_at = %s\n' "$1" "$(date +%s)" >> "$f"
}

# ghq + fzf + rex: pick a repo under ~/workspace and open it as a Rex session named by the repo
function rexp() {
  local dir
  dir=$(ghq-repos | fzf --query "$1") || return
  grok-trust "$(ghq root)/$dir"
  rex new "${dir##*/}" -c "$(ghq root)/$dir" --window Terminal
}

# Added by the Hunk installer (https://hunk.dev)
export PATH="$HOME/.hunk/bin:$PATH"

# >>> grok installer >>>
export PATH="$HOME/.grok/bin:$PATH"
# <<< grok installer <<<

# Antigravity CLI and mise live here
export PATH="$HOME/.local/bin:$PATH"

# mise: keep after other PATH edits so its tool paths come first
eval "$($HOME/.local/bin/mise activate zsh)"

# fzf comes from mise, so load it after mise is active
source <(fzf --zsh)
