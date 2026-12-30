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
for cmd in sh bash dirname basename grep tail chmod cat id mkdir rm rmdir python3; do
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
    "--autostart=false server status")
        echo "listener: unix:///run/user/1000/rex/server.sock (unix, peer_credentials, primary)"
        [[ -e "$REX_LIVE_TAILNET" ]] && echo "listener: tailnet://:7297 at 100.64.0.1:7297 (tailscale, tailscale_owner)"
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
read_effective_exec() {
    local cfg="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/rex.service.d"
    local line="" f
    if [[ -d "$cfg" ]]; then
        for f in "$cfg"/*.conf; do
            [[ -f "$f" ]] || continue
            local ex
            ex="$(grep '^ExecStart=.' "$f" | tail -n 1 || true)"
            [[ -n "$ex" ]] && line="${ex#ExecStart=}"
        done
    fi
    if [[ -n "$line" ]]; then
        printf '{ path=rex ; argv[]=%s }\n' "$line"
    else
        printf '{ path=/usr/bin/rex ; argv[]=/usr/bin/rex server run --log-format text }\n'
    fi
}
case "$*" in
    "--user show-environment")
        [[ -e "$REX_NO_USER_BUS" ]] && exit 1
        exit 0
        ;;
    "--user is-enabled --quiet rex.socket"|"--user is-active --quiet rex.socket")
        [[ -e "$REX_SOCKET_ACTIVE" ]]
        exit $?
        ;;
    "--user is-enabled rex.service")
        if [[ -e "$REX_SERVICE_ENABLED" ]]; then
            echo enabled
            exit 0
        elif [[ -e "$REX_SERVICE_RUNTIME" ]]; then
            echo enabled-runtime
            exit 0
        fi
        echo disabled
        exit 1
        ;;
    "--user is-active --quiet rex.service")
        [[ -e "$REX_SERVICE_ACTIVE" ]]
        exit $?
        ;;
    "--user show -p NeedDaemonReload --value rex.service")
        [[ -e "$REX_NEED_RELOAD" ]] && echo yes || echo no
        exit 0
        ;;
    "--user show -p ExecStart --value rex.service")
        if [[ -f "$REX_LOADED_EXEC" ]]; then
            cat "$REX_LOADED_EXEC"
        else
            read_effective_exec
        fi
        exit 0
        ;;
    "--user daemon-reload")
        if [[ -e "$REX_DAEMON_RELOAD_FAIL" ]]; then
            : > "$REX_NEED_RELOAD"
            exit 1
        fi
        rm -f "$REX_NEED_RELOAD"
        read_effective_exec > "$REX_LOADED_EXEC"
        exit 0
        ;;
    "--user enable --now rex.service")
        [[ -e "$REX_SERVICE_ENABLE_FAIL" ]] && exit 1
        rm -f "$REX_SERVICE_RUNTIME"
        : > "$REX_SERVICE_ENABLED"
        if [[ -e "$REX_SERVICE_START_FAIL" ]]; then
            exit 1
        fi
        : > "$REX_SERVICE_ACTIVE"
        if grep -Fq -- "--extra-listen tailnet://:7297" "$REX_LOADED_EXEC" 2>/dev/null; then
            : > "$REX_LIVE_TAILNET"
        fi
        exit 0
        ;;
    "--user enable rex.service")
        [[ -e "$REX_SERVICE_ENABLE_FAIL" ]] && exit 1
        rm -f "$REX_SERVICE_RUNTIME"
        : > "$REX_SERVICE_ENABLED"
        exit 0
        ;;
    "--user disable rex.service")
        rm -f "$REX_SERVICE_ENABLED" "$REX_SERVICE_RUNTIME"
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
    local profile="${2:-}"
    local xdg="${3:-}"
    local rex_dir="${4:-$tmp/install-bin}"
    : > "$tmp/status"
    env -i \
        HOME="$tmp/home" \
        ${xdg:+XDG_CONFIG_HOME="$xdg"} \
        ${profile:+INSTALLER_PROFILE="$profile"} \
        PATH="$rex_dir:${extra_path:+$extra_path:}$tmp/systemd-bin:$tmp/bin:$tmp/sysbin" \
        CURL_LOG="$tmp/curl.log" \
        CURL_FAIL="$tmp/curl-fail" \
        REX_LOG="$tmp/rex.log" \
        REX_SERVER_FAIL="$tmp/rex-server-fail" \
        REX_SOCKET_ACTIVE="$tmp/rex-socket-active" \
        REX_SERVICE_ENABLED="$tmp/rex-service-enabled" \
        REX_SERVICE_RUNTIME="$tmp/rex-service-runtime" \
        REX_SERVICE_ACTIVE="$tmp/rex-service-active" \
        REX_LIVE_TAILNET="$tmp/rex-live-tailnet" \
        REX_NEED_RELOAD="$tmp/rex-need-reload" \
        REX_LOADED_EXEC="$tmp/rex-loaded-exec" \
        REX_NO_USER_BUS="$tmp/rex-no-user-bus" \
        REX_DAEMON_RELOAD_FAIL="$tmp/rex-daemon-reload-fail" \
        REX_SERVICE_ENABLE_FAIL="$tmp/rex-service-enable-fail" \
        REX_SERVICE_START_FAIL="$tmp/rex-service-start-fail" \
        REX_LINGER_ACTIVE="$tmp/rex-linger-active" \
        TAILSCALE_STATE_FILE="$tmp/tailscale-state" \
        INSTALL_BIN="$tmp/install-bin" \
        INSTALLER_STATUS_FILE="$tmp/status" \
        bash "$ROOT/installers/rex/install.sh"
}

: > "$tmp/rex.log"
rm -f "$tmp/rex-socket-active" "$tmp/rex-linger-active" "$tmp/rex-service-enabled" \
    "$tmp/rex-service-runtime" "$tmp/rex-service-active" "$tmp/rex-live-tailnet" \
    "$tmp/rex-need-reload" "$tmp/rex-loaded-exec" "$tmp/rex-no-user-bus"
sd_out="$(run_rex_linux_systemd)"
assert_eq "Linux install with systemd configures Rex user server" "$?" "0"
assert_contains "it runs rex server install" "$(< "$tmp/rex.log")" "rex server install"
assert_contains "it enables lingering" "$(< "$tmp/rex.log")" "loginctl enable-linger"
assert_contains "it reports Rex user server updated" "$(< "$tmp/status")" \
    "$(printf 'updated\tRex user server (rex.socket)')"
assert_contains "it reports lingering enabled" "$sd_out" "lingering for"
assert_eq "without Tailscale it writes no rex.service drop-in" \
    "$([[ -e "$tmp/home/.config/systemd/user/rex.service.d/10-tailnet.conf" ]] && echo yes || echo no)" "no"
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

# --- Linux with Tailscale: 10-tailnet.conf drop-in + rex.service ------------

mkdir -p "$tmp/ts-bin"
cat > "$tmp/ts-bin/tailscale" <<'TS'
#!/bin/bash
[[ "$*" == "status --peers=false --json" ]] || exit 2
case "$(cat "$TAILSCALE_STATE_FILE" 2>/dev/null)" in
    ready)
        echo '{"BackendState":"Running","TailscaleIPs":["100.64.0.1"],"Self":{"Tags":null}}'
        exit 0
        ;;
    starting)
        echo '{"BackendState":"Starting","TailscaleIPs":[],"Self":{"Tags":null}}'
        exit 0
        ;;
    running_no_ip)
        echo '{"BackendState":"Running","TailscaleIPs":[],"Self":{"Tags":null}}'
        exit 0
        ;;
    tagged)
        echo '{"BackendState":"Running","TailscaleIPs":["100.64.0.1"],"Self":{"Tags":["tag:server"]}}'
        exit 0
        ;;
    needs_approval)
        echo '{"BackendState":"NeedsMachineAuth","TailscaleIPs":[],"Self":{"Tags":null}}'
        exit 0
        ;;
    logged_out)
        echo '{"BackendState":"NeedsLogin","TailscaleIPs":[],"Self":{"Tags":null}}'
        exit 0
        ;;
    *)
        exit 1
        ;;
esac
TS
chmod +x "$tmp/ts-bin/tailscale"

DROPIN="$tmp/home/.config/systemd/user/rex.service.d/10-tailnet.conf"
OVERRIDE="$tmp/home/.config/systemd/user/rex.service.d/override.conf"
REX_ABS="$(cd "$tmp/install-bin" && pwd -P)/rex"
EXPECTED_DROPIN="$(cat <<EOF
[Service]
ExecStart=
ExecStart=$REX_ABS server run --log-format text --extra-listen tailnet://:7297
EOF
)"

# Datacenter profile never configures tailnet:// even when Tailscale is ready.
: > "$tmp/rex.log"
echo ready > "$tmp/tailscale-state"
rm -f "$DROPIN" "$tmp/rex-service-enabled" "$tmp/rex-service-active" "$tmp/rex-live-tailnet" "$tmp/rex-loaded-exec"
dc_ts_out="$(run_rex_linux_systemd "$tmp/ts-bin" datacenter)"
assert_eq "datacenter profile skips tailnet listener cleanly" "$?" "0"
assert_not_contains "datacenter profile does not mention tailnet listener" "$dc_ts_out" "tailnet://:7297"
assert_eq "datacenter profile writes no tailnet drop-in" "$([[ -e "$DROPIN" ]] && echo yes || echo no)" "no"
assert_not_contains "datacenter profile does not enable rex.service" "$(< "$tmp/rex.log")" "systemctl --user enable"
assert_eq "datacenter profile records no status change when socket is active" "$(< "$tmp/status")" ""

# Missing systemd user manager on a Tailscale workstation warns visibly.
: > "$tmp/rex.log"
touch "$tmp/rex-no-user-bus"
no_bus_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "missing user bus does not fail" "$?" "0"
assert_contains "missing user bus with Tailscale warns visibly" "$no_bus_out" "no active systemd user manager"
assert_contains "missing user bus with Tailscale records warning" "$(< "$tmp/status")" "warn"$'\t'"skipping Rex user server and tailnet://:7297"
rm -f "$tmp/rex-no-user-bus"

# Tailscale states that are NOT ready: logged_out, starting, running_no_ip,
# needs_approval, tagged. None write a drop-in or enable rex.service.
for ts_case in logged_out starting running_no_ip needs_approval tagged; do
    : > "$tmp/rex.log"
    echo "$ts_case" > "$tmp/tailscale-state"
    rm -f "$DROPIN" "$tmp/rex-service-enabled" "$tmp/rex-service-active"
    out="$(run_rex_linux_systemd "$tmp/ts-bin")"
    assert_eq "Tailscale state $ts_case does not fail" "$?" "0"
    assert_eq "Tailscale state $ts_case writes no drop-in" "$([[ -e "$DROPIN" ]] && echo yes || echo no)" "no"
    assert_not_contains "Tailscale state $ts_case does not enable rex.service" "$(< "$tmp/rex.log")" "systemctl --user enable"
    assert_contains "Tailscale state $ts_case records warning" "$(< "$tmp/status")" "warn"$'\t'
    case "$ts_case" in
        logged_out) assert_contains "logged_out mentions tailscale up" "$out" "sudo tailscale up" ;;
        starting|running_no_ip) assert_contains "$ts_case mentions still starting" "$out" "still starting" ;;
        needs_approval)
            assert_contains "needs_approval mentions admin approval" "$out" "admin approval"
            assert_not_contains "needs_approval does not tell user to run tailscale up" "$out" "sudo tailscale up"
            ;;
        tagged) assert_contains "tagged explains no machine owner" "$out" "no machine owner" ;;
    esac
done

# Tailscale ready, fresh server (rex.service not active): writes 10-tailnet.conf,
# reloads systemd, and enables + starts rex.service.
: > "$tmp/rex.log"
echo ready > "$tmp/tailscale-state"
rm -f "$DROPIN" "$OVERRIDE" "$tmp/rex-service-enabled" "$tmp/rex-service-active" "$tmp/rex-live-tailnet" "$tmp/rex-loaded-exec"
ts_fresh_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "ready Tailscale configures tailnet listener" "$?" "0"
assert_eq "drop-in runs the absolute rex binary with tailnet://:7297" "$(< "$DROPIN")" "$EXPECTED_DROPIN"
assert_contains "it reloads systemd after writing drop-in" "$(< "$tmp/rex.log")" "systemctl --user daemon-reload"
assert_contains "it enables and starts inactive rex.service" "$(< "$tmp/rex.log")" "systemctl --user enable --now rex.service"
assert_contains "fresh tailnet config records updated status" "$(< "$tmp/status")" \
    "$(printf 'updated\tRex tailnet listener (tailnet://:7297)')"
assert_not_contains "fresh tailnet config needs no restart warning" "$ts_fresh_out" "restart rex.service"

# Converged re-run: drop-in matches, rex.service is enabled & active, live server
# reports listener: tailnet://:7297.
: > "$tmp/rex.log"
ts_rerun_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "converged Tailscale re-run succeeds" "$?" "0"
assert_eq "converged Tailscale re-run records nothing" "$(< "$tmp/status")" ""
assert_not_contains "converged re-run skips daemon-reload" "$(< "$tmp/rex.log")" "daemon-reload"
assert_not_contains "converged re-run skips enable" "$(< "$tmp/rex.log")" "systemctl --user enable"
assert_not_contains "converged re-run skips restart" "$(< "$tmp/rex.log")" "systemctl --user restart"
assert_contains "converged re-run reports listener configured" "$ts_rerun_out" \
    "Rex tailnet listener already configured (tailnet://:7297)"

# User's override.conf with Environment= is preserved alongside 10-tailnet.conf.
: > "$tmp/rex.log"
printf '[Service]\nEnvironment=EDITOR=nvim\n' > "$OVERRIDE"
rm -f "$DROPIN" "$tmp/rex-service-enabled" "$tmp/rex-service-active" "$tmp/rex-live-tailnet" "$tmp/rex-loaded-exec"
run_rex_linux_systemd "$tmp/ts-bin" >/dev/null
assert_eq "user override.conf Environment= is preserved" "$(< "$OVERRIDE")" "$(printf '[Service]\nEnvironment=EDITOR=nvim')"
assert_eq "10-tailnet.conf is written beside override.conf" "$(< "$DROPIN")" "$EXPECTED_DROPIN"

# User's override.conf with custom ExecStart (without tailnet://) is preserved
# and warned instead of clobbered or falsely reported as configured.
: > "$tmp/rex.log"
printf '[Service]\nExecStart=\nExecStart=/usr/bin/rex server run --log-format text --block-dir %%h/rex-blocks\n' > "$OVERRIDE"
rm -f "$DROPIN" "$tmp/rex-loaded-exec" "$tmp/rex-service-active" "$tmp/rex-live-tailnet"
shadow_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "shadowed ExecStart does not fail" "$?" "0"
assert_contains "user custom ExecStart in override.conf is untouched" "$(< "$OVERRIDE")" "--block-dir"
assert_contains "shadowed ExecStart emits warning" "$shadow_out" "overrides ExecStart without tailnet://:7297"
assert_contains "shadowed ExecStart records warn status" "$(< "$tmp/status")" "warn"$'\t'"Another rex.service drop-in overrides ExecStart"
rm -f "$OVERRIDE" "$tmp/rex-loaded-exec"

# Cleanup when Tailscale is later logged out or uninstalled: removes 10-tailnet.conf
# and disables rex.service so local/SSH Rex keeps starting cleanly.
: > "$tmp/rex.log"
echo logged_out > "$tmp/tailscale-state"
rm -f "$tmp/rex-service-active" "$tmp/rex-live-tailnet"
: > "$tmp/rex-service-enabled"
run_rex_linux_systemd "$tmp/ts-bin" >/dev/null
assert_eq "logged-out Tailscale removes 10-tailnet.conf" "$([[ -e "$DROPIN" ]] && echo yes || echo no)" "no"
assert_eq "logged-out Tailscale disables rex.service" "$([[ -e "$tmp/rex-service-enabled" ]] && echo yes || echo no)" "no"
assert_contains "logged-out cleanup reloads systemd" "$(< "$tmp/rex.log")" "systemctl --user daemon-reload"

echo ready > "$tmp/tailscale-state"
run_rex_linux_systemd "$tmp/ts-bin" >/dev/null
: > "$tmp/rex.log"
rm -f "$tmp/rex-service-active" "$tmp/rex-live-tailnet"
run_rex_linux_systemd >/dev/null
assert_eq "uninstalled Tailscale removes 10-tailnet.conf" "$([[ -e "$DROPIN" ]] && echo yes || echo no)" "no"
assert_eq "uninstalled Tailscale disables rex.service" "$([[ -e "$tmp/rex-service-enabled" ]] && echo yes || echo no)" "no"

# Rollback when initial enable --now rex.service fails (e.g., port 7297 in use):
# leaves no broken drop-in and no enabled rex.service behind.
: > "$tmp/rex.log"
echo ready > "$tmp/tailscale-state"
rm -f "$DROPIN" "$tmp/rex-service-enabled" "$tmp/rex-service-active" "$tmp/rex-live-tailnet" "$tmp/rex-loaded-exec"
touch "$tmp/rex-service-start-fail"
run_rex_linux_systemd "$tmp/ts-bin" >/dev/null
assert_eq "failed initial start fails the component" "$?" "1"
assert_eq "failed initial start removes the fresh drop-in" "$([[ -e "$DROPIN" ]] && echo yes || echo no)" "no"
assert_eq "failed initial start disables rex.service again" "$([[ -e "$tmp/rex-service-enabled" ]] && echo yes || echo no)" "no"
assert_contains "failed initial start records rollback error" "$(< "$tmp/status")" "reverted drop-in"
rm -f "$tmp/rex-service-start-fail"

# Existing active server with no tailnet listener yet: Run 1 writes drop-in,
# enables rex.service without restarting, and warns. Run 2 STILL warns until
# the live server actually restarts and reports listener: tailnet://:7297.
: > "$tmp/rex.log"
rm -f "$DROPIN" "$tmp/rex-service-enabled" "$tmp/rex-live-tailnet" "$tmp/rex-loaded-exec"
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
    "warn"$'\t'"Rex is running without tailnet://:7297"

: > "$tmp/rex.log"
ts_pending_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "second run before restart succeeds" "$?" "0"
assert_contains "second run before restart still warns user" "$ts_pending_out" "systemctl --user restart rex.service"
assert_contains "second run before restart still records warning" "$(< "$tmp/status")" \
    "warn"$'\t'"Rex is running without tailnet://:7297"

# Once the live server restarts with tailnet://:7297, re-run converges cleanly.
: > "$tmp/rex.log"
: > "$tmp/rex-live-tailnet"
ts_after_restart="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "post-restart re-run succeeds" "$?" "0"
assert_eq "post-restart re-run records nothing" "$(< "$tmp/status")" ""
assert_not_contains "post-restart re-run clears restart warning" "$ts_after_restart" "restart rex.service"

# enabled-runtime is NOT persistent: installer runs enable rex.service.
: > "$tmp/rex.log"
rm -f "$tmp/rex-service-enabled"
: > "$tmp/rex-service-runtime"
: > "$tmp/rex-service-active"
: > "$tmp/rex-live-tailnet"
rt_out="$(run_rex_linux_systemd "$tmp/ts-bin")"
assert_eq "runtime-enabled server upgrade to persistent enable succeeds" "$?" "0"
assert_contains "runtime-enabled triggers persistent enable" "$(< "$tmp/rex.log")" "systemctl --user enable rex.service"
assert_eq "rex.service is now persistently enabled" "$([[ -e "$tmp/rex-service-enabled" ]] && echo yes || echo no)" "yes"
assert_not_contains "runtime-enabled with live tailnet needs no restart warning" "$rt_out" "restart rex.service"
assert_contains "records rex.service enabled" "$(< "$tmp/status")" \
    "$(printf 'updated\tRex user service enabled (rex.service)')"

# Failed daemon-reload is repaired on the next run via NeedDaemonReload=yes.
rm -f "$DROPIN" "$tmp/rex-loaded-exec"
touch "$tmp/rex-daemon-reload-fail"
run_rex_linux_systemd "$tmp/ts-bin" >/dev/null
assert_eq "failed daemon-reload fails the component" "$?" "1"
assert_contains "failed daemon-reload records error" "$(< "$tmp/status")" "daemon-reload"
rm -f "$tmp/rex-daemon-reload-fail"
: > "$tmp/rex.log"
run_rex_linux_systemd "$tmp/ts-bin" >/dev/null
assert_eq "re-run after failed daemon-reload succeeds" "$?" "0"
assert_contains "re-run repairs failed daemon-reload via NeedDaemonReload" "$(< "$tmp/rex.log")" "systemctl --user daemon-reload"

# Non-default paths: XDG_CONFIG_HOME, spaces in binary path, relative PATH entry.
custom_xdg="$tmp/custom-xdg"
mkdir -p "$tmp/My Tools"
cp "$tmp/install-bin/rex" "$tmp/My Tools/rex"
chmod +x "$tmp/My Tools/rex"
rm -f "$tmp/rex-service-enabled" "$tmp/rex-service-active" "$tmp/rex-live-tailnet" "$tmp/rex-loaded-exec"
run_rex_linux_systemd "$tmp/ts-bin" "" "$custom_xdg" "$tmp/My Tools" >/dev/null
assert_eq "spaced binary + XDG_CONFIG_HOME succeeds" "$?" "0"
SPACED_ABS="$(cd "$tmp/My Tools" && pwd -P)/rex"
assert_eq "XDG_CONFIG_HOME drop-in quotes spaced ExecStart path" \
    "$(< "$custom_xdg/systemd/user/rex.service.d/10-tailnet.conf")" \
    "$(printf '[Service]\nExecStart=\nExecStart="%s" server run --log-format text --extra-listen tailnet://:7297' "$SPACED_ABS")"

mkdir -p "$tmp/rel-dir"
cp "$tmp/install-bin/rex" "$tmp/rel-dir/rex"
chmod +x "$tmp/rel-dir/rex"
rm -f "$DROPIN" "$tmp/rex-service-enabled" "$tmp/rex-service-active" "$tmp/rex-live-tailnet" "$tmp/rex-loaded-exec"
(cd "$tmp" && run_rex_linux_systemd "$tmp/ts-bin" "" "" "./rel-dir" >/dev/null)
assert_eq "relative PATH entry succeeds" "$?" "0"
REL_ABS="$(cd "$tmp/rel-dir" && pwd -P)/rex"
assert_eq "relative PATH entry is resolved to absolute ExecStart" "$(< "$DROPIN")" \
    "$(printf '[Service]\nExecStart=\nExecStart=%s server run --log-format text --extra-listen tailnet://:7297' "$REL_ABS")"

# Failed rex.service enable fails the component.
rm -f "$tmp/rex-service-enabled" "$tmp/rex-service-active" "$tmp/rex-live-tailnet"
touch "$tmp/rex-service-enable-fail"
run_rex_linux_systemd "$tmp/ts-bin" >/dev/null
assert_eq "failed rex.service enable fails the component" "$?" "1"
assert_contains "failed rex.service enable records error" "$(< "$tmp/status")" "Failed to start Rex with tailnet://:7297"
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
