#!/bin/bash
set -uo pipefail

# Verify installers/config/ssh.sh: ~/.ssh/config merge, persistent user
# ssh-agent service + environment.d drop-in, gpg-agent-ssh.socket masking,
# convergence on re-run, missing user manager handling, and Darwin skip.

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home" "$tmp/run" "$tmp/state"

cat > "$tmp/bin/uname" <<'EOF'
#!/bin/bash
if [[ "${1:-}" == -s ]]; then
    echo "${FAKE_OS:-Linux}"
    exit 0
fi
exec /usr/bin/uname "$@"
EOF

cat > "$tmp/bin/ssh-agent" <<'EOF'
#!/bin/bash
exit 0
EOF

# Stateful mock of `systemctl --user`. Tracks gpg-agent-ssh.socket mask state,
# ssh-agent.service enabled/active state, and the user manager's SSH_AUTH_SOCK.
cat > "$tmp/bin/systemctl" <<'EOF'
#!/bin/bash
printf 'systemctl %s\n' "$*" >> "$CALLS"
[[ "${1:-}" == "--user" ]] || exit 0
shift
case "${1:-}" in
    show-environment)
        [[ -e "$STATE/no-bus" ]] && exit 1
        echo "PATH=/usr/bin:/bin"
        [[ -f "$STATE/sock" ]] && echo "SSH_AUTH_SOCK=$(< "$STATE/sock")"
        exit 0
        ;;
    daemon-reload)
        exit 0
        ;;
    is-enabled)
        case "${2:-}" in
            gpg-agent-ssh.socket)
                if [[ -e "$STATE/gpg-masked" ]]; then
                    echo masked
                    exit 1
                fi
                echo enabled
                exit 0
                ;;
            --quiet)
                [[ "${3:-}" == "ssh-agent.service" && -e "$STATE/agent-enabled" ]]
                exit $?
                ;;
        esac
        ;;
    is-active)
        case "${3:-}" in
            gpg-agent-ssh.socket) [[ ! -e "$STATE/gpg-masked" ]] ; exit $? ;;
            gpg-agent.service) exit 0 ;;
            ssh-agent.service) [[ -e "$STATE/agent-active" ]] ; exit $? ;;
        esac
        ;;
    restart)
        exit 0
        ;;
    mask)
        touch "$STATE/gpg-masked"
        rm -f "$STATE/sock"
        exit 0
        ;;
    enable)
        touch "$STATE/agent-enabled" "$STATE/agent-active"
        echo "$XDG_RUNTIME_DIR/openssh-agent.sock" > "$STATE/sock"
        exit 0
        ;;
    set-environment)
        echo "${2#SSH_AUTH_SOCK=}" > "$STATE/sock"
        exit 0
        ;;
esac
exit 0
EOF
chmod +x "$tmp/bin/"*

mkdir -p "$tmp/run/gnupg"
touch "$tmp/run/gnupg/S.gpg-agent.ssh"
echo "$tmp/run/gnupg/S.gpg-agent.ssh" > "$tmp/state/sock"

run_ssh() {
    : > "$tmp/calls"
    : > "$tmp/status"
    env -i HOME="$tmp/home" PATH="$tmp/bin:/usr/bin:/bin" \
        XDG_RUNTIME_DIR="$tmp/run" \
        SSH_AGENT_BIN="$tmp/bin/ssh-agent" \
        SSHD_BIN="$tmp/no-sshd" \
        CALLS="$tmp/calls" STATE="$tmp/state" \
        INSTALLER_STATUS_FILE="$tmp/status" \
        "$@" bash "$ROOT/installers/config/ssh.sh" 2>&1
}

# Dry run plans every step without modifying files or calling systemctl mutators.
dry_out="$(run_ssh DRY_RUN=true)"
assert_contains "dry run plans ssh-agent.conf link" "$dry_out" \
    "would link: $tmp/home/.config/environment.d/ssh-agent.conf"
assert_contains "dry run plans ssh-agent.service install" "$dry_out" \
    "would install user ssh-agent unit: $tmp/home/.config/systemd/user/ssh-agent.service"
assert_contains "dry run plans masking gpg-agent-ssh.socket" "$dry_out" \
    "would mask gpg-agent-ssh.socket"
assert_contains "dry run plans enabling ssh-agent.service" "$dry_out" \
    "would enable and start ssh-agent.service"
assert_contains "dry run plans setting systemd SSH_AUTH_SOCK" "$dry_out" \
    "would set systemd user SSH_AUTH_SOCK=$tmp/run/openssh-agent.sock"
assert_eq "dry run does not create ssh-agent.service" \
    "$([[ -e "$tmp/home/.config/systemd/user/ssh-agent.service" ]] && echo yes || echo no)" "no"
assert_not_contains "dry run does not mask gpg-agent-ssh.socket" "$(< "$tmp/calls")" "mask"
assert_not_contains "dry run does not enable ssh-agent.service" "$(< "$tmp/calls")" "enable --now"

# First real run configures everything and reports updates.
first_out="$(run_ssh)"
assert_eq "first run succeeds" "$?" "0"
assert_contains "merges AddKeysToAgent into ~/.ssh/config" \
    "$(< "$tmp/home/.ssh/config")" "AddKeysToAgent yes"
assert_eq "links environment.d/ssh-agent.conf" \
    "$(readlink "$tmp/home/.config/environment.d/ssh-agent.conf")" \
    "$ROOT/installers/config/ssh-agent.conf"
assert_contains "installs ssh-agent.service unit" \
    "$(< "$tmp/home/.config/systemd/user/ssh-agent.service")" \
    "ExecStart=/usr/bin/ssh-agent -D -a %t/openssh-agent.sock"
assert_contains "first run reloads systemd" "$(< "$tmp/calls")" "systemctl --user daemon-reload"
assert_contains "first run masks gpg-agent-ssh.socket" "$(< "$tmp/calls")" \
    "systemctl --user mask --now gpg-agent-ssh.socket"
assert_contains "first run restarts gpg-agent to release its SSH socket" "$(< "$tmp/calls")" \
    "systemctl --user restart gpg-agent.service"
assert_eq "first run removes stale S.gpg-agent.ssh file" \
    "$([[ -e "$tmp/run/gnupg/S.gpg-agent.ssh" ]] && echo yes || echo no)" "no"
assert_contains "first run enables ssh-agent.service" "$(< "$tmp/calls")" \
    "systemctl --user enable --now ssh-agent.service"
assert_contains "first run updates systemd SSH_AUTH_SOCK" \
    "$(< "$tmp/state/sock")" "$tmp/run/openssh-agent.sock"
assert_contains "first run reports updates" "$(< "$tmp/status")" "updated"

# Second run is completely converged: no reload, mask, enable, set-environment, or updates.
run_ssh >/dev/null
assert_eq "converged run succeeds" "$?" "0"
assert_not_contains "converged run skips daemon-reload" "$(< "$tmp/calls")" "daemon-reload"
assert_not_contains "converged run skips mask" "$(< "$tmp/calls")" "mask"
assert_not_contains "converged run skips enable" "$(< "$tmp/calls")" "enable --now"
assert_not_contains "converged run skips set-environment" "$(< "$tmp/calls")" "set-environment"
assert_eq "converged run reports nothing" "$(< "$tmp/status")" ""

# Drifted unit file is rewritten and reloads systemd.
sed -i.bak 's/Restart=on-failure/Restart=no/' "$tmp/home/.config/systemd/user/ssh-agent.service"
run_ssh >/dev/null
assert_contains "drifted unit is restored" \
    "$(< "$tmp/home/.config/systemd/user/ssh-agent.service")" "Restart=on-failure"
assert_contains "drifted unit triggers daemon-reload" "$(< "$tmp/calls")" "daemon-reload"

# Without an active systemd user bus (containers / root), files install and script exits 0.
touch "$tmp/state/no-bus"
rm -f "$tmp/home/.config/systemd/user/ssh-agent.service"
nobus_out="$(run_ssh)"
assert_eq "missing user manager still succeeds" "$?" "0"
assert_contains "missing user manager installs unit file" \
    "$(< "$tmp/home/.config/systemd/user/ssh-agent.service")" "Description=OpenSSH key agent"
assert_contains "missing user manager notes skip" "$nobus_out" \
    "skipping systemd user ssh-agent activation"
rm -f "$tmp/state/no-bus"

# macOS skips Linux user agent and server steps.
mac_home="$tmp/mac-home"
mkdir -p "$mac_home"
mac_out="$(HOME="$mac_home" run_ssh FAKE_OS=Darwin HOME="$mac_home")"
assert_contains "Darwin skips Linux SSH agent and server config" "$mac_out" \
    "skipping Linux SSH agent and server config"
assert_eq "Darwin does not create systemd unit" \
    "$([[ -e "$mac_home/.config/systemd/user/ssh-agent.service" ]] && echo yes || echo no)" "no"

test_result
