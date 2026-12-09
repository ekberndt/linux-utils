#!/bin/bash
set -uo pipefail

# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"

NVIM_CONFIG="$HOME/.config/nvim"
NVIM_DATA="$HOME/.local/share/nvim"
NVIM_STATE="$HOME/.local/state/nvim"
NVIM_CACHE="$HOME/.cache/nvim"
LAZYVIM_STARTER_URL="https://github.com/LazyVim/starter"
BACKUP_SUFFIX="$(date +%Y%m%d-%H%M%S).bak"
NERD_FONT_URL="https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.tar.xz"
NERD_FONT_FAMILY="JetBrainsMono Nerd Font Mono"
TERMINAL_FONT_SIZE=13
LAZYVIM_FORMULAE=(
    neovim
    tree-sitter-cli
)

install_deps() {
    local packages=(
        ripgrep
        fd-find
        build-essential
        unzip
        curl
        git
    )
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        packages+=(fontconfig xclip xz-utils)
    fi

    local -a missing
    mapfile -t missing < <(missing_apt_packages "${packages[@]}")
    if ((${#missing[@]})) &&
        ! install_batch "apt packages" apt_install apt_installed "${missing[@]}"; then
        print_error "Failed to install dependencies"
        return 1
    fi

    # Debian names this binary fdfind; LazyVim expects fd.
    if ! is_installed "fd"; then
        run_as_root ln -sf "$(command -v fdfind)" /usr/local/bin/fd
        print_updated "fd -> fdfind"
    fi
}

# Collect before matching: `grep -q` exits on the first hit, and under pipefail
# the SIGPIPE it deals fc-list would read back as "font missing".
font_family_installed() {
    local family="$1" families
    families="$(fc-list : family | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" || return 1
    grep -Fxq "$family" <<<"$families"
}

install_homebrew_runtime() {
    local brew_path formula installed
    if ! brew_path="$(find_brew)"; then
        print_error "Homebrew is required to install LazyVim. Run 'installers/installer.sh homebrew' first."
        return 1
    fi

    # List once up front: `brew list --formula <name>` leaves brew's bash fast
    # path for Ruby on every package.
    installed=$'\n'"$(run_brew "$brew_path" list --formula 2>/dev/null)"$'\n'

    for formula in "${LAZYVIM_FORMULAE[@]}"; do
        if [[ "$installed" == *$'\n'"$formula"$'\n'* ]]; then
            print_success "$formula already installed"
            continue
        fi

        echo "Installing $formula via Homebrew..."
        if ! run_brew "$brew_path" install "$formula"; then
            print_error "Failed to install $formula"
            return 1
        fi
        print_installed "$formula"
    done

    eval "$(run_brew "$brew_path" shellenv)"
    hash -r

    if ! nvim --version | head -n1; then
        print_error "Installed Neovim, but nvim is not available on PATH"
        return 1
    fi
}

install_root_runtime() {
    local asset_arch install_dir archive url
    case "$(uname -m)" in
        x86_64) asset_arch="x86_64" ;;
        aarch64|arm64) asset_arch="arm64" ;;
        *)
            print_error "Unsupported architecture: $(uname -m)"
            return 1
            ;;
    esac

    install_dir="/opt/nvim-linux-$asset_arch"
    url="https://github.com/neovim/neovim/releases/latest/download/nvim-linux-$asset_arch.tar.gz"

    if [[ ! -x "$install_dir/bin/nvim" ]]; then
        archive="$(mktemp)"
        echo "Installing the latest stable Neovim release..."
        if ! curl -fsSL "$url" -o "$archive" || \
           ! run_as_root tar -xzf "$archive" -C /opt; then
            rm -f -- "$archive"
            print_error "Failed to install Neovim"
            return 1
        fi
        rm -f -- "$archive"
        print_installed "Neovim"
    fi
    run_as_root ln -sf "$install_dir/bin/nvim" /usr/local/bin/nvim

    if ! is_installed tree-sitter; then
        # Ubuntu's nodejs package is often too old; use NodeSource LTS.
        if ! is_installed npm; then
            echo "Installing Node.js LTS from NodeSource..."
            curl -fsSL https://deb.nodesource.com/setup_lts.x | run_as_root bash - || return 1
            run_as_root apt-get install -y nodejs || return 1
        fi
        echo "Installing tree-sitter-cli via npm..."
        run_as_root npm install -g tree-sitter-cli || return 1
        print_installed "tree-sitter-cli"
    fi

    if ! nvim --version | head -n1; then
        print_error "Installed Neovim, but nvim is not available on PATH"
        return 1
    fi
}

install_lazyvim_runtime() {
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        install_root_runtime
    else
        install_homebrew_runtime
    fi
}

install_nerd_font() {
    local font_dir="${XDG_DATA_HOME:-$HOME/.local/share}/fonts/JetBrainsMonoNerdFont"
    local archive

    if font_family_installed "$NERD_FONT_FAMILY"; then
        print_success "$NERD_FONT_FAMILY already available"
        return 0
    fi

    # Homebrew's font cask moves .ttf files into the installing user's home
    # while recording the cask globally in Caskroom, so other users on a shared
    # workstation never get the files. Install per user into XDG fonts instead.
    echo "Installing $NERD_FONT_FAMILY..."
    archive="$(mktemp)"
    if ! curl -fsSL "$NERD_FONT_URL" -o "$archive" ||
        ! mkdir -p "$font_dir" ||
        ! tar -xJf "$archive" -C "$font_dir"; then
        rm -f -- "$archive"
        print_error "Failed to install $NERD_FONT_FAMILY"
        return 1
    fi
    rm -f -- "$archive"
    print_installed "$NERD_FONT_FAMILY"

    # fontconfig only sees a newly added font directory after a rebuild.
    if ! fc-cache -f; then
        print_error "Failed to refresh font cache"
        return 1
    fi

    if ! font_family_installed "$NERD_FONT_FAMILY"; then
        print_error "Installed $NERD_FONT_FAMILY, but fontconfig cannot find it"
        return 1
    fi
}

configure_gnome_terminal_font() {
    if ! is_installed "gsettings"; then
        return 0
    fi

    local font_setting="$NERD_FONT_FAMILY $TERMINAL_FONT_SIZE"
    local profiles
    if ! profiles="$(gsettings get org.gnome.Terminal.ProfilesList list 2>/dev/null)"; then
        return 0
    fi

    local profile profile_schema changed=false
    # An empty list prints as "@as []".
    for profile in $(echo "${profiles#@as }" | tr -d "[]',"); do
        profile_schema="org.gnome.Terminal.Legacy.Profile:/org/gnome/terminal/legacy/profiles:/:$profile/"
        if [[ "$(gsettings get "$profile_schema" use-system-font)" == false &&
            "$(gsettings get "$profile_schema" font)" == "'$font_setting'" ]]; then
            continue
        fi
        if gsettings set "$profile_schema" use-system-font false &&
            gsettings set "$profile_schema" font "$font_setting"; then
            changed=true
        else
            print_warning "Could not set the GNOME Terminal font for profile $profile"
        fi
    done

    if [[ "$changed" == true ]]; then
        print_updated "GNOME Terminal font: $font_setting"
    fi
}

link_lazyvim_plugins() {
    local plugin_src f
    plugin_src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/plugins"
    [[ -d "$plugin_src" ]] || return 0
    mkdir -p "$NVIM_CONFIG/lua/plugins"
    for f in "$plugin_src"/*.lua; do
        [[ -e "$f" ]] || continue
        ln -sf "$f" "$NVIM_CONFIG/lua/plugins/$(basename "$f")"
    done
    print_success "Symlinked bundled plugin specs from $plugin_src"
}

install_lazyvim_config() {
    local dir
    if [[ -f "$NVIM_CONFIG/lua/config/lazy.lua" ]]; then
        print_success "LazyVim config already present at $NVIM_CONFIG"
        link_lazyvim_plugins
        return 0
    fi

    for dir in "$NVIM_CONFIG" "$NVIM_DATA" "$NVIM_STATE" "$NVIM_CACHE"; do
        if [[ -e "$dir" ]]; then
            mv "$dir" "${dir}.${BACKUP_SUFFIX}"
            print_warning "Backed up $dir → ${dir}.${BACKUP_SUFFIX}"
        fi
    done

    echo "Cloning LazyVim starter to $NVIM_CONFIG..."
    mkdir -p "$(dirname "$NVIM_CONFIG")"
    if ! git clone --depth=1 "$LAZYVIM_STARTER_URL" "$NVIM_CONFIG"; then
        print_error "Failed to clone LazyVim starter"
        return 1
    fi
    rm -rf "$NVIM_CONFIG/.git"

    link_lazyvim_plugins
    print_installed "LazyVim starter at $NVIM_CONFIG"
}

# "plugin commit" per locked plugin, with the 7-char short SHA git and Lazy use.
lazyvim_plugin_versions() {
    [[ -f "$NVIM_CONFIG/lazy-lock.json" ]] || return 0
    sed -nE 's/^[[:space:]]*"([^"]+)":.*"commit":[[:space:]]*"([0-9a-f]{7})[0-9a-f]*".*/\1 \2/p' \
        "$NVIM_CONFIG/lazy-lock.json"
}

sync_lazyvim_plugins() {
    local before
    before="$(lazyvim_plugin_versions)"
    echo "Syncing LazyVim plugins..."
    # Starter's bootstrap calls getchar() before exiting when cloning lazy.nvim
    # fails; under closed stdin, headless Neovim would wait forever without a UI.
    # Headless lazy.nvim also skips recording nonzero subprocess exits as task
    # errors, so wrap Task.spawn and exit 0 via quitall() only after a clean
    # LazySync; otherwise +cquit exits nonzero.
    if ! nvim --headless \
        --cmd "lua vim.fn.getchar = function() return 0 end" \
        "+lua local Task = require('lazy.manage.task'); local spawn = Task.spawn; function Task:spawn(cmd, opts) local ok = spawn(self, cmd, opts); if not ok then self:error('Command failed') end; return ok end" \
        "+autocmd User LazySync lua local Config = require('lazy.core.config'); if not require('lazy.manage.checker').has_errors() and Config.spec:report() == 0 and vim.iter(vim.tbl_values(Config.plugins)):all(function(p) return p._.installed end) then vim.cmd.quitall() end" \
        "+Lazy! sync" +cquit; then
        print_error "Failed to sync LazyVim plugins"
        return 1
    fi
    report_version_changes "$before" "$(lazyvim_plugin_versions)"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    if [[ "$(uname -s)" == Linux ]]; then
        install_deps || exit 1
    fi
    install_lazyvim_runtime || exit 1
    if [[ "$(uname -s)" == Linux && "${EUID:-$(id -u)}" -ne 0 ]]; then
        install_nerd_font || exit 1
        configure_gnome_terminal_font || exit 1
    fi
    install_lazyvim_config || exit 1
    sync_lazyvim_plugins || exit 1
fi
