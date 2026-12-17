#!/usr/bin/env bash
set -euo pipefail

TARGET_DIR="${1:-$HOME/.hermes/skills/autonomous-ai-agents/agy-subagent}"
mkdir -p "$TARGET_DIR/scripts" "$TARGET_DIR/references"

cat <<'__AGY_SUBAGENT_SKILL_MD__' > "$TARGET_DIR/SKILL.md"
---
name: agy-subagent
description: Delegate tasks to Antigravity CLI (agy -p) as a subagent.
version: 1.0.0
author: Custom
license: MIT
platforms: [linux, macos, windows]
metadata:
  hermes:
    category: autonomous-ai-agents
    tags: [Coding-Agent, Antigravity, AGY, Subagent, Headless, Gemini, CLI]
    related_skills: [claude-code, codex, opencode, antigravity-cli]
    requires_toolsets: [terminal]
    config:
      - key: antigravity.default_mode
        description: "Default execution mode for agy -p (auto, accept-edits, plan, default)"
        default: "auto"
        prompt: "Default agy -p execution mode (auto, accept-edits, plan, default)"
      - key: antigravity.default_model
        description: "Default model slug for agy -p (empty uses agy configured default)"
        default: ""
        prompt: "Default Antigravity model slug (run 'agy models' to list, or leave empty)"
      - key: antigravity.print_timeout
        description: "Default --print-timeout duration passed to agy -p"
        default: "10m"
        prompt: "Default --print-timeout for agy -p runs (e.g. 10m, 20m)"
---

# Antigravity Subagent (`agy -p`) — Hermes Orchestration Guide

Use Google Antigravity CLI (`agy`) in non-interactive print mode (`agy -p`) as an autonomous coding, research, or second-opinion subagent from Hermes. Prefer the bundled wrapper `python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py` so prompts avoid shell-quoting bugs, JSON envelopes are parsed reliably, `stderr` soft-denials are surfaced explicitly, and timeouts stay bounded.

For advanced `stream-json` warm multi-turn sessions, full `permissions.allow` rule syntax, and model family tables, load the Level-2 reference on demand:
`skill_view("agy-subagent", "references/headless-protocol.md")`.

## When to Use

- The user asks Hermes to delegate work to Antigravity / `agy` as a subagent (e.g., "用 agy 幫忙改這段 code", "let agy -p implement/review this", "use Antigravity as a subagent").
- You want a Gemini 4 (`gemini-4-neon-*`, `gemini-4-carbon-*`, `gemini-4-hydrogen-*`, `gemini-pro-orchestrator*`) second-opinion code review, security audit, or architecture plan.
- You want to fan out parallel, isolated coding subtasks across `git worktree` checkouts using `agy -p`.
- You want structured JSON extraction from a codebase via `agy -p --output-format json --json-schema`.

## Prerequisites

1. Verify `agy` is installed and check its version non-interactively:
   ```text
   terminal(command="command -v agy && agy --version")
   ```
2. Ensure Antigravity authentication is already cached (user ran `agy` interactively once to sign in). In headless mode without cached auth, `agy -p` exits non-zero instead of hanging.
3. Python 3.10+ (stdlib only) for `${HERMES_SKILL_DIR}/scripts/agy_run.py`.

## Quick Reference

| Subagent Task | Recommended Command Pattern |
| :--- | :--- |
| Read-only plan or review | `python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --mode plan --sandbox -p "Review git diff for bugs"` |
| Workspace code edits only | `python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --mode accept-edits -p "Refactor src/auth.py"` |
| Autonomous fix + run tests | `python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --mode auto --print-timeout 15m -p "Fix failing tests"` |
| Scoped command permissions | `python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --mode accept-edits --sandbox --settings '{"permissions":{"allow":["command(pytest)"]}}' -p "Fix and run pytest"` |
| Pin model & effort | `python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --model gemini-4-neon-high --effort high -p "Audit concurrency safety"` |
| Resume specific subagent thread | `python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --conversation <conversation_id> -p "Now add unit tests"` |
| Structured JSON output | `python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --mode plan --json-schema '{"type":"object","properties":{"issues":{"type":"array","items":{"type":"string"}}},"required":["issues"]}' --json -p "List issues"` |
| Direct CLI one-shot (no wrapper) | `agy -p "Summarize repo architecture" --output-format json --mode plan --print-timeout 5m` |

## Procedure

### Step 1: Choose the Orchestration Pattern

Pick one pattern based on task duration, isolation needs, and whether Hermes needs to keep conversing with the user:

1. **Pattern A — Synchronous One-Shot (short tasks <= 5 min)**:
   Run `agy_run.py` directly via `terminal` and set Hermes's outer `timeout=` at least 60s higher than `--print-timeout`:
   ```text
   terminal(
     command="python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --mode plan --print-timeout 5m -p 'Audit src/api.py for injection bugs'",
     workdir="/path/to/repo",
     timeout=360
   )
   ```
   Wait until `terminal` returns and inspect `Status`, `Conversation ID`, `Response`, and any `Stderr Diagnostics`.

2. **Pattern B — Background Async Subagent (long tasks > 5 min)**:
   Launch `agy_run.py` with `background=true, notify_on_complete=true` and `--save-json` so Hermes stays responsive and receives a clean completion report:
   ```text
   terminal(
     command="python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --mode auto --print-timeout 20m --save-json ~/.hermes/cache/scratch/agy-task.json -p 'Implement feature X and run tests'",
     workdir="/path/to/repo",
     background=true,
     notify_on_complete=true
   )
   ```
   Monitor progress with `process(action="poll", session_id=...)` or `process(action="log", session_id=...)`, or block cleanly with `process(action="wait", session_id=...)`.

3. **Pattern C — Isolated Hermes `delegate_task` Wrapper**:
   When you want fresh context isolation for a complex multi-step subagent workflow (for example, preparing inputs, invoking `agy -p`, then running Hermes post-checks without polluting the main conversation):
   - Spawn a child via `delegate_task(...)` and instruct the child to run `agy_run.py`.
   - **Lifecycle rule**: Hermes terminates child-owned background processes when a `delegate_task` child returns. Inside a `delegate_task` child, run `agy_run.py` synchronously OR call `process(action="wait", session_id=...)` before returning the final summary.

4. **Pattern D — Parallel `git worktree` Fan-Out**:
   Create one `git worktree` per independent subtask, launch one background `agy_run.py` per worktree, track each returned `conversation_id`, wait for all sessions, then inspect diffs and merge cleanly. Never point two concurrent `agy -p` writers at the same working tree.

### Step 2: Select Execution Mode & Least-Privilege Permissions

Because `agy -p` has no interactive confirmation UI, permission policy determines whether tool calls succeed or get soft-denied:

- **Read-only reviews / plans**: `--mode plan --sandbox`.
- **File edits without arbitrary shell execution**: `--mode accept-edits`.
- **Edits + safe/sandboxed commands**: `--mode auto` (respects `antigravity.default_mode` if configured).
- **Specific test/build commands without full bypass**: keep `--mode accept-edits --sandbox` and pass ephemeral `--settings '{"permissions":{"allow":["command(pytest)","command(git diff)"]}}'`. Session `--settings` overrides are never persisted to `~/.gemini/antigravity-cli/settings.json`.
- **Full bypass (`--dangerously-skip-permissions`)**: disables the sandbox and auto-approves all tools. Use **only** when explicitly authorized by the user inside an isolated container/VM/sandbox runtime. Never default to it.

### Step 3: Craft a Self-Contained Subagent Brief

`agy -p` starts with a fresh conversation and zero memory of the parent Hermes chat. Make every prompt self-contained:

1. **Objective**: Clear end state and acceptance criteria.
2. **Scope & Files**: Exact target file paths or directories (and `--add-dir` for external context roots).
3. **Constraints**: Rules to follow (e.g., "Do not modify public API signatures", "Read-only: do not edit files").
4. **Verification Loop**: Exact local test/lint/build command to run and report (e.g., `pytest tests/test_auth.py`).

For multi-line prompts or prompts containing quotes, backticks, or `$VARS`, write the brief to a file or pipe via heredoc so the shell never mangles arguments:

```text
terminal(
  command="python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --mode accept-edits --print-timeout 15m -f - <<'EOF'\nImplement rate limiting in src/middleware.py.\nConstraints:\n- Keep existing MiddlewareConfig signature.\nRun `pytest tests/test_middleware.py` and report exact results.\nEOF",
  workdir="/path/to/repo",
  timeout=960
)
```

### Step 4: Inspect Output, Soft-Denials & Resume by ID

Check every result returned by `agy_run.py`:

1. Confirm `status == "SUCCESS"` and `exit_code == 0`.
2. Check `soft_denied`: if `true`, a tool action needed approval that headless mode lacked—add `--mode` or `--settings '{"permissions":{"allow":[...]}}'` (or pass `--fail-on-soft-deny` to turn soft-denials into exit code `3`).
3. Check `auth_error` (user must authenticate once interactively with `agy`) and `mode_fallback` (account/platform lacks `auto` mode and fell back to `default`).
4. For follow-up fixes or second passes, resume the exact subagent thread using `--conversation <conversation_id>` rather than `--continue-last` so concurrent subagents never hijack each other's history:
   ```text
   terminal(
     command="python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py -C /path/to/repo --conversation <conversation_id> --mode accept-edits -p 'Fix the edge case you flagged and re-run pytest'",
     workdir="/path/to/repo",
     timeout=660
   )
   ```

### Step 5: Independently Verify Workspace Diff & Tests

Never trust a subagent's prose summary alone after a mutating run:

1. Run `git status` and `git diff` in `/path/to/repo` to inspect every modified or newly created file.
2. Run the project's test/lint suite directly from Hermes `terminal` to verify the final workspace state before reporting completion to the user.

## Bundled Helper Script

`${HERMES_SKILL_DIR}/scripts/agy_run.py` wraps `agy -p --output-format json` using Python `subprocess.run(..., shell=False, stdin=subprocess.DEVNULL)`:

- **Prompt inputs**: `-p/--prompt <text>`, `-f/--prompt-file <path|->`, or piped `stdin`.
- **Execution options**: `-C/--workdir`, `--mode`, `--model`, `--effort`, `--agent`, `--add-dir` (repeatable), `--settings`, `--sandbox`, `--json-schema`, `--dangerously-skip-permissions`.
- **Continuation**: `--conversation <id>` or `--continue-last` (`--continue`).
- **Safety & output**: `--print-timeout` (default `10m`), `--grace-seconds` (default `45` added to outer `subprocess` timeout), `--fail-on-soft-deny` (exits `3` on `stderr` permission blocks), `--json` (machine-readable envelope), `--save-json <path>`, `--dry-run`.
- **Exit codes**: `0` success, `1` execution/agent error, `2` invalid CLI args or prompt/workdir error, `3` soft-denied with `--fail-on-soft-deny`, `124` outer timeout, `127` `agy` binary missing.

## Pitfalls

- **Soft-denied tools still exit `0`**: In headless mode, unapproved tool actions are soft-denied—`agy -p` logs a notice to `stderr`, finishes its text reply, and exits `0` with `status: "SUCCESS"`. Always inspect `stderr` (or pass `--fail-on-soft-deny` to `agy_run.py`) and verify workspace diffs.
- **`--print-timeout` defaults to `0s`, and `--max-turns` does not exist**: `agy -p` waits indefinitely unless bounded by `--print-timeout`. Always pass `--print-timeout` and set Hermes `terminal(..., timeout=...)` higher than `--print-timeout` so `agy` flushes its JSON result instead of being SIGKILLed mid-turn.
- **`agy --version` vs `agy version`**: Always use `agy --version` for health checks. Bare `agy version` launches an interactive view and fails or hangs without a TTY.
- **Headless `--model` validation is strict**: Unlike the TUI, `agy -p` does not fall back on unknown model slugs—it exits `1` with `status: "ERROR"`. Run `agy models` to verify exact slugs first.
- **Prefer `--conversation <id>` over `-c` / `--continue`**: `-c` grabs the latest workspace conversation and races when parallel `agy -p` instances share a repo. Always capture `conversation_id` from JSON output and pass `--conversation <id>`.
- **Never mix `-p` with `--input-format stream-json`**: Streaming input mode listens exclusively on `stdin` and drops any `-p` flag argument. See `references/headless-protocol.md` for warm multi-turn sessions.
- **Enterprise / Business `auto` mode fallback**: Accounts without `auto` mode support log a `stderr` warning and silently run in `default` mode, soft-denying edits and commands unless `permissions.allow` or `--mode accept-edits` is provided.
- **Inspect CLI logs with `read_file`**: On unexplained failures or auth issues, read `~/.gemini/antigravity-cli/log/cli-*.log` and `~/.gemini/antigravity-cli/settings.json` directly via `read_file`.

## Verification

1. Validate the bundled runner without invoking `agy`:
   ```text
   terminal(command="python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py --dry-run --json -p 'Review git diff' --mode plan --print-timeout 5m")
   ```
   Confirm exit `0` and JSON containing `"dry_run": true` and `"timeout_seconds": 345.0`.
2. Verify `agy` binary availability and cached auth with a read-only smoke test:
   ```text
   terminal(command="command -v agy && agy --version && python3 ${HERMES_SKILL_DIR}/scripts/agy_run.py --mode plan --print-timeout 2m --json -p 'Reply with exactly: OK'")
   ```
   Confirm exit `0`, `"status": "SUCCESS"`, a non-empty `"conversation_id"`, and `"auth_error": false`.
__AGY_SUBAGENT_SKILL_MD__

cat <<'__AGY_SUBAGENT_RUN_PY__' > "$TARGET_DIR/scripts/agy_run.py"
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
__AGY_SUBAGENT_RUN_PY__

cat <<'__AGY_SUBAGENT_REF_MD__' > "$TARGET_DIR/references/headless-protocol.md"
# Antigravity CLI (`agy`) Headless Protocol & Permissions Reference

Level-2 reference for advanced `agy` subagent patterns: warm multi-turn NDJSON streaming sessions, ephemeral least-privilege `--settings` rules, execution mode comparisons, and model/effort selection.

---

## 1. Warm Multi-Turn Streaming Sessions (`stream-json`)

When Hermes needs to drive multiple consecutive turns with `agy` in a tight programmatic loop (for example, analyze -> patch -> run check -> refine) without paying CLI process startup cost on every turn, use bidirectional NDJSON streaming instead of repeated `agy -p --conversation <id>` spawns.

### Rules & Gotchas

- **Pair both flags**: `--input-format stream-json` requires `--output-format stream-json`.
- **Do NOT pass `-p`**: In streaming input mode, prompts are read exclusively from `stdin`; any `-p` flag prompt is dropped.
- **No CLI-handled slash commands**: Never send `/model`, `/usage`, `/credits`, etc. inside the JSON stream—those are answered locally by the CLI and cause an `ERROR` result (`exit 2`). Run `agy -p /model` as a separate standalone command if needed.
- **Close `stdin` to terminate**: The `agy` process stays open waiting for more turns until `stdin` closes. Read `stdout` line-by-line until an `{"event": "result", ...}` line arrives for the current turn before sending the next turn or closing `stdin`.
- **Turn vs. Session scope**: In the `result` event, `response` is scoped to the current turn, whereas `num_turns`, `duration_seconds`, and `usage` are cumulative across the session.

### Input & Output NDJSON Shapes

Input line written to `stdin`:

```json
{"event": "user", "message": {"content": "Summarize the auth flow in src/auth.py"}}
```

Equivalent content-block list form (`"text"` is the only supported block type):

```json
{"event": "user", "message": {"content": [{"type": "text", "text": "Summarize the auth flow."}]}}
```

Output lines emitted on `stdout`:

1. `{"event": "init", "conversation_id": "...", "init": {"cwd": "...", "tools": [...], "permission_mode": "..."}}` (once at startup)
2. `{"event": "step_update", "step_update": {"step_type": "user_input" | "agent_response" | "tool" | "checkpoint", "state": "ACTIVE" | "DONE", ...}}`
3. `{"event": "result", "result": {"conversation_id": "...", "status": "SUCCESS", "response": "...", "duration_seconds": 1.42, "num_turns": 1, "usage": {...}}}`

### Minimal Python Driver (`AgyWarmSession`)

```python
import json
import subprocess
from typing import Any


class AgyWarmSession:
    """Keep a single `agy` subprocess warm across multiple sequential turns."""

    def __init__(self, workdir: str, extra_args: list[str] | None = None) -> None:
        cmd = [
            "agy",
            "--input-format",
            "stream-json",
            "--output-format",
            "stream-json",
            *(extra_args or []),
        ]
        self.proc = subprocess.Popen(
            cmd,
            cwd=workdir,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            bufsize=1,
        )
        self.conversation_id: str | None = None

    def ask(self, prompt: str) -> dict[str, Any]:
        assert self.proc.stdin is not None and self.proc.stdout is not None
        payload = {"event": "user", "message": {"content": prompt}}
        self.proc.stdin.write(json.dumps(payload, ensure_ascii=False) + "\n")
        self.proc.stdin.flush()

        for line in self.proc.stdout:
            line = line.strip()
            if not line:
                continue
            event = json.loads(line)
            if event.get("event") == "init":
                self.conversation_id = event.get("conversation_id")
            elif event.get("event") == "result":
                result = event["result"]
                self.conversation_id = result.get("conversation_id") or self.conversation_id
                return result

        raise RuntimeError(f"agy warm session ended unexpectedly (code={self.proc.poll()})")

    def close(self) -> int:
        if self.proc.stdin and not self.proc.stdin.closed:
            self.proc.stdin.close()
        return self.proc.wait()
```

---

## 2. Execution Modes, Sandboxing & Scoped Permissions

### Mode Comparison in Headless Runs

| Flag | Workspace File Edits | Shell Commands | Sandbox | Notes |
| :--- | :--- | :--- | :--- | :--- |
| `--mode plan` | Denied (read-only) | Read-only / Policy | Optional (`--sandbox`) | Best for code review, architecture analysis, and pre-edit planning |
| `--mode accept-edits` | Auto-approved | Ask -> soft-denied unless allowed | Optional (`--sandbox`) | Good when `agy` should edit files while Hermes runs tests itself |
| `--mode auto` | Auto-approved | Safe/sandboxed auto-approved; risky -> soft-denied | Built-in auto evaluation | Default in `agy` v1.5.7+ when supported; falls back to `default` on Business/Enterprise plans |
| `--mode default` | Soft-denied unless allowed | Soft-denied unless allowed | Optional (`--sandbox`) | Strictest non-interactive mode; requires explicit `permissions.allow` rules |
| `--sandbox` | Per active mode | Restricted to workspace (`bubblewrap` / `seatbelt` / `AppContainer`) | Enabled | Prevents unapproved network/out-of-workspace writes |
| `--dangerously-skip-permissions` | Auto-approved | Auto-approved | Disabled | **Opt-in only** inside isolated containers/VMs when explicitly authorized |

### Ephemeral Least-Privilege Rules with `--settings`

Instead of modifying `~/.gemini/antigravity-cli/settings.json` globally or turning on `--dangerously-skip-permissions`, pass `--settings` with an inline JSON object (or a path to a JSON file) to scope permissions for a single subagent run. Session overrides are never saved to disk:

```bash
agy -p "Fix failing unit tests in tests/ and re-run pytest" \
  --output-format json \
  --mode accept-edits \
  --sandbox \
  --settings '{"permissions":{"allow":["command(pytest)","command(python3 -m pytest)","command(git status)","command(git diff)"]}}' \
  --print-timeout 15m
```

Common `permissions.allow` rule patterns:

- `"command(git)"` — Allow `git` invocations
- `"command(pytest)"` — Allow `pytest`
- `"command(regex:npm run (build|lint|test))"` — Regex-matched command allowance
- `"write_file(/tmp/build-output)"` — Allow writing to a specific path outside the workspace

---

## 3. Models, Reasoning Effort & Custom Agents

Discover exact slugs available for the currently signed-in Antigravity account before pinning:

```bash
agy models
agy agents
```

### Common Model Families (`--model`)

| Family | Typical Model Slugs | Best Used For |
| :--- | :--- | :--- |
| **Gemini 4 Neon** | `gemini-4-neon-xhigh`, `gemini-4-neon-high`, `gemini-4-neon-medium`, `gemini-4-neon-low` | Complex architecture, multi-file debugging, deep security/logic review (paid/Pro/Ultra/Team/PAYG) |
| **Gemini 4 Carbon** | `gemini-4-carbon-high`, `gemini-4-carbon-medium`, `gemini-4-carbon-low` | Frontier coding and verification tasks |
| **Gemini 4 Hydrogen** | `gemini-4-hydrogen-xhigh`, `gemini-4-hydrogen-high`, `gemini-4-hydrogen-medium`, `gemini-4-hydrogen-low` | Fast subagent tasks; available across all plans including Free |
| **Orchestrator** | `gemini-pro-orchestrator-neon`, `gemini-pro-orchestrator` | Planner + fast executor pairing for large multi-step tasks |

Notes:
- `--effort <low|medium|high|xhigh|max>` adjusts reasoning depth when supported by the selected model.
- Unlike interactive TUI mode, headless `agy -p` **does not silently fall back** on an unrecognized `--model` slug: it exits non-zero (`exit 1`) with `status: "ERROR"`.

---

## 4. Diagnostics & JSON Envelope Reference

### JSON Envelope Fields (`--output-format json`)

- `conversation_id` (`string`): Pass to `--conversation <id>` for deterministic follow-ups.
- `status` (`string`): `SUCCESS`, `ERROR`, `CANCELED`, `INTERRUPTED`, `INVALID`, `WAITING`, or `RUNNING`.
- `response` (`string`): Agent's final text answer.
- `error` (`string`): Error description (only present on failure).
- `structured_output` (`object`): Parsed payload when `--json-schema` is provided.
- `duration_seconds` (`number`), `num_turns` (`number`), `usage` (`{input_tokens, output_tokens, thinking_tokens, cache_read_tokens, total_tokens}`).

### Troubleshooting Logs

Read the latest CLI log via Hermes `read_file` if `agy -p` fails or behaves unexpectedly:
- `~/.gemini/antigravity-cli/log/cli-*.log`
- `~/.gemini/antigravity-cli/settings.json`
__AGY_SUBAGENT_REF_MD__

chmod +x "$TARGET_DIR/scripts/agy_run.py"

echo "Installed agy-subagent skill to: $TARGET_DIR"
ls -la "$TARGET_DIR" "$TARGET_DIR/scripts" "$TARGET_DIR/references"
