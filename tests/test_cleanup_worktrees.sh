#!/bin/bash
set -uo pipefail

# Drive the real script against throwaway repos. Every worktree below is one of
# the states the script has to tell apart, and the ones that matter most are the
# ones it must refuse to remove: work that has not merged, and a checkout
# somebody is still in.

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

cleanup="$ROOT/skills/cleanup/scripts/cleanup_worktrees.sh"
tmp="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf -- "$tmp"' EXIT

git_q() { git -c user.email=t@t -c user.name=t "$@"; }

# Stub hc and rex ahead of any real ones, so the Herdr terminals and Rex blocks
# of whoever runs the tests never count. herdr.json and rex.json hold what each
# stub reports; without them the stub fails as when no server runs.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/hc" <<EOF
#!/usr/bin/env python3
import json, sys
try:
    terminals = json.load(open("$tmp/herdr.json"))
except FileNotFoundError:
    sys.exit("hc: no core is running")
if sys.argv[1] == "ls":
    print(json.dumps({"terminals": [{"address": t["address"]} for t in terminals]}))
elif sys.argv[1] == "get":
    print(json.dumps(next(t for t in terminals if t["address"] == sys.argv[2])))
EOF
cat > "$tmp/bin/rex" <<EOF
#!/usr/bin/env python3
import json, sys
args = sys.argv[1:]
if args and args[0] == "--autostart=false":
    args = args[1:]
try:
    sessions = json.load(open("$tmp/rex.json"))
except FileNotFoundError:
    sys.exit("rex: no server is running")
if args[:1] == ["ls"]:
    print(json.dumps({"sessions": [{"session_id": s["session_id"]} for s in sessions]}))
elif args[:2] == ["block", "ls"]:
    sid = args[args.index("-s") + 1]
    s = next(s for s in sessions if s["session_id"] == sid)
    print(json.dumps({"blocks": [{k: b[k] for k in ("block_id", "creator_name")} for b in s["blocks"]]}))
elif args[:2] == ["block", "call"]:
    sid = args[args.index("-s") + 1]
    bid = args[args.index("-b") + 1]
    s = next(s for s in sessions if s["session_id"] == sid)
    b = next(b for b in s["blocks"] if b["block_id"] == bid)
    print(json.dumps(b["process"]))
EOF
chmod +x "$tmp/bin/hc" "$tmp/bin/rex"
echo '[]' > "$tmp/herdr.json"
echo '[]' > "$tmp/rex.json"
export PATH="$tmp/bin:$PATH"
unset REX_BIN_DIR

# A real remote, so "pushed" and "merged" mean what they mean in a clone.
git init -q --bare -b main "$tmp/origin.git"
git_q init -q -b main "$tmp/seed"
git_q -C "$tmp/seed" commit -q --allow-empty -m init
git_q -C "$tmp/seed" remote add origin "$tmp/origin.git"
git_q -C "$tmp/seed" push -q origin main
repo="$tmp/repo"
git clone -q "$tmp/origin.git" "$repo"

# Work that landed: committed on its own branch, and that commit is now on the
# default branch. Note the commit -- a branch created off main and never
# committed to is NOT this shape, it is the shape of a checkout nobody has
# started yet, and wt-fresh below covers that case.
git_q -C "$repo" worktree add -q "$tmp/wt-merged" -b feat/merged main
git_q -C "$tmp/wt-merged" commit -q --allow-empty -m merged-work
git_q -C "$tmp/wt-merged" push -q origin feat/merged:main

# Created and not yet worked in: no commits of its own, sitting exactly where it
# was branched from. Ancestry cannot tell this from a merged branch -- it is
# trivially contained in its own base -- which is how a live checkout with an
# agent in it used to be deleted along with its branch. It must survive.
git_q -C "$repo" worktree add -q "$tmp/wt-fresh" -b feat/fresh main

# Pushed to its own upstream with nothing merged: the shape of an open PR. The
# agent that opened it is still committing to it, so this one has to survive.
git_q -C "$repo" worktree add -q "$tmp/wt-pushed" -b feat/pushed main
git_q -C "$tmp/wt-pushed" commit -q --allow-empty -m pushed
git_q -C "$tmp/wt-pushed" push -q -u origin feat/pushed

# A commit that exists on this disk and nowhere else.
git_q -C "$repo" worktree add -q "$tmp/wt-local" -b feat/local main
git_q -C "$tmp/wt-local" commit -q --allow-empty -m local-only

# Merged, but with an edit in it. The branch state says go; the tree says no.
git_q -C "$repo" worktree add -q "$tmp/wt-dirty" -b feat/dirty main
touch "$tmp/wt-dirty/scratch.txt"

out="$(cd "$repo" && bash "$cleanup" 2>&1)"

assert_contains "a merged worktree goes" "$out" "removed $tmp/wt-merged (feat/merged)"
assert_contains "a pushed but unmerged worktree stays" "$out" \
    "$tmp/wt-pushed: work that has not landed on main"
assert_contains "unmerged commits stay" "$out" \
    "$tmp/wt-local: commits that are on no remote — they exist nowhere else"
assert_contains "an edited worktree stays" "$out" "$tmp/wt-dirty: uncommitted changes"
assert_contains "a fresh worktree stays" "$out" \
    "$tmp/wt-fresh: no commits of its own — a fresh checkout is not finished work"
assert_contains "the main checkout stays" "$out" "$repo: the main checkout"

assert_eq "the merged worktree is gone" "$([ -e "$tmp/wt-merged" ] && echo present)" ""
assert_eq "the pushed worktree is still there" "$([ -e "$tmp/wt-pushed" ] && echo present)" "present"
assert_eq "the unmerged worktree is still there" "$([ -e "$tmp/wt-local" ] && echo present)" "present"
assert_eq "the fresh worktree is still there" "$([ -e "$tmp/wt-fresh" ] && echo present)" "present"
assert_eq "the fresh branch survives" \
    "$(git -C "$repo" branch --list feat/fresh --format='%(refname:short)')" "feat/fresh"
assert_eq "the branch goes with the worktree" \
    "$(git -C "$repo" branch --list feat/merged)" ""
assert_eq "the pushed branch survives" \
    "$(git -C "$repo" branch --list feat/pushed --format='%(refname:short)')" "feat/pushed"
assert_eq "the unmerged branch survives" \
    "$(git -C "$repo" branch --list feat/local --format='%(refname:short)')" "feat/local"

# --dry-run has to agree with the run it stands in for, and change nothing.
#  Branched from the fetched remote, not local main: earlier fixtures have
#  already moved origin/main, and a branch cut from a stale local main cannot
#  land on it.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-dry" -b feat/dry origin/main
git_q -C "$tmp/wt-dry" commit -q --allow-empty -m dry-work
git_q -C "$tmp/wt-dry" push -q origin feat/dry:main
out="$(cd "$repo" && bash "$cleanup" --dry-run 2>&1)"
assert_contains "dry-run names what it would remove" "$out" "would remove $tmp/wt-dry (feat/dry)"
assert_eq "dry-run removes nothing" "$([ -e "$tmp/wt-dry" ] && echo present)" "present"

# Run from inside a worktree that is otherwise a clean candidate: removing the
# ground you are standing on is how an agent loses the rest of its session.
out="$(cd "$tmp/wt-dry" && bash "$cleanup" 2>&1)"
assert_contains "the worktree you are in stays" "$out" "$tmp/wt-dry: you are working in it"
assert_eq "and is still there" "$([ -e "$tmp/wt-dry" ] && echo present)" "present"

# --self is the end-of-session move, so it answers to the same rules: an
# unmerged current worktree stays exactly as it would without the flag.
out="$(cd "$tmp/wt-local" && bash "$cleanup" --self 2>&1)"
assert_contains "--self refuses unmerged work" "$out" \
    "$tmp/wt-local: commits that are on no remote — they exist nowhere else"
assert_eq "and leaves it there" "$([ -e "$tmp/wt-local" ] && echo present)" "present"

out="$(cd "$tmp/wt-dirty" && bash "$cleanup" --self 2>&1)"
assert_contains "--self refuses an edited worktree" "$out" "$tmp/wt-dirty: uncommitted changes"
assert_eq "and leaves it there" "$([ -e "$tmp/wt-dirty" ] && echo present)" "present"

# wt-dry is gone by now: the two runs above swept it up as an ordinary merged
# worktree, which is right — being spared is a property of being the one you are
# standing in, not of the directory itself.
assert_eq "a merged worktree goes once you leave it" \
    "$([ -e "$tmp/wt-dry" ] && echo present)" ""

# The current worktree is judged after every other one, because removing it
# invalidates the directory the script is standing in.
#  Branched from the fetched remote, not local main: earlier fixtures have
#  already moved origin/main, and a branch cut from a stale local main cannot
#  land on it.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-self" -b feat/self origin/main
git_q -C "$tmp/wt-self" commit -q --allow-empty -m self-work
git_q -C "$tmp/wt-self" push -q origin feat/self:main
out="$(cd "$tmp/wt-self" && bash "$cleanup" --dry-run --self 2>&1)"
assert_contains "--self names the current worktree" "$out" "would remove $tmp/wt-self (feat/self)"
#  The last VERDICT, not the last line: the run ends with the post-cleanup hook
#  and the summary, so counting back from the bottom would be measuring those.
assert_contains "--self weighs it last" \
    "$(printf '%s\n' "$out" | grep -E '^(keep|would remove|removed) ' | tail -1)" \
    "would remove $tmp/wt-self"
assert_eq "--self honours dry-run" "$([ -e "$tmp/wt-self" ] && echo present)" "present"

out="$(cd "$tmp/wt-self" && bash "$cleanup" --self 2>&1)"
assert_contains "--self removes a merged current worktree" "$out" \
    "removed $tmp/wt-self (feat/self)"
assert_contains "--self says the shell is now nowhere" "$out" "cd $repo"
assert_eq "the current worktree is gone" "$([ -e "$tmp/wt-self" ] && echo present)" ""
assert_eq "its branch went with it" "$(git -C "$repo" branch --list feat/self)" ""

# Gitignored data/ and outputs/ directories are wiped by `git worktree remove`
# without showing up in `git status --porcelain`; a merged worktree holding data
# must be kept.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-data" -b feat/data origin/main
printf '/data/\n' > "$tmp/wt-data/.gitignore"
git_q -C "$tmp/wt-data" add .gitignore
git_q -C "$tmp/wt-data" commit -q -m "ignore data"
git_q -C "$tmp/wt-data" push -q origin feat/data:main
mkdir -p "$tmp/wt-data/data"
echo "precious-recording" > "$tmp/wt-data/data/run.bag"
out="$(cd "$repo" && bash "$cleanup" 2>&1)"
assert_contains "a merged worktree with gitignored data/ stays" "$out" \
    "$tmp/wt-data: non-empty data/ directory — move or delete it first"
assert_eq "the data file survives" "$(cat "$tmp/wt-data/data/run.bag")" "precious-recording"
rm -rf "$tmp/wt-data/data"

# The worktree skill puts new worktrees in one folder beside the primary
# checkout. The folder goes with its last worktree, and not before.
container="${repo}__worktrees"
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$container/feat-landed" -b feat/landed origin/main
git_q -C "$container/feat-landed" commit -q --allow-empty -m landed-work
git_q -C "$container/feat-landed" push -q origin feat/landed:main
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$container/feat-wip" -b feat/wip origin/main
git_q -C "$container/feat-wip" commit -q --allow-empty -m wip-work
git_q -C "$container/feat-wip" push -q origin feat/wip:main
touch "$container/feat-wip/scratch.txt"
out="$(cd "$repo" && bash "$cleanup" 2>&1)"
assert_contains "a merged worktree in the folder goes" "$out" \
    "removed $container/feat-landed (feat/landed)"
assert_contains "an edited worktree in the folder stays" "$out" \
    "$container/feat-wip: uncommitted changes"
assert_eq "the folder stays while it holds a worktree" \
    "$([ -d "$container" ] && echo present)" "present"

rm "$container/feat-wip/scratch.txt"
out="$(cd "$repo" && bash "$cleanup" --dry-run 2>&1)"
assert_eq "dry-run names the folder its last worktree would leave empty" \
    "$(printf '%s\n' "$out" | grep -Fx "would remove $container")" "would remove $container"
assert_eq "dry-run leaves the folder" "$([ -d "$container" ] && echo present)" "present"

# --self is how /land retires the last worktree, from inside it.
out="$(cd "$container/feat-wip" && bash "$cleanup" --self 2>&1)"
assert_eq "the last worktree takes the folder with it" \
    "$(printf '%s\n' "$out" | grep -Fx "removed $container")" "removed $container"
assert_eq "the folder is gone" "$([ -e "$container" ] && echo present)" ""

# A program left running in a merged worktree, in no terminal: a dev server
# started in the background. Its files are the ones that would go.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-server" -b feat/server origin/main
git_q -C "$tmp/wt-server" commit -q --allow-empty -m server-work
git_q -C "$tmp/wt-server" push -q origin feat/server:main
mkdir "$tmp/wt-server/src"
# Each runs until its fifo is closed.
mkfifo "$tmp/server-stop" "$tmp/bazel-stop"
(cd "$tmp/wt-server/src" && exec cat "$tmp/server-stop") &
server=$!
exec 7> "$tmp/server-stop"
out="$(cd "$repo" && bash "$cleanup" 2>&1)"
assert_contains "a worktree a program is running in stays" "$out" \
    "$tmp/wt-server: cat (pid $server) is still running in it"
out="$(cd "$tmp/wt-server" && bash "$cleanup" --self 2>&1)"
assert_contains "--self keeps it while a program from elsewhere runs in it" "$out" \
    "$tmp/wt-server: cat (pid $server) is still running in it"
echo "[{\"address\": \"t8\", \"pid\": $$, \"labels\": {}, \"foreground\": {\"cwd\": \"$repo\"}}]" > "$tmp/herdr.json"
out="$(cd "$tmp/wt-server" && bash "$cleanup" --self --dry-run 2>&1)"
assert_contains "--self waives programs started from its own terminal" "$out" \
    "would remove $tmp/wt-server (feat/server)"
echo '[]' > "$tmp/herdr.json"
exec 7>&-
wait "$server"

# Bazel's server stays in the workspace for hours after a build.
(cd "$tmp/wt-server" && exec -a "bazel(wt-server)" cat "$tmp/bazel-stop") &
exec 7> "$tmp/bazel-stop"
out="$(cd "$repo" && bash "$cleanup" 2>&1)"
assert_contains "an idle Bazel server keeps nothing" "$out" "removed $tmp/wt-server (feat/server)"
exec 7>&-
wait "$!"

# A Herdr terminal is in a worktree when the program it runs is (its foreground
# cwd; the top-level cwd is only where it started), or when the worktree helper
# labeled it with the checkout its agent moved to. Either keeps merged work while
# the terminal is live: removing it leaves that agent nowhere to run commands.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-herdr" -b feat/herdr origin/main
git_q -C "$tmp/wt-herdr" commit -q --allow-empty -m herdr-work
git_q -C "$tmp/wt-herdr" push -q origin feat/herdr:main
mkdir "$tmp/wt-herdr/src"
# A live terminal: address, pid of its program, where that runs, agent_dir label.
herdr_terminal() {
    printf '{"address": "%s", "pid": %s, "cwd": "%s", "foreground": {"cwd": "%s"}, "labels": {"agent_dir": "%s"}}' \
        "$1" "$2" "$repo" "$3" "$4"
}
# One that finished after the listing: hc reports no foreground for it.
finished='{"address": "t8", "state": "finished", "cwd": "/x", "labels": {}}'
echo "[$(herdr_terminal t9 999999 "$tmp/wt-herdr/src" ""), $finished]" > "$tmp/herdr.json"
out="$(cd "$repo" && bash "$cleanup" 2>&1)"
assert_contains "a worktree a Herdr terminal's program is in stays" "$out" \
    "$tmp/wt-herdr: Herdr terminal t9 (pid 999999) is still in it"
echo "[$(herdr_terminal t9 999999 "$repo" "$tmp/wt-herdr")]" > "$tmp/herdr.json"
out="$(cd "$repo" && bash "$cleanup" 2>&1)"
assert_contains "so does one a Herdr agent's label names" "$out" \
    "$tmp/wt-herdr: Herdr terminal t9 (pid 999999) is still in it"
# This test's shell stands in for the agent: cleanup runs below it, as it runs
# below the agent whose terminal asks for --self.
echo "[$(herdr_terminal t9 $$ "$tmp/wt-herdr" "$tmp/wt-herdr")]" > "$tmp/herdr.json"
out="$(cd "$tmp/wt-herdr" && bash "$cleanup" --self --dry-run 2>&1)"
assert_contains "--self retires the worktree its own terminal is in" "$out" \
    "would remove $tmp/wt-herdr (feat/herdr)"
# A shell opened beside the agent starts where the agent is.
echo "[$(herdr_terminal t9 $$ "$tmp/wt-herdr" "$tmp/wt-herdr"), $(herdr_terminal t10 999998 "$tmp/wt-herdr" "")]" \
    > "$tmp/herdr.json"
out="$(cd "$tmp/wt-herdr" && bash "$cleanup" --self --dry-run 2>&1)"
assert_contains "--self keeps it while another terminal is in it" "$out" \
    "$tmp/wt-herdr: Herdr terminal t10 (pid 999998) is still in it"
rm "$tmp/herdr.json"
out="$(cd "$repo" && bash "$cleanup" 2>&1)"
assert_contains "with no Herdr core running, it goes" "$out" "removed $tmp/wt-herdr (feat/herdr)"
echo '[]' > "$tmp/herdr.json"

# Rex blocks work the same way: foreground/child cwd or the worktree helper's
# recorded agent-dirs entry keeps merged work while the block is live.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-rex" -b feat/rex origin/main
git_q -C "$tmp/wt-rex" commit -q --allow-empty -m rex-work
git_q -C "$tmp/wt-rex" push -q origin feat/rex:main
mkdir -p "$tmp/wt-rex/src" "$tmp/rex-home/.agents/rex/agent-dirs"
rex_block() {
    printf '{"block_id": "%s", "creator_name": "com.superlogical.terminal", "process": {"last_exit": null, "child": {"pid": %s, "cwd": "%s"}, "foreground": {"pid": %s, "cwd": "%s"}}}' \
        "$1" "$2" "$3" "$2" "$4"
}
rex_exited='{"block_id": "block:b8", "creator_name": "com.superlogical.terminal", "process": {"last_exit": {"exit_code": 0}, "child": {"pid": 999997, "cwd": "/x"}}}'
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$(rex_block block:b9 999999 "$repo" "$tmp/wt-rex/src"), $rex_exited]}]" > "$tmp/rex.json"
out="$(cd "$repo" && HOME="$tmp/rex-home" bash "$cleanup" 2>&1)"
assert_contains "a worktree a Rex block's foreground process is in stays" "$out" \
    "$tmp/wt-rex: Rex block block:b9 (pid 999999) is still in it"
printf '%s\n' "$tmp/wt-rex" > "$tmp/rex-home/.agents/rex/agent-dirs/block:b9"
printf '%s\n' "$tmp/wt-rex" > "$tmp/rex-home/.agents/rex/agent-dirs/block:stale"
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$(rex_block block:b9 999999 "$repo" "$repo")]}]" > "$tmp/rex.json"
out="$(cd "$repo" && HOME="$tmp/rex-home" bash "$cleanup" 2>&1)"
assert_contains "so does one a Rex block's recorded agent_dir names" "$out" \
    "$tmp/wt-rex: Rex block block:b9 (pid 999999) is still in it"
assert_eq "stale Rex agent-dir records for closed blocks are pruned" \
    "$([ -e "$tmp/rex-home/.agents/rex/agent-dirs/block:stale" ] && echo present)" ""
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$(rex_block block:b9 $$ "$tmp/wt-rex" "$tmp/wt-rex")]}]" > "$tmp/rex.json"
out="$(cd "$tmp/wt-rex" && HOME="$tmp/rex-home" bash "$cleanup" --self --dry-run 2>&1)"
assert_contains "--self retires the worktree its own Rex block is in" "$out" \
    "would remove $tmp/wt-rex (feat/rex)"
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$(rex_block block:b9 $$ "$tmp/wt-rex" "$tmp/wt-rex"), $(rex_block block:b10 999998 "$tmp/wt-rex" "$tmp/wt-rex")]}]" > "$tmp/rex.json"
out="$(cd "$tmp/wt-rex" && HOME="$tmp/rex-home" bash "$cleanup" --self --dry-run 2>&1)"
assert_contains "--self keeps it while another Rex block is in it" "$out" \
    "$tmp/wt-rex: Rex block block:b10 (pid 999998) is still in it"

# On macOS child is root /usr/bin/login with no cwd and the shell lives in ancestors.
rex_macos_block='{"block_id": "block:b11", "creator_name": "com.superlogical.terminal", "process": {"last_exit": null, "child": {"pid": 999996, "name": "login"}, "foreground": {"pid": 999995, "name": "sudo"}, "ancestors": [{"pid": 999994, "name": "zsh", "cwd": "'"$tmp/wt-rex"'"}, {"pid": 999996, "name": "login"}]}}'
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$rex_macos_block]}]" > "$tmp/rex.json"
out="$(cd "$repo" && HOME="$tmp/rex-home" bash "$cleanup" 2>&1)"
assert_contains "a worktree a Rex block's ancestor shell is in stays" "$out" \
    "$tmp/wt-rex: Rex block block:b11 (pid 999995) is still in it"

# Outside a Rex terminal on macOS, REX_BIN_DIR is unset and rex lives inside the
# bundled Rex Server.app rather than on PATH. Isolate system tools into a
# scratch bin dir rather than dropping /usr/bin (which holds rex on Linux).
macos_rex_home="$tmp/rex-macos-home"
macos_rex_dir="$macos_rex_home/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
mkdir -p "$macos_rex_dir" "$tmp/bin-no-rex"
cp "$tmp/bin/hc" "$tmp/bin-no-rex/hc"
cp "$tmp/bin/rex" "$macos_rex_dir/rex"
for cmd in sh bash env python3 git ps; do
    ln -sf "$(command -v "$cmd")" "$tmp/bin-no-rex/$cmd"
done
out="$(cd "$repo" && HOME="$macos_rex_home" PATH="$tmp/bin-no-rex" bash "$cleanup" 2>&1)"
assert_contains "cleanup finds macOS bundled rex when PATH and REX_BIN_DIR omit it" "$out" \
    "$tmp/wt-rex: Rex block block:b11 (pid 999995) is still in it"

# An agent launched in the primary checkout records its worktree in agent-dirs.
# --self run from the primary checkout still waives its own block (and clears
# the recorded pointer once gone) while keeping a worktree held by another block.
printf '%s\n' "$tmp/wt-rex" > "$tmp/rex-home/.agents/rex/agent-dirs/block:b9"
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$(rex_block block:b9 $$ "$repo" "$repo"), $(rex_block block:b10 999998 "$tmp/wt-rex" "$tmp/wt-rex")]}]" > "$tmp/rex.json"
out="$(cd "$repo" && HOME="$tmp/rex-home" REX_BLOCK=block:b9 bash "$cleanup" --self --dry-run 2>&1)"
assert_contains "--self from primary still keeps a worktree another Rex block holds" "$out" \
    "$tmp/wt-rex: Rex block block:b10 (pid 999998) is still in it"
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$(rex_block block:b9 $$ "$repo" "$repo")]}]" > "$tmp/rex.json"
out="$(cd "$repo" && HOME="$tmp/rex-home" REX_BLOCK=block:b9 bash "$cleanup" --self 2>&1)"
assert_contains "--self from primary retires the worktree its own Rex agent_dir names" "$out" \
    "removed $tmp/wt-rex (feat/rex)"
assert_eq "and unlinks its own Rex agent-dir record" \
    "$([ -e "$tmp/rex-home/.agents/rex/agent-dirs/block:b9" ] && echo present)" ""

# Under a shared Codex daemon, the Rex TUI block's PID is not an ancestor of
# cleanup. --self --rex-block waives that resolved block and its live process
# while still keeping a worktree held by another Rex block.
out="$(cd "$repo" && bash "$cleanup" --rex-block block:b9 2>&1)"
assert_eq "--rex-block without --self fails cleanly" "$?" "1"
assert_contains "--rex-block without --self explains why" "$out" "--rex-block requires --self"

git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-daemon" -b feat/daemon origin/main
git_q -C "$tmp/wt-daemon" commit -q --allow-empty -m daemon-work
git_q -C "$tmp/wt-daemon" push -q origin feat/daemon:main
mkfifo "$tmp/tui-stop"
(cd "$tmp/wt-daemon" && exec cat "$tmp/tui-stop") &
tui_pid=$!
exec 8> "$tmp/tui-stop"
printf '%s\n' "$tmp/wt-daemon" > "$tmp/rex-home/.agents/rex/agent-dirs/block:ours"
printf '%s\n' "$repo" > "$tmp/rex-home/.agents/rex/agent-dirs/block:stale"
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$(rex_block block:ours "$tui_pid" "$tmp/wt-daemon" "$tmp/wt-daemon"), $(rex_block block:stale 999997 "$repo" "$repo")]}]" > "$tmp/rex.json"
out="$(cd "$tmp/wt-daemon" && HOME="$tmp/rex-home" REX_BLOCK=block:stale bash "$cleanup" --self --dry-run 2>&1)"
assert_contains "without --rex-block, a non-ancestor Rex block keeps the worktree" "$out" \
    "$tmp/wt-daemon: Rex block block:ours (pid $tui_pid) is still in it"
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$(rex_block block:ours "$tui_pid" "$tmp/wt-daemon" "$tmp/wt-daemon"), $(rex_block block:other 999998 "$tmp/wt-daemon" "$tmp/wt-daemon")]}]" > "$tmp/rex.json"
out="$(cd "$tmp/wt-daemon" && HOME="$tmp/rex-home" REX_BLOCK=block:stale bash "$cleanup" --self --rex-block block:ours --dry-run 2>&1)"
assert_contains "--self --rex-block still keeps a worktree another Rex block holds" "$out" \
    "$tmp/wt-daemon: Rex block block:other (pid 999998) is still in it"
echo "[{\"session_id\": \"session:s1\", \"blocks\": [$(rex_block block:ours "$tui_pid" "$tmp/wt-daemon" "$tmp/wt-daemon"), $(rex_block block:stale 999997 "$repo" "$repo")]}]" > "$tmp/rex.json"
out="$(cd "$tmp/wt-daemon" && HOME="$tmp/rex-home" REX_BLOCK=block:stale bash "$cleanup" --self --rex-block block:ours 2>&1)"
assert_contains "--self --rex-block retires the worktree its non-ancestor Rex TUI holds" "$out" \
    "removed $tmp/wt-daemon (feat/daemon)"
assert_eq "--self --rex-block unlinks the resolved block's agent-dir record" \
    "$([ -e "$tmp/rex-home/.agents/rex/agent-dirs/block:ours" ] && echo present)" ""
assert_eq "--self --rex-block leaves an unrelated REX_BLOCK's agent-dir record alone" \
    "$([ -e "$tmp/rex-home/.agents/rex/agent-dirs/block:stale" ] && echo present)" "present"
rm -f "$tmp/rex-home/.agents/rex/agent-dirs/block:stale"
exec 8>&-
wait "$tui_pid"

git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-rex-nosrv" -b feat/rex-nosrv origin/main
git_q -C "$tmp/wt-rex-nosrv" commit -q --allow-empty -m rex-nosrv-work
git_q -C "$tmp/wt-rex-nosrv" push -q origin feat/rex-nosrv:main
rm "$tmp/rex.json"
out="$(cd "$repo" && HOME="$tmp/rex-home" bash "$cleanup" 2>&1)"
assert_contains "with no Rex server running, it goes" "$out" "removed $tmp/wt-rex-nosrv (feat/rex-nosrv)"
echo '[]' > "$tmp/rex.json"

# GitHub squash-merges after an "Update branch" merge commit: headRefOid on the
# PR points at GitHub's server-side merge commit, not the local branch tip,
# while the local branch commit is still recorded in the PR's commits[] list.
# Also test a stacked branch folded into a subsequent squash-merged PR, and a
# primary repo with a stale core.bare=true config that still has tools/cleanup-hook.sh.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-squash" -b feat/squash origin/main
git_q -C "$tmp/wt-squash" commit -q --allow-empty -m "feat: squash work"
squash_oid="$(git -C "$tmp/wt-squash" rev-parse HEAD)"

git_q -C "$repo" worktree add -q "$tmp/wt-folded" -b feat/folded origin/main
git_q -C "$tmp/wt-folded" commit -q --allow-empty -m "feat: folded step"
folded_oid="$(git -C "$tmp/wt-folded" rev-parse HEAD)"

# Simulate the squash commit landing on origin/main with a (#42) suffix.
git_q -C "$tmp/seed" pull -q origin main
git_q -C "$tmp/seed" commit -q --allow-empty -m "feat: folded step (#42)"
git_q -C "$tmp/seed" push -q origin main

mkdir -p "$tmp/bin" "$repo/tools"
cat > "$repo/tools/cleanup-hook.sh" <<'EOF'
#!/bin/bash
echo "hook-executed"
EOF
chmod +x "$repo/tools/cleanup-hook.sh"
git -C "$repo" config core.bare true

cat > "$tmp/bin/gh" <<EOF
#!/bin/bash
if [ "\$1 \$2" = "auth status" ]; then exit 0; fi
if [ "\$1 \$2" = "pr list" ]; then
    cat <<JSON
[
  {
    "number": 41,
    "state": "MERGED",
    "headRefName": "feat/squash",
    "headRefOid": "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef",
    "title": "feat: squash work",
    "commits": [{"oid": "$squash_oid", "messageHeadline": "feat: squash work"}]
  },
  {
    "number": 42,
    "state": "MERGED",
    "headRefName": "pr/stacked-bundle",
    "headRefOid": "cafebabecafebabecafebabecafebabecafebabe",
    "title": "feat: stacked bundle",
    "commits": [{"oid": "$folded_oid", "messageHeadline": "feat: folded step"}]
  }
]
JSON
    exit 0
fi
exit 1
EOF
chmod +x "$tmp/bin/gh"

out="$(cd "$repo" && PATH="$tmp/bin:$PATH" bash "$cleanup" 2>&1)"
assert_contains "squash-merged PR after GitHub branch update goes" "$out" \
    "removed $tmp/wt-squash (feat/squash)"
assert_contains "folded stacked branch whose commit is in a merged PR goes" "$out" \
    "removed $tmp/wt-folded (feat/folded)"
assert_contains "cleanup-hook runs even if core.bare was left true on a non-bare primary" "$out" \
    "hook-executed"

test_result
