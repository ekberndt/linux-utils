#!/usr/bin/env python3
"""Tests for scripts/statusline-worktree."""

from __future__ import annotations

import json
import os
import re
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "statusline-worktree"
ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")


def run_statusline(
    payload: dict[str, object],
    cache_dir: Path,
    extra_env: dict[str, str] | None = None,
) -> str:
    env = os.environ.copy()
    env["XDG_CACHE_HOME"] = str(cache_dir)
    env.pop("COLUMNS", None)
    if extra_env:
        env.update(extra_env)
    res = subprocess.run(
        [str(SCRIPT)],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        env=env,
        check=True,
    )
    return res.stdout


class StatuslineWorktreeTests(unittest.TestCase):
    def test_claude_agy_and_grok_payloads(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            cache_dir = base / "cache"
            repo = base / "my-repo"
            wt = base / "my-repo__worktrees" / "feat-branch"
            subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
            subprocess.run(
                [
                    "git",
                    "-C",
                    str(repo),
                    "-c",
                    "user.email=t@t",
                    "-c",
                    "user.name=t",
                    "commit",
                    "-q",
                    "--allow-empty",
                    "-m",
                    "init",
                ],
                check=True,
            )
            subprocess.run(
                ["git", "-C", str(repo), "worktree", "add", "-q", "-b", "feat/branch", str(wt), "HEAD"],
                check=True,
            )
            (wt / "dirty.txt").write_text("modified\n")

            transcript = base / "transcript.jsonl"
            transcript.write_text(
                json.dumps(
                    {
                        "message": {
                            "id": "m1",
                            "usage": {
                                "input_tokens": 1200,
                                "cache_read_input_tokens": 300,
                                "output_tokens": 450,
                            },
                        }
                    }
                )
                + "\n"
            )

            # Claude Code payload with native pr.number and transcript.
            primary_out = run_statusline(
                {
                    "model": {"display_name": "Claude Opus"},
                    "effort": {"level": "high"},
                    "fast_mode": True,
                    "session_name": "refactor-session",
                    "transcript_path": str(transcript),
                    "workspace": {"current_dir": str(repo)},
                    "pr": {"number": 42},
                    "context_window": {
                        "total_input_tokens": 10000,
                        "total_output_tokens": 2500,
                        "context_window_size": 200000,
                    },
                    "rate_limits": {
                        "five_hour": {"used_percentage": 15.2},
                    },
                },
                cache_dir,
            )
            self.assertIn("my-repo", primary_out)
            self.assertIn("main", primary_out)
            self.assertIn("#42", primary_out)
            self.assertIn("Claude Opus high fast", primary_out)
            self.assertIn("refactor-session", primary_out)
            self.assertIn("10.0K context", primary_out)
            self.assertNotIn("12.5K", primary_out)
            self.assertIn("1.5K in", primary_out)
            self.assertIn("450 out", primary_out)
            self.assertIn("200K window", primary_out)
            self.assertIn("5h 85% left", primary_out)

            # Incremental transcript update: duplicate m1 updates in-place, m2 adds.
            with transcript.open("a") as fh:
                fh.write(
                    json.dumps(
                        {
                            "message": {
                                "id": "m1",
                                "usage": {
                                    "input_tokens": 1200,
                                    "cache_read_input_tokens": 300,
                                    "output_tokens": 500,
                                },
                            }
                        }
                    )
                    + "\n"
                    + json.dumps(
                        {
                            "message": {
                                "id": "m2",
                                "usage": {
                                    "input_tokens": 2000,
                                    "output_tokens": 300,
                                },
                            }
                        }
                    )
                    + "\n"
                )
            inc_out = run_statusline(
                {"transcript_path": str(transcript), "workspace": {"current_dir": str(repo)}},
                cache_dir,
            )
            self.assertIn("3.5K in", inc_out)
            self.assertIn("800 out", inc_out)

            # Antigravity payload: linked worktree, cumulative total_output_tokens excluded,
            # incompatible PLANNER_RESPONSE transcript skipped, no Claude rate_limits.
            agy_tx = base / "agy-transcript.jsonl"
            agy_tx.write_text('{"type":"PLANNER_RESPONSE","input_tokens":99999}\n')
            wt_out = run_statusline(
                {
                    "product": "antigravity",
                    "model": {"display_name": "Gemini 4 Neon (XHigh)"},
                    "conversation_id": "e90b846d-18f9-4103-b483-5e5c5bcd6049",
                    "conversation_title": "AI Session Naming Feedback",
                    "transcript_path": str(agy_tx),
                    "workspace": {"current_dir": str(wt)},
                    "context_window": {
                        "total_input_tokens": 14528,
                        "total_output_tokens": 61074,
                        "context_window_size": 1048576,
                    },
                },
                cache_dir,
            )
            # The worktree's folder is not named for the repo, so the name comes
            # from the shared git common dir.
            self.assertIn("\uf401 my-repo\033[0m", wt_out)
            self.assertIn("feat/branch", wt_out)
            self.assertIn(str(wt), wt_out)
            self.assertIn("\uf459 1", wt_out)
            self.assertIn("AI Session Naming Feedback", wt_out)
            self.assertIn("14.5K context", wt_out)
            self.assertNotIn("75.6K", wt_out)
            self.assertIn("1.0M window", wt_out)
            self.assertNotIn(" in", wt_out)

            # Grok payload: context_tokens + session_input/output_tokens directly in stdin.
            grok_out = run_statusline(
                {
                    "model": {"display_name": "Grok 4.7"},
                    "session_name": "grok-run",
                    "workspace": {"current_dir": str(repo)},
                    "context_window": {
                        "context_tokens": 32000,
                        "session_input_tokens": 90000,
                        "session_output_tokens": 4200,
                        "context_window_size": 256000,
                    },
                },
                cache_dir,
            )
            self.assertIn("32.0K context", grok_out)
            self.assertIn("90.0K in", grok_out)
            self.assertIn("4.2K out", grok_out)
            self.assertIn("256K window", grok_out)

    def test_edge_cases_and_width_pruning(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            cache_dir = base / "cache"

            # 1. Truncated trailing JSONL line must not wipe earlier tokens, and
            # completing the line on the next refresh picks it up cleanly.
            tx = base / "partial.jsonl"
            tx.write_text(
                json.dumps({"message": {"id": "m1", "usage": {"input_tokens": 1500, "output_tokens": 450}}})
                + '\n{"message":{"id":"m2","usage":{"inpu'
            )
            out_partial = run_statusline({"transcript_path": str(tx), "cwd": str(base)}, cache_dir)
            self.assertIn("1.5K in", out_partial)
            self.assertIn("450 out", out_partial)

            # Complete the partial line on disk.
            tx.write_text(
                json.dumps({"message": {"id": "m1", "usage": {"input_tokens": 1500, "output_tokens": 450}}})
                + "\n"
                + json.dumps({"message": {"id": "m2", "usage": {"input_tokens": 500, "output_tokens": 50}}})
                + "\n"
            )
            out_complete = run_statusline({"transcript_path": str(tx), "cwd": str(base)}, cache_dir)
            self.assertIn("2.0K in", out_complete)
            self.assertIn("500 out", out_complete)

            # 2. Missing message.id / requestId must sum instead of colliding on "?".
            tx_noid = base / "noid.jsonl"
            tx_noid.write_text(
                json.dumps({"message": {"usage": {"input_tokens": 1000, "output_tokens": 100}}})
                + "\n"
                + json.dumps({"message": {"usage": {"input_tokens": 2000, "output_tokens": 200}}})
                + "\n"
            )
            out_noid = run_statusline({"transcript_path": str(tx_noid), "cwd": str(base)}, cache_dir)
            self.assertIn("3.0K in", out_noid)
            self.assertIn("300 out", out_noid)

            # 3. Boolean used_percentage must be ignored (not treated as int 1).
            out_bool = run_statusline(
                {"rate_limits": {"five_hour": {"used_percentage": True}}, "cwd": str(base)},
                cache_dir,
            )
            self.assertNotIn("5h ", out_bool)

            # 4. Narrow terminal prunes lower-priority segments to fit within COLUMNS - 4.
            out_narrow = run_statusline(
                {
                    "model": {"display_name": "Claude Opus 5.5"},
                    "effort": {"level": "xhigh"},
                    "session_name": "Very Long Session Title That Would Overflow Narrow Splits",
                    "workspace": {"current_dir": str(base), "repo": {"name": "linux-utils"}},
                    "context_window": {"total_input_tokens": 42000, "context_window_size": 200000},
                    "rate_limits": {"five_hour": {"used_percentage": 20}},
                },
                cache_dir,
                extra_env={"COLUMNS": "60"},
            )
            visible = ANSI_RE.sub("", out_narrow)
            self.assertLessEqual(len(visible), 56)
            self.assertIn("linux-utils", visible)
            self.assertIn("42.0K context", visible)

    def test_pr_cache_skips_main_detached_and_avoids_collisions(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            cache_dir = base / "cache"
            fake_bin = base / "bin"
            fake_bin.mkdir()
            gh_log = base / "gh.log"
            gh_script = fake_bin / "gh"
            gh_script.write_text(
                f"#!/bin/bash\nprintf '%s\\n' \"$*\" >> {json.dumps(str(gh_log))}\necho 777\n"
            )
            gh_script.chmod(0o755)
            path_env = {"PATH": f"{fake_bin}:{os.environ.get('PATH', '')}"}

            repo_a = base / "foo-bar"
            repo_b = base / "foo"
            for r, br in ((repo_a, "main"), (repo_b, "bar-baz")):
                subprocess.run(["git", "init", "-q", "-b", br, str(r)], check=True)
                subprocess.run(
                    [
                        "git",
                        "-C",
                        str(r),
                        "-c",
                        "user.email=t@t",
                        "-c",
                        "user.name=t",
                        "commit",
                        "-q",
                        "--allow-empty",
                        "-m",
                        "init",
                    ],
                    check=True,
                )

            # On main and detached HEAD, gh must not be called.
            run_statusline({"workspace": {"current_dir": str(repo_a)}}, cache_dir, extra_env=path_env)
            subprocess.run(["git", "-C", str(repo_a), "checkout", "-q", "--detach", "HEAD"], check=True)
            run_statusline({"workspace": {"current_dir": str(repo_a)}}, cache_dir, extra_env=path_env)
            self.assertFalse(gh_log.exists())

            # Different repo/branch pairs whose naive flattened strings match
            # ("foo-bar#baz" vs "foo#bar-baz") must not share a PR cache file.
            subprocess.run(["git", "-C", str(repo_a), "checkout", "-q", "-b", "baz"], check=True)
            run_statusline({"workspace": {"current_dir": str(repo_a)}}, cache_dir, extra_env=path_env)
            # Wait briefly for background gh write, then ensure repo_b doesn't see #777 immediately.
            cache_files = list((cache_dir / "agent-statusline").glob("pr-*.stamp"))
            self.assertEqual(len(cache_files), 1)
            out_b = run_statusline({"workspace": {"current_dir": str(repo_b)}}, cache_dir, extra_env=path_env)
            self.assertNotIn("#777", out_b)
            cache_files_after = list((cache_dir / "agent-statusline").glob("pr-*.stamp"))
            self.assertEqual(len(cache_files_after), 2)


if __name__ == "__main__":
    unittest.main()
