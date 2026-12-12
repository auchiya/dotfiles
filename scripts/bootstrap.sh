#!/usr/bin/env bash
# bootstrap.sh — interactive, idempotent Homebrew bootstrap for these dotfiles.
#
# Run this BEFORE `chezmoi apply` on a new machine. It lets you pick which tools
# to install and skips anything that is already installed. Nothing here is run
# by chezmoi (scripts/ is ignored via .chezmoiignore).
#
# Usage:
#   bash "$(chezmoi source-path)/scripts/bootstrap.sh"          # interactive
#   bash scripts/bootstrap.sh --all --yes                       # all missing, no prompts
#   bash scripts/bootstrap.sh --only "git,chezmoi,neovim" --yes # pick by ref
#   bash scripts/bootstrap.sh --list                            # show catalog + status
#   bash scripts/bootstrap.sh --check-env                       # check required env vars / PATH
#   bash scripts/bootstrap.sh --dry-run --all                   # preview without installing
#   bash scripts/bootstrap.sh --apply                           # apply dotfiles when done
#
# Fresh machine (no repo cloned yet):
#   curl -fsSL https://raw.githubusercontent.com/auchiya/dotfiles/master/scripts/bootstrap.sh | bash
#
# Compatible with the bash 3.2 that ships with macOS.

set -uo pipefail

REPO_URL="https://github.com/auchiya/dotfiles.git"
NO_COLOR="${NO_COLOR:-}"

# Keep the caller's PATH: env checks should reflect the shell, not the
# temporary additions find_brew() may make for this run.
ORIGINAL_PATH="${PATH:-}"

# Speed up repeated brew invocations.
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_ENV_HINTS=1
BREW="brew"

# ---------------------------------------------------------------------------
# Tool catalog. Edit this block to add/remove tools.
# Format: group|kind|ref|cmd|description
#   kind: formula | cask | tap | gitdir
#   ref:  Homebrew reference, tap name, or clone URL (for gitdir)
#   cmd:  command provided, or target directory for gitdir (informational;
#         detection uses `brew list`/`brew tap`/directory existence)
# ---------------------------------------------------------------------------
CATALOG=$(cat <<'EOF'
Core CLI|formula|git|git|Version control (required by chezmoi)
Core CLI|formula|chezmoi|chezmoi|Dotfile manager (required)
Core CLI|formula|neovim|nvim|Editor (LazyVim config)
Core CLI|formula|ripgrep|rg|Fast grep (LazyVim dep)
Core CLI|formula|fd|fd|Fast find (LazyVim dep)
Core CLI|formula|fzf|fzf|Fuzzy finder (zsh keybindings)
Core CLI|formula|lazygit|lazygit|Git TUI (config in repo)
Core CLI|formula|tree-sitter-cli|tree-sitter|Parser CLI (LazyVim checkhealth)
Shell|gitdir|https://github.com/ohmyzsh/ohmyzsh.git|~/.oh-my-zsh|Oh My Zsh framework (cloned to ~/.oh-my-zsh)
Shell|formula|zsh-autosuggestions||zsh plugin (sourced from .zshrc)
Shell|formula|zsh-syntax-highlighting||zsh plugin (sourced from .zshrc)
Shell|formula|zoxide|zoxide|Smarter cd (zsh init)
Shell|formula|fnm|fnm|Fast Node manager (zsh init)
Dev tools|formula|gh|gh|GitHub CLI
Dev tools|formula|go|go|Go toolchain
Dev tools|formula|pnpm|pnpm|Node package manager
Dev tools|formula|golangci-lint|golangci-lint|Go linter
Dev tools|formula|temporal|temporal|Temporal CLI
Dev tools|formula|kubernetes-cli|kubectl|Kubernetes CLI
Dev tools|formula|minikube|minikube|Local Kubernetes
Dev tools|formula|btop|btop|System monitor
Dev tools|formula|cloc|cloc|Count lines of code
Dev tools|formula|imagemagick|magick|Image tooling
Taps & extras|tap|anomalyco/tap||Tap required for opencode-v2
Taps & extras|formula|opencode-v2|opencode|OpenCode CLI (from anomalyco tap)
Taps & extras|formula|vite-plus|vite-plus|Vite+ CLI (sourced from .zshrc)
Taps & extras|formula|msedit|edit|Editor helper
GUI apps|cask|ghostty||Terminal emulator (config in repo)
GUI apps|cask|google-chrome||Browser
GUI apps|cask|raycast||Launcher
GUI apps|cask|mos||Scroll smoothing
GUI apps|cask|middleclick||Middle-click helper
GUI apps|cask|dotnet-sdk|dotnet|.NET SDK (PATH set in .zshrc)
GUI apps|cask|claude-code|claude|Claude Code CLI
GUI apps|cask|openlogi||Logi options helper
GUI apps|cask|openmtp||Android file transfer
GUI apps|cask|font-jetbrains-mono-nerd-font||Nerd Font for nvim icons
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
LOG_FILE=""
LOG_DIR="${BOOTSTRAP_LOG_DIR:-$HOME/.local/state/dotfiles-bootstrap}"

# Optional colors (plain output when piped or NO_COLOR is set).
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

# Read a line. Prefer /dev/tty so `curl ... | bash` still works interactively.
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

# Short, human-readable name for a catalog entry (target dir basename for gitdir).
display_name() {
  local i="$1" name
  if [ "${KINDS[$i]}" = gitdir ]; then
    name="$(basename "$(expand_home "${CMDS[$i]}")")"
    printf '%s' "${name#.}"
  else
    printf '%s' "${REFS[$i]}"
  fi
}

is_installed() {
  local kind="$1" ref="$2" target="${3:-}" dir
  case "$kind" in
    formula) "$BREW" list --formula "$ref" >/dev/null 2>&1 ;;
    cask)    "$BREW" list --cask "$ref" >/dev/null 2>&1 ;;
    tap)     "$BREW" tap 2>/dev/null | grep -Fxq "$ref" ;;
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
  local wanted="$1" i ref cmd name
  local wanted_lower name_lower
  wanted_lower="$(printf '%s' "$wanted" | tr '[:upper:]' '[:lower:]')"
  # Exact ref/command names first (e.g. "rg", "git", "~/.oh-my-zsh").
  for ((i = 0; i < N; i++)); do
    ref="${REFS[$i]}"
    cmd="${CMDS[$i]}"
    if [ "$ref" = "$wanted" ] || [ "$cmd" = "$wanted" ]; then
      add_selected "$i"
      return 0
    fi
  done
  # Then match the basename of a gitdir target (e.g. "oh-my-zsh").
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
find_brew() {
  if command -v brew >/dev/null 2>&1; then
    BREW="$(command -v brew)"
    return 0
  fi
  local p
  for p in /opt/homebrew/bin/brew /usr/local/bin/brew "$HOME/.homebrew/bin/brew"; do
    if [ -x "$p" ]; then
      BREW="$p"
      eval "$("$p" shellenv 2>/dev/null)" || true
      export PATH
      return 0
    fi
  done
  return 1
}

ensure_brew() {
  if find_brew; then
    ok "Homebrew: $BREW"
    return 0
  fi

  warn "Homebrew is not installed."
  if confirm "Install Homebrew now? (https://brew.sh)"; then
    info "Installing Homebrew..."
    if /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; then
      find_brew || { err "Homebrew install finished but brew is not on PATH. Open a new shell and re-run."; exit 1; }
      ok "Homebrew installed: $BREW"
      return 0
    else
      err "Homebrew installation failed."
      exit 1
    fi
  else
    err "Homebrew is required. Install it from https://brew.sh and re-run."
    exit 1
  fi
}

ensure_clt() {
  if [ "$(uname -s)" != "Darwin" ]; then
    return 0
  fi
  if xcode-select -p >/dev/null 2>&1; then
    return 0
  fi
  warn "Xcode Command Line Tools are missing (needed to build native gems/parsers)."
  if confirm "Trigger the Command Line Tools installer?"; then
    xcode-select --install || true
    info "A dialog should appear. Finish it, then re-run this script."
  fi
}

# macOS ships /bin/zsh, so zsh is deliberately not a Homebrew entry here.
# Only check that a zsh binary is available; never install it.
ensure_zsh() {
  if command -v zsh >/dev/null 2>&1 || [ -x /bin/zsh ]; then
    return 0
  fi
  warn "zsh is not available. macOS ships /bin/zsh — check your PATH."
}

# ---------------------------------------------------------------------------
# UI
# ---------------------------------------------------------------------------
render() {
  local i idx marker status group=""
  if [ -t 1 ]; then printf '\033[2J\033[H'; fi
  printf '%sHomebrew bootstrap%s — pick tools to install\n' "$C_BOLD" "$C_RESET"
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
    printf ' %s %2d) %-27s %s' "$marker" "$idx" "$(display_name "$i")" "$status"
    if [ "${KINDS[$i]}" != gitdir ] && [ -n "${CMDS[$i]}" ] && [ "${CMDS[$i]}" != "${REFS[$i]}" ]; then
      printf ' %s(cmd: %s)%s' "$C_DIM" "${CMDS[$i]}" "$C_RESET"
    fi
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
  info "Homebrew tool catalog"
  info "Legend: [installed] / [missing]  —  kinds: formula | cask | tap | gitdir"
  for ((i = 0; i < N; i++)); do
    if [ "${SECTIONS[$i]}" != "$group" ]; then
      group="${SECTIONS[$i]}"
      printf '\n%s\n' "$group"
    fi
    if [ "${INSTALLED[$i]}" = 1 ]; then status="installed"; else status="missing "; fi
    printf '  %2d) %-30s %-8s %-9s %s\n' "$i" "$(display_name "$i")" "${KINDS[$i]}" "$status" "${DESCS[$i]}"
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
# so this script's own PATH changes don't mask a real shell problem.
check_env_for() {
  local i="$1" name dir cmd brewbin
  name="$(display_name "$i")"
  case "$name" in
    opencode-v2)
      dir="$HOME/.opencode/bin"
      if path_has "$ORIGINAL_PATH" "$dir"; then
        ok "  env   opencode: PATH ok ($dir)"
      else
        warn "  env   opencode: '$dir' not in shell PATH (.zshrc adds it)"
      fi
      ;;
    oh-my-zsh)
      if [ "${ZSH:-}" = "$HOME/.oh-my-zsh" ]; then
        ok "  env   oh-my-zsh: ZSH=$ZSH"
      else
        warn "  env   oh-my-zsh: set ZSH=~/.oh-my-zsh in ~/.zshrc"
      fi
      ;;
    vite-plus)
      if [ -f "$HOME/.config/vite-plus/env" ]; then
        ok "  env   vite-plus: env file present"
      else
        warn "  env   vite-plus: ~/.config/vite-plus/env missing (.zshrc sources it)"
      fi
      ;;
    *)
      if command -v brew >/dev/null 2>&1; then
        brewbin="$(brew --prefix 2>/dev/null)/bin"
        if [ -n "$brewbin" ] && ! path_has "$ORIGINAL_PATH" "$brewbin"; then
          warn "  env   $name: brew bin ($brewbin) not in shell PATH; check .zprofile"
          return 0
        fi
      fi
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
  local i name need=""
  for i in $SELECTED; do
    case "${KINDS[$i]}" in
      formula|cask|tap) need="$need brew" ;;
      gitdir) need="$need git" ;;
    esac
  done
  local seen=""
  for name in $need; do
    case " $seen " in *" $name "*) continue ;; esac
    seen="$seen $name"
    if command -v "$name" >/dev/null 2>&1; then
      ok "  env   prerequisite '$name': $(command -v "$name")"
    else
      warn "  env   prerequisite '$name' missing (needed by selection)"
    fi
  done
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
    tap)     run_logged "$BREW" tap "$ref" || true ;;
    formula) run_logged "$BREW" install "$ref" || true ;;
    cask)    run_logged "$BREW" install --cask "$ref" || true ;;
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
  esac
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

  # Taps first (a selected formula may come from a selected tap), then formulas,
  # then git clones (need git), then casks.
  for order in tap formula gitdir cask; do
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
Usage: bootstrap.sh [options]

Options:
  (no args)       Interactive multi-select menu (default).
  --all           Select every missing tool, without the menu.
  --only LIST     Comma-separated refs/commands to select (e.g. "git,chezmoi,rg,oh-my-zsh").
  --yes           Assume yes for all prompts.
  --dry-run       Show what would be installed; do not install.
  --list          Print the catalog with install status and exit.
  --check-env     Check required env vars / PATH entries and exit (no install).
  --apply         After installing, apply the dotfiles (or init from repo).
  -h, --help      Show this help.

All output is shown in the terminal and saved to
~/.local/state/dotfiles-bootstrap/ (override with BOOTSTRAP_LOG_DIR).
Examples:
  bash scripts/bootstrap.sh
  bash scripts/bootstrap.sh --all --yes
  bash scripts/bootstrap.sh --only "git,chezmoi,neovim,ghostty" --yes
  bash scripts/bootstrap.sh --dry-run --all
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
FAILED=""
ALL=0
parse_args "$@"
init_logging "$@"

if [ "$LIST_ONLY" != 1 ] && [ "$CHECK_ENV" != 1 ]; then
  ensure_brew
  ensure_clt
  ensure_zsh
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
