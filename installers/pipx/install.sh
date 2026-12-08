#!/bin/bash
set -uo pipefail

# Apps installed with pipx. The installer puts none here; they are the user's.

# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"

# "name version" per app. `pipx list --json` works back to Ubuntu 22.04's
# pipx 1.0, which lacks `--short`.
pipx_apps() {
    local listed
    listed="$(pipx list --json)" || return 1
    python3 -I -c '
import json, sys
for name, venv in sorted(json.load(sys.stdin).get("venvs", {}).items()):
    version = ((venv.get("metadata") or {}).get("main_package") or {}).get("package_version")
    if version:
        print(name, version)
' <<<"$listed"
}

is_installed pipx || exit 0

if ! before="$(pipx_apps)"; then
    print_error "Could not list pipx apps"
    exit 1
fi
[[ -n "$before" ]] || exit 0

# pipx has no outdated check; upgrade-all asks the index per app and
# reinstalls only those with a newer release.
if ! pipx upgrade-all; then
    print_error "pipx upgrade-all failed"
    exit 1
fi
if ! after="$(pipx_apps)"; then
    print_error "Could not list pipx apps after upgrading"
    exit 1
fi
report_version_changes "$before" "$after"
# pipx may run either pip or uv inside an app. Both support a dry-run install;
# only pip supports `index versions`.
if [[ "$after" == "$before" ]] &&
    ! pipx runpip "${before%% *}" install --dry-run --upgrade pip >/dev/null 2>&1; then
    print_error "Could not reach the package index to upgrade pipx apps"
    exit 1
fi
