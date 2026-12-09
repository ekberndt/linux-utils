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

if [[ "$(uname -s)" == Darwin ]]; then
    install_macos
    exit $?
fi

# The script adds Rex's APT repository, so the apt component upgrades it.
install_from_web_script rex https://pkgs.superlogical.com/rex/install.sh
