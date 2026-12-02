---
date: 2026-12-02T08:14:44.376885+00:00
git_commit: 0dd8033d1e1c48978eab0bed1f422e72f8ae6dfb
branch: main
topic: "Resolve open GitHub issues (117 of 119)"
tags: [plan, velto, issues, security, status, packaging]
status: ready
---

# PLAN: Resolve open GitHub issues

Closes every open issue except #1 (Pulse feature parity) and #35 (Grafana data-source alerts), which get their own plans. One commit per phase, no AI attribution in commits or PRs. Every issue below was fetched with `gh issue view` and re-read against the code at HEAD `0dd8033` (line numbers in the issues refer to `9edb183` and have moved). Result: 116 reproduce at HEAD, #27 is already fixed, none is invalid. Each task names the file, the symbol, the change and the test. Issues that share code with #22/#23 were moved into Phase 3 (#114, #33, #95); #110 and #42 were moved into Phase 1 because they share the add-source and write paths with #48, #94 and #4.

## Acceptance Criteria

- Each issue is closed by a fix plus a regression test, or by a verifiable docs/packaging change; #27 is closed with a note.
- `swift build` and `swift test` pass after every phase.
- No crash (#45, #46, #8) or data-loss (#4, #5, #6, #55, #42) paths remain.
- Every surface (menu bar, CLI, xbar, status line, main window) agrees on firing counts, including breached checks and unchecked or unknown checks.
- No secret is sent to a host it was not configured for (#2, #49, #93, #112) and none is left behind (#56, #117).
- Server-provided strings are sanitised for terminal, CSV and xbar output; URL schemes are checked.

## Technical Key Decisions and Tradeoffs

1. **Control channel auth (#2):** replace the `DistributedNotificationCenter` transport with a Unix domain socket `control.sock` in `Store.directory` (mode 0600, `getpeereid` check) plus a 0600 token file.
   - Why: a token file alone does not help while requests and replies are still broadcast to every observer in the session; the transport has to be point to point. XPC is stronger but needs a Mach service and code-signing pinning that ad-hoc builds cannot use.
   - Impact: CLI and app must ship together. `Client.swift` `send` and `RemoteControl.start` change; `Control.Request`/`Control.Command` stay.
2. **Refactor before patching (#22, #23, #21):** shared `SourceState`, `Source.validate()` and a testable check-round reducer in Phase 3.
   - Why: later fixes land on one layer, avoiding rework. Moved in with them: #114 (unknown state), #33 (per-source line), #95 (editor type switch).
   - Impact: Phases 4+ depend on Phase 3.
3. **Keychain cleanup (#117, #13):** cask `zap` script, Settings "Remove all data", delete the secret when the method becomes None or Token command.
   - Why: a cask cannot trash Keychain items itself. `security delete-generic-password -s <service>` removes one item per call and exits 44 when nothing matches, so the script loops. Velto uses two services, `co.varell.velto` (`Secrets.swift`) and `co.varell.velto.webhook` (`WebhookKeychain.swift`).
   - Why zap and not uninstall: `uninstall` directives also run on `brew upgrade` and `reinstall` (Homebrew skips only `:signal`), so a Keychain wipe or `claude disconnect` there would hit every upgrade. `zap` runs only on `brew uninstall --zap`. Homebrew dispatches `script` before `trash` and before the app artifact is removed, so the bundled CLI still exists and the `claude-statusline.json` record is not yet trashed.
   - Verified: `uninstall`/`zap` accept `script: { executable:, args:, must_succeed: }` (`Library/Homebrew/cask/artifact/abstract_uninstall.rb`, `read_script_arguments` permits `:args :input :executable :must_succeed :sudo :print_stdout :print_stderr`); the executable must be a path or on PATH, so the stanza runs `/bin/sh -c`. The file passes `ruby -c`, the extracted script passes `sh -n`, and `security` exits 44 on no match. `brew style --cask` could not run in this environment, so run it and `brew audit --cask --new` when editing.
   - Exact stanza for `Casks/velto.rb` (replaces the current `zap`; `uninstall quit:` stays):
```ruby
  zap script: {
        executable:   "/bin/sh",
        args:         [
          "-c",
          <<~'SH',
            "$1" claude disconnect >/dev/null 2>&1
            for service in co.varell.velto co.varell.velto.webhook; do
              while /usr/bin/security delete-generic-password -s "$service" >/dev/null 2>&1; do :; done
            done
          SH
          "velto-zap",
          "#{appdir}/Velto.app/Contents/Helpers/velto",
        ],
        must_succeed: false,
      },
      trash:  [
        "~/Library/Application Support/co.varell.velto",
        "~/Library/Preferences/co.varell.velto.plist",
      ]

  caveats <<~EOS
    If Velto is connected to Claude Code's status line, run `velto claude disconnect` before
    `brew uninstall`. `brew uninstall --zap velto` does this and also deletes stored credentials.
  EOS
```
   - Impact: plain `brew uninstall` still leaves the statusLine and Keychain items; the caveat, README and USAGE.md say so, and Settings "Remove all data" covers it.
4. **First launch (#110):** no blank Prometheus source; show the suggestions page.
5. **Redirects (#34):** new per-probe option `followRedirects`, default on for existing configs (legacy JSON decodes to true), off for new probes only if the user decides; keeps 200-399 semantics.
6. **Rate limits (#108):** honour Retry-After / x-ratelimit-reset with backoff via a new `FetchError.rateLimited(until:)`.
7. **Tests:** `VeltoTests` links `VeltoCore` only (`Package.swift`), so `Monitor`, `Notifier`, `Secrets`, `RemoteControl`, `SourceEditor` and `MainWindow` cannot be tested directly. Each app-side task extracts a pure helper into `VeltoCore` first; #21 adds the check-round seam. #74 and #106 stay manual checks.
8. **Deferred:** #1 and #35 get separate plans.

## Current State

- Three targets plus tests (`Package.swift`): `VeltoCore` library (model, fetch, render, 18 integrations under `Sources/VeltoCore/Integrations`), `VeltoApp` executable (SwiftUI/AppKit: `Monitor`, `Notifier`, `Secrets`, `RemoteControl`, `MainWindow`, `MenuView`, `SourceEditor`), `velto` CLI (`Sources/VeltoCLI`: `main.swift`, `Commands.swift`, `Client.swift`). `VeltoTests` depends on `VeltoCore` only; test files: `AlertingTests`, `ControlTests`, `CoreTests`, `ExportTests`, `HistoryTests`, `IntegrationTests`, `NotifyTests`, `PlanTests`, `ProbeTests`, `RoutingTests`, `SilenceTests`, `StoreTests`.
- Status (#22): only the global health has a type (`Status.init` in `Status.swift`). Per-source state is rebuilt from `pausedReason`, `error`, `lastAttempt` and `attention()` in `Render.alerts`, `Render.xbar`, `sourceLine` (`Commands.swift`), the doctor output (`main.swift`), `MenuView`, `SourceStatusLine`/`SourceRow` (`MainWindow.swift`), `Theme.swift` and `Glass.color(for:)`.
- Validation (#23): the editor coerces (`SourceEditor` `onChange(of: source.kind)`), the CLI rejects (`applySourceOptions`), and `Monitor.save(source:)`, `Monitor.importSources`, `Backup.sources` (`Notify.swift`) check nothing.
- Orchestration (#21): `Monitor.apply`, `Monitor.check`, `Notifier` and `RemoteControl.perform` live in the executable target. `Monitor.connectionChanged` decides when a snapshot resets.
- Control channel: `DistributedNotificationCenter` with `Control.requestNotification`; secrets live in the login Keychain under service `co.varell.velto` (`Secrets.read/write/delete`, account = source UUID) and `co.varell.velto.webhook`.
- Shell: `Shell.run`/`Shell.execute` join arguments into `zsh -lc`; used by `Docker.run`, `Secrets.run` token commands and `Monitor.check`.
- Cask `Casks/velto.rb` 0.6.0: `uninstall quit:`, `zap trash:` of two paths, `postflight_steps` clearing quarantine; no `caveats`, no Keychain or statusLine cleanup.
- Packaging scripts: `build-app.sh` (installs and launches, also used by `build-release.sh`), `build-release.sh`, `publish-release.sh`.
- HEAD `0dd8033` (event routing, webhooks and source fixes) fixed #27 only.

## Desired End State

One status derivation (`SourceState`) and one validation layer (`Source.validate()`) in VeltoCore, check orchestration testable from `VeltoTests`, a point-to-point authenticated control channel, and all listed issues closed.

## Abstractions and Code Reuse

New, in `Sources/VeltoCore`:
- `Status.swift`: `SourceState` (Phase 3), an `unverified` health from `Status.unknownChecks` (#114, reused by #3, #115, #15), `Format.stripControls` (#19, #44), one clamping `Int` conversion beside `Format.duration` (#45, also used by `Commands.swift` `Double.clean`).
- `Model.swift`: `Source.normalized()`/`validate()` (#23, reused by #43 and #93), `Alert.safeURL` replacing the private `Alert.web` (#18, #19), `Source.usesStoredSecret` (#117).
- `Check.swift`: a threshold parse helper shared by `ThresholdField` (#47, #90).
- `Integration.swift`: `URLText.dropQueryAndFragment` shared by `AlertmanagerAPI.normalize`, `Ruler.normalize` and `Loki.normalize` (#79, #80).
- `Fetch.swift`: `FetchError.rateLimited(until:)` (#108, #3); a probe-specific HTTP path with a redirect delegate (#34, #107), modelled on the delegate already in `Webhook.swift`.
- `Notify.swift`: one identity key for `Backup.sources` (#58, #116) and the Pulse import duplicate filter (#56); `Reminders.due` and `OutageTracker` changes (#28, #98, #29, #75).
- New `CheckRound.swift` reducer behind `Monitor.apply` (#21).

Reuse as is:
- `Probe.hostAndPort` (handles `[::1]:22`) for #52 and #46; `Once` and the timer race in `ProbeRunner.dns` for #87; `NetworkGate` has a duplicate getaddrinfo timeout to fold in.
- `Snooze.presets` (`Control.swift`) already uses `date(bySettingHour:)`: the model for #32. `Format.until` is the model for #53 and #88.
- `Store.save`/`Store.decoder`/`Store.directory` for #6, #24, #42 and the socket in #2; `Suggestions.filter` (`Integration.swift`) for the #58 rule; `DefaultBranchCache` (`CI.swift`) for #97, #102, #115.
- `Sources/VeltoApp/Secrets.swift` and `WebhookKeychain.swift` for the Keychain lifecycle (Phases 2, 9, 11).

## Logging & Observability

Failed Keychain, config and snapshot writes are logged and surfaced in the UI (#20): `Secrets.write/delete` return an `OSStatus`-carrying error, `Monitor.save` replaces `try?` with one persist function that stores the last error for a Settings banner and `velto doctor`, e.g. `write failed: config.json (errno 28)`.

## Implementation

### Phase 1: Crashes, data loss and add-source paths

Dependencies: None

Stable store and write path first; everything later builds on it. #55 before #6 (both change `Store.loadConfig` and the `Monitor.init` configError path). #4, #5, #48, #94, #110 touch `SourceEditor`/`MainWindow`/`Monitor.update`; their tests need the predicate or merge logic extracted into VeltoCore. #45 and #46 share a safe-conversion helper. #42 (two instances writing one config) was moved here from Phase 11.

**Tasks**:
- [x] #45 **Int(Double) traps on huge server values** - `Check.swift` `PinnedQuery.Unit.format` / `number`, `Status.swift` `Format.duration`: add a clamping helper (return non-finite or |v| >= 9e18 as String(format: "%.3g")/"huge"); use it for .days, number() >=100 branch, bytes index 0, and clamp seconds to 0...Int.max/2 before Int() in Format.duration. Test: `Tests/VeltoTests/CoreTests.swift` - format 1e19, -1e19, 9.3e33 for each unit; expect no trap and non-empty string.
- [x] #46 **Probe.hostAndPort traps on port > 65535** - `Probe.swift` `Probe.hostAndPort` line 79: replace `url.port.map(UInt16.init)` with `url.port.flatMap { UInt16(exactly: $0) }`; if a port is present but invalid return nil instead of falling back to the default. Test: `Tests/VeltoTests/ProbeTests.swift` - hostAndPort("https://h:70000", defaultPort: nil) and "tcp://db:99999" return nil; "https://h:8443" returns port 8443.
- [x] #8 **Render pad() traps with paused-source breaches** - `Render.swift` `Render` list function (nameWidth, row loop line 87): iterate `group.isPaused ? [] : group.checks` in the loop (match `SourceSnapshot.breaches`), and guard pad with `max(nameWidth,1)`. Test: `Tests/VeltoTests/CoreTests.swift` - snapshot with one paused source holding a cached breached check and no alerts; render must not crash and must omit the breach row.
- [x] #7 **Shell.execute hangs if a background child holds pipes** - `Shell.swift` `Shell.execute`: timer must act when the process has exited but pipe reads are still pending (drop the isRunning guard for the abandon path, or wait on the read group with a timeout and resume with timedOut). Test: `Tests/VeltoTests/CoreTests.swift` - run `sleep 30 & echo hi` with timeout 1s; must return within ~3s with timedOut true.
- [x] #55 **Unreadable config/settings treated as missing** - `Store.swift` `Store.loadConfig` and `ClaudeStatusLine.swift` `ClaudeSettings.load` (line 210): return nil/[:] only when the file is absent (check NSFileReadNoSuchFileError or fileExists); otherwise rethrow the read error. Test: `Tests/VeltoTests/StoreTests.swift` - chmod 000 config file in a temp dir; loadConfig throws; missing file returns nil.
- [x] #6 **Unknown enum values/bad element reset whole Config** - `Model.swift` `Source.init(from:)`, `Mute`, other decoders: decode enums with `try?` falling back to defaults, decode arrays lossy (skip bad elements); add `version` field to config.json/snapshot.json; `Monitor.init` must keep configError and not rewrite snapshot.json from an empty Config. Test: `Tests/VeltoTests/StoreTests.swift` - config JSON with one source kind "futurekind" plus one valid source; loads with 1 source, no throw.
- [x] #4 **SourceEditor stale copy overwrites other writers** - `SourceEditor.swift` `SourceEditor` (@State source, onChange line 271): stop mirroring the whole Source; bind to Monitor.config (Binding by id) or merge only fields changed in the editor, and resync @State on monitor.config change. Test: `Tests/VeltoTests/CoreTests.swift` - pure helper test: apply editor edit (name) on a config where enabled was toggled off elsewhere; enabled stays false.
- [x] #5 **connectionChanged resets snapshot on keystroke** - `Monitor.swift` `Monitor.connectionChanged`: also blank queries, watchTargets, thisMac, planLimit (keep probes/repos as connection fields) before comparing. Consider debouncing editor saves. Test: `Tests/VeltoTests/CoreTests.swift` - sources differing only in queries.name / planLimit return false; differing url returns true (needs the function moved to VeltoCore, e.g. Merge.swift, to be testable). — Done: `Source.connectionChanged` in `SourceEdit.swift`; editor saves are not debounced (merge-only saves made that unnecessary).
- [x] #48 **addSource reuses configured keyless source** - `MainWindow.swift` `MainNavigation.addSource`: restrict the reuse predicate to `kind.needsURL && url.isEmpty && name.isEmpty` (or a Source equal to Source(name: "", kind: .prometheus) default). Test: `Tests/VeltoTests/CoreTests.swift` - extract predicate to VeltoCore; Probes source with empty name and configured probes is not blank; empty Prometheus is.
- [x] #94 **Suggestion re-added with duplicate id** - `MainWindow.swift` `MainNavigation.add` (line 43): skip append if `config.sources` already contains source.id (just open its editor); optionally recompute suggestions on reappear. Test: `Tests/VeltoTests/IntegrationTests.swift` - helper that appends by id twice yields one source.
- [x] #110 **First launch opens blank Prometheus editor** - `Sources/VeltoApp/AppDelegate.swift` `applicationDidFinishLaunching`: call `showWindow(.sources, addSource: false)` when sources are empty so the suggestions empty state shows; ensure `MainNavigation.addSource` is only reached by user choice; drop untouched blank source on editor exit. Test: `Tests/VeltoTests/PlanTests.swift` - fresh config remains `sources.isEmpty` after the first-launch decision (extract it as a pure function). — Done: `LaunchWindow.decide`; blank source dropped in `SourceEditor.onDisappear`.
- [x] #42 **No single-instance guard** - `AppDelegate.applicationDidFinishLaunching` (AppDelegate.swift): at top, terminate if `NSRunningApplication.runningApplications(withBundleIdentifier: Store.bundleID)` has another pid; add flock lock file in `Store.directory` for bundle-less runs. Test: `Tests/VeltoTests/StoreTests.swift` - acquiring the lock twice in one process returns false the second time; released lock can be re-acquired. — Done: guard runs in `main.swift` before `AppDelegate` is created, since creating it loads and saves the config; lock is `InstanceLock` (`velto.lock`).
- [x] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [x] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [x] `swift build` passes
- [x] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test — closed via Fixes trailers on push

### Phase 2: Security hardening

Dependencies: Phase 1

Land the sanitising helpers first (`Format.stripControls`, `Alert.safeURL`: #44, #19, #18), then #2 (transport), then the rest. #17 and #59 both come from `Shell` joining arguments into `zsh -lc`. #2 and #43 share the confirm-dangerous-command logic. #43 must later keep working with the `Backup.sources` rewrite of Phase 9 and call `Source.validate()` from Phase 3.

**Tasks**:
- [x] #2 **Unauthenticated, broadcast control channel** - `Sources/VeltoCore/Control.swift` (`Control.requestNotification`, `Control.Request`, `Control.Command`), `Sources/VeltoApp/RemoteControl.swift` (`RemoteControl.start/perform`), `Sources/VeltoCLI/Client.swift` (`send`, `exchange`): replace `DistributedNotificationCenter` with a Unix domain socket `control.sock` in `Store.directory` (mode 0600, peer check with `getpeereid`), plus a 0600 token file the CLI reads and presents with each request; replies go back on the same connection. In `Monitor.save(source:)` delete the stored secret when scheme, host or port changes; require a confirm sheet for `saveSource` with a new `tokenCommand`/URL change on a source with a secret, `setSecret` and `importSources`. Document the trust boundary in `docs/USAGE.md`. Test: `Tests/VeltoTests/ControlTests.swift` - socket server/client round trip in a temp dir rejects a wrong token and a foreign uid helper; pure helper `Control.needsConfirmation(_:old:)` is true for a host change on a source with a secret and for any new tokenCommand. — Done: `ControlSocket`/`ControlServer` (`ControlSocket.swift`); `Control.needsConfirmation(_:old:hasSecret:)` returns the reason shown in an NSAlert; `velto refresh` still posts its data-less distributed notification until #67.
- [x] #17 **Docker IDs unquoted in zsh -lc** - `Sources/VeltoCore/Integrations/Docker.swift` `Docker.needsInspect`/`fetch`: filter IDs to `^[0-9a-f]{12,64}$` in needsInspect (or parse), drop others; better, single-quote each data arg. Test: `Tests/VeltoTests/IntegrationTests.swift` - exited container with ID `abc; touch /tmp/x` is excluded from needsInspect; 64-hex ID kept.
- [x] #18 **Alert.url opened without scheme check** - `Sources/VeltoCore/Model.swift` `Alert.web` (private), `MenuView.swift` AlertRow url, `MainWindow.swift` row (~822), `AppDelegate.swift` open closures: make web check public, add `Alert.safeURL` (http/https+host) and use it in MenuView/MainWindow instead of `URL.init(string:)`; guard open closures too. Test: `Tests/VeltoTests/CoreTests.swift` - alert url `file:///etc/hosts` and `smb://h/s` yield nil; `https://a.example/x` kept.
- [x] #19 **xbar href parameter injection** - `Sources/VeltoCore/Render.swift` xbar line ~200 and `Render.clean`: emit href only via validated http(s) URL `.absoluteString` (no whitespace); make clean() replace \r, \n and control chars. Test: `Tests/VeltoTests/CoreTests.swift` - alert url `https://x.io/ bash=/bin/sh` produces no `bash=` and no href; name with newline yields single line.
- [x] #44 **Control chars in terminal output** - `Sources/VeltoCore/Render.swift` (text renderers) and alert parsing in `Fetch.swift`: add `Format.stripControls` (U+0000-001F, 007F, 0080-009F) and apply to name/target/owner/error strings when alerts are built (or in Render). Test: `Tests/VeltoTests/CoreTests.swift` - alert named `a\u{1B}]0;x\u{07}b` renders without ESC/BEL.
- [x] #60 **CSV formula injection** - `Sources/VeltoCore/Export.swift` `Export.csvField`: if first char is = + - @ tab or CR, prefix with `'` before quoting. Test: `Tests/VeltoTests/ExportTests.swift` - `=SUM(A1)` -> `'=SUM(A1)`; `-5% capacity` prefixed; `plain` unchanged.
- [x] #93 **Credentials in source URL userinfo** - `Sources/VeltoCore/Integrations/Integration.swift` `Source.baseURL` (unchanged at HEAD): return nil (or strip user/password) when URL has userinfo; editor shows warning; Gatus/UptimeKuma link building then safe. Test: `Tests/VeltoTests/IntegrationTests.swift` - `https://u:p@h.io` baseURL is nil or `https://h.io`, alert url has no `p`. — Done: `baseURL` is nil, `Source.hasUserInfo` drives the editor warning; `grafanaBase` and `alertmanagerBase` use `baseURL` too.
- [x] #112 **gh auth token without hostname** - `Sources/VeltoCore/Integrations/GitHubActions.swift` `GitHubActions.suggestion`: tokenCommand `gh auth token --hostname github.com` (matches GitLab suggestion). Test: `Tests/VeltoTests/IntegrationTests.swift` - suggestion tokenCommand contains `--hostname github.com` (extract a static constant to test).
- [x] #49 **Mimir/Loki env fallback unbound** - `Sources/VeltoApp/Secrets.swift` `Secrets.credentials`/`environment`; `Ruler.swift`, `Loki.swift` `credentialEnvironment`: use fallback only for basic (not bearer/apiKey; use MIMIR_AUTH_TOKEN/LOKI_BEARER_TOKEN), and only when host matches MIMIR_ADDRESS/LOKI_ADDR; document in docs/USAGE.md. Test: `Tests/VeltoTests/IntegrationTests.swift` - pure helper: bearer source gets no basic password; mismatched host gets nil. — Done: `EnvironmentCredentials.names(for:address:)` plus `bearerEnvironment`/`addressEnvironment` on `Integration`.
- [x] #59 **Token command takes whole stdout** - `Sources/VeltoApp/Secrets.swift` `Secrets.run` (and `environment`): take last non-empty line of stdout; if result still has control chars, throw FetchError.credentials("Token command printed more than one line"). Put in Core helper. Test: `Tests/VeltoTests/CoreTests.swift` - `"Agent pid 1\ntok"` -> `tok`; `"\n"` -> error. — Done: `Shell.tokenLine`.
- [x] #113 **No response size / alert cap** - `Sources/VeltoCore/Fetch.swift` `Fetcher.exchange` (uses session.data(for:)), `Merge.swift` `Merge`: stream with `session.bytes(for:)` and cap decoded bytes (~10 MB) throwing FetchError ("response too large"); cap alerts per source (e.g. 1000) and truncate annotation values on merge. Test: `Tests/VeltoTests/AlertingTests.swift` - merging 5000 alerts keeps 1000; oversized-body helper throws. — Done: `Fetcher.collect` (10 MB), `SnapshotMerge.alertLimit` 1000, `textLimit` 2000; the error is a `.transport` message, no new `FetchError` case.
- [x] #43 **Import runs token commands unconfirmed** - `Sources/VeltoApp/Monitor.swift` `Monitor.importSources`, `Sources/VeltoCore/Notify.swift` `Backup.sources`: import sources with auth == .command (and skipTLSVerify) as disabled, or return them for a confirm dialog showing the command; update import note and docs. Test: `Tests/VeltoTests/NotifyTests.swift` - backup with tokenCommand source imports with enabled == false.
- [x] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [x] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [x] `swift build` passes
- [x] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test — closed via Fixes trailers on push

### Phase 3: Shared status and validation layer

Dependencies: Phase 2

Order: #36 and #31 (small, Core only), then #22 with #114 and #33 (they define `SourceState`, the unverified health and the per-source line), then #23 with #95 (editor side of the same rules), then #21 (seam for app-side tests), then #20. #20 and #23 both touch `Monitor.save` and the RemoteControl save paths; do them in one pass after #21. Several later issues (#85, #99, #103, #105, #15) close as consumers of this layer.

**Tasks**:
- [x] #36 **Severity top spellings** - `Sources/VeltoCore/Model.swift` `Severity.init(label:)`: add p0, 0, sev0, sev1, sev2, s0, s1, major, disaster, urgent to critical; minor, sev3 to warning; sev4, sev5, debug to info (or strip sev/s/p prefix before digit rule, treat 0 like 1). Test: `Tests/VeltoTests/AlertingTests.swift` - Severity(label:"p0"), "sev1", "S1", "disaster" == .critical; "sev4" == .info; "foo" stays .warning.
- [x] #31 **Flap count per source** - `Sources/VeltoCore/History.swift` `History.flapCount`: add `sourceID` param, filter `$0.sourceID == sourceID && $0.alertID == alertID`; update caller `Monitor.swift` ~245 (use snapshot.sources[s].id). Test: `Tests/VeltoTests/HistoryTests.swift` - two sources, same alertID, 2 fired events each: count for either source is 2 (below threshold 3), not 4.
- [x] #22 **Single SourceState** - `Sources/VeltoCore/Status.swift` new `enum SourceState` + `SourceState(source:snapshot:now:)` (off, incomplete, unchecked, paused, offline, firing(count,snoozed,worst), clear) and one Severity-to-tone map treating `.none`; port `Render.alerts` (line ~65), `Render.xbar` (~191), `sourceLine` (Commands.swift ~233), CLI doctor (main.swift ~257), MenuView/Theme, MainWindow, Glass to it. Test: `Tests/VeltoTests/CoreTests.swift` - table test: lastAttempt nil, enabled, complete gives .unchecked (no "0 firing"/"ok"); paused, error, firing, clear cases; Severity.none tone fixed. — Done: `SourceState` plus `Tone` (`Severity.tone`, `Health.tone`) in `Status.swift`; per-source state also has `unverified` for checks with no data.
- [x] #114 **Unknown checks leave health "healthy"** - `Status.swift` `Status.init`: use `unknownChecks` in the health chain (new `unverified` state, compact "?", ranked below firing/partial, above healthy); update headline/detail, `MenuView.summary`, Overview sentence, xbar/waybar mappings. Test: `Tests/VeltoTests/AlertingTests.swift` (~line 82 expectation) - source with one unknown check, no breaches: health == .unverified, compact "?".
- [x] #33 **Per-source line miscounts snoozed/firing** - `Render.swift` `Render.alerts` (per-group firing line): compute `unsnoozed = group.firing(now:).count`, `snoozed = group.alerts.count - unsnoozed`, `firing = unsnoozed + group.breaches.count` from unfiltered group; show snoozed when >0. Test: `Tests/VeltoTests/NotifyTests.swift` - 2 snoozed alerts + 1 breach: "1 firing · 2 snoozed"; --severity critical filter keeps count. — Done: counts come from `SourceState` of the unfiltered source; the existing env-filter test now expects the source total.
- [x] #23 **Validate sources in Core** - `Sources/VeltoCore/Model.swift` `Source`: add `normalized()` and `validate() throws` (auth in `integration.authMethods`, `integration.normalize(url)`, interval >=5, kind-foreign fields cleared/rejected); call from `Monitor.save(source:)`, `Monitor.importSources`/`Backup.sources`, CLI `sourceApply`; drop duplicates in `applySourceOptions` and SourceEditor. Test: `Tests/VeltoTests/ControlTests.swift` - prometheus source with probes/dockerContext and unsupported auth throws or is cleared; URL without scheme normalised. — Done: `normalized()`, `validate()`, `validated()` and `SourceError` in `SourceEdit.swift`. Unsupported auth, interval under 5 s and a URL without a host are rejected (CLI, control socket); imports are normalized (auth coerced). Foreign fields are cleared, not rejected.
- [x] #95 **Type change keeps previous default URL** - `SourceEditor.swift` `.onChange(of: source.kind)`: capture old kind; replace url when empty or equal to old kind's `defaultURL`, set to new default (or clear). Test: `Tests/VeltoTests/CoreTests.swift` - extract helper; github default url with new kind gitlab returns https://gitlab.com; custom url stays. — Done: `Source.switchingKind(from:)`.
- [x] #21 **Make orchestration testable** - `Package.swift` + `Sources/VeltoApp/Monitor.swift` `Monitor.apply`/`update`: extract pure reducer into VeltoCore (e.g. `CheckRound.apply(state:results:now:) -> (state,[Effect])`); inject credentials/network/fetch closures; optionally split VeltoApp into library plus thin executable so `RemoteControl.perform` is importable. Test: `Tests/VeltoTests/CheckRoundTests.swift` (new) - fired then resolved result sequence yields expected notify/remind/history effects in order; expired mute cleared. — Done: `CheckRound.apply` reducer in `CheckRound.swift`; `Monitor.apply` runs its effects. VeltoApp was not split into a library.
- [x] #20 **Surface failed writes** - `Sources/VeltoApp/Secrets.swift` `Secrets.write/delete/read`: throw an error carrying OSStatus (SecCopyErrorMessageString), distinguish not-found from failure; handle in `RemoteControl` (lines ~89), `SourceEditor` (~279), `Monitor.duplicate`; replace `try?` in `Monitor.save()` (~441-442), `History.append/prune` with one persist function storing last error, shown in Settings banner and doctor. Test: `Tests/VeltoTests/StoreTests.swift` - Store.save to unwritable dir throws; Secrets is app-only, so cover via injected status closure after #21. — Done: `KeychainError` (Core) and throwing `Secrets.read/write/delete`; `Monitor.persist` keeps failures in `writeFailures` for a Settings banner. The CLI cannot see the app's in-memory failures, so `velto doctor` reports unwritable files itself (`Store.unwritable()`).
- [x] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [x] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [x] `swift build` passes
- [x] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test — closed via Fixes trailers on push

### Phase 4: Check lifecycle, notifications and snoozes

Dependencies: Phase 3

#27 is already fixed. #28 with #98 (`Reminders.due`), #29 with #75 (`OutageTracker`), #72 with #74 (`Notifier`), #61/#62/#63/#73 (snooze selectors, `Commands.swift` and `Monitor.snooze`). #85, #99, #103, #105 consume `SourceState` and the unverified health from Phase 3; re-check each after #22 and close if the port already fixed it. #84 and #30 both change `SnapshotMerge.merge`.

**Tasks**:
- [x] #27 **In-flight check applied after connection edit** - FIXED at HEAD: `Monitor.apply` (`Sources/VeltoApp/Monitor.swift` ~line 175) skips a result when `connectionChanged(requested, current)` holds, where `requested` is the `polled` source captured at check start. Action: close with a note pointing at 0dd8033; add no test (app target). Re-open if #5 changes what `connectionChanged` compares.
- [ ] #28 **Reminders ignore baseline / pause / quiet hours** - `Notify.swift` `Reminders.due`: seed unknown keys to `now` instead of `alert.firstSeen`; keep keys of paused sources in `seen`; have `Monitor.apply` write `last[key]` only for reminders that pass `notifiable` (return due without mutating, commit after filter). Test: `Tests/VeltoTests/NotifyTests.swift` - unknown key with firstSeen 5h old, interval 4h: not due, last==now; paused source pass keeps key; reminder suppressed by quiet hours stays due.
- [ ] #98 **Reminders for unreachable source** - `Notify.swift` `Reminders.due`: skip sources with `isOffline` for due output but still insert their keys into `seen` so the saved time survives. Test: `Tests/VeltoTests/NotifyTests.swift` - offline source with cached critical, interval elapsed: not due, key retained; source recovers within interval: not due.
- [ ] #29 **Outage tracker updates before quiet-hours filter** - `Monitor.swift` `apply` / `Notifier.swift` `postOutages`: always withdraw `outage-<id>` for every `outage.up` before filtering; have `OutageTracker` record whether the down notice was posted (mark reported only when `shouldNotifySource`) so "is back" only follows an announced outage. Test: `Tests/VeltoTests/NotifyTests.swift` - down during quiet hours then up: no "up" emitted; down posted then up in quiet hours: withdraw still requested.
- [ ] #75 **Outage counts checks, not time** - `Notify.swift` `OutageTracker`: store first-failure date per source; report down only when streak >= threshold and failures span >= 30 s (or the source interval); pass `now` into `update`. Test: `Tests/VeltoTests/NotifyTests.swift` - two failed updates 1 s apart: no down; second failure 60 s after first: down.
- [ ] #104 **Turning off/removing source leaves notifications and open history** - `Monitor.swift` `update`: before `reconcile()`, collect alerts of snapshot entries about to be dropped and call `onEndedAlerts` (withdraw), append a closing history event; `MainWindow.swift` SourcePage: note when id not in snapshot. Test: `Tests/VeltoTests/HistoryTests.swift` - closing-event helper (pure) maps dropped source alerts to resolved events.
- [ ] #30 **Upstream-silenced alert recorded as resolved** - `Fetch.swift` Alertmanager parse + `Merge.swift` `SnapshotMerge.merge`: have fetch return suppressed ids (or keep alerts with a `suppressed` flag) and exclude them from `ended`, `started`, history and `resolved`. Test: `Tests/VeltoTests/CoreTests.swift` - alert active in previous, absent but in suppressed set: not in `ended`, not in resolved; reappears: not in `started`.
- [ ] #84 **Severity escalation under same id never notifies** - `Merge.swift` `MergeResult`/`SnapshotMerge.merge`: add `escalated` list when `alert.severity < before.severity` (keep firstSeen, no history event); in `Monitor.apply` run through `notifiable` and post under the existing notification id with sound by new severity; document in docs/USAGE.md. Test: `Tests/VeltoTests/CoreTests.swift` - warning then critical same id: escalated has 1, started empty; critical->warning: none.
- [ ] #74 **Reminder summary plays no sound** - `Notifier.swift` `postReminders`: set `content.sound = .default` on the >3 summary when `config().sound.plays(for: .critical)`. Test: none feasible in unit target (UNUserNotificationCenter); add manual check note.
- [ ] #72 **Notification "Snooze All 1 Hour" is global** - `Notifier.swift` `batch` + action handler (case `snoozeAllHour`) and `AppDelegate.swift` `onSnoozeAll`: put (source id, alert id, name) entries in batch userInfo and snooze exactly those via `monitor.snooze(_, scope: .alert)`; or rename action "Snooze All Firing 1 Hour". Test: `Tests/VeltoTests/NotifyTests.swift` - userInfo encode/decode helper round-trips the batch items.
- [ ] #73 **"Snooze All <name>" deletes narrower mutes** - `Monitor.swift` `snooze(_:in:scope:until:)`: for scope .name remove only mutes with `alertID == nil && matchers == nil`; keep id match for .alert (extract a pure helper in Core). Test: `Tests/VeltoTests/SilenceTests.swift` - existing until-resolved matcher mute and per-alert mute with same name survive a name-scope snooze.
- [ ] #61 **Until-resolved snooze with no match is dropped** - `SnoozeEditor.swift` `valid` (line ~49): require non-empty preview when ending == untilResolved and show reason; `Commands.swift` `snoozeCommand`: refuse when no alert matches. Test: `Tests/VeltoTests/SilenceTests.swift` - `Snooze.endResolved` removes an unmatched untilResolved mute; pure validity helper rejects empty preview.
- [ ] #63 **"Exactly this alert" widens to whole name** - `Commands.swift` `snoozeCommand` until-resolved branch: when `exact`, send one `snoozeMatching` per alert with `LabelMatcher.exact`; `Matchers.swift` `LabelMatcher.exact`/`value(of:in:)`: for label-less alerts emit reserved id pseudo-label (local only). Test: `Tests/VeltoTests/SilenceTests.swift` (line ~29 pinned fallback) - two label-less "Pipeline failed" alerts: exact(a) matches only a.
- [ ] #62 **CLI drops conflicting selectors** - `Commands.swift` `snoozeCommand` and `silenceCommand`: after parsing, `fail` when ALERT/--target/--name is combined with --all or --match, and --all with --match; update usage in `main.swift`. Test: `Tests/VeltoTests/ControlTests.swift` - extract pure selector validation; `--all NAME` and `NAME --match x` return error, single selectors pass.
- [ ] #99 **Breached checks can't be snoozed but Snooze All offered** - `Monitor.swift` `snoozeAll`, `RemoteControl.swift` `.snoozeAll` reply, `MenuView.swift`/`AppDelegate.swift`/`MainWindow.swift` Snooze All gating: gate on unsnoozed alerts (`firing(now:)` count), reply "N checks are in breach and cannot be snoozed" when alerts==0 but breaches>0. Test: `Tests/VeltoTests/CoreTests.swift` - snapshot with one crit probe and no alerts: gating count 0.
- [ ] #85 **Main window ignores breached checks** - `MainWindow.swift` Alerts page (groups, empty state, export) and `stats`: render breaches per source (as MenuView does) and count them in Critical/Warnings tiles via `Status.worst`/`breaches`; hide Snooze All when only checks breach. Test: `Tests/VeltoTests/CoreTests.swift` - Status for source with one crit breach, no alerts: firing 1, worst critical.
- [ ] #103 **"Sources OK" counts paused sources** - `MainWindow.swift` `stats` (`healthy` line): filter `!isPaused` before counting and use non-paused count as denominator; show muted "N paused". Test: `Tests/VeltoTests/CoreTests.swift` - helper on Status (e.g. `healthySources`) with 1 ok + 1 paused: 1/1.
- [ ] #105 **All sources off reads as "No sources yet"** - `Monitor.swift` `reconcile` + `Status.swift` `Status.init`: carry configured-but-inactive count into `Snapshot` (or add `.off` Health); headline "All sources are off", non-empty compact mark; `MenuView.swift`: Sources-page row instead of "Add a Source…". Test: `Tests/VeltoTests/CoreTests.swift` - snapshot empty with inactive=2: health != .unconfigured, detail says off.
- [ ] #53 **Until-resolved snooze printed as "snoozed until 00:00"** - `Render.swift` `Render.alerts` (line ~78) and `Render.xbar` (~194): use `Format.until(until, now: now)`; `Healthchecks.swift` summary (line ~58): replace `Format.clock` with `Format.ago`/date-aware form. Test: `Tests/VeltoTests/NotifyTests.swift` - extend line 71: resolvedEnd mute prints "snoozed until resolved"; 3-day snooze prints weekday.
- [ ] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [ ] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [ ] `swift build` passes
- [ ] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test

### Phase 5: Scheduler and performance

Dependencies: Phase 4

#76 and #91 both touch `Status.swift`; #24 and #26 restructure `Monitor.apply`/`check` and go last, after the #21 seam. #77 is independent. #32 and #91 are the same date-handling family.

**Tasks**:
- [ ] #77 **Timers stall in menu/modal run-loop modes** - `Monitor.swift` `Monitor.schedule`, pause timer (~336), `AppDelegate.swift` clock timer (~92): create with `Timer(...)` and `RunLoop.main.add(timer, forMode: .common)` instead of `scheduledTimer`; keep tolerance. Extract one helper. Test: `Tests/VeltoTests/CoreTests.swift` - helper-level test: timer added in .common fires while RunLoop runs in .eventTracking mode (or document as manual-only).
- [ ] #76 **Backward clock jump stalls checks** - `Model.swift` `Config.isDue`, `Status.swift` `Status.init` stale test, `Format.ago`: treat negative elapsed (lastChecked > now) as due in isDue; treat checkedAt > now as stale/clamped in Status; clamp ago to 0. Test: `Tests/VeltoTests/CoreTests.swift` - isDue(lastChecked: now+3600, now) is true; Status with checkedAt in the future is not frozen healthy.
- [ ] #26 **Slowest source blocks whole refresh round** - `Monitor.swift` `Monitor.check`: apply each result as its task finishes (apply per-source inside the `for await` loop on the main actor) and track in-flight source ids instead of one global `isRefreshing`, so refreshDue skips only sources already running. Test: `Tests/VeltoTests/CoreTests.swift` - extract in-flight/due selection as pure function; with source A in flight, B due is selected, A is not.
- [ ] #25 **Per-second TimelineView rebuilds everything** - `MenuView.swift` `MenuView.body`, All Alerts page (~295-320), `MenuFilter.decode` (~543), `MainWindow.swift` OverviewPage/SourceStatusLine: compute Status, alerts and decoded filter once per snapshot/filter change (cache or hoist outside TimelineView, pass `now` only to time-dependent text); use a shared decoder (Store.decoder style); avoid second 1 s timeline on embedded MenuView. Test: `Tests/VeltoTests/CoreTests.swift` - extracted grouping/filter helper returns same result as before for a fixed snapshot (behavior-preserving).
- [ ] #24 **Snapshot churn, unconditional writes, regex recompiled** - `Monitor.swift` `Monitor.apply`/`save`: mutate a local Snapshot copy and assign `snapshot` once; skip `Store.save` when encoded bytes are unchanged; `Matchers.swift` `LabelMatcher.regex`: cache compiled NSRegularExpression (lock-guarded dictionary); `History.flapCount` call once per batch. Debounce config save in SourceEditor/Secrets.write. Test: `Tests/VeltoTests/SilenceTests.swift` - same regex matches repeatedly with identical results; `StoreTests.swift` - saving identical snapshot twice does not rewrite file (mtime unchanged).
- [ ] #91 **Format.until wrong date on non-Gregorian calendar** - `Status.swift` `Format.until`: replace hard-coded month array with Gregorian conversion: use `Calendar(identifier: .gregorian)` with calendar.timeZone/locale for dateComponents([.day,.month]), and index months from that. Test: `Tests/VeltoTests/CoreTests.swift` - Persian calendar, date 2026-12-10 12:00 UTC, now 2026-11-30: expect "10 Dec 12:00" (not "19 Sep").
- [ ] #32 **Parse.until clock time wrong on DST days** - `Control.swift` `Parse.until`: replace byAdding .minute from startOfDay with `calendar.date(bySettingHour:minute:second:0, of: now)`; if not > now use `calendar.nextDate(after: now, matching: DateComponents(hour:minute:), matchingPolicy: .nextTime)`. Test: `Tests/VeltoTests/ControlTests.swift` - Europe/Berlin, 2026-10-25 13:45 local, "14:30" expects 14:30 same day (not Monday); 2026-03-29 "14:30" expects 14:30 not 15:30.
- [ ] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [ ] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [ ] `swift build` passes
- [ ] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test

### Phase 6: CI sources and PagerDuty

Dependencies: Phase 5 (also needs #114 from Phase 3)

#118 first (alert ids), then #108 (supplies `FetchError.rateLimited`) before #3. #3 and #115 reuse the unverified health from #114. #9 before #111 (both edit `PagerDuty.endpoint`). #118 also changes `SnapshotMerge.merge` dedupe.

**Tasks**:
- [ ] #118 **Same repo on two branches collides alert ids** - `GitHubActions.swift` `alerts` and `GitLab.swift` `alerts`: include the branch in the id (`gh:repo@branch:wf`, `gl:repo@branch`) and the `ci:` check id in `CI.collect`; also dedupe `fresh` by id in `SnapshotMerge.merge`. Test: `Tests/VeltoTests/IntegrationTests.swift` - o/r and o/r@release both failing yield two distinct ids; merge keeps unique ids.
- [ ] #108 **No rate-limit backoff, generic 403 text** - `Fetch.swift` `Fetcher.exchange`/`FetchError`: surface Retry-After and x-ratelimit-remaining/reset headers (new `FetchError.rateLimited(until:)` for 429 and 403 with remaining 0); `Monitor`/`Config.isDue` skip the source until that time. Test: `Tests/VeltoTests/CoreTests.swift` - 429 with Retry-After 120 gives not-due at +60s, due at +121s.
- [ ] #3 **CI partial/all-repo failures counted as success** - `CI.swift` `CI.collect`: also throw when every repo fails with the same error of any kind (403, 429, 5xx), not only transport/401; on 403/429 include rate-limit reason. Keep per-repo unknown checks for partial failure. Test: `Tests/VeltoTests/IntegrationTests.swift` - two repos both throwing http(429) must make collect throw; one failing, one ok returns an unknown check.
- [ ] #115 **Pinned branch never validated** - `GitHubActions.swift` `fetch` and `GitLab.swift` `fetch`: when `pinned` is set, request `/repos/{path}/branches/{b}` (GitLab `repository/branches/{b}`) once, cached in `DefaultBranchCache`; 404 throws so `CI.collect` records an unknown check. Test: `Tests/VeltoTests/IntegrationTests.swift` - pinned missing branch (404) gives an unknown check; existing branch with empty runs gives none.
- [ ] #10 **GitHub runs limited to newest 50** - `GitHubActions.swift` `fetch`/`alerts`: list workflows and query `/actions/workflows/{id}/runs?branch&status=completed&per_page=5` per workflow (bounded), or at least per_page=100 plus Link rel=next paging until every workflow id is decided. Test: `Tests/VeltoTests/IntegrationTests.swift` - a failed nightly run outside the first page still produces an alert.
- [ ] #11 **Fork PR runs decide branch state** - `GitHubActions.swift` `Runs.Run`/`alerts`: decode `event` and `head_repository.full_name`; skip runs whose event is pull_request/pull_request_target or whose head repo differs from the watched repo; add `action_required` and `stale` to `ignored`. Test: `Tests/VeltoTests/IntegrationTests.swift` - fork pull_request success run after a main failure keeps the alert.
- [ ] #102 **Default branch cached forever** - `CI.swift` `DefaultBranchCache.branch`: store fetch date and expire entries after about 1 hour (injectable clock); refetch on expiry. Test: `Tests/VeltoTests/IntegrationTests.swift` - cache returns the old branch before expiry and the renamed branch after expiry.
- [ ] #9 **PagerDuty omits incidents older than one month** - `PagerDuty.swift` `PagerDuty.endpoint`: add `date_range=all` to the query string. Test: `Tests/VeltoTests/IntegrationTests.swift` - endpoint URL contains `date_range=all`.
- [ ] #111 **PagerDuty 100-cap sliding window** - `PagerDuty.swift` `Response`/`fetch`: decode `more`; when true, page with `offset` (bounded) or return an unknown check 'more than 100 open incidents' and keep previous alerts rather than resolve them. Test: `Tests/VeltoTests/IntegrationTests.swift` - response with more:true yields the warning check.
- [ ] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [ ] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [ ] `swift build` passes
- [ ] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test

### Phase 7: Monitoring integrations

Dependencies: Phase 6

Alertmanager, Grafana, Prometheus, Statuspage, plans, This Mac, Docker. #79, #80, #64 share URL normalisation and `AlertmanagerAPI.swift`; #47 with #90 (`ThresholdField`); #54 with #86 (`ClaudeStatusLine.run`); #82 with #101 (`ThisMac.swift`). #12 touches `Shell.run`, shared with #7 and #17: re-run those tests.

**Tasks**:
- [ ] #79 **Query/fragment in pasted URL breaks base** - `AlertmanagerAPI.swift` `normalize` and `Ruler.swift` `Ruler.normalize`: cut at first "?" and, for Alertmanager, at "#/" (keep nothing after the fragment) before stripping suffixes, as `Loki.normalize` does for "?". Prefer one shared `URLText.dropQueryAndFragment`. Test: `Tests/VeltoTests/IntegrationTests.swift` - https://am.example.com/#/alerts?silenced=false normalizes to https://am.example.com; Grafana /alerting/list?view=state to the root.
- [ ] #80 **Prometheus 3 /query suffix kept** - `Ruler.swift` `Ruler.normalize`: add "/query" (and unlikely-base UI routes "/targets", "/rules", "/service-discovery", "/status") to the suffix list. Test: `Tests/VeltoTests/IntegrationTests.swift` - https://prom.example.com/query?g0.expr=up normalizes to https://prom.example.com.
- [ ] #64 **Time-interval mutes not honoured** - `AlertmanagerAPI.swift` `AlertmanagerAPI.endpoint`/`fetch`: read `/api/v2/alerts/groups?muted=false&active=true&silenced=false&inhibited=false` and flatten group alerts (add a groups parser in `AlertParser`), or drop alerts with non-empty status.mutedBy. Keep Grafana's endpoint working. Test: `Tests/VeltoTests/IntegrationTests.swift` - groups JSON with one muted alert (mutedBy set, state suppressed) and one active; only the active one is returned.
- [ ] #78 **Grafana sub-path lost in dashboard links** - `Model.swift` `Source.grafanaBase`: keep the link's path up to the Grafana root (strip /alerting..., /d/...), and prefer the Grafana source's own URL when it shares the link's host; only fall back to scheme://host. Test: `Tests/VeltoTests/StoreTests.swift` - grafana url https://ops.example.com/grafana, link .../grafana/alerting/list; dashboardURL for uid abc, panel 4 is https://ops.example.com/grafana/d/abc?viewPanel=4.
- [ ] #50 **+Inf/-Inf dropped from pinned queries** - `Check.swift` `PinnedQuery.worst(of:)` and `evaluate`: drop only NaN (`!isNaN`), let infinities compete and evaluate as critical/ok by direction; display "inf"/"-inf" instead of "no data". Test: `Tests/VeltoTests/AlertingTests.swift` - above query, crit 1000, values [1, +Inf] gives worst +Inf and state critical; [NaN] gives no data.
- [ ] #47 **Threshold rounded on appear** - `SourceEditor.swift` `ThresholdField`: in onChange only assign when the parsed value differs from `value` beyond display rounding (compare to `format(value)` text), or seed `text` in init instead of onAppear. Test: `Tests/VeltoTests/CoreTests.swift` - extract the parse helper; threshold 12.345 survives a round trip via the unchanged displayed text.
- [ ] #90 **Locale/grouping threshold parse** - `SourceEditor.swift` `ThresholdField`: parse with a pure helper (e.g. `PinnedQuery.parseThreshold`) that rejects ambiguous grouping input, accepts one "," or "." decimal, and shows a field error instead of silently keeping the old value. Test: `Tests/VeltoTests/CoreTests.swift` - "1,5" gives 1.5; "5.000.000" and "5k" give nil/invalid; "" gives clear.
- [ ] #51 **Statuspage group alert id flips** - `Statuspage.swift` component folding: use a stable id per affected component for dedupe in Merge (or always emit per-group id `sp:g:<groupID>` even for one child), so 1 to 2 affected children does not end/start. Test: `Tests/VeltoTests/IntegrationTests.swift` - summary with one affected child then two in same group; the first alert's id is unchanged (no ended/started in SnapshotMerge).
- [ ] #12 **"command not found" noise causes false notInstalled** - `Docker.swift` `Docker.run` and `Shell.swift` `Shell.run`: only treat "command not found" as notInstalled when `status != 0` (status 127 already covers the real case); check order status first. Test: `Tests/VeltoTests/ProbeTests.swift` - status 0 with stderr "command not found: pyenv" returns stdout; status 127 throws notInstalled.
- [ ] #83 **Codex per-model limit family mixed in** - `ChatGPTPlan.swift` `CodexLog.Limits`/`parse`: decode `limit_id`; skip lines whose limit_id is present and not "codex" so only the default family feeds 5-hour/Weekly. Test: `Tests/VeltoTests/PlanTests.swift` - newest token_count line has limit_id codex_bengalfox; `latest` returns the older codex line's windows.
- [ ] #54 **Idle statusline overwrites newer usage** - `ClaudeStatusLine.swift` `ClaudeStatusLine.run`: when saved has a window with the same id and the same resetsAt, keep the higher usedPercent (and don't advance observedAt for lower values). Test: `Tests/VeltoTests/PlanTests.swift` - saved five_hour 40% same resets_at, stdin sends 30%; stored stays 40%.
- [ ] #86 **Dropped window handling in statusline** - `ClaudeStatusLine.swift` `run`/`fallbackLine`: drop saved windows whose resetsAt <= now (or show 0%), and re-sort merged windows with the same order as `parse` (minutes, id). Test: `Tests/VeltoTests/PlanTests.swift` - saved 5h 96% reset in past, stdin only weekly; fallbackLine shows no stale 96% and orders 5h before wk.
- [ ] #88 **Format.resets lacks date beyond a week** - `Status.swift` `Format.resets`: mirror `Format.until`: weekday only under 6 days, else "resets 1 Dec 00:00". Test: `Tests/VeltoTests/CoreTests.swift` - date 20 days ahead gives "resets 22 Dec 00:00"; 3 days ahead still "resets Fri 00:00".
- [ ] #101 **CPUSampler shared previous sample** - `ThisMac.swift` `CPUSampler`: key previous ticks per source id (`percent(for:)`) or enforce a minimum 1 s window by sampling again when elapsed since previous is under 1 s. Update callers in `Monitor.swift`. Test: `Tests/VeltoTests/ProbeTests.swift` - two calls under 1 s apart still return a non-nil percent; two ids do not share state.
- [ ] #82 **top(.memory) relies on broken ps -m order** - `ThisMac.swift` `ThisMac.topProcesses`: parse all rows and sort by rss (or pcpu) descending in Swift before prefix(3); drop "already sorted" assumption and -m/-r. Test: `Tests/VeltoTests/ProbeTests.swift` - ps output with the largest rss on the last row: Top lists it first.
- [ ] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [ ] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [ ] `swift build` passes
- [ ] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test

### Phase 8: Probes

Dependencies: Phase 7

Ping fixes land together in order #52, #87, #109. #107 and #34 share one probe HTTP path. #34 adds a follow-redirects option, default on for existing probes.

**Tasks**:
- [ ] #52 **IPv6 host cut at first colon** - `Model.swift` `NetworkCondition.hostName`: handle `[addr]`/`[addr]:port` (return bracket content); return unchanged if value has more than one colon (or inet_pton AF_INET6 accepts it); strip :port only when exactly one colon. Test: `Tests/VeltoTests/ProbeTests.swift` - hostName("::1")=="::1", "[::1]"=="::1", "2001:db8::1" unchanged, "[2001:db8::1]:80"=="2001:db8::1", "host:9090"=="host".
- [ ] #87 **Ping getaddrinfo has no timeout** - `Probe.swift` `ProbeRunner.ping` / `Pinger.run`: race the resolve against a ~3s Once+asyncAfter timer (as `ProbeRunner.dns`), return .failure(.resolve) on timeout; ideally one shared resolve helper with dns and NetworkGate. Test: `Tests/VeltoTests/ProbeTests.swift` - injectable resolver that blocks 10s; ping returns "no answer" within about 4s.
- [ ] #109 **Ping tries only first address** - `Probe.swift` `Pinger.run`: walk the addrinfo list (ai_next); if first address gets no reply or sendto fails, retry first address of the other family; include pinged address in message. Test: `Tests/VeltoTests/ProbeTests.swift` - extract pure address-ordering helper; given [v6,v4] list it yields one candidate per family, v6 first.
- [ ] #107 **HTTP probe waits for full body** - `Probe.swift` `ProbeRunner.http` (via `Fetch.swift` `Fetcher.exchange`): use URLSession.bytes(for:) (or delegate didReceive response), decide on headers, cancel task, take ms at that point; keep skipTLSVerify delegate. Test: `Tests/VeltoTests/ProbeTests.swift` - local server sends 200 headers then holds body open; probe is ok with status 200, not "down".
- [ ] #34 **HTTP probe always follows redirects** - `Probe.swift` `Probe` model + `ProbeRunner.http`, `Fetch.swift` `Fetcher.exchange`: add optional per-probe followRedirects (default true, Codable-decoded with default) and a URLSessionTaskDelegate whose willPerformHTTPRedirection returns nil when off; document in docs/USAGE.md. Test: `Tests/VeltoTests/ProbeTests.swift` - local server returns 302; followRedirects=false with expectStatus 302 is ok; legacy JSON decodes to true.
- [ ] #89 **SSH banner preceded by other lines** - `Probe.swift` `Probe.sshVersion` and `ProbeRunner.ssh`: sshVersion picks first line with "SSH-" prefix; ssh loops receive, accumulating until an SSH- line is complete, 5s timeout or ~4 KB cap. Test: `Tests/VeltoTests/ProbeTests.swift` - sshVersion("Welcome\nSSH-2.0-OpenSSH_9\n") == "OpenSSH_9" style result; "hello\n" == nil.
- [ ] #37 **TLS expired shown as untrusted** - `Probe.swift` `ProbeRunner.tls`: read leaf notAfter before trust check and report "expired" (days<0) first; pass a CFError to SecTrustEvaluateWithError and put its localizedDescription in message. Test: `Tests/VeltoTests/ProbeTests.swift` - extract pure helper (expiry, trustFailed, now) -> Check; expired leaf plus failed trust yields label "expired" crit, not "untrusted".
- [ ] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [ ] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [ ] `swift build` passes
- [ ] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test

### Phase 9: Backup, import and Pulse

Dependencies: Phase 8 (also keeps #43 from Phase 2)

#58 and #116 are fixed in one `Backup.sources` change with one identity key; the rule from #43 (token-command sources import disabled) must survive it. #56 cleans import Keychain orphans and shares the url+orgID key flaw with #116; #57 is independent in `PulseImport`.

**Tasks**:
- [ ] #58 **Backup import duplicates per-machine sources** - `Notify.swift` `Backup.sources(from:existing:)`: for kinds with `!kind.needsURL` and one-per-machine (thisMac, claudePlan, chatGPTPlan) drop an incoming source when any existing or already-accepted source has the same kind. For other URL-less kinds compare identifying fields (dockerContext, repos, probes). Test: `Tests/VeltoTests/NotifyTests.swift` - existing [thisMac id A], import file with thisMac id B plus claudePlan: expect only claudePlan returned.
- [ ] #116 **Backup import drops sources sharing kind+URL** - `Notify.swift` `Backup.sources(from:existing:)`: remove the `endpoints.insert` inside the filter (no dedupe within one file); match existing by id or by whole source minus id (kind, url, orgID, repos, username, dockerContext, probes, queries). Optionally report skipped names. Test: `Tests/VeltoTests/NotifyTests.swift` - empty existing, two GitHub sources same URL, different repos: both returned; identical copy of existing is skipped.
- [ ] #56 **Pulse import leaks Keychain secrets of dropped duplicates** - `Monitor.swift` `Monitor.importFromPulse`: compute `added` first (key kind+url+orgID), then write `result.secrets[source.id]` only for added sources. Test: `Tests/VeltoTests/StoreTests.swift` - extract duplicate filter into a Core helper; with an existing url+orgID+kind match, the helper returns no sources so no secret id is kept; a different kind on same URL is kept.
- [ ] #57 **Pulse TOML stripComment mishandles literal strings and escaped quotes** - `Store.swift` `PulseImport.stripComment`: track the opening quote char (' or "), skip the char after a backslash inside basic strings, and treat # as a comment only outside any string. Test: `Tests/VeltoTests/StoreTests.swift` - `bearer_token = 'ab#cd'` yields `ab#cd`; `password = "a\"#b" # c` yields `a"#b`.
- [ ] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [ ] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [ ] `swift build` passes
- [ ] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test

### Phase 10: CLI and editor polish

Dependencies: Phase 9 (also needs #114 from Phase 3 for #15)

#14 first (argument normalisation and `done()`), then #65 and #15. #66 and #67 share the control channel (rebuilt in #2). #96 and #97 share the `SourceEditor` onChange/test handlers; #119 and #97 share `RemoteControl` `setSecret`. #110 moved to Phase 1.

**Tasks**:
- [ ] #14 **Read commands ignore unknown flags and --flag=value** - `Sources/VeltoCLI/main.swift` `args`/`option`/`case "status"`: normalise `--name=value` into two tokens at startup; call `done()` (Commands.swift) at the end of status, alerts, checks, history, refresh, doctor, open, version; accept `--json` on status; make unknown `--source` in alerts fail to stderr, exit 1. Test: `Tests/VeltoTests/ControlTests.swift` - extract arg normaliser; `["--format=json"]` becomes `["--format","json"]`; leftover `--sevrity` is rejected.
- [ ] #65 **history --source unknown name / rename** - `Sources/VeltoCLI/main.swift` `case "history"`: resolve `--source` via `findSource` against the config (id prefix too), filter on `HistoryEvent.sourceID`, fail with 'no source named' when none matches (fall back to stored name for removed sources). Test: `Tests/VeltoTests/HistoryTests.swift` - events sharing sourceID with differing names both match; unknown name errors.
- [ ] #15 **status plain prints 0 when unavailable/stale/offline; exit always 0** - `Sources/VeltoCore/Render.swift` `Render.plain`: use `Status` health and print `?` (like `compact`) for unavailable, stale, loading, offline; add documented exit codes to `status` in main.swift; `refresh` exits 1 if checkedAt unchanged; document in USAGE.md. Test: `Tests/VeltoTests/CoreTests.swift` - `Render.plain(nil)` is `?`, stale snapshot is `?`, healthy verified is `0`, 2 firing is `2`.
- [ ] #16 **xbar format emits SwiftBar-only sfimage** - `Sources/VeltoCore/Render.swift` `Render.xbar`: drop `sfimage` from the xbar title line, add `Render.swiftbar` plus `--format swiftbar` in main.swift keeping sfimage; quote `cli` in the Refresh row bash= param; USAGE.md use `command -v velto`. Test: `Tests/VeltoTests/CoreTests.swift` - xbar output has no `sfimage`; swiftbar has it; cli `/A B/velto` is quoted.
- [ ] #66 **Command sent while app starting is lost** - `Sources/VeltoCLI/Client.swift` `send`: when the app was already running, ping with short retries (as `launchApp` does) until answered before posting the real request, or resend with the same id. Test: `Tests/VeltoTests/ControlTests.swift` - extract a retry helper taking an injectable exchange closure; first two calls nil, third reply, request posted once ready.
- [ ] #67 **refresh returns result of an already-running check** - `Sources/VeltoCLI/main.swift` `case "refresh"` and `Sources/VeltoApp/Monitor.swift` `refresh`/`refreshQueued`: send refresh as a `Control.Command` whose reply is posted after the queued full check is applied, or add a round counter to `Snapshot` and wait for it to advance. Test: `Tests/VeltoTests/ControlTests.swift` - Control.Command refresh encodes/decodes; round counter round-trips in `StoreTests.swift`.
- [ ] #68 **--remove-repo ignores @branch entries, silent** - `Sources/VeltoCLI/Commands.swift` source edit `--remove-repo`: compare by `CIRepo.parse` path (and branch if argument has one) case-insensitively; fail 'no repo ...' when count unchanged, like `--remove-probe`. Test: `Tests/VeltoTests/CoreTests.swift` - extract matcher; `owner/other@release` removed by `owner/other`, `owner/typo` removes nothing and errors.
- [ ] #119 **getpass truncates secret at 128** - `Sources/VeltoCLI/Commands.swift` `readSecret`: replace `getpass` with termios: disable ECHO, read a line from stdin with no length cap, restore in all paths; print newline. Test: `Tests/VeltoTests/ControlTests.swift` - extract line reader over a pipe fd: a 300-char token returns all 300 chars, trimmed.
- [ ] #96 **Test result shown for stale values after edit** - `Sources/VeltoApp/SourceEditor.swift` `test()` (three editors: source, query, probe): store the Task, cancel it in the onChange that sets `testResult = nil`, and guard assignment with `if captured == self.source`. Test: `Tests/VeltoTests/CoreTests.swift` - pure helper `isCurrent(captured, current)` false after URL change; no UI test possible.
- [ ] #97 **Secret change does not trigger re-check** - `Sources/VeltoApp/SourceEditor.swift` `.onChange(of: secret)`: after `Secrets.write`, call a debounced Monitor refresh (the `pendingRefresh` path in Monitor.update) and `DefaultBranchCache.shared.clear(id)`; also clear it in the `RemoteControl` `.setSecret` case. Test: `Tests/VeltoTests/IntegrationTests.swift` - cache holds branch for id, clear(id), next lookup calls fetch again.
- [ ] #92 **Environment picker case duplicates, nondeterministic order** - `Sources/VeltoCore/Filter.swift` `AlertFilter.environments`: de-duplicate by lowercased key keeping first spelling, sort by `(lowercased, original)`. Test: `Tests/VeltoTests/NotifyTests.swift` line 17 - `environments(in:)` of prod, Prod, staging equals exactly `["prod","staging"]` (or deterministic spelling); drop the `|| count == 3` clause.
- [ ] #106 **Menu panel never returns activation** - `Sources/VeltoApp/MenuWindow.swift` `open`/`close`: record `NSWorkspace.shared.frontmostApplication` before `NSApp.activate`; in close, when no other Velto window is visible, call `NSApp.hide(nil)` or activate the recorded app. Test: `Tests/VeltoTests/CoreTests.swift` - none feasible (AppKit); verify manually: Ctrl-Opt-V then Esc returns typing to the editor.
- [ ] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [ ] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [ ] `swift build` passes
- [ ] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test

### Phase 11: Packaging, uninstaller and docs

Dependencies: Phase 10 (#117 also needs #6, #20, #56)

#81 first (affects installed users), then the script trio #41, #40, #38 in that order (`build-app.sh` carries the #81 plist change into the split-out bundle script). #117 and #13 use the cask stanza in Key Decision 3 plus `Casks/velto.rb` `caveats`. #39, #69, #70, #71 are doc and help fixes; #39 and #71 both edit `docs/USAGE.md` and `Commands.swift`.

**Tasks**:
- [ ] #81 **Info.plist lacks ATS entry, http:// sources fail in bundle** - `build-app.sh` Info.plist heredoc, `Fetcher.message(for:)`: add NSAppTransportSecurity/NSAllowsArbitraryLoads (or reject non-local http:// in editor/CLI/probe with a clear message); map URLError.appTransportSecurityRequiresSecureConnection to a short message. Add a bundle-level check in build script. Test: `Tests/VeltoTests/CoreTests.swift` - message(for: URLError(.appTransportSecurityRequiresSecureConnection)) returns the short ATS sentence, not generic text.
- [ ] #41 **build-release.sh reuses install script build-app.sh** - `build-release.sh` (line ~22), `build-app.sh` (lines 16, 44-49): split bundle assembly into `make-bundle.sh <out-dir>` with no pkill/ditto/open; build-release assembles under .build/; drop `2>/dev/null` on vtool or print failure message. Test: `new Tests/VeltoTests/ScriptTests.swift (reads the shell scripts as text)` - build-release.sh text contains no call to build-app.sh and no pkill; vtool lines have no 2>/dev/null.
- [ ] #40 **Failed build leaves VERSION/RELEASE_NOTES dirty** - `publish-release.sh` traps (lines 64, 81): replace INT-only trap with EXIT/ERR trap running `git checkout -- VERSION RELEASE_NOTES.md "$CASK"` until the release commit exists; optionally run `swift test` before bump. Test: `new Tests/VeltoTests/ScriptTests.swift (reads the shell scripts as text)` - script text has an EXIT/ERR trap restoring VERSION, and failing build-release stub leaves git status clean.
- [ ] #38 **publish-release.sh pushes cask before release asset exists** - `publish-release.sh` lines ~89-100: create the tag and `gh release create` first (or draft), then push the cask commit to main last; keep NOTES file or print its path in retry hint instead of `<notes>`. Test: `new Tests/VeltoTests/ScriptTests.swift (reads the shell scripts as text)` - shell-level check (bash -n plus grep) that "gh release create" appears before "git push -q origin main".
- [ ] #117 **Keychain items outlive source, method change and zap** - `Sources/VeltoApp/Monitor.swift` (`update` ~line 398, `duplicate` ~line 369), `Sources/VeltoApp/Secrets.swift` (`Secrets.delete`, new `Secrets.sweep(keeping:)`), `Sources/VeltoApp/WebhookKeychain.swift` (service `co.varell.velto.webhook`), `Casks/velto.rb`: (a) in `Monitor.update` delete the secret when the new auth method is `.none`/`.command` or the kind has no `authMethods`; (b) `duplicate` copies the secret only when the method uses one; (c) after a successful config load only (not after the #6 failure path) sweep items of both services whose account is not a configured source/webhook id; (d) Settings "Remove all data" action; (e) the cask zap script (Key Decision 3). Decide the pure part in Core as `Source.usesStoredSecret`. Test: `Tests/VeltoTests/CoreTests.swift` - `Source.usesStoredSecret` is false for auth `.none`/`.command` and for a kind without auth, true for `.bearer`; orphan-id helper returns only ids absent from the config.
- [ ] #13 **Uninstall leaves Claude statusLine pointing at the removed binary** - `Casks/velto.rb` (`zap` stanza, see Technical Key Decision 3) and `docs/USAGE.md` (Claude section near `velto claude connect`, ~line 303): the zap script runs `velto claude disconnect` before the app and the record file are removed; document "run `velto claude disconnect` before `brew uninstall`" in USAGE.md and README and as cask `caveats`. Do not put it in `uninstall`: that stanza also runs on `brew upgrade` and `reinstall` (only `:signal` is skipped), which would disconnect the status line on every upgrade. Test: `Tests/VeltoTests/ScriptTests.swift` (new) - `Casks/velto.rb` text contains `claude disconnect` inside the `zap` stanza and not inside an `uninstall` stanza; USAGE.md contains the disconnect-before-uninstall sentence.
- [ ] #100 **Translocated ZIP copy writes temporary path into Claude settings** - `SourceEditor.swift` `veltoPath` (~584), `connect()` (~642), xbar snippet (~973): detect "/AppTranslocation/" in Bundle.main.bundleURL.path, disable Connect/snippet with "Move Velto to Applications first"; add README note at ZIP install. Test: `Tests/VeltoTests/PlanTests.swift` - pure helper isTranslocated("/private/var/folders/x/T/AppTranslocation/U/d/Velto.app") is true; "/Applications/Velto.app" false.
- [ ] #39 **README/USAGE stale on release state, Waybar classes, settings listing, --format plain** - `README.md` Get Velto paragraph, `docs/USAGE.md` Waybar line (~330), `Commands.swift` `settingsCommand`/`preferenceKeys`: rewrite README for released v0.6.0; list all nine `Health` raw values; print launch-at-login row (SMAppService status) in text and --json; document `--format plain`. Test: `Tests/VeltoTests/ControlTests.swift` - settings --json output contains key "launch-at-login"; every Health case rawValue appears in USAGE.md.
- [ ] #69 **USAGE.md Sound, New marker, snoozed example wrong** - `docs/USAGE.md` lines 139,147,161 and `Notifier.swift` (reminder summary ~93-97, unreachable notice line 140, resolved notices): route all notices through `NotifySound.plays` with a severity (summary critical, unreachable warning, resolved info) or document silent ones; for New leave firstSeen nil when no activeAt (`Merge.swift` ~47); change example to "All sources healthy · 1 snoozed". Test: `Tests/VeltoTests/CoreTests.swift` - first check with alert lacking activeAt: isNew(now:) false; with NotifySound, reminder summary content plays for .critical.
- [ ] #70 **In-app help wrong: Healthchecks key link, CI hint, --watch-targets** - `Healthchecks.swift` `keyHelp` (drop "/projects/" suffix, link base URL), `GitHubActions.swift`/`GitLab.swift` `incompleteHint`+`isComplete` (return "Needs a URL" when baseURL nil), `GitHubActions.normalize` (use URLText.withScheme), `Commands.swift` help line 663 and line 434 (Prometheus only, reject other kinds). Test: `Tests/VeltoTests/IntegrationTests.swift` - GitHubActions.normalize("ghe.example.com/api/v3") == "https://ghe.example.com/api/v3"; Healthchecks keyHelp URL has no "/projects/" suffix.
- [ ] #71 **USAGE.md describes nonexistent output/options** - `docs/USAGE.md` lines 49,128-135,247, `Render.swift` (~70-85): show environment and dashboard link in `velto alerts`/rows or reduce table to filter-only; fix --group example to full names; add `--expect 200-299` to --probe parse (Commands.swift ~435) or document JSON-only `expectStatus`. Test: `Tests/VeltoTests/CoreTests.swift` - alerts --group output with 3 targets prints "postgres-02, postgres-03, postgres-04"; env label rendered if shown.
- [ ] Every task above lands with its named test in the same commit (Swift Testing, `Tests/VeltoTests`); the test fails before the change
- [ ] Update `docs/USAGE.md` / README where behaviour changes

**Automated Verification**:
- [ ] `swift build` passes
- [ ] `swift test` passes
- [ ] Each closed issue gets a comment naming the commit and the test

## Implementation Notes

During implementation, document user feedback, problems, and decisions here.

## References

- GitHub issues: `gh issue list --state open`
- Homebrew cask cookbook: https://docs.brew.sh/Cask-Cookbook#stanza-zap and `#stanza-uninstall`
