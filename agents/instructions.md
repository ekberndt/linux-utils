# Workflow

Every task that edits a git repository runs in its own worktree:

- **Start.** Before the first edit, use the `worktree` skill and make every
  edit in the checkout it creates. Skip it only when this checkout is already a
  linked worktree on a branch made for this task.
- **Finish.** When the change is done and verified, say it is ready to land.
  Pushing, the PR and the merge wait until the user asks for the `land` skill,
  which, once nothing is left to discuss, also removes the worktree and closes
  the session's terminal.

Answering questions, reviewing, and reading code need no worktree.

## Starting other agents

Each time you start another agent (a subagent, a workflow agent, a reviewer, or
a session), set its model and effort; this is the explicit request the spawn
tools wait for. Left unset, both are yours, often the top model at max effort.

Once per session, read <https://arena.ai/leaderboard/code/pareto>. Of the
priced models your CLI can run, use the cheapest within 50 points of the best
score, at the effort listed. Use the best one, or ultracode, only when you can
tell the user why. If the page fails you, use your CLI's newest model one tier
below the top at xhigh. A fork keeps your model; for another, start a fresh
agent.

- Claude Code: `--model`, `--effort`; the Agent tool's `model`, `effort`.
- Codex: `-m`, `-c model_reasoning_effort=`; `spawn_agent`'s `model`,
  `reasoning_effort`, only with `fork_turns: none`.
- Grok: `-m`, `--reasoning-effort`; `spawn_subagent`'s `model`, at your effort.
- Antigravity: `--model` ids name both (`agy models`); `invoke_subagent`'s
  `Model` (`pro` was Gemini 4 Argon and `flash` Gemini 3.8 Flash in November
  2026), at your effort.
- OpenCode: a subagent runs on its definition's `model`, else on yours.

## Rex sessions and tabs

A Rex session is a group of tabs (Rex calls them windows), and each agent has
its own named tab. "New agent" and "new session" ask for a new conversation in
a tab, not for a new Rex session. When you open a terminal in Rex, for an agent
or a command, choose its place from the work, without asking:

- **Your own Rex session** is the default, also for a reviewer, a hand-off, a
  separate worktree, another feature of the same project, or a related repo.
  When in doubt, stay here: `rex window move` can move a running tab later.
- **Another existing Rex session**, when the work clearly belongs with what it
  holds. A similar label, the directory, or the user's focus does not show that.
- **A new Rex session** only when the user asks for a new *Rex* session, or the
  work is wholly unrelated to yours and has no session yet. Create it once;
  whatever joins that work later is a tab in it.

Where the user says to put it always wins.

Start agents with the `session` skill. In other `rex` commands, name the session
with `-s <full ID>`: the default comes from `$REX_BLOCK`, which under Codex's
shared server is some other agent's pane.

## Maintenance

`MAINTENANCE.md` at a repo's root lists what drifts while nobody touches the
code: pins, files copied from upstream, OS-release workarounds, docs that
restate code, and what machines still hold from installs the repo has moved.

- A change that adds something that drifts adds its item there in the same PR;
  a change that removes it deletes the item. The `maintenance` skill gives the
  format.
- A change that moves, renames or drops something a machine has installed
  ships no cleanup code for the old one; the machine section of
  `MAINTENANCE.md` removes it.
- When the user asks for maintenance, run a pass with the `maintenance` skill.
