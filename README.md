# Dotfiles

Personal dotfiles managed with [chezmoi](https://www.chezmoi.io/). This repo contains configuration for tools I use daily on macOS, Windows (native + WSL), and Ubuntu/WSL.

## What's included

- [Neovim (LazyVim)](https://lazyvim.github.io/) — editor configuration (`~/.config/nvim/`) — **all platforms**
- [Lazygit](https://github.com/jesseduffield/lazygit) — git TUI (`~/.config/lazygit/config.yml`) — macOS + WSL
- [Ghostty](https://ghostty.org/) — terminal emulator config + custom shaders (`~/.config/ghostty/`) — macOS only for now
- [Zsh](https://www.zsh.org/) — shell config (`~/.zshrc`, `~/.zprofile`) — macOS only
- [Bash / Oh My Bash](https://github.com/ohmybash/oh-my-bash) — shell config (`~/.bashrc`) — **WSL only** (Ubuntu's default shell)

On native Windows only Neovim is applied. On WSL, Neovim, `~/.config/lazygit/`, and `~/.bashrc` are applied; zsh/ghostty configs are ignored via the OS-aware rules in `.chezmoiignore`. Other configs will be ported over time.

## Prerequisites

- [chezmoi](https://www.chezmoi.io/install/) (v2.x)
- [git](https://git-scm.com/)
- macOS with [Homebrew](https://brew.sh/) or your package manager of choice (on Windows: Scoop/Chocolatey/WSL)

## Quick start

### Install on a new macOS machine

```bash
# Install chezmoi
brew install chezmoi

# 1) Pick and install the tools your configs expect (interactive, idempotent)
chezmoi init https://github.com/auchiya/dotfiles.git
bash "$(chezmoi source-path)/scripts/bootstrap.sh"

# 2) Apply the configs
chezmoi apply
```

If you don't want to clone the repo first, you can fetch the bootstrap script
directly — it carries its own tool catalog:

```bash
curl -fsSL https://raw.githubusercontent.com/auchiya/dotfiles/master/scripts/bootstrap.sh | bash
```

See [Bootstrap tools](#bootstrap-tools-macos) for all options.

### Install on a new WSL machine (Ubuntu/Debian)

```bash
# Install chezmoi (official installer puts it in ~/.local/bin)
sh -c "$(curl -fsLS https://get.chezmoi.io/lb)"

export PATH="$HOME/.local/bin:$PATH"

# 1) Clone dotfiles and pick the tools to install
chezmoi init https://github.com/auchiya/dotfiles.git
bash "$(chezmoi source-path)/scripts/bootstrap-wsl.sh"

# 2) Apply the configs (includes ~/.bashrc on WSL)
chezmoi apply
```

Or fetch the WSL bootstrap script directly without cloning first:

```bash
curl -fsSL https://raw.githubusercontent.com/auchiya/dotfiles/master/scripts/bootstrap-wsl.sh | bash
```

See [Bootstrap tools (WSL)](#bootstrap-tools-wsl) for all options.

### Install on a new Windows machine

```powershell
# Using Scoop
scoop install chezmoi

# Or using Chocolatey
choco install chezmoi

# Initialize and apply (Neovim config only for now)
chezmoi init --apply https://github.com/auchiya/dotfiles.git
```

Notes for Windows:

- On **native Windows**, only `~/.config/nvim/` is applied (zsh/bash/ghostty/lazygit are ignored until ported). In **WSL**, `~/.bashrc` is applied as well; zsh/ghostty/lazygit remain ignored.
- On **native Windows**, Neovim's default config dir is `%LOCALAPPDATA%\nvim`. A `run_onchange` script creates a directory junction `%LOCALAPPDATA%\nvim` → `~\.config\nvim` so both point at the same chezmoi-managed files. No admin rights required. If `%LOCALAPPDATA%\nvim` already exists as a real directory, the script leaves it alone — merge or delete it and re-run `chezmoi apply`.
- In **WSL**, `~/.config/nvim/` is used directly, as on macOS.
- Sanity check after applying on native Windows: `chezmoi managed` should list only `.config/nvim/**` entries. On WSL it also lists `.bashrc` and `.config/lazygit/**`.

## Bootstrap tools (macOS)

`scripts/bootstrap.sh` installs Homebrew tools **before** `chezmoi apply`, so configs never reference a missing binary. It is interactive, lets you choose exactly what to install, and is idempotent — anything already installed is skipped. Nothing under `scripts/` is run by `chezmoi apply` (see `.chezmoiignore`).

```bash
# Interactive menu: toggle numbers, 'a' = all missing, 'n' = none, 'd' = done
bash "$(chezmoi source-path)/scripts/bootstrap.sh"

# Other useful modes
bash "$(chezmoi source-path)/scripts/bootstrap.sh" --list            # catalog + installed status
bash "$(chezmoi source-path)/scripts/bootstrap.sh" --check-env       # env vars / PATH check
bash "$(chezmoi source-path)/scripts/bootstrap.sh" --all --yes       # install everything missing
bash "$(chezmoi source-path)/scripts/bootstrap.sh" --only "git,chezmoi,rg,ghostty" --yes
bash "$(chezmoi source-path)/scripts/bootstrap.sh" --dry-run --all   # preview only
bash "$(chezmoi source-path)/scripts/bootstrap.sh" --apply           # apply dotfiles when done
```

Behavior:

- Bootstraps Homebrew itself if missing (and offers to trigger the Xcode Command Line Tools installer on macOS).
- Tools are grouped as **Core CLI**, **Shell**, **Dev tools**, **Taps & extras**, and **GUI apps** (casks). Taps are installed before formulas that need them, and git clones after formulas (so git is available).
- The **Shell** group includes `zoxide`, `fzf`, `fnm`, and the two zsh plugins sourced from `.zshrc`, plus **Oh My Zsh** — installed by cloning into `~/.oh-my-zsh` (non-Homebrew `gitdir` kind). `zsh` itself is intentionally not installed from Homebrew: macOS ships `/bin/zsh`, and the script only warns if no zsh binary is available.
- Detection uses `brew list --formula` / `brew list --cask` / `brew tap`, and `~/.oh-my-zsh/.git` for Oh My Zsh, so re-running is safe. An existing directory that isn't a git checkout is left alone.
- Before and after installing, the script checks the environment: required prerequisites (`brew`, `git`, `curl`, `npm`, …), then each tool's command/PATH setup (e.g. `$HOME/.opencode/bin`, `ZSH`, `OSH`). `--check-env` runs those checks on their own without installing.
- Every run prints output to the terminal **and** writes a timestamped log to `~/.local/state/dotfiles-bootstrap/` (e.g. `bootstrap-20261212-140500-12345.log`), with a `latest-bootstrap.log` symlink and full output of each install command. Set `BOOTSTRAP_LOG_DIR` to use a different directory. Logs are excluded from chezmoi by `.chezmoiignore`.
- The catalog lives at the top of the script — edit that block to add or remove tools. (`tree-sitter-cli` provides the `tree-sitter` command; `msedit` provides `edit`.)
- The Nerd Font for nvim icons is included; installed fonts still require a terminal restart.

## Bootstrap tools (WSL)

`scripts/bootstrap-wsl.sh` is the WSL counterpart of the macOS script: same interactive menu, same idempotency, but apt instead of Homebrew. Run it **before** `chezmoi apply` on a fresh Ubuntu/Debian WSL distro.

```bash
bash "$(chezmoi source-path)/scripts/bootstrap-wsl.sh"              # interactive menu
bash "$(chezmoi source-path)/scripts/bootstrap-wsl.sh" --list       # catalog + status
bash "$(chezmoi source-path)/scripts/bootstrap-wsl.sh" --check-env  # env vars / PATH check
bash "$(chezmoi source-path)/scripts/bootstrap-wsl.sh" --all --yes  # install everything missing
bash "$(chezmoi source-path)/scripts/bootstrap-wsl.sh" --only "git,chezmoi,lazygit,oh-my-bash" --yes
bash "$(chezmoi source-path)/scripts/bootstrap-wsl.sh" --dry-run --all
bash "$(chezmoi source-path)/scripts/bootstrap-wsl.sh" --apply
```

Differences from macOS:

- Package manager is **apt** (uses `sudo`; refreshes package lists once before installing). Tools are detected with `dpkg-query`, so re-runs are safe.
- The shell is Ubuntu's system **bash**, not zsh. **Oh My Bash** replaces Oh My Zsh and is cloned into `~/.oh-my-bash`; `bash-completion` is installed via apt. The managed `~/.bashrc` wires up Oh My Bash, fzf, zoxide, and fnm.
- Tools apt doesn't package well use their official installers: `chezmoi` (`get.chezmoi.io/lb`), `lazygit`, `fnm` (`--skip-shell`, since `.bashrc` is managed here), and `opencode` (`--no-modify-path`). `pnpm` and Claude Code are installed via npm. `~/.config/lazygit/config.yml` is applied on WSL too.
- `fd-find` is installed via apt and symlinked to `~/.local/bin/fd` (Debian names the binary `fdfind`). npm-based tools (`pnpm`, Claude Code) use `npm_config_prefix="$HOME/.local"` so they install without sudo.
- Pre/post-install environment checks verify prerequisites (`curl`, `git`, `npm`, `unzip`, `tar`) and shell setup (`~/.local/bin`, `~/.opencode/bin`, fnm dirs, `OSH`). `--check-env` runs them without installing.
- Same run logs as macOS, under `~/.local/state/dotfiles-bootstrap/bootstrap-wsl-*.log`.
- GUI apps (Ghostty, Chrome, Raycast, …) and fonts are **Windows-side** installs — they are intentionally not in this catalog.
- The two scripts are deliberately separate so changes to one can't break the other; keep their catalogs in sync manually.

## Install LazyVim dependencies

The bootstrap script above covers these dependencies on macOS. The nvim config expects the system tools checked by `:checkhealth lazyvim`. Install them manually per machine — nothing under `scripts/` is ever run by `chezmoi apply`.

macOS / Linux / WSL (Homebrew):

```bash
bash "$(chezmoi source-path)/scripts/install-lazyvim-deps.sh"
```

Windows (winget):

```powershell
& "$(chezmoi source-path)\scripts\install-lazyvim-deps.ps1"
```

The scripts install (or confirm) neovim, git, ripgrep, fd, fzf, lazygit, and the tree-sitter CLI. LSP servers, DAP adapters, and related tooling are installed by Mason automatically when nvim starts. A [Nerd Font](https://www.nerdfonts.com/) is required for icons — the scripts print per-OS instructions but fonts are installed manually.

## Usage

### Apply changes from repo to local machine

```bash
chezmoi apply
```

### Pull latest changes and apply

```bash
chezmoi update
```

### See what would change

```bash
chezmoi diff
```

### Verify configs match source

```bash
chezmoi verify
```

### Edit managed files

You can edit files in your home directory normally. After editing:

```bash
chezmoi diff          # see changes
chezmoi apply         # apply changes back to source if needed, or just keep
chezmoi add <file>    # track a newly modified/created file in source
```

Or edit the source directly in chezmoi's source directory:

```bash
chezmoi edit <file>
```

### Add a new file to be tracked

```bash
chezmoi add ~/.config/someapp/config.toml
```

### List all managed files

```bash
chezmoi managed
```

## Secrets & exclusions

Secrets are **not** tracked. The `.chezmoiignore` file prevents sensitive files (SSH keys, credentials, caches, etc.) from being added or applied. If you must track encrypted secrets, you can use chezmoi's encryption support (age/1Password/etc.), but the preference for this repo is to exclude secrets entirely.

## Structure

chezmoi stores files in its source directory (`~/.local/share/chezmoi/`) with `dot_` prefixes for dotfiles. For example:

- `dot_zshrc` → `~/.zshrc`
- `dot_config/nvim/` → `~/.config/nvim/`
- `.chezmoiscripts/` → scripts run by `chezmoi apply` (never written to `$HOME`)

## Per-OS Neovim overrides

The base nvim config is shared by every machine. When a setting or plugin should only apply on one OS, use an override file — `.chezmoiignore` ensures the file is only materialized on that OS:

- Options: `lua/config/platform/macos.lua`, `windows.lua`, `linux.lua`, `wsl.lua`
  (auto-required by `lua/config/platform.lua`, which is loaded from `lua/config/options.lua`; WSL files load after `linux.lua`)
- Plugin specs: `lua/plugins/macos.lua`, `windows.lua`, `linux.lua`, `wsl.lua`
  (auto-loaded by lazy.nvim like any other `lua/plugins/*.lua`)

The `.chezmoiignore` rules already cover these filenames; just drop the file in and `chezmoi apply` on that OS.

## Manual setup (without chezmoi)

If you prefer to manage these dotfiles without chezmoi, you can clone and copy/symlink them manually.

### Prerequisites

- [git](https://git-scm.com/)
- Back up any existing configs first (e.g. `mv ~/.zshrc ~/.zshrc.bak`, `mv ~/.config/nvim ~/.config/nvim.bak`)

### Clone the repo

```bash
git clone https://github.com/auchiya/dotfiles.git ~/dotfiles
cd ~/dotfiles
```

### macOS / Linux

This repo uses chezmoi's `dot_` naming convention. Apply to `$HOME`:

```bash
# Create config dir if needed
mkdir -p ~/.config

# Shell
cp dot_zshrc ~/.zshrc
cp dot_zprofile ~/.zprofile

# Tools
cp -r dot_config/lazygit ~/.config/
cp -r dot_config/nvim ~/.config/
cp -r dot_config/ghostty ~/.config/
```

Optionally use symlinks so changes pull directly from the repo:

```bash
ln -s ~/dotfiles/dot_zshrc ~/.zshrc
ln -s ~/dotfiles/dot_zprofile ~/.zprofile
ln -s ~/dotfiles/dot_config/lazygit ~/.config/lazygit
ln -s ~/dotfiles/dot_config/nvim ~/.config/nvim
ln -s ~/dotfiles/dot_config/ghostty ~/.config/ghostty
```

### Windows

Paths differ by app. Common equivalents:

- Lazygit: `%APPDATA%\lazygit\` (copy `dot_config/lazygit/config.yml` there)
- Ghostty: copy `dot_config/ghostty/` to Ghostty's config directory (see Ghostty docs)
- Neovim: `%LOCALAPPDATA%\nvim\` or `%APPDATA%\nvim\` depending on setup (copy `dot_config/nvim/` contents accordingly)
- Zsh/profile are Unix-specific — skip on native Windows shells or use WSL

Tip: on native Windows you can point Neovim at a copy of this repo with a junction (no admin needed):

```powershell
New-Item -ItemType Junction -Path "$env:LOCALAPPDATA\nvim" -Target "$env:USERPROFILE\dotfiles\dot_config\nvim"
```

`.chezmoiignore` only affects chezmoi; manual setup means you decide what to copy/symlink.

### Updating (manual setup)

#### If using copies

```bash
cd ~/dotfiles
git pull
# Re-copy updated files (overwrites existing)
cp dot_zshrc ~/.zshrc
cp dot_zprofile ~/.zprofile
cp -r dot_config/lazygit ~/.config/
cp -r dot_config/nvim ~/.config/
cp -r dot_config/ghostty ~/.config/
```

#### If using symlinks

```bash
cd ~/dotfiles
git pull
# Symlinks stay pointing to updated files; no copy needed
```

Backup first if you made local changes not committed to this repo.

## Links

- [chezmoi documentation](https://www.chezmoi.io/docs/)
- [chezmoi quick start](https://www.chezmoi.io/quick-start/)
