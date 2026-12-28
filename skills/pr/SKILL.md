---
name: pr
description: Rebase the branch the user means onto main, resolve conflicts where mechanical, run the repo's own lint and tests, fix what fails, and open a PR via gh CLI. Use when the user says "/pr", "open a PR", "send this for review", or asks to sync-and-submit a branch. Refuses to run on main/master. Requires gh CLI authenticated and a clean working tree.
---

# /pr — rebase, fix, and open a PR

## 1. Target and preconditions

Work out which branch the user means before touching git. A branch, worktree, or PR they name wins. Otherwise it is the work this conversation did and has not opened a PR for, in whatever repo and worktree that lives; `git worktree list` in each repo you edited shows where. The directory the session started in is only the fallback, for when the conversation points nowhere: another agent's branch may be checked out there.

Say which branch you picked, `cd` into its worktree, and run every step below there. Several branches: do each in turn. Ask only when two readings are equally likely.

Stop on first failure:

```bash
git rev-parse --is-inside-work-tree >/dev/null
BRANCH=$(git branch --show-current)
test -z "$(git status --porcelain)" || { echo "Working tree not clean"; exit 1; }
gh auth status >/dev/null
BASE=$(gh repo view --json defaultBranchRef -q .defaultBranchRef.name)
```

If working tree is dirty, stop and ask the user (commit/stash/abort).

**If `BRANCH` equals `BASE`** (or is `main`/`master`): see `references/move-from-base.md` before continuing.

## 2. Fetch and rebase

```bash
git fetch origin "$BASE":refs/remotes/origin/"$BASE"
git fetch . refs/remotes/origin/"$BASE":"$BASE" 2>/dev/null || true
git rebase "origin/$BASE"
```

The second `fetch .` updates the local base ref without checking it out — works even if another worktree has it checked out.

## 3. Conflict handling

If rebase stops with conflicts:

1. `git diff --name-only --diff-filter=U` to list them.
2. Resolve **only if mechanical**:
   - Import/lockfile/generated-file: regenerate or take both.
   - Whitespace/formatter-driven: take ours, re-run formatter.
   - Same-line semantic conflicts: **stop, surface the conflict block, ask the user.** Never guess on logic.
3. `git add <file>` then `git rebase --continue`.
4. If resolution is unclear or user hasn't responded: `git rebase --abort` and report status. Never leave a partial-rebase state.

## 4. Preflight

Two passes: **auto-fix** then **verify**, both scoped to what this branch touches so unrelated repo debt doesn't ride along:

```bash
CHANGED=()
while IFS= read -r f; do
  [ -n "$f" ] && CHANGED+=("$f")
done < <(git diff --name-only "origin/$BASE...HEAD")
(( ${#CHANGED[@]} == 0 )) && { echo "No changed files vs $BASE"; exit 0; }
```

### 4a. Auto-fix (non-fatal, `|| true`)

Detect by file presence; skip silently if absent.

|Repo signal|Fixer|
|---|---|
|`.pre-commit-config.yaml`|`pre-commit run --files "${CHANGED[@]}"` (use `uv tool run pre-commit ...` or `pipx run pre-commit ...` if binary missing)|
|`pyproject.toml` with `[tool.ruff]`|`ruff check --fix "${CHANGED[@]}"` then `ruff format "${CHANGED[@]}"`|

If auto-fix modified files, commit as a **separate** fixup — never amend:

```bash
if [ -n "$(git status --porcelain)" ]; then
  git add -A
  git commit -m "chore: apply pre-commit auto-fixes"
fi
```

### 4b. Verify (must pass with zero new modifications)

Run the lint and tests this repo runs on itself. For each, take the command from the first of these that names one:

1. `AGENTS.md`, at the root and beside the changed files.
2. The CI jobs that run on a pull request or in the merge queue (`.github/workflows/`), with their flags.
3. The task runner: `justfile`, `mise.toml`, `Makefile`, `package.json` scripts.
4. The language default: `cargo test`, `go test ./...`, `pytest`.

A manifest is not a test command: a repo with a `Cargo.toml` may test through Bazel.

Narrow each command to this branch, even where the repo's docs give the full-repo form; CI runs the rest:

- **Lint:** the changed files, or their packages. With pre-commit, `pre-commit run --files "${CHANGED[@]}"` once more, changing nothing.
- **Tests:** the changed files' package, crate or module and whatever depends on it; the whole suite when that can't be narrowed. Text no test reads needs only the docs checks. Under Bazel, with the repo's own test flags:

  ```bash
  bazel query --keep_going "tests(rdeps(//..., set(${CHANGED[*]}))) except attr(tags, '\bmanual\b', //...)" \
    | xargs -r bazel test
  ```

Run independent checks at the same time, and stop any still going after 10 minutes. Never run a step that deploys, publishes, signs, or drives hardware.

**A check that can't finish here is not a failure.** Past 10 minutes, or needing secrets, another OS, or a tool or service this machine lacks: record it as not run, and go on.

**On failure, fix it.** Find the cause, fix the code, commit it as its own `fix:` commit, recompute `CHANGED`, and rerun the failed check and any the fix could affect, until they pass. Never pass a check by weakening it: no skipped or deleted tests, loosened assertions, or lint suppressions. Change a test only when this branch meant to change what it asserts.

- A failure `origin/$BASE` has too is not this branch's: leave it, report it, and go on.
- Stop and ask, without opening the PR, only when the fix needs a decision that is the user's (what the behavior should be), or when three attempts have not fixed it.

## 5. Push

Rebased, so use lease:

```bash
git push --force-with-lease origin "$BRANCH"
```

No upstream yet: `git push -u origin "$BRANCH"` first. **Never** plain `--force`.

## 6. PR body

Check for a repo template:

```bash
TEMPLATE=""
for f in .github/PULL_REQUEST_TEMPLATE.md .github/pull_request_template.md \
         docs/pull_request_template.md PULL_REQUEST_TEMPLATE.md; do
  test -f "$f" && TEMPLATE="$f" && break
done
```

If a repo template exists, fill its sections — **but skip/leave-empty any "Test plan", "Testing", "Verification", or "QA" section.** Don't fabricate a test plan.

Otherwise use this default template:

```markdown
## Summary
<1–2 sentences on the end state this PR produces and why.>

## Changes
- <bullet>
- <bullet>
```

Rules:

- **Title**: imperative, no period, <72 chars. If repo uses conventional commits (`git log origin/$BASE..HEAD --oneline` to check), match the prefix style.
- **Summary**: end state + motivation, not a recap of commits.
- **Bullets**: describe end state, not the act of changing. Skip trivial churn. Group with bold lead-ins (no headers) if >8 items.
- Generate from `git diff origin/$BASE...HEAD` and `git log origin/$BASE..HEAD --format='%s%n%b'`. Describe end state vs base, not commits chronologically.
- **Never** add a "Test plan" / "Testing" / "Verification" section. Not in the default template, not appended to repo templates that omit it. If the user wants one, they'll ask.
- **No** generated-by footer, Co-Authored-By trailer, or AI attribution unless asked.
- If branch name implies an issue (`fix/123-foo`), append `Fixes #123`.

## 7. Create / update the PR

Write body to a tempfile and pass via `--body-file` (avoids shell-escaping issues with backticks/quotes):

```bash
EXISTING=$(gh pr list --head "$BRANCH" --json number -q '.[0].number')
if [ -n "$EXISTING" ]; then
  gh pr edit "$EXISTING" --title "<title>" --body-file "$BODY"
else
  gh pr create --base "$BASE" --head "$BRANCH" --title "<title>" --body-file "$BODY"
fi
```

## 8. Output

On success, print the PR URL, the checks that passed, what you fixed to get there, and each one not run, with the reason and whether CI covers it. Say so if the repo has no lint or no tests. On failure, print the failing step and current git state (`git status`, `git log -1`) so the user can pick up where it stopped.
