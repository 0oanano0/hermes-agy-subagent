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
