---
date: 2026-11-30T12:42:37+00:00
git_commit: 8cff6085bb6924d955e8a945e28591c0b18358d4
branch: main
topic: "AI plan usage (Claude, ChatGPT), usage bars and a Linory-style menu"
tags: [plan, integrations, menu, checks, cli, claude-code, codex]
status: ready
---

# PLAN: AI plan usage and a Linory-style menu

Show Claude Pro/Max and ChatGPT Plus/Pro plan limits as Velto sources, draw usage bars for share-like checks, and restyle the menu after Linory's glass panel. Research: `docs/agents/research/2026-11-30-ai-subscription-usage.md`.

## Acceptance Criteria

- The menu opens as a borderless glass panel under the menu bar icon: no arrow, 22 pt corners, Liquid Glass on macOS 26 and the popover material before it, its own shadow, a fade plus scale-in from 0.96. It closes on Esc, an outside click, losing focus, or a second click on the icon. The drill-down (root → all alerts / source page) is unchanged.
- Menu rows have an SF Symbol where they are actions, a hover highlight that fades in (12 pt corners), and a press scale of 0.98. Source rows keep their status dot.
- The footer is labeled rows: Check Now ⌘R, Notifications (submenu: pause, snooze all firing, notification settings), Open Velto ⌘O, Settings… ⌘,, Quit Velto ⌘Q. Add Source… (⌘N still works) and Open Dashboard move to the header row's context menu.
- A check with a gauge value shows a bar under its name. This Mac's CPU, disk free and battery have gauges, as do all plan windows. Pinned queries, probes and target counts stay text.
- **ChatGPT plan** (Local group) reads the newest Codex `rollout-*.jsonl` under `~/.codex/sessions` that holds a non-null `rate_limits`, and shows one check per window: "5-hour" (300 min), "Weekly" (10080 min), otherwise "N-hour"/"N-day". It is suggested when `~/.codex/sessions` exists.
- **Claude plan** (Local group) reads `claude-usage.json` in Velto's folder. It is suggested when `~/.claude` exists.
- `velto statusline [--then '<command>']` reads Claude Code's status line JSON from stdin, saves `rate_limits` to `claude-usage.json`, then pipes the same JSON to the wrapped command with a 2 s timeout and prints its output. Without `--then`, or when the wrapped command fails, times out or prints nothing, it prints `Claude 5h 68% · wk 21%`.
- The Claude plan editor has **Connect** and **Disconnect**. Only a click edits `~/.claude/settings.json`, and only its `statusLine` key. Disconnect restores the original `statusLine` exactly, or removes the key if there was none. It refuses when the value was changed since Velto wrote it. A Velto path in the file that no longer matches the running app shows **Reconnect**.
- Stale plan data keeps its value and state while the window is open, with "updated … ago". After `resets_at` passes, the window shows 0 % as ok with "reset · no newer data". No data at all is `unknown` with a hint ("Connect the status line, then use Claude Code once" / "Run Codex once").
- Each plan source has one warn/crit setting for all windows, default warn 90 and crit 98. Breaches count toward firing like other checks.
- Parsers, stale/reset rules, gauge values, status line wrapping and settings.json connect/disconnect have Swift Testing tests. `docs/USAGE.md`, the CLI help and the README menu screenshots are updated.

## Technical Key Decisions and Tradeoffs

1. **Two kinds: `claudePlan` and `chatGPTPlan`.**
   - Why: each has its own setup, suggestion and error; one broken provider must not mark the other failing.
   - Impact: two `SourceKind` cases appended at the end (`chatGPTPlan`, then `claudePlan`), sharing one `PlanUsage` model and rule set.
2. **Bars in menu check rows, no Usage pane.**
   - Why: one click away, and keeps the "no dashboards" promise.
   - Impact: `Check` gains optional `gauge` (0–1), `resetsAt` and `observedAt`; old snapshots decode unchanged (synthesized `Codable` treats optionals as absent).
3. **Claude data via a status line wrapper, connected by button only.**
   - Why: keeps `burn statusline` (or any existing command) working; the official status line JSON is the server's real quota. The undocumented OAuth endpoint is ruled out (terms and reliability).
   - Impact: new `velto statusline` CLI command plus a settings.json editor with a backup file. The CLI stays network- and Keychain-free.
4. **settings.json is rewritten with `JSONSerialization`.**
   - Why: a text patch of one JSON value is fragile.
   - Impact: every key and value is preserved, but key order and whitespace may change. Before the first write Velto copies the whole original file to `claude-settings.backup.json` in its folder. Disconnect restores only `statusLine`, because other keys may have changed since.
5. **Stale data is shown, not hidden.**
   - Why: a fresh window starts empty, and a value inside an open window is still the best known.
   - Impact: the risk that claude.ai or chatgpt.com use since the last update is invisible is accepted; the "updated … ago" line is the guard.
6. **Plan breaches count as firing, default warn 90 / crit 98.**
   - Why: same as This Mac; high defaults keep the icon calm in normal heavy weeks.
   - Impact: `Source.planLimit: MetricSetting`, decoded with a default.
7. **Linory's panel, rows and footer; Velto keeps its drill-down.**
   - Why: Velto's alert lists have no fixed height, so expanding in place would jump or nest scroll areas.
   - Impact: a custom `MenuWindow` replaces `NSPopover`. Esc, outside click, focus loss and Spaces behavior are rebuilt with event monitors, as in Linory.

## Current State

```
Claude Code ──stdin JSON──▶ burn statusline           (Velto sees nothing)
~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl           (Velto reads nothing)

AppDelegate ── NSPopover(MenuView) ── arrow, system material, transient
MenuView: header (VeltoMark, "3 firing") · source rows · footer [⚙] [🔔] … [↻] [⋯]
  SourcePage → CheckRow: "CPU ........ 18 %  ✓"     (text only, MenuView.swift:702-730)
ThisMac.fetch → Check(value, display, state)        (ThisMac.swift:19-41)
velto CLI: reads snapshot.json only                  (Sources/VeltoCLI/main.swift)
```

Verified on this Mac (2026-11-30): codex-cli 0.172.0 writes uncompressed rollout files (~600 KB each) whose `token_count` events carry `rate_limits.primary/secondary` with `used_percent` (float), `window_minutes` (int), `resets_at` (int, epoch s), plus `plan_type: "plus"`. Each line has a top-level ISO `timestamp` with fractional seconds. `~/.claude/settings.json` has `statusLine: {type: command, command: "/Users/…/.cargo/bin/burn statusline"}`.

## Desired End State

```
Claude Code ──stdin JSON──▶ velto statusline --then '<previous command>'
                              ├ writes  ~/Library/Application Support/co.varell.velto/claude-usage.json
                              └ pipes JSON ▶ previous command (2 s) ▶ stdout  (fallback: own line)

Monitor ─▶ ClaudePlan.fetch   reads claude-usage.json        ─┐
        ─▶ ChatGPTPlan.fetch  reads newest Codex rollout     ─┴▶ PlanUsage.checks(settings, now)
                                                                  ▶ Check(gauge, resetsAt, observedAt)
AppDelegate ── MenuWindow (borderless glass panel) ── MenuView
```

Menu, root:

```
╭──────────────────────────────────╮
│ ⟋⟋ velto                      > │
│    ● 1 firing                    │
│──────────────────────────────────│
│ ● Production               2  > │
│ ● Claude plan              1  > │
│ ● ChatGPT plan                > │
│──────────────────────────────────│
│ ↻  Check Now               ⌘R  │
│ 🔔 Notifications              > │
│ ▢  Open Velto              ⌘O  │
│ ⚙  Settings…               ⌘,  │
│ ⏻  Quit Velto              ⌘Q  │
╰──────────────────────────────────╯
```

Menu, Claude plan source page:

```
╭──────────────────────────────────╮
│ <  Claude plan                   │
│    Claude plan · checked 4s ago  │
│                                  │
│ 5-hour                  68 %  ✓ │
│ ███████████████░░░░░░░           │
│ updated 3 min ago · resets 14:20 │
│ Weekly                  92 %  ! │
│ ████████████████████░░           │
│ updated 3 min ago · resets Thu 09:00 │
╰──────────────────────────────────╯
```

Claude plan editor section:

```
┌ Status line ─────────────────────────────────────────────────────┐
│ Not connected · Claude Code sends plan usage to its status line  │
│ Current command: /Users/…/.cargo/bin/burn statusline             │
│                                              [ Connect ]          │
└──────────────────────────────────────────────────────────────────┘
┌ Limits ──────────────────────────────────────────────────────────┐
│ Each window        Bad above, in %   warn [ 90 ] crit [ 98 ] (●) │
└──────────────────────────────────────────────────────────────────┘
connected:  Connected · runs "burn statusline" after Velto · last update 2 min ago  [ Disconnect ]
stale path: Velto moved · the status line points to an old copy                     [ Reconnect ]
dev build:  Install Velto.app to connect (no bundled CLI)                           [ Connect ] disabled
```

## Abstractions and Code Reuse

- `Sources/VeltoCore`
  - `Check.swift` - `Check` gains `gauge: Double?`, `resetsAt: Date?`, `observedAt: Date?` (init params default nil).
  - `Model.swift` - `SourceKind` appends `chatGPTPlan` (Phase 3), then `claudePlan` (Phase 4), labels "ChatGPT plan", "Claude plan"; `Source.planLimit: MetricSetting` (default `PlanUsage.defaultLimit` = warn 90, crit 98), decoded with `decodeIfPresent`.
  - `Status.swift` - `Format.resets(_:now:)`: "resets in 1 h 42 m" under 24 h, else "resets Thu 09:00".
  - `Store.swift` - `claudeUsageURL`, `claudeStatusLineURL` (what Velto wrote plus the original `statusLine`), `claudeSettingsBackupURL`; `writeData` reused.
  - `Shell.swift` - `execute` gains an optional `input: Data?` written to stdin (default stays `nullDevice`).
  - `Integrations/PlanUsage.swift` - new: `PlanWindow`, `PlanUsage`, `checks(settings:now:)`, window labels, `statusText` for the CLI line.
  - `Integrations/ChatGPTPlan.swift` - new `Integration`; `CodexLog.latest(in:)` and `CodexLog.parse(line:)`.
  - `Integrations/ClaudePlan.swift` - new `Integration`; reads `claude-usage.json`.
  - `Integrations/ClaudeStatusLine.swift` - new: `parse(stdin:)`, `ClaudeSettings.connect/disconnect/state` pure functions, `shellQuote`.
  - `Integrations/ThisMac.swift` - `cpuCheck`, `diskCheck`, `batteryCheck` set `gauge`.
  - `Integrations/Integration.swift` - switch arms for the two kinds.
- `Sources/VeltoCLI/main.swift` - `statusline` command and help text.
- `Sources/VeltoApp`
  - `MenuWindow.swift` - new: borderless panel, open/close, monitors, animation (adapted from Linory's `MenuWindow`).
  - `Theme.swift` - `PanelBackground` (glassEffect on macOS 26, `NSVisualEffectView .popover` before), `PanelShadow`, `PressableStyle`.
  - `AppDelegate.swift` - `NSPopover` replaced by `MenuWindow`; `popoverDidClose` logic moves to the window's close callback.
  - `MenuView.swift` - `MenuRow`, restyled `HoverRow`, labeled footer, header context menu, `CheckRow` with bar and detail line.
  - `SourceEditor.swift` - plan editor sections (status line + limits) reusing `GlassSection`, `GlassRow`, `MetricRow`.
  - `Snapshots.swift` - panel look in renders, a plan source in the `checks` case.

Shared plan rule (both kinds):

```swift
public struct PlanWindow: Codable, Equatable, Sendable {
    public var id: String          // "five_hour", "primary"
    public var minutes: Int?       // 300, 10080
    public var usedPercent: Double
    public var resetsAt: Date?
    public var label: String       // "5-hour", "Weekly", "3-hour", "Seven day opus"
}
public struct PlanUsage: Codable, Equatable, Sendable {
    public var windows: [PlanWindow]
    public var observedAt: Date
    public var plan: String?       // Codex plan_type
    // resetsAt <= now  -> 0 %, .ok, message "reset · no newer data", gauge 0
    // otherwise        -> settings.state(usedPercent, badWhen: .above), gauge usedPercent / 100
    public func checks(settings: MetricSetting, idPrefix: String, now: Date) -> [Check]
}
```

## Logging & Observability

There are no new logs. Fetch failures surface as the source's error or as unknown checks with a message, as before. `velto doctor` gains one line under Sources for a Claude plan source:

```
  ✓ Claude plan · Claude plan · ok 2m ago
      status line connected · last update 3m ago
  ! Claude plan · Claude plan · ok 2m ago
      status line not connected · connect it in the source editor
```

## Implementation

### Phase 1: Linory-style menu

Dependencies: None

Replace the popover with a glass panel, restyle rows and the footer, and keep every route, shortcut and notification jump working.

**Tasks**:
- [x] `Theme.swift`: add `PanelBackground(cornerRadius:)` (`glassEffect(.regular, in:)` under `#if compiler(>=6.2)` + `#available(macOS 26, *)`, else `NSVisualEffectView` with `.popover`, `.behindWindow`), `PanelShadow` (outside-only shadow, opacity 0.32, radius 14, y 8) and `PressableStyle(scale:)` with a short ease-out.
- [x] New `MenuWindow.swift`: a `MenuPanelWindow` (`NSPanel`, borderless + nonactivating, clear, `hasShadow = false`, `.popUpMenu` level, `canJoinAllSpaces`, `fullScreenAuxiliary`, `transient`, `canBecomeKey`). `open(below:)` sizes the window once to the full visible height under the icon plus the shadow inset, so the glass grows inside it without the window resizing. The glass is top-aligned, 6 pt under the icon, centered on it and clamped 8 pt inside the screen. It fades in over 0.2 s and out over 0.12 s on `(0.23, 1, 0.32, 1)`. A global outside-click monitor, a local Esc monitor and a local click monitor close it, ignoring windows whose class name contains `StatusBar` or `Menu` so the Notifications submenu works. `windowDidResignKey` also closes it, and a 0.25 s guard stops a second icon click from reopening it.
- [x] `MenuView.swift`: wrap the content in `PanelBackground(cornerRadius: 22)` + `PanelShadow`, 10 pt inner padding, and a scale-in from 0.96 anchored at the top (skipped with Reduce Motion). Keep `MenuView.width` at 320.
- [x] `MenuView.swift`: restyle `HoverRow` with 12 pt continuous corners, a hover fade (0.08 s in, 0.2 s out) and `PressableStyle(scale: 0.98)`. Add `MenuRow(symbol:title:shortcut:action:accessory:)` for action rows.
- [x] `MenuView.swift`: replace the footer `HStack` with `MenuRow`s: Check Now ⌘R (a spinner as the accessory while refreshing, disabled with no sources); Notifications as a `Menu` whose label is a row with a chevron and the same items as today's bell menu (the bell.slash symbol in iris while paused); Open Velto ⌘O; Settings… ⌘,; Quit Velto ⌘Q.
- [x] `MenuView.swift`: add Add Source… and Open Dashboard (when `dashboardURL` exists) to the header row's `.contextMenu`. Keep ⌘N as a hidden `Button` with `.keyboardShortcut("n")`.
- [x] `AppDelegate.swift`: replace `popover` with `MenuWindow`. `showPopover(on:)` becomes `showMenu(on:)`: route first, then open if closed, highlight the button and activate. The close callback unhighlights and does `router.go(.root, animated: false)`. All `popover.performClose` calls become `menuWindow.close()`. Drop `NSPopoverDelegate`.
- [x] `Snapshots.swift`: render with 22 pt corners and the panel padding. Keep the window-color stand-in, because the glass can't render offscreen.
- [x] Regenerate `Branding/README/menu-*.png` with `VELTO_SNAPSHOTS` and copy the ones the README uses.
- [x] `docs/USAGE.md`: update the "Shortcuts and quick actions" section for the footer rows and the header context menu.

**Automated Verification**:
- [x] `swift build` succeeds.
- [x] `swift test` passes.
- [x] `VELTO_SNAPSHOTS=.build/velto-shots swift run VeltoApp` exits 0 and writes `menu-firing-dark.png` and `menu-firing-source-dark.png`.

**Manual Verification**:
- [ ] Clicking the icon opens the panel with no arrow under the icon. Esc, an outside click, switching apps and a second icon click all close it.
- [ ] ⌘R, ⌘,, ⌘O, ⌘Q, ⌘N and ← (back from a source page) work while the panel is open.
- [ ] The Notifications submenu opens and its items work without closing the panel early.
- [ ] Clicking a notification opens the panel on that source's page.
- [ ] Rows highlight on hover in light and dark mode, and macOS 26 shows Liquid Glass.
- [ ] With the panel open, clicking a window in the empty area below the glass reaches that window, and the panel closes.

### Phase 2: Usage bars

Dependencies: Phase 1 (`CheckRow` is restyled once)

Add gauge and time fields to `Check`, draw bars, and give This Mac's share checks gauges.

**Tasks**:
- [x] `Check.swift`: add `gauge: Double?` (clamped 0–1 by the producer), `resetsAt: Date?` and `observedAt: Date?` to `Check` and its init (defaults nil).
- [x] `Status.swift`: add `Format.resets(_ date: Date, now: Date, calendar:)`, which returns "resets in 1 h 42 m" when less than 24 h away and "resets Thu 09:00" otherwise.
- [x] `ThisMac.swift`: `cpuCheck` sets `gauge = percent / 100`, `diskCheck` sets free share / 100, and `batteryCheck` sets charge / 100.
- [x] `MenuView.swift` `CheckRow`: when `gauge` is set, show a 4 pt capsule bar under the name row, full width, filled to `gauge`. The fill is `Theme.iris` for ok, warning for warn, critical for crit and neutral for unknown. When `observedAt` or `resetsAt` is set, show a secondary 11 pt line: "updated 3 min ago · resets 14:20", or the check's `message` when present ("reset · no newer data"). The accessibility label gains "68 percent used, resets 14:20".
- [x] `Snapshots.swift`: give the `checks` case's This Mac checks gauges.
- [x] Tests (`IntegrationTests.swift`): CPU 18 % → gauge 0.18; disk 41 % free → 0.41; battery 82 % → 0.82; a `Check` JSON without the new keys decodes with nil fields. `CoreTests.swift`: `Format.resets` gives "resets in 1 h 42 m" at 102 min and "resets Thu 09:00" past 24 h (fixed calendar and time zone).

**Automated Verification**:
- [x] `swift test` passes, including the new gauge, decoding and `Format.resets` tests.
- [x] `swift build` succeeds.

**Manual Verification**:
- [ ] A This Mac source page shows bars for CPU, disk free and battery. Memory pressure and thermal state stay text.

### Phase 3: ChatGPT plan

Dependencies: Phase 2

Add the shared plan model and rules, and the Codex-backed source.

**Tasks**:
- [x] `Model.swift`: append `chatGPTPlan` to `SourceKind` with the label "ChatGPT plan"; add `Source.planLimit: MetricSetting` to the init, decoder and defaults.
- [x] New `Integrations/PlanUsage.swift`: `PlanWindow`, `PlanUsage`, `PlanUsage.defaultLimit = MetricSetting(true, warn: 90, crit: 98)`. `label(minutes:key:)` returns 300 → "5-hour", 10080 → "Weekly", other whole days → "N-day", other whole hours → "N-hour", otherwise the key humanized. `checks(settings:idPrefix:now:)` applies the reset and threshold rules above, with check ids `"<prefix>.<window id>"` and display `"68 %"`. With `settings.enabled == false`, every window is ok and only displayed.
- [x] New `Integrations/ChatGPTPlan.swift`: `CodexLog.parse(line:)` decodes an `event_msg` with `payload.type == "token_count"` and non-null `payload.rate_limits` into `PlanUsage`. It keeps `primary` and `secondary` (skipping any that are null), uses the line's `timestamp` as `observedAt` (ISO 8601 with fractional seconds), and takes `plan` from `plan_type`. `CodexLog.latest(in directory: URL)` lists `rollout-*.jsonl` files recursively, sorts them by modification date (newest first), and reads the last 2 MB of up to 10 files, taking the last parsable line. The `Integration` has group `.local`, `needsURL` false, `checksOnly` true, no auth, `isComplete` always true, and the suggestion "ChatGPT plan" when `~/.codex/sessions` exists. `fetch` returns `PlanUsage.checks`. With no data it returns one unknown check, "No usage yet", with the message "Run Codex once". A missing folder throws `FetchError.notInstalled("Codex not found · install the Codex CLI")`.
- [x] `Integration.swift`: switch arm `.chatGPTPlan: ChatGPTPlan()`.
- [x] `SourceEditor.swift`: a "Limits" `GlassSection` for plan kinds (written against a `SourceKind.isPlan` helper so Phase 4 reuses it) with `MetricRow(label: "Each window", detail: "Bad above, in %", setting: $source.planLimit)`, and a ChatGPT footer: "Reads Codex's local session logs. Updates while Codex runs; chatgpt.com usage shows up after the next Codex session."
- [x] Tests (`IntegrationTests.swift`, fixtures in-line): parse a real-shaped `token_count` line; skip `rate_limits: null` and other event types; `latest` picks the newest file by modification date and falls back to an older file when the newest has no limits; labels for 300, 10080, 1440 and 180; `checks` at 68 % → ok, 92 % → warn, 99 % → crit; `resetsAt` in the past → 0 %, ok, "reset · no newer data", gauge 0; disabled limit → ok at 99 %.
- [x] `docs/USAGE.md`: new "AI plans" section covering ChatGPT plan (what it reads, how fresh it is, thresholds, the claude.ai/chatgpt.com blind spot).

**Automated Verification**:
- [x] `swift test` passes, including the Codex parser and plan rule tests.
- [x] `swift build` succeeds.

**Manual Verification**:
- [ ] Add Source → Suggested lists "ChatGPT plan". Its page shows 5-hour and Weekly bars that match `/status` in Codex.

### Phase 4: Claude plan

Dependencies: Phase 3

Add the status line wrapper, the Claude-backed source, and Connect/Disconnect.

**Tasks**:
- [x] `Store.swift`: `claudeUsageURL` (`claude-usage.json`), `claudeStatusLineURL` (`claude-statusline.json`: `{original: <statusLine JSON or null>, written: <statusLine JSON>}`) and `claudeSettingsBackupURL` (`claude-settings.backup.json`).
- [x] `Shell.swift`: `execute(_:loginShell:timeout:input:)` writes `input` to stdin when given.
- [x] New `Integrations/ClaudeStatusLine.swift`, `parse(stdin: Data, now:) -> PlanUsage?`: reads every object under `rate_limits` that has `used_percentage`, maps `five_hour` → 300 min and `seven_day` → 10080 min, labels the rest by key, and returns nil when `rate_limits` is missing or empty. `fallbackLine(_ usage: PlanUsage?) -> String` returns "Claude 5h 68% · wk 21%", or "Claude" with no data.
- [x] `ClaudeStatusLine.swift`, `ClaudeSettings` pure functions on `[String: Any]`:
  - `state(settings:record:veltoPath:)` → `.notConnected(command: String?)`, `.connected(wrapped: String?)`, `.stalePath`, or `.changedByHand`.
  - `connect(settings:veltoPath:)` → new settings plus a record. It keeps the original object's other keys (`padding`, `refreshInterval`) and sets `type: command` with `command: '<veltoPath>' statusline --then '<original command>'`; with no original command it drops `--then`.
  - `disconnect(settings:record:)` restores `original`, or removes the key when it was null, and throws when the current `statusLine` differs from `record.written`.
  - `shellQuote(_:)` single-quotes with `'\''` escaping.
- [x] `ClaudeStatusLine.swift`: `run(stdin: Data, then: String?, usageURL: URL, timeout: TimeInterval = 2) async -> String`. When `parse` returns usage that differs from the saved file, it writes `usageURL` atomically with mode 0600 (`Store.writeData`). With `then`, it runs `/bin/sh -c <command>` through `Shell.execute(input:)` with the same stdin and the timeout, and returns its stdout. With no `then`, a nonzero exit, a timeout or empty output, it returns `fallbackLine`. Living in VeltoCore keeps it testable, since the test target doesn't build the CLI.
- [x] `Sources/VeltoCLI/main.swift`: `statusline [--then CMD]` reads all of stdin, prints `ClaudeStatusLine.run(...)` and always exits 0. Make the top-level `let snapshot = Store.loadSnapshot()` lazy (or move it into the commands that use it) so `statusline` never reads the snapshot. Add it to the help text.
- [x] `Model.swift`: append `claudePlan` to `SourceKind` with the label "Claude plan"; `isPlan` covers it.
- [x] New `Integrations/ClaudePlan.swift`: group `.local`, `needsURL` false, `checksOnly` true, no auth, and the suggestion "Claude plan" when `~/.claude` exists. `fetch` decodes `claudeUsageURL` into `PlanUsage` and returns `checks(settings: planLimit, idPrefix: "claude")`. With no file it returns one unknown check, "No usage yet", with the message "Connect the status line, then use Claude Code once". Add the `.claudePlan: ClaudePlan()` arm in `Integration.swift`.
- [x] `SourceEditor.swift`: a "Status line" `GlassSection` for `.claudePlan`. It shows the state from `ClaudeSettings.state` (with the current command, or the wrapped command plus "last update … ago" from the usage file's `observedAt`) and offers Connect, Disconnect or Reconnect. Connect is disabled with "Install Velto.app to connect" when `Bundle.main.bundleURL/Contents/Helpers/velto` is missing. A Connect action backs up `~/.claude/settings.json` to `claudeSettingsBackupURL` (first time only), writes it with `JSONSerialization` (`.prettyPrinted`, `.withoutEscapingSlashes`), and saves the record. Errors show inline (unreadable or invalid JSON: "settings.json isn't valid JSON · Velto won't change it"). Footer: "Changes only statusLine in ~/.claude/settings.json. Disconnect puts your previous command back."
- [x] `main.swift` `doctor`: for `.claudePlan` sources, print the status line state and the age of the last update.
- [x] Tests (`IntegrationTests.swift` or a new `ClaudePlanTests.swift`):
  - `parse` with both windows, with only `five_hour`, without `rate_limits`, and with an extra unknown window.
  - `fallbackLine` with and without data.
  - `shellQuote` with spaces and `'`.
  - `connect` with a `burn statusline` original keeps `padding`, wraps the quoted command, and leaves other keys untouched.
  - `connect` with no `statusLine` writes Velto alone, and `disconnect` then removes the key.
  - `disconnect` restores the original exactly, and throws `changedByHand` after a manual edit.
  - `state` reports `.stalePath` when the quoted path differs from `veltoPath`.
  - `run` with `then: "cat"` and a temp `usageURL` returns the input and writes the file; `then: "sleep 5"` returns the fallback within about 3 s; `then: "exit 1"` returns the fallback; an unchanged usage leaves the file's modification date alone.
- [x] `docs/USAGE.md`: a Claude plan subsection under "AI plans" (Connect, what changes in settings.json, Disconnect, the backup file, freshness, that claude.ai usage shows after the next Claude Code response), plus `velto statusline` in "Command line".

**Automated Verification**:
- [x] `swift test` passes, including parse, connect/disconnect, quoting and `run` tests.
- [x] `swift build` succeeds.
- [x] `bash build-app.sh` succeeds and `~/Applications/Velto.app/Contents/Helpers/velto statusline < fixture.json` prints the fallback line and writes `claude-usage.json`.

**Manual Verification**:
- [ ] Connect in the Claude plan editor changes only `statusLine` in `~/.claude/settings.json`, and Claude Code still shows the `burn statusline` output.
- [ ] After one Claude Code response, the Claude plan page shows 5-hour and Weekly bars that match `/usage`.
- [ ] Disconnect puts back `"/Users/…/.cargo/bin/burn statusline"` exactly.

## Implementation Notes

- 2026-11-30: The user approved the plan during planning ("create plan and autoapprove").
- 2026-11-30 (implementation): The Notifications row opens an `NSMenu` beside the row instead of a SwiftUI `Menu`, because SwiftUI's `Menu` ignores a custom row label on macOS.
- 2026-11-30: `CheckRow` shows an unknown check's message inline (not only as a tooltip), so "Run Codex once" is visible. This also shows pinned query errors inline.
- 2026-11-30: `velto statusline` rewrites `claude-usage.json` when the numbers change or the saved copy is over 60 s old, so "updated … ago" stays honest. A window Claude Code stops sending keeps its last value (the reset rule turns it to 0 %).
- 2026-11-30: `statusline` is handled before the CLI reads the snapshot, instead of making the snapshot lazy. `Shell.execute` stops waiting 1 s after a timeout kill, so a wrapped pipeline that leaves children behind can't hang the status line.
- 2026-11-30: `settings.json` is written with `.sortedKeys` and through symlinks (dotfile setups). Plan tests live in `Tests/VeltoTests/PlanTests.swift`.
- 2026-11-30: The bundled-CLI check ran with `VELTO_HOME` set to a scratch folder so the fixture didn't overwrite real usage data.

## References

- Research: `docs/agents/research/2026-11-30-ai-subscription-usage.md`
- Linory menu: `~/Documents/Dev/Home/Linory/Sources/Linory/MenuWindow.swift`, `MenuPanel.swift`, `Brand.swift` (`SystemPanelBackground`, `PanelShadow`, `PressableStyle`)
- Claude Code status line: https://code.claude.com/docs/en/statusline
- Codex rate limit fields: https://github.com/openai/codex/issues/14728
- Product promise ("no dashboards"): `docs/agents/plans/2026-11-17-alert-intelligence-and-signals.md:14`
