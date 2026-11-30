---
date: 2026-11-30T12:26:20+00:00
git_commit: 8cff6085bb6924d955e8a945e28591c0b18358d4
branch: main
topic: "AI subscription usage (Claude Pro/Max, ChatGPT via Codex) as a Velto source"
tags: [research, codebase, web, integrations, checks, claude-code, codex]
status: complete
---

# Research: AI subscription usage in Velto

## Research Question

How could Velto show AI usage and budgets, targeting subscription plans (Claude Pro/Max, ChatGPT Plus/Pro) first rather than API billing? What data exists, and what in Velto's source architecture would it plug into?

## Summary

**Data.** Three local or official places carry subscription usage:

1. **Claude Code status line JSON (official, documented).** Claude Code pipes JSON to a user's status line command on every update. For Pro, Max and Ultra it includes `rate_limits.five_hour` and `rate_limits.seven_day`, each with `used_percentage` (0–100) and `resets_at` (Unix seconds). This is the server's real quota, not an estimate.
2. **Claude Code transcripts (local, undocumented format).** `~/.claude/projects/<cwd>/<session>.jsonl` holds per-response `message.usage` token counts. These are this Mac's activity only, with no quota.
3. **Codex CLI session logs (local, undocumented format).** `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` `token_count` events carry `rate_limits.primary` and `rate_limits.secondary`, each with `used_percent`, `window_minutes` and `resets_at`, plus `plan_type`.

A fourth source, the undocumented `GET api.anthropic.com/api/oauth/usage` called with Claude Code's Keychain OAuth token, is used by several menu bar apps. It is unofficial, reportedly returns 429s and nulls, and reports say Anthropic's Consumer Terms forbid using subscription OAuth tokens in other tools.

**Velto side.** A source returns `SourceResult(alerts:checks:)`. `Check` carries `value: Double?`, a preformatted `display` string and a `CheckState` (ok/warn/crit/unknown). The `.local` group already holds sources that read this Mac without a URL (This Mac, Docker). This Mac already has per-source warn and crit thresholds (`ThisMacSettings`). Checks are replaced on each poll and never create history or notifications; only alerts do. There is no gauge or progress UI for checks today.

```
Data on this Mac                              Velto
──────────────────────────────────────        ─────────────────────────────────────
Claude Code ──stdin JSON──▶ statusLine cmd    Integration.fetch(source, credentials)
  rate_limits.five_hour / seven_day             └▶ SourceResult
  (user already runs `burn statusline`)            ├ checks: [Check]  (value, display, state)
~/.claude/projects/**/*.jsonl                       └ alerts: [Alert]  (→ history, notifications)
  message.usage token counts                   Monitor.refresh  (global timer, 15–300 s)
~/.codex/sessions/**/rollout-*.jsonl             └▶ SnapshotMerge → snapshot.json
  token_count.rate_limits.primary/secondary      └▶ MenuView "Checks" rows (CheckRow)
```

Key files:

```
Sources/VeltoCore/
├── Check.swift                 Check, CheckState, PinnedQuery thresholds, SourceResult
├── Model.swift                 SourceKind, Source fields, ThisMacSettings, Alert, Severity
├── Fetch.swift                 Credentials, Fetcher
├── Merge.swift                 SnapshotMerge (checks replaced wholesale)
├── Store.swift                 app support paths, VELTO_HOME
├── Shell.swift                 local command runner (login shell option)
└── Integrations/
    ├── Integration.swift       Integration protocol, IntegrationGroup, kind → integration switch
    ├── ThisMac.swift           local readings → checks with thresholds
    └── Docker.swift            local CLI source, suggestion()
Sources/VeltoApp/
├── Monitor.swift               polling timer, refresh, apply, record history
├── MenuView.swift              per-source Checks section, CheckRow
└── SourceEditor.swift          kind picker and kind-specific sections
```

## Detailed Findings

### Velto: the Integration protocol

- `Integration` (`Sources/VeltoCore/Integrations/Integration.swift:6-34`) requires `kind`, `group`, `needsURL`, `defaultURL`, `urlPrompt`, `checksOnly`, `incompleteHint`, `authMethods`, `endpoint(for:)`, `isComplete(_:)`, `headers`, `authorize(apiKey:_:)`, `fetch(_:credentials:)`, `normalize(_:)`, `keyHelp(for:)` and `suggestion()`. Defaults are at lines 68-83.
- `checksOnly` marks kinds whose result is only checks: no "No firing alerts" line, no Checks heading, no Test Connection.
- `suggestion()` offers a ready-made source under "Suggested". It runs only during the picker's detect step, with a 3 s cap, never during polling (`Model.swift:169-193`).
- `IntegrationGroup` (`Integration.swift:51-66`) has alerting, uptime, incidents, ci and local.
- Registering a kind takes four steps:
  1. Append a case to `SourceKind` (`Model.swift:3-5`). Raw values are stored in config.json, so new kinds go at the end.
  2. Add its label (`Model.swift:7-25`).
  3. Add an arm to the `SourceKind.integration` switch (`Integration.swift:86-102`).
  4. Write the struct under `Integrations/`.

  Kind-specific editor sections live in `SourceEditor.swift`, e.g. `.thisMac` at line 85.

### Velto: checks, thresholds, alerts

- `Check` (`Check.swift:19-32`) has `id`, `name`, `value: Double?`, `display` (e.g. "11 %"), `state` and `message`. There is no maximum, limit or reset-time field.
- `CheckState` (`Check.swift:3-16`): warn and crit count as breaches, and unknown is never counted.
- `PinnedQuery` (`Check.swift:36-104`) holds unit, direction and warn/crit thresholds. `evaluate` is at line 81, and `Unit.format` at 119 renders percentages, days and bytes.
- `ThisMacSettings` (`Model.swift:154-180`) is the per-source threshold model. CPU defaults to warn 85 / crit 95, disk free to 15 / 5, battery to 20 / 10. The editor UI is `MetricRow` and `ThresholdField` (`SourceEditor.swift:551`).
- `ThisMac.swift:19-41` builds checks from local readings. A breach adds a `message` naming the busiest processes.
- `Alert` (`Model.swift:322-341`) has name, severity, target, summary, activeAt, url, labels and annotations.

### Velto: polling, storage, display

- One global timer at `config.refreshSeconds` drives polling (`Monitor.swift:355-361`). The choices are 15, 30, 60, 120 or 300 s (`Model.swift:205`), default 30. There is no per-source interval.
- `refresh()` (`Monitor.swift:87-115`) fetches active sources concurrently. `apply` (134-179) merges via `SnapshotMerge.merge` (`Merge.swift:23-57`); checks are replaced on every success (line 33).
- History and notifications come only from alerts: `record` (`Monitor.swift:182-197`) writes `history.jsonl`, and the notification lists are at 169-178. A breached check counts toward "firing" (`Status.swift:43-45`) but sends no notification of its own.
- Display: `MenuView.swift:287-298` shows a per-source Checks list. `CheckRow` (702-730) shows name, display text and a status symbol. There is no gauge or progress bar for checks.
- Local data lives in `~/Library/Application Support/co.varell.velto`, or `$VELTO_HOME` (`Store.swift:9-15`).
- `Shell` (`Shell.swift:20-34`) runs local commands, optionally in a login shell.

### Claude Pro/Max limits (official)

- Pro and Max have a **five-hour session limit** and a **weekly limit**, shared across claude.ai and Claude Code. Max also has a separate weekly limit for Fable. Max gives five times Pro's usage per five hours and per week. The weekly reset is a fixed time assigned per account. Sources: [Claude Code with Pro/Max](https://support.claude.com/en/articles/11145838-use-claude-code-with-your-pro-or-max-plan), [What is the Max plan](https://support.claude.com/en/articles/11049741-what-is-the-max-plan).
- Anthropic publishes no token numbers for these limits. Community caps (e.g. Pro ≈ 44k tokens per 5 h in Claude-Code-Usage-Monitor) are estimates.

### Claude Code status line JSON (verified against docs)

- Fields: `rate_limits.five_hour.used_percentage`, `rate_limits.seven_day.used_percentage` (0–100), and each window's `resets_at` (Unix epoch seconds). Source: [Customize your status line](https://code.claude.com/docs/en/statusline).
- Presence: only for claude.ai Pro, Max and Ultra (or a Claude apps gateway with a spend limit, which adds `rate_limits.spend_limit`). It appears only after the session's first API response. Each window can be absent, and a window is dropped once its `resets_at` passes.
- Timing: updates are event-driven, debounced at 300 ms. An optional `refreshInterval` re-runs the script on a timer. Updates can go quiet while a session is idle, and nothing arrives when no Claude Code session is open.
- The JSON also includes `transcript_path`, `session_id`, `model` and `context_window` token totals.
- **This machine:** `~/.claude/settings.json` already sets `statusLine.command` to `/Users/mike.fox/.cargo/bin/burn statusline`. Only one status line command can be configured.

### Claude Code transcripts (verified locally, key names only)

- Path: `~/.claude/projects/<encoded-cwd>/<sessionId>.jsonl`.
- Assistant entries carry `message.usage`: `input_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`, `output_tokens`, plus `message.model`, `message.id`, and top-level `requestId` and `timestamp`.
- Community tools dedupe on `message.id` + `requestId` (not confirmed in ccusage docs). ccusage groups usage into 5-hour "blocks" and prices it with LiteLLM rates ([ccusage](https://github.com/ryoppippi/ccusage)).
- Claude Code's docs say local history excludes claude.ai and other devices, and that `/usage` reads plan usage bars from the server ([Costs](https://code.claude.com/docs/en/costs)).

### Undocumented OAuth usage endpoint

- `GET https://api.anthropic.com/api/oauth/usage` with the OAuth bearer token and `anthropic-beta: oauth-2025-04-20`. Reported response: `five_hour` and `seven_day` objects with `utilization` and `resets_at` ([claude-code#31021](https://github.com/anthropics/claude-code/issues/31021)). Unverified.
- Token location: Keychain generic password, service `Claude Code-credentials`, account = macOS username. The item's existence was confirmed on this machine; the value was not read.
- Reported issues: `five_hour` can be null, and persistent 429s. `/usage` falls back to a cached snapshot for up to 60 min when rate limited.
- Terms: reporting from Feb 2026 says Anthropic's Consumer Terms do not permit using Free, Pro or Max OAuth tokens in other products or tools ([The Register](https://www.theregister.com/software/2026/02/20/anthropic-clarifies-ban-on-third-party-tool-access-to-claude/5014546)). Anthropic's own page was not reached.
- Menu bar apps using this approach include top_bar_claude_code_usage, cclimit, Usage4Claude and ClaudeMeter (community, not audited).

### ChatGPT Plus/Pro via Codex CLI (verified locally, key names only)

- Path: `~/.codex/sessions/YYYY/MM/DD/rollout-<timestamp>-<uuid>.jsonl` (present on this machine).
- `event_msg` entries with `payload.type == "token_count"` carry `payload.rate_limits`: `primary` and `secondary`, each with `used_percent`, `window_minutes` (300 = five-hour, 10080 = weekly) and `resets_at` (epoch s), plus `plan_type`, `limit_id`, `limit_name` and `credits`.
- Caveats: some versions wrote `rate_limits: null`; values only change while Codex runs; logs may be `.jsonl.zst`. There is no official schema ([openai/codex#14728](https://github.com/openai/codex/issues/14728)).

### Others (brief)

- GitHub Copilot is moving from premium requests to usage-based billing (from June 1, 2026, per secondary sources). Cursor was not researched.

## Code References

- `Sources/VeltoCore/Integrations/Integration.swift:6-34`: Integration protocol
- `Sources/VeltoCore/Integrations/Integration.swift:51-66`: IntegrationGroup (local group)
- `Sources/VeltoCore/Integrations/Integration.swift:86-102`: kind → integration switch
- `Sources/VeltoCore/Model.swift:3-5`: SourceKind (append-only raw values)
- `Sources/VeltoCore/Model.swift:49-127`: Source fields and tolerant decoder
- `Sources/VeltoCore/Model.swift:154-180`: ThisMacSettings thresholds
- `Sources/VeltoCore/Check.swift:3-32`: CheckState and Check
- `Sources/VeltoCore/Check.swift:36-104`: PinnedQuery thresholds and evaluate
- `Sources/VeltoCore/Check.swift:152-156`: SourceResult
- `Sources/VeltoCore/Integrations/ThisMac.swift:19-41`: local readings to checks
- `Sources/VeltoCore/Merge.swift:23-57`: snapshot merge, checks replaced
- `Sources/VeltoApp/Monitor.swift:87-197`: refresh, apply, history record
- `Sources/VeltoApp/MenuView.swift:287-298, 702-730`: Checks section and CheckRow
- `Sources/VeltoApp/SourceEditor.swift:85-95, 551`: This Mac editor, MetricRow

## Architecture Documentation

- A source kind is one `Integration` struct plus an editor section. The UI reads protocol properties rather than switching on `SourceKind`.
- Sources without a URL (`needsURL == false`) read this Mac directly; This Mac and Docker are in the `.local` group.
- Numbers shown when healthy are checks; events with a start and end are alerts. Only alerts produce history and notifications.
- Kind-specific settings are plain fields on `Source`, decoded with `decodeIfPresent` and defaults, e.g. `thisMac`, `dockerContext`.
- Velto's own state files sit in the app support directory, written atomically with mode 0600.

## Open Questions

- How Velto would receive status line JSON while the user already runs `burn statusline`: wrapping that command, or reading what another tool stores.
- How fresh the status line data is when no Claude Code session has run recently, and how claude.ai-only usage shows up there.
- Whether Codex `rate_limits` are reliably present in current Codex versions, and whether its logs are compressed on this machine.
- Anthropic's own Consumer Terms text on OAuth token use (only secondary reporting was found).
- How ccusage dedupes entries and defines 5-hour blocks (its docs page returned 404).
- Whether weekly limits for specific models (e.g. Fable on Max) appear as separate status line windows.

## Follow-up Research 2026-11-30: a usage view for AI, this Mac and servers

Scope added by the user: a dedicated UI in Velto for usage stats (AI plan limits, this Mac's CPU/memory/disk) that also covers remote servers, as an htop-style view so checking a server doesn't need an SSH session.

- No plan in `docs/agents/plans/` describes an htop-style or usage view. The closest are This Mac checks (`2026-11-23-connectors-and-local-sources.md`) and Proxmox storage alerts (`2026-11-30-infrastructure-connectors.md`, draft).
- `2026-11-17-alert-intelligence-and-signals.md:14` states the product promise: "Know what changed. Know what matters. Know where to look. No dashboards, no charts, no log explorer."
- Existing ways Velto already reaches server numbers:
  - Prometheus/Mimir sources with pinned PromQL queries (`PinnedQuery`, `Check.swift:36-104`). These return one value per query with warn/crit thresholds. Hosts running node_exporter expose CPU, memory, disk, load and network there.
  - SSH probes (`Probe.swift`) only read the SSH banner; they don't run commands.
  - Proxmox (draft plan) reads `/api2/json/cluster/resources`, which carries per-node and per-VM cpu, mem/maxmem and disk/maxdisk.
- UI today: checks render as text rows (`MenuView.swift:702-730`). There is no chart, gauge or per-host view; the main window has Overview, Alerts, Sources and Settings pages.
- Check values are not kept over time: the snapshot holds the latest value only, and `history.jsonl` records alert events only.
- Scope narrowed by the user (2026-11-30): this Mac's usage and AI plan usage only. Remote servers are out of scope for now.
- Decision by the user (2026-11-30): Claude limits arrive through a status line wrapper so Velto does not clash with an existing status line tool (here `burn statusline`), and it must also work on Macs without one.
  - Shape discussed: the bundled CLI gets `velto statusline [--then '<previous command>']`. It reads Claude Code's stdin JSON, saves `rate_limits` for the app, then pipes the same JSON to the `--then` command and prints its output. Without `--then` it prints a short line of its own.
  - Setup discussed: an app action edits only `statusLine` in `~/.claude/settings.json`, keeping the previous command as `--then`; a disconnect action restores the original exactly. The wrapped command gets a timeout so a failure never blanks the status line.
