---
date: 2026-12-02T08:28:13.991687+00:00
git_commit: 0dd8033d1e1c48978eab0bed1f422e72f8ae6dfb
branch: main
topic: "Pulse fork features 1-5: command source, availability, badge counting, Explore links, import"
tags: [plan, pulse, command-source, status, import]
status: ready
---

# PLAN: Pulse fork features 1 to 5

Implements features 1 to 5 of GitHub issue #1. Features 6 to 9 (check-breach notifications, LiteLLM, agent sessions, small extras) are out of scope and get their own plans. Run after Phase 3 of `2026-12-02-resolve-open-issues.md`, because both change status derivation.

## Acceptance Criteria

- `command` sources run through a login shell with a 30 s timeout. A bare integer, a JSON array and a `{count, items}` object all parse. Empty stdout is an error; only a literal `0` is zero. A non-zero exit shows the first line of stderr, and the last good value is kept on error.
- An availability command (10 s timeout) with a non-zero exit pauses the source; nothing is counted while paused.
- `countInMenuBar` and `menuBarMinSeverity` apply in `Status`, so the badge, `velto status` and the xbar, starship and waybar formats agree. `SourceResult.count` feeds the badge.
- Explore links are built from `generatorURL` (absolute and relative). Without a usable URL the row is not clickable.
- The Pulse import maps every key with a Velto equivalent and adds a note for each dropped key. Imported `command` sources and availability commands arrive disabled.
- Old configs decode unchanged. Every feature has Swift Testing fixtures, docs and CLI parity.

## Technical Key Decisions and Tradeoffs

1. **Order after the main plan's Phase 3 (#22):** both touch `Status`.
2. **Per-source counting lives in `Status`,** settings copied into `SourceSnapshot` in `Monitor.reconcile`. The CLI never reads config, so it needs the snapshot copy.
3. **`SourceResult.count: Int?`:** bare numbers and paged totals; `Status` uses it when larger than the item list.
4. **Imported commands are disabled** and flagged in the import notes (same rule as #43).
5. **Unmet availability pauses,** not offline, so nothing is counted.
6. **Explore settings on `Source`:** `exploreURL`, `exploreDatasource`, optional `generatorBaseURL`; a pure builder next to `dashboardURL`.

## Current State

```
Source (Model.swift)        kind, url, orgID, requires: NetworkCondition?
  fetch   Integration protocol, one file per kind in Integrations/; Shell.run(loginShell: true)
  gate    NetworkGate.satisfied (VeltoApp/NetworkGate.swift:19), called at Monitor.swift:116
  count   Status.init(snapshot) (Status.swift:23), snapshot only
  result  SourceResult { alerts, checks } (Check.swift:160)
  import  PulseImport(toml:) (Store.swift:95), called at Monitor.swift:413
```

## Desired End State

`command` is a source kind. `NetworkCondition` has a `command` case. `Source` carries counting and Explore settings that reach every output through the snapshot. The import reports exactly what it dropped.

## Abstractions and Code Reuse

- `Sources/VeltoCore/Integrations/Command.swift` (new) - `Command: Integration`, pure `parse(_:)`, error mapping like `Docker.swift`.
- `Sources/VeltoCore/Model.swift` - `SourceKind.command`, `Source.command`, `countInMenuBar`, `menuBarMinSeverity`, `exploreURL`, `exploreDatasource`, `generatorBaseURL` (all `decodeIfPresent`); `NetworkCondition.command`.
- `Sources/VeltoCore/Check.swift` - `SourceResult.count`.
- `Sources/VeltoCore/Status.swift` - filter by snapshot counting settings.
- `Sources/VeltoCore/Store.swift` - `PulseImport` mapping and notes.
- `Sources/VeltoApp/NetworkGate.swift`, `Monitor.swift`, `SourceEditor.swift`, `MenuView.swift`; `Sources/VeltoCLI/Commands.swift`; `docs/USAGE.md`.

## Logging & Observability

Command errors surface as source errors, e.g. `tickets.sh: exit 2 · rate limited` and `Empty output · is the command logged in?`. A paused source shows `Not available: <label>`.

## Implementation

### Phase 1: command source kind

Dependencies: None

**Tasks**:
- [x] Add `SourceKind.command`, `Source.command` (decodeIfPresent), `needsURL = false`, no auth methods
- [x] Add `SourceResult.count: Int?` and thread it through `SourceSnapshot` and `Status` badge count
- [x] Create `Integrations/Command.swift`: run via `Shell.run([command], loginShell: true, timeout: 30)` with PATH prefix `~/.local/bin:/opt/homebrew/bin:/usr/local/bin`
- [x] Pure `Command.parse`: bare integer, JSON array (`title|name, url, severity, status`), `{count, items}`; empty stdout throws; literal `0` is zero
- [x] Keep last good value on error; error text uses first stderr line or first 60 output characters
- [x] Editor: command field plus Test Connection; CLI: `velto source add command --command '...'`; note in USAGE.md that a command source adds no trust boundary beyond token commands
- [x] Tests: `echo 3`, array, count-over-items, empty output error, `echo 0`, non-zero exit

**Automated Verification**:
- [x] `swift build` passes
- [x] `swift test` passes

**Manual Verification**:
- [ ] A command source printing a number appears in the menu and counts in the badge

### Phase 2: Command-based availability condition

Dependencies: Phase 1 (shared shell and timeout helpers)

**Tasks**:
- [x] Add `NetworkCondition.command(String)`, decoding old configs unchanged
- [x] Evaluate it in `NetworkGate.satisfied` via `Shell.execute`, 10 s timeout; exit 0 means available
- [x] Paused reason `Not available: <label>`; add optional label field
- [x] CLI `--requires command:<cmd>`; third option in the editor's "Only check when" picker
- [x] Tests: exit 0, non-zero, timeout, old-config decode

**Automated Verification**:
- [x] `swift build` passes
- [x] `swift test` passes

### Phase 3: Per-source menu bar counting

Dependencies: Main plan Phase 3 (#22)

**Tasks**:
- [x] Add `countInMenuBar: Bool = true` and `menuBarMinSeverity: Severity?` to `Source`
- [x] Copy both into `SourceSnapshot` in `Monitor.reconcile`
- [x] Apply in `Status.init` / `SourceSnapshot.attention` so badge, `velto status`, xbar, starship and waybar agree; the menu still lists everything
- [x] Editor toggle and severity picker; CLI `--count-in-menu-bar on|off` and `--min-severity`
- [x] Tests: excluded source, minimum severity, `SourceResult.count` larger than items, all output formats

**Automated Verification**:
- [x] `swift build` passes
- [x] `swift test` passes

### Phase 4: Grafana Explore links

Dependencies: None

**Tasks**:
- [x] Add `exploreURL`, `exploreDatasource`, `generatorBaseURL` to `Source`
- [x] Pure builder: with both explore keys and a non-empty `g0.expr`, build `{exploreURL}/explore?schemaVersion=1&panes=<percent-encoded JSON>` (datasource `{type: prometheus, uid}`, query `{refId: A, expr, range: true, instant: true, editorMode: code}`, range `now-1h..now`); else resolve against `generatorBaseURL`; absolute URLs pass through; `+` decodes to a space, broken `%` stays literal; no URL means nil
- [x] Use it wherever `runbookURL` / `dashboardURL` are used: menu, main window, `Render.alerts`
- [x] Editor fields, CLI flags, USAGE.md
- [x] Tests: relative, absolute, `+` and `%`, missing `g0.expr`, no URL

**Automated Verification**:
- [x] `swift build` passes
- [x] `swift test` passes

**Manual Verification**:
- [ ] Clicking a Mimir alert opens the expression in Grafana Explore

### Phase 5: Complete Pulse import

Dependencies: Phases 1 to 4

**Tasks**:
- [x] Map `mimir-alertmanager` to `alertmanager` plus `orgID`
- [x] Map `command`, `availability_command` + `unavailable_label`, `count_in_statusbar`, `statusbar_min_severity`, `explore_url`, `explore_datasource`, `query_base_url`
- [x] Imported `command` sources and availability commands arrive disabled, with a note "enable to run <command>"
- [x] Add a note for every key without an equivalent (`collapse`, `group`, others)
- [x] Tests: an approved synthetic seven-source fixture based on the issue's examples, asserting mapped fields and exact notes

**Automated Verification**:
- [x] `swift build` passes
- [x] `swift test` passes

## Implementation Notes

During implementation, document user feedback, problems, and decisions here.

- Phase 1: a count above the listed items is `SourceSnapshot.unlisted`; it adds to `attention` and `Status.firing` and is zero while paused. The menu shows "N items" or "N more not listed" for it.
- Phase 1: errors are mapped in `Command.result` (pure) rather than `Shell.run`, so the message names the script (`tickets.sh: exit 2 · rate limited`) and not the PATH prefix. Item links other than http(s) are dropped.
- Phase 1: a command source gets the same guards as a token command: `Control.needsConfirmation` asks before a new or changed command is saved from the terminal, and `Backup.needsReview` imports it switched off.
- No issue is closed by Phase 1 alone; #1 covers features 1 to 9.
- Phase 2: the case is `NetworkCondition.command(run:label:)`, stored as `{"command":{"run":"…","label":"…"}}`; `label` is optional and the paused reason falls back to the command name. The check lives in core (`NetworkCondition.commandSucceeds`, PATH prefix shared with the command source) so tests cover it; `NetworkGate` calls it.
- Phase 2: an availability command gets the token-command guards: `Control.needsConfirmation` asks before a new or changed one is saved from the terminal, and `Backup.needsReview` imports it switched off.
- Phase 3: counting applies to `Status` totals only (badge, `velto status` headline, plain, Starship, Waybar, xbar, JSON). Per-source lines (`SourceState`, the menu, `velto sources`) still count everything. Like the notification minimum, alerts without a severity and unlisted command items always count under a minimum severity. Offline and unknown checks are unaffected. CLI: `--count-in-menu-bar on|off`, `--min-severity all|info|warning|critical`. No issue is closed by Phase 3 alone.
- Phase 2: the CLI sets the command with `--requires command:CMD` and keeps an existing label; the label is set in the editor or with `velto source apply` JSON (no new CLI flag). No issue is closed by Phase 2 alone.
- Phase 4: the builder is `Source.alertLink(_:)` in core. `Fetcher.fetch` applies it to every fetched alert's `url` when the source has an Explore URL or a base URL, so the menu, main window, notifications, `velto alerts` (an `explore:` line) and xbar (row link plus an `--Explore` item) open the same link without the CLI reading config. A link that resolves to nothing keeps the raw value, which is never clickable; the row then falls back to the source's dashboard link, as before. The settings apply to Alertmanager and Grafana sources only (the kinds that parse `generatorURL`); `normalized()` clears them elsewhere. Changing them keeps cached alerts; new links arrive with the next check. In the panes JSON the pane `datasource` is the UID and the query `datasource` is `{type: prometheus, uid}`, as Grafana writes it. CLI: `--explore-url`, `--explore-datasource`, `--generator-base-url`. No issue is closed by Phase 4 alone.

- Phase 4: the builder reads the expression from the query before the fragment. Explore and generator base URLs must be HTTP(S) roots with no query or fragment. Verified with `swift build` and `swift test`.
- Phase 5: #1 gives snippets and describes seven sources. The approved synthetic fixture combines a Prometheus source, a Mimir Alertmanager source and five command sources. Pulse import lists unused keys by source or section and starts command sources and command-gated sources switched off. Re-import matches command sources by name and command because they have no URL. No issue is closed by Phase 5 alone.

## References

- https://github.com/Varell-co/velto/issues/1
- docs/agents/plans/2026-12-02-resolve-open-issues.md (Phase 3, #22)
