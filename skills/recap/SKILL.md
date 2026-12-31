---
name: recap
description: Produce a concise, read-only summary of the current session covering what was done, key decisions made, major architecture and algorithm decisions, open decisions needed from the user, and remaining work. Use when the user says "/recap", "recap", "summarize this session", "session summary", "what was done here", "what decisions do I need to make", "what's left to be done", "handoff summary", or asks for the session's major architecture or algorithm decisions.
---

# Recap

## Purpose

Give the user a crisp, scannable, grounded picture of where the session stands right now — what changed, why it was built that way, what still needs their call, and what remains to do — without narrating tool calls or modifying anything.

## Grounding (Read-Only)

Build the recap from both the conversation and live state:

1. **Conversation context:** collect the goal, decisions made (and rejected alternatives), open choices, artifacts produced, and checks already run with their outcomes. If the session was compacted or earlier turns are unavailable, note what is missing rather than guessing.
2. **Live repository state:** for each repo and every relevant worktree the session touched or created (discover linked worktrees with `worktree list` — do not inspect only the launch checkout, since work often lives in a linked worktree), inspect current state instead of trusting earlier memory. Run read-only commands inside each relevant worktree (`git -C <path> ...`) with `GIT_NO_LAZY_FETCH=1` and `--no-optional-locks -c diff.autoRefreshIndex=false` so Git neither fetches missing partial-clone objects nor rewrites the index:

   ```bash
   GIT_NO_LAZY_FETCH=1 git --no-optional-locks -c diff.autoRefreshIndex=false -C <path> status --short --branch --untracked-files=all --ignore-submodules=none
   GIT_NO_LAZY_FETCH=1 git --no-optional-locks -c diff.autoRefreshIndex=false -C <path> worktree list
   GIT_NO_LAZY_FETCH=1 git --no-optional-locks -c diff.autoRefreshIndex=false -C <path> stash list
   GIT_NO_LAZY_FETCH=1 git --no-optional-locks -c diff.autoRefreshIndex=false -C <path> log --oneline -n 10
   GIT_NO_LAZY_FETCH=1 git --no-optional-locks -c diff.autoRefreshIndex=false -C <path> diff --stat --ignore-submodules=none
   GIT_NO_LAZY_FETCH=1 git --no-optional-locks -c diff.autoRefreshIndex=false -C <path> diff --cached --stat --ignore-submodules=none
   ```

   - **Submodules & edge cases:** if `status` marks a submodule dirty, inspect inside it with the same flags. Handle detached HEAD (`## HEAD (no branch)`), unborn branches (`log` exits 128 — report no commits yet), shallow clones (missing merge base exits 128), and partial clones (missing objects under `GIT_NO_LAZY_FETCH=1` exit 128 — report the diff stat unavailable instead of fetching).
   - **Base comparison:** on a feature branch with a known base ref (for example `origin/main`), also run `log --oneline origin/<base>..HEAD` and `diff --stat origin/<base>...HEAD` with the same read-only prefix. Cached `origin/<base>` refs only reflect the last local fetch, not live remote state.
   - **PR state:** if a PR was opened or referenced and `gh` is available, pass an explicit selector matching the PR or branch being recapped (`gh pr view <number|url|branch> --json number,state,url,headRefName,baseRefName,isDraft,mergeStateStatus`), so you never inspect an unrelated PR tied to the current checkout; omit the selector only when checking the checked-out branch's own PR. Skip silently if `gh` is unavailable or unauthenticated.
   - Skip git commands for pure Q&A or research sessions that touched no repo.
3. **Verification honesty:** separate verified live facts from results recalled from earlier in the session that could not be re-checked, and never invent SHAs, line numbers, test results, or PR states. When no live PR/remote check succeeded, label remote and merge status as **unverified (cached refs only)** rather than asserting a branch is unpushed or unmerged.

## Output Structure

Reply directly in chat using the sections below in order (see **Hard Rules** for when to omit empty ones). If the session spans multiple repos or worktrees, group **What was done** and **What's left to be done** by repo and branch.

1. **Overview** — 2–3 sentences: the goal, the current state, and the outcome (or main blocker).
2. **What was done** — concrete end-state outcomes, not a chronological log of tool calls:
   - Branches, worktrees, and commits (exact names, paths, SHAs, and status: uncommitted, committed, pushed, open PR, merged, or unverified from cached refs only).
   - Files changed, added, removed, or audited, with clickable links where helpful (note untracked files, stashes, and dirty submodules when present).
   - Checks, linters, and tests run with exact commands and pass/fail results (plus anything not run and why).
   - Key findings, root causes, or artifacts produced.
3. **Key decisions made** — non-trivial choices settled during the session: the choice, the rationale, and rejected alternatives. Flag any choice the agent assumed or defaulted to rather than one the user confirmed.
4. **Architecture & algorithm decisions** — major structural, interface, data-flow, concurrency, security-boundary, or algorithmic decisions made (or analyzed when auditing or reviewing an existing system), including invariants and trade-offs. If none came up, state that in one line (for example, `None — config/copy edit with no structural or algorithmic changes.`) rather than inventing filler.
5. **Decisions needed from you** — open choices that block or steer the next step. For each decision, give concrete options, key trade-offs, and a clear recommendation.
6. **What's left to be done** — ordered remaining work, grouped into **Blockers**, **Required next steps** (unblocked mandatory actions such as landing a ready branch or running a post-merge config sync), and **Optional follow-ups** (omit empty groups):
   - Uncommitted/untracked changes, stashes, dirty submodules, unlanded branches, failing or pending checks/CI, open review threads, unverified environments, or post-merge steps.
   - State each branch's status explicitly: **ready to land**, **blocked**, **merged** (no landing left), or **unverified (cached refs only)**.

## Hard Rules

- **Strictly read-only:** never edit files, write artifacts, run tests/builds/installers, or mutate git or remote state (`git fetch`, `git checkout`, `git stash`, `git commit`, `git push`, `git rebase`, deleting files, or PR mutations). Always pass `GIT_NO_LAZY_FETCH=1` and `--no-optional-locks -c diff.autoRefreshIndex=false` on git inspection commands so Git does not lazily fetch promisor objects or rewrite the index.
- **Facts over narration:** report end states, not play-by-play tool calls, retries, or dead ends. Mention a dead end only when it explains a rejected alternative or a current constraint.
- **No filler or empty boilerplate:** skip trivial decisions and keep bullets tight (1–2 lines; sub-bullets only for multi-option trade-offs). Keep **Architecture & algorithm decisions** to a single line when none came up. Omit **Key decisions made**, **Decisions needed from you**, or **What's left to be done** when empty, unless the user explicitly asked for that section (then write `None.`).
- **Clickable references:** link referenced files and line ranges (for example `[file.py](file:///abs/path/to/file.py#L10-L20)`) and cite exact branches, worktrees, commit SHAs, and check outcomes.
- **Stay concise and scannable:** aim for one screen on a small session; add length only when real substance requires it.
- **CLI-agnostic:** rely only on the conversation and standard shell/git inspection, never on CLI-specific tool names.
