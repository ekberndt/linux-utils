#!/usr/bin/env bash
# Exercise the USB entry point in a terminal. System administration is stubbed;
# SSH key parsing, file permissions and the target shell run against a temporary home.
set -euo pipefail
[[ "$(uname -s)" == Linux ]] || exit 0

setup=$(cd "$(dirname "$0")/.." && pwd)/scripts/setup-workstation
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export fixture
mkdir -p "$fixture/bin" "$fixture/home"
export PATH="$fixture/bin:$PATH"
cat > "$fixture/bin/lsb_release" <<'EOF'
#!/bin/sh
echo Ubuntu
EOF
cat > "$fixture/bin/getent" <<'EOF'
#!/bin/sh
test -e "$fixture/created" || exit 2
echo 'operator:x:1000:1000::/home/operator:/bin/bash'
EOF
cat > "$fixture/bin/id" <<'EOF'
#!/bin/sh
echo 1000
EOF
cat > "$fixture/bin/sudo" <<'EOF'
#!/usr/bin/env bash
set -eu
case "$1" in
    -v) ;;
    useradd) touch "$fixture/created" ;;
    passwd)
        if [[ "$2" == -S ]]; then
            echo "operator P 2026-01-01"
        else
            [[ "$#" == 2 && "$2" == operator && -t 0 ]]
            echo passwd >> "$fixture/events"
        fi ;;
    usermod) [[ "$*" == "usermod -aG sudo operator" ]] ;;
    -H)
        [[ "$2 $3 $4" == "-u operator --" ]]
        shift 4
        export HOME="$fixture/home"
        exec "$@" ;;
    *) exit 1 ;;
esac
EOF
cat > "$fixture/bin/git" <<'EOF'
#!/usr/bin/env bash
set -eu
repo=https://github.com/ekberndt/linux-utils.git
if [[ "$1" == clone ]]; then
    [[ "$2 $3 $4" == "--branch main $repo" && "$5" == "$HOME/src/linux-utils" ]]
    mkdir -p "$5/.git" "$5/scripts"
    echo 'echo "$1" >> "$fixture/events"' > "$5/scripts/resync"
else
    [[ "$*" == "-C $HOME/src/linux-utils remote get-url origin" ]]
    echo "$repo"
fi
EOF
chmod +x "$fixture"/bin/*

# util-linux script supplies a tty without requiring one in CI.
run_setup() {
    printf '%s\n' "$@" | script -qe -c "bash \"$setup\"" /dev/null
}
key="$fixture/work key.pub"
ssh-keygen -q -t ed25519 -N '' -f "$fixture/work key"

if run_setup operator Test "$fixture/work key"; then
    echo "accepted private key" >&2
    exit 1
fi
run_setup operator Test "$key" n
[[ ! -e "$fixture/created" ]]
run_setup operator Test "$key" y
authorized="$fixture/home/.ssh/authorized_keys"
cmp "$key" "$authorized"
[[ "$(stat -c %a "$authorized")" == 600 && "$(stat -c %a "$(dirname "$authorized")")" == 700 ]]

# Retain a restricted entry for the same key, including a different comment.
read -r type blob _ < "$key"
printf 'restrict %s %s original comment' "$type" "$blob" > "$authorized"
cp "$authorized" "$fixture/before"
run_setup operator "$key" y
cmp "$fixture/before" "$authorized"

# A second key starts on its own line even if the existing entry lacked LF.
ssh-keygen -q -t ed25519 -N '' -f "$fixture/second"
run_setup operator "$fixture/second.pub" y
{ cat "$fixture/before"; echo; cat "$fixture/second.pub"; } > "$fixture/expected"
cmp "$fixture/expected" "$authorized"
run_setup operator '' y
cmp "$fixture/expected" "$authorized"
[[ "$(cat "$fixture/events")" == $'passwd\nworkstation\nworkstation\nworkstation\nworkstation' ]]
