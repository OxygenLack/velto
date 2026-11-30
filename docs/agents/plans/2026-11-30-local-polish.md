---
date: 2026-11-30T09:40:31+00:00
git_commit: 9ac63a1094771b85fcfc98dfdc3b12e64379b0ec
branch: main
topic: "Local polish: Swift Testing, persistent reminders, export, doc fixes"
tags: [plan, tests, notify, history, cli, export, docs]
status: draft
---

# PLAN: Local polish

Replace the precondition harness with a real `swift test` suite, make reminder timing survive an app restart, add CSV/JSON export of history and alerts from the CLI and the app, and fix small doc issues.

## Acceptance Criteria

- `swift test` runs the full suite with Swift Testing and reports every failure in one run. `Checks/` and the `VeltoChecks` target are gone.
- Reminders survive a restart: an alert reminded at 09:00 with a 60-minute interval reminds at about 10:00, even when the app relaunched at 09:30.
- `velto history --format csv` and `velto alerts --format csv` print CSV. `--json` keeps working on both. `--format json` is accepted as a synonym.
- The app's Alerts page has an `Export…` button that saves what's on screen (Firing or History tab, current range and search) as CSV or JSON.
- `docs/USAGE.md` has no double blank lines or missing blank line before a heading near the History section. `docs/DEVELOPMENT.md` uses a scratch path in the repo for demo screens and says `swift test` needs Xcode.

## Technical Key Decisions and Tradeoffs

1. **Swift Testing, Xcode required:** a `VeltoTests` test target using `import Testing`.
   - Why: every failure reported per run, `#expect` shows values, parameterized cases. The installed Command Line Tools have no `Testing.framework`, so the "CLT only" property of `VeltoChecks` is already lost with either framework.
   - Impact: `VeltoChecks` is deleted, not kept in parallel. `DEVELOPMENT.md` states the Xcode requirement.
2. **Reminder state in a new `state.json`:** next to `snapshot.json`, owned by the app.
   - Why: `snapshot.json` is the CLI's read contract and is printed by `velto status --format json`; app-internal bookkeeping stays out of it.
   - Impact: new `Store.stateURL`, `AppState` codable type, written only when the reminder map changes.
3. **Launch behavior:** persisted reminder times win. Only alerts with no persisted entry are seeded to "now".
   - Why: the point is that a restart does not reset the clock. An alert whose reminder came due while the app was closed reminds on the first round.
   - Impact: `Reminders.seed` takes the loaded map and fills only missing keys.
4. **Export in VeltoCore:** one `Export` enum produces CSV and JSON for history events and firing alerts; the CLI and the app both call it.
   - Why: one format, one place to test.
   - Impact: CSV follows RFC 4180 quoting (fields with `,`, `"` or newlines are quoted, quotes doubled). Dates are ISO 8601 UTC.

## Current State

```
Checks/main.swift (1,143 lines)   precondition() per check, top-level calls at 1094-1120
Package.swift                     .executableTarget(name: "VeltoChecks", path: "Checks")

Monitor.init                      lastReminded = Reminders.seed(snapshot.sources, now)   Monitor.swift:64
Monitor round                     Reminders.due(..., last: &lastReminded, ...)            Monitor.swift:160
                                  -> in memory only, reset on every launch

velto history --json              Store.encoder over [HistoryEvent]                        VeltoCLI/main.swift:100
velto alerts --json               Render.json(snapshot) (whole snapshot)                   VeltoCLI/main.swift:78
App Alerts page                   Firing | History tabs, range picker, search              MainWindow.swift:530-600
                                  no export
```

## Desired End State

```
Tests/VeltoTests/*.swift          @Test functions grouped by area, `swift test`
~/Library/Application Support/co.varell.velto/
  config.json  snapshot.json  history.jsonl  state.json  <- new: {"version":1,"lastReminded":{...}}

velto history --since 7d --format csv
at,source,kind,alert,target
2026-11-30T08:02:11Z,production,fired,DiskSpaceLow,postgres-02

velto alerts --format csv
source,alert,severity,target,summary,since
production,HighMemoryUsage,critical,api-server-01,,2026-11-30T06:37:00Z
```

App Alerts page header:

```
Current
┌───────────────────────────────────────────────┐
│ [Firing | History]  24h ▾        🔍 search     │
└───────────────────────────────────────────────┘
Proposed
┌───────────────────────────────────────────────┐
│ [Firing | History]  24h ▾   🔍 search  Export… │
└───────────────────────────────────────────────┘
Export… -> NSSavePanel, format popup (CSV / JSON), default name
           velto-history-2026-11-30.csv or velto-alerts-2026-11-30.csv
```

## Abstractions and Code Reuse

- `Package.swift` - remove `VeltoChecks`, add `.testTarget(name: "VeltoTests", dependencies: ["VeltoCore"])`
- `Tests/VeltoTests/` - port of `Checks/main.swift`, one file per area
  - `Support.swift` - shared fixtures (`now`, `prod`, `lab`, `snapshot()`, `ok()`, `failed()`, `listener()`, `bannerListener()`)
- `Sources/VeltoCore/Store.swift` - `stateURL`, `loadState()`, `save(_ state:)`
- `Sources/VeltoCore/Notify.swift` - `AppState` type, `Reminders.seed(_:now:keeping:)`
- `Sources/VeltoCore/Export.swift` - new: `Export.Format`, `Export.history(_:format:)`, `Export.alerts(_:format:now:)`, `Export.csvField`
- `Sources/VeltoApp/Monitor.swift` - load and save reminder state
- `Sources/VeltoCLI/main.swift` - `--format csv|json` on `history` and `alerts`, usage text
- `Sources/VeltoApp/MainWindow.swift` - `Export…` button on the Alerts page

Tests that use the file system keep setting `VELTO_HOME` to a temp directory, as `Checks/main.swift` does today. Because Swift Testing runs tests in parallel, any test that sets `VELTO_HOME` goes in a `@Suite(.serialized)` suite.

## Logging & Observability

No new logs. `velto doctor` gains one line under "Local state":

```
  ✓ state     ~/Library/Application Support/co.varell.velto/state.json · 2 reminders tracked
```

## Implementation

### Phase 1: Swift Testing migration and doc fixes

Dependencies: None

Port every check to Swift Testing with no loss of coverage, then remove the old harness.

**Tasks**:
- [x] `Package.swift`: replace the `VeltoChecks` executable target with `.testTarget(name: "VeltoTests", dependencies: ["VeltoCore"])`
- [x] `Tests/VeltoTests/Support.swift`: move fixtures and helpers (`now`, `prod`, `lab`, `snapshot`, `ok`, `failed`, `listener`, `bannerListener`) from `Checks/main.swift`
- [x] Port each `checkX()` function to a `@Suite` with `@Test` functions, converting `check(cond, msg)` to `#expect(cond, "msg")` and `try` paths to `#require` where a nil would crash later lines. Files:
  - `CoreTests.swift` - Severity, URLs, Parsing, Status, Format, Render
  - `StoreTests.swift` - Store, Pulse import, Context, Changes (serialized, uses `VELTO_HOME`)
  - `NotifyTests.swift` - Filters, Snooze, Notification rules, Paused
  - `HistoryTests.swift` - History (serialized)
  - `AlertingTests.swift` - Alertmanager, Queries, Loki
  - `ProbeTests.swift` - Probes, Ping and SSH (local listeners)
  - `IntegrationTests.swift` - Integrations, This Mac, Statuspage, Uptime, PagerDuty, Docker, CI
- [x] Delete `Checks/`
- [x] `docs/DEVELOPMENT.md`: replace `swift run VeltoChecks` with `swift test`, add "Needs Xcode: the Command Line Tools don't ship the Testing framework.", change the demo path to `VELTO_SNAPSHOTS=.build/velto-shots`
- [x] `docs/USAGE.md`: in "History and flapping", remove the double blank line and add a blank line before `## Pinned queries`

**Automated Verification**:
- [x] `swift build` succeeds
- [x] `swift test` passes
- [x] Number of `#expect`/`#require` calls is at least the number of `check(` calls in the deleted `Checks/main.swift` (compare with `git show HEAD:Checks/main.swift | grep -c 'check('`)
- [x] `grep -rn VeltoChecks --exclude-dir=.build --exclude-dir=agents .` finds nothing

### Phase 2: Persistent reminders

Dependencies: Phase 1

**Tasks**:
- [x] `Notify.swift`: add `public struct AppState: Codable, Sendable { var version = 1; var lastReminded: [String: Date] = [:] }`, decoding every field as optional
- [x] `Notify.swift`: change `Reminders.seed(_ sources:, now:)` to `seed(_ sources:, now:, keeping saved: [String: Date])`. Keys in `saved` for alerts still in the snapshot keep their date; others get `now`
- [x] `Store.swift`: add `stateURL` (`state.json`), `loadState() -> AppState` (missing or corrupt file returns an empty state), `save(_ state: AppState)` via `writeData` (atomic, 0600)
- [x] `Monitor.swift:64`: seed with `Store.loadState().lastReminded`
- [x] `Monitor.swift` round: after `Reminders.due`, save state when `lastReminded` differs from the last saved value
- [x] `VeltoCLI/main.swift` `doctor()`: add the `state` row under "Local state"
- [x] `docs/USAGE.md:133`: replace "Counting restarts when Velto launches." with "Reminder timing survives a restart; a reminder that came due while Velto was closed arrives on the first check."
- [x] `NotifyTests.swift`: tests for `seed(keeping:)` (kept, filled, dropped), `AppState` round trip through `Store`, corrupt `state.json` loads empty

**Automated Verification**:
- [x] `swift test` passes, including the new reminder tests
- [x] Test: saved key from 09:00, relaunch at 09:30 with 60 min interval -> not due at 09:59, due at 10:00

### Phase 3: Export

Dependencies: Phase 1

**Tasks**:
- [x] `Sources/VeltoCore/Export.swift`: `enum Format: String { case csv, json }`
- [x] `Export.history(_ events: [HistoryEvent], format:) -> String`: CSV header `at,source,kind,alert,target`; JSON is the existing `Store.encoder` array
- [x] `Export.alerts(_ snapshot: Snapshot?, format:, now:) -> String`: firing, non-snoozed alerts of active sources; CSV header `source,alert,severity,target,summary,since` where `since` is `activeAt ?? firstSeen`; JSON is an array of `{source, alert...}` objects
- [x] `Export.csvField(_:)`: RFC 4180 quoting; dates as ISO 8601 UTC
- [x] `VeltoCLI/main.swift` `history`: `--format csv|json` (default stays the rendered table); `--json` stays as an alias of `--format json`
- [x] `VeltoCLI/main.swift` `alerts`: `--format csv` uses `Export.alerts`; `--json` and `--format json` keep printing `Render.json` so existing scripts don't break
- [x] `VeltoCLI/main.swift` usage text: document `--format` on both commands
- [x] `MainWindow.swift` Alerts page: `Export…` button at the right of the header row. It exports `history.filter(matchesSearch)` on the History tab, or the filtered firing list on the Firing tab, through an `NSSavePanel` with a CSV/JSON format popup (accessory view) and a default name `velto-history-YYYY-MM-DD.csv` / `velto-alerts-YYYY-MM-DD.csv`. Disabled when the list is empty
- [x] `docs/USAGE.md`: new "Export" section covering the CLI flags, the button and the CSV columns
- [x] `ExportTests.swift`: CSV quoting (comma, quote, newline), header order, empty input prints only the header, JSON round trip, snoozed alerts excluded

**Automated Verification**:
- [x] `swift test` passes, including `ExportTests`
- [x] `swift build` succeeds
- [x] `VELTO_HOME=<fixture dir> swift run velto history --since 7d --format csv` prints the header plus one line per fixture event (fixture written by a test helper or a heredoc in the verification step)

**Manual Verification**:
- [ ] In the app, Alerts → History → 7 days → Export… → CSV saves a file that opens in Numbers with one row per visible event
- [ ] Typing a search term, then exporting, exports only the matching rows
- [ ] Export… on an empty list is disabled

## Implementation Notes

- Phase 1: the 12 `check(false, …)` calls became `Issue.record(…)`, so the count is 417 `#expect`/`#require` + 12 `Issue.record` = 429 against 428 old `check(` calls. Each old `checkX()` is one `@Test`; Swift Testing still reports every failing expectation inside it. Count checks that guard later `[0]` indexing are `#require`.
- Phase 1: suites that use `VELTO_HOME` nest in one `@Suite(.serialized) enum VeltoHome` (Support.swift), because two separate serialized suites can still run in parallel with each other. `VeltoHome.withTemporaryHome` sets and clears the variable.
- Phase 1: the `VELTO_NET` live checks are a test enabled only when `VELTO_NET` is set.
- Phase 2: `Monitor` compares against what was loaded from `state.json`, so the seeded map is written on the first round even when no reminder fires.
- Phase 3: `Export.alerts` takes optional `source:` and `filter:`; `velto alerts --format csv` honors `--source`, `--severity` and `--env`. `Export.alertRows` is shared by the CLI and the app. JSON alert objects are `Export.AlertRow` (source, id, alert, severity, target, summary, since, url, labels).
- Phase 3: the Firing tab shows snoozed alerts dimmed, but Export leaves them out to match the CSV's "firing" meaning and the CLI.

## References

- `docs/agents/plans/2026-11-23-connectors-and-local-sources.md`
- `docs/agents/plans/2026-11-17-alert-intelligence-and-signals.md`
- Swift Testing: https://developer.apple.com/documentation/testing
- RFC 4180 (CSV): https://www.rfc-editor.org/rfc/rfc4180
