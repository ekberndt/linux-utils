#!/bin/bash
set -uo pipefail

# https://pkgs.superlogical.com/rex/
# https://www.superlogical.com/rex

# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"

REX_TAILNET_LISTEN="tailnet://:7297"

# Superlogical's install.sh supports Linux and FreeBSD only. On macOS,
# Homebrew's rex-app cask installs Rex.app (which auto-updates) and links rex.
install_macos() {
    local brew_path installed_casks

    use_local_bin

    if ! brew_path="$(find_brew)"; then
        if is_installed rex; then
            print_success "Already installed: rex"
            return 0
        fi
        print_error "Homebrew is required to install Rex on macOS: https://brew.sh"
        return 1
    fi

    installed_casks=$'\n'"$(run_brew "$brew_path" list --cask -1 2>/dev/null)"$'\n'
    if [[ "$installed_casks" == *$'\n'rex-app$'\n'* ]]; then
        print_success "Already installed: rex-app"
        return 0
    fi

    if is_installed rex; then
        print_skipped "rex at $(command -v rex) (left to the manager that installed it)"
        return 0
    fi

    echo "Installing Rex via Homebrew..."
    if ! run_brew "$brew_path" install --cask rex-app; then
        print_error "Failed to install rex-app"
        return 1
    fi
    print_installed "rex-app"
}

# Resolve a command on PATH to an absolute path, quoted for systemd ExecStart=
# when it contains characters systemd splits or interprets.
systemd_exec_path() {
    local cmd_path dir abs
    cmd_path="$(command -v "$1")" || return 1
    dir="$(cd "$(dirname "$cmd_path")" && pwd -P)" || return 1
    abs="$dir/$(basename "$cmd_path")"
    if [[ "$abs" == *[[:space:]\"\'\\]* ]]; then
        abs="${abs//\\/\\\\}"
        abs="${abs//\"/\\\"}"
        printf '"%s"\n' "$abs"
    else
        printf '%s\n' "$abs"
    fi
}

# Classify host Tailscale readiness from `tailscale status --peers=false --json`.
# Rex's tailnet:// listener admits only the Tailscale machine owner and refuses
# to start at all if no tailnet IP is bound, so Starting and tagged nodes are
# not ready.
tailscale_tailnet_state() {
    local status_json
    status_json="$(tailscale status --peers=false --json 2>/dev/null)" || {
        echo "disconnected"
        return 0
    }
    python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print("disconnected")
    sys.exit(0)
state = d.get("BackendState") or ""
ips = d.get("TailscaleIPs") or []
tags = (d.get("Self") or {}).get("Tags") or []
if state == "Running":
    if not ips:
        print("starting")
    elif tags:
        print("tagged")
    else:
        print("ready")
elif state == "NeedsMachineAuth":
    print("needs_approval")
elif state == "Starting":
    print("starting")
else:
    print("disconnected")
' <<<"$status_json"
}

# Remove the installer-owned drop-in so local/SSH Rex keeps starting when
# Tailscale is absent, disconnected, tagged, or bind-failing. Never touches
# user-owned override.conf.
remove_tailnet_dropin() {
    local dropin="$1"
    [[ -f "$dropin" ]] || return 0
    rm -f "$dropin"
    rmdir "$(dirname "$dropin")" 2>/dev/null || true
    systemctl --user daemon-reload 2>/dev/null || true
    if [[ "$(systemctl --user is-enabled rex.service 2>/dev/null)" == enabled ]]; then
        systemctl --user disable rex.service 2>/dev/null || true
    fi
}

# Exposes the personal server on the machine's normal tailnet IP via the host's
# tailscaled (owner-only auth, no embedded tsnet node). Uses a dedicated
# 10-tailnet.conf drop-in so user customizations in override.conf survive.
configure_tailnet_listener() {
    local config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
    local dropin="$config_home/systemd/user/rex.service.d/10-tailnet.conf"
    local ts_state rex_exec content loaded_exec
    local had_dropin=false prev_content="" dropin_changed=false reloaded=false
    local was_enabled=false

    # Never expose a root Rex server over the tailnet (datacenter is root-owned
    # and excludes Tailscale; tailnet:// authenticates the Tailscale machine
    # owner rather than the Linux account).
    if [[ "${EUID:-$(id -u)}" -eq 0 || "${INSTALLER_PROFILE:-}" == datacenter ]]; then
        return 0
    fi

    if ! is_installed tailscale; then
        if [[ -f "$dropin" ]]; then
            remove_tailnet_dropin "$dropin"
            print_updated "removed Rex tailnet listener (Tailscale not installed)"
        fi
        return 0
    fi

    ts_state="$(tailscale_tailnet_state)"
    if [[ "$ts_state" != ready ]]; then
        if [[ -f "$dropin" ]]; then
            remove_tailnet_dropin "$dropin"
            print_updated "removed Rex tailnet listener (Tailscale $ts_state)"
        fi
        case "$ts_state" in
            tagged)
                print_warning "Tailscale device is tagged (no machine owner); skipping owner-only Rex $REX_TAILNET_LISTEN"
                ;;
            needs_approval)
                print_warning "Tailscale is awaiting admin approval; approve this machine, then re-run 'installers/installer.sh rex' to enable $REX_TAILNET_LISTEN"
                ;;
            starting)
                print_warning "Tailscale is still starting (no tailnet IP yet); re-run 'installers/installer.sh rex' once connected to enable $REX_TAILNET_LISTEN"
                ;;
            *)
                print_warning "Tailscale is not connected; after 'sudo tailscale up', re-run 'installers/installer.sh rex' to enable $REX_TAILNET_LISTEN"
                ;;
        esac
        return 0
    fi

    if ! rex_exec="$(systemd_exec_path rex)"; then
        print_error "Could not resolve absolute path for rex"
        return 1
    fi
    content="$(cat <<EOF
[Service]
ExecStart=
ExecStart=$rex_exec server run --log-format text --extra-listen $REX_TAILNET_LISTEN
EOF
)"

    if [[ -f "$dropin" ]]; then
        had_dropin=true
        prev_content="$(< "$dropin")"
    fi

    if [[ "$had_dropin" == false || "$prev_content" != "$content" ]]; then
        if ! mkdir -p "$(dirname "$dropin")" || ! printf '%s\n' "$content" > "$dropin"; then
            print_error "Failed to write $dropin"
            return 1
        fi
        dropin_changed=true
    fi

    if [[ "$dropin_changed" == true ||
        "$(systemctl --user show -p NeedDaemonReload --value rex.service 2>/dev/null)" == yes ]]; then
        if ! systemctl --user daemon-reload; then
            print_error "Wrote $dropin but 'systemctl --user daemon-reload' failed"
            return 1
        fi
        reloaded=true
    fi

    loaded_exec="$(systemctl --user show -p ExecStart --value rex.service 2>/dev/null)"
    if [[ -n "$loaded_exec" && "$loaded_exec" != *"--extra-listen $REX_TAILNET_LISTEN"* ]]; then
        print_warning "Another rex.service drop-in overrides ExecStart without $REX_TAILNET_LISTEN; add --extra-listen $REX_TAILNET_LISTEN there to enable it"
        return 0
    fi

    # Match exact "enabled" (not "enabled-runtime") for boot persistence.
    [[ "$(systemctl --user is-enabled rex.service 2>/dev/null)" == enabled ]] && was_enabled=true

    # rex.socket only listens on the local Unix socket, so enable rex.service
    # too so tailnet://:7297 comes up at boot. Never restart an active server:
    # restarting rex.service kills every program running in its sessions.
    if systemctl --user is-active --quiet rex.service 2>/dev/null; then
        local enabled_now=false live_has_tailnet=false
        if [[ "$was_enabled" == false ]]; then
            if ! systemctl --user enable rex.service; then
                print_error "Failed to enable rex.service"
                return 1
            fi
            enabled_now=true
        fi

        if rex --autostart=false server status 2>/dev/null | grep -Fq "listener: $REX_TAILNET_LISTEN"; then
            live_has_tailnet=true
        fi

        if [[ "$dropin_changed" == true || "$reloaded" == true ]]; then
            print_updated "Rex tailnet listener ($REX_TAILNET_LISTEN)"
        elif [[ "$enabled_now" == true ]]; then
            print_updated "Rex user service enabled (rex.service)"
        fi

        if [[ "$live_has_tailnet" == false ]]; then
            print_warning "Rex is running without $REX_TAILNET_LISTEN; restart when idle to apply: systemctl --user restart rex.service"
        elif [[ "$dropin_changed" == false && "$reloaded" == false && "$enabled_now" == false ]]; then
            print_success "Rex tailnet listener already configured ($REX_TAILNET_LISTEN)"
        fi
        return 0
    fi

    if systemctl --user enable --now rex.service; then
        print_updated "Rex tailnet listener ($REX_TAILNET_LISTEN)"
        return 0
    fi

    # Roll back a fresh drop-in when the first start fails (e.g., port 7297
    # occupied) so local/SSH Rex keeps starting through rex.socket.
    if [[ "$dropin_changed" == true ]]; then
        if [[ "$had_dropin" == true ]]; then
            printf '%s\n' "$prev_content" > "$dropin" 2>/dev/null || true
        else
            rm -f "$dropin"
            rmdir "$(dirname "$dropin")" 2>/dev/null || true
        fi
        systemctl --user daemon-reload 2>/dev/null || true
    fi
    if [[ "$was_enabled" == false ]]; then
        systemctl --user disable rex.service 2>/dev/null || true
    fi
    print_error "Failed to start Rex with $REX_TAILNET_LISTEN (reverted drop-in so local/SSH Rex still works)"
    return 1
}

# Superlogical's Linux package leaves every Rex service stopped. Configure the
# personal systemd user server (`rex.socket`) and lingering so remote Rex
# clients can connect natively (`ssh://user@host`) and sessions survive logout.
configure_linux_server() {
    local install_user

    if ! command -v systemctl >/dev/null 2>&1 ||
        ! systemctl --user show-environment >/dev/null 2>&1; then
        if [[ "${EUID:-$(id -u)}" -ne 0 && "${INSTALLER_PROFILE:-}" != datacenter ]] &&
            is_installed tailscale; then
            print_warning "skipping Rex user server and $REX_TAILNET_LISTEN (no active systemd user manager)"
        else
            echo "skipping Rex user server setup (no active systemd user manager)"
        fi
        return 0
    fi

    if systemctl --user is-enabled --quiet rex.socket 2>/dev/null &&
        systemctl --user is-active --quiet rex.socket 2>/dev/null; then
        print_success "Rex user server already active (rex.socket)"
    elif rex server install; then
        print_updated "Rex user server (rex.socket)"
    else
        print_error "Failed to configure Rex user server"
        return 1
    fi

    if command -v loginctl >/dev/null 2>&1; then
        install_user="$(id -un)"
        if [[ "$(loginctl show-user "$install_user" -p Linger --value 2>/dev/null)" == yes ]]; then
            print_success "already lingering: $install_user (Rex sessions survive logout)"
        elif run_as_root loginctl enable-linger "$install_user"; then
            print_updated "lingering for $install_user (Rex sessions survive logout)"
        else
            print_warning "could not enable lingering; Rex sessions will end on logout"
        fi
    fi

    configure_tailnet_listener
}

if [[ "$(uname -s)" == Darwin ]]; then
    install_macos
    exit $?
fi

# The script adds Rex's APT repository, so the apt component upgrades it.
install_from_web_script rex https://pkgs.superlogical.com/rex/install.sh || exit 1
configure_linux_server
