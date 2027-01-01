#!/bin/bash
set -uo pipefail

# Run the land skill's close_terminal.sh under stub tmux, hc, rex and codex
# that log what they are asked to do. Each stub reports its pane, terminal, or
# block as one of this script's ancestors, near (its parent) or far (this
# test), or as a process that is no ancestor at all, the way an inherited
# TMUX_PANE, HC_TERMINAL_ID, or REX_BLOCK points somewhere else.

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

close="$ROOT/skills/land/scripts/close_terminal.sh"
retire="$ROOT/skills/land/scripts/retire_and_close.sh"
tmp="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/bin"

# End the simulated process tree here, even when the suite itself runs under
# a real Codex daemon. All PIDs up to and including this test remain real.
cat > "$tmp/bin/ps" <<EOF
#!/bin/bash
if [[ "\$*" == "-o ppid= -p $$" ]]; then echo 1; else exec "$(command -v ps)" "\$@"; fi
EOF
chmod +x "$tmp/bin/ps"

# Resolve near/far/none to a pid when the stub is asked, after the parent that
# "near" names has written its pid.
cat > "$tmp/pid_of" <<EOF
#!/bin/bash
case "\$(cat "$tmp/\$1")" in
    near) cat "$tmp/near" ;;
    far) echo $$ ;;
    *) echo 999999 ;;
esac
EOF
cat > "$tmp/bin/tmux" <<EOF
#!/bin/bash
echo "tmux \$*" >> "$tmp/log"
[[ "\$1" == display-message ]] && bash "$tmp/pid_of" tmux_is
exit 0
EOF
# run executes the helper at once, so its kill and rm land in the log too.
cat > "$tmp/bin/hc" <<EOF
#!/bin/bash
echo "hc \$*" >> "$tmp/log"
case "\$1" in
    ls) echo '{"terminals": []}' ;;
    get) printf '{"pid": %s}\n' "\$(bash "$tmp/pid_of" herdr_is)" ;;
    run) while [[ "\$1" != -- ]]; do shift; done; shift; "\$@" ;;
esac
exit 0
EOF
# session.new_block executes the detached helper command at once, so its block
# close and post-close archive land in the log in order.
cat > "$tmp/bin/rex" <<EOF
#!/bin/bash
pwd >/dev/null 2>&1 || { echo "rex: getcwd failed" >&2; exit 1; }
echo "rex \$*" >> "$tmp/log"
[[ "\${1:-}" == --autostart=false ]] && shift
case "\${1:-} \${2:-}" in
    "ls --json"|"ls ")
        if [[ -d "$tmp/screens" ]]; then
            echo '{"sessions": [{"session_id": "session:s1"}]}'
        else
            echo '{"sessions": []}'
        fi
        ;;
    "block ls")
        if [[ "\$*" == "block ls --all --quiet --short=false" ]]; then
            cat "$tmp/screens/blocks"
        elif [[ "\$*" == *"--json"* && -d "$tmp/screens" ]]; then
            python3 -c '
import json, sys
blocks = [line.strip() for line in open(sys.argv[1]) if line.strip()]
print(json.dumps({"blocks": [{"block_id": b, "creator_name": "com.superlogical.terminal"} for b in blocks]}))
' "$tmp/screens/blocks"
        else
            exit 1
        fi
        ;;
    "block call")
        if [[ -d "$tmp/screens" ]]; then
            case "\$7" in
                process) cat "$tmp/screens/\$6.process" ;;
                format)
                    [[ "\$8" == *'"tag":"active"'* ]] || exit 1
                    if [[ -f "$tmp/screens/\$6.next-process" ]]; then
                        mv "$tmp/screens/\$6.next-process" "$tmp/screens/\$6.process"
                    fi
                    cat "$tmp/screens/\$6.format"
                    ;;
            esac
            exit
        elif [[ -e "$tmp/rex_fail" ]]; then
            echo "server unreachable" >&2
            exit 1
        elif [[ -e "$tmp/rex_ancestor_only" ]]; then
            printf '{"child": {"pid": 999996}, "ancestors": [{"pid": %s}, {"pid": 999996}]}\n' "\$(bash "$tmp/pid_of" rex_is)"
        elif [[ -e "$tmp/rex_foreground_only" ]]; then
            printf '{"child": {"pid": 999996}, "foreground": {"pid": %s}}\n' "\$(bash "$tmp/pid_of" rex_is)"
        else
            printf '{"child": {"pid": %s}}\n' "\$(bash "$tmp/pid_of" rex_is)"
        fi
        ;;
    "api call")
        shift 2
        while [[ "\${1:-}" == -* ]]; do shift 2; done
        method="\$1"; payload="\$2"
        if [[ "\$method" == session.new_block ]]; then
            python3 -c '
import json, subprocess, sys
cmd = json.loads(sys.argv[1])["options"]["command"]
subprocess.run(cmd, check=True)
' "\$payload"
        fi
        ;;
esac
exit 0
EOF
cat > "$tmp/bin/codex" <<EOF
#!/bin/bash
echo "codex \$*" >> "$tmp/log"
EOF
# The agent between the terminal and the script, named the way ps reports it on
# both Linux (comm = basename) and macOS (comm = executable path).
mkdir -p "$tmp/claude" "$tmp/codex"
ln -s "$(command -v bash)" "$tmp/claude/claude"
ln -s "$(command -v bash)" "$tmp/codex/codex"
chmod +x "$tmp/bin/tmux" "$tmp/bin/hc" "$tmp/bin/rex" "$tmp/bin/codex"

# close_with <tmux: near|far|none|unset> <herdr: near|far|none|unset> <rex: near|far|none|unset> <agent: claude|codex>
# Every agent carries a CODEX_THREAD_ID, as any agent started from Codex does.
close_with() {
    local -a env=(HOME="$tmp" PATH="$tmp/bin:$PATH" CODEX_THREAD_ID=thread-1)
    [[ "$1" != unset ]] && env+=(TMUX_PANE=%7)
    [[ "$2" != unset ]] && env+=(HC_TERMINAL_ID=t9)
    [[ "$3" != unset ]] && env+=(REX_BLOCK=block:b9)
    echo "$1" > "$tmp/tmux_is"
    echo "$2" > "$tmp/herdr_is"
    echo "$3" > "$tmp/rex_is"
    : > "$tmp/log"
    # shellcheck disable=SC2016 # Expanded by the intermediate bash.
    env -i "${env[@]}" bash -c 'echo $$ > "$1"; "$2" -c "bash \"\$1\"; exit \$?" _ "$3"' _ "$tmp/near" "$tmp/$4/$4" "$close" 2>&1
}

close_with near unset unset claude >/dev/null
assert_eq "an agent in tmux exits cleanly" "$?" "0"
assert_contains "it kills its own pane" "$(< "$tmp/log")" "tmux kill-pane -t %7"

close_with unset near unset claude >/dev/null
assert_eq "an agent in Herdr exits cleanly" "$?" "0"
herdr_log="$(< "$tmp/log")"
assert_contains "it stops Herdr putting a shell in its place" "$herdr_log" "hc keep t9 --off"
assert_contains "it starts the helper outside its own process tree" "$herdr_log" "hc run --bg --no-parent --rm"
assert_contains "the helper ends its terminal" "$herdr_log" "kill t9"
assert_contains "and then removes it" "$herdr_log" "rm t9"

close_with unset unset near claude >/dev/null
assert_eq "an agent in Rex exits cleanly" "$?" "0"
rex_log="$(< "$tmp/log")"
assert_contains "it starts the helper in a detached Rex block" "$rex_log" "api call -s block:b9 session.new_block"
assert_contains "the helper closes its Rex block" "$rex_log" "block close -s block:b9 block:b9"
assert_not_contains "a non-Codex agent in Rex archives nothing" "$rex_log" "archive"

close_with far near unset claude >/dev/null
assert_not_contains "a Herdr core's inherited tmux pane survives" "$(< "$tmp/log")" "kill-pane"
assert_contains "the nearer Herdr terminal closes" "$(< "$tmp/log")" "kill t9"

close_with near far unset claude >/dev/null
assert_contains "tmux run inside Herdr closes its pane" "$(< "$tmp/log")" "tmux kill-pane -t %7"
assert_not_contains "and leaves the Herdr terminal alone" "$(< "$tmp/log")" "kill t9"

close_with far unset near claude >/dev/null
assert_not_contains "a Rex block's inherited tmux pane survives" "$(< "$tmp/log")" "kill-pane"
assert_contains "the nearer Rex block closes" "$(< "$tmp/log")" "block close -s block:b9 block:b9"

close_with near unset far claude >/dev/null
assert_contains "tmux run inside Rex closes its pane" "$(< "$tmp/log")" "tmux kill-pane -t %7"
assert_not_contains "and leaves the Rex block alone" "$(< "$tmp/log")" "block close"

out="$(close_with none unset unset claude)"
assert_eq "a pane that is not this agent's is not closed" "$?" "1"
assert_not_contains "nothing is killed" "$(< "$tmp/log")" "kill"
assert_contains "it says so" "$out" "no tmux pane, Herdr terminal, or Rex block"

out="$(close_with unset unset none claude)"
assert_eq "a Rex block that is not this agent's is not closed" "$?" "1"
assert_not_contains "no Rex block is closed" "$(< "$tmp/log")" "block close"
assert_contains "it says so for Rex" "$out" "no tmux pane, Herdr terminal, or Rex block"

close_with unset near unset claude >/dev/null
assert_not_contains "an agent that only inherited CODEX_THREAD_ID archives nothing" \
    "$(< "$tmp/log")" "archive"

# Codex will not archive a thread mid-turn, so the archive must come after the
# agent has been ended, from the helper outside its process tree.
close_with unset near unset codex >/dev/null
assert_contains "a Codex agent in Herdr archives its session once ended" \
    "$(sed -n '/kill t9/,$p' "$tmp/log")" "codex archive thread-1"
close_with near unset unset codex >/dev/null
assert_contains "a Codex agent in tmux archives its session after the pane goes" \
    "$(< "$tmp/log")" "kill-pane -t %7; retry $tmp/bin/codex archive thread-1"
close_with unset unset near codex >/dev/null
assert_contains "a Codex agent in Rex archives its session after the block closes" \
    "$(sed -n '/block close -s block:b9/,$p' "$tmp/log")" "codex archive thread-1"

# A Codex process without CODEX_THREAD_ID must still close its Rex block cleanly.
echo unset > "$tmp/tmux_is"
echo unset > "$tmp/herdr_is"
echo near > "$tmp/rex_is"
: > "$tmp/log"
# shellcheck disable=SC2016 # Expanded by the intermediate bash.
env -i HOME="$tmp" PATH="$tmp/bin:$PATH" REX_BLOCK=block:b9 \
    bash -c 'echo $$ > "$1"; "$2" -c "bash \"\$1\"; exit \$?" _ "$3"' _ "$tmp/near" "$tmp/codex/codex" "$close" >/dev/null 2>&1
assert_eq "a Codex agent without CODEX_THREAD_ID still exits cleanly" "$?" "0"
assert_contains "and still closes its Rex block" "$(< "$tmp/log")" "block close -s block:b9 block:b9"
assert_not_contains "without archiving anything" "$(< "$tmp/log")" "archive"

# On macOS Rex installs its CLI inside the bundled Rex Server.app, so
# close_terminal.sh must still find it when PATH and REX_BIN_DIR omit it.
# Isolate system tools into a scratch bin dir rather than dropping /usr/bin,
# which also holds rex on Linux hosts that have the Rex package installed.
macos_rex_dir="$tmp/macos-home/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
mkdir -p "$macos_rex_dir" "$tmp/no-rex-sysbin"
cp "$tmp/bin/rex" "$macos_rex_dir/rex"
for cmd in sh bash ps python3 mktemp tr sed rm sleep cat dirname; do
    ln -sf "$(command -v "$cmd")" "$tmp/no-rex-sysbin/$cmd"
done
: > "$tmp/log"
# shellcheck disable=SC2016 # Expanded by the intermediate bash.
env -i HOME="$tmp/macos-home" PATH="$tmp/no-rex-sysbin" REX_BLOCK=block:b9 \
    bash -c 'echo $$ > "$1"; "$2" -c "bash \"\$1\"; exit \$?" _ "$3"' _ "$tmp/near" "$tmp/claude/claude" "$close" >/dev/null 2>&1
assert_eq "a Rex agent finds the macOS bundled rex when REX_BIN_DIR is unset" "$?" "0"
assert_contains "and closes its Rex block via that binary" "$(< "$tmp/log")" "block close -s block:b9 block:b9"

# After cleanup_worktrees.sh --self deletes the worktree, close_terminal.sh
# starts in a removed cwd; moving to HOME keeps rex from failing on getcwd().
deleted_dir="$tmp/deleted-wt"
mkdir -p "$deleted_dir"
echo unset > "$tmp/tmux_is"
echo unset > "$tmp/herdr_is"
echo near > "$tmp/rex_is"
: > "$tmp/log"
# shellcheck disable=SC2016 # Expanded by the intermediate bash.
(
    cd "$deleted_dir" || exit 1
    rmdir "$deleted_dir"
    env -i HOME="$tmp" PATH="$tmp/bin:$PATH" REX_BLOCK=block:b9 \
        bash -c 'echo $$ > "$1"; "$2" -c "bash \"\$1\"; exit \$?" _ "$3"' _ "$tmp/near" "$tmp/claude/claude" "$close"
) >/dev/null 2>&1
assert_eq "close_terminal succeeds in Rex even after its cwd is deleted" "$?" "0"
assert_contains "and closes its Rex block from the deleted cwd" "$(< "$tmp/log")" "block close -s block:b9 block:b9"

# On macOS child may be root /usr/bin/login while the shell sits in ancestors.
touch "$tmp/rex_ancestor_only"
close_with unset unset near claude >/dev/null
assert_eq "a Rex block matching via ancestors[].pid closes cleanly" "$?" "0"
assert_contains "and closes its Rex block via ancestors" "$(< "$tmp/log")" "block close -s block:b9 block:b9"
rm -f "$tmp/rex_ancestor_only"

touch "$tmp/rex_foreground_only"
close_with unset unset near claude >/dev/null
assert_eq "a Rex block matching via foreground.pid closes cleanly" "$?" "0"
assert_contains "and closes its Rex block via foreground.pid" "$(< "$tmp/log")" "block close -s block:b9 block:b9"
rm -f "$tmp/rex_foreground_only"

# Failures explain why: unreachable rex server vs plain SSH without REX_BLOCK.
touch "$tmp/rex_fail"
out="$(close_with unset unset near claude)"
assert_eq "a failing rex block call fails cleanly" "$?" "1"
assert_contains "it surfaces the rex block call error" "$out" "server unreachable"
rm -f "$tmp/rex_fail"

out="$(env -i HOME="$tmp" PATH="$tmp/bin:$PATH" SSH_CONNECTION="10.0.0.1 12345 10.0.0.2 22" bash "$close" 2>&1)"
assert_eq "a plain SSH session fails cleanly without closing anything" "$?" "1"
assert_contains "it names plain SSH in the diagnostic" "$out" "plain SSH session"

# The shared server lives under a different terminal from the TUI. Invoke a
# shell named codex with the daemon's argv, leaving this test (the tmux PID)
# above it. Closing must never fall through to the daemon's tmux pane.
cat > "$tmp/app-server" <<'EOF'
shift # --managed-daemon
bash "$CLOSE_SCRIPT" "$@"
exit $?
EOF
close_from_daemon() (
    cd "$tmp" || exit 1
    : > "$tmp/log"
    env -i HOME="$tmp" PATH="$tmp/bin:$PATH" CLOSE_SCRIPT="$close" CODEX_THREAD_ID=thread-1 \
        TMUX_PANE=%7 HC_TERMINAL_ID=t9 REX_BLOCK=block:stale \
        "$tmp/codex/codex" app-server --managed-daemon "$@" 2>&1
)
mkdir "$tmp/screens"
printf '%s\n' block:stale block:ours block:shell > "$tmp/screens/blocks"
echo '{"foreground":{"name":"codex","pid":123}}' > "$tmp/screens/block:ours.process"
echo '{"foreground":{"name":"codex","pid":124}}' > "$tmp/screens/block:stale.process"
echo '{"foreground":{"name":"bash","pid":125}}' > "$tmp/screens/block:shell.process"
echo '{"content":""}' > "$tmp/screens/block:stale.format"
echo far > "$tmp/tmux_is"
out="$(close_from_daemon)"
assert_eq "a detached Codex asks for a live Rex marker" "$?" "2"
marker="${out##*Rex close marker: }"
assert_contains "the marker identifies this close attempt" "$marker" "rex-land-"
assert_not_contains "the daemon's launch pane survives" "$(< "$tmp/log")" "kill-pane"
printf '{"content":"Closing %s"}\n' "$marker" > "$tmp/screens/block:shell.format"
echo '{"content":"another Codex session"}' > "$tmp/screens/block:ours.format"
out="$(close_from_daemon --rex-marker "$marker")"
assert_eq "a marker outside a foreground Codex screen does not count" "$?" "1"
assert_not_contains "no match closes nothing" "$(< "$tmp/log")" "block close"
printf '{"content":"Closing %s"}\n' "$marker" > "$tmp/screens/block:ours.format"
close_from_daemon --rex-marker "$marker" >/dev/null
assert_eq "the daemon closes a uniquely identified Rex TUI" "$?" "0"
assert_contains "the selected block, not the inherited block, closes" "$(< "$tmp/log")" "block close -s block:ours block:ours"
assert_not_contains "the inherited Rex block survives" "$(< "$tmp/log")" "block close -s block:stale"
assert_contains "Codex archives only after that block closes" \
    "$(sed -n '/^rex --autostart=false block close /,$p' "$tmp/log")" "codex archive thread-1"
cp "$tmp/screens/block:ours.format" "$tmp/screens/block:stale.format"
out="$(close_from_daemon --rex-marker "$marker")"
assert_eq "two Codex clients showing the same marker are ambiguous" "$?" "1"
assert_not_contains "neither mirrored client is closed" "$(< "$tmp/log")" "block close"
echo '{"content":""}' > "$tmp/screens/block:stale.format"
echo '{"foreground":{"name":"codex","pid":456}}' > "$tmp/screens/block:ours.next-process"
out="$(close_from_daemon --rex-marker "$marker")"
assert_eq "a replacement Codex process does not own the old screen" "$?" "1"
assert_not_contains "the replacement client survives" "$(< "$tmp/log")" "block close"

# End-to-end retire_and_close.sh: retires a merged linked worktree and closes
# the terminal, including under a shared Codex daemon where cleanup must waive
# the non-ancestor Rex TUI block resolved via the live screen marker.
git_q() { git -c user.email=t@t -c user.name=t "$@"; }
git init -q --bare -b main "$tmp/origin.git"
git_q init -q -b main "$tmp/seed"
git_q -C "$tmp/seed" commit -q --allow-empty -m init
git_q -C "$tmp/seed" remote add origin "$tmp/origin.git"
git_q -C "$tmp/seed" push -q origin main
repo="$tmp/repo"
git clone -q "$tmp/origin.git" "$repo"

# Normal Rex agent in a merged worktree: retires worktree and closes its block.
rm -rf "$tmp/screens"
git_q -C "$repo" worktree add -q "$tmp/wt-normal" -b feat/normal origin/main
git_q -C "$tmp/wt-normal" commit -q --allow-empty -m normal-work
git_q -C "$tmp/wt-normal" push -q origin feat/normal:main
echo unset > "$tmp/tmux_is"
echo unset > "$tmp/herdr_is"
echo near > "$tmp/rex_is"
: > "$tmp/log"
# shellcheck disable=SC2016 # Expanded by the intermediate bash.
(
    cd "$tmp/wt-normal" || exit 1
    env -i HOME="$tmp" PATH="$tmp/bin:$PATH" REX_BLOCK=block:b9 \
        bash -c 'echo $$ > "$1"; "$2" -c "bash \"\$1\"; exit \$?" _ "$3"' _ "$tmp/near" "$tmp/claude/claude" "$retire"
) >/dev/null 2>&1
assert_eq "retire_and_close exits cleanly for a normal Rex agent" "$?" "0"
assert_eq "retire_and_close removes the merged worktree" "$([ -e "$tmp/wt-normal" ] && echo present)" ""
assert_contains "and closes its Rex block" "$(< "$tmp/log")" "block close -s block:b9 block:b9"

# A dirty worktree stays open and never closes the terminal.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-dirty" -b feat/dirty origin/main
git_q -C "$tmp/wt-dirty" commit -q --allow-empty -m dirty-work
git_q -C "$tmp/wt-dirty" push -q origin feat/dirty:main
touch "$tmp/wt-dirty/untracked.txt"
: > "$tmp/log"
# shellcheck disable=SC2016 # Expanded by the intermediate bash.
out="$(
    cd "$tmp/wt-dirty" || exit 1
    env -i HOME="$tmp" PATH="$tmp/bin:$PATH" REX_BLOCK=block:b9 \
        bash -c 'echo $$ > "$1"; "$2" -c "bash \"\$1\"; exit \$?" _ "$3"' _ "$tmp/near" "$tmp/claude/claude" "$retire" 2>&1
)"
assert_contains "retire_and_close surfaces why a dirty worktree stayed" "$out" "uncommitted changes"
assert_eq "the dirty worktree survives" "$([ -e "$tmp/wt-dirty" ] && echo present)" "present"
assert_not_contains "and the Rex block stays open" "$(< "$tmp/log")" "block close"

# Primary checkout stays open and never closes the terminal.
: > "$tmp/log"
# shellcheck disable=SC2016 # Expanded by the intermediate bash.
(
    cd "$repo" || exit 1
    env -i HOME="$tmp" PATH="$tmp/bin:$PATH" REX_BLOCK=block:b9 \
        bash -c 'echo $$ > "$1"; "$2" -c "bash \"\$1\"; exit \$?" _ "$3"' _ "$tmp/near" "$tmp/claude/claude" "$retire"
) >/dev/null 2>&1
assert_not_contains "retire_and_close from primary never closes the Rex block" "$(< "$tmp/log")" "block close"

# Passing --rex-marker outside a Codex daemon fails without touching the worktree.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-non-daemon" -b feat/non-daemon origin/main
git_q -C "$tmp/wt-non-daemon" commit -q --allow-empty -m non-daemon-work
git_q -C "$tmp/wt-non-daemon" push -q origin feat/non-daemon:main
: > "$tmp/log"
# shellcheck disable=SC2016 # Expanded by the intermediate bash.
(
    cd "$tmp/wt-non-daemon" || exit 1
    env -i HOME="$tmp" PATH="$tmp/bin:$PATH" REX_BLOCK=block:b9 \
        bash -c 'echo $$ > "$1"; "$2" -c "bash \"\$1\" --rex-marker rex-land-0123456789abcdef; exit \$?" _ "$3"' \
        _ "$tmp/near" "$tmp/claude/claude" "$retire"
) >/dev/null 2>&1
assert_eq "--rex-marker outside a Codex daemon fails cleanly" "$?" "1"
assert_eq "and leaves the worktree untouched" "$([ -e "$tmp/wt-non-daemon" ] && echo present)" "present"
assert_not_contains "and closes nothing" "$(< "$tmp/log")" "block close"

# Daemon-backed Codex in a merged linked worktree in Rex.
git_q -C "$repo" fetch -q origin
git_q -C "$repo" worktree add -q "$tmp/wt-daemon" -b feat/daemon origin/main
git_q -C "$tmp/wt-daemon" commit -q --allow-empty -m daemon-work
git_q -C "$tmp/wt-daemon" push -q origin feat/daemon:main
mkfifo "$tmp/tui-stop"
(cd "$tmp/wt-daemon" && exec cat "$tmp/tui-stop") &
tui_pid=$!
exec 8> "$tmp/tui-stop"
mkdir -p "$tmp/screens"
printf '%s\n' block:stale block:ours > "$tmp/screens/blocks"
printf '{"last_exit":null,"child":{"pid":%s,"cwd":"%s"},"foreground":{"name":"codex","pid":%s,"cwd":"%s"}}\n' \
    "$tui_pid" "$tmp/wt-daemon" "$tui_pid" "$tmp/wt-daemon" > "$tmp/screens/block:ours.process"
printf '{"last_exit":null,"child":{"pid":124,"cwd":"%s"},"foreground":{"name":"codex","pid":124,"cwd":"%s"}}\n' \
    "$repo" "$repo" > "$tmp/screens/block:stale.process"
echo '{"content":""}' > "$tmp/screens/block:stale.format"
echo '{"content":""}' > "$tmp/screens/block:ours.format"

retire_from_daemon() (
    cd "$tmp/wt-daemon" || exit 1
    : > "$tmp/log"
    env -i HOME="$tmp" PATH="$tmp:$tmp/bin:$PATH" CLOSE_SCRIPT="$retire" CODEX_THREAD_ID=thread-1 \
        TMUX_PANE=%7 HC_TERMINAL_ID=t9 REX_BLOCK=block:stale \
        "$tmp/codex/codex" app-server --managed-daemon "$@" 2>&1
)
out="$(retire_from_daemon)"
assert_eq "retire_and_close under a Codex daemon asks for a marker first" "$?" "2"
marker="${out##*Rex close marker: }"
assert_contains "it returns a fresh Rex close marker" "$marker" "rex-land-"
assert_eq "the worktree stays intact while awaiting the marker" "$([ -e "$tmp/wt-daemon" ] && echo present)" "present"
assert_not_contains "nothing closed yet" "$(< "$tmp/log")" "block close"

out="$(retire_from_daemon --rex-marker "$marker")"
assert_eq "a missing marker fails without deleting the worktree" "$?" "1"
assert_eq "the worktree still survives on marker mismatch" "$([ -e "$tmp/wt-daemon" ] && echo present)" "present"
assert_not_contains "nothing closed on marker mismatch" "$(< "$tmp/log")" "block close"

printf '{"content":"Closing %s"}\n' "$marker" > "$tmp/screens/block:ours.format"
retire_from_daemon --rex-marker "$marker" >/dev/null
assert_eq "retire_and_close with matching marker succeeds under a Codex daemon" "$?" "0"
assert_eq "it retires the merged worktree despite the non-ancestor Rex TUI" "$([ -e "$tmp/wt-daemon" ] && echo present)" ""
assert_contains "it closes the matched Rex TUI block" "$(< "$tmp/log")" "block close -s block:ours block:ours"
assert_not_contains "it does not close the daemon's stale REX_BLOCK" "$(< "$tmp/log")" "block close -s block:stale"
assert_contains "and archives the Codex session after closing" \
    "$(sed -n '/^rex --autostart=false block close /,$p' "$tmp/log")" "codex archive thread-1"
exec 8>&-
wait "$tui_pid"

test_result
