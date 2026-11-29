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
a session), set its model and reasoning effort for that piece of work. This
rule is the explicit request the spawn tools wait for before you set them.
Never leave them to the defaults: those are your own settings or whatever the
user last saved, often the top tier at maximum effort.

Choose from Arena's chart of coding score against cost per task,
<https://arena.ai/leaderboard/code/pareto>, read once per session. Among the
models it prices that your CLI can run, find the best score, and use the
cheapest one scoring within 50 points of it, at the effort the page names.
Use the best-scoring one, or start ultracode (a multi-agent workflow), only for
a subtle design or proof, a bug a cheaper model missed, or a mistake that would
cost a lot, and tell the user why. If you cannot read the page, or it prices
none of your CLI's models, use your CLI's newest model one tier below the top
at xhigh effort. A fork of your conversation runs at your model and effort;
when its piece needs another model, start a fresh agent with a brief instead.

How each CLI sets them:

- Claude Code: `--model` and `--effort`, or the Agent tool's `model` and
  `effort`. The aliases `fable`, `opus`, `sonnet` and `haiku` name each
  family's newest model.
- Codex: `-m` and `-c model_reasoning_effort=` for a session. `spawn_agent`
  takes `model` and `reasoning_effort` only with `fork_turns` set to `none`.
- Grok: `-m` and `--reasoning-effort` for a session. `spawn_subagent` takes
  `model` and runs at your effort.
- Antigravity: a session's `--model` id names both (`agy models`). A
  subagent's `Model` is `pro`, `flash` or `flash_lite` (Gemini 4 Argon, then
  Gemini 3.8 Flash, in November 2026), and its effort follows yours.
- OpenCode: a subagent runs on its definition's `model`, else on yours.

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
