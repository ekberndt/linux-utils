#!/bin/bash
set -uo pipefail

# https://docs.astral.sh/uv/getting-started/installation/

# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"

uv_tool_versions() {
    local list
    list="$(uv tool list)" || return 1
    awk '/^[^- ]/ && $2 ~ /^v?[0-9]/ { print $1, $2 }' <<<"$list"
}

# Every uv tool, wandb and netron among them. `uv tool upgrade --all` resolves
# against the index and skips tools already current, works on older uv releases
# that lack `tool list --outdated`, and fails when the index is unreachable.
upgrade_uv_tools() {
    local before after
    if ! before="$(uv_tool_versions)"; then
        print_error "Could not list uv tools"
        return 1
    fi
    [[ -n "$before" ]] || return 0

    if ! uv tool upgrade --all; then
        print_error "uv tool upgrade --all failed"
        return 1
    fi
    if ! after="$(uv_tool_versions)"; then
        print_error "Could not list uv tools after upgrading"
        return 1
    fi
    report_version_changes "$before" "$after"
}

use_local_bin
if ! is_installed uv; then
    install_from_web_script uv https://astral.sh/uv/install.sh
    exit
fi

had_failure=false
# Only the standalone installer leaves a receipt, and only that install can
# update itself; a Homebrew or pip uv upgrades with its manager.
if [[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/uv/uv-receipt.json" ]]; then
    update_cli uv uv self update || had_failure=true
fi
upgrade_uv_tools || had_failure=true

[[ "$had_failure" == false ]]
