# Maintenance

What in this repo drifts while nobody touches it, and how to bring it back.
Run a pass with the `maintenance` skill, which also defines this file's format.
A change that adds something that drifts adds its item here in the same PR; a
change that removes it deletes the item. `tests/test_maintenance.sh` fails when
an item names a repo path that no longer exists.

Installers that only download and install can be verified as root in a
throwaway container, the path the `datacenter` profile takes:

```bash
docker run --rm -v "$PWD:/repo:ro" ubuntu:24.04 bash -c 'apt-get update -qq &&
  apt-get install -y -qq curl ca-certificates git >/dev/null &&
  bash /repo/installers/installer.sh <component>...'
```

## Every pass

### pre-commit hooks

- **Where:** hook `rev`s in `.pre-commit-config.yaml`.
- **Check:** `~/.local/bin/uvx pre-commit autoupdate`; its diff is the update.
- **Update:** fix what a newer linter flags rather than disabling the rule.
- **Verify:** `~/.local/bin/uvx pre-commit run --all-files`.

### GitHub Actions

- **Where:** `uses:` lines in `.github/workflows/`.
- **Check:** each action's latest major
  (`gh api repos/<owner>/<action>/releases/latest --jq .tag_name`).
- **Update:** read the release notes for removed inputs before bumping `@vN`.
- **Verify:** both workflows pass on the PR.

### Docs that restate code

The code is the truth; fix the doc.

| Doc | Restates |
| --- | --- |
| `README.md` profile table | `installers/profiles/`, the macOS entries in `installers/components.sh` |
| `README.md` tracked-config table | `TOOLS` in `installers/config/install.sh` and the scripts beside it |
| `installers/installers.md` | profiles, component scripts, the registry fields in `installers/components.sh`, helpers in `installers/lib/`, `STEPS_*` in `installers/lib/steps.sh` |
| `macos/README.md` | `macos/install.sh`, `macos/brew.txt` |
| `ducky/README.md`, `ducky/payloads/ubuntu-install.txt` | `scripts/resync` and the profile names |
| `justfile` comments | `scripts/rgb`, installer targets |
| glyph tables in `README.md` and `tmux/tmux.conf` | `GLYPH_*` / `render_state` in `scripts/agent-tmux` |
| "Naming Sessions" in `skills/session/SKILL.md`, the session row in `herdr/README.md` | `sessionLabel` in `herdr/mods/agent-tree/tree.js` |

- **Check:** also that every URL still resolves (`git grep -ohE 'https?://[^ )>"]+' | sort -u`).
- **Verify:** pre-commit on the changed files; after payload edits,
  `python3 tests/test_ducky_encode.py`.

### Lists kept in two places

- Branch types: `skills/worktree/SKILL.md` and `CONVENTIONAL_PREFIXES` in
  `scripts/agent-tmux`. Verify: `bash tests/test_agent_tmux.sh`.
- Install channels and upgrades: each component upgrades what it installed
  (the contract in `installers/installers.md`). A channel with no upgrade step
  is the finding; today those are Neovim under `/opt` (the root path) and the
  JetBrainsMono Nerd Font archive in `installers/lazyvim/install.sh`, installed
  once and never upgraded. The
  Herdr app (`installers/herdr/install.sh`) and macOS Rex.app
  (`installers/rex/install.sh`, `macos/brew.txt`) update themselves by design.

### Agent CLI config

The CLIs update themselves. Note each one's `--version`, then check its config
against its current docs.

| Config | Check against |
| --- | --- |
| `claude/settings.json` + `agents/permissions.json` | its `$schema`, hooks and settings docs (the allow list's tool names); `claude doctor`; rules auto mode refuses (`/auto-mode-setup` drops them from the live file only, so diff the live `permissions` with `agents/permissions.json`) |
| `opencode/config.jsonc`, `opencode/plugins/block-models.js` | OpenCode's `$schema` (rejects unknown keys) and permissions/policies/plugin (`Plugin.define`, `ctx.model.transform`) docs; OpenRouter's `/api/v1/providers` and `/api/v1/models` and `models.dev/api.json` for ZDR-only routing fields and new providers or model labs restricted for US government work (including overseas subsidiaries). A permission-matching change redoes the read-rule translation below. |
| `codex/config.toml`, `.codex/config.toml` | [Codex config reference](https://developers.openai.com/codex/config-reference/) for renamed keys, `codex features list` for flag maturity, `codex debug models` for model and effort support, and the [hook events](https://developers.openai.com/codex/hooks/) for turn states |
| `grok/config.toml`, `grok/hooks/agent-tmux.json` | `grok doctor`, `~/.grok/docs/user-guide/26-config-reference.md` (note: `[privacy]` is pager-only and warns in `grok inspect`), Grok's hook docs |
| `agy/settings.json`, `agy/hooks.json` | Antigravity's settings and hook docs |
| `scripts/statusline-worktree` | Claude's, Antigravity's, and Grok's status-line payload docs, for each field it reads |
| `skills/` frontmatter, `skills/land/scripts/next_check.py` | each CLI's skill docs and discovery dirs; `gh pr view --json` field values |
| Model choice in "Starting other agents" (`agents/instructions.md`), agent commands in `skills/session/SKILL.md` | <https://arena.ai/leaderboard/code/pareto> still lists score, cost per task and effort, and the 50-point rule still picks a sensible model in each CLI; each CLI's model and effort flags and spawn-tool arguments (`--help`, `codex debug models`, `grok models`, `agy models` and what `invoke_subagent`'s `Model` values run, `opencode` once installed); Grok still installs to `~/.grok/bin` |
| `skills/explainer/assets/template.html` | the Claude artifact server's `guide` (topics `pages`, `design`, `diagrams`): which hosts a page may load from, how the viewer sets the theme, and the smallest text; [Google Fonts](https://fonts.google.com/specimen/Atkinson+Hyperlegible+Next) still serves the font |
| Subagent calls in `skills/adversarial/SKILL.md` | each CLI's subagent docs or tool schema, for a call that starts without the caller's conversation: Claude Code's `general-purpose` type and `fork`; Codex's `spawn_agent` `fork_turns` (`codex debug prompt-input hi`); Grok's `spawn_subagent` (`~/.grok/docs/user-guide/16-subagents.md`); OpenCode's `task` `task_id`; Antigravity's `define_subagent` `EnableWriteTools` and `invoke_subagent` fork and `Workspace` options |

- **Update:** models (`model` in `claude/settings.json`, `codex/config.toml`,
  `agy/settings.json`) are the user's call; propose, don't switch.
- **Verify:** `python3 tests/test_inject_config.py`, `bash tests/test_agy.sh`,
  `bash tests/test_opencode.sh`, `python3 tests/test_statusline_worktree.py`,
  `python3 tests/test_next_check.py`; on a synced machine, start each CLI and
  watch its tmux window glyph change.

### Same intent in every CLI

Each CLI reads deny rules and turn-state hooks from its own hand-written file;
nothing renders one source into every format, because the formats change
every few weeks and the CLIs differ in meaning, not only syntax. A change to
one file goes to the rest of its row in the same PR. The empty cells are
deliberate (Codex, Grok and Antigravity run with full access; OpenCode has no
hook wiring); ask the user before filling one.

| Intent | Claude Code | OpenCode | Codex | Grok | Antigravity |
| --- | --- | --- | --- | --- | --- |
| Deny rules | `agents/permissions.json` | `opencode/config.jsonc` | none | none | none |
| Turn-state hooks for `scripts/agent-tmux` | `claude/settings.json` | none | `codex/config.toml` | `grok/hooks/agent-tmux.json` | `agy/hooks.json` |

- **Check:** shell denies match apart from OpenCode's own `gh pr` denies:

  ```bash
  diff <(jq -r '.permissions.deny[] | select(startswith("Bash(")) | .[5:-1]' agents/permissions.json | sort) \
    <(jq -r '.permissions[] | select(.action == "shell") | .resource' opencode/config.jsonc | sort)
  ```

  Read denies match after translation (`Read(...)` rules against
  `.action == "read"` resources): OpenCode's `*` crosses `/`, so Claude's
  `dir/**` is `dir/*`, `**/*.ext` is `*.ext`, and `**/name` is both `name` and
  `*/name`. Each hook file reports every turn state
  (`grep -oE 'agent-tmux state [a-z-]+( --soft)?'`) except the gaps its CLI
  has no event for: Codex `error` and soft `waiting`, Antigravity `clear`
  (Antigravity's `Stop` maps `terminationReason == "ERROR"` via `agy-stop`).
- **Update:** change every file in the row, each in its CLI's own format.
- **Verify:** `python3 tests/test_inject_config.py`,
  `bash tests/test_macos_install.sh`, `bash tests/test_agent_tmux.sh`,
  `bash tests/test_agy.sh`.

### Hunk review skill

- **Where:** `skills/hunk-review/SKILL.md` and `skills/hunk-review/LICENSE`.
- **Check:** compare with [Hunk's skill pointer](https://github.com/modem-dev/hunk/blob/main/.agents/skills/hunk-review/SKILL.md)
  and [license](https://github.com/modem-dev/hunk/blob/main/LICENSE).
- **Update:** keep the install URL in angle brackets for markdownlint. The full
  instructions come from the installed CLI, not the repo.
- **Verify:** `hunk skill show hunk-review` prints the review instructions.

### OpenRGB AppImage pin

- **Where:** `OPENRGB_VERSION`, `OPENRGB_COMMIT`, `OPENRGB_RELEASE_URL` and the
  per-arch SHA-256s in `installers/openrgb/install.sh`.
- **Check:** the newest release at
  `https://codeberg.org/api/v1/repos/OpenRGB/OpenRGB/releases?limit=3` (assets
  `OpenRGB_<version>_<arch>_<commit>.AppImage`); and whether Ubuntu's package
  now lights NVIDIA Founders Edition cards, which would retire the AppImage.
- **Update:** version, commit and tag from the asset names; the checksums need
  a download, so give the user the `curl … | sha256sum` commands.
- **Verify:** on a workstation, `bash installers/openrgb/install.sh`, then
  `just rgb doctor`.

### Latest-release downloads

- **Where:** `installers/lazyvim/install.sh` (`nvim-linux-<arch>.tar.gz`, root
  only; `JetBrainsMono.tar.xz` from `ryanoasis/nerd-fonts`, non-root Linux),
  `installers/bazelisk/install.sh` (`bazelisk-linux-<arch>`),
  `installers/buildtools/install.sh` (buildifier, buildozer, unused-deps),
  `installers/zoxide/install.sh` (`zoxide-<version>-<target>.tar.gz`).
- **Check:** each project's latest release still publishes those asset names
  (`gh api repos/<owner>/<repo>/releases/latest --jq '.assets[].name'`).
- **Verify:** the container with `bazelisk buildtools zoxide lazyvim`.

### Vendor install scripts

- **Where:** every `install_from_web_script` call under `installers/`, plus
  Homebrew (`installers/homebrew/install.sh`) and rustup / cargo-binstall
  (`installers/cargo/install.sh`).
- **Check:** the vendor doc linked in each script's header still gives the
  same URL, binary, location and flags, and has not moved to another install
  method.
- **Verify:** the container with the component; `bash tests/test_install_steps.sh`.

### Third-party APT repositories

- **Where:** Docker and the NVIDIA Container Toolkit in
  `installers/docker/install.sh` (keys, sources, `DOCKER_PACKAGES`, and
  `CONFLICTING_PACKAGES`, a copy of Docker's "Uninstall old versions" list);
  RealSense in `installers/robotics/install.sh`; NodeSource `setup_lts.x` in
  `installers/lazyvim/install.sh`; PPAs in the manifests (`git grep 'ppa:' installers/`).
- **Check:** each vendor's current Ubuntu instructions (linked in the script
  header), and that each repository publishes the codenames the machines run
  (`dists/<codename>/Release`).
- **Verify:** on a GPU workstation, `bash installers/installer.sh docker robotics`,
  then `docker run --rm --gpus all ubuntu nvidia-smi`.

### Package manifests

- **Where:** `installers/apt/`, `installers/desktop-apps/` (APT, snaps,
  Flatpaks), `installers/homebrew/brew_packages.txt`, `macos/brew.txt`,
  `installers/cargo/cargo_packages.txt`. Nothing is pinned.
- **Check:** every entry still resolves: `apt-get -s install` in a container
  for each Ubuntu release the machines run, `brew info [--cask]`,
  `cargo search --limit 1`, `snap info` and `flatpak remote-info flathub` on
  amd64 (both stores filter by arch, and the installer skips amd64-only apps
  on arm64).
- **Update:** rename an entry and keep its `# description`; ask before removing one.
- **Verify:** `bash tests/test_packages.sh`; on a machine,
  `bash installers/installer.sh <component>`.

### tmux plugins and copied snippets

- **Where:** `installers/tmux/install.sh` fast-forwards tmux-resurrect and
  tmux-continuum on every run and works around their internals (continuum's
  systemd `ExecStop` save, its save job in `status-right`, `save.sh` writing an
  empty frame). `tmux/tmux.conf` copies tmux's default `status-right` (its last
  line) and vim-tmux-navigator's `vim_pattern` / `is_vim` snippet.
- **Check:** upstream commits since the last pass that touch those internals;
  `tmux -L m -f /dev/null start-server \; show-options -gv status-right` for
  each tmux the machines run, against our line; the navigator README against
  our snippet; on a new mosh release, the comments' claim that it forwards
  only OSC 0/1/2/8/52.
- **Update:** adjust the workaround, or delete it if upstream fixed the cause;
  copy upstream's text.
- **Verify:** `bash tests/test_tmux_install.sh`, `bash tests/test_agent_tmux.sh`,
  `python3 tests/test_tmux_osc52.py`.

### LazyVim

- **Where:** `installers/lazyvim/install.sh` (the LazyVim starter, detected by
  `lua/config/lazy.lua`; `JetBrainsMono.tar.xz` from `ryanoasis/nerd-fonts`; headless
  `+Lazy! sync` with `lazy.core.config`, `lazy.manage.task`,
  `lazy.manage.checker`, and the `LazySync` event),
  `installers/lazyvim/plugins/vim-tmux-navigator.lua` (the plugin's commands),
  `installers/lazyvim/plugins/url-underline.lua` (captures
  `@string.special.url`, `@markup.link.url`),
  `installers/lazyvim/plugins/markdown.lua`
  (`MeanderingProgrammer/render-markdown.nvim` and its dependencies).
- **Check:** the starter still has that file, the Nerd Font archive still ships
  `JetBrainsMono Nerd Font Mono`, lazy.nvim still exposes those modules and `LazySync`,
  nvim-treesitter still defines those captures; `:LazyHealth` is clean on a
  workstation.
- **Verify:** `bash tests/test_lazyvim_font.sh`, `bash tests/test_nvim_config.sh`.

### herdr-core contract

- **Where:** `scripts/agent-session`, `skills/session/SKILL.md`,
  `skills/cleanup/scripts/cleanup_worktrees.sh`, and the stub `hc` in
  `tests/test_agent_session.py` and `tests/test_cleanup_worktrees.sh` rely on
  `hc run --bg --json --no-parent --name --cwd --on --label`,
  `hc exec --on --timeout`, `hc get`/`ls --json`, `send`, `read`,
  `machine ls`, `$HC_TERMINAL_ID`, the labels `herdr.space`, `herdr.tab`,
  `where` and `agent_dir`, `pid`, `title` (the agent's own title, which the
  session skill names a session by), `foreground.argv`, `foreground.cwd`
  (where the terminal's program runs now; the top-level `cwd` is where it
  started, and a finished terminal has no `foreground`), and the `blocked`
  status.
- **Check:** `hc --version` against herdr-core's latest tag; its changelog and
  `hc run --help` / `hc exec --help` / `hc get --help` for those flags and
  fields.
- **Update:** the scripts, the skill and the stubs together.
- **Verify:** `python3 tests/test_agent_session.py`,
  `bash tests/test_cleanup_worktrees.sh`; start a session from a Herdr
  terminal.

### rex contract

- **Where:** `installers/rex/install.sh`, `skills/land/scripts/{close_terminal.sh,find_codex_rex_block.py,retire_and_close.sh}`,
  `skills/cleanup/scripts/cleanup_worktrees.sh`,
  `skills/worktree/scripts/start_feature_worktree.sh`, `scripts/agent-session`,
  `skills/session/SKILL.md` (which also runs `find_codex_rex_block.py`), "Rex
  sessions and tabs" in `agents/instructions.md`, `.bash_aliases`
  (`*/rex/agent/*` per-terminal SSH agent socket path), and the stub `rex` in
  `tests/test_rex_install.sh`, `tests/test_close_terminal.sh`,
  `tests/test_agent_session.py`, and `tests/test_cleanup_worktrees.sh` rely on
  `rex server install` (`rex.socket` user unit),
  `rex server run --log-format text --extra-listen tailnet://:7297`
  (`rex.service.d/10-tailnet.conf` user unit drop-in),
  `rex --autostart=false server status` (`listener: tailnet://:7297`),
  `$REX_BLOCK`, `$REX_BIN_DIR`,
  `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex`
  and `/Applications/Rex.app/Contents/MacOS/rex` (macOS fallbacks),
  `rex --autostart=false ls --json`,
  `block ls -s <session> --json`, `block call -s <session_or_block> -b <block> process`
  (`last_exit`, `child.pid`, `child.cwd`, `ancestors[].pid`, `ancestors[].cwd`, `foreground.cwd`),
  and, for a Codex `app-server --managed-daemon`, `block ls --all --quiet --short=false`,
  `foreground.name` and `foreground.pid`, and the `format` method's
  `area.from.tag = "active"` and `content` result. Closing uses
  `block close -s <block> <block>`, `block rename <block> <label>`, and
  `api call -s <block> session.new_block` (`flavor: "com.superlogical.terminal.shell"`,
  `options.shell: "none"`, `options.command`, `options.exit.on_completion`,
  `options.exit.quick_exit_threshold_ms`). Starting agents uses
  `new <label> --window -c --json` (`initial_windows[].block_ids`),
  `window new -s <session_or_block> <label> --focus=false -c --json`
  (`block_ids`), `session inspect <block> --json` (`session_id`, `label`), and,
  from the skill and the instructions, `window ls --json`, `window move`,
  `capture --trim`, `send` and `send-key`.
- **Check:** `rex version`, `rex server --help`, `rex block --help`,
  `rex new --help`, `rex window new --help`, whether `rex skill show` now places
  agents itself or contradicts "Rex sessions and tabs",
  `rex api describe session.new_block --json`,
  `rex api describe block.close --json`, and `rex block types --json` for those
  flags, methods and fields.
- **Update:** the scripts, skills and stubs together.
- **Verify:** `bash tests/test_rex_install.sh`,
  `bash tests/test_close_terminal.sh`,
  `python3 tests/test_agent_session.py`,
  `bash tests/test_cleanup_worktrees.sh`,
  `bash tests/test_start_feature_worktree.sh`,
  `bash tests/test_ssh_agent.sh`; close a scratch Rex block via
  `close_terminal.sh`.

### macOS app config (on the Mac)

- **Where:** `macos/warp-settings.toml` (merged into `~/.warp/settings.toml`);
  `macos/.aerospace.toml`, AeroSpace's default config with our edits (launches
  `borders` from `macos/brew.txt`).
- **Check:** Warp still honors each key; upstream's
  `docs/config-examples/default-config.toml` at the installed AeroSpace tag
  against ours; `borders` flags still match `man borders`.
- **Update:** take upstream's new keys and `config-version`; keep our edits.
- **Verify:** `bash tests/test_aerospace_config.sh`,
  `python3 tests/test_aerospace_workspaces.py`,
  `bash tests/test_macos_install.sh`; `aerospace reload-config --warnings-as-errors`.

## When Ubuntu ships a release the machines will run

Ask the user which releases their machines run. Run the manifest check and the
container on the new release first. Code written for particular releases, each
verified by its test under `tests/` or on a machine of that release:

- `installers/codex/install.sh` loads AppArmor's `bwrap-userns-restrict`
  because 24.04+ restricts unprivileged user namespaces, which Codex's
  bubblewrap sandbox needs. Delete it when Ubuntu loads an equivalent itself or
  Codex stops using bubblewrap.
- `installers/apt/apt_packages.txt` lists `libfuse2`, the 22.04 name;
  `missing_apt_packages` in `installers/lib/packages.sh` accepts 24.04's
  `libfuse2t64` for it. When 22.04 goes, list the new name and drop that branch.
- `installers/robotics/install.sh`: the RealSense codename allowlist.
- `installers/config/gnome.sh`: `hidden_favorites` desktop IDs
  (`gsettings get org.gnome.shell favorite-apps` on a fresh desktop).
- `installers/lazyvim/install.sh` and `theme_mode` in `.bash_aliases`
  configure GNOME Terminal. If the release ships another default terminal
  (Ptyxis), ask whether to retarget them.
- `installers/config/power.sh`: power-profiles-daemon, else cpufrequtils.
- `installers/config/ssh.sh`: `sshd_config.d`, socket-activated `ssh.service`,
  and masking `gpg-agent-ssh.socket` in favor of
  `installers/config/ssh-agent.service` and `installers/config/ssh-agent.conf`;
  verify with `bash tests/test_ssh_config.sh`, `sudo sshd -t`, a key login,
  and `systemctl --user status ssh-agent.service`.
- `installers/nvidia-driver/install.sh` parses `ubuntu-drivers devices` for
  the one recommended driver.
- `alias shumble` in `.bash_aliases` sources ROS 2 Humble, 22.04's ROS.

## On each Herdr release

The Herdr copies track `cloned_from.version` in
`herdr/layouts/agent-tree.json`. Compare that tag of
github.com/herdrdev/herdr-app with the newest
(`gh api repos/herdrdev/herdr-app/tags --jq '.[0].name'`) in a clone under
`mktemp -d`; nothing to do when they match.

### Agent-tree layout

- **Where:** `herdr/layouts/agent-tree.json` (preview:
  `herdr/layouts/agent-tree.svg`) is Herdr's `defaults/layouts/main.json` at
  `cloned_from.version` with `brand` and `spaces` removed so `agent-tree` fills
  the sidebar, compact sizes/padding, `cloned_from` and `preview` added, and
  chrome blocks wired to `agent-tree`, `sidebar-footer`, `tab-bar`,
  `pane-header`, and `status-bar`. Herdr never updates copies.
- **Check:** `git diff <old>..<new> -- defaults/layouts/main.json` in the clone.
- **Update:** port structural changes from `main.json` into
  `herdr/layouts/agent-tree.json` and bump `cloned_from.version`.
- **Verify:** `bash tests/test_herdr_agent_tree.sh`, which checks every block
  and `mod.json` placement in `herdr/layouts/agent-tree.json`.

### Agent-tree and compact chrome mods

| Repo mod | Upstream counterpart |
| --- | --- |
| `herdr/mods/agent-tree/` | `defaults/mods/agents/`, `defaults/mods/workspace-chrome/` (header) |
| `herdr/mods/session-menu/` | `defaults/mods/new-menu/` |
| `herdr/mods/open-folder/` | `defaults/herdr.d.ts` (`exec` on the target, local `pickFolder`, `space.new`), `defaults/mods/prompt/` (text input) |
| `herdr/mods/tab-bar/` | `defaults/mods/tabs/` |
| `herdr/mods/pane-header/` | `defaults/mods/pane/` |
| `herdr/mods/sidebar-footer/` | `defaults/mods/workspace-chrome/` (footer) |
| `herdr/mods/status-bar/` | `defaults/mods/workspace-status/` |

- **Check:** `git diff <old>..<new> -- defaults/mods/ defaults/herdr.d.ts defaults/AGENTS.md`.
- **Update:** port upstream behavior and host API changes into the mods and into
  the Node stand-ins in `tests/herdr_agent_tree.mjs`.
- **Verify:** `bash tests/test_herdr_agent_tree.sh`; on a machine with
  `herdr-app`, `for m in herdr/mods/*/mod.json; do herdr-app check "${m%/mod.json}"; done`.

### Installers and the app's home

- **Where:** `installers/herdr/install.sh` (`herdr-app`),
  `installers/herdr-core/install.sh` (`herdr-core`, updated with
  `hc update`), and `installers/config/herdr.sh`, which links `herdr/mods/` and
  `herdr/layouts/` into the app's home (`HERDR_APP_HOME`, else
  `$XDG_CONFIG_HOME/herdr-app`, else `~/.config/herdr-app`), runs
  `herdr-app check`, and switches off `main` (`herdr-app do layout.switch` or
  `shared.json`).
- **Check:** the install sections of the herdr-app and herdr-core READMEs, and
  the app-home and `shared.json` / `layout.switch` contracts in
  `defaults/AGENTS.md`.
- **Verify:** `bash tests/test_herdr_install.sh`.

### Folder the app shows for a terminal

- **Where:** `agent-session --worktree` starts an agent in its worktree because
  the app's Changes panel runs git in the folder of the program a terminal
  runs: `track_folders` in `src/window.rs` reads the core's `foreground.cwd`,
  and `location()` in `defaults/mods/changes/main.js` uses it. An agent's shell
  tool runs each command in a child, so an agent that makes its worktree later
  stays where it started; Claude Code's `EnterWorktree` with `path` moves its
  process (allowed in `claude/settings.json`), and Codex has nothing like it.
- **Check:** `git diff <old>..<new> -- src/window.rs src/process_cwd.rs defaults/mods/changes/`
  in the clone, for a way a terminal can name its own folder (a label, OSC 7).
- **Update:** when the app follows something an agent can set, have the
  `worktree` skill set it, and ask the user whether `--worktree` still earns
  its place.
- **Verify:** start a session with `--worktree`; `hc get <name> --json` shows
  `foreground.cwd` in the worktree, and the app's Changes panel lists its
  changes.

## On each machine, after `resync`

This pass replaces migration shims. A change that moves, renames or drops
something the repo installs (a link, a command, a skill, a program's install
channel) ships no code to remove the old one from other machines. Instead, on
each machine the user maintains, compare what is installed with what the repo
installs today, and remove or redo the difference. Run it after `resync`, and
whenever `resync` fails on something the repo no longer installs.

It changes the machine, not the repo: commit nothing. Config sync asks for a
sudo password, so the user starts the pass in a terminal on that machine, in
the primary checkout (the first line of `git worktree list`) on `main`:
`git pull --ff-only && bash scripts/resync config`. Pulling first covers a
checkout older than `scripts/resync`; calling it by path covers a `resync` on
`PATH` that points into a deleted worktree. Agents may not run `rm` or `sudo`
(`agents/permissions.json`), so hand each removal to the user, saying what it
deletes and why: as a `! <command>` line, or as a command for that terminal
when it needs sudo.

### Links into a checkout

- **Where:** the `apply_link` and `apply_skill_links` calls in
  `installers/config/`, and files installers write outside a package manager
  (`/etc`, `/opt`, `/usr/local`).
- **Check:** links into any checkout of the repo (portable to macOS):
  `find ~ -xdev -maxdepth 6 \( -name .git -o -name node_modules -o -name .cache \) -prune -o -type l -exec ls -l {} + 2>/dev/null | grep -- '-> .*linux-utils'`.
  A link is stale when it dangles, points anywhere but the primary checkout (a
  worktree under `<repo>__worktrees/` or an older `<repo>-<branch>`), or no
  sync script makes it today. So is a system file an installer used to write
  (`git log -p -- installers/`), and a `*.bak.<timestamp>` backup sync left
  beside a file it replaced.
- **Update:** remove the stale ones; ask before removing a backup or anything
  not plainly the repo's.
- **Verify:** the `find` lists only links today's sync makes, all into the
  primary checkout.

### Agent instructions, skills and config

- **Where:** `installers/config/agents.sh` and the per-CLI scripts beside it:
  `agents/instructions.md` as each CLI's global instructions, `skills/` and
  `scripts/` under `~/.agents/` and each CLI's skill directory, and the live
  files `inject_config` merges into.
- **Check:** each is a link into the primary checkout, not a copy or a
  directory of per-file links, and no skill or script directory holds one the
  repo dropped. `inject_config` keeps keys it does not own, so a key the repo
  dropped or renamed lingers in the live file: read the source's history
  (`git log -p -- codex/config.toml`) against it.
- **Update:** the user's `resync config` relinks; delete dropped keys from the
  live files. In `~/.codex/config.toml`, remove the old `max_threads` entry
  from `[agents]` and keep the synced `max_concurrent_threads_per_session`.
  Codex treats them as one field; with both present, saving a default model
  fails even though the two keys are valid TOML. In
  `~/.config/opencode/opencode.jsonc`, remove stale V1 or unknown top-level keys
  (`modelScope`, `effortLevel`, `skipWorkflowUsageWarning`,
  `skipAutoPermissionPrompt`), which OpenCode V2 rejects under its strict
  schema.
- **Verify:** `bash installers/config/install.sh --dry-run`, which needs no
  sudo, finds everything already linked and merged; each CLI starts without
  config warnings. Run `codex app-server --strict-config --print-startup-config`
  in the affected project: it must exit successfully with the merged settings.
  Run `opencode debug config` to verify the merged OpenCode config loads
  cleanly.

### Shell

- **Where:** `installers/config/bash.sh` (links `.bash_aliases`,
  `installers/config/editor.conf`, and `scripts/resync`, and sources the
  aliases from `~/.bashrc`), and the rc lines other installers append
  (`installers/zoxide/install.sh`).
- **Check:** rc lines an earlier installer wrote that today's writes
  differently or not at all (`git log -p -S .bashrc -- installers/`), and
  commands in `~/.local/bin` that no sync makes now.
- **Update:** make the rc files match what today's installers write and
  remove the stale commands. Re-sourcing does not unset a dropped function, so
  tell the user which shells and tmux panes to restart.
- **Verify:** `bash -ic 'type -a resync'` starts without errors and finds one
  `resync`, linked into the primary checkout.

### Programs and install channels

- **Where:** each component's `install.sh` and manifest under `installers/`,
  and the APT sources and keyrings installers add.
- **Check:** for each command the machine's profile installs, `type -a` it and
  ask every manager that could hold another copy: `snap list`,
  `flatpak list --app`, `uv tool list`, `pipx list`, `cargo install --list`,
  `npm ls -g`, `brew list`, Mason (`~/.local/share/nvim/mason/packages/`).
  Stale: a copy from a channel its installer no longer uses (netron as a snap;
  a uv tool since #145), a standalone Grok `1.0.x` install (`grok --version`
  without `[unified]`, which `grok update` leaves on the old `stable` channel),
  a program dropped from a manifest or with its component
  (`git log -p -- installers/`), an APT source or keyring no installer adds.
- **Update:** install through today's channel first
  (`bash installers/installer.sh <component>`), then remove the old copy
  (`sudo snap remove netron`); either goes to the user's terminal when it
  needs sudo. For a standalone Grok install, run
  `curl -fsSL https://x.ai/cli/unified/install.sh | bash` to switch
  `~/.grok/bin/grok` and `~/.grok/config.toml` onto the `unified` channel in
  place, then remove the unused `~/.grok/downloads/grok-*` binaries,
  `~/.grok/version.json`, and any legacy `# >>> grok installer >>>` block in
  `~/.bashrc` or `~/.zshrc`. Ask before removing a program the repo dropped;
  the user may still use it.
- **Verify:** `type -a <command>` finds one copy, from its installer's channel
  (and `grok --version` prints `[unified]`).
