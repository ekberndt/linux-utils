#!/bin/bash
set -uo pipefail

# Packages installed with `pip install --user`. The installer puts none here;
# they are the user's.

# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"

# "name version -> latest" per top-level, non-editable PyPI user package.
# --not-required leaves transitive dependencies under the constraints of the
# packages that require them (including editable installs, so editables are
# skipped here rather than with --exclude-editable, which would drop them from
# the dependency graph first and expose their dependencies). PEP 440 local
# versions (+cu121, local VCS builds) cannot come from PyPI, so upgrading them
# from the default index would swap their build variant or source.
pip_due() {
    local outdated
    outdated="$(python3 -m pip list --user --not-required --outdated --format=json)" || return 1
    python3 -I -c '
import json, sys
for pkg in json.load(sys.stdin):
    if "editable_project_location" not in pkg and "+" not in pkg["version"]:
        print(pkg["name"], pkg["version"], "->", pkg["latest_version"])
' <<<"$outdated"
}

# python3 is the virtualenv's while one is active, and it has no user site.
if [[ -n "${VIRTUAL_ENV:-}" ]]; then
    print_skipped "pip user packages (virtualenv $VIRTUAL_ENV is active)"
    exit 0
fi
python3 -m pip --version >/dev/null 2>&1 || exit 0
# Listing what is installed stays offline; without user packages there is
# nothing to ask the index about.
[[ -n "$(python3 -m pip list --user --format=freeze 2>/dev/null)" ]] || exit 0

if ! due="$(pip_due)"; then
    print_error "Could not check pip user packages for upgrades"
    exit 1
fi
if [[ -z "$due" ]]; then
    pip_index_reachable python3 -m pip && exit 0
    print_error "Could not reach the package index to check pip user packages"
    exit 1
fi

packages=()
while read -r name _; do
    packages+=("$name")
done <<<"$due"
if ! python3 -m pip install --user --upgrade "${packages[@]}"; then
    print_error "pip install --user --upgrade failed"
    exit 1
fi
report_upgraded "$due" pip_due
