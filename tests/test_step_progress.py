#!/usr/bin/env python3
"""Unit, PTY, and non-TTY tests for installers/lib/step_progress.py and steps.sh."""

from __future__ import annotations

import errno
import fcntl
import importlib.machinery
import importlib.util
import os
import pty
import select
import signal
import struct
import subprocess
import tempfile
import termios
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load_step_progress():
    path = ROOT / "installers" / "lib" / "step_progress.py"
    loader = importlib.machinery.SourceFileLoader("step_progress", str(path))
    spec = importlib.util.spec_from_loader("step_progress", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def set_pty_size(fd: int, cols: int, rows: int = 24) -> None:
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))


def read_until(master_fd: int, needle: bytes, buf: bytearray, timeout: float = 5.0) -> bool:
    deadline = time.monotonic() + timeout
    while needle not in buf:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return False
        ready, _, _ = select.select([master_fd], [], [], remaining)
        if not ready:
            return False
        try:
            chunk = os.read(master_fd, 4096)
        except OSError as exc:
            if exc.errno == errno.EIO:
                return needle in buf
            raise
        if not chunk:
            return needle in buf
        buf.extend(chunk)
    return True


def drain_pty(master_fd: int, buf: bytearray, timeout: float = 5.0) -> None:
    deadline = time.monotonic() + timeout
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return
        ready, _, _ = select.select([master_fd], [], [], remaining)
        if not ready:
            return
        try:
            chunk = os.read(master_fd, 4096)
        except OSError as exc:
            if exc.errno == errno.EIO:
                return
            raise
        if not chunk:
            return
        buf.extend(chunk)


class StepProgressUnitTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.sp = load_step_progress()

    def test_clean_line_strips_ansi_controls_and_folds_whitespace(self) -> None:
        self.assertEqual(
            self.sp.clean_line(
                b"\x1b[35m[LazyVim] \x1b[0m\x1b[36m        fetch\x1b[0m\x1b[90m | \x1b[0mRunning"
            ),
            "[LazyVim] fetch | Running",
        )
        self.assertEqual(
            self.sp.clean_line(b"\x07==> Homebrew collects analytics."),
            "==> Homebrew collects analytics.",
        )
        self.assertEqual(
            self.sp.clean_line(b"\x1b(B\x1b[m\x1b]0;title\x07\x1b]8;;https://x\x1b\\ok\x1b]8;;\x1b\\"),
            "ok",
        )
        self.assertEqual(self.sp.clean_line(b"   Compiling\t\ttower-lsp v0.20.0  "), "Compiling tower-lsp v0.20.0")
        self.assertEqual(self.sp.clean_line(b"\x1b[0m"), "")
        self.assertEqual(self.sp.clean_line(b"   \t  "), "")

    def test_tracker_handles_cr_progress_and_blank_lines(self) -> None:
        t = self.sp.LogLineTracker()
        t.feed(b"(Reading database\xe2\x80\xa6 \r(Reading database\xe2\x80\xa6 5%")
        self.assertEqual(t.current(), "(Reading database… 5%")
        t.feed(b"\r(Reading database\xe2\x80\xa6 15%")
        self.assertEqual(t.current(), "(Reading database… 15%")
        # Trailing CR/LF and ANSI-only lines must not blank out the active line.
        t.feed(b"\r\n\n\x1b[0m\n")
        self.assertEqual(t.current(), "(Reading database… 15%")

    def test_tracker_handles_curl_progress_bar(self) -> None:
        t = self.sp.LogLineTracker()
        t.feed(b">>> Downloading ollama.tar.zst\n")
        self.assertEqual(t.current(), ">>> Downloading ollama.tar.zst")
        t.feed(b"                                                                           0.6%")
        self.assertEqual(t.current(), "0.6%")
        t.feed(b"\r############################################                              62.1%")
        self.assertEqual(t.current(), "############################################ 62.1%")

    def test_tracker_handles_split_utf8_and_split_ansi_chunks(self) -> None:
        t = self.sp.LogLineTracker()
        t.feed(b"first line\n")
        t.feed(b"\x1b[35")
        self.assertEqual(t.current(), "first line")
        t.feed(b"msecond\xe2\x80")
        self.assertEqual(t.current(), "second")
        t.feed(b"\xa6\x1b[0m\n")
        self.assertEqual(t.current(), "second…")

    def test_tracker_handles_bursts_and_huge_lines(self) -> None:
        t = self.sp.LogLineTracker()
        burst = b"\n".join(f"line {i}".encode() for i in range(2000)) + b"\n\n"
        t.feed(burst)
        self.assertEqual(t.current(), "line 1999")

        t.feed(b"x" * 20000)
        self.assertEqual(len(t.current()), self.sp._MAX_PARTIAL_BYTES)
        t.feed(b"\nafter huge\n")
        self.assertEqual(t.current(), "after huge")

    def test_spinner_elapsed_and_frame_styling(self) -> None:
        self.assertEqual(self.sp._SPINNER, "⣾⣽⣻⢿⡿⣟⣯⣷")
        self.assertEqual(self.sp.format_elapsed(0), "")
        self.assertEqual(self.sp.format_elapsed(1), " 1s")
        self.assertEqual(self.sp.format_elapsed(65), " 1m05s")

        # Frame 5 is ⣟ and frame 6 is ⣯; elapsed appears once >= 1s.
        f5 = self.sp.format_progress("Ollama (24/31)", "Downloading...", 80, frame=5, elapsed_s=0)
        self.assertEqual(f5, "  ⣟ Ollama (24/31) · Downloading...")
        f6 = self.sp.format_progress("Ollama (24/31)", "Downloading...", 80, frame=6, elapsed_s=3)
        self.assertEqual(f6, "  ⣯ Ollama (24/31) 3s · Downloading...")

        styled = self.sp.render_frame(f6, "<A>", "<D>", "<N>").decode("utf-8")
        self.assertEqual(styled, "\r\x1b[K  <A>⣯<N><D> Ollama (24/31) 3s · Downloading...<N>")
        plain = self.sp.render_frame(f6, "", "", "").decode("utf-8")
        self.assertEqual(plain, f"\r\x1b[K{f6}")

    def test_format_progress_respects_display_width_and_narrow_terminals(self) -> None:
        label = "Ollama (24/31)"
        # Normal truncation trims trailing space before ellipsis and stays under cols.
        rendered = self.sp.format_progress(label, "Unpacking docker-ce-cli over old", 42, frame=0)
        self.assertEqual(rendered, "  ⣾ Ollama (24/31) · Unpacking docker-ce…")
        self.assertLessEqual(self.sp.display_width(rendered), 41)

        # Wide emoji + combining marks must never exceed cols - 1.
        for cols in (50, 35, 25, 22, 15, 5, 1):
            out = self.sp.format_progress(
                label, "🎉 Update ran successfully! a\u0301⚠\ufe0f 中文字", cols, frame=5, elapsed_s=12
            )
            self.assertLessEqual(self.sp.display_width(out), max(0, cols - 1), f"cols={cols}: {out!r}")

        # Narrow width drops the separator instead of showing a dangling " · …".
        self.assertEqual(self.sp.format_progress(label, "something", 22, frame=0), "  ⣾ Ollama (24/31)")
        self.assertEqual(self.sp.format_progress(label, "something", 15, frame=0), "  ⣾ Ollama (2…")
        self.assertEqual(self.sp.format_progress(label, "something", 1, frame=0), "")


class StepProgressPtyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.sp = load_step_progress()

    def _spawn_in_pty(self, script: str, cols: int = 60, env_extra: dict[str, str] | None = None):
        master_fd, slave_fd = pty.openpty()
        set_pty_size(slave_fd, cols)
        env = os.environ.copy()
        env["TERM"] = "xterm-256color"
        if env_extra:
            env.update(env_extra)
        proc = subprocess.Popen(
            ["bash", "-c", script],
            stdin=slave_fd,
            stdout=slave_fd,
            stderr=slave_fd,
            env=env,
            start_new_session=True,
        )
        os.close(slave_fd)
        return proc, master_fd

    def test_live_spinner_lines_elapsed_truncate_and_clear_on_tty(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            gate1 = Path(tmp) / "gate1"
            gate2 = Path(tmp) / "gate2"
            script = f"""
                set -uo pipefail
                source "{ROOT}/installers/lib/common.sh"
                source "{ROOT}/installers/lib/steps.sh"
                STEPS_LOG_ROOT="{tmp}/logs"
                slow_step() {{
                    echo "Unpacking docker-ce-cli (5:29.10.1-1~ubuntu.24.04~noble) over old"
                    while [[ ! -f "{gate1}" ]]; do sleep 0.02; done
                    printf '(Reading database… 5%%\\r(Reading database… 55%%'
                    while [[ ! -f "{gate2}" ]]; do sleep 0.02; done
                    printf '\\n'
                    print_updated "docker-ce 29.10.0 -> 29.10.1"
                }}
                start_steps "Test" "1 step" 1
                run_step apt "APT packages" slow_step
                finish_steps
            """
            proc, master_fd = self._spawn_in_pty(script, cols=64)
            buf = bytearray()
            try:
                self.assertTrue(read_until(master_fd, b"Unpacking docker-ce", buf))
                # Wait until the rotating square advances and 1s elapsed ticks.
                self.assertTrue(read_until(master_fd, " 1s · ".encode(), buf))
                frames = buf.split(b"\r\x1b[K")
                unpack_frames = [self.sp.clean_line(f) for f in frames if b"Unpacking docker-ce" in f]
                self.assertTrue(unpack_frames)
                spinners_seen = {f[0] for f in unpack_frames if f and f[0] in self.sp._SPINNER}
                self.assertGreaterEqual(len(spinners_seen), 3, f"expected rotating spinner, got {spinners_seen}")
                for line in unpack_frames:
                    # clean_line strips the 2 leading spaces; rendered line has 2 more cols.
                    self.assertLessEqual(self.sp.display_width(line) + 2, 63, line)
                    self.assertTrue(line.endswith("…"), line)

                gate1.touch()
                self.assertTrue(read_until(master_fd, b"(Reading database\xe2\x80\xa6 55%", buf))

                gate2.touch()
                drain_pty(master_fd, buf)
                rc = proc.wait(timeout=5)
            finally:
                os.close(master_fd)
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()

            self.assertEqual(rc, 0)
            text = buf.decode("utf-8", "replace")
            self.assertIn("APT packages", text)
            self.assertIn("updated", text)
            self.assertIn("docker-ce 29.10.0 -> 29.10.1", text)
            self.assertIn("Installation complete", text)
            self.assertIn("\x1b[K  ", text)

            # Full untruncated output still lands in the step log.
            logs = list(Path(tmp, "logs").glob("*/apt.log"))
            self.assertEqual(len(logs), 1)
            log_text = logs[0].read_text()
            self.assertIn("Unpacking docker-ce-cli (5:29.10.1-1~ubuntu.24.04~noble) over old", log_text)
            self.assertIn("(Reading database… 55%", log_text)

    def test_redirected_non_tty_output_stays_quiet(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            script = f"""
                set -uo pipefail
                source "{ROOT}/installers/lib/common.sh"
                source "{ROOT}/installers/lib/steps.sh"
                STEPS_LOG_ROOT="{tmp}/logs"
                noisy_step() {{
                    echo "Unpacking secret-internal-chatter"
                    printf '(Reading database… 55%%\\r\\n'
                    print_updated "pkg 1.0 -> 2.0"
                }}
                start_steps "Test" "1 step" 1
                run_step apt "APT packages" noisy_step
                finish_steps
            """
            res = subprocess.run(
                ["bash", "-c", script],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertNotIn("secret-internal-chatter", res.stdout)
            self.assertNotIn("Reading database", res.stdout)
            self.assertNotIn("\x1b[K", res.stdout)
            for glyph in self.sp._SPINNER:
                self.assertNotIn(glyph, res.stdout)
            self.assertIn("APT packages", res.stdout)
            self.assertIn("updated", res.stdout)
            self.assertIn("pkg 1.0 -> 2.0", res.stdout)
            self.assertIn("Installation complete", res.stdout)

            logs = list(Path(tmp, "logs").glob("*/apt.log"))
            self.assertEqual(len(logs), 1)
            self.assertIn("Unpacking secret-internal-chatter", logs[0].read_text())

    def test_resize_updates_truncation_mid_step(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            gate = Path(tmp) / "gate"
            long_msg = "Compiling very-long-crate-name-that-needs-more-room-to-show v1.2.3"
            script = f"""
                set -uo pipefail
                source "{ROOT}/installers/lib/common.sh"
                source "{ROOT}/installers/lib/steps.sh"
                STEPS_LOG_ROOT="{tmp}/logs"
                step() {{
                    echo "{long_msg}"
                    while [[ ! -f "{gate}" ]]; do sleep 0.02; done
                }}
                start_steps "Test" "1 step" 1
                run_step cargo "Cargo" step
                finish_steps
            """
            proc, master_fd = self._spawn_in_pty(script, cols=40)
            buf = bytearray()
            try:
                self.assertTrue(read_until(master_fd, b"Compiling very-", buf))
                self.assertNotIn(b"v1.2.3", buf)

                set_pty_size(master_fd, 110)
                os.killpg(proc.pid, signal.SIGWINCH)
                self.assertTrue(read_until(master_fd, b"v1.2.3", buf))

                gate.touch()
                drain_pty(master_fd, buf)
                rc = proc.wait(timeout=5)
            finally:
                os.close(master_fd)
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()

            self.assertEqual(rc, 0)

    def test_failed_step_and_orphaned_grandchild_do_not_hang_on_tty(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            child_pid_file = Path(tmp) / "child.pid"
            script = f"""
                set -uo pipefail
                source "{ROOT}/installers/lib/common.sh"
                source "{ROOT}/installers/lib/steps.sh"
                STEPS_LOG_ROOT="{tmp}/logs"
                leaky_fail_step() {{
                    sleep 30 &
                    echo $! > "{child_pid_file}"
                    echo "E: Unable to locate package nope"
                    return 3
                }}
                start_steps "Test" "1 step" 1
                run_step bad "Bad thing" leaky_fail_step
                finish_steps
            """
            t0 = time.monotonic()
            proc, master_fd = self._spawn_in_pty(script, cols=80)
            buf = bytearray()
            try:
                drain_pty(master_fd, buf, timeout=5.0)
                rc = proc.wait(timeout=5)
            finally:
                os.close(master_fd)
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
                if child_pid_file.exists():
                    try:
                        os.kill(int(child_pid_file.read_text().strip()), signal.SIGTERM)
                    except (OSError, ValueError):
                        pass

            self.assertLess(time.monotonic() - t0, 5.0)
            self.assertEqual(rc, 1)
            text = buf.decode("utf-8", "replace")
            self.assertIn("failed", text)
            self.assertIn("exit 3", text)
            self.assertIn("E: Unable to locate package nope", text)

    def test_sigint_stops_watcher_cleanly(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            script = f"""
                set -uo pipefail
                source "{ROOT}/installers/lib/common.sh"
                source "{ROOT}/installers/lib/steps.sh"
                STEPS_LOG_ROOT="{tmp}/logs"
                wait_step() {{
                    echo "Waiting on network..."
                    sleep 30
                }}
                start_steps "Test" "1 step" 1
                run_step net "Network" wait_step
                finish_steps
            """
            proc, master_fd = self._spawn_in_pty(script, cols=80)
            buf = bytearray()
            try:
                self.assertTrue(read_until(master_fd, b"Waiting on network...", buf))
                os.killpg(proc.pid, signal.SIGINT)
                drain_pty(master_fd, buf)
                rc = proc.wait(timeout=5)
            finally:
                os.close(master_fd)
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()

            self.assertEqual(rc, 130)
            self.assertIn("Interrupted; logs in", buf.decode("utf-8", "replace"))

    def test_fallback_without_python3_still_works(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            # Build a minimal PATH that has standard utilities except python3.
            bin_dir = Path(tmp) / "bin"
            bin_dir.mkdir()
            for tool in ("bash", "date", "find", "grep", "mktemp", "mkdir", "rm", "sed", "sleep", "tail", "tput", "tr", "wc"):
                for search in ("/usr/bin", "/bin"):
                    candidate = Path(search) / tool
                    if candidate.exists():
                        (bin_dir / tool).symlink_to(candidate)
                        break

            script = f"""
                set -uo pipefail
                source "{ROOT}/installers/lib/common.sh"
                source "{ROOT}/installers/lib/steps.sh"
                STEPS_LOG_ROOT="{tmp}/logs"
                ok_step() {{ echo "hello"; sleep 0.1; }}
                start_steps "Test" "1 step" 1
                run_step ok "Simple" ok_step
                finish_steps
            """
            proc, master_fd = self._spawn_in_pty(script, cols=80, env_extra={"PATH": str(bin_dir)})
            buf = bytearray()
            try:
                drain_pty(master_fd, buf)
                rc = proc.wait(timeout=5)
            finally:
                os.close(master_fd)
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()

            self.assertEqual(rc, 0)
            text = buf.decode("utf-8", "replace")
            self.assertIn("Simple (1/1)", text)
            self.assertIn("already current", text)


if __name__ == "__main__":
    unittest.main()
