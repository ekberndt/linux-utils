#!/bin/bash
set -uo pipefail

# Drive the real helper against a throwaway clone. Every task starts here, so
# where it puts the checkout decides whether the repo's parent directory fills
# up with one loose folder per task.

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

start="$ROOT/skills/worktree/scripts/start_feature_worktree.sh"
tmp="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf -- "$tmp"' EXIT

# A HOME without ~/.agents, so the helper cannot rename the tmux window of
# whoever runs the tests, label their Herdr terminal, or record a Rex block.
export HOME="$tmp/home"
mkdir "$HOME"
unset HC_TERMINAL_ID REX_BLOCK TMUX TMUX_PANE

git init -q --bare -b main "$tmp/origin.git"
git init -q -b main "$tmp/seed"
git -C "$tmp/seed" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$tmp/seed" remote add origin "$tmp/origin.git"
git -C "$tmp/seed" push -q origin main
git clone -q "$tmp/origin.git" "$tmp/repo"

first="$tmp/repo__worktrees/feat-first-task"
out="$(cd "$tmp/repo" && bash "$start" feat/first-task 2>&1)"
assert_contains "the first worktree creates the folder beside the repo" "$out" \
    "Created worktree: $first"
assert_eq "it checks out the new branch" \
    "$(git -C "$first" branch --show-current)" "feat/first-task"

# An agent already in a worktree starts the next task from there; the folder
# belongs to the primary checkout, not to whichever worktree it ran in.
second="$tmp/repo__worktrees/fix-second-task"
out="$(cd "$first" && bash "$start" fix/second-task 2>&1)"
assert_contains "a worktree started from another worktree lands beside the primary checkout" \
    "$out" "Created worktree: $second"
assert_eq "it checks out the new branch" \
    "$(git -C "$second" branch --show-current)" "fix/second-task"

assert_eq "worktrees leave no loose folders beside the repo" \
    "$(cd "$tmp" && echo *)" "home origin.git repo repo__worktrees seed"

# A Herdr agent stays in the checkout it was launched in, so the helper labels
# its terminal with the new worktree for the cleanup skill to read.
mkdir "$HOME/bin"
cat > "$HOME/bin/hc" <<EOF
#!/bin/bash
echo "\$*" >> "$HOME/hc.log"
EOF
chmod +x "$HOME/bin/hc"
third="$tmp/repo__worktrees/feat-third-task"
(cd "$tmp/repo" && HC_TERMINAL_ID=t9 PATH="$HOME/bin:$PATH" bash "$start" feat/third-task >/dev/null 2>&1)
assert_eq "it labels the agent's Herdr terminal with the new worktree" \
    "$(cat "$HOME/hc.log")" "label t9 agent_dir=$third"

# A Rex agent also stays in its launch directory, so the helper records the
# new worktree under ~/.agents/rex/agent-dirs/<block_id> for cleanup to read
# and renames the Rex block for the branch.
cat > "$HOME/bin/rex" <<EOF
#!/bin/bash
echo "\$*" >> "$HOME/rex.log"
EOF
chmod +x "$HOME/bin/rex"
fourth="$tmp/repo__worktrees/feat-fourth-task"
(cd "$tmp/repo" && REX_BLOCK=block:b9 PATH="$HOME/bin:$PATH" bash "$start" feat/fourth-task >/dev/null 2>&1)
assert_eq "it records the new worktree for the agent's Rex block" \
    "$(cat "$HOME/.agents/rex/agent-dirs/block:b9")" "$fourth"
assert_eq "it renames the Rex block for the branch slug" \
    "$(cat "$HOME/rex.log")" "--autostart=false block rename block:b9 fourth-task"

# When running tmux inside Rex, tmux tracks the pane itself; skip writing the
# outer Rex block's single-slot agent-dirs entry so cleanup --self works.
(cd "$tmp/repo" && REX_BLOCK=block:b10 TMUX_PANE=%1 PATH="$HOME/bin:$PATH" bash "$start" fix/fifth-task >/dev/null 2>&1)
assert_eq "tmux inside Rex does not record under REX_BLOCK" \
    "$(test -e "$HOME/.agents/rex/agent-dirs/block:b10" && echo exists || echo missing)" "missing"

test_result
