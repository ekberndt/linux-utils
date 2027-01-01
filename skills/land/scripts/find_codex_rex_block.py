"""Identify the Rex TUI showing a daemon-backed Codex turn, not the daemon's terminal."""

import concurrent.futures
import json
import re
import secrets
import subprocess
import sys
import time


def rex(*args):
    return subprocess.run(
        ["rex", "--autostart=false", *args], capture_output=True, text=True
    )


def block_call(block, method, *args):
    reply = rex("block", "call", "-s", block, "-b", block, method, *args)
    return json.loads(reply.stdout) if reply.returncode == 0 else {}


def foreground(block):
    return block_call(block, "process").get("foreground") or {}


def shows_marker(block, marker):
    # Don't match an earlier turn in scrollback or print other sessions' text.
    area = '{"area":{"from":{"tag":"active","x":0,"y":0}},"unwrap":true}'
    screen = block_call(block, "format", area)
    if "content" not in screen or "id" in screen:
        sys.exit(f"close_terminal: could not read the full screen of {block}; nothing closed")
    return marker in screen["content"]


def main(args):
    marker = args[0] if args else ""
    if args and not re.fullmatch(r"rex-land-[0-9a-f]{16}", marker):
        sys.exit("close_terminal: invalid Rex close marker")
    blocks = rex("block", "ls", "--all", "--quiet", "--short=false")
    if blocks.returncode:
        sys.exit(f"close_terminal: cannot list Rex blocks: {blocks.stderr.strip()}")

    block_ids = [line for line in blocks.stdout.splitlines() if line]
    clients = {}
    if block_ids:
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            procs = list(pool.map(foreground, block_ids))
        for block, process in zip(block_ids, procs):
            if process.get("name") == "codex" and process.get("pid"):
                clients[block] = process["pid"]

    if not clients:
        sys.exit("close_terminal: no Rex block is running Codex in the foreground")
    if not marker:
        print(f"Rex close marker: rex-land-{secrets.token_hex(8)}", file=sys.stderr)
        return 2

    # The daemon can start this command before the TUI paints the message.
    deadline = time.monotonic() + 2
    while True:
        matches = [block for block in clients if shows_marker(block, marker)]
        if matches or time.monotonic() >= deadline:
            break
        time.sleep(0.2)
    if len(matches) != 1:
        sys.exit(f"close_terminal: {len(matches)} foreground Rex Codex blocks show the marker; nothing closed")
    block = matches[0]
    current = foreground(block)
    if (current.get("name"), current.get("pid")) != ("codex", clients[block]):
        sys.exit("close_terminal: the foreground Rex process changed; nothing closed")
    print(block)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
