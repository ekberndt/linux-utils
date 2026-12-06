---
name: worktree
description: Create an isolated git worktree with a new branch from the freshly fetched default branch, for starting feature development without disturbing unrelated checkouts or local base-branch edits. Use when the user says "/worktree", "new worktree", "gitworktree", "create a worktree", "start a feature branch in a separate checkout", "begin a new feature without touching this branch", or asks for a new branch where parallel development or preserving the current worktree matters.
---

# Worktree

## Purpose

Start a new feature branch in a separate git worktree based on the freshly fetched default branch (`origin/HEAD`, falling back to `main`). Leave local branches, the local base branch, unrelated worktrees, and uncommitted changes untouched. Do not require the current worktree to be clean.

## Inputs

- Branch name: `<type>/<slug>`, where type is one of `feat|fix|docs|refactor|perf|test|build|ci|chore`, and slug is two to four hyphenated words of lowercase letters and digits that may not start or end with a hyphen.
- Worktree path: optional. If omitted, create `<primary checkout>__worktrees/<branch with / replaced by ->`, one folder per repo beside its primary checkout: `feat/herdr-installer` in `~/src/linux-utils` lands in `~/src/linux-utils__worktrees/feat-herdr-installer`.

Choose the branch name yourself and never ask the user for one. Use the name the user gave if there is one; otherwise pick the type that matches the work (`feat` when nothing else fits) and write a slug describing the task from the conversation, the staged diff, or the issue under discussion. If the helper reports the branch already exists locally or on origin, pick a more specific slug and retry. Report the name you chose.

## Preferred Workflow

Run the bundled helper. The working directory is the user's repository, not this
skill directory, so invoke it by absolute path:

```bash
SKILL_DIR="${AGENTS_CONFIG_DIR:-$HOME/.agents}/skills/worktree"
bash "$SKILL_DIR/scripts/start_feature_worktree.sh" feat/my-feature
```

Optional arguments:

```bash
bash "$SKILL_DIR/scripts/start_feature_worktree.sh" feat/my-feature --path /absolute/worktree/path
```

The script:

- Verifies it is inside a git repository.
- Requires an `origin` remote.
- Resolves the base branch from `origin/HEAD`, then from `git ls-remote --symref origin HEAD`, and only then falls back to `main`.
- Fetches that branch directly into `refs/remotes/origin/<base>` immediately before creating the worktree.
- Creates the feature branch from the freshly fetched remote base, not its local counterpart or the current branch.
- Does not check out, pull, fast-forward, stash, run `git status`, or otherwise modify the local base branch; dirty local worktrees are allowed.
- Refuses existing local branches, matching remote branches, and existing worktree paths.
- Places the worktree beside the primary checkout even when run from another worktree, creating `<primary checkout>__worktrees/` on first use.
- Creates the new branch and worktree with `git worktree add --no-track` so the feature branch does not track the base branch as its upstream.
- Prints the branch, path, base commit, and previous branch.
- Names the agent's tmux window for the new branch via `agent-tmux worktree`, labels its Herdr terminal `agent_dir=<path>`, and records `<path>` under `~/.agents/rex/agent-dirs/$REX_BLOCK` for Rex, since the agent stays in the checkout it was launched in. The `cleanup` skill reads all three to keep a worktree an agent is still working in.

## Manual Fallback

Use this only if the helper cannot run and the issue is environmental:

```bash
ROOT=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
BRANCH="feat/my-feature"
DIR="${ROOT}__worktrees/$(echo "$BRANCH" | tr '/' '-')"
BASE=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')
BASE=${BASE:-main}
BASE_REF="refs/remotes/origin/$BASE"
git fetch origin "+refs/heads/$BASE:$BASE_REF"
git worktree add --no-track "$DIR" -b "$BRANCH" "$BASE_REF"
~/.agents/scripts/agent-tmux worktree "$DIR" || true
[[ -n "${HC_TERMINAL_ID:-}" ]] && ~/.local/bin/hc label "$HC_TERMINAL_ID" "agent_dir=$DIR"
[[ -n "${REX_BLOCK:-}" ]] && { mkdir -p ~/.agents/rex/agent-dirs && printf '%s\n' "$DIR" > ~/.agents/rex/agent-dirs/"${REX_BLOCK//\//_}"; }
```

Before the manual fallback, explicitly check that the branch does not exist locally or on origin and that `$DIR` does not already exist.

## Hard Rules

- Never ask the user to supply or confirm the branch name; choose one, use it, and report it.
- Never delete, rename, force-update, or force-push the previous branch.
- Never overwrite an existing directory or worktree path.
- Never auto-stash, discard, or require cleanup of unrelated worktree changes.
- Never require a clean current worktree; a dirty local base branch must not block creating the new worktree.
- Never check out, pull, fast-forward, or modify the local base branch.
- Never use the current branch or a local branch as the start point — only the freshly fetched `origin/<base>`.
- Never skip fetching the base branch immediately before creating the worktree.
- Never assume the base is `main` — resolve the repository's default branch, and fall back to `main` only when it cannot be determined.
- Never push the branch, open a PR, install dependencies, or run project setup unless the user asks.
