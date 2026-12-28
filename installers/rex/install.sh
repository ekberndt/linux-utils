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

# Exposes the personal server on the machine's normal tailnet IP via the host's
# tailscaled (owner-only auth, no embedded tsnet node). Only configured once
# Tailscale is connected because Rex refuses to start at all — even on its
# local Unix socket — if an --extra-listen address cannot bind.
configure_tailnet_listener() {
    local dropin="$HOME/.config/systemd/user/rex.service.d/override.conf"
    local rex_path content dropin_changed=false

    if ! is_installed tailscale; then
        return 0
    fi

    if ! tailscale status >/dev/null 2>&1; then
        print_warning "Tailscale is not connected; after 'sudo tailscale up', re-run 'installers/installer.sh rex' to enable $REX_TAILNET_LISTEN"
        return 0
    fi

    rex_path="$(command -v rex)"
    content="$(cat <<EOF
[Service]
ExecStart=
ExecStart=$rex_path server run --log-format text --extra-listen $REX_TAILNET_LISTEN
EOF
)"

    if [[ ! -f "$dropin" || "$(< "$dropin")" != "$content" ]]; then
        if ! mkdir -p "$(dirname "$dropin")" || ! printf '%s\n' "$content" > "$dropin"; then
            print_error "Failed to write $dropin"
            return 1
        fi
        if ! systemctl --user daemon-reload; then
            print_error "Wrote $dropin but 'systemctl --user daemon-reload' failed"
            return 1
        fi
        dropin_changed=true
    fi

    # rex.socket only listens on the local Unix socket, so enable rex.service
    # too so tailnet://:7297 comes up at boot. Never restart an active server:
    # restarting rex.service kills every program running in its sessions.
    if systemctl --user is-active --quiet rex.service 2>/dev/null; then
        local enabled_now=false
        if ! systemctl --user is-enabled --quiet rex.service 2>/dev/null; then
            if ! systemctl --user enable rex.service; then
                print_error "Failed to enable rex.service"
                return 1
            fi
            enabled_now=true
        fi
        if [[ "$dropin_changed" == true ]]; then
            print_updated "Rex tailnet listener ($REX_TAILNET_LISTEN)"
            print_warning "Rex is already running; restart when idle to listen on $REX_TAILNET_LISTEN: systemctl --user restart rex.service"
        elif [[ "$enabled_now" == true ]]; then
            print_updated "Rex user service enabled (rex.service)"
        else
            print_success "Rex tailnet listener already configured ($REX_TAILNET_LISTEN)"
        fi
        return 0
    fi

    if systemctl --user enable --now rex.service; then
        print_updated "Rex tailnet listener ($REX_TAILNET_LISTEN)"
    else
        print_error "Failed to enable Rex tailnet listener (rex.service)"
        return 1
    fi
}

# Superlogical's Linux package leaves every Rex service stopped. Configure the
# personal systemd user server (`rex.socket`) and lingering so remote Rex
# clients can connect natively (`ssh://user@host`) and sessions survive logout.
configure_linux_server() {
    local install_user

    if ! command -v systemctl >/dev/null 2>&1 ||
        ! systemctl --user show-environment >/dev/null 2>&1; then
        echo "skipping Rex user server setup (no active systemd user manager)"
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
