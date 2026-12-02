# AIUsage

A macOS menu bar app that shows how many tokens your local AI coding tools have used, and what that usage would cost at list API prices.

[한국어 README](README.ko.md)

- Reads the log files the tools already write on your Mac. No account, no API key.
- Makes no network requests by default. The only optional one is a daily version check you turn on yourself.
- Does not read credential files (`auth.json`, OAuth tokens, `.env`).

## What it shows

- **Menu bar:** today's cost or tokens, or this week's or this month's cost.
- **Week comparison:** this week against last week, in total and day by day.
- **30-day trend:** daily totals for the last 30 days.
- **Per provider:** today, this week, last week and this month, with token breakdown, per-model and per-project detail.
- **Plan limits:** Codex 5-hour and weekly usage percentage, when the log has it.
- **Budgets:** a notification at 80% and 100% of a daily or weekly budget.

## Supported tools

A tool appears only when its usage records exist on your Mac.

| Tool | Where it reads | Environment variable honored |
|---|---|---|
| Claude Code | `~/.claude/projects/**/*.jsonl` | `CLAUDE_CONFIG_DIR` |
| Codex CLI | `~/.codex/sessions/**/*.jsonl`, `~/.codex/archived_sessions/*.jsonl` | `CODEX_HOME` |
| opencode | `~/.local/share/opencode/opencode.db` (opened read-only) | `XDG_DATA_HOME` |
| pi | `~/.pi/agent/sessions/**/*.jsonl` | — |

An app launched from Finder does not inherit your shell's environment variables. If a tool keeps its data somewhere else, open **Settings → Providers → Choose…** and pick its data folder.

## Install

Requires macOS 14 or later.

### Homebrew

```bash
brew tap euzin/aiusage
brew trust --cask euzin/aiusage/aiusage
brew install --cask euzin/aiusage/aiusage
xattr -d com.apple.quarantine /Applications/AIUsage.app
```

This installs from the `euzin/homebrew-aiusage` tap. Recent Homebrew versions refuse to load a cask from a third-party tap until you run `brew trust`; older versions do not have that command, so skip that line there. The release build is ad-hoc signed and not notarized, so macOS blocks it until the quarantine attribute is removed; the `xattr` line does that.

### Download

Download `AIUsage.zip` from the Releases page, unzip it, move `AIUsage.app` to `/Applications`, then run:

```bash
xattr -d com.apple.quarantine /Applications/AIUsage.app
```

### Build from source

```bash
swift test
./scripts/build-app.sh
open dist/AIUsage.app
```

## About the cost figure

The cost is an estimate: token counts multiplied by each model's list API price. If you are on a subscription plan, you do not pay this amount.

- Built-in prices are in `Sources/AIUsageCore/Pricing.swift`.
- Models without a price count as $0 and are listed in the popover.
- To add a model or change a price without rebuilding, open **Settings → Pricing → Open…**, edit `~/Library/Application Support/AIUsage/pricing.json`, and press **Reload**:

```json
{ "models": [ { "prefix": "my-local-model", "input": 0, "output": 0, "cacheRead": 0 } ] }
```

Prices are USD per 1M tokens. `prefix` matches the start of the model ID, and the longest matching prefix wins.

## Command line

```bash
AIUsage.app/Contents/MacOS/AIUsage --print                 # text
AIUsage.app/Contents/MacOS/AIUsage --print --json          # JSON
AIUsage.app/Contents/MacOS/AIUsage --export csv --from 2026-12-01 --to 2026-12-07
```

CSV export covers the last 30 days, one row per day and provider.

## Troubleshooting

- **A tool is missing:** Settings shows "No usage records". Choose its data folder.
- **Values look too low:** Settings shows, per provider, how many files were read and how many lines could not be parsed. A non-zero "unreadable lines" count means the tool changed its log format; please open an issue.
- **Cache:** parsed results are cached in `~/Library/Caches/AIUsage`. Deleting that folder forces a full re-read.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to add a provider.

## License

MIT. See [LICENSE](LICENSE).
