#!/bin/bash
set -uo pipefail

# https://pkgs.superlogical.com/rex/
# https://www.superlogical.com/rex

# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"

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
}

if [[ "$(uname -s)" == Darwin ]]; then
    install_macos
    exit $?
fi

# The script adds Rex's APT repository, so the apt component upgrades it.
install_from_web_script rex https://pkgs.superlogical.com/rex/install.sh || exit 1
configure_linux_server
