#!/usr/bin/env python3
"""Headless runner wrapper for Antigravity CLI (`agy -p --output-format json`).

Designed for Hermes Agent skills to invoke `agy -p` safely without shell
quoting hazards, surface headless soft-denials on stderr, enforce bounded
timeouts, and emit normalized JSON or compact Markdown output.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

_DURATION_TOKEN_RE = re.compile(r"(\d+(?:\.\d+)?)(ms|h|m|s)")
_SOFT_DENY_RE = re.compile(
    r"soft[- ]denied|requires approval|permission denied|permissions\.allow|"
    r"blocked by permission|action\b.*\bdenied|tool\b.*\bdenied|how to allow it",
    re.IGNORECASE,
)
_AUTH_ERROR_RE = re.compile(
    r"authentication required|not authenticated|please sign in|"
    r"login required|reauthentication required",
    re.IGNORECASE,
)
_MODE_FALLBACK_RE = re.compile(
    r"auto mode isn't available|auto mode is not available|"
    r"continues in default mode|falling back to default mode",
    re.IGNORECASE,
)

_UNIT_SECONDS = {
    "h": 3600.0,
    "m": 60.0,
    "s": 1.0,
    "ms": 0.001,
}


def parse_duration_seconds(raw: str) -> float | None:
    """Parse a Go-style duration string (e.g. '10m', '1h30m', '45s') into seconds.

    Returns None for '0', '0s', empty strings, or unparseable values.
    """
    value = raw.strip().lower()
    if not value or value in {"0", "0s", "0m", "0h", "0ms"}:
        return None

    pos = 0
    total = 0.0
    for match in _DURATION_TOKEN_RE.finditer(value):
        if match.start() != pos:
            return None
        amount = float(match.group(1))
        unit = match.group(2)
        total += amount * _UNIT_SECONDS[unit]
        pos = match.end()

    if pos != len(value) or total <= 0.0:
        return None
    return total


def build_agy_command(args: argparse.Namespace, prompt: str, agy_path: str) -> list[str]:
    """Assemble the `agy` CLI argv list safely without shell interpolation."""
    cmd = [agy_path, "-p", prompt, "--output-format", "json"]

    if args.print_timeout:
        cmd.extend(["--print-timeout", args.print_timeout])
    if args.mode:
        cmd.extend(["--mode", args.mode])
    if args.model:
        cmd.extend(["--model", args.model])
    if args.effort:
        cmd.extend(["--effort", args.effort])
    if args.agent:
        cmd.extend(["--agent", args.agent])
    if args.conversation:
        cmd.extend(["--conversation", args.conversation])
    elif args.continue_last:
        cmd.append("--continue")
    for extra_dir in args.add_dir:
        cmd.extend(["--add-dir", extra_dir])
    if args.json_schema:
        cmd.extend(["--json-schema", args.json_schema])
    if args.settings:
        cmd.extend(["--settings", args.settings])
    if args.sandbox:
        cmd.append("--sandbox")
    if args.dangerously_skip_permissions:
        cmd.append("--dangerously-skip-permissions")

    return cmd


def parse_agy_json_stdout(stdout: str) -> dict[str, Any] | None:
    """Parse the single-line JSON envelope emitted by `agy -p --output-format json`."""
    stripped = stdout.strip()
    if not stripped:
        return None

    try:
        parsed = json.loads(stripped)
        if isinstance(parsed, dict):
            return parsed
    except json.JSONDecodeError:
        pass

    for line in reversed(stripped.splitlines()):
        candidate = line.strip()
        if not candidate.startswith("{"):
            continue
        try:
            parsed = json.loads(candidate)
        except json.JSONDecodeError:
            continue
        if isinstance(parsed, dict) and ("status" in parsed or "response" in parsed):
            return parsed

    return None


def analyze_stderr(stderr: str) -> dict[str, Any]:
    """Classify warnings and permission notices emitted on `agy` stderr."""
    lines = [line for line in stderr.splitlines() if line.strip()]
    return {
        "lines": lines,
        "soft_denied": bool(_SOFT_DENY_RE.search(stderr)),
        "auth_error": bool(_AUTH_ERROR_RE.search(stderr)),
        "mode_fallback": bool(_MODE_FALLBACK_RE.search(stderr)),
    }


def _resolve_prompt(args: argparse.Namespace) -> str:
    if args.prompt is not None:
        prompt = args.prompt
    elif args.prompt_file is not None:
        if args.prompt_file == "-":
            prompt = sys.stdin.read()
        else:
            prompt_path = Path(args.prompt_file)
            if not prompt_path.is_file():
                raise ValueError(f"Prompt file not found: {args.prompt_file}")
            prompt = prompt_path.read_text(encoding="utf-8")
    elif not sys.stdin.isatty():
        prompt = sys.stdin.read()
    else:
        raise ValueError("No prompt provided. Pass -p/--prompt, -f/--prompt-file, or pipe stdin.")

    if not prompt.strip():
        raise ValueError("Prompt cannot be empty.")
    return prompt


def _save_json_if_requested(path_str: str | None, payload: dict[str, Any]) -> None:
    if not path_str:
        return
    out_path = Path(path_str)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def _format_markdown(result: dict[str, Any]) -> str:
    lines: list[str] = []
    status = result.get("status", "UNKNOWN")
    conv_id = result.get("conversation_id") or "-"
    duration = result.get("duration_seconds")
    dur_str = f"{duration:.2f}s" if isinstance(duration, (int, float)) else "-"
    turns = result.get("num_turns")
    turns_str = str(turns) if turns is not None else "-"
    usage = result.get("usage")
    tokens_str = (
        str(usage.get("total_tokens"))
        if isinstance(usage, dict) and usage.get("total_tokens") is not None
        else "-"
    )

    lines.append(
        f"## Antigravity Subagent Result (`{status}`)"
    )
    lines.append(
        f"- **Conversation ID**: `{conv_id}` | **Duration**: {dur_str} | "
        f"**Turns**: {turns_str} | **Total Tokens**: {tokens_str}"
    )
    lines.append(f"- **Workdir**: `{result.get('workdir', '')}`")

    if result.get("soft_denied"):
        lines.append(
            "\n> **[WARNING: Soft-denied tool call detected in stderr]** "
            "In headless mode `agy -p` continues and may exit 0 even when an unapproved "
            "tool action was blocked. Inspect stderr below and verify workspace changes."
        )
    if result.get("auth_error"):
        lines.append(
            "\n> **[WARNING: Authentication required]** "
            "Run `agy` interactively once on this host to sign in."
        )
    if result.get("mode_fallback"):
        lines.append(
            "\n> **[WARNING: Mode fallback]** "
            "`auto` mode is unavailable for this account/platform; `agy` fell back to `default` mode."
        )

    if result.get("error"):
        lines.append(f"\n### Error\n```\n{result['error']}\n```")

    if result.get("structured_output") is not None:
        pretty = json.dumps(result["structured_output"], ensure_ascii=False, indent=2)
        lines.append(f"\n### Structured Output\n```json\n{pretty}\n```")

    response_text = (result.get("response") or "").strip()
    if response_text:
        lines.append(f"\n### Response\n{response_text}")

    stderr_text = (result.get("stderr") or "").strip()
    if stderr_text:
        lines.append(f"\n### Stderr Diagnostics\n```\n{stderr_text}\n```")

    return "\n".join(lines) + "\n"


def _emit_result(args: argparse.Namespace, result: dict[str, Any]) -> None:
    _save_json_if_requested(args.save_json, result)
    if args.json:
        sys.stdout.write(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    else:
        sys.stdout.write(_format_markdown(result))


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Run Antigravity CLI (`agy -p`) safely as a headless subagent."
    )
    prompt_group = parser.add_mutually_exclusive_group()
    prompt_group.add_argument("-p", "--prompt", help="Prompt text to send to agy.")
    prompt_group.add_argument(
        "-f",
        "--prompt-file",
        help="Read prompt text from a UTF-8 file (or '-' for stdin).",
    )

    parser.add_argument(
        "-C",
        "--workdir",
        default=".",
        help="Working directory for the agy subagent (default: current directory).",
    )
    parser.add_argument(
        "--mode",
        choices=["auto", "accept-edits", "plan", "default"],
        help="Execution mode for agy.",
    )
    parser.add_argument("--model", help="Model slug (list via `agy models`).")
    parser.add_argument(
        "--effort",
        choices=["low", "medium", "high", "xhigh", "max"],
        help="Reasoning effort level.",
    )
    parser.add_argument("--agent", help="Custom agent name (list via `agy agents`).")

    conv_group = parser.add_mutually_exclusive_group()
    conv_group.add_argument("--conversation", help="Resume a specific conversation ID.")
    conv_group.add_argument(
        "--continue-last",
        action="store_true",
        help="Pass --continue to resume the most recent conversation.",
    )

    parser.add_argument(
        "--add-dir",
        action="append",
        default=[],
        help="Additional directory to grant agy workspace access (repeatable).",
    )
    parser.add_argument(
        "--json-schema",
        help="JSON schema string, primitive name, or path to schema file.",
    )
    parser.add_argument(
        "--settings",
        help="Session-only settings JSON string or file path.",
    )
    parser.add_argument(
        "--sandbox",
        action="store_true",
        help="Enable terminal sandbox restrictions (--sandbox).",
    )
    parser.add_argument(
        "--print-timeout",
        default="10m",
        help="Timeout passed to agy --print-timeout (default: 10m; '0s' disables).",
    )
    parser.add_argument(
        "--grace-seconds",
        type=int,
        default=45,
        help="Extra seconds added to --print-timeout for the outer process guard (default: 45).",
    )
    parser.add_argument(
        "--dangerously-skip-permissions",
        action="store_true",
        help="Auto-approve all tool calls and disable sandbox (isolated environments only).",
    )
    parser.add_argument(
        "--fail-on-soft-deny",
        action="store_true",
        help="Exit with code 3 if stderr indicates a soft-denied tool call even when agy exits 0.",
    )
    parser.add_argument(
        "--save-json",
        help="Write normalized JSON result to this file path.",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="Emit normalized JSON summary to stdout instead of Markdown.",
    )
    parser.add_argument(
        "--agy-bin",
        default=os.environ.get("AGY_BIN", "agy"),
        help="Path or executable name for agy (default: $AGY_BIN or 'agy').",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print resolved command, workdir, and outer timeout without running agy.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.grace_seconds < 0:
        sys.stderr.write("Error: --grace-seconds must be >= 0.\n")
        return 2

    workdir = str(Path(args.workdir).resolve())
    if not Path(workdir).is_dir():
        sys.stderr.write(f"Error: Workdir does not exist or is not a directory: {workdir}\n")
        return 2

    try:
        prompt = _resolve_prompt(args)
    except (ValueError, OSError) as exc:
        sys.stderr.write(f"Error: {exc}\n")
        return 2

    resolved_bin = shutil.which(args.agy_bin) or args.agy_bin
    cmd = build_agy_command(args, prompt, resolved_bin)

    parsed_print_timeout = parse_duration_seconds(args.print_timeout)
    outer_timeout: float | None = (
        parsed_print_timeout + float(args.grace_seconds)
        if parsed_print_timeout is not None
        else None
    )

    if args.dry_run:
        dry_payload = {
            "dry_run": True,
            "argv": cmd,
            "workdir": workdir,
            "timeout_seconds": outer_timeout,
        }
        if args.json:
            sys.stdout.write(json.dumps(dry_payload, ensure_ascii=False, indent=2) + "\n")
        else:
            sys.stdout.write(
                f"Workdir: {workdir}\n"
                f"Outer timeout: {outer_timeout}s\n"
                f"Command argv: {json.dumps(cmd, ensure_ascii=False)}\n"
            )
        return 0

    started = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            cwd=workdir,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=outer_timeout,
            shell=False,
        )
    except FileNotFoundError:
        result = {
            "ok": False,
            "exit_code": 127,
            "agy_returncode": None,
            "status": "MISSING_BINARY",
            "conversation_id": "",
            "response": "",
            "structured_output": None,
            "error": f"Antigravity CLI executable not found: {args.agy_bin}",
            "soft_denied": False,
            "auth_error": False,
            "mode_fallback": False,
            "stderr": "",
            "duration_seconds": round(time.monotonic() - started, 3),
            "num_turns": None,
            "usage": None,
            "workdir": workdir,
        }
        _emit_result(args, result)
        return 127
    except subprocess.TimeoutExpired as exc:
        elapsed = round(time.monotonic() - started, 3)
        stdout_raw = (
            exc.stdout.decode("utf-8", errors="replace")
            if isinstance(exc.stdout, bytes)
            else (exc.stdout or "")
        )
        stderr_raw = (
            exc.stderr.decode("utf-8", errors="replace")
            if isinstance(exc.stderr, bytes)
            else (exc.stderr or "")
        )
        stderr_info = analyze_stderr(stderr_raw)
        result = {
            "ok": False,
            "exit_code": 124,
            "agy_returncode": None,
            "status": "TIMEOUT",
            "conversation_id": "",
            "response": stdout_raw.strip(),
            "structured_output": None,
            "error": f"Timed out after {outer_timeout}s waiting for agy -p.",
            "soft_denied": stderr_info["soft_denied"],
            "auth_error": stderr_info["auth_error"],
            "mode_fallback": stderr_info["mode_fallback"],
            "stderr": stderr_raw.strip(),
            "duration_seconds": elapsed,
            "num_turns": None,
            "usage": None,
            "workdir": workdir,
        }
        _emit_result(args, result)
        return 124

    elapsed = round(time.monotonic() - started, 3)
    stdout_raw = proc.stdout or ""
    stderr_raw = proc.stderr or ""
    stderr_info = analyze_stderr(stderr_raw)
    envelope = parse_agy_json_stdout(stdout_raw)

    if envelope is not None:
        status = str(envelope.get("status") or ("SUCCESS" if proc.returncode == 0 else "ERROR"))
        conversation_id = str(envelope.get("conversation_id") or "")
        response = str(envelope.get("response") or "")
        structured_output = envelope.get("structured_output", None)
        error = envelope.get("error")
        duration_seconds = envelope.get("duration_seconds")
        if not isinstance(duration_seconds, (int, float)):
            duration_seconds = elapsed
        num_turns = envelope.get("num_turns")
        usage = envelope.get("usage")
    else:
        status = "SUCCESS" if proc.returncode == 0 else "ERROR"
        conversation_id = ""
        response = stdout_raw.strip()
        structured_output = None
        error = (
            stderr_raw.strip() or f"agy exited with non-zero code {proc.returncode}"
            if proc.returncode != 0
            else None
        )
        duration_seconds = elapsed
        num_turns = None
        usage = None

    if proc.returncode != 0 or status != "SUCCESS":
        exit_code = 1
        if not error:
            error = stderr_raw.strip() or f"agy finished with status={status}, code={proc.returncode}"
    elif args.fail_on_soft_deny and stderr_info["soft_denied"]:
        exit_code = 3
        if not error:
            error = "One or more tool actions were soft-denied in headless mode (check stderr)."
    else:
        exit_code = 0

    result = {
        "ok": exit_code == 0,
        "exit_code": exit_code,
        "agy_returncode": proc.returncode,
        "status": status,
        "conversation_id": conversation_id,
        "response": response,
        "structured_output": structured_output,
        "error": error,
        "soft_denied": stderr_info["soft_denied"],
        "auth_error": stderr_info["auth_error"],
        "mode_fallback": stderr_info["mode_fallback"],
        "stderr": stderr_raw.strip(),
        "duration_seconds": duration_seconds,
        "num_turns": num_turns,
        "usage": usage,
        "workdir": workdir,
    }

    _emit_result(args, result)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
