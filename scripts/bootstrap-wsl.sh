#!/usr/bin/env bash
# bootstrap-wsl.sh — interactive, idempotent bootstrap for Ubuntu/Debian on WSL.
#
# WSL counterpart of scripts/bootstrap.sh. Same menu and flags, but apt instead
# of Homebrew, bash/Oh My Bash instead of zsh/Oh My Zsh, and official installers
# for tools apt doesn't package well. GUI apps/fonts stay on the Windows side.
#
# Run this BEFORE `chezmoi apply` on a new WSL distro. Nothing under scripts/ is
# run by chezmoi (see .chezmoiignore).
#
# Usage:
#   bash "$(chezmoi source-path)/scripts/bootstrap-wsl.sh"              # interactive
#   bash scripts/bootstrap-wsl.sh --all --yes                          # all missing
#   bash scripts/bootstrap-wsl.sh --only "git,chezmoi,lazygit" --yes    # pick by name
#   bash scripts/bootstrap-wsl.sh --list                               # catalog + status
#   bash scripts/bootstrap-wsl.sh --dry-run --all                      # preview only
#   bash scripts/bootstrap-wsl.sh --apply                              # apply dotfiles when done
#
# Fresh machine (no repo cloned yet):
#   curl -fsSL https://raw.githubusercontent.com/auchiya/dotfiles/master/scripts/bootstrap-wsl.sh | bash

set -uo pipefail

REPO_URL="https://github.com/auchiya/dotfiles.git"
NO_COLOR="${NO_COLOR:-}"

# Keep the caller's PATH so env checks can report what the *shell* needs,
# not the temporary dirs this script adds for its own use.
ORIGINAL_PATH="${PATH:-}"

# Tool installers drop binaries here; make them visible to this script too.
export PATH="$HOME/.local/bin:$HOME/bin:$HOME/.local/share/fnm:$HOME/.fnm:$HOME/.opencode/bin:$PATH"
export DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------------------
# Tool catalog. Edit this block to add/remove tools.
# Format: group|kind|ref|cmd|description
#   kind: apt | script | gitdir | custom
#   apt:    ref = apt package, cmd = command it provides
#   script: ref = installer URL, cmd = command to check
#   gitdir: ref = clone URL, cmd = target directory
#   custom: ref = shell command to run, cmd = command to check
# ---------------------------------------------------------------------------
CATALOG=$(cat <<'EOF'
Core CLI|apt|git|git|Version control (required by chezmoi)
Core CLI|script|https://get.chezmoi.io/lb|chezmoi|Dotfile manager (official installer, ~/.local/bin)
Core CLI|apt|neovim|nvim|Editor (LazyVim config)
Core CLI|apt|ripgrep|rg|Fast grep (LazyVim dep)
Core CLI|apt|fd-find|fdfind|Fast find (LazyVim dep; symlinked as `fd`)
Core CLI|apt|fzf|fzf|Fuzzy finder (bash keybindings)
Core CLI|script|https://raw.githubusercontent.com/jesseduffield/lazygit/HEAD/install.sh|lazygit|Git TUI (config in repo)
Core CLI|apt|tree-sitter-cli|tree-sitter|Parser CLI (LazyVim checkhealth)
Shell (bash)|apt|bash-completion||Bash completions
Shell (bash)|gitdir|https://github.com/ohmybash/oh-my-bash.git|~/.oh-my-bash|Oh My Bash framework (bash equivalent of Oh My Zsh)
Shell (bash)|apt|zoxide|zoxide|Smarter cd (bash init)
Shell (bash)|script|https://fnm.vercel.app/install|fnm|Fast Node manager (bash init)
Dev tools|apt|gh|gh|GitHub CLI
Dev tools|apt|golang-go|go|Go toolchain
Dev tools|apt|nodejs|node|Node.js runtime
Dev tools|apt|npm|npm|Node package manager
Dev tools|custom|npm install -g pnpm|pnpm|Node package manager (via npm)
Dev tools|apt|btop|btop|System monitor
Dev tools|apt|cloc|cloc|Count lines of code
Dev tools|apt|imagemagick|magick|Image tooling
Dev tools|script|https://opencode.ai/v2/install|opencode|OpenCode CLI (official installer)
Dev tools|custom|npm install -g @anthropic-ai/claude-code|claude|Claude Code CLI (via npm)
EOF
)

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
declare -a SECTIONS KINDS REFS CMDS DESCS INSTALLED
N=0
SELECTED=""
ASSUME_YES=0
DRY_RUN=0
DO_APPLY=0
CHECK_ENV=0
ONLY=""
LIST_ONLY=0
ALL=0
FAILED=""
SUDO=""
APT_UPDATED=0
LOG_FILE=""
LOG_DIR="${BOOTSTRAP_LOG_DIR:-$HOME/.local/state/dotfiles-bootstrap}"

if [ -z "$NO_COLOR" ] && [ -t 1 ]; then
  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
  C_OK=$'\033[32m'; C_WARN=$'\033[33m'; C_ERR=$'\033[31m'; C_SEL=$'\033[36m'
else
  C_RESET=""; C_BOLD=""; C_DIM=""; C_OK=""; C_WARN=""; C_ERR=""; C_SEL=""
fi

# ---------------------------------------------------------------------------
# Logging: everything the script says goes to the terminal AND to a run log.
# Install commands are piped through tee via run_logged() below.
# ---------------------------------------------------------------------------
log_plain() {
  [ -n "$LOG_FILE" ] || return 0
  printf '%s  %s\n' "$(date '+%H:%M:%S')" "$*" >> "$LOG_FILE"
}

init_logging() {
  local name
  if ! mkdir -p "$LOG_DIR" 2>/dev/null; then
    warn "Cannot create log dir $LOG_DIR — logging disabled."
    return 0
  fi
  name="$(basename "$0" .sh)"
  LOG_FILE="$LOG_DIR/${name}-$(date '+%Y%m%d-%H%M%S')-$$.log"
  {
    printf '=== %s run ===\n' "$name"
    printf 'started: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf 'script:  %s\n' "$0"
    printf 'os:      %s\n' "$(uname -s)"
    printf 'user:    %s\n' "$(id -un)"
    printf 'args:    %s\n' "$*"
    printf '\n'
  } > "$LOG_FILE"
  ln -sf "$LOG_FILE" "$LOG_DIR/latest-${name}.log" 2>/dev/null || true
  info "Log file: $LOG_FILE"
  info "Latest:   $LOG_DIR/latest-${name}.log"
}

# Run a command with its output shown on screen and appended to the log.
# Returns the command's exit code (not tee's).
run_logged() {
  local rc
  "$@" 2>&1 | tee -a "${LOG_FILE:-/dev/null}"
  rc=${PIPESTATUS[0]}
  return "$rc"
}

install_via_url() {
  local url="$1"
  shift
  curl -fsSL "$url" | bash "$@"
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info()  { printf '%s\n' "$*"; log_plain "$*"; }
ok()    { printf '%s%s%s\n' "$C_OK" "$*" "$C_RESET"; log_plain "$*"; }
warn()  { printf '%s%s%s\n' "$C_WARN" "$*" "$C_RESET"; log_plain "WARN: $*"; }
err()   { printf '%s%s%s\n' "$C_ERR" "$*" "$C_RESET" >&2; log_plain "ERROR: $*"; }
title() { printf '\n%s%s%s\n' "$C_BOLD" "$*" "$C_RESET"; log_plain ""; log_plain "== $* =="; }

read_input() {
  local __var="$1"
  if [ -t 0 ]; then
    IFS= read -r "$__var"
  elif [ -r /dev/tty ]; then
    IFS= read -r "$__var" </dev/tty
  else
    IFS= read -r "$__var"
  fi
}

confirm() {
  local prompt="$1" ans
  [ "$ASSUME_YES" = 1 ] && return 0
  printf '%s [y/N] ' "$prompt"
  read_input ans || return 1
  case "$ans" in
    y|Y|yes|YES|Yes) return 0 ;;
    *) return 1 ;;
  esac
}

expand_home() {
  case "$1" in
    "~"|"~/"*) printf '%s%s' "$HOME" "${1#\~}" ;;
    *) printf '%s' "$1" ;;
  esac
}

display_name() {
  local i="$1" name
  case "${KINDS[$i]}" in
    gitdir)
      name="$(basename "$(expand_home "${CMDS[$i]}")")"
      printf '%s' "${name#.}"
      ;;
    script|custom) printf '%s' "${CMDS[$i]}" ;;
    *) printf '%s' "${REFS[$i]}" ;;
  esac
}

is_installed() {
  local kind="$1" ref="$2" target="$3" dir
  case "$kind" in
    apt)     dpkg-query -W -f='${Status}' "$ref" 2>/dev/null | grep -q "install ok installed" ;;
    script|custom) command -v "$target" >/dev/null 2>&1 ;;
    gitdir)  dir="$(expand_home "$target")"; [ -d "$dir/.git" ] ;;
    *)       return 1 ;;
  esac
}

load_catalog() {
  local line group kind ref cmd desc
  while IFS='|' read -r group kind ref cmd desc; do
    [ -z "$group" ] && continue
    case "$group" in \#*) continue ;; esac
    SECTIONS[$N]="$group"
    KINDS[$N]="$kind"
    REFS[$N]="$ref"
    CMDS[$N]="$cmd"
    DESCS[$N]="$desc"
    if is_installed "$kind" "$ref" "$cmd"; then INSTALLED[$N]=1; else INSTALLED[$N]=0; fi
    N=$((N + 1))
  done <<EOF
$CATALOG
EOF
}

is_selected() {
  case " $SELECTED " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

add_selected() {
  is_selected "$1" || SELECTED="$SELECTED $1"
}

remove_selected() {
  local target="$1" out="" s
  for s in $SELECTED; do
    [ "$s" = "$target" ] || out="$out $s"
  done
  SELECTED="$out"
}

toggle_selected() {
  if is_selected "$1"; then remove_selected "$1"; else add_selected "$1"; fi
}

select_all_missing() {
  local i
  SELECTED=""
  for ((i = 0; i < N; i++)); do
    [ "${INSTALLED[$i]}" = 0 ] && add_selected "$i"
  done
}

select_by_ref() {
  local wanted="$1" i ref cmd name wanted_lower name_lower
  wanted_lower="$(printf '%s' "$wanted" | tr '[:upper:]' '[:lower:]')"
  # Exact ref / command names first (e.g. "rg", "git", "lazygit").
  for ((i = 0; i < N; i++)); do
    ref="${REFS[$i]}"
    cmd="${CMDS[$i]}"
    if [ "$ref" = "$wanted" ] || [ "$cmd" = "$wanted" ]; then
      add_selected "$i"
      return 0
    fi
  done
  # Then the short name of a gitdir target (e.g. "oh-my-bash").
  for ((i = 0; i < N; i++)); do
    [ "${KINDS[$i]}" = gitdir ] || continue
    name="$(basename "${CMDS[$i]}")"
    name="${name#.}"
    name_lower="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')"
    if [ "$name_lower" = "$wanted_lower" ]; then
      add_selected "$i"
      return 0
    fi
  done
  warn "Unknown tool: $wanted"
  return 1
}

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------
ensure_apt() {
  if [ "$(uname -s)" != "Linux" ]; then
    err "This script is for Ubuntu/Debian on WSL (got $(uname -s))."
    exit 1
  fi
  if grep -qi microsoft /proc/version 2>/dev/null; then
    ok "WSL detected"
  else
    warn "Not detected as WSL — continuing anyway (still needs apt)."
  fi
  if ! command -v apt-get >/dev/null 2>&1; then
    err "apt-get is required (Ubuntu/Debian). Other distros aren't supported yet."
    exit 1
  fi
  if [ "$(id -u)" = 0 ]; then
    SUDO=""
  elif command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    err "sudo is required to run apt as a normal user."
    exit 1
  fi
  ok "Package manager: apt (${SUDO:-root})"
}

ensure_apt_updated() {
  [ "$APT_UPDATED" = 0 ] || return 0
  [ "$DRY_RUN" = 1 ] && return 0
  info "Refreshing apt package lists ..."
  local update_cmd=()
  [ -n "$SUDO" ] && update_cmd+=("$SUDO")
  update_cmd+=(apt-get update -qq)
  if run_logged "${update_cmd[@]}"; then
    APT_UPDATED=1
  else
    warn "apt-get update failed; trying to continue with cached lists."
    APT_UPDATED=1
  fi
}

ensure_bash() {
  if command -v bash >/dev/null 2>&1 || [ -x /bin/bash ]; then
    return 0
  fi
  warn "bash is not available — Ubuntu ships /bin/bash. Check your PATH."
}

# ---------------------------------------------------------------------------
# UI
# ---------------------------------------------------------------------------
render() {
  local i idx marker status group=""
  if [ -t 1 ]; then printf '\033[2J\033[H'; fi
  printf '%sWSL bootstrap%s — pick tools to install\n' "$C_BOLD" "$C_RESET"
  printf '%s%s[installed]%s  %s[ missing ]%s  %s> selected%s\n' \
    "$C_DIM" "$C_OK" "$C_RESET" "$C_WARN" "$C_RESET" "$C_SEL" "$C_RESET"
  info ""
  for ((i = 0; i < N; i++)); do
    if [ "${SECTIONS[$i]}" != "$group" ]; then
      group="${SECTIONS[$i]}"
      printf '%s%s%s\n' "$C_BOLD" "$group" "$C_RESET"
    fi
    if [ "${INSTALLED[$i]}" = 1 ]; then
      status="${C_OK}installed${C_RESET}"
    else
      status="${C_WARN}missing ${C_RESET}"
    fi
    if is_selected "$i"; then marker="${C_SEL}*${C_RESET}"; else marker=" "; fi
    idx=$i
    printf ' %s %2d) %-27s %-8s %s' "$marker" "$idx" "$(display_name "$i")" "${KINDS[$i]}" "$status"
    info ""
  done
  info ""
  info "Commands: numbers to toggle (e.g. '1 4 7') | a=all missing | n=none | d=done | q=quit"
  printf 'Selected: %s\n> ' "$(printf '%s' "$SELECTED" | wc -w | tr -d ' ')"
}

menu() {
  local line token
  while true; do
    render
    if ! read_input line; then
      info ""
      break
    fi
    case "$line" in
      ""|d|D) break ;;
      q|Q) info "Aborted."; exit 1 ;;
      a|A) select_all_missing ;;
      n|N) SELECTED="" ;;
      *)
        for token in $line; do
          case "$token" in
            ''|*[!0-9]*) warn "Ignoring: $token" ;;
            *)
              if [ "$token" -ge 0 ] && [ "$token" -lt "$N" ]; then
                toggle_selected "$token"
              else
                warn "Out of range: $token"
              fi
              ;;
          esac
        done
        ;;
    esac
  done
}

print_list() {
  local i group="" status
  info "WSL tool catalog"
  info "Legend: [installed] / [missing]  —  kinds: apt | script | gitdir | custom"
  for ((i = 0; i < N; i++)); do
    if [ "${SECTIONS[$i]}" != "$group" ]; then
      group="${SECTIONS[$i]}"
      printf '\n%s\n' "$group"
    fi
    if [ "${INSTALLED[$i]}" = 1 ]; then status="installed"; else status="missing "; fi
    printf '  %2d) %-27s %-8s %-9s %s\n' "$i" "$(display_name "$i")" "${KINDS[$i]}" "$status" "${DESCS[$i]}"
  done
}

# ---------------------------------------------------------------------------
# Environment checks
# ---------------------------------------------------------------------------
path_has() {
  case ":$1:" in
    *":$2:"*) return 0 ;;
    *) return 1 ;;
  esac
}

# Checks env setup for one tool against the caller's PATH (ORIGINAL_PATH),
# so this script's own PATH additions don't mask a real shell problem.
check_env_for() {
  local i="$1" name dir cmd
  name="$(display_name "$i")"
  case "$name" in
    chezmoi|lazygit|fd-find|pnpm|claude)
      dir="$HOME/.local/bin"
      if path_has "$ORIGINAL_PATH" "$dir"; then
        ok "  env   $name: PATH ok ($dir)"
      else
        warn "  env   $name: '$dir' not in shell PATH (dot_bashrc adds it)"
      fi
      ;;
    opencode)
      dir="$HOME/.opencode/bin"
      if path_has "$ORIGINAL_PATH" "$dir"; then
        ok "  env   $name: PATH ok ($dir)"
      else
        warn "  env   $name: '$dir' not in shell PATH (dot_bashrc adds it)"
      fi
      ;;
    fnm)
      if path_has "$ORIGINAL_PATH" "$HOME/.local/share/fnm" || path_has "$ORIGINAL_PATH" "$HOME/.fnm"; then
        ok "  env   fnm: PATH ok"
      else
        warn "  env   fnm: fnm dir not in shell PATH (dot_bashrc adds it)"
      fi
      ;;
    oh-my-bash)
      if [ "${OSH:-}" = "$HOME/.oh-my-bash" ]; then
        ok "  env   oh-my-bash: OSH=$OSH"
      else
        warn "  env   oh-my-bash: set OSH=~/.oh-my-bash in ~/.bashrc"
      fi
      ;;
    bash-completion)
      if [ -f /etc/bash_completion ]; then
        ok "  env   bash-completion: /etc/bash_completion present"
      else
        warn "  env   bash-completion: /etc/bash_completion missing"
      fi
      ;;
    *)
      cmd="${CMDS[$i]}"
      if [ -n "$cmd" ]; then
        if command -v "$cmd" >/dev/null 2>&1; then
          ok "  env   $name: '$cmd' on PATH ($(command -v "$cmd"))"
        else
          warn "  env   $name: '$cmd' not found on PATH"
        fi
      fi
      ;;
  esac
}

check_env_pre() {
  title "Environment check (before install)"
  if [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
    ok "  env   HOME: $HOME"
  else
    err "  env   HOME is unset or not a directory"
  fi
  if [ -n "$ORIGINAL_PATH" ]; then
    ok "  env   PATH: set"
  else
    err "  env   PATH is empty"
  fi
  local i name need="" seen=""
  for i in $SELECTED; do
    case "${KINDS[$i]}" in
      script) need="$need curl" ;;
      custom) need="$need npm" ;;
      gitdir) need="$need git" ;;
    esac
    name="$(display_name "$i")"
    case "$name" in
      fnm) need="$need unzip" ;;
      opencode) need="$need tar" ;;
    esac
  done
  for name in $need; do
    case " $seen " in *" $name "*) continue ;; esac
    seen="$seen $name"
    if command -v "$name" >/dev/null 2>&1; then
      ok "  env   prerequisite '$name': $(command -v "$name")"
    else
      warn "  env   prerequisite '$name' missing (needed by selection)"
    fi
  done
  info "  Note: this run temporarily adds ~/.local/bin, ~/.opencode/bin and fnm dirs to PATH."
}

check_env_post() {
  title "Environment check (after install)"
  local i
  for i in $SELECTED; do
    check_env_for "$i"
  done
}

check_env_all() {
  title "Environment check (all tools)"
  if [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
    ok "  env   HOME: $HOME"
  else
    err "  env   HOME is unset or not a directory"
  fi
  if [ -n "$ORIGINAL_PATH" ]; then
    ok "  env   PATH: set"
  else
    err "  env   PATH is empty"
  fi
  ok "  env   shell: ${SHELL:-unset}"
  local i
  for ((i = 0; i < N; i++)); do
    check_env_for "$i"
  done
}

# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------
post_install() {
  case "$1" in
    fd-find)
      mkdir -p "$HOME/.local/bin"
      if [ ! -e "$HOME/.local/bin/fd" ] && command -v fdfind >/dev/null 2>&1; then
        ln -s "$(command -v fdfind)" "$HOME/.local/bin/fd" || true
      fi
      ;;
  esac
}

install_one() {
  local kind="$1" ref="$2" target="$3" label="$4" dir
  if is_installed "$kind" "$ref" "$target"; then
    ok "  skip   $label (already installed)"
    return 0
  fi
  if [ "$DRY_RUN" = 1 ]; then
    info "  would  $label [$kind: $ref]"
    return 0
  fi
  info "  install $label [$kind: $ref] ..."
  case "$kind" in
    apt)
      ensure_apt_updated
      local apt_cmd=()
      [ -n "$SUDO" ] && apt_cmd+=("$SUDO")
      apt_cmd+=(apt-get install -y "$ref")
      run_logged "${apt_cmd[@]}" || true
      ;;
    script)
      case "$ref" in
        *fnm.vercel.app*) run_logged install_via_url "$ref" --skip-shell || true ;;
        *opencode.ai*)    run_logged install_via_url "$ref" --no-modify-path || true ;;
        *)                run_logged install_via_url "$ref" || true ;;
      esac
      ;;
    gitdir)
      dir="$(expand_home "$target")"
      if [ -e "$dir" ]; then
        warn "  skip   $label ($dir exists but is not a git checkout — left alone)"
        return 0
      fi
      if ! command -v git >/dev/null 2>&1; then
        err "  failed $label (git is required to clone; select git too)"
        return 1
      fi
      run_logged git clone --depth=1 "$ref" "$dir" || true
      ;;
    custom)
      # apt's npm defaults to a root-owned prefix. Keep global packages in
      # ~/.local (already on PATH) so no sudo and no ~/.npmrc token is needed.
      run_logged env "npm_config_prefix=$HOME/.local" bash -c "$ref" || true
      ;;
  esac
  post_install "$ref"
  if is_installed "$kind" "$ref" "$target"; then
    ok "  done   $label"
    return 0
  fi
  warn "  failed $label (install finished but tool not detected)"
  return 1
}

install_selected() {
  local i kind ref label order
  [ -n "$SELECTED" ] || { warn "Nothing selected."; return 0; }

  title "Installing selected tools"
  # apt first, then official installers, then git clones, then npm-based customs.
  for order in apt script gitdir custom; do
    for i in $SELECTED; do
      kind="${KINDS[$i]}"
      ref="${REFS[$i]}"
      [ "$kind" = "$order" ] || continue
      label="$(display_name "$i")"
      install_one "$kind" "$ref" "${CMDS[$i]}" "$label" || FAILED="$FAILED $label"
    done
  done
}

summary() {
  local i
  local ok_list="" missing_list="" total_installed=0
  for ((i = 0; i < N; i++)); do
    if is_installed "${KINDS[$i]}" "${REFS[$i]}" "${CMDS[$i]}"; then
      total_installed=$((total_installed + 1))
      if is_selected "$i"; then ok_list="$ok_list $(display_name "$i")"; fi
    else
      if is_selected "$i"; then missing_list="$missing_list $(display_name "$i")"; fi
    fi
  done
  title "Summary"
  ok "  OK: $ok_list"
  if [ -n "$missing_list" ]; then
    warn "  Still missing: $missing_list"
  fi
  if [ -n "${FAILED:-}" ]; then
    err "  Failed this run: $FAILED"
  fi
  info "  Catalog status: $total_installed/$N installed"
  info "  GUI apps and fonts are installed on the Windows side (winget/Fonts), not in WSL."
  if [ "$DRY_RUN" = 1 ]; then
    warn "Dry run — nothing was actually installed."
  fi
}

maybe_apply() {
  [ "$DO_APPLY" = 1 ] || return 0
  info ""
  if command -v chezmoi >/dev/null 2>&1 && chezmoi source-path >/dev/null 2>&1; then
    if confirm "Run 'chezmoi apply' now?"; then
      chezmoi apply
    fi
  else
    if confirm "No chezmoi source found. Init from $REPO_URL and apply?"; then
      chezmoi init --apply "$REPO_URL"
    fi
  fi
}

# ---------------------------------------------------------------------------
# Args
# ---------------------------------------------------------------------------
usage() {
  cat <<'EOF'
Usage: bootstrap-wsl.sh [options]

Options:
  (no args)       Interactive multi-select menu (default).
  --all           Select every missing tool, without the menu.
  --only LIST     Comma-separated names to select (e.g. "git,chezmoi,lazygit").
  --yes           Assume yes for all prompts.
  --dry-run       Show what would be installed; do not install.
  --list          Print the catalog with install status and exit.
  --check-env     Check required env vars / PATH entries and exit (no install).
  --apply         After installing, apply the dotfiles (or init from repo).
  -h, --help      Show this help.

All output is shown in the terminal and saved to
~/.local/state/dotfiles-bootstrap/ (override with BOOTSTRAP_LOG_DIR).
Examples:
  bash scripts/bootstrap-wsl.sh
  bash scripts/bootstrap-wsl.sh --all --yes
  bash scripts/bootstrap-wsl.sh --only "git,chezmoi,lazygit,oh-my-bash" --yes
  bash scripts/bootstrap-wsl.sh --dry-run --all
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --all) ALL=1; shift ;;
      --only)
        [ "$#" -ge 2 ] || { err "--only needs a value"; exit 1; }
        ONLY="$2"; shift 2 ;;
      --yes|-y) ASSUME_YES=1; shift ;;
      --dry-run|-n) DRY_RUN=1; shift ;;
      --list) LIST_ONLY=1; shift ;;
      --check-env) CHECK_ENV=1; shift ;;
      --apply) DO_APPLY=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) err "Unknown option: $1"; usage; exit 1 ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
parse_args "$@"
init_logging "$@"

if [ "$LIST_ONLY" != 1 ] && [ "$CHECK_ENV" != 1 ]; then
  ensure_apt
  ensure_bash
fi
load_catalog

if [ "$LIST_ONLY" = 1 ]; then
  print_list
  exit 0
fi

if [ "$CHECK_ENV" = 1 ]; then
  check_env_all
  exit 0
fi

if [ "$ALL" = 1 ]; then
  select_all_missing
elif [ -n "$ONLY" ]; then
  IFS=',' read -r -a wanted <<EOF
$ONLY
EOF
  for w in "${wanted[@]}"; do
    w="$(printf '%s' "$w" | tr -d '[:space:]')"
    [ -n "$w" ] && select_by_ref "$w"
  done
else
  menu
fi

check_env_pre
install_selected
check_env_post
summary
maybe_apply
