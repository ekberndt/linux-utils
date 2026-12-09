#!/bin/bash
set -euo pipefail

# Merge ~/.ssh/config and, on Linux, run a persistent user OpenSSH ssh-agent
# (replacing gpg-agent's SSH socket) and install the SSH daemon's key-only
# authentication policy. Honors DRY_RUN, SSH_CONFIG_DIR, SSH_AGENT_BIN,
# SSHD_BIN, and SSHD_TARGET_CONFIG.

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

TARGET="${SSH_CONFIG_DIR:-$HOME/.ssh}"

if [[ "$DRY_RUN" == false ]]; then
    mkdir -p "$TARGET"
    chmod 0700 "$TARGET"
fi
inject_config ssh/config "$TARGET/config"
if [[ "$DRY_RUN" == false && -f "$TARGET/config" ]]; then
    chmod 0600 "$TARGET/config"
fi

install_user_ssh_agent() {
    local xdg_config="${XDG_CONFIG_HOME:-$HOME/.config}"
    local unit_src="$CONFIG_DIR/ssh-agent.service"
    local unit_dst="$xdg_config/systemd/user/ssh-agent.service"
    local unit_changed=false

    apply_link "$CONFIG_DIR/ssh-agent.conf" "$xdg_config/environment.d/ssh-agent.conf"

    if cmp -s "$unit_src" "$unit_dst"; then
        print_success "already current: $unit_dst"
    elif [[ "$DRY_RUN" == true ]]; then
        print_warning "would install user ssh-agent unit: $unit_dst"
    else
        install -D -m 0644 "$unit_src" "$unit_dst"
        unit_changed=true
        print_updated "$unit_dst"
    fi

    if ! command -v systemctl >/dev/null 2>&1 || ! systemctl --user show-environment >/dev/null 2>&1; then
        echo "skipping systemd user ssh-agent activation (no active user manager)"
        return 0
    fi

    if [[ "$unit_changed" == true ]]; then
        systemctl --user daemon-reload
    fi

    local gpg_state
    gpg_state="$(systemctl --user is-enabled gpg-agent-ssh.socket 2>/dev/null || true)"
    if [[ -n "$gpg_state" ]]; then
        if [[ "$gpg_state" == masked ]] && ! systemctl --user is-active --quiet gpg-agent-ssh.socket 2>/dev/null; then
            print_success "gpg-agent-ssh.socket already masked"
        elif [[ "$DRY_RUN" == true ]]; then
            print_warning "would mask gpg-agent-ssh.socket"
        else
            systemctl --user mask --now gpg-agent-ssh.socket
            if systemctl --user is-active --quiet gpg-agent.service 2>/dev/null; then
                systemctl --user restart gpg-agent.service
            fi
            if [[ -n "${XDG_RUNTIME_DIR:-}" ]]; then
                rm -f "$XDG_RUNTIME_DIR/gnupg/S.gpg-agent.ssh"
            fi
            print_updated "gpg-agent-ssh.socket masked"
        fi
    fi

    if systemctl --user is-enabled --quiet ssh-agent.service 2>/dev/null &&
        systemctl --user is-active --quiet ssh-agent.service 2>/dev/null; then
        print_success "ssh-agent.service enabled and active"
    elif [[ "$DRY_RUN" == true ]]; then
        print_warning "would enable and start ssh-agent.service"
    else
        systemctl --user enable --now ssh-agent.service
        print_updated "ssh-agent.service enabled"
    fi

    local expected_sock="${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/openssh-agent.sock}"
    if [[ -n "$expected_sock" ]]; then
        local current_sock
        current_sock="$(systemctl --user show-environment | sed -n 's/^SSH_AUTH_SOCK=//p')"
        if [[ "$current_sock" == "$expected_sock" ]]; then
            print_success "systemd user SSH_AUTH_SOCK already $expected_sock"
        elif [[ "$DRY_RUN" == true ]]; then
            print_warning "would set systemd user SSH_AUTH_SOCK=$expected_sock"
        else
            systemctl --user set-environment "SSH_AUTH_SOCK=$expected_sock"
            print_updated "systemd user SSH_AUTH_SOCK=$expected_sock"
        fi
    fi
}

if [[ "$(uname -s)" != Linux ]]; then
    echo "skipping Linux SSH agent and server config"
    exit 0
fi

ssh_agent_bin="${SSH_AGENT_BIN:-/usr/bin/ssh-agent}"
if [[ -x "$ssh_agent_bin" ]]; then
    install_user_ssh_agent
else
    echo "skipping user ssh-agent config ($ssh_agent_bin unavailable)"
fi

source_config="$CONFIG_DIR/sshd.conf"
target_config="${SSHD_TARGET_CONFIG:-/etc/ssh/sshd_config.d/00-linux-utils.conf}"
sshd_bin="${SSHD_BIN:-/usr/sbin/sshd}"

if [[ ! -x "$sshd_bin" ]]; then
    echo "skipping SSH server config (OpenSSH server unavailable)"
    exit 0
fi

policy_changed=false

if cmp -s "$source_config" "$target_config"; then
    print_success "SSH server already requires public keys"
elif [[ "$DRY_RUN" == true ]]; then
    print_warning "would install key-only SSH policy: $target_config"
else
    run_as_root install -D -m 0644 "$source_config" "$target_config"
    policy_changed=true
    print_updated "SSH server requires public keys; password login disabled"
fi

# Validating and reloading unconditionally is what made a converged machine ask
# for a password, and this is the last component of a long install — exactly
# where the initial sudo credential is most likely to have aged out. Reading
# unit state needs no privilege, so only real work escalates.
if [[ "$policy_changed" == true ]]; then
    if [[ "$DRY_RUN" == true ]]; then
        print_warning "would validate and reload ssh.service"
    else
        run_as_root "$sshd_bin" -t
        run_as_root systemctl reload ssh.service
        print_success "reloaded ssh.service"
    fi
fi

if systemctl is-enabled --quiet ssh.service 2>/dev/null; then
    print_success "ssh.service enabled and $(systemctl is-active ssh.service)"
elif [[ "$DRY_RUN" == true ]]; then
    print_warning "would enable and start ssh.service"
else
    run_as_root systemctl enable --now ssh.service
    print_updated "ssh.service enabled"
fi
