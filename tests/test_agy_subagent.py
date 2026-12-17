"""Automated tests for the agy-subagent Hermes Agent skill and scripts/agy_run.py."""

from __future__ import annotations

import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

SKILL_DIR = Path(__file__).resolve().parents[1] / "skills" / "agy-subagent"
SKILL_MD = SKILL_DIR / "SKILL.md"
AGY_RUN = SKILL_DIR / "scripts" / "agy_run.py"
REF_DOC = SKILL_DIR / "references" / "headless-protocol.md"


def _create_mock_agy(directory: Path) -> Path:
    """Create a standalone Python mock executable behaving like `agy`."""
    mock_path = directory / "mock-agy"
    mock_code = """#!/usr/bin/env python3
import json
import os
import sys
import time

args = sys.argv[1:]
mode = os.environ.get("MOCK_AGY_MODE", "success")

if mode == "hang":
    time.sleep(5)
    sys.exit(0)

def get_flag(flag):
    if flag in args:
        idx = args.index(flag)
        if idx + 1 < len(args):
            return args[idx + 1]
    return None

prompt = get_flag("-p") or ""
capture_path = os.environ.get("MOCK_AGY_CAPTURE")
if capture_path:
    with open(capture_path, "w", encoding="utf-8") as fh:
        json.dump({"argv": args, "prompt": prompt, "cwd": os.getcwd()}, fh, ensure_ascii=False)

if mode == "soft_deny":
    sys.stderr.write(
        "Notice: tool run_command requires approval and was soft-denied in headless mode. "
        "Add command(pytest) to permissions.allow to allow it.\\n"
    )
    envelope = {
        "conversation_id": "conv-soft-deny-001",
        "status": "SUCCESS",
        "response": "Completed analysis, though running tests was blocked.",
        "duration_seconds": 1.25,
        "num_turns": 1,
        "usage": {"input_tokens": 100, "output_tokens": 25, "total_tokens": 125},
    }
    sys.stdout.write(json.dumps(envelope) + "\\n")
    sys.exit(0)

if mode == "error":
    sys.stderr.write("invalid model selection: unknown-model\\n")
    envelope = {
        "conversation_id": "",
        "status": "ERROR",
        "response": "",
        "error": "invalid model selection (--model \\"unknown-model\\")",
        "duration_seconds": 0.0,
        "num_turns": 0,
        "usage": {"input_tokens": 0, "output_tokens": 0, "total_tokens": 0},
    }
    sys.stdout.write(json.dumps(envelope) + "\\n")
    sys.exit(1)

if mode == "schema":
    envelope = {
        "conversation_id": "conv-schema-002",
        "status": "SUCCESS",
        "response": "{\\"issues\\":[\\"missing timeout\\"]}",
        "structured_output": {"issues": ["missing timeout"]},
        "json_schema": {"type": "object"},
        "duration_seconds": 0.85,
        "num_turns": 1,
        "usage": {"input_tokens": 80, "output_tokens": 20, "total_tokens": 100},
    }
    sys.stdout.write(json.dumps(envelope) + "\\n")
    sys.exit(0)

envelope = {
    "conversation_id": "conv-ok-123",
    "status": "SUCCESS",
    "response": f"Echo prompt length={len(prompt)}",
    "duration_seconds": 0.5,
    "num_turns": 1,
    "usage": {
        "input_tokens": 200,
        "output_tokens": 50,
        "thinking_tokens": 10,
        "cache_read_tokens": 100,
        "total_tokens": 250,
    },
}
sys.stdout.write(json.dumps(envelope) + "\\n")
sys.exit(0)
"""
    mock_path.write_text(mock_code, encoding="utf-8")
    mock_path.chmod(mock_path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return mock_path


class TestSkillCompliance(unittest.TestCase):
    def test_skill_files_exist_and_executable(self) -> None:
        self.assertTrue(SKILL_MD.is_file(), "SKILL.md must exist")
        self.assertTrue(AGY_RUN.is_file(), "scripts/agy_run.py must exist")
        self.assertTrue(REF_DOC.is_file(), "references/headless-protocol.md must exist")
        self.assertTrue(os.access(AGY_RUN, os.X_OK), "scripts/agy_run.py must be executable")

    def test_skill_md_frontmatter_and_rules(self) -> None:
        content = SKILL_MD.read_text(encoding="utf-8")
        self.assertTrue(content.startswith("---\n"), "Frontmatter must start at byte 0")
        end_idx = content.find("\n---\n", 4)
        self.assertGreater(end_idx, 0, "Frontmatter must close with \\n---\\n")

        frontmatter = content[4:end_idx]
        body = content[end_idx + 5 :]

        name_match = re.search(r"^name:\s*(.+)$", frontmatter, re.MULTILINE)
        desc_match = re.search(r"^description:\s*(.+)$", frontmatter, re.MULTILINE)
        self.assertIsNotNone(name_match)
        self.assertIsNotNone(desc_match)
        assert name_match is not None and desc_match is not None

        self.assertEqual(name_match.group(1).strip(), "agy-subagent")
        description = desc_match.group(1).strip().strip('"').strip("'")
        self.assertLessEqual(len(description), 60, f"Description too long ({len(description)}): {description}")
        self.assertTrue(description.endswith("."), "Description must end with a period")

        for required_key in ("version:", "author:", "license:", "platforms:", "metadata:", "hermes:"):
            self.assertIn(required_key, frontmatter)

        self.assertLess(len(body), 20000, f"Body too large ({len(body)} chars)")
        self.assertNotIn("!`", content, "Inline shell DSL must not be present in SKILL.md")
        self.assertNotIn("/home/antigravity", content, "No personal home path in SKILL.md")
        self.assertIn("${HERMES_SKILL_DIR}/scripts/agy_run.py", body)
        self.assertIn("references/headless-protocol.md", body)


class TestAgyRunScript(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self.tmpdir.name)
        self.mock_agy = _create_mock_agy(self.tmp_path)
        self.workdir = self.tmp_path / "repo"
        self.workdir.mkdir()

    def tearDown(self) -> None:
        self.tmpdir.cleanup()

    def _run_wrapper(
        self,
        args: list[str],
        *,
        stdin_text: str | None = None,
        extra_env: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        env = os.environ.copy()
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            [sys.executable, str(AGY_RUN), *args],
            input=stdin_text,
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=env,
        )

    def test_dry_run_json(self) -> None:
        proc = self._run_wrapper(
            [
                "--dry-run",
                "--json",
                "-C",
                str(self.workdir),
                "--mode",
                "plan",
                "--model",
                "gemini-4-carbon-high",
                "-p",
                "Review git diff",
            ]
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = json.loads(proc.stdout)
        self.assertTrue(data["dry_run"])
        self.assertEqual(data["timeout_seconds"], 645.0)
        self.assertEqual(data["workdir"], str(self.workdir.resolve()))
        argv = data["argv"]
        self.assertEqual(argv[1:5], ["-p", "Review git diff", "--output-format", "json"])
        self.assertIn("--print-timeout", argv)
        self.assertIn("10m", argv)
        self.assertIn("--mode", argv)
        self.assertIn("plan", argv)
        self.assertIn("--model", argv)
        self.assertIn("gemini-4-carbon-high", argv)

    def test_success_json_envelope(self) -> None:
        save_path = self.tmp_path / "out" / "result.json"
        proc = self._run_wrapper(
            [
                "--agy-bin",
                str(self.mock_agy),
                "-C",
                str(self.workdir),
                "--json",
                "--save-json",
                str(save_path),
                "-p",
                "Summarize architecture",
            ]
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = json.loads(proc.stdout)
        self.assertTrue(data["ok"])
        self.assertEqual(data["status"], "SUCCESS")
        self.assertEqual(data["conversation_id"], "conv-ok-123")
        self.assertEqual(data["usage"]["total_tokens"], 250)
        self.assertIn("Echo prompt length=", data["response"])
        self.assertTrue(save_path.is_file())
        saved = json.loads(save_path.read_text(encoding="utf-8"))
        self.assertEqual(saved["conversation_id"], "conv-ok-123")

    def test_multiline_special_chars_via_prompt_file_and_stdin(self) -> None:
        tricky_prompt = "Line 1 with 'single' and \"double\" quotes\nLine 2 with $HOME and `backticks` and 中文"
        prompt_file = self.tmp_path / "brief.txt"
        prompt_file.write_text(tricky_prompt, encoding="utf-8")

        capture_file = self.tmp_path / "capture_file.json"
        proc1 = self._run_wrapper(
            [
                "--agy-bin",
                str(self.mock_agy),
                "-C",
                str(self.workdir),
                "--json",
                "-f",
                str(prompt_file),
            ],
            extra_env={"MOCK_AGY_CAPTURE": str(capture_file)},
        )
        self.assertEqual(proc1.returncode, 0, proc1.stderr)
        captured1 = json.loads(capture_file.read_text(encoding="utf-8"))
        self.assertEqual(captured1["prompt"], tricky_prompt)

        capture_stdin = self.tmp_path / "capture_stdin.json"
        proc2 = self._run_wrapper(
            [
                "--agy-bin",
                str(self.mock_agy),
                "-C",
                str(self.workdir),
                "--json",
            ],
            stdin_text=tricky_prompt,
            extra_env={"MOCK_AGY_CAPTURE": str(capture_stdin)},
        )
        self.assertEqual(proc2.returncode, 0, proc2.stderr)
        captured2 = json.loads(capture_stdin.read_text(encoding="utf-8"))
        self.assertEqual(captured2["prompt"], tricky_prompt)

    def test_soft_deny_detection_and_fail_flag(self) -> None:
        proc_md = self._run_wrapper(
            [
                "--agy-bin",
                str(self.mock_agy),
                "-C",
                str(self.workdir),
                "-p",
                "Run pytest",
            ],
            extra_env={"MOCK_AGY_MODE": "soft_deny"},
        )
        self.assertEqual(proc_md.returncode, 0)
        self.assertIn("[WARNING", proc_md.stdout)
        self.assertIn("conv-soft-deny-001", proc_md.stdout)

        proc_json = self._run_wrapper(
            [
                "--agy-bin",
                str(self.mock_agy),
                "-C",
                str(self.workdir),
                "--json",
                "--fail-on-soft-deny",
                "-p",
                "Run pytest",
            ],
            extra_env={"MOCK_AGY_MODE": "soft_deny"},
        )
        self.assertEqual(proc_json.returncode, 3)
        data = json.loads(proc_json.stdout)
        self.assertFalse(data["ok"])
        self.assertTrue(data["soft_denied"])
        self.assertEqual(data["exit_code"], 3)

    def test_json_schema_structured_output(self) -> None:
        proc = self._run_wrapper(
            [
                "--agy-bin",
                str(self.mock_agy),
                "-C",
                str(self.workdir),
                "--json",
                "--json-schema",
                '{"type":"object"}',
                "-p",
                "Find issues",
            ],
            extra_env={"MOCK_AGY_MODE": "schema"},
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = json.loads(proc.stdout)
        self.assertEqual(data["structured_output"], {"issues": ["missing timeout"]})

    def test_error_envelope_exits_nonzero(self) -> None:
        proc = self._run_wrapper(
            [
                "--agy-bin",
                str(self.mock_agy),
                "-C",
                str(self.workdir),
                "--json",
                "--model",
                "unknown-model",
                "-p",
                "hi",
            ],
            extra_env={"MOCK_AGY_MODE": "error"},
        )
        self.assertEqual(proc.returncode, 1)
        data = json.loads(proc.stdout)
        self.assertFalse(data["ok"])
        self.assertEqual(data["status"], "ERROR")
        self.assertIn("invalid model selection", data["error"])

    def test_missing_binary_exits_127(self) -> None:
        proc = self._run_wrapper(
            [
                "--agy-bin",
                "/nonexistent/path/to/agy",
                "-C",
                str(self.workdir),
                "--json",
                "-p",
                "hi",
            ]
        )
        self.assertEqual(proc.returncode, 127)
        data = json.loads(proc.stdout)
        self.assertFalse(data["ok"])
        self.assertEqual(data["status"], "MISSING_BINARY")

    def test_timeout_exits_124(self) -> None:
        proc = self._run_wrapper(
            [
                "--agy-bin",
                str(self.mock_agy),
                "-C",
                str(self.workdir),
                "--print-timeout",
                "1s",
                "--grace-seconds",
                "0",
                "--json",
                "-p",
                "slow job",
            ],
            extra_env={"MOCK_AGY_MODE": "hang"},
        )
        self.assertEqual(proc.returncode, 124)
        data = json.loads(proc.stdout)
        self.assertFalse(data["ok"])
        self.assertEqual(data["status"], "TIMEOUT")


if __name__ == "__main__":
    unittest.main()
