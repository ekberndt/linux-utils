# Installer

## Usage

`just install` installs what is missing and upgrades what is installed; there
is no separate update command. On macOS, `installer.sh` (and `just install` /
`just config`) routes to [`macos/install.sh`](../macos/install.sh): Homebrew
packages from [`macos/brew.txt`](../macos/brew.txt) and an upgrade of
everything Homebrew holds, an upgrade of every cross-platform component already
installed (uv, the agent CLIs, zoxide, Rust and Cargo, LazyVim, and the global
npm, pnpm, pip, and pipx packages), then the same tracked config as Linux plus
AeroSpace. Naming a cross-platform component installs it. Linux-only profiles
and components are rejected there.

On Linux, profiles are named targets:

```bash
bash installers/installer.sh datacenter
bash installers/installer.sh workstation
```

Components use the same interface and can extend a profile:

```bash
bash installers/installer.sh uv cargo config
bash installers/installer.sh datacenter ollama
```

Inspect the interface without changing the machine:

```bash
bash installers/installer.sh list
bash installers/installer.sh plan datacenter
```

Append `--optionals` to install APT entries prefixed with `?`; otherwise they
are skipped without prompting. The initial sudo authentication remains active
for the full run.

### Output

Each component prints one line: installed, updated, already current, skipped,
or failed, with its time and what changed. While a step runs on a terminal,
its pending line spins in place with elapsed time and the latest line from its
log, truncated to the terminal width, then collapses into the status line; when
stdout is not a terminal, only the final lines are written. Warnings a component
raises appear under its line. Full output goes to a per-step log under
`~/.local/state/linux-utils/install/<run>/` (the run's directory is printed up
front; the newest 20 runs are kept), and a failed step prints the tail of its
log and the log's path. Components run with stdin closed and `run_as_root` runs `sudo -n`, so prompts
fail fast instead of hanging behind the log and spinner; `installer.sh`
re-authenticates `sudo` visibly between steps if the session ever drops.

## Profiles

Profile manifests live in [`profiles/`](profiles/). They contain an ordered
component list and the APT manifest for that machine class.

### `datacenter`

The datacenter profile targets root-owned, headless GPU instances. It installs:

- headless APT packages and Docker with the NVIDIA container runtime
- uv and W&B, and upgrades of global npm, pnpm, pip, and pipx packages
- Rustup, stable Rust, and the configured Cargo tools
- GitHub CLI, Claude Code, Codex, Grok Build, and Antigravity CLI
- herdr-core, so the Herdr app can run agents there over SSH
- Rex, the terminal multiplexer and server
- Bazelisk, buildtools, and zoxide
- current stable Neovim, LazyVim, and Tree-sitter CLI
- tmux persistence and all tracked config

UID 0 commands run directly; `sudo` and `just` are not bootstrap dependencies.
The instance image remains responsible for NVIDIA drivers and CUDA. Homebrew,
desktop apps, OpenRGB, Ollama, Tailscale, and RealSense are excluded.

### `workstation`

The workstation profile installs base packages, Ubuntu's recommended NVIDIA
driver when NVIDIA hardware is present, Docker and its NVIDIA runtime,
Homebrew tools, local AI and robotics tools, herdr-core, Rex, editor, tmux, and
config, and upgrades snaps, Flatpak apps, and global npm, pnpm, pip, and pipx
packages. It also installs OpenSSH server and configures public-key-only login.
Personal desktop apps are explicit: `bash installers/installer.sh workstation
desktop-apps`, as is the Herdr app: `bash installers/installer.sh herdr`.
The first driver installation needs a reboot before `nvidia-smi` or Docker GPU
workloads can use it.

## Components

[`components.sh`](components.sh) holds the component registry, shared by
[`installer.sh`](installer.sh) and [`macos/install.sh`](../macos/install.sh);
its order is execution order on both.
Each component owns one `installers/<name>/install.sh`; it can also be run
directly. The runner continues through independent component failures and
reports failure at the end.

Each component installs its thing when missing and upgrades it when installed.
A re-run with nothing to upgrade should cost only its checks: a component asks
cheaply, and without sudo, whether anything is outdated (an `apt-get -s`
simulation, `brew outdated`, `snap refresh --list`, a version comparison)
before it upgrades, and asks again after: what left the outdated list is
reported with `print_updated` (old -> new where the manager says), and what a
manager declined while exiting 0 (a hold, a pin) is a warning. Installs report
with `print_installed`, and an inapplicable step with `print_skipped`; one
that reports nothing reads as already current, and one that reports an error
with `print_error` fails even if it exits 0. A check that cannot reach its
index fails rather than reading as current; pip, which reads an unreachable
index as nothing newer, is asked for its own versions to tell the two apart.

Package indexes follow an hourly rule: `apt-get update` runs only when the last
one (Ubuntu's `/var/lib/apt/periodic/update-success-stamp`) is over an hour
old, and `brew update` only when Homebrew's own stamp, its repository's
`FETCH_HEAD`, is. So a re-run within the hour touches neither. A refresh in
which any source fails to fetch fails the step and leaves the stamp alone
(`apt-get update --error-on=any`, apt 2.1.16 or Ubuntu 22.04 and later).

Notable component contracts:

- `apt` installs the profile's manifest, then upgrades and autoremoves over
  the whole machine by `apt upgrade`'s rules (`--with-new-pkgs`): a package an
  upgrade newly needs, like a kernel's next ABI, installs, and nothing is
  removed. An upgrade that would remove a package stays held back and is a
  warning naming it, to finish with `sudo apt full-upgrade`. dpkg keeps a
  locally edited conffile rather than prompting.
- `snap` and `flatpak` install nothing (`desktop-apps` does); they refresh
  every snap and Flatpak installed, and `flatpak` updates both the user and the
  system scope. `homebrew` upgrades everything brew holds, not only its
  manifest.
- `npm`, `pnpm`, `pip`, and `pipx` install nothing; each upgrades the global
  (or top-level, non-editable PyPI `--user`) packages its manager already holds,
  as `npm update -g`, `pnpm update -g`, `pip install --user --upgrade`, and
  `pipx upgrade-all` do, and does nothing on a machine without that manager.
  `pip` skips itself while a virtualenv is active and leaves editable and
  PEP 440 local-version (`+...`) installs alone.
- `uv` runs `uv self update` for a standalone install and upgrades every uv
  tool, W&B and Netron among them. The agent CLIs (`claude`, `codex`, `grok`,
  `agy`, `opencode`) run their own updaters; `codex update` reinstalls on
  every call, so it runs only when GitHub has a newer release. Ollama has no
  updater, so its component re-runs the vendor script under the same
  condition, and `bazelisk`, `buildtools`, and `zoxide` replace their binaries
  from GitHub releases the same way. These components own only the copy in the
  directory they install to; a copy anywhere else (from Homebrew, npm, or
  cargo) is left to the manager that installed it and reads as skipped.
- `docker` reuses Docker when present and configures the NVIDIA runtime when
  NVIDIA GPU hardware is present, including before a newly installed driver is
  loaded after reboot.
- `nvidia-driver` installs Ubuntu's recommended stable desktop driver with
  `ubuntu-drivers install`, and only while no `nvidia-driver-<series>` package
  is installed: run over an installed one, it swaps in a different series.
  With one installed it warns when Ubuntu recommends another. The recommendation costs
  `ubuntu-drivers` about 2.5 s, so it is kept until the apt index, the installed
  drivers, or the boot changes.
- `wandb` installs the W&B SDK and CLI in an isolated uv tool environment.
- `netron` installs the Netron model viewer from PyPI as a uv tool, the one
  build upstream ships for every arch: its Linux desktop builds are amd64-only
  and its Snap is discontinued. `netron model.onnx` serves the viewer on
  `localhost:8080`; `-b` opens a browser.
- `cargo` ensures Rustup, stable Rust (with `rust-analyzer` and `rust-src`),
  and `cargo-binstall`, and runs `rustup update` when `rustup check` finds one.
  It installs what is missing
  from [`cargo/cargo_packages.txt`](cargo/cargo_packages.txt), leaving a binary
  another manager installed to it, then upgrades every crate cargo installed
  from crates.io. Plain crates go through `cargo binstall` (prebuilt release
  binaries, falling back to compiling from source); crates with recorded
  options (features, a `--version` pin, a non-release profile) stay on
  `cargo install`. Git and path installs are left alone.
- `gh` installs Ubuntu's packaged GitHub CLI without adding an external APT
  repository or signing key (the `apt` component upgrades it), upgrades
  installed extensions, then installs the `gh-stack` extension. Installing an
  extension needs an authenticated `gh`, so on a machine that has not run
  `gh auth login` the component warns with the command to finish it.
- `herdr` installs the Herdr desktop app with Herdr's own installer, and
  herdr-core with it when no core is installed. It needs a desktop session
  (on Linux, a Vulkan driver too; on macOS, Apple Silicon). An installed app
  updates itself, so the component leaves it alone. `herdr-core` installs only
  the core and its `hc` CLI, all a machine the app reaches over SSH needs, and
  updates an installed one with `hc update`, which keeps running terminals.
  Both run on Linux and macOS.
- `rex` runs Superlogical's install script on Linux to add the Rex APT
  repository and install `rex` (the `apt` component upgrades it afterwards),
  configures the personal systemd user server (`rex server install` /
  `rex.socket`) and lingering when systemd user units are available, adds a
  `rex.service.d/10-tailnet.conf` drop-in for `--extra-listen tailnet://:7297`
  and persistently enables `rex.service` on non-root non-datacenter hosts when
  Tailscale is running with a tailnet IP and no tags (removing `10-tailnet.conf`
  if Tailscale is later absent/unready or the initial start fails, warning while
  a live server still lacks the listener instead of restarting it, and never
  overwriting `override.conf`), and installs the `rex-app` Homebrew cask on
  macOS (the app updates itself, and [`macos/brew.txt`](../macos/brew.txt)
  includes it on a plain macOS run).
- `lazyvim` uses Homebrew on a workstation and macOS. As root on Linux it
  installs Neovim's official release under `/opt` and Tree-sitter CLI through
  NodeSource npm. On every target it installs the LazyVim starter under
  `$HOME/.config/nvim`, links the bundled plugin specs, and syncs and upgrades
  plugins headlessly.
- `tmux` uses Homebrew for a workstation and APT as root, then installs
  tmux-resurrect and tmux-continuum.
- `config` links or merges Bash, agent, Herdr, Neovim, and tmux config into `$HOME`,
  removes Help and App Center from GNOME favorites, applies power and kernel
  `sysctl` defaults, and installs the key-only SSH daemon policy. On macOS it
  also links AeroSpace; GNOME, power, kernel, and SSH server steps skip
  themselves.

## Package manifests

| Type | Files | Entry format |
| --- | --- | --- |
| APT | [`apt/`](apt/) | `package [\| ppa:user/repo] # description` |
| Cargo | [`cargo/cargo_packages.txt`](cargo/cargo_packages.txt) | `crate[:binary] # description` |
| Flatpak | [`desktop-apps/flatpaks.txt`](desktop-apps/flatpaks.txt) | `app.id # description` |
| Homebrew | [`homebrew/brew_packages.txt`](homebrew/brew_packages.txt) | `package [--cask] # description` |
| Desktop apps | [`desktop-apps/`](desktop-apps/) | APT, Flatpak, and Snap manifests |

Blank lines and comments are ignored. APT, Flatpak, Snap, and Homebrew batch
missing packages when possible.

## Adding a component

1. Add `installers/<name>/install.sh`.
2. Add `name|label|uses-sudo|macos-command` to `COMPONENTS` in
   [`components.sh`](components.sh). `macos-command` is the command whose
   presence makes a plain macOS run upgrade the component; `-` keeps it
   Linux-only.
3. Add the name to any profile that owns it and test the resolved plan.

Shared shell helpers live in [`lib/common.sh`](lib/common.sh), which also loads
[`lib/packages.sh`](lib/packages.sh), so one `source` line is all a component
needs. The helpers worth reaching for:

| Helper | Use |
| --- | --- |
| `run_as_root` | System mutations; root runs directly, others go through `sudo` |
| `print_installed` / `print_updated` / `print_skipped` | Report what the step changed |
| `install_or_update` | A vendor's `curl \| sh` install into the directory its script uses, or the CLI's own updater once installed there |
| `update_if_released` | Run an updater only when the latest GitHub release is newer |
| `run_vendor_script` | A vendor's `curl \| sh`, also the upgrade for a CLI without an updater |
| `update_cli` | Run an updater and report the version it moved to |
| `report_upgraded` | Report an upgrade by asking the manager what is still outdated |
| `report_version_changes` | Report what moved between two `name version` listings |
| `install_batch` | A package set, retried one at a time if the transaction fails |
| `missing_apt_packages` / `apt_install` | APT packages not yet installed; install only the missing ones |
| `find_brew` / `run_brew` | Homebrew off a non-login PATH; on Linux, detaches `/dev/tty` so brew cannot reset `sudo`, and runs as the prefix owner via `sudo -H -u` when another user owns Homebrew |
| `configure_shell_rcs` | A line added to `.profile`/`.bashrc`/`.zprofile` |

## Config sync

Run `bash installers/installer.sh config`. Symlink targets are backed up before
replacement. Claude and Antigravity JSON and Codex/Grok TOML are merged instead of linked
because those tools rewrite their config; tracked keys win and machine-local
keys remain. One injector, [`scripts/inject-config`](../scripts/inject-config),
handles both formats and picks between them by file suffix. Preview only the
config layer with:

```bash
bash installers/config/install.sh --dry-run
```
