#!/bin/bash
set -euo pipefail

# Close the terminal this agent runs in: its tmux pane, Herdr terminal, or Rex
# block, whichever sits nearer above it in the process tree. The environment
# alone cannot say which: a Herdr core started from a tmux pane hands that
# pane's TMUX_PANE to every terminal it runs, and tmux started inside Herdr or
# Rex does the reverse.
#
# A Codex agent's session is archived too, as /archive would. Codex refuses to
# archive a thread during its own turn, so the helper that ends the agent
# archives it afterwards, from outside the agent's process tree.

if [[ $# != 0 && ( $# != 2 || $1 != --rex-marker ) ]]; then
    echo "usage: close_terminal.sh [--rex-marker TOKEN]" >&2
    exit 1
fi
skill_scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# cleanup_worktrees.sh --self deletes the caller's worktree before invoking us,
# leaving cwd unlinked; move out so rex/hc/tmux never fail on getcwd().
cd "${HOME:-/}" 2>/dev/null || cd /

# Agent shells inherit the Herdr core's PATH, which lacks ~/.local/bin, where
# hc, rex and codex link themselves; on macOS the Rex CLI lives inside the
# bundled Rex Server.app or Rex.app unless REX_BIN_DIR is inherited.
rex_macos_dir="$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
PATH="$PATH:$HOME/.local/bin${REX_BIN_DIR:+:$REX_BIN_DIR}:$rex_macos_dir:/Applications/Rex.app/Contents/MacOS:/opt/homebrew/bin"

tmux_pid=""
if [[ -n "${TMUX_PANE:-}" ]]; then
    tmux_pid="$(tmux display-message -p -t "$TMUX_PANE" '#{pane_pid}' 2>/dev/null || true)"
fi
herdr_pid=""
if [[ -n "${HC_TERMINAL_ID:-}" ]]; then
    herdr_pid="$(hc get "$HC_TERMINAL_ID" --json 2>/dev/null |
        python3 -c 'import json, sys; print(json.load(sys.stdin)["pid"] or "")' 2>/dev/null || true)"
fi
rex_pids=""
rex_err=""
if [[ -n "${REX_BLOCK:-}" ]]; then
    if ! command -v rex >/dev/null 2>&1; then
        rex_err="REX_BLOCK is set, but rex was not found on PATH"
    else
        rex_err_file="$(mktemp)"
        if rex_json="$(rex --autostart=false block call -s "$REX_BLOCK" -b "$REX_BLOCK" process 2>"$rex_err_file")"; then
            # On macOS child is root /usr/bin/login and the shell lives in ancestors;
            # match any PID in the block's process tree, matching cleanup_worktrees.sh.
            rex_pids="$(python3 -c '
import json, sys
proc = json.load(sys.stdin)
child = proc.get("child") or {}
foreground = proc.get("foreground") or {}
ancestors = proc.get("ancestors") or []
seen = set()
for pid in (
    child.get("pid"),
    foreground.get("pid"),
    *(a.get("pid") for a in ancestors if isinstance(a, dict)),
):
    if pid and str(pid) not in seen:
        seen.add(str(pid))
        print(pid)
' <<<"$rex_json" 2>/dev/null || true)"
            if [[ -n "$rex_pids" ]]; then
                rex_pids=$'\n'"$rex_pids"$'\n'
            else
                rex_err="REX_BLOCK is set, but rex block call process returned no PIDs"
            fi
        else
            rex_err="$(tr '\n' ' ' <"$rex_err_file" | sed 's/[[:space:]]*$//')"
            rex_err="REX_BLOCK is set, but rex block call process failed${rex_err:+: $rex_err}"
        fi
        rm -f -- "$rex_err_file"
    fi
fi

# Shell run by the helper: retry what only works once the agent is gone.
# shellcheck disable=SC2016 # Expanded by the helper's sh.
retry='retry() { i=0; until "$@" >/dev/null 2>&1; do [ "$i" -lt 50 ] || return 1; sleep 0.2; i=$((i + 1)); done; }'
archive=""

close_herdr_terminal() {
    local hc_bin
    hc_bin="$(command -v hc)"
    # With keep on, Herdr would put a shell in the agent's place.
    "$hc_bin" keep "$HC_TERMINAL_ID" --off >/dev/null
    # Only a finished terminal can be removed, and this agent's shells die with
    # it, so a terminal with no parent ends the agent and then removes it.
    # shellcheck disable=SC2016 # Expanded by the helper's sh.
    "$hc_bin" run --bg --no-parent --rm -- sh -c "$retry"'
        "$1" kill "$2" >/dev/null
        retry "$1" rm "$2"
        '"$archive" sh "$hc_bin" "$HC_TERMINAL_ID" >/dev/null
}

close_rex_block() {
    local rex_bin req
    rex_bin="$(command -v rex)"
    # Rex puts each terminal block in its own cgroup, so a helper inside it
    # dies with the block before archiving a Codex session. A detached block
    # runs in its own cgroup with no window and closes when the script exits.
    # shellcheck disable=SC2016 # Expanded by the helper's sh.
    req="$(python3 -c '
import json, sys
rex_bin, block_id, script = sys.argv[1:4]
print(json.dumps({
    "flavor": "com.superlogical.terminal.shell",
    "options": {
        "shell": "none",
        "command": ["sh", "-c", script, "sh", rex_bin, block_id],
        "exit": {"on_completion": True, "quick_exit_threshold_ms": 0},
    },
}))
' "$rex_bin" "$REX_BLOCK" "$retry"'
        "$1" --autostart=false block close -s "$2" "$2" >/dev/null || exit 1
        '"$archive")"
    "$rex_bin" --autostart=false api call -s "$REX_BLOCK" session.new_block "$req" >/dev/null
}

pid=$$
while [[ -n "$pid" && "$pid" -gt 1 ]]; do
    # Everything a Codex agent starts inherits CODEX_THREAD_ID, so it names this
    # agent's session only when a codex process sits at or below the terminal.
    # macOS `ps -o comm=` prints the executable path; Linux prints its basename.
    comm="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
    comm="${comm#"${comm%%[![:space:]]*}"}"
    comm="${comm%"${comm##*[![:space:]]}"}"
    if [[ "${comm##*/}" == codex ]]; then
        if [[ -n "${CODEX_THREAD_ID:-}" ]] && codex_bin="$(command -v codex)"; then
            archive="retry $(printf %q "$codex_bin") archive $(printf %q "$CODEX_THREAD_ID")"
        fi
        # The shared server can inherit a terminal from the client that first
        # launched it. Neither that terminal nor anything above it is ours.
        args="$(ps -ww -o args= -p "$pid" 2>/dev/null || true)"
        if [[ "$args" == "$comm app-server "* || "$args" =~ ^([^[:space:]]*/)?codex[[:space:]]app-server[[:space:]] ]] &&
           [[ "$args " == *" --managed-daemon "* ]]; then
            if [[ -n "$archive" ]] && command -v rex >/dev/null; then
                REX_BLOCK="$(python3 "$skill_scripts/find_codex_rex_block.py" "${@:2}")" || exit $?
                close_rex_block
                exit 0
            fi
            break
        fi
    fi
    # A marker retry must never fall back to closing a different terminal.
    if [[ $# == 0 ]]; then
        if [[ "$pid" == "$tmux_pid" ]]; then
            exec tmux run-shell -b "$retry; tmux kill-pane -t $(printf %q "$TMUX_PANE"); $archive"
        elif [[ "$pid" == "$herdr_pid" ]]; then
            close_herdr_terminal
            exit 0
        elif [[ -n "$rex_pids" && "$rex_pids" == *$'\n'"$pid"$'\n'* ]]; then
            close_rex_block
            exit 0
        fi
    fi
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
done

detail=""
if [[ -n "$rex_err" ]]; then
    detail=" ($rex_err)"
elif [[ -n "${REX_BLOCK:-}" ]]; then
    detail=" (REX_BLOCK is set, but its PIDs are not ancestors of this process)"
elif [[ -z "${TMUX_PANE:-}${HC_TERMINAL_ID:-}" && -n "${SSH_CONNECTION:-}" ]]; then
    detail=" (plain SSH session; connect via a Rex remote host or run inside tmux/Herdr)"
fi
echo "close_terminal: no tmux pane, Herdr terminal, or Rex block of this agent to close$detail" >&2
exit 1
