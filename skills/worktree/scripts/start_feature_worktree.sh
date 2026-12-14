#!/usr/bin/env bash
set -euo pipefail
exec python3 - "$@" <<'PY'
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

USAGE = """\
Usage: start_feature_worktree.sh <type/slug> [--path DIR]

Creates a new git worktree and branch from the freshly fetched default branch.

Branch types: feat, fix, docs, refactor, perf, test, build, ci, chore"""

VALID_TYPES = {"feat", "fix", "docs", "refactor", "perf", "test", "build", "ci", "chore"}


def die(msg: str) -> "NoReturn":
    print(f"Error: {msg}", file=sys.stderr)
    sys.exit(1)


def git(*args: str, cwd: str | None = None) -> subprocess.CompletedProcess[str]:
    cmd = ["git", *args] if cwd is None else ["git", "-C", cwd, *args]
    return subprocess.run(cmd, text=True, capture_output=True, check=False)


def parse_args(argv: list[str]) -> tuple[str, str]:
    branch = ""
    worktree_dir = ""
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ("-h", "--help"):
            print(USAGE)
            sys.exit(0)
        if arg == "--path":
            if i + 1 >= len(argv):
                die("--path requires a directory")
            worktree_dir = argv[i + 1]
            i += 2
            continue
        if arg.startswith("--"):
            die(f"unknown option: {arg}")
        if branch:
            die(f"unexpected extra argument: {arg}")
        branch = arg
        i += 1

    if not branch:
        print(USAGE, file=sys.stderr)
        die("branch name is required")
    return branch, worktree_dir


def resolve_base_branch() -> str:
    symref = git("symbolic-ref", "--short", "refs/remotes/origin/HEAD").stdout.strip()
    if symref.startswith("origin/"):
        base = symref.removeprefix("origin/")
        if base:
            return base
    ls_remote = git("ls-remote", "--symref", "origin", "HEAD").stdout
    for line in ls_remote.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0] == "ref:" and parts[1].startswith("refs/heads/"):
            return parts[1].removeprefix("refs/heads/")
    return "main"


def main() -> None:
    branch, worktree_dir = parse_args(sys.argv[1:])

    prefix, sep, slug = branch.partition("/")
    if not sep or prefix not in VALID_TYPES:
        die(
            "branch must use <type>/<slug> with type feat|fix|docs|refactor|perf|test|build|ci|chore"
        )
    if not slug:
        die("branch slug cannot be empty")
    if re.search(r"[^a-z0-9-]", slug):
        die("branch slug must contain only lowercase letters, digits, and hyphens")
    if slug.startswith("-") or slug.endswith("-"):
        die("branch slug cannot start or end with a hyphen")

    if git("rev-parse", "--is-inside-work-tree").returncode != 0:
        die("not inside a git repository")

    # The first entry is the primary checkout, so a worktree started from inside
    # another worktree still lands in the folder beside the primary checkout.
    root = git("worktree", "list", "--porcelain").stdout.splitlines()[0].removeprefix("worktree ")

    previous_branch = git("branch", "--show-current").stdout.strip()
    previous_sha = git("rev-parse", "--short", "HEAD").stdout.strip()

    base_branch = resolve_base_branch()
    base_ref = f"refs/remotes/origin/{base_branch}"

    if git("show-ref", "--verify", "--quiet", f"refs/heads/{branch}").returncode == 0:
        die(f"branch '{branch}' already exists locally")

    if git("remote", "get-url", "origin").returncode != 0:
        die("origin remote is required to fetch the base branch before creating a worktree")

    remote_check = git("ls-remote", "--exit-code", "--heads", "origin", branch)
    if remote_check.returncode == 0:
        die(f"branch '{branch}' already exists on origin")
    if remote_check.returncode != 2:
        die(f"could not check origin for existing branch '{branch}'")

    # One folder per repo keeps every task's checkout out of the repo's parent
    # directory; `git worktree add` creates it on first use.
    if not worktree_dir:
        worktree_dir = f"{root}__worktrees/{branch.replace('/', '-')}"
    elif not os.path.isabs(worktree_dir):
        worktree_dir = os.path.abspath(worktree_dir)

    if os.path.exists(worktree_dir) or os.path.islink(worktree_dir):
        die(f"worktree path already exists: {worktree_dir}")

    fetch = git("fetch", "origin", f"+refs/heads/{base_branch}:{base_ref}")
    if fetch.returncode != 0:
        sys.stderr.write(fetch.stderr)
        sys.exit(fetch.returncode)

    base_sha_res = git("rev-parse", "--short", f"{base_ref}^{{commit}}")
    if base_sha_res.returncode != 0:
        die(f"base start point 'origin/{base_branch}' does not resolve to a commit")
    base_sha = base_sha_res.stdout.strip()

    add_res = git("worktree", "add", "--no-track", worktree_dir, "-b", branch, base_ref)
    if add_res.returncode != 0:
        sys.stderr.write(add_res.stderr)
        sys.exit(add_res.returncode)

    new_sha = git("rev-parse", "--short", "HEAD", cwd=worktree_dir).stdout.strip()

    print(f"Created worktree: {worktree_dir}")
    print(f"Created branch: {branch}")
    print(f"Based on: origin/{base_branch} ({base_sha})")
    print(f"Worktree HEAD: {new_sha}")

    agent_tmux = Path.home() / ".agents" / "scripts" / "agent-tmux"
    if agent_tmux.is_file() and os.access(agent_tmux, os.X_OK):
        subprocess.run([str(agent_tmux), "worktree", worktree_dir], check=False)

    # Herdr knows only the directory the agent was launched in. The cleanup
    # skill keeps any worktree a live terminal's agent_dir label names.
    terminal = os.environ.get("HC_TERMINAL_ID")
    hc = shutil.which("hc") or shutil.which("hc", path=str(Path.home() / ".local" / "bin"))
    if terminal and hc:
        subprocess.run([hc, "label", terminal, f"agent_dir={worktree_dir}"], capture_output=True, check=False)

    # Rex terminal blocks have no custom label map; record the worktree keyed
    # by block ID so cleanup keeps it while the block is live, and label the
    # block for its branch. Skip when running inside tmux: tmux tracks the pane
    # in @pane_agent_dir, and tmux panes sit outside the Rex block's process
    # ancestry so recording under $REX_BLOCK would make `cleanup --self` think
    # another Rex block owns the worktree.
    rex_block = os.environ.get("REX_BLOCK")
    if rex_block and not os.environ.get("TMUX_PANE"):
        state_dir = Path.home() / ".agents" / "rex" / "agent-dirs"
        state_dir.mkdir(parents=True, exist_ok=True)
        (state_dir / rex_block.replace("/", "_")).write_text(f"{worktree_dir}\n")
        rex_macos_dir = str(
            Path.home()
            / "Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
        )
        rex = (
            shutil.which("rex")
            or (os.environ.get("REX_BIN_DIR") and shutil.which("rex", path=os.environ["REX_BIN_DIR"]))
            or shutil.which("rex", path=str(Path.home() / ".local" / "bin"))
            or shutil.which("rex", path=rex_macos_dir)
            or shutil.which("rex", path="/Applications/Rex.app/Contents/MacOS")
            or shutil.which("rex", path="/opt/homebrew/bin")
        )
        if rex:
            label = branch.split("/", 1)[1] if "/" in branch else branch
            subprocess.run(
                [rex, "--autostart=false", "block", "rename", rex_block, label],
                capture_output=True,
                check=False,
            )

    if previous_branch:
        suffix = f" ({previous_sha})" if previous_sha else ""
        print(f"Previous branch preserved: {previous_branch}{suffix}")


if __name__ == "__main__":
    main()
PY
