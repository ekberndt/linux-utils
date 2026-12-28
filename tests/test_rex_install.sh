#!/bin/bash
set -uo pipefail

# Rex: Linux installs via Superlogical's script (apt upgrades it afterwards);
# macOS installs the rex-app Homebrew cask (and macos/brew.txt includes it).

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/darwin" "$tmp/home" "$tmp/install-bin" "$tmp/sysbin"

cat > "$tmp/bin/uname" <<'EOF'
#!/bin/bash
[[ "${1:-}" == -s ]] && { echo Linux; exit 0; }
exec /usr/bin/uname "$@"
EOF
cat > "$tmp/darwin/uname" <<'EOF'
#!/bin/bash
[[ "${1:-}" == -s ]] && { echo Darwin; exit 0; }
exec /usr/bin/uname "$@"
EOF
chmod +x "$tmp/bin/uname" "$tmp/darwin/uname"

linux() { PATH="$tmp/bin:$PATH" bash "$ROOT/installers/installer.sh" "$@"; }
macos() { PATH="$tmp/darwin:$PATH" bash "$ROOT/installers/installer.sh" "$@"; }

assert_contains "Linux list names rex" "$(linux list)" "rex"
for profile in workstation datacenter; do
    assert_contains "$profile installs Rex" "$(linux plan "$profile")" "Rex"
done
assert_contains "macOS list names rex" "$(macos list)" "rex"
assert_contains "macOS plan accepts rex" "$(macos plan rex)" "Rex"

# Isolate from /usr/bin so a host with /usr/bin/rex installed still tests a
# fresh install.
for cmd in sh bash dirname grep tail chmod cat id mkdir; do
    ln -s "$(command -v "$cmd")" "$tmp/sysbin/$cmd"
done

# --- Linux: Superlogical's install script -----------------------------------

# The real rex package installs into /usr/bin and answers `rex version` rather
# than `rex --version` (which exits 2).
cat > "$tmp/bin/curl" <<'CURL'
#!/bin/bash
printf '%s\n' "$*" >> "$CURL_LOG"
[[ -e "$CURL_FAIL" ]] && exit 22
cat <<'INSTALL'
cat > "$INSTALL_BIN/rex" <<'REX'
#!/bin/bash
printf 'rex %s\n' "$*" >> "$REX_LOG"
case "$*" in
    version) echo "rex 1.0.1"; exit 0 ;;
    "server install")
        [[ -e "$REX_SERVER_FAIL" ]] && exit 1
        : > "$REX_SOCKET_ACTIVE"
        exit 0
        ;;
esac
echo "Error: unknown flag: ${1:-}" >&2
exit 2
REX
chmod +x "$INSTALL_BIN/rex"
INSTALL
CURL
chmod +x "$tmp/bin/curl"
: > "$tmp/rex.log"

run_rex_linux() {
    : > "$tmp/status"
    env -i \
        HOME="$tmp/home" \
        PATH="$tmp/install-bin:$tmp/bin:$tmp/sysbin" \
        CURL_LOG="$tmp/curl.log" \
        CURL_FAIL="$tmp/curl-fail" \
        REX_LOG="$tmp/rex.log" \
        REX_SERVER_FAIL="$tmp/rex-server-fail" \
        REX_SOCKET_ACTIVE="$tmp/rex-socket-active" \
        REX_LINGER_ACTIVE="$tmp/rex-linger-active" \
        INSTALL_BIN="$tmp/install-bin" \
        INSTALLER_STATUS_FILE="$tmp/status" \
        bash "$ROOT/installers/rex/install.sh"
}

output="$(run_rex_linux)"
assert_eq "fresh Linux Rex install succeeds" "$?" "0"
assert_eq "Linux install fetches Superlogical's script" "$(< "$tmp/curl.log")" \
    "-fsSL https://pkgs.superlogical.com/rex/install.sh"
assert_contains "fresh Linux install reports rex even without --version" "$output" \
    "Successfully installed: rex"
assert_eq "fresh Linux install records installed status" "$(< "$tmp/status")" \
    "$(printf 'installed\trex')"

rerun="$(run_rex_linux)"
assert_eq "Linux re-run with rex installed succeeds" "$?" "0"
assert_contains "Linux re-run sees rex is already installed" "$rerun" "Already installed: rex"
assert_eq "Linux re-run records nothing so the step reads already current" "$(< "$tmp/status")" ""
assert_eq "Linux re-run does not fetch the install script again" \
    "$(wc -l < "$tmp/curl.log" | tr -d ' ')" "1"

rm -f "$tmp/install-bin/rex"
touch "$tmp/curl-fail"
run_rex_linux >/dev/null
assert_eq "a failed Linux download fails the component" "$?" "1"
assert_contains "a failed Linux download records an error" "$(< "$tmp/status")" \
    "$(printf 'error\tFailed to install rex')"
rm -f "$tmp/curl-fail"

# --- Linux with active systemd user manager: rex server install + linger ----

mkdir -p "$tmp/systemd-bin"
cat > "$tmp/systemd-bin/systemctl" <<'SYSTEMCTL'
#!/bin/bash
printf 'systemctl %s\n' "$*" >> "$REX_LOG"
case "$*" in
    "--user show-environment") exit 0 ;;
    "--user is-enabled --quiet rex.socket"|"--user is-active --quiet rex.socket")
        [[ -e "$REX_SOCKET_ACTIVE" ]]
        exit $?
        ;;
    "--user is-enabled --quiet rex.service")
        [[ -e "$REX_SERVICE_ENABLED" ]]
        exit $?
        ;;
    "--user is-active --quiet rex.service")
        [[ -e "$REX_SERVICE_ACTIVE" ]]
        exit $?
        ;;
    "--user daemon-reload")
        [[ -e "$REX_DAEMON_RELOAD_FAIL" ]] && exit 1
        exit 0
        ;;
    "--user enable --now rex.service")
        [[ -e "$REX_SERVICE_ENABLE_FAIL" ]] && exit 1
        : > "$REX_SERVICE_ENABLED"
        : > "$REX_SERVICE_ACTIVE"
        exit 0
        ;;
    "--user enable rex.service")
        [[ -e "$REX_SERVICE_ENABLE_FAIL" ]] && exit 1
        : > "$REX_SERVICE_ENABLED"
        exit 0
        ;;
esac
exit 1
SYSTEMCTL
cat > "$tmp/systemd-bin/loginctl" <<'LOGINCTL'
#!/bin/bash
printf 'loginctl %s\n' "$*" >> "$REX_LOG"
case "${1:-}" in
    show-user)
        [[ -e "$REX_LINGER_ACTIVE" ]] && echo yes || echo no
        exit 0
        ;;
    enable-linger)
        : > "$REX_LINGER_ACTIVE"
        exit 0
        ;;
esac
exit 1
LOGINCTL
cat > "$tmp/systemd-bin/sudo" <<'SUDO'
#!/bin/bash
while [[ "${1:-}" == -* ]]; do shift; done
exec "$@"
SUDO
chmod +x "$tmp/systemd-bin/systemctl" "$tmp/systemd-bin/loginctl" "$tmp/systemd-bin/sudo"

run_rex_linux_systemd() {
    local extra_path="${1:-}"
    : > "$tmp/status"
    env -i \
        HOME="$tmp/home" \
        PATH="$tmp/install-bin:${extra_path:+$extra_path:}$tmp/systemd-bin:$tmp/bin:$tmp/sysbin" \
        CURL_LOG="$tmp/curl.log" \
        CURL_FAIL="$tmp/curl-fail" \
        REX_LOG="$tmp/rex.log" \
        REX_SERVER_FAIL="$tmp/rex-server-fail" \
        REX_SOCKET_ACTIVE="$tmp/rex-socket-active" \
        REX_SERVICE_ENABLED="$tmp/rex-service-enabled" \
        REX_SERVICE_ACTIVE="$tmp/rex-service-active" \
        REX_DAEMON_RELOAD_FAIL="$tmp/rex-daemon-reload-fail" \
        REX_SERVICE_ENABLE_FAIL="$tmp/rex-service-enable-fail" \
        REX_LINGER_ACTIVE="$tmp/rex-linger-active" \
        TAILSCALE_UP="$tmp/tailscale-up" \
        INSTALL_BIN="$tmp/install-bin" \
        INSTALLER_STATUS_FILE="$tmp/status" \
        bash "$ROOT/installers/rex/install.sh"
}

: > "$tmp/rex.log"
rm -f "$tmp/rex-socket-active" "$tmp/rex-linger-active" "$tmp/rex-service-enabled" "$tmp/rex-service-active"
sd_out="$(run_rex_linux_systemd)"
assert_eq "Linux install with systemd configures Rex user server" "$?" "0"
assert_contains "it runs rex server install" "$(< "$tmp/rex.log")" "rex server install"
assert_contains "it enables lingering" "$(< "$tmp/rex.log")" "loginctl enable-linger"
assert_contains "it reports Rex user server updated" "$(< "$tmp/status")" \
    "$(printf 'updated\tRex user server (rex.socket)')"
assert_contains "it reports lingering enabled" "$sd_out" "lingering for"
assert_eq "without Tailscale it writes no rex.service drop-in" \
    "$([[ -e "$tmp/home/.config/systemd/user/rex.service.d/override.conf" ]] && echo yes || echo no)" "no"
assert_not_contains "without Tailscale it does not enable rex.service" "$(< "$tmp/rex.log")" "systemctl --user enable"

: > "$tmp/rex.log"
sd_rerun="$(run_rex_linux_systemd)"
assert_eq "converged Linux systemd re-run succeeds" "$?" "0"
assert_eq "converged re-run records nothing so step reads already current" "$(< "$tmp/status")" ""
assert_not_contains "converged re-run does not re-run rex server install" "$(< "$tmp/rex.log")" "server install"
assert_not_contains "converged re-run does not re-enable lingering" "$(< "$tmp/rex.log")" "enable-linger"
assert_contains "converged re-run reports active server" "$sd_rerun" "Rex user server already active"

rm -f "$tmp/rex-socket-active"
touch "$tmp/rex-server-fail"
run_rex_linux_systemd >/dev/null
assert_eq "a failed rex server install fails the component" "$?" "1"
assert_contains "a failed rex server install records an error" "$(< "$tmp/status")" \
    "$(printf 'error\tFailed to configure Rex user server')"
rm -f "$tmp/rex-server-fail"
: > "$tmp/rex-socket-active"

# --- Linux with Tailscale: tailnet://:7297 drop-in + rex.service ------------

mkdir -p "$tmp/ts-bin"
cat > "$tmp/ts-bin/tailscale" <<'TS'
#!/bin/bash
[[ "${1:-}" == status ]] && { [[ -e "$TAILSCALE_UP" ]]; exit $?; }
exit 1
TS
chmod +x "$tmp/ts-bin/tailscale"

DROPIN="$tmp/home/.config/systemd/user/rex.service.d/override.conf"
EXPECTED_DROPIN="$(cat <<EOF
[Service]
ExecStart=
ExecStart=$tmp/install-bin/rex server run --log-format text --extra-listen tailnet://:7297
EOF
)"

# Tailscale installed but not logged in yet: skip drop-in so Rex still starts
# on its local Unix socket, and warn the user to re-run after `tailscale up`.
: > "$tmp/rex.log"
rm -f "$tmp/tailscale-up" "$DROPIN" "$tmp/rex-service-enabled" "$tmp/rex-service-active"
ts_down_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "disconnected Tailscale does not fail the component" "$?" "0"
assert_contains "disconnected Tailscale warns to re-run after tailscale up" "$ts_down_out" "sudo tailscale up"
assert_contains "disconnected Tailscale records a warning" "$(< "$tmp/status")" "warn"$'\t'"Tailscale is not connected"
assert_eq "disconnected Tailscale writes no drop-in" "$([[ -e "$DROPIN" ]] && echo yes || echo no)" "no"
assert_not_contains "disconnected Tailscale does not enable rex.service" "$(< "$tmp/rex.log")" "systemctl --user enable"

# Tailscale connected, fresh server (rex.service not active): writes drop-in,
# reloads systemd, and enables + starts rex.service.
: > "$tmp/rex.log"
: > "$tmp/tailscale-up"
ts_fresh_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "connected Tailscale configures tailnet listener" "$?" "0"
assert_eq "drop-in runs the installed rex binary with tailnet://:7297" "$(< "$DROPIN")" "$EXPECTED_DROPIN"
assert_contains "it reloads systemd after writing drop-in" "$(< "$tmp/rex.log")" "systemctl --user daemon-reload"
assert_contains "it enables and starts inactive rex.service" "$(< "$tmp/rex.log")" "systemctl --user enable --now rex.service"
assert_contains "fresh tailnet config records updated status" "$(< "$tmp/status")" \
    "$(printf 'updated\tRex tailnet listener (tailnet://:7297)')"
assert_not_contains "fresh tailnet config needs no restart warning" "$ts_fresh_out" "restart rex.service"

# Converged re-run: drop-in matches and rex.service is enabled and active.
: > "$tmp/rex.log"
ts_rerun_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "converged Tailscale re-run succeeds" "$?" "0"
assert_eq "converged Tailscale re-run records nothing" "$(< "$tmp/status")" ""
assert_not_contains "converged re-run skips daemon-reload" "$(< "$tmp/rex.log")" "daemon-reload"
assert_not_contains "converged re-run skips enable" "$(< "$tmp/rex.log")" "systemctl --user enable"
assert_not_contains "converged re-run skips restart" "$(< "$tmp/rex.log")" "systemctl --user restart"
assert_contains "converged re-run reports listener configured" "$ts_rerun_out" \
    "Rex tailnet listener already configured (tailnet://:7297)"

# Existing active server with no drop-in yet (e.g., live sessions): writes
# drop-in and enables rex.service without restarting, and warns to restart.
: > "$tmp/rex.log"
rm -f "$DROPIN" "$tmp/rex-service-enabled"
: > "$tmp/rex-service-active"
ts_live_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "active rex.service config succeeds" "$?" "0"
assert_eq "active server gets the expected drop-in" "$(< "$DROPIN")" "$EXPECTED_DROPIN"
assert_contains "active server runs daemon-reload" "$(< "$tmp/rex.log")" "systemctl --user daemon-reload"
assert_contains "active server enables rex.service without --now" "$(< "$tmp/rex.log")" "systemctl --user enable rex.service"
assert_not_contains "active server is not restarted or started with --now" "$(< "$tmp/rex.log")" "enable --now"
assert_not_contains "active server is never restarted automatically" "$(< "$tmp/rex.log")" "restart"
assert_contains "active server warns user to restart when idle" "$ts_live_out" "systemctl --user restart rex.service"
assert_contains "active server records updated status" "$(< "$tmp/status")" \
    "$(printf 'updated\tRex tailnet listener (tailnet://:7297)')"
assert_contains "active server records restart warning" "$(< "$tmp/status")" \
    "warn"$'\t'"Rex is already running"

# Active server whose drop-in already matches, just not enabled yet: enables
# rex.service without daemon-reload or restart warning.
: > "$tmp/rex.log"
rm -f "$tmp/rex-service-enabled"
: > "$tmp/rex-service-active"
ts_enable_only_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "enabling already-configured active server succeeds" "$?" "0"
assert_not_contains "matching drop-in skips daemon-reload" "$(< "$tmp/rex.log")" "daemon-reload"
assert_contains "enables rex.service for boot" "$(< "$tmp/rex.log")" "systemctl --user enable rex.service"
assert_not_contains "no restart warning when drop-in did not change" "$ts_enable_only_out" "restart rex.service"
assert_contains "records rex.service enabled" "$(< "$tmp/status")" \
    "$(printf 'updated\tRex user service enabled (rex.service)')"

# Failed daemon-reload fails the component.
rm -f "$DROPIN"
touch "$tmp/rex-daemon-reload-fail"
run_rex_linux_systemd "$tmp/ts-bin" >/dev/null
assert_eq "failed daemon-reload fails the component" "$?" "1"
assert_contains "failed daemon-reload records error" "$(< "$tmp/status")" "daemon-reload"
rm -f "$tmp/rex-daemon-reload-fail"

# Failed rex.service enable fails the component.
rm -f "$tmp/rex-service-enabled" "$tmp/rex-service-active"
touch "$tmp/rex-service-enable-fail"
run_rex_linux_systemd "$tmp/ts-bin" >/dev/null
assert_eq "failed rex.service enable fails the component" "$?" "1"
assert_contains "failed rex.service enable records error" "$(< "$tmp/status")" \
    "$(printf 'error\tFailed to enable Rex tailnet listener (rex.service)')"
rm -f "$tmp/rex-service-enable-fail" "$DROPIN" "$tmp/install-bin/rex"

# --- macOS: Homebrew rex-app cask -------------------------------------------

cat > "$tmp/darwin/brew" <<'BREW'
#!/bin/bash
printf '%s\n' "$*" >> "$BREW_LOG"
case "$*" in
    --version) echo "Homebrew 4.4.0" ;;
    "list --cask -1") cat "$BREW_CASKS" ;;
    "install --cask rex-app")
        [[ -e "$BREW_FAIL" ]] && exit 1
        echo "rex-app" >> "$BREW_CASKS"
        ;;
esac
exit 0
BREW
chmod +x "$tmp/darwin/brew"
: > "$tmp/brew-casks"
: > "$tmp/brew.log"

run_rex_macos() {
    : > "$tmp/status"
    env -i \
        HOME="$tmp/home" \
        PATH="$tmp/install-bin:$tmp/darwin:$tmp/sysbin" \
        BREW_LOG="$tmp/brew.log" \
        BREW_CASKS="$tmp/brew-casks" \
        BREW_FAIL="$tmp/brew-fail" \
        INSTALLER_STATUS_FILE="$tmp/status" \
        bash "$ROOT/installers/rex/install.sh"
}

mac_out="$(run_rex_macos)"
assert_eq "fresh macOS Rex install succeeds" "$?" "0"
assert_contains "macOS install invokes brew install --cask rex-app" "$(< "$tmp/brew.log")" \
    "install --cask rex-app"
assert_contains "fresh macOS install reports rex-app" "$mac_out" "Successfully installed: rex-app"
assert_eq "fresh macOS install records installed status" "$(< "$tmp/status")" \
    "$(printf 'installed\trex-app')"

: > "$tmp/brew.log"
mac_rerun="$(run_rex_macos)"
assert_eq "macOS re-run with rex-app installed succeeds" "$?" "0"
assert_contains "macOS re-run sees rex-app is already installed" "$mac_rerun" \
    "Already installed: rex-app"
assert_eq "macOS re-run records nothing so the step reads already current" "$(< "$tmp/status")" ""
assert_not_contains "macOS re-run does not reinstall rex-app" "$(< "$tmp/brew.log")" "install --cask"

# A non-Homebrew rex on PATH is left to whatever installed it.
: > "$tmp/brew-casks"
: > "$tmp/brew.log"
printf '#!/bin/bash\necho "rex 1.0.1"\n' > "$tmp/install-bin/rex"
chmod +x "$tmp/install-bin/rex"
mac_other="$(run_rex_macos)"
assert_eq "macOS leaves a non-Homebrew rex alone" "$?" "0"
assert_contains "macOS reports the non-Homebrew rex as skipped" "$mac_other" \
    "Skipped: rex at $tmp/install-bin/rex"
assert_not_contains "macOS does not run brew install over a non-Homebrew rex" \
    "$(< "$tmp/brew.log")" "install --cask"
rm -f "$tmp/install-bin/rex"

touch "$tmp/brew-fail"
run_rex_macos >/dev/null
assert_eq "a failed macOS brew install fails the component" "$?" "1"
assert_contains "a failed macOS brew install records an error" "$(< "$tmp/status")" \
    "$(printf 'error\tFailed to install rex-app')"

test_result
