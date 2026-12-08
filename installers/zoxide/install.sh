#!/bin/bash
set -uo pipefail

# zoxide installer
# Downloads the latest release tarball from GitHub releases into ~/.local/bin
# rather than piping upstream's install.sh, which queries the unauthenticated
# GitHub REST API and trips its rate limit.
# https://github.com/ajeetdsouza/zoxide#installation

# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"

REPO="ajeetdsouza/zoxide"
BIN_DIR="$HOME/.local/bin"
MAN_DIR="$HOME/.local/share/man/man1"
BASHRC="$HOME/.bashrc"
# A tmux server started by systemd does not inherit the login shell's PATH.
# Its panes still source .bashrc, so make the binary available there before
# asking it to generate the shell integration.
# shellcheck disable=SC2016 # Expanded when .bashrc is sourced, not here.
PATH_LINE='[[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"'
# shellcheck disable=SC2016 # Expanded when .bashrc is sourced, not here.
INIT_LINE='eval "$(zoxide init bash)"'

zoxide_target() {
    local arch os
    case "$(uname -m)" in
        x86_64) arch="x86_64" ;;
        aarch64|arm64) arch="aarch64" ;;
        *)
            print_error "Unsupported architecture: $(uname -m)"
            return 1
            ;;
    esac
    case "$(uname -s)" in
        Linux) os="unknown-linux-musl" ;;
        Darwin) os="apple-darwin" ;;
        *)
            print_error "Unsupported OS: $(uname -s)"
            return 1
            ;;
    esac
    printf '%s-%s\n' "$arch" "$os"
}

# Download and extract into a temporary directory before replacing the binary
# in place, so a failed download never truncates the installed copy.
install_zoxide_release() {
    local tag="$1" target archive tmp page rc=0
    target="$(zoxide_target)" || return 1
    archive="zoxide-${tag#v}-${target}.tar.gz"
    tmp="$(mktemp -d)" || return 1
    if curl -fsSL "https://github.com/${REPO}/releases/download/${tag}/${archive}" \
            -o "$tmp/$archive" &&
        tar -xzf "$tmp/$archive" -C "$tmp" &&
        [[ -f "$tmp/zoxide" ]] &&
        mkdir -p "$BIN_DIR" &&
        install -m 0755 "$tmp/zoxide" "$BIN_DIR/zoxide"; then
        if [[ -d "$tmp/man/man1" ]]; then
            mkdir -p "$MAN_DIR"
            for page in "$tmp/man/man1/"*; do
                [[ -f "$page" ]] && cp "$page" "$MAN_DIR/"
            done
        fi
    else
        rc=1
    fi
    rm -rf "$tmp"
    return "$rc"
}

# First on PATH so our copy wins over another manager's, matching install_or_update.
export PATH="$BIN_DIR:$PATH"
if path="$(command -v zoxide 2>/dev/null)" && [[ "$path" != "$BIN_DIR/zoxide" ]]; then
    print_skipped "zoxide at $path (left to the manager that installed it)"
else
    installed=""
    if [[ -x "$BIN_DIR/zoxide" ]]; then
        installed="$(cli_version "$BIN_DIR/zoxide")"
        if [[ -z "$installed" ]]; then
            print_error "Could not read the installed zoxide version"
            exit 1
        fi
    fi
    if ! latest="$(latest_release "$REPO")"; then
        print_error "Could not find the latest $REPO release"
        exit 1
    fi
    if [[ -z "$installed" ]] || version_newer "$latest" "$installed"; then
        echo "Downloading zoxide ${latest}..."
        if ! install_zoxide_release "$latest"; then
            print_error "Failed to install zoxide ${latest}"
            exit 1
        fi
        if [[ -n "$installed" ]]; then
            print_updated "zoxide $installed -> ${latest#v}"
        else
            print_installed "zoxide (${latest#v})"
        fi
    fi
fi

# README step 2: add init to the end of ~/.bashrc.
if [[ -f "$BASHRC" ]] && grep -Fq 'zoxide init bash' "$BASHRC"; then
    print_success "already configured: $BASHRC"
    exit 0
fi

{
    echo ""
    echo "# zoxide"
    echo "$PATH_LINE"
    echo "$INIT_LINE"
} >> "$BASHRC"
print_updated "$BASHRC (zoxide init)"
