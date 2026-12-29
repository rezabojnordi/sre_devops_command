#!/usr/bin/env bash
set -euo pipefail
umask 077

if (( EUID == 0 )); then
  printf 'Run as your regular user. The script calls sudo as needed.\n' >&2
  exit 1
fi

. /etc/os-release
if [[ "${ID:-}" != debian ]]; then
  printf 'This script is intended for Debian.\n' >&2
  exit 1
fi

printf '\n========== 1. PACKAGES ==========\n'
sudo apt-get update
sudo apt-get install -y zsh git pipx clamav ca-certificates curl gpg

if [[ ! -x "$HOME/.cargo/bin/cargo" ]] && ! command -v cargo >/dev/null; then
  sudo apt-get install -y cargo
fi

if [[ ! -x "$HOME/google-cloud-sdk/bin/gcloud" ]] && ! command -v gcloud >/dev/null; then
  if ! apt-cache show google-cloud-cli >/dev/null 2>&1; then
    curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg |
      gpg --batch --dearmor |
      sudo tee /usr/share/keyrings/cloud.google.gpg >/dev/null

    printf '%s\n' \
      'deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main' |
      sudo tee /etc/apt/sources.list.d/google-cloud-sdk.list >/dev/null

    sudo apt-get update
  fi
  sudo apt-get install -y google-cloud-cli
fi

printf '\n========== 2. STAGE CONFIGURATION ==========\n'
config_dir="${ZDOTDIR:-$HOME}"
mkdir -p -- "$config_dir"
stage_dir="$(mktemp -d "$config_dir/.zsh-setup.XXXXXXXX")"
trap 'rm -rf -- "$stage_dir"' EXIT

cat > "$stage_dir/.zsh-portable-env.zsh" <<'ZSH'
typeset -U path PATH
path+=("$HOME/.local/bin")
if [[ -r "$HOME/.cargo/env" ]]; then
  source "$HOME/.cargo/env"
elif [[ -d "$HOME/.cargo/bin" ]]; then
  path+=("$HOME/.cargo/bin")
fi
export PATH
ZSH

cat > "$stage_dir/.zsh-prompt-style.zsh" <<'ZSH'
autoload -Uz vcs_info add-zsh-hook compinit
setopt prompt_subst

if (( ! $+functions[compdef] )); then
  compinit
fi

for sdk_dir in "$HOME/google-cloud-sdk" /usr/lib/google-cloud-sdk; do
  if [[ -r "$sdk_dir/path.zsh.inc" ]]; then
    source "$sdk_dir/path.zsh.inc"
  fi
  if [[ -r "$sdk_dir/completion.zsh.inc" ]]; then
    source "$sdk_dir/completion.zsh.inc"
    break
  fi
done
unset sdk_dir

zstyle ':vcs_info:*' enable git
zstyle ':vcs_info:git:*' formats ' [%b]'
zstyle ':vcs_info:git:*' actionformats ' [%b|%a]'
add-zsh-hook precmd vcs_info

PROMPT=$'%F{cyan}%n@%m%f  %F{blue}%~%f%F{magenta}${vcs_info_msg_0_//\\%/%%}%f\n%F{green}❯%f '
RPROMPT='%(?..%F{red}exit %?%f)'
ZSH

cat > "$stage_dir/.zsh-history.zsh" <<'ZSH'
# Keep an existing custom history path. Never truncate history.
if [[ -z ${HISTFILE:-} ]]; then
  HISTFILE="$HOME/.zsh_history"
fi

# Increase small/default limits without reducing existing larger limits.
(( SAVEHIST >= 100000 )) || SAVEHIST=100000
(( HISTSIZE >= SAVEHIST + 20000 )) || HISTSIZE=$(( SAVEHIST + 20000 ))

# Create the history file privately, only if it does not already exist.
if [[ ! -e "$HISTFILE" && ! -L "$HISTFILE" ]]; then
  (umask 077; mkdir -p -- "${HISTFILE:h}" && : >> "$HISTFILE")
fi
if [[ ! -f "$HISTFILE" || ! -r "$HISTFILE" || ! -w "$HISTFILE" ]]; then
  print -u2 -r -- "WARNING: History file is not readable/writable: $HISTFILE"
fi

# SHARE_HISTORY handles both incremental writes and imports.
unsetopt INC_APPEND_HISTORY INC_APPEND_HISTORY_TIME
setopt APPEND_HISTORY SHARE_HISTORY EXTENDED_HISTORY HIST_SAVE_BY_COPY
setopt HIST_IGNORE_DUPS

# Keep the user's keymap style; bind Ctrl-R in the standard keymaps.
for _history_keymap in main emacs viins vicmd; do
  bindkey -M "$_history_keymap" '^R' history-incremental-search-backward
  bindkey -M "$_history_keymap" '^S' history-incremental-search-forward
done
unset _history_keymap
# Allow Ctrl-S to reach ZLE instead of freezing terminal output.
unsetopt FLOW_CONTROL
ZSH

# Preserve existing startup content; move only our exact source lines to the end.
stage_startup() {
  local name="$1"
  shift
  local line
  local tmp="$stage_dir/$name.tmp"
  if [[ -f "$config_dir/$name" ]]; then
    cat -- "$config_dir/$name" > "$stage_dir/$name"
  else
    touch -- "$stage_dir/$name"
  fi
  for line in "$@"; do
    awk -v line="$line" '$0 != line { print }' "$stage_dir/$name" > "$tmp"
    mv -- "$tmp" "$stage_dir/$name"
  done
  for line in "$@"; do
    printf '%s\n' "$line" >> "$stage_dir/$name"
  done
}

stage_startup .zshenv 'source "${ZDOTDIR:-$HOME}/.zsh-portable-env.zsh"'
stage_startup .zshrc \
  'source "${ZDOTDIR:-$HOME}/.zsh-prompt-style.zsh"' \
  'source "${ZDOTDIR:-$HOME}/.zsh-history.zsh"'

files=(.zsh-portable-env.zsh .zsh-prompt-style.zsh .zsh-history.zsh .zshenv .zshrc)
for name in "${files[@]}"; do
  zsh -fn "$stage_dir/$name"
done

printf '\n========== 3. BACKUP ==========\n'
backup_dir="$(mktemp -d "$HOME/zsh-setup-backup.XXXXXXXX")"
for name in "${files[@]}"; do
  if [[ -e "$config_dir/$name" || -L "$config_dir/$name" ]]; then
    cp -a -- "$config_dir/$name" "$backup_dir/"
  fi
done
if [[ -f "$HOME/.zsh_history" ]]; then
  cp -p -- "$HOME/.zsh_history" "$backup_dir/.zsh_history"
fi
printf 'Backup: %s\n' "$backup_dir"

printf '\n========== 4. INSTALL CONFIGURATION ==========\n'
for name in "${files[@]}"; do
  mv -fT -- "$stage_dir/$name" "$config_dir/$name"
done

printf '\n========== 5. VERIFY ==========\n'
ZDOTDIR="$config_dir" zsh -lic '
  set -e
  print -r -- "Zsh $ZSH_VERSION"
  for tool in git pipx cargo gcloud clamscan; do
    command -v "$tool"
  done
  print -r -- "HISTFILE=$HISTFILE"
  print -r -- "HISTSIZE=$HISTSIZE"
  print -r -- "SAVEHIST=$SAVEHIST"
  [[ -f "$HISTFILE" && -r "$HISTFILE" && -w "$HISTFILE" ]]
  [[ -o SHARE_HISTORY && ! -o INC_APPEND_HISTORY && ! -o INC_APPEND_HISTORY_TIME ]]
  (( SAVEHIST >= 100000 && HISTSIZE > SAVEHIST ))
  binding=$(bindkey -M main "^R")
  print -r -- "Ctrl-R: $binding"
  [[ "$binding" == *"history-incremental-search-backward" ]]
  print -r -- "PASS: History configuration and Ctrl-R"
'

printf '\n========== 6. DEFAULT SHELL ==========\n'
account="$(id -un)"
zsh_path=/usr/bin/zsh
current_shell="$(getent passwd "$account" | cut -d: -f7)"
if [[ "$current_shell" != "$zsh_path" ]]; then
  sudo chsh -s "$zsh_path" "$account"
fi

printf '\nSetup complete. Existing history has not been cleared.\n'
printf 'For an existing Zsh session, source the history config before exiting if you want to try saving its in-memory history.\n'
printf 'Then open a new terminal or run exec zsh -l.\n'
