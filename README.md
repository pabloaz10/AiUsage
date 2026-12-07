# AI Usage (`pabloaz10.aiusage`)

A harness-agnostic YASB 3 widget that displays your local 5-hour and weekly AI token usage and reset timers directly on your bar and in a popup.

Switch between **Antigravity**, **Claude Code**, **Codex**, and **Other** (custom harness) directly from the top of the popup. Your selection is remembered across restarts.

## Installation

```powershell
yasbc addons install https://github.com/Pabloaz10/yasb-aiusage
```

Then add `pabloaz10.aiusage` to a bar in your `config.yaml`:

```yaml
bars:
  yasb-bar:
    widgets:
      right:
        - pabloaz10.aiusage
```

## Supported Harnesses

- **Antigravity**: Uses `agy usage --json` (Antigravity CLI) when installed to get **exact** 5h and weekly limits + reset times for Gemini and Claude/GPT models (cached for 2 minutes). Falls back to reading local session transcripts (`%USERPROFILE%\.gemini\antigravity\brain\**\.system_generated\logs\transcript.jsonl`) if `agy` is not installed.
- **Claude Code**: Reads local session logs from `%USERPROFILE%\.claude\projects\**\*.jsonl` (or `$env:CLAUDE_CONFIG_DIR`) and fetches live 5h/7d limits from Anthropic OAuth (`https://api.anthropic.com/api/oauth/usage`) when `~/.claude/.credentials.json` is present (or uses `%LOCALAPPDATA%\YASB\ClaudeUsage\limits.json`).
- **Codex**: Reads local session logs from `%USERPROFILE%\.codex\sessions\**\*.jsonl` (or `$env:CODEX_HOME`) and uses `rate_limits` from session `token_count` events when available.
- **Other**: Includes a **Copy setup prompt** button in the popup. Paste the prompt into any AI coding tool so it locates its own `.jsonl` logs and writes `%LOCALAPPDATA%\YASB\AiUsage\custom-harness.json` automatically.

## What It Reads & Writes

- **Reads**: Local `.jsonl` log files in the folders listed above, `%USERPROFILE%\.claude\.credentials.json` (only for Claude Code OAuth usage), and `%LOCALAPPDATA%\YASB\ClaudeUsage\limits.json` if present.
- **Writes**: Cache files and widget state (`state.json`, `claude-limits.json`, `custom-harness.json`) inside `%LOCALAPPDATA%\YASB\AiUsage\`.

> **Note on percentages:** For **Claude Code** (when signed in) and **Codex** (when session `rate_limits` are present), limits and reset times reflect real server data. Otherwise, token counts (`5h` / `7d`) are exact local totals and percentages/timers are **local estimates** based on configurable token budgets in `AiUsage.qml`.

## Customization

Edit `AiUsage.qml` (`Settings` block at the top) to adjust:

- `defaultHarness`: `"antigravity"`, `"claude"`, `"codex"`, or `"other"`
- `primary5hBudget` / `primaryWeeklyBudget` / `secondary5hBudget` / `secondaryWeeklyBudget`
- `updateInterval` (in milliseconds)
- `icon` (defaults to `"\ue945"` from Segoe Fluent Icons)
- `hotkey` (e.g. `"alt+shift+a"`)
