#!/bin/bash
set -uo pipefail

# Manifest parsing and the shared install helpers in installers/lib.

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
# shellcheck source=../installers/lib/common.sh
source "$ROOT/installers/lib/common.sh"

assert_parse() {
    local name="$1" line="$2" want_pkg="$3" want_opt="$4" want_ppa="$5"
    package=""; optional=false; ppa=""
    if ! parse_package_line "$line"; then
        assert_eq "$name" "skipped" "parsed"
        return
    fi
    assert_eq "$name package" "$package" "$want_pkg"
    assert_eq "$name optional" "$optional" "$want_opt"
    assert_eq "$name ppa" "$ppa" "$want_ppa"
}

assert_skipped() {
    local name="$1" line="$2"
    if parse_package_line "$line"; then
        assert_eq "$name" "parsed" "skipped"
    else
        assert_eq "$name" "skipped" "skipped"
    fi
}

assert_parse "plain entry" "git # version control" "git" "false" ""
assert_parse "optional entry" "? sway # tiling" "sway" "true" ""
assert_parse "ppa entry" "foo | ppa:user/repo # desc" "foo" "false" "user/repo"
assert_skipped "comment line" "# comment only"
assert_skipped "blank line" ""

assert_eq "entry strips its comment" "$(package_entry "code --classic # editor")" \
    "code --classic"

unset INSTALLER_INSTALL_OPTIONALS
assert_eq "optionals are off by default" "$(install_optionals_env && echo on || echo off)" "off"
# shellcheck disable=SC2034  # read out of the environment by install_optionals_env.
INSTALLER_INSTALL_OPTIONALS=1
assert_eq "optionals honour the flag" "$(install_optionals_env && echo on || echo off)" "on"
unset INSTALLER_INSTALL_OPTIONALS

# install_batch: one transaction, falling back to one-at-a-time so a single bad
# package cannot take the rest of the list down with it.
never_installed() { return 1; }
fails_on_bad() { [[ "$*" != *bad* ]]; }

assert_eq "an empty batch is a no-op" \
    "$(install_batch pkgs fails_on_bad never_installed >/dev/null; echo $?)" "0"
assert_eq "a clean batch succeeds" \
    "$(install_batch pkgs fails_on_bad never_installed a b >/dev/null; echo $?)" "0"
assert_eq "a batch with a bad package fails" \
    "$(install_batch pkgs fails_on_bad never_installed a bad >/dev/null 2>&1; echo $?)" "1"

batch_output="$(install_batch pkgs fails_on_bad never_installed a bad c 2>&1)"
assert_contains "a failed batch retries individually" "$batch_output" "retrying individually"
assert_contains "the good packages still install" "$batch_output" "Successfully installed: c"
assert_contains "the bad package is reported" "$batch_output" "Failed to install: bad"

uname() { echo "x86_64"; }
assert_eq "detect_arch maps x86_64 to amd64" "$(detect_arch)" "amd64"
uname() { echo "aarch64"; }
assert_eq "detect_arch maps aarch64 to arm64" "$(detect_arch)" "arm64"
uname() { echo "arm64"; }
assert_eq "detect_arch maps arm64 to arm64" "$(detect_arch)" "arm64"
unset -f uname

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/snaps.txt" <<'EOF'
htop # available
netron # missing on arch
edgeonly # no stable channel
EOF

# shellcheck disable=SC2329  # invoked indirectly by install_snap_packages
snap() {
    case "$1:${2:-}" in
        list:) printf 'Name Version\n' ;;
        info:htop) printf 'channels:\n  latest/stable: 3.5.3 2026-10-17 (6667) 4MB -\n' ;;
        info:edgeonly) printf 'channels:\n  latest/stable: --\n  latest/edge: 1.0\n' ;;
        info:*) return 1 ;;
        install:*) return 0 ;;
    esac
}
# shellcheck disable=SC2329
run_as_root() { "$@"; }

snap_output="$(install_snap_packages "$tmp/snaps.txt" 2>&1)"
assert_contains "snap installs available package" "$snap_output" "Successfully installed: htop"
assert_contains "snap skips package missing on arch" "$snap_output" "Skipped: netron"
assert_contains "snap skips package without stable channel" "$snap_output" "Skipped: edgeonly"

unset -f snap run_as_root
source "$ROOT/installers/lib/common.sh"

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    sudo() { return 1; }
    assert_eq "root runs commands directly" "$(run_as_root printf direct)" "direct"
else
    sudo() { printf 'elevated:%s' "$*"; }
    assert_eq "a normal user goes through sudo" "$(run_as_root printf direct)" \
        "elevated:printf direct"
    assert_eq "non-interactive steps pass -n to sudo" \
        "$(INSTALLER_SUDO_NONINTERACTIVE=1 run_as_root printf direct)" \
        "elevated:-n printf direct"
fi
unset -f sudo

# On Linux, run_brew detaches /dev/tty so Homebrew's `sudo --reset-timestamp`
# cannot touch the caller's terminal ticket, while preserving stdout and status.
if [[ "$(uname -s)" == Linux ]] && command -v setsid >/dev/null 2>&1; then
    tty_probe="$tmp/tty-probe.sh"
    cat > "$tty_probe" <<'EOF'
#!/bin/bash
if exec 3</dev/tty 2>/dev/null; then
    echo "has-tty"
else
    echo "no-tty"
fi
exit "${1:-0}"
EOF
    chmod +x "$tty_probe"
    probe_out="$(run_brew "$tty_probe" 7)"
    probe_rc=$?
    assert_eq "run_brew detaches /dev/tty on Linux" "$probe_out" "no-tty"
    assert_eq "run_brew preserves the command exit status" "$probe_rc" "7"
fi

# On Linux, when another non-root user owns Homebrew (shared workstation),
# run_brew runs as that user from `/` via sudo, while find_brew avoids sudo.
shared_brew="$tmp/shared-brew"
cat > "$shared_brew" <<'EOF'
#!/bin/bash
printf 'direct:%s\n' "$*"
EOF
chmod +x "$shared_brew"

other_uid=$(( ${EUID:-$(id -u)} + 1000 ))
run_brew_stubbed() {
    local os="$1" stat_reply="$2"
    shift 2
    (
        # shellcheck disable=SC2329
        uname() {
            if [[ "${1:-}" == -s ]]; then echo "$os"; else command uname "$@"; fi
        }
        # shellcheck disable=SC2329
        stat() {
            [[ -n "$stat_reply" ]] || return 1
            if [[ "${3:-}" == "$shared_brew" ]]; then
                printf '%s\n' "$stat_reply"
            else
                printf '0:root\n'
            fi
        }
        # shellcheck disable=SC2329
        sudo() { printf 'pwd=%s args=%s\n' "$PWD" "$*"; }
        "$@"
    )
}

assert_eq "run_brew switches to the Homebrew owner from /" \
    "$(run_brew_stubbed Linux "$other_uid:alex" run_brew "$shared_brew" update)" \
    "pwd=/ args=-H -u alex -- $shared_brew update"
assert_eq "non-interactive run_brew passes -n to sudo" \
    "$(INSTALLER_SUDO_NONINTERACTIVE=1 run_brew_stubbed Linux "$other_uid:alex" run_brew "$shared_brew" update)" \
    "pwd=/ args=-n -H -u alex -- $shared_brew update"
assert_eq "run_brew inspects the brew binary behind env VAR=VAL" \
    "$(run_brew_stubbed Linux "$other_uid:alex" run_brew env HOMEBREW_NO_AUTO_UPDATE=1 "$shared_brew" upgrade)" \
    "pwd=/ args=-H -u alex -- env HOMEBREW_NO_AUTO_UPDATE=1 $shared_brew upgrade"
assert_eq "run_brew never runs Homebrew as root" \
    "$(run_brew_stubbed Linux "0:root" run_brew "$shared_brew" --version)" \
    "direct:--version"
assert_eq "run_brew ignores an unmapped owning UID" \
    "$(run_brew_stubbed Linux "$other_uid:UNKNOWN" run_brew "$shared_brew" --version)" \
    "direct:--version"
assert_eq "run_brew runs directly on macOS without GNU stat or sudo" \
    "$(run_brew_stubbed Darwin "" run_brew "$shared_brew" --version)" \
    "direct:--version"

found_shared="$(
    # shellcheck disable=SC2329
    uname() { if [[ "${1:-}" == -s ]]; then echo Linux; else command uname "$@"; fi; }
    # shellcheck disable=SC2329
    stat() { printf '%s:alex\n' "$other_uid"; }
    # shellcheck disable=SC2329
    sudo() { return 1; }
    BREW_CANDIDATES=("$shared_brew")
    PATH="/usr/bin:/bin" find_brew
)"
assert_eq "find_brew detects a shared Homebrew without sudo" "$found_shared" "$shared_brew"

if command -v unshare >/dev/null 2>&1 && unshare -Ur true 2>/dev/null; then
    # shellcheck disable=SC2016 # COMMON_LIB is expanded by the nested shell.
    result="$(COMMON_LIB="$ROOT/installers/lib/common.sh" unshare -Ur env \
        COMMON_LIB="$ROOT/installers/lib/common.sh" bash -c \
        'source "$COMMON_LIB"; sudo() { return 1; }; run_as_root printf direct')"
    assert_eq "UID 0 bypasses sudo" "$result" "direct"
else
    echo "skip UID 0 privilege helper (user namespaces unavailable)"
fi

# missing_apt_packages: what apt would still install. A held package is
# installed; a half-installed one is not; a purely virtual name is satisfied by
# its installed provider, but a real package of a provided name still installs.
# shellcheck disable=SC2329
dpkg-query() {
    printf 'ii \tgit\t\n'
    printf 'hi \tpinned\t\n'
    printf 'iU \thalfdone\t\n'
    printf 'rc \tremoved\t\n'
    printf 'ii \tlibfuse2t64\tlibfuse2 (= 2.9.9-8.1build1)\n'
    printf 'ii \tmawk\tawk, realpkg\n'
}
# apt-cache translates its output; only the C locale says "Candidate".
# shellcheck disable=SC2329
apt-cache() {
    [[ "${LC_ALL:-}" == C ]] || { printf '  Installationskandidat: (keine)\n'; return; }
    case "$2" in
        libfuse2) printf 'libfuse2:\n  Installed: (none)\n  Candidate: (none)\n' ;;
        realpkg) printf 'realpkg:\n  Installed: (none)\n  Candidate: 1.0-1\n' ;;
    esac
}
assert_eq "only packages apt would install are missing" \
    "$(missing_apt_packages git pinned halfdone removed libfuse2 realpkg absent | xargs)" \
    "halfdone removed realpkg absent"
assert_eq "a provided virtual name counts as installed" \
    "$(apt_installed libfuse2 && echo yes || echo no)" "yes"
assert_eq "a translated apt-cache does not hide a virtual name" \
    "$(LANG=de_DE.UTF-8 apt_installed libfuse2 && echo yes || echo no)" "yes"
unset -f dpkg-query apt-cache

# apt_install skips packages already installed, refreshes the index when the
# last `apt-get update` is over an hour old, and marks its own refresh so the
# next install skips it.
# shellcheck disable=SC2329
dpkg-query() {
    printf 'ii \talready-here\t\n'
}
mkdir -p "$tmp/bin"
cat > "$tmp/bin/apt-get" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$APT_LOG"
EOF
chmod +x "$tmp/bin/apt-get"
# shellcheck disable=SC2329
run_as_root() { "$@"; }
export APT_LOG="$tmp/apt.log"
APT_UPDATE_STAMP="$tmp/update-success-stamp"

# Steps run with stdin closed, so dpkg must not stop to ask about a conffile.
unattended="-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"

touch -d '2 hours ago' "$APT_UPDATE_STAMP"
: > "$APT_LOG"
(PATH="$tmp/bin:$PATH" apt_install already-here)
assert_eq "an already-installed package skips refresh and apt-get" \
    "$(xargs < "$APT_LOG")" ""

touch "$APT_UPDATE_STAMP"
: > "$APT_LOG"
(PATH="$tmp/bin:$PATH" apt_install already-here git)
assert_eq "an index refreshed within the hour installs only missing packages without a refresh" \
    "$(xargs < "$APT_LOG")" "$unattended install git"

touch -d '2 hours ago' "$APT_UPDATE_STAMP"
: > "$APT_LOG"
(PATH="$tmp/bin:$PATH" apt_install git)
assert_eq "an index over an hour old is refreshed before installing" \
    "$(xargs < "$APT_LOG")" "update --error-on=any $unattended install git"

rm -f "$APT_UPDATE_STAMP"
: > "$APT_LOG"
(PATH="$tmp/bin:$PATH" apt_install git)
(PATH="$tmp/bin:$PATH" apt_install curl)
assert_eq "a missing stamp refreshes once, and the refresh marks the index fresh" \
    "$(xargs < "$APT_LOG")" "update --error-on=any $unattended install git $unattended install curl"
unset -f dpkg-query run_as_root

# install_brew_package_list: tapped entries tap + trust before install, and
# match installed packages by short formula/cask name.
cat > "$tmp/bin/fake-brew" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_BREW_LOG"
case "$1:${2:-}" in
    list:--formula) cat "$FAKE_BREW_FORMULAE" ;;
    list:--cask) cat "$FAKE_BREW_CASKS" ;;
esac
exit 0
EOF
chmod +x "$tmp/bin/fake-brew"
export FAKE_BREW_LOG="$tmp/fake-brew.log"
export FAKE_BREW_FORMULAE="$tmp/fake-brew-formulae"
export FAKE_BREW_CASKS="$tmp/fake-brew-casks"
: > "$FAKE_BREW_LOG"
printf 'borders\n' > "$FAKE_BREW_FORMULAE"
: > "$FAKE_BREW_CASKS"
cat > "$tmp/brew.txt" <<'EOF'
FelixKratz/formulae/borders # already installed under short name
owner/tap/newtool # needs tap and trust
owner/tap/newapp --cask # tapped cask
EOF
brew_out="$(install_brew_package_list "$tmp/bin/fake-brew" "$tmp/brew.txt" 2>&1)"
assert_contains "skips tapped formula already listed by short name" "$brew_out" "Already installed: FelixKratz/formulae/borders"
assert_not_contains "does not tap already-installed formula" "$(< "$FAKE_BREW_LOG")" "tap FelixKratz/formulae"
assert_contains "taps missing formula tap" "$(< "$FAKE_BREW_LOG")" "tap owner/tap"
assert_contains "trusts missing tapped formula" "$(< "$FAKE_BREW_LOG")" "trust --formula owner/tap/newtool"
assert_contains "trusts missing tapped cask" "$(< "$FAKE_BREW_LOG")" "trust --cask owner/tap/newapp"
assert_contains "installs missing tapped formula" "$(< "$FAKE_BREW_LOG")" "install owner/tap/newtool"
assert_contains "installs missing tapped cask" "$(< "$FAKE_BREW_LOG")" "install --cask owner/tap/newapp"

test_result
