#!/bin/bash
set -euo pipefail

# Retire the landed PR's linked worktree and close this agent's terminal in one
# step. Run from the landed PR's worktree once every PR in the session has
# merged. Under a shared Codex daemon, resolves the Rex TUI block via a live
# screen marker before touching the worktree so cleanup_worktrees.sh --self can
# waive that block without deleting the checkout first.

if [[ $# != 0 && ( $# != 2 || $1 != --rex-marker ) ]]; then
    echo "usage: retire_and_close.sh [--rex-marker TOKEN]" >&2
    exit 1
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
skills_dir="$(cd "$script_dir/../.." && pwd)"
cleanup="$skills_dir/cleanup/scripts/cleanup_worktrees.sh"
close="$script_dir/close_terminal.sh"

rex_macos_dir="$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
PATH="$PATH:$HOME/.local/bin${REX_BIN_DIR:+:$REX_BIN_DIR}:$rex_macos_dir:/Applications/Rex.app/Contents/MacOS:/opt/homebrew/bin"

top="$(git rev-parse --show-toplevel)"
primary="$(git worktree list --porcelain | sed -n '1s/^worktree //p')"
if [[ "$top" == "$primary" ]]; then
    bash "$cleanup"
    exit 0
fi

is_codex_daemon() {
    local pid=$$ comm args
    while [[ -n "$pid" && "$pid" -gt 1 ]]; do
        comm="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
        comm="${comm#"${comm%%[![:space:]]*}"}"
        comm="${comm%"${comm##*[![:space:]]}"}"
        if [[ "${comm##*/}" == codex ]]; then
            args="$(ps -ww -o args= -p "$pid" 2>/dev/null || true)"
            if [[ "$args" == "$comm app-server "* || "$args" =~ ^([^[:space:]]*/)?codex[[:space:]]app-server[[:space:]] ]] &&
               [[ "$args " == *" --managed-daemon "* ]]; then
                return 0
            fi
        fi
        pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
    done
    return 1
}

cleanup_args=(--self)
close_args=()
if is_codex_daemon && [[ -n "${CODEX_THREAD_ID:-}" ]] && command -v codex >/dev/null && command -v rex >/dev/null; then
    set +e
    if [[ $# == 2 ]]; then
        block_id="$(python3 "$script_dir/find_codex_rex_block.py" "$2")"
    else
        block_id="$(python3 "$script_dir/find_codex_rex_block.py")"
    fi
    rc=$?
    set -e
    if [[ $rc == 2 ]]; then
        exit 2
    elif [[ $rc != 0 ]]; then
        # A marker retry that failed must not delete the worktree or fall back.
        [[ $# == 2 ]] && exit "$rc"
    elif [[ -n "$block_id" ]]; then
        cleanup_args+=(--rex-block "$block_id")
        close_args=(--rex-marker "$2")
    fi
elif [[ $# == 2 ]]; then
    echo "retire_and_close: --rex-marker is only valid under a shared Codex daemon" >&2
    exit 1
fi

# Capture cleanup output until close_terminal.sh runs so long keep/remove lists
# cannot scroll a Codex close marker off the active Rex viewport.
set +e
cleanup_out="$(bash "$cleanup" "${cleanup_args[@]}" 2>&1)"
cleanup_rc=$?
set -e

if [[ $cleanup_rc != 0 || -d "$top" ]]; then
    [[ -n "$cleanup_out" ]] && printf '%s\n' "$cleanup_out"
    exit "$cleanup_rc"
fi

set +e
(cd "${HOME:-/}" && bash "$close" "${close_args[@]}")
close_rc=$?
set -e
if [[ $close_rc != 0 ]]; then
    [[ -n "$cleanup_out" ]] && printf '%s\n' "$cleanup_out"
    exit "$close_rc"
fi
