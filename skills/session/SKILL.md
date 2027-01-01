---
name: session
description: Start another coding agent in its own terminal tab, with its own context and a self-contained brief, where the user can watch and steer it. In Rex, the tab opens in your own Rex session, unless the work is wholly unrelated or the user asks for a new Rex session; in Herdr, in the app's left panel. Use when the user says "new session", "start a session", "spawn an agent", "new rex session", "new rex tab", "new herdr tab", "new herdr terminal", "hand this to another agent", or asks for work to run in a separate agent they can watch and steer. Use an in-process subagent instead only when the user says "subagent".
---

# Session

## Purpose

A session is a separate agent the user can see and talk to, with its own context, in its own terminal tab. It is not an in-process subagent; use one of those only when the user says "subagent". It is not a Rex session either: that is a group of tabs, and a new agent normally joins yours.

Start sessions with the helper below, not with a plain `rex new`, `rex window new` or `hc run`. It makes the agent's worktree without relabeling your own terminal, and opens the tab without taking the user's focus from yours. In Herdr, the app does not show a terminal that a plain `hc run` makes, and that child types notes into your context and dies when you exit.

## Workflow

1. Write the brief to a file outside the repository (your scratchpad, or `mktemp`). The new agent sees none of this conversation, so the brief must stand alone:
   - **Goal:** what done looks like, and why the user wants it.
   - **Established facts:** what you or the user already verified (paths, commands, root causes, decisions), so it neither redoes nor second-guesses them. Mark anything unverified.
   - **Constraints:** it starts in its own worktree on the branch you pass as `--worktree` (name both) and works only there, never in a checkout another agent uses; do not commit, push, or open a PR unless the user asked; the files, sessions, and scope it must stay out of.
   - **Report:** what to tell the user when it finishes, e.g. files changed, test results, open questions. If you need the result yourself, ask it to send that to your terminal as well, with the command under "Afterwards" and your own ID filled in.
2. In Rex, place it by "Rex sessions and tabs" in your instructions, and pass one of:
   - `--rex-session <ID>` to open a tab in an existing Rex session. Yours, the default, is `"$REX_BLOCK"`: Rex takes a pane's ID for the session that holds it. For another one, take the `session_id` from `rex ls --json`, and only when you know it holds this work, not because its label looks right; to find out, read its tabs with `rex window ls -s <ID>` and `rex capture`.
   - `--new-rex-session <label>` for wholly unrelated work with no session yet, or when the user asks for a new Rex session. The label names the work as the user would look for it, e.g. `Garden planner`. Send the next agents on that work to the `session:` ID the helper prints.

   | Request, while you build payment terms in `shop` | Place |
   | --- | --- |
   | "Get a new agent to review this" | `--rex-session "$REX_BLOCK"` |
   | "Have another session do the frontend half in its own worktree" | `--rex-session "$REX_BLOCK"` |
   | "New session to add a site map to `shop`" | `--rex-session "$REX_BLOCK"`, though it is another feature |
   | "Spin up an agent to update the terms in the `shop-mobile` repo" | `--rex-session "$REX_BLOCK"`, though it is another repo |
   | "Start a new Rex session for the site map" | `--new-rex-session "Site map"` |
   | "Two agents on my garden planner" | `--new-rex-session "Garden planner"`, then `--rex-session <the ID it printed>` |

   If Rex's startup context says it can't tell which pane you're in, you are in Codex's shared server and `$REX_BLOCK` is another agent's pane. To find yours, run `python3 "${AGENTS_CONFIG_DIR:-$HOME/.agents}/skills/land/scripts/find_codex_rex_block.py"`, post the `rex-land-…` token it prints in a short visible message, and run it again with that token as its argument. It prints your pane's ID.
3. Launch it:

   ```bash
   "${AGENTS_CONFIG_DIR:-$HOME/.agents}/scripts/agent-session" \
       --name flaky-test-fix --cwd ~/src/repo --worktree fix/flaky-test \
       --brief /path/to/brief.md --rex-session "$REX_BLOCK" \
       -- claude --model <model> --effort <level>
   ```

   - `--name`: the tab's name, for this agent's part of the work. In Herdr, 1-32 of `a-z 0-9 - _`, unique among live terminals.
   - `--cwd`: the repository the work belongs to.
   - `--worktree <type/slug>`: for work that edits the repository, a new branch named the way the `worktree` skill names them. The helper makes that worktree with the `worktree` skill and starts the agent in it, so the Herdr app's Changes panel and the agent's status line show that checkout; an agent that makes its worktree after starting stays in `--cwd`, and so do they. If the branch exists, pick a more specific slug and run it again. Leave it out for questions, reviews, and reading code.
   - `--rex-session` or `--new-rex-session`: the place from step 2. Leave both out in Herdr, where the tab opens in the space your terminal is shown in.
   - `--on <machine>`: in Herdr, run it on a machine from `hc machine ls`; `--cwd` is then a path on that machine, and the worktree is made there.
   - The agent command: whichever CLI the user asked for, otherwise the one you are, with the model and effort that "Starting other agents" in your instructions gives the brief. A bare command starts on whatever the user last saved.

     | CLI | Agent command |
     | --- | --- |
     | Claude Code | `claude --model <model> --effort <level>` |
     | Codex | `codex --no-daemon -m <model> -c model_reasoning_effort=<level>`; without `--no-daemon`, Codex runs its commands outside its own terminal |
     | Grok | `~/.grok/bin/grok -m <model> --reasoning-effort <level>`, by path because a login shell does not find it |
     | Antigravity | `agy --model <id> -i`, with `-i` last: the helper appends the brief, and `agy` takes its first prompt only from `-i` |
     | OpenCode | not checked on a machine yet; see `opencode --help` |

4. Tell the user where the session landed and its worktree, from the helper's `Created worktree:` line and its last line. Name it as they see it (see "Naming Sessions"):
   - Rex, `block:… (flaky-test-fix) is in Rex session: Flaky CI (session:…)`: "the flaky-test-fix tab in Flaky CI". Say so when you created that Rex session. Rex reports a tab whose agent failed to start as opened, so look at it once (see "Afterwards").
   - Herdr, `t1q (flaky-test-fix) is in Herdr tab: scalar / 7`: "the session in scalar / 7", which is what the sidebar shows until the agent sets its own title.

The helper passes the brief as the agent's first message. In Herdr it also waits until the app has placed the tab; if it reports that no space shows your terminal, or that the app has not shown the session, pass that on to the user rather than retrying. When the tab cannot be opened, the helper removes the worktree it made. An agent that exits at once still counts as opened, so its worktree and branch stay: retry with `--cwd` set to that worktree and no `--worktree`.

## Afterwards

The session belongs to the user, who reads and steers it in its tab.

| | Rex, with the `block:` ID the helper printed | Herdr |
| --- | --- | --- |
| Check on it | `rex capture -s <block> -b <block> --trim \| tail -n 40` | `hc get <name>`, `hc read <name>` |
| Send to it | `rex send -s <block> -b <block> "<text>"`, then `rex send-key -s <block> -b <block> enter` | `hc send <name> "<text>"` |
| Your own ID | your pane from step 2 | `$HC_TERMINAL_ID` |

Agent shells inherit the Herdr core's PATH, which lacks `~/.local/bin`; if `hc` is not found, call `~/.local/bin/hc`.

Check on it before you send. When it is waiting on a question or permission (a dialog on its Rex screen, a `blocked` status in Herdr), typing would answer that dialog. Tell the user which session needs them instead.

## Naming Sessions

Name a session by the label the user sees, in everything the user reads, including what you send to another session, since the user reads that terminal too. Never use a `block:` or `session:` ID, the hc address (`t1q`), or Herdr's `--name`, which its sidebar does not show. Those are for commands only.

In Rex that is the tab's name and its Rex session's label. The user can rename either, so read them again: in `rex window ls -s <block> --json`, the tab's `label` is beside that block's ID, and `rex ls` has the session's.

In Herdr it is the label in the app's left sidebar, which shows the first of these that applies:

1. The tab's name, if the user named it. You cannot read it; once the user calls a session by a name, use that name.
2. The agent's live title: `title` from `hc get <address> --json`, minus any leading spinner or status glyph. Skip it when it is empty, a path, contains `@`, or is only the program's name.
3. Where it is: `where` (`scalar / 7`).

Look the label up each time you mention a session, because an agent retitles itself as it works.

## Hard Rules

- Never use an in-process subagent for a "session"; never start a session without the helper.
- Never type into a session that is waiting on a question or permission, and never `hc send --force`.
- Never kill, close or remove a session the user may still be using.
