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
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/bin"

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
    get) printf '{"pid": %s}\n' "\$(bash "$tmp/pid_of" herdr_is)" ;;
    run) while [[ "\$1" != -- ]]; do shift; done; shift; "\$@" ;;
esac
exit 0
EOF
# session.new_block executes the detached helper command at once, so its block
# close and post-close archive land in the log in order.
cat > "$tmp/bin/rex" <<EOF
#!/bin/bash
echo "rex \$*" >> "$tmp/log"
[[ "\${1:-}" == --autostart=false ]] && shift
case "\${1:-} \${2:-}" in
    "block call")
        printf '{"child": {"pid": %s}}\n' "\$(bash "$tmp/pid_of" rex_is)"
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
macos_rex_dir="$tmp/macos-home/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
mkdir -p "$macos_rex_dir"
cp "$tmp/bin/rex" "$macos_rex_dir/rex"
no_rex_path="$(python3 -c '
import os, sys
print(":".join(p for p in sys.argv[1].split(":") if p and not os.access(os.path.join(p, "rex"), os.X_OK)))
' "$PATH")"
: > "$tmp/log"
# shellcheck disable=SC2016 # Expanded by the intermediate bash.
env -i HOME="$tmp/macos-home" PATH="$no_rex_path" REX_BLOCK=block:b9 \
    bash -c 'echo $$ > "$1"; "$2" -c "bash \"\$1\"; exit \$?" _ "$3"' _ "$tmp/near" "$tmp/claude/claude" "$close" >/dev/null 2>&1
assert_eq "a Rex agent finds the macOS bundled rex when REX_BIN_DIR is unset" "$?" "0"
assert_contains "and closes its Rex block via that binary" "$(< "$tmp/log")" "block close -s block:b9 block:b9"

test_result
