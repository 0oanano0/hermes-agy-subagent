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
