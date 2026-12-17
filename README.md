# hermes-agy-subagent

Hermes Agent skill to orchestrate Google Antigravity CLI (`agy -p`) as a headless subagent.

讓 [Hermes Agent](https://github.com/NousResearch/hermes-agent) 透過 `agy -p`（Antigravity CLI 非互動模式）把任務委派給 Antigravity 當 subagent。

## 結構 / Layout

```
skills/agy-subagent/
├── SKILL.md                       # Hermes skill 說明（frontmatter + 使用指南）
├── scripts/agy_run.py             # agy -p 安全包裝器（純 stdlib）
└── references/headless-protocol.md # stream-json、權限規則、模型等進階參考
tests/test_agy_subagent.py         # 單元測試（使用 mock agy）
install_agy_subagent.sh            # 免 git 的單檔安裝腳本
```

## 前置需求 / Prerequisites

- 已安裝並登入 Antigravity CLI：`agy` 在 `PATH` 中（或設定 `AGY_BIN`），可先執行 `agy -p "hello"` 確認
- Python 3.8+
- Hermes Agent，並啟用 `terminal` toolset

## 安裝 / Install

**方式 1：Hermes 直接從 GitHub 安裝（推薦）**

```bash
hermes skills install 0oanano0/hermes-agy-subagent/skills/agy-subagent
# 或加入 tap，之後可搜尋/更新
hermes skills tap add 0oanano0/hermes-agy-subagent
```

**方式 2：手動複製**

```bash
git clone https://github.com/0oanano0/hermes-agy-subagent.git
mkdir -p ~/.hermes/skills/autonomous-ai-agents
cp -r hermes-agy-subagent/skills/agy-subagent ~/.hermes/skills/autonomous-ai-agents/
```

**方式 3：單檔安裝腳本**

```bash
curl -fsSL https://raw.githubusercontent.com/0oanano0/hermes-agy-subagent/main/install_agy_subagent.sh | bash
# 自訂目標路徑：bash install_agy_subagent.sh /path/to/skills/agy-subagent
```

## 使用 / Usage

在 Hermes 中直接請它「用 Antigravity 當 subagent 做 X」，或手動呼叫 `/agy-subagent`。Skill 會用包裝器執行：

```bash
python3 ~/.hermes/skills/autonomous-ai-agents/agy-subagent/scripts/agy_run.py \
  -C /path/to/repo --mode accept-edits --print-timeout 15m \
  -p "Fix the failing tests in tests/ and summarize the changes."
```

常用參數：`--mode {auto,accept-edits,plan,default}`、`--model`、`--effort`、`--conversation` / `--continue-last`、`--json-schema`、`--json`、`--dry-run`、`--fail-on-soft-deny`。

Exit codes：`0` 成功、`1` agy 失敗、`2` 參數錯誤、`3` soft-deny（搭配 `--fail-on-soft-deny`）、`124` 逾時、`127` 找不到 `agy`。

## 測試 / Tests

```bash
python3 -m unittest discover -s tests -v
```

## License

MIT
