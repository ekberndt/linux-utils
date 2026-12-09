#!/bin/bash
set -uo pipefail

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

run="$tmp/run" # XDG_RUNTIME_DIR
link="$run/ssh-agent.sock"
local_agent="$run/openssh-agent.sock"
rex_dir="$run/rex/agent/test"
mkdir -p "$run/gcr" "$run/gnupg" "$rex_dir" "$tmp/home" "$tmp/bin"

# A bound Unix socket's file outlives its process, which is all `-S` checks.
make_socket() {
    python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$1"
}

# Each spawned agent gets its own socket, so reuse shows up as one spawn.
cat > "$tmp/bin/ssh-agent" <<MOCK
#!/bin/bash
sock="$tmp/spawned.\$\$"
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "\$sock"
echo "SSH_AUTH_SOCK=\$sock; export SSH_AUTH_SOCK;"
MOCK
chmod +x "$tmp/bin/ssh-agent"

# new_shell [VAR=value]...: the agent path a fresh shell exports, and its target.
new_shell() {
    # shellcheck disable=SC2016 # Expanded by the child shell.
    env -i HOME="$tmp/home" PATH="$tmp/bin:$PATH" XDG_RUNTIME_DIR="$run" "$@" \
        bash -c '. "$1"; printf "%s -> %s\n" "$SSH_AUTH_SOCK" "$(readlink "$SSH_AUTH_SOCK")"' \
        _ "$ROOT/.bash_aliases"
}

make_socket "$run/gnupg/S.gpg-agent.ssh"
make_socket "$run/gcr/ssh"

first="$(new_shell SSH_AUTH_SOCK="$tmp/gone/agent.1")"
assert_contains "stale inherited socket starts an ssh-agent behind the link" "$first" "$link -> $tmp/spawned."
assert_eq "inherited gpg-agent socket does not hijack the link" \
    "$(new_shell SSH_AUTH_SOCK="$run/gnupg/S.gpg-agent.ssh")" "$first"
assert_eq "inherited gcr socket does not hijack the link" \
    "$(new_shell SSH_AUTH_SOCK="$run/gcr/ssh")" "$first"
assert_eq "later shells reuse the started agent" "$(new_shell)" "$first"
assert_eq "only one agent is started" \
    "$(find "$tmp" -maxdepth 1 -name 'spawned.*' | wc -l)" "1"

# Rex terminal pointing through a session symlink to gpg-agent must neither be
# kept nor overwrite the shared link with an ephemeral terminal path.
ln -sfn "$run/gnupg/S.gpg-agent.ssh" "$rex_dir/s-1"
ln -sfn "$rex_dir/s-1" "$rex_dir/t-gpg"
assert_eq "Rex terminal backed by gpg-agent falls back to the shared link" \
    "$(new_shell SSH_AUTH_SOCK="$rex_dir/t-gpg")" "$first"
assert_eq "shared link was not repointed to ephemeral Rex terminal symlink" \
    "$(readlink "$link")" "${first#"$link -> "}"

make_socket "$tmp/forwarded"
assert_eq "live forwarded agent takes over the link" \
    "$(new_shell SSH_AUTH_SOCK="$tmp/forwarded")" "$link -> $tmp/forwarded"
assert_eq "pane inheriting the link keeps the forwarded agent" \
    "$(new_shell SSH_AUTH_SOCK="$link")" "$link -> $tmp/forwarded"
assert_eq "tmux pane inheriting gpg-agent keeps the forwarded agent" \
    "$(new_shell SSH_AUTH_SOCK="$run/gnupg/S.gpg-agent.ssh")" "$link -> $tmp/forwarded"

# Persistent user openssh-agent does not clobber a live forwarded agent, and
# serves as fallback before spawning a standalone ssh-agent.
make_socket "$local_agent"
assert_eq "tmux pane inheriting openssh-agent keeps the forwarded agent" \
    "$(new_shell SSH_AUTH_SOCK="$local_agent")" "$link -> $tmp/forwarded"

# Rex terminal backed by a real agent (persistent openssh-agent or rex forward
# ssh-agent) keeps its own per-terminal socket and leaves the shared link alone.
ln -sfn "$local_agent" "$rex_dir/s-2"
ln -sfn "$rex_dir/s-2" "$rex_dir/t-local"
assert_eq "Rex terminal backed by openssh-agent keeps its own socket" \
    "$(new_shell SSH_AUTH_SOCK="$rex_dir/t-local")" "$rex_dir/t-local -> $rex_dir/s-2"
assert_eq "Rex terminal leaves the shared link intact" \
    "$(readlink "$link")" "$tmp/forwarded"

make_socket "$rex_dir/f-mac"
ln -sfn "$rex_dir/f-mac" "$rex_dir/s-2"
assert_eq "Rex terminal backed by rex forward ssh-agent keeps its own socket" \
    "$(new_shell SSH_AUTH_SOCK="$rex_dir/t-local")" "$rex_dir/t-local -> $rex_dir/s-2"

# A previously poisoned shared link pointing to an ephemeral Rex socket heals.
ln -sfn "$rex_dir/t-local" "$link"
assert_eq "poisoned link pointing at Rex terminal heals to openssh-agent" \
    "$(new_shell)" "$link -> $local_agent"

# Closing a forwarded agent falls back to the persistent user openssh-agent
# without spawning another ssh-agent process.
make_socket "$tmp/forwarded2"
assert_eq "second forwarded agent takes over the link" \
    "$(new_shell SSH_AUTH_SOCK="$tmp/forwarded2")" "$link -> $tmp/forwarded2"
rm "$tmp/forwarded2"
assert_eq "closed forwarding falls back to persistent openssh-agent" \
    "$(new_shell SSH_AUTH_SOCK="$link")" "$link -> $local_agent"
assert_eq "persistent openssh-agent avoids spawning a second ssh-agent" \
    "$(find "$tmp" -maxdepth 1 -name 'spawned.*' | wc -l)" "1"

rm "$local_agent" "$tmp/forwarded"
restarted="$(new_shell SSH_AUTH_SOCK="$link")"
assert_contains "without persistent agent, closed forwarding starts a fresh ssh-agent" \
    "$restarted" "$link -> $tmp/spawned."

test_result
