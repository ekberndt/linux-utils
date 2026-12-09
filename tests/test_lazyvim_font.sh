#!/bin/bash
set -uo pipefail

# font_family_installed used to pipe fc-list into `grep -q`. Under pipefail a
# match closed the pipe, fc-list got SIGPIPE, and the installer reported the
# Nerd Font missing. Drive the real function with a producer that keeps writing
# after the match.

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
# shellcheck source=../installers/lazyvim/install.sh
source "$ROOT/installers/lazyvim/install.sh"

fc-list() {
    local i
    for i in $(seq 1 2000); do
        echo "Other Family $i"
    done
    echo "JetBrainsMono Nerd Font Mono,JetBrainsMono NFM"
    for i in $(seq 1 2000); do
        echo "Later Family $i"
    done
}

assert_eq "installed family is found" \
    "$(font_family_installed "JetBrainsMono Nerd Font Mono" && echo yes || echo no)" "yes"
assert_eq "comma-split alias is found" \
    "$(font_family_installed "JetBrainsMono NFM" && echo yes || echo no)" "yes"
assert_eq "missing family is not found" \
    "$(font_family_installed "Missing Font" && echo yes || echo no)" "no"

# A visible font is current: no download and no forced cache rebuild, which
# cost seconds on every run.
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
calls="$tmp/calls"
: > "$calls"
# shellcheck disable=SC2329
curl() { echo "curl $*" >> "$calls"; return 1; }
# shellcheck disable=SC2329
tar() { echo "tar $*" >> "$calls"; return 1; }
# shellcheck disable=SC2329
fc-cache() { echo "fc-cache $*" >> "$calls"; }
XDG_DATA_HOME="$tmp/xdg" install_nerd_font >/dev/null
assert_eq "an available font skips download and fc-cache" "$(< "$calls")" ""

# A missing font downloads the Nerd Font archive into the user's XDG font dir,
# rebuilds the fontconfig cache, and succeeds once fontconfig sees it.
mkdir -p "$tmp/src"
printf 'font-bytes' > "$tmp/src/JetBrainsMonoNerdFontMono-Regular.ttf"
command tar -cJf "$tmp/JetBrainsMono.tar.xz" -C "$tmp/src" JetBrainsMonoNerdFontMono-Regular.ttf
unset -f tar
# shellcheck disable=SC2329
curl() {
    echo "curl $*" >> "$calls"
    local out=""
    while (( $# )); do
        if [[ "$1" == -o ]]; then out="$2"; shift 2; else shift; fi
    done
    cp "$tmp/JetBrainsMono.tar.xz" "$out"
}
# shellcheck disable=SC2329
fc-list() {
    if [[ -f "$tmp/xdg/fonts/JetBrainsMonoNerdFont/JetBrainsMonoNerdFontMono-Regular.ttf" ]]; then
        echo "JetBrainsMono Nerd Font Mono"
    else
        echo "Other Family"
    fi
}
assert_eq "a missing font installs into the user's XDG font dir" \
    "$(XDG_DATA_HOME="$tmp/xdg" install_nerd_font >/dev/null; echo $?)" "0"
assert_contains "download used the Nerd Font release archive" "$(< "$calls")" "$NERD_FONT_URL"
assert_contains "font cache was rebuilt" "$(< "$calls")" "fc-cache -f"
assert_eq "extracted font lives under XDG_DATA_HOME/fonts" \
    "$(test -f "$tmp/xdg/fonts/JetBrainsMonoNerdFont/JetBrainsMonoNerdFontMono-Regular.ttf" && echo yes || echo no)" "yes"

# An extracted font fontconfig still cannot see fails after rebuilding the cache.
: > "$calls"
# shellcheck disable=SC2329
fc-list() { echo "Other Family"; }
assert_eq "an extracted font fontconfig cannot see fails after a rebuild" \
    "$(XDG_DATA_HOME="$tmp/xdg-broken" install_nerd_font >/dev/null; echo $?)" "1"
assert_contains "that rebuild ran" "$(< "$calls")" "fc-cache -f"

# A failed download fails cleanly without rebuilding the font cache.
: > "$calls"
# shellcheck disable=SC2329
curl() { echo "curl $*" >> "$calls"; return 22; }
assert_eq "a failed font download fails the step" \
    "$(XDG_DATA_HOME="$tmp/xdg-fail" install_nerd_font >/dev/null; echo $?)" "1"
assert_not_contains "a failed download skips fc-cache" "$(< "$calls")" "fc-cache"

test_result
