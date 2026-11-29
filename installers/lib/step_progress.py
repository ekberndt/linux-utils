#!/usr/bin/env python3
"""Stream the latest log line of a running installer step onto one TTY line."""

from __future__ import annotations

import os
import re
import signal
import sys
import time
import unicodedata

# 8-dot braille rotating square (AGY-style).
_SPINNER = "⣾⣽⣻⢿⡿⣟⣯⣷"
_SPINNER_PERIOD = 0.1

# Match complete ECMA-48 CSI, OSC, DCS/SOS/PM/APC, and nF escape sequences,
# plus an incomplete trailing sequence at the end of a partial line buffer.
_ANSI_RE = re.compile(
    r"\x1b(?:"
    r"\[[0-?]*[ -/]*(?:[@-~]|$)"
    r"|\][^\x07\x1b]*(?:\x07|\x1b\\)?"
    r"|[PX^_][^\x1b]*(?:\x1b\\)?"
    r"|[ -/]*[0-~]"
    r"|[ -/]*$"
    r")"
)
# Drop C0/C1 controls except whitespace (\t, \n, \v, \f, \r), which _WS_RE folds.
_CTRL_RE = re.compile(r"[\x00-\x08\x0e-\x1f\x7f-\x9f]")
_WS_RE = re.compile(r"\s+")
_EOL_RE = re.compile(rb"[\r\n]")
_MAX_PARTIAL_BYTES = 4096


def clean_line(raw: bytes) -> str:
    text = raw.decode("utf-8", "ignore")
    text = _ANSI_RE.sub("", text)
    text = _CTRL_RE.sub("", text)
    return _WS_RE.sub(" ", text).strip()


def char_width(ch: str) -> int:
    if unicodedata.category(ch) in ("Mn", "Me", "Cf"):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


def display_width(text: str) -> int:
    return sum(char_width(ch) for ch in text)


def truncate(text: str, max_cols: int) -> str:
    if max_cols <= 0:
        return ""
    width = 0
    out: list[str] = []
    for ch in text:
        w = char_width(ch)
        if width + w > max_cols:
            while out and width + 1 > max_cols:
                width -= char_width(out.pop())
            return "".join(out).rstrip() + "…"
        out.append(ch)
        width += w
    return text


def format_elapsed(seconds: int) -> str:
    if seconds < 1:
        return ""
    if seconds < 60:
        return f" {seconds}s"
    return f" {seconds // 60}m{seconds % 60:02d}s"


def format_progress(
    step_label: str,
    line: str,
    cols: int,
    frame: int = 0,
    elapsed_s: int = 0,
) -> str:
    # Stay under the right edge so terminals without xenl never auto-wrap onto
    # a second line that \r\033[K cannot clear.
    max_cols = cols - 1
    if max_cols <= 0:
        return ""
    spinner = _SPINNER[frame % len(_SPINNER)]
    prefix = f"  {spinner} {step_label}{format_elapsed(elapsed_s)}"
    sep = " · "
    prefix_cols = display_width(prefix)
    sep_cols = display_width(sep)
    if line and prefix_cols + sep_cols + 2 <= max_cols:
        body = truncate(line, max_cols - prefix_cols - sep_cols)
        return f"{prefix}{sep}{body}"
    return truncate(prefix, max_cols)


def render_frame(rendered: str, accent: str, dim: str, nc: str) -> bytes:
    if len(rendered) >= 3 and rendered.startswith("  ") and rendered[2] in _SPINNER:
        styled = f"  {accent}{rendered[2]}{nc}{dim}{rendered[3:]}{nc}"
    else:
        styled = f"{dim}{rendered}{nc}"
    return f"\r\033[K{styled}".encode("utf-8", "replace")


class LogLineTracker:
    """Track the latest non-empty sanitized line from a byte stream."""

    def __init__(self) -> None:
        self._partial = bytearray()
        self._last_complete = ""

    def feed(self, chunk: bytes) -> None:
        if not chunk:
            return
        segs = _EOL_RE.split(chunk)
        if len(segs) == 1:
            remaining = _MAX_PARTIAL_BYTES - len(self._partial)
            if remaining > 0:
                self._partial.extend(segs[0][:remaining])
            return

        first = bytes(self._partial) + segs[0]
        self._partial = bytearray(segs[-1][:_MAX_PARTIAL_BYTES])

        # Only the latest non-empty line matters when output arrives in bursts.
        for seg in reversed(segs[1:-1]):
            cleaned = clean_line(seg)
            if cleaned:
                self._last_complete = cleaned
                return
        cleaned = clean_line(first)
        if cleaned:
            self._last_complete = cleaned

    def current(self) -> str:
        if self._partial:
            cleaned = clean_line(bytes(self._partial))
            if cleaned:
                return cleaned
        return self._last_complete


def terminal_columns() -> int:
    try:
        cols = os.get_terminal_size(1).columns
        if cols > 0:
            return cols
    except OSError:
        pass
    try:
        cols = int(os.environ.get("COLUMNS", "0"))
        if cols > 0:
            return cols
    except ValueError:
        pass
    return 80


def write_all(fd: int, data: bytes) -> None:
    view = memoryview(data)
    while view:
        written = os.write(fd, view)
        view = view[written:]


def watch(
    log_path: str,
    step_label: str,
    accent: str,
    dim: str,
    nc: str,
    interval: float = 0.05,
) -> None:
    ppid = os.getppid()
    resized = False

    def handle_term(_signum: int, _frame: object) -> None:
        raise SystemExit(0)

    def handle_winch(_signum: int, _frame: object) -> None:
        nonlocal resized
        resized = True

    signal.signal(signal.SIGTERM, handle_term)
    signal.signal(signal.SIGINT, handle_term)
    if hasattr(signal, "SIGWINCH"):
        signal.signal(signal.SIGWINCH, handle_winch)

    tracker = LogLineTracker()
    started = time.monotonic()
    last_frame: str | None = None

    fd = os.open(log_path, os.O_RDONLY)
    try:
        while True:
            while True:
                chunk = os.read(fd, 65536)
                if not chunk:
                    break
                tracker.feed(chunk)

            was_resized = resized
            resized = False
            elapsed = time.monotonic() - started
            rendered = format_progress(
                step_label,
                tracker.current(),
                terminal_columns(),
                frame=int(elapsed / _SPINNER_PERIOD),
                elapsed_s=int(elapsed),
            )
            if was_resized or rendered != last_frame:
                last_frame = rendered
                write_all(1, render_frame(rendered, accent, dim, nc))

            if os.getppid() != ppid:
                break
            time.sleep(interval)
    except (BrokenPipeError, OSError, SystemExit):
        pass
    finally:
        os.close(fd)


def main(argv: list[str]) -> int:
    if len(argv) != 6:
        return 2
    watch(argv[1], argv[2], argv[3], argv[4], argv[5])
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
