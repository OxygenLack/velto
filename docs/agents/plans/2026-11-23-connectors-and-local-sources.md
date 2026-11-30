---
date: 2026-11-23T20:13:15+00:00
git_commit: 9fccfc85ff79eddd445b448bec21644c84f40189
branch: main
topic: "Connectors and local sources: This Mac, Statuspage, uptime tools, PagerDuty, Docker, CI, ping and SSH probes"
tags: [plan, velto-core, integrations, source-editor, monitor, menu, probes]
status: draft
---

# PLAN: Connectors and local sources

Velto v0.4.0 reads five source kinds (Prometheus, Grafana Mimir, Grafana Alerting, Alertmanager, Probes). This plan adds the long tail from the roadmap of `docs/agents/plans/2026-11-17-alert-intelligence-and-signals.md:470`, plus an htop-style local source:

- **This Mac**: CPU, memory pressure, disk free, thermal state, battery as threshold checks
- **Statuspage** (Atlassian `summary.json`, covers GitHub, Cloudflare, OpenAI and hundreds more)
- **Uptime Kuma**, **Gatus**, **Healthchecks.io**
- **PagerDuty**
- **Docker** (CLI through the login shell)
- **GitHub Actions** and **GitLab** pipelines (failed default-branch runs as alerts)
- **Ping** and **SSH** probe kinds

Every addition maps onto the two shapes Velto already has: `Alert` ("something is firing") and `Check` ("a watched value with ok/warn/crit"). No new concept, no dashboards. Product promise from the previous plan still applies: **Know what changed. Know what matters. Know where to look.**

Out of scope, recorded in the roadmap at the end: Opsgenie (REST API shuts off 2027-04-05), Grafana OnCall (OSS archived 2026-03), Kubernetes (deferred by the user).

## Acceptance Criteria

- Every existing source kind, probe kind, CLI command and status-line format behaves exactly as in v0.4.0. Existing `config.json` and `snapshot.json` files still load.
- The source type picker is grouped into Alerting, Uptime, Incidents, CI and Local.
- **This Mac** reports CPU (average since the previous check; a 1 s sample on the first check), memory pressure (macOS levels), free space on `/`, thermal state and battery. Each check has an on/off switch; CPU, disk and battery have editable warn and crit thresholds. When CPU or memory pressure is in warn or crit, the check message names the top 3 processes. The battery check is absent on Macs without a battery, and low charge only counts while on battery power.
- **Probes** gain **Ping** (3 ICMP echo requests without root: any loss warns, all lost is crit) and **SSH** (crit without an `SSH-` banner within 5 s; healthy shows the server version and latency).
- **Statuspage**: each unresolved incident is an alert (impact `critical`/`major` → critical, `minor` → warning, `none` → info) that opens the incident's shortlink. A non-group component in `partial_outage` or `major_outage` that no incident lists is an alert too. Maintenance is ignored.
- **Uptime Kuma** (`/metrics`, API key): monitors with status 0 are critical, 2 (pending) are warnings, 1 and 3 (maintenance) and `group` monitors are ignored.
- **Gatus** (`/api/v1/endpoints/statuses`, none or basic auth): an endpoint whose newest result has `success: false` is a critical alert.
- **Healthchecks.io** (`/api/v3/checks/`, `X-Api-Key`, read-only keys work): `down` is critical, `grace` is a warning, `new`, `up`, `paused` are ignored. Defaults to `https://healthchecks.io`, works with self-hosted.
- **PagerDuty**: triggered and acknowledged incidents. Triggered high urgency is critical, triggered low urgency is a warning, acknowledged is info.
- **Docker** (`docker ps` through the login shell, optional context): running containers marked `(unhealthy)`, `restarting` and `dead` containers are critical. A container exited with a non-zero code is critical only when it carries a Compose project label or a restart policy other than `no`. A missing CLI shows the source offline with `docker not found`; a stopped daemon with `Docker isn't running`.
- **GitHub Actions** and **GitLab**: for each watched `owner/repo` (optional `@branch`, default branch otherwise), the latest completed, non-cancelled run of each workflow (GitHub) or the latest finished pipeline (GitLab) that failed is a critical alert that opens the run. Fixing the build resolves it.
- A new **API key** authentication method stores its key in the Keychain, and each kind that offers it sends it the way that service expects.
- Kinds offer only the auth methods they support. Kinds with none (Statuspage, This Mac, Docker, Probes) hide the Authentication section.
- **Seamless setup:** a new source needs as few fields as possible.
  - **Add Source** lists **Suggested** sources Velto detected on this Mac. This Mac always appears; Docker appears when a `docker` CLI is found; GitHub Actions appears when `gh` is logged in; GitLab appears when `glab` has a token. Choosing one creates a working source with nothing to type.
  - With no sources yet, the empty state offers the same suggestions as one-click buttons.
  - Status page has a **Presets** menu (GitHub, Cloudflare, OpenAI, Claude, Atlassian, Vercel, DigitalOcean, Discord, npm, Docker) that fills name and URL.
  - CI sources offer **Add from your repositories**: a checklist of the user's 30 most recently active repos, so nobody types `owner/repo`.
  - Every URL and repo field accepts whatever the user pastes: a full page URL, a trailing slash, a GitHub/GitLab repo URL, or a status page URL with a path. Velto normalizes it.
  - Every API key field has a **Get a key** link to the service's key page and one sentence on the permission to pick.
  - The editor shows the source's live state under the title (`Connected · 2 firing`, or the error) after each automatic re-check, so testing is never a required step.
- `swift run VeltoChecks` covers every new parser, state rule and URL builder. `docs/USAGE.md`, `README.md` and `RELEASE_NOTES.md` are updated in the phase that ships each feature.

## Technical Key Decisions and Tradeoffs

1. **`Integration` protocol first; the five existing kinds move onto it with no behavior change.**
   - Why: a new kind currently means edits to about six `switch kind` sites (`Fetch.swift:35`, `Fetch.swift:201`, `SourceEditor.swift:206`, `SourceEditor.swift:215`, `MainWindow.swift:857`, `MainWindow.swift:895`, `MenuView.swift:231`). Eight more kinds would scatter every phase across the app.
   - Impact: `SourceKind` stays the on-disk enum (raw values unchanged). `SourceKind.integration` returns the integration that owns label, group, URL handling, auth options and `fetch`. UI branches on integration properties (`needsURL`, `checksOnly`, `authMethods`), never on concrete kinds, except for kind-specific editor sections.

2. **Pure parsers in VeltoCore, I/O at the edge.**
   - Why: matches `AlertParser` (`Fetch.swift:112`). Every parser takes `Data` or `String` and returns `[Alert]` or `[Check]`, so `VeltoChecks` covers it without a network.
   - Impact: each integration file has a `parse…` static function plus a thin `fetch`.

3. **One process runner in VeltoCore: `Shell.run`.**
   - Why: This Mac needs `/bin/ps`, Docker needs the login shell (menu bar apps start without the user's PATH), and token commands already use the login shell (`Secrets.swift:49`).
   - Impact: `Secrets.run` becomes a call to `Shell.run(loginShell: true)`. Same 20 s timeout and first-stderr-line error detail.

4. **`AuthMethod.apiKey`: the header style is fixed per integration, not user-configurable.**
   - Why: refines the roadmap's "configurable header and prefix". Every supported service has exactly one correct style, so a free-form header field is just a way to get it wrong.
   - Impact: Uptime Kuma → `Authorization: Basic base64(":key")`; Healthchecks.io → `X-Api-Key: key`; PagerDuty → `Authorization: Token token=key`; GitLab → `PRIVATE-TOKEN: key`. `Integration.authorize(apiKey:request:)` applies it.

5. **This Mac CPU is the average since the previous check.**
   - Why: a 30 s window absorbs compile spikes, so only sustained load fires and notifies. No consecutive-sample bookkeeping needed.
   - Impact: an in-process `CPUSampler` actor keeps the last `host_statistics` tick counts. The first check samples for 1 s.

6. **Memory pressure and thermal state use macOS's own levels, not thresholds.**
   - Why: `kern.memorystatus_vm_pressure_level` (1 normal, 2 warn, 4 critical) and `ProcessInfo.thermalState` are what Activity Monitor and the system act on. A "% used" number on macOS is misleading because of compression and cache.
   - Impact: those two checks have a switch only.

7. **Docker through `docker ps -a --no-trunc --format '{{json .}}'` in the login shell.**
   - Why: works with Docker Desktop, OrbStack, Colima and Podman's shim, and with remote hosts through `docker context`, with no socket discovery.
   - Impact: requires the `docker` CLI. Restart policies are not in `ps` output, so exited non-zero containers without a Compose label get one batched `docker inspect` call. Healthy hosts never pay for it.

8. **Uptime Kuma through `/metrics`, not a status page.**
   - Why: covers every monitor, not only those on a published page, and is not cached for 60 s.
   - Impact: needs Kuma 1.21 or later. A small Prometheus exposition-format line parser (`monitor_status{…} 0`). Docs warn that creating the first Kuma API key permanently disables basic auth on `/metrics`.

9. **CI: one source per host, a list of repos.** `owner/repo` or `group/sub/project` with an optional `@branch`. The default branch is fetched once per app run and cached in memory.
   - Why: one token per host, and one request per repo per check after the first.
   - Impact: GitHub requires a token (anonymous limit is 60 requests/hour). 10 repos at the 30 s default is 1,200 requests/hour, inside GitHub's 5,000. `gh auth token` works as a token command. GitHub Enterprise and self-hosted GitLab work through the URL field.

10. **Statuspage incidents first, components as backup.**
    - Why: the incident title ("Actions runs delayed") is what people need; components catch the minutes before a vendor writes the incident.
    - Impact: component alerts are skipped when an open incident lists that component, and group components are skipped because their children already report.

11. **Gatus: basic auth only.**
    - Why: Gatus offers basic or OIDC; OIDC needs a browser login flow a menu bar poller can't do.
    - Impact: documented as a limitation.

12. **Zero-config first: detect, suggest, prefill, normalize.**
    - Why: the user asked that setup take almost no work. Most fields are knowable: the CLI logins already exist, the vendor URLs are fixed, and a pasted URL contains the repo path.
    - Impact: `Integration` gains `normalize(_ url: String) -> String`, `keyHelp: (url: String, text: String)?` and `static func suggestion() async -> Source?`. A `Suggestions` helper runs every integration's `suggestion()` concurrently (each capped at 3 s) when the Add Source menu or the empty state opens, and never during polling. Detection only reads (`gh auth token`, `glab config get token`, `docker version`). Nothing is added without a click.

## Current State

```
Monitor.refresh (every refreshSeconds, Monitor.swift:73)
  └─ per complete Source: NetworkGate → Secrets.credentials → Fetcher.fetch (Fetch.swift:201)
        ├─ kind == .probes → ProbeRunner.run (Probe.swift:122) → [Check]
        └─ otherwise       → alerts(alertsURL) + targetCheck + queryChecks
                                   ↓
                        SourceResult { alerts, checks }   (Check.swift:152)
                                   ↓
              SnapshotMerge → snapshot.json → MenuView, MainWindow, velto CLI
```

- `SourceKind` (`Model.swift:3`): `prometheus, mimir, grafana, alertmanager, probes`, with `label`, `canSilence`, `usesTenant`.
- `Source` (`Model.swift:37`): one flat struct for every kind. Every field is optional on disk (`init(from:)`, `Model.swift:73`).
- URL handling: `Source.alertsURL()` (`Fetch.swift:35`), `isComplete` (`Fetch.swift:82`), `authorize` (`Fetch.swift:98`).
- Auth: `AuthMethod` (`Model.swift:23`) `none, bearer, command, basic`; secrets in the Keychain per source id (`Secrets.swift`); token commands run through `zsh -lc` (`Secrets.swift:49`).
- Editor: `SourceEditor` (`SourceEditor.swift:6`) branches on `source.kind` for URL, tenant, probes, auth, pinned queries, dashboard link, Test Connection. `ProbeEditor` (`SourceEditor.swift:301`) lists probes.
- Probes-only behavior is special-cased by `kind != .probes` in `MenuView.swift:231,237` and `MainWindow.swift:857,895,896`.
- Tests: `Checks/main.swift`, plain preconditions run by `swift run VeltoChecks`. A local TCP `listener()` helper exists (`Checks/main.swift:517`).
- The app is ad-hoc signed and **not sandboxed** (`build-app.sh:39`), so `Process`, the Docker CLI and unprivileged ICMP sockets need no entitlements.

## Desired End State

```
Monitor.refresh
  └─ per Source: NetworkGate → Secrets.credentials → Fetcher.fetch
                                                       │
                                     source.kind.integration.fetch(source, credentials)
        ┌──────────────┬──────────────┬───────────────┼──────────────┬──────────────┬──────────────┐
   Ruler/AM (4)     Probes        ThisMac       Statuspage     UptimeKuma     Gatus        Healthchecks
                  +ping +ssh    (sysctl, IOKit,                (/metrics)
                                 ps via Shell)
   PagerDuty        Docker (docker CLI via Shell, login shell)   GitHubActions   GitLab
                                                       │
                                            SourceResult { alerts, checks }
```

Source type picker:

```
Type  [ Prometheus            ▾ ]
      ┌─────────────────────────┐
      │ ALERTING                │
      │   Prometheus            │
      │   Grafana Mimir         │
      │   Grafana Alerting      │
      │   Alertmanager          │
      │ UPTIME                  │
      │   Probes                │
      │   Uptime Kuma           │
      │   Gatus                 │
      │   Healthchecks.io       │
      │   Status page           │
      │ INCIDENTS               │
      │   PagerDuty             │
      │ CI                      │
      │   GitHub Actions        │
      │   GitLab                │
      │ LOCAL                   │
      │   This Mac              │
      │   Docker                │
      └─────────────────────────┘
```

Add Source menu (Sources page) with detected suggestions:

```
[+ Add Source ▾]
┌──────────────────────────────────────────┐
│ SUGGESTED                                │
│   This Mac                               │
│   Docker · OrbStack                      │
│   GitHub Actions · signed in as mfox     │
├──────────────────────────────────────────┤
│   Status page          ▸ GitHub          │
│                          Cloudflare      │
│                          OpenAI  …       │
│   Other source…                          │
└──────────────────────────────────────────┘
```

Empty state with no sources:

```
            No sources yet
   Velto found these on your Mac. One click each.

   [ This Mac ]  [ Docker ]  [ GitHub Actions ]

   Or add Prometheus, Grafana, a status page and more →
```

Editor header with live state (replaces "Test first" as the way to know it works):

```
‹  GitHub status
   Status page · Connected · 1 firing · checked 4s ago
```

Key field with help:

```
  API key   [••••••••••••••]
            Stored in your Keychain. Get a key ↗ (choose "Read-only")
```

This Mac editor section:

```
This Mac ─────────────────────────────────────────────────────────
  CPU               [on ]   bad above   warn [ 85 ]  crit [ 95 ]  %
  Memory pressure   [on ]   macOS levels (warning, critical)
  Disk free  (/)    [on ]   bad below   warn [ 15 ]  crit [  5 ]  %
  Thermal state     [on ]   macOS levels (serious, critical)
  Battery           [on ]   bad below   warn [ 20 ]  crit [ 10 ]  %
  CPU is the average since the previous check. Battery charge only
  counts on battery power.
```

This Mac in the menu (checks-only kind, like Probes):

```
This Mac                                        ● 1
  CPU                97 %                  ● crit
     Top: Xcode 180% · Safari 45% · mds_stores 30%
  Memory pressure    normal                ●
  Disk free          212 GB · 23 %         ●
  Thermal state      nominal               ●
  Battery            81 % · charging       ●
```

CI editor section (GitHub Actions and GitLab share it):

```
Repositories ─────────────────────────────────────────────────────
  [ varell-co/velto              ]  [🗑]
  [ varell-co/site@release       ]  [🗑]
  [+ Add Repository]   [Add from your repositories ▾]
  Paste a repo URL or owner/repo, optionally @branch.

  Add from your repositories ▾
  ┌──────────────────────────────────┐
  │ ☑ varell-co/velto      pushed 2h │
  │ ☐ varell-co/site       pushed 1d │
  │ ☐ mfox/dotfiles        pushed 3d │
  │                      [ Add 1 ]   │
  └──────────────────────────────────┘
```

Docker editor section:

```
Docker ───────────────────────────────────────────────────────────
  Context   [ Optional, e.g. orbstack ]
  Runs `docker ps` in your login shell. Leave empty for the current context.
```

## Abstractions and Code Reuse

- `Sources/VeltoCore`
  - `Integrations/Integration.swift` – new
    - `protocol Integration` – `kind`, `group`, `label`, `needsURL`, `defaultURL`, `urlPrompt`, `checksOnly`, `authMethods`, `endpoint(for:) -> URL?`, `isComplete(_:)`, `authorize(apiKey:request:)` (default: bearer), `fetch(_:credentials:) async throws -> SourceResult`
    - `enum IntegrationGroup` – `alerting, uptime, incidents, ci, local` with labels
    - `extension SourceKind` – `integration`, forwards `group`, `needsURL`, `checksOnly`, `authMethods`, `defaultURL`
  - `Integrations/Ruler.swift` – Prometheus and Mimir (alerts, targets, pinned queries), moved from `Fetcher.fetch`, `alertsURL`
  - `Integrations/Alertmanager.swift` – Grafana Alerting and Alertmanager, moved
  - `Integrations/Probes.swift` – wraps `ProbeRunner`
  - `Integrations/ThisMac.swift`, `Statuspage.swift`, `UptimeKuma.swift`, `Gatus.swift`, `Healthchecks.swift`, `PagerDuty.swift`, `Docker.swift`, `GitHubActions.swift`, `GitLab.swift` – one per phase
  - `Shell.swift` – new `Shell.run(_ arguments: [String], loginShell: Bool, timeout: TimeInterval) async throws -> String`, moved from `Secrets.run`
  - `Model.swift` – `SourceKind` new cases; `AuthMethod.apiKey`; `Source` gains `thisMac: ThisMacSettings`, `repos: [String]`, `dockerContext: String` (all `decodeIfPresent`); `displayName` uses the integration's default name
  - `Fetch.swift` – `Fetcher.fetch` dispatches to the integration; `alertsURL`, `isComplete`, `authorize` delegate; `FetchError` gains `.notInstalled(String)` and `.unavailable(String)`
  - `Probe.swift` – `Kind.ping`, `Kind.ssh`; `ProbeRunner.ping`, `ProbeRunner.ssh`; pure `Probe.pingState(sent:received:)`, `Probe.sshVersion(banner:)`
  - `Check.swift` – reused as is (`Check`, `CheckState`, `PinnedQuery.Unit.format`)
- `Sources/VeltoApp`
  - `SourceEditor.swift` – grouped type picker; sections driven by integration properties; new `ThisMacEditor`, `RepoListEditor`, Docker context row; auth picker filtered to `authMethods`; `apiKey` field
  - `Secrets.swift` – `run` delegates to `Shell.run`; `credentials` handles `.apiKey`
  - `Monitor.swift` – `test(_ source:)` returns `SourceResult` via `Fetcher.fetch` so Docker, Statuspage etc. test the real path
  - `MenuView.swift`, `MainWindow.swift` – `kind != .probes` becomes `!kind.checksOnly` / `kind.needsURL`
- `Sources/VeltoCLI/main.swift` – `doctor` prints the URL only when `kind.needsURL`
- `Checks/main.swift` – new `checkIntegrations`, `checkThisMac`, `checkStatuspage`, `checkUptime`, `checkPagerDuty`, `checkDocker`, `checkCI`; `checkProbes` extended

## Logging & Observability

No logging framework exists; errors surface as the source's `error` string (menu, window, `velto doctor`) and as `Check.message`. New error strings, all short and secret-free:

```
velto doctor
  Docker · Docker     docker not found · install Docker or OrbStack
  CI      · GitHub    404 Not found · varell-co/velto: check the name and token scope
  Kuma    · Uptime    401 Unauthorized · check the API key
  Mac     · This Mac  (no error; checks carry their own state)
```

Per-repo CI failures (404, missing default branch) become an `unknown` check named after the repo, like a broken pinned query, so one bad repo doesn't take the whole source offline.

## Implementation

### Phase 1: Integration protocol and grouped type picker

Dependencies: None

Move the five existing kinds behind `Integration` without changing behavior, and group the picker. Every later phase then adds one integration file plus its editor section.

**Tasks**:
- [x] Add `Sources/VeltoCore/Integrations/Integration.swift` with `protocol Integration`, `IntegrationGroup`, and `SourceKind.integration` plus forwarding properties (`group`, `needsURL`, `checksOnly`, `authMethods`, `defaultURL`, `urlPrompt`).
  ```swift
  public protocol Integration: Sendable {
      static var group: IntegrationGroup { get }
      static var needsURL: Bool { get }          // false: Probes, This Mac, Docker
      static var defaultURL: String? { get }     // prefilled: PagerDuty, Healthchecks.io, GitHub, GitLab
      static var urlPrompt: String { get }
      static var checksOnly: Bool { get }        // true: Probes, This Mac
      static var incompleteHint: String { get }  // "Needs a URL" by default, "Needs a probe" for Probes
      static var authMethods: [AuthMethod] { get } // empty hides the Authentication section
      static func endpoint(for source: Source) -> URL?
      static func isComplete(_ source: Source) -> Bool
      static func authorize(apiKey: String, _ request: inout URLRequest)
      static func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult
      // Seamless setup (decision 12). Defaults: identity, nil, nil.
      static func normalize(_ url: String) -> String
      static var keyHelp: (url: String, text: String)? { get }
      static func suggestion() async -> Source?
  }
  ```
- [x] Add `Sources/VeltoCore/Suggestions.swift`: `Suggestions.detect() async -> [Source]` runs every integration's `suggestion()` in a task group, each wrapped in a 3 s timeout, and drops kinds the config already has a source of (same kind and, for URL kinds, same normalized URL). Phase 1 ships it with no integration returning a suggestion yet.
- [x] `MainWindow.swift`: **Add Source** becomes a menu: a **Suggested** section from `Suggestions.detect()` (loaded when the menu or Sources page appears, shown as soon as ready), then "Other source…" (today's behavior). The empty Sources state shows the suggestions as buttons above the existing call to action. Choosing a suggestion appends the prefilled `Source` and opens its editor.
- [x] `SourceEditor.swift`: under the title, show the live state from `monitor.snapshot` for this source: `Connected · N firing · checked Xs ago`, `Checking…`, or the error in the critical color. The URL field runs `integration.normalize` on submit and when focus leaves. Key fields render `keyHelp` as a link plus text.
- [x] Ruler and Alertmanager `normalize`: strip trailing slashes, a pasted `/api/v1/alerts`, `/alerting/list` or `/graph` suffix, and whitespace. (Today's `alertsURL` already tolerates trailing slashes and `/prometheus`; normalize makes the saved value clean.)
- [x] Add `Integrations/Ruler.swift` (Prometheus, Mimir) and `Integrations/Alertmanager.swift` (Grafana Alerting, Alertmanager) by moving the bodies of `Fetcher.fetch`, `alertsURL`, `targetCheck` and `queryChecks` for those kinds. Keep `Source.alertsURL()`, `prometheusAPI`, `queryURL`, `alertmanagerBase` as public API (silences and tests use them).
- [x] Add `Integrations/Probes.swift` wrapping `ProbeRunner.run`.
- [x] `Fetch.swift`: `Fetcher.fetch` calls `source.kind.integration.fetch`; `Source.isComplete` calls `integration.isComplete`; `Source.authorize` gets a `.apiKey` case that calls `integration.authorize(apiKey:)` (the case is added with `AuthMethod.apiKey` in Phase 5; until then the switch is unchanged).
- [x] `Model.swift`: `Source.displayName` falls back to the kind label for kinds without a URL, instead of the hardcoded `"Probes"`.
- [x] `SourceEditor.swift`: type picker uses `Section(group.label)` per `IntegrationGroup` in `IntegrationGroup.allCases` order. Replace `source.kind != .probes` with `source.kind.needsURL` (URL row, Dashboard link) and `!source.kind.checksOnly` (Test Connection). Show Authentication only when `authMethods` is non-empty and filter the picker to it. When the kind changes and `source.auth` is not in the new kind's `authMethods`, set it to the first one (or `.none`). When the kind changes and `url` is empty, prefill `defaultURL`. `urlPrompt` comes from the integration.
- [x] `MenuView.swift:231,237` and `MainWindow.swift:857,895,896`: use `checksOnly` and `needsURL` instead of `.probes`. The "Needs a probe" label stays for Probes via a `incompleteHint` integration property (`"Needs a URL"` default).
- [x] `Monitor.test(_ source:)`: return `Result<SourceResult, Error>` from `Fetcher.fetch`; `SourceEditor.test()` shows `Connected · N firing` from `alerts.count + checks.filter(\.state.isBreach).count`.
- [x] `Sources/VeltoCLI/main.swift:174`: print the URL only when `kind.needsURL`.
- [x] `Checks/main.swift`: add `checkIntegrations()`: Ruler `normalize` cases (`https://prom.example.com/api/v1/alerts` → `https://prom.example.com`, `https://g.example.com/alerting/list/` → `https://g.example.com`); `Suggestions.detect()` filters a suggestion whose kind and URL already exist; every `SourceKind` maps to an integration whose `kind` matches; `SourceKind.allCases` raw values are unchanged (`["prometheus","mimir","grafana","alertmanager","probes"]` prefix); every group has at least one kind; `authMethods` for the four alerting kinds is `[.none, .bearer, .command, .basic]`; Probes is `checksOnly` and `!needsURL`.

**Automated Verification**:
- [x] `swift build` succeeds with no new warnings.
- [x] `swift run VeltoChecks` passes, including all pre-existing checks unchanged (proves no behavior change for URLs, auth headers, parsing, probes).
- [x] `checkIntegrations()` passes.

**Manual Verification**:
- [ ] `bash build-app.sh`; open Sources → Add Source: the Type picker shows section headers, and an existing Prometheus source still checks and shows its alerts. Paste `https://prometheus.example.com/api/v1/alerts` into a new source's URL: it saves as `https://prometheus.example.com`. The editor header shows the live state without pressing Test.

### Phase 2: This Mac source

Dependencies: Phase 1

**Tasks**:
- [x] Add `Sources/VeltoCore/Shell.swift`: `Shell.run(_ arguments: [String], loginShell: Bool, timeout: TimeInterval = 20) async throws -> String`. Login shell runs `/bin/zsh -lc <joined command>`; otherwise `arguments[0]` is the executable path. Errors: exit 127 or "command not found" in stderr → `FetchError.notInstalled(name)`; timeout → `FetchError.unavailable("<name> timed out after <n>s")`; other non-zero → `FetchError.unavailable` with the exit code and the first stderr line, capped at 120 chars. Add both `FetchError` cases here; their `errorDescription` is the associated text.
- [x] `Secrets.run` delegates to `Shell.run([command], loginShell: true)` and keeps its current error texts ("Token command is empty", "Token command failed (exit N): …", "Token command timed out after 20s").
- [x] `Model.swift`: `SourceKind.thisMac` (label "This Mac"); `MetricSetting { enabled: Bool, warn: Double?, crit: Double? }`; `ThisMacSettings` (Codable, every field `decodeIfPresent`): `cpu = MetricSetting(true, 85, 95)`, `memory: Bool = true`, `disk = MetricSetting(true, 15, 5)`, `thermal: Bool = true`, `battery = MetricSetting(true, 20, 10)`. CPU is bad above; disk and battery are bad below, reusing `PinnedQuery`'s strictly-past rule. `Source.thisMac: ThisMacSettings`.
- [x] `Integrations/ThisMac.swift`: `group .local`, `needsURL false`, `checksOnly true`, `authMethods []`, `isComplete` true when any metric is on. Readers:
  - CPU: `host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, …)` ticks; `CPUSampler` actor stores the previous sample; first call sleeps 1 s and samples twice. Value = busy ticks / total ticks × 100.
  - Memory: `sysctlbyname("kern.memorystatus_vm_pressure_level")` → 1 ok "normal", 2 warn "warning", 4 crit "critical", other → unknown.
  - Disk: `URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])` → percent free; display `"212 GB · 23 %"` with `PinnedQuery.Unit.bytes.format`.
  - Thermal: `ProcessInfo.processInfo.thermalState` → nominal/fair ok, serious warn, critical crit.
  - Battery: `IOPSCopyPowerSourcesInfo` / `IOPSGetPowerSourceDescription` (`import IOKit.ps`): no internal battery → no check. Charge % against thresholds only when `kIOPSPowerSourceStateKey == kIOPSBatteryPowerValue`; on AC the check is ok with display `"81 % · charging"` or `"100 % · on power"`. `kIOPSBatteryHealthKey == "Poor"` → warn with message "Service recommended".
  - Top processes: when CPU or memory is warn/crit, `Shell.run(["/bin/ps", "-Aceo", "pcpu,rss,comm", "-r"], loginShell: false, timeout: 5)` for CPU (`-m` instead of `-r` for memory); first 3 rows into the check message `"Top: Xcode 180% · Safari 45% · mds_stores 30%"` (memory: `"Top: Xcode 3.2 GB · …"`). A failing `ps` leaves the message empty.
- [x] Pure, testable functions in `ThisMac`: `cpuPercent(previous:current:)`, `pressureState(_ level: Int)`, `thermalCheck(_ state:)`, `batteryCheck(charge:onBattery:health:settings:)`, `diskCheck(available:total:settings:)`, `topProcesses(psOutput:by:)`.
- [x] `SourceEditor.swift`: `ThisMacEditor` section (mockup above) reusing `ThresholdField` and `Toggle(.switch)`; hides URL, auth, pinned queries, Dashboard link, Test Connection, "Only check when" stays.
- [x] New sources of kind This Mac get name "This Mac" when the name is empty (via `displayName`).
- [x] `ThisMac.suggestion()` always returns a default This Mac source (unless one exists), so it is the first Suggested entry and the first empty-state button. It needs zero fields.
- [x] `Checks/main.swift`: `checkThisMac()`: CPU percent from two tick samples (including counter wraparound producing no negative value); pressure levels 1/2/4/other; thermal mapping; battery thresholds only on battery power, ok on AC, Poor health warns; disk percent and display; `topProcesses` parses `ps` output with spaces in command names and returns 3 rows; sparse `ThisMacSettings` JSON `{}` decodes to defaults; a live `ThisMac.fetch` returns CPU, memory, disk and thermal checks with no `unknown` state on the build machine.
- [x] `docs/USAGE.md`: "This Mac" section (checks, thresholds, CPU averaging, battery rule). `README.md`: one sentence under "Watch your own metrics". `RELEASE_NOTES.md`: open a `# Velto v0.5.0` section with the This Mac line.

**Automated Verification**:
- [x] `swift build` succeeds.
- [x] `swift run VeltoChecks` passes, including `checkThisMac()` and unchanged token-command checks.

**Manual Verification**:
- [ ] With no sources, the empty state shows a This Mac button; one click adds it and the menu shows five (or four on a desktop) check rows with live values. Set CPU warn to 1: within two refreshes CPU turns warn and its message lists three processes; the badge counts it.

### Phase 3: Ping and SSH probes

Dependencies: Phase 1

**Tasks**:
- [x] `Probe.Kind`: add `ping` ("Ping", placeholder `"192.168.1.1"`) and `ssh` ("SSH", placeholder `"host.example.com:22"`).
- [x] `ProbeRunner.ping`: resolve the host (reuse the `getaddrinfo` code from `dns`), open `socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)` (or `AF_INET6`/`IPPROTO_ICMPV6`), send 3 echo requests 200 ms apart with a computed checksum, wait up to 1 s each. **Gotcha:** on macOS the received IPv4 datagram includes the IP header; skip `(ip_vhl & 0x0f) * 4` bytes before reading the ICMP header. Match replies by identifier and sequence. Display `"12 ms · 0% loss"` (average RTT of replies), value = average ms. `socket` failing → unknown with the `strerror` text.
- [x] Pure `Probe.pingState(sent:received:) -> CheckState`: all received ok, some lost warn, none received crit.
- [x] `ProbeRunner.ssh`: `hostAndPort(target, defaultPort: 22)`, `NWConnection` TCP, `receive(minimumIncompleteLength: 1, maximumLength: 256)` within 5 s. Pure `Probe.sshVersion(banner:) -> String?` returns the software part of `SSH-2.0-OpenSSH_9.6p1 Ubuntu-3` (`"OpenSSH_9.6p1"`), nil without an `SSH-` prefix. Display `"OpenSSH_9.6p1 · 14 ms"`; no banner → crit `"no banner"`; closed → crit `"closed"`.
- [x] `Checks/main.swift` `checkProbes()`: `pingState` table; `sshVersion` for OpenSSH, Dropbear, a non-SSH banner, empty input; live ping of `127.0.0.1` is ok with 0% loss; SSH against a local listener that writes `SSH-2.0-VeltoTest\r\n` on accept (new `bannerListener()` helper on a background thread) is ok with display prefix `"VeltoTest · "`; SSH against the plain `listener()` that never writes is crit `"no banner"`.
- [x] `docs/USAGE.md`: add Ping and SSH to the probes list. `RELEASE_NOTES.md`: v0.5.0 line.

**Automated Verification**:
- [x] `swift run VeltoChecks` passes, including the new ping and SSH checks.

**Manual Verification**:
- [ ] In a Probes source, add Ping to your router and SSH to a real host; both Test buttons show a latency, and the SSH one shows the server version.

### Phase 4: Statuspage source

Dependencies: Phase 1

**Tasks**:
- [x] `SourceKind.statuspage` (label "Status page"), `Integrations/Statuspage.swift`: `group .uptime`, `authMethods []`, `urlPrompt "https://www.githubstatus.com"`, `endpoint` = base + `/api/v2/summary.json`.
- [x] `Statuspage.parse(_ data: Data) throws -> [Alert]`: decode `incidents[]` (`id`, `name`, `status`, `impact`, `created_at`, `shortlink`, `incident_updates[0].body`, `components[].id`) and `components[]` (`id`, `name`, `status`, `group`). Skip incidents with status `resolved` or `postmortem`. Incident alert: id `"sp:<id>"`, name = incident name, severity by impact (`critical`/`major` → critical, `minor` → warning, `none` → info), `severityLabel` = impact, target = names of affected components joined by `", "` (nil if none), summary = latest update body capped at 200 chars, `activeAt` = `created_at`, url = `shortlink`. Component alert for `partial_outage`/`major_outage` when `group != true` and no included incident lists it: id `"sp:c:<id>"`, name `"<component> · Major outage"` / `"· Partial outage"`, severity critical / warning. Ignore `under_maintenance`, `degraded_performance` and `scheduled_maintenances`. Sorted with `AlertParser.order`.
- [x] `Statuspage.presets: [(name: String, url: String)]`: GitHub `https://www.githubstatus.com`, Cloudflare `https://www.cloudflarestatus.com`, OpenAI `https://status.openai.com`, Claude `https://status.claude.com`, Atlassian `https://status.atlassian.com`, Vercel `https://www.vercel-status.com`, DigitalOcean `https://status.digitalocean.com`, Discord `https://discordstatus.com`, npm `https://status.npmjs.org`, Docker `https://www.dockerstatus.com` (all answered `summary.json` with 200 on 2026-11-23). Shown as a submenu under Add Source and as a **Presets** menu in the editor; choosing one sets name and URL.
- [x] `Statuspage.normalize`: keep scheme and host only, so `https://www.githubstatus.com/incidents/abc123` and `…/api/v2/summary.json` both become `https://www.githubstatus.com`. A bare host gets `https://`.
- [x] Editor: URL row and Presets menu only.
- [x] `Checks/main.swift` `checkStatuspage()`: fixture with one major incident, one resolved incident, a `major_outage` component covered by the incident, a `partial_outage` component not covered, a group component in outage, a `degraded_performance` component → exactly two alerts (incident critical, uncovered component warning), ids stable, shortlink as url, endpoint URL with and without trailing slash; `normalize` of an incident URL, a `summary.json` URL and a bare host.
- [x] `VELTO_NET=1` block: every preset's `summary.json` decodes through `Statuspage.parse` (catches a vendor leaving Statuspage).
- [x] `docs/USAGE.md` Sources table row; `README.md` mention; `RELEASE_NOTES.md` line.

**Automated Verification**:
- [x] `swift run VeltoChecks` passes, including `checkStatuspage()`.
- [x] `VELTO_NET=1 swift run VeltoChecks` fetches `https://www.githubstatus.com` through `Statuspage.fetch` and asserts it returns without throwing (extends the existing `VELTO_NET` block at the end of `Checks/main.swift`).

### Phase 5: Uptime sources and API key auth

Dependencies: Phase 1

**Tasks**:
- [x] `AuthMethod.apiKey` (label "API key"), secret in the Keychain like `bearer`. `Secrets.credentials`: `.apiKey` → `Credentials(token: read(id))`. `Source.authorize`: `.apiKey` → `kind.integration.authorize(apiKey:_:)`. Protocol default sets `Authorization: Bearer <key>`. Editor shows a `SecureField` "API key, stored in your Keychain".
- [x] `SourceKind.uptimeKuma` ("Uptime Kuma"), `Integrations/UptimeKuma.swift`: `group .uptime`, `authMethods [.apiKey]`, `endpoint` base + `/metrics`, `authorize` → `Authorization: Basic base64(":<key>")`. `UptimeKuma.parse(_ text: String) -> [Alert]`: read `monitor_status{…} <value>` lines with a label parser that handles escaped quotes and commas inside values; skip `monitor_type="group"`; value 0 → critical alert `"<name>"` with target = `monitor_url` or `monitor_hostname` (skip the literal `"null"`), summary "Down"; 2 → warning, summary "Pending". id `"kuma:<monitor_id or name>"`. No `monitor_status` line at all → throw `FetchError.unexpectedResponse`.
- [x] `SourceKind.gatus` ("Gatus"), `Integrations/Gatus.swift`: `group .uptime`, `authMethods [.none, .basic]`, `endpoint` base + `/api/v1/endpoints/statuses?page=1&pageSize=1`. `Gatus.parse(_ data: Data) throws -> [Alert]`: per endpoint take the result with the newest `timestamp`; `success == false` → critical alert, id `"gatus:<key>"`, name = `name`, target = `group` (nil when empty), summary = first `errors[]` entry or first failed `conditionResults[].condition`, `activeAt` = that result's timestamp, url = base + `/endpoints/<key>`.
- [x] `SourceKind.healthchecks` ("Healthchecks.io"), `Integrations/Healthchecks.swift`: `group .uptime`, `defaultURL "https://healthchecks.io"`, `authMethods [.apiKey]`, `authorize` → `X-Api-Key`, `endpoint` base + `/api/v3/checks/`. `Healthchecks.parse(_ data: Data) throws -> [Alert]`: `checks[]`; `down` → critical, `grace` → warning; id `"hc:<unique_key ?? uuid ?? slug ?? name>"`, name, target = `tags` (nil when empty), summary = `"No ping since " + Format.clock(last_ping)` or `"Never pinged"` when `last_ping` is null, `activeAt` = `next_ping` (when the ping was due). The summary is fixed at parse time because snapshots store text, not relative times.
- [x] Editor: these kinds show URL and Authentication; Kuma's auth footer says "Create an API key in Uptime Kuma → Settings → API Keys. After the first key, /metrics stops accepting your password."
- [x] `keyHelp`: Uptime Kuma → `<url>/settings/api-keys`, "Any expiry works; Velto only reads /metrics"; Healthchecks.io → `<url>/projects/` "Project → Settings → API Access. Choose the read-only key." (with the source's URL, so self-hosted works).
- [x] `normalize`: Uptime Kuma strips `/dashboard…`, `/metrics` and `/status/<slug>`; Gatus strips `/endpoints/<key>` and `/api/v1/…`; Healthchecks.io strips `/projects/…` and `/api/v3/…`. A bare host gets `https://`.
- [x] `Checks/main.swift` `checkUptime()`: Kuma text fixture with up, down, pending, maintenance, a group monitor and a name containing `\"` and `,` → two alerts with correct severities; Kuma auth header is `Basic OmtleQ==` for key `key`; Gatus fixture with one passing, one failing (errors), one failing (condition only) → two alerts with the right summaries; Healthchecks fixture with new/up/grace/down/paused, read-only shape (`unique_key`, no `uuid`) → two alerts; `X-Api-Key` header; `apiKey` round-trips in `Source` JSON; a v0.4.0 config with `"auth":"bearer"` still decodes; each `normalize` rule above.
- [x] `docs/USAGE.md`: three Sources rows, API key auth, Kuma key warning, Gatus OIDC limitation. `README.md`, `RELEASE_NOTES.md`.

**Automated Verification**:
- [x] `swift run VeltoChecks` passes, including `checkUptime()` and all pre-existing auth checks.

**Manual Verification**:
- [ ] Point an Uptime Kuma source at a real Kuma 1.21+ with an API key, stop one monitored service, and see it fire in the menu within one Kuma interval plus one Velto refresh.

### Phase 6: PagerDuty source

Dependencies: Phase 5 (`AuthMethod.apiKey`)

**Tasks**:
- [x] `SourceKind.pagerduty` ("PagerDuty"), `Integrations/PagerDuty.swift`: `group .incidents`, `defaultURL "https://api.pagerduty.com"` (EU accounts use `https://api.eu.pagerduty.com`), `authMethods [.apiKey]`, `authorize` → `Authorization: Token token=<key>`, extra header `Accept: application/vnd.pagerduty+json;version=2`. `endpoint` = base + `/incidents?statuses%5B%5D=triggered&statuses%5B%5D=acknowledged&limit=100&sort_by=created_at:desc`.
- [x] `PagerDuty.parse(_ data: Data) throws -> [Alert]`: `incidents[]` (`id`, `incident_number`, `title`, `status`, `urgency`, `created_at`, `html_url`, `service.summary`). Triggered + high → critical, triggered + low → warning, acknowledged → info with `severityLabel "acknowledged"`. id `"pd:<id>"`, name = title, target = service summary, summary = `"#<number>"`, url = `html_url`. No pagination: when the response has `more: true`, Velto shows the first 100 (100 open incidents is already the signal). Document the cap.
- [x] `keyHelp`: `https://support.pagerduty.com/main/docs/api-access-keys` with text "Integrations → API Access Keys → Create New API Key, tick Read-only." (account subdomains differ, so link the docs page that explains where it lives).
- [x] `Checks/main.swift` `checkPagerDuty()`: fixture with triggered/high, triggered/low, acknowledged → severities critical, warning, info; header `Token token=k` and the vnd Accept; endpoint encodes `statuses[]`.
- [x] Docs: USAGE Sources row (read-only API key, EU URL, 100-incident cap, why Opsgenie and Grafana OnCall are not supported), README, RELEASE_NOTES.

**Automated Verification**:
- [x] `swift run VeltoChecks` passes, including `checkPagerDuty()`.

**Manual Verification**:
- [ ] With a read-only PagerDuty key, trigger a test incident on a service: it appears as critical; acknowledge it in PagerDuty and it drops to info on the next refresh.

### Phase 7: Docker source

Dependencies: Phase 2 (`Shell.run`)

**Tasks**:
- [x] `SourceKind.docker` ("Docker"), `Source.dockerContext: String` (`decodeIfPresent`, default `""`). `Integrations/Docker.swift`: `group .local`, `needsURL false`, `authMethods []`, `isComplete` true; a non-empty context must match `^[A-Za-z0-9._-]+$` or `isComplete` is false (it goes into a shell command).
- [x] `Docker.fetch`: `Shell.run(["docker", ctx…, "ps", "-a", "--no-trunc", "--format", "'{{json .}}'"], loginShell: true, timeout: 15)`. Map errors: `notInstalled` → `FetchError.notInstalled("docker not found · install Docker or OrbStack")`; stderr containing `Cannot connect to the Docker daemon` or `Is the docker daemon running` → `FetchError.unavailable("Docker isn't running")`.
- [x] `Docker.parse(_ lines: String) -> [Container]` (`ID`, `Names`, `Image`, `State`, `Status`, `Labels`); `Labels` is a comma-joined `k=v` string. Pure `Docker.alerts(_ containers: [Container], restartPolicies: [String: String]) -> [Alert]`: running with `(unhealthy)` in Status, `restarting`, `dead` → critical; `exited` with code ≠ 0 (parsed from `Exited (137) 4 minutes ago`) → critical when `com.docker.compose.project` label exists or policy is not `no`/empty. id `"docker:<ID>"`, name = container name, target = image, summary = Status, `labels` = `["compose_project": …, "compose_service": …]` when present (so environment and grouping work).
- [x] `Docker.needsInspect(_:)` returns IDs of exited non-zero containers without a Compose label; when non-empty, one `docker inspect --format '{{.Id}} {{.HostConfig.RestartPolicy.Name}}' <ids>` call fills `restartPolicies`. An inspect failure treats those containers as "no policy" (quiet) rather than failing the source.
- [x] Editor: Docker section with the Context field (mockup above); Test Connection shows `Connected · N firing`.
- [x] `Docker.suggestion()`: runs `docker version --format '{{.Server.Platform.Name}}'` through `Shell.run(loginShell: true, timeout: 3)`; on success returns a Docker source named after the platform (`"Docker · OrbStack"`, `"Docker · Docker Desktop"`, plain `"Docker"` when empty). **Gotcha:** a `docker` defined as a shell function in `.zshrc` (seen on the planning machine) is invisible to `zsh -lc`, which skips `.zshrc`. So `Docker.executable()` checks, in order, `command -v docker` in the login shell, `/opt/homebrew/bin/docker`, `/usr/local/bin/docker`, `~/.orbstack/bin/docker`, `/Applications/Docker.app/Contents/Resources/bin/docker`, and `fetch` and `suggestion` both run the path it finds.
- [x] `Checks/main.swift` `checkDocker()`: fixture lines covering healthy running, unhealthy, restarting, dead, exited 0, exited 137 with Compose label, exited 1 without label and policy `no`, exited 1 without label and policy `always`, an empty `Labels` string → expected alert set; exit-code parsing; `needsInspect` picks only the unlabelled non-zero one; context validation rejects `a;rm -rf`; `Shell.run` of a missing binary maps to `notInstalled`; `Docker.executable()` with an injected file-exists function picks the first existing candidate and returns nil when none exist.
- [x] Docs: USAGE "Docker" section (supported runtimes, context, rules, missing CLI message), README, RELEASE_NOTES.

**Automated Verification**:
- [x] `swift run VeltoChecks` passes, including `checkDocker()`.

**Manual Verification**:
- [ ] With Docker or OrbStack running, Add Source shows it under Suggested; one click adds a working source. Then start `docker run -d --name velto-crash --restart on-failure:3 alpine sh -c 'exit 1'`: the Docker source shows it as critical; `docker rm -f velto-crash` resolves it on the next refresh. Quit Docker: the source shows `Docker isn't running`.

### Phase 8: CI sources (GitHub Actions and GitLab)

Dependencies: Phase 5 (`AuthMethod.apiKey` for GitLab)

**Tasks**:
- [x] `Source.repos: [String]` (`decodeIfPresent`, default `[]`). Pure `CIRepo.parse(_ entry: String) -> (path: String, branch: String?)?` splitting on the last `@`, trimming, rejecting empty paths and paths without `/`.
- [x] `RepoListEditor` in `SourceEditor.swift` (mockup above) for both CI kinds.
- [x] `DefaultBranchCache` actor in VeltoCore keyed by `"<sourceID>|<path>"`, cleared when the source's URL or token changes (the Monitor already resets the snapshot then; also clear the cache from `Monitor.update` on `connectionChanged`).
- [x] `SourceKind.githubActions` ("GitHub Actions"), `Integrations/GitHubActions.swift`: `group .ci`, `defaultURL "https://api.github.com"` (Enterprise: `https://<host>/api/v3`), `authMethods [.bearer, .command]`, headers `Accept: application/vnd.github+json`, `X-GitHub-Api-Version: 2022-11-28`. `isComplete` needs a valid URL and at least one parseable repo. Per repo, concurrently: default branch from `GET /repos/{path}` (`default_branch`) when no `@branch`; then `GET /repos/{path}/actions/runs?branch=<b>&status=completed&exclude_pull_requests=true&per_page=50`.
- [x] `GitHubActions.alerts(runsJSON:repo:branch:) throws -> [Alert]`: group `workflow_runs[]` by `workflow_id`, keep the newest by `created_at` whose `conclusion` is not `cancelled`, `skipped` or `neutral`; `failure`, `timed_out`, `startup_failure` → critical alert, id `"gh:<path>:<workflow_id>"`, name = run `name`, target = `"<path>@<branch>"`, summary = first line of `head_commit.message` + `" · "` + `actor.login`, `activeAt` = `updated_at`, url = `html_url`.
- [x] `SourceKind.gitlab` ("GitLab"), `Integrations/GitLab.swift`: `group .ci`, `defaultURL "https://gitlab.com"`, `authMethods [.apiKey, .bearer, .command]`, `authorize(apiKey:)` → `PRIVATE-TOKEN`. Project id = path percent-encoded with `/` as `%2F`. Default branch from `GET /api/v4/projects/<id>`; then `GET /api/v4/projects/<id>/pipelines?ref=<b>&scope=finished&per_page=20`.
- [x] `GitLab.alerts(pipelinesJSON:repo:branch:) throws -> [Alert]`: newest pipeline whose `status` is not `canceled` or `skipped`; `failed` → critical alert, id `"gl:<path>"`, name `"Pipeline failed"`, target `"<path>@<branch>"`, summary = `"#<iid> · " + source` (e.g. `push`, `schedule`), `activeAt` = `updated_at`, url = `web_url`.
- [x] Seamless setup for CI:
  - `CIRepo.normalize(_ pasted: String) -> String?`: `https://github.com/o/r`, `https://github.com/o/r.git`, `git@github.com:o/r.git`, `https://github.com/o/r/actions/workflows/ci.yml`, `https://gitlab.com/g/sub/p/-/pipelines` all become the bare path (`o/r`, `g/sub/p`); `@branch` is kept. Applied when a repo row loses focus or text is pasted.
  - `GitHubActions.suggestion()`: `Shell.run(["gh", "auth", "token"], loginShell: true, timeout: 3)` succeeds → a source with `auth = .command`, `tokenCommand = "gh auth token"`, URL `https://api.github.com`, empty repos; the Suggested label adds `signed in as <login>` from `gh api user --jq .login` (skipped if that fails). The token itself is never stored.
  - `GitLab.suggestion()`: `glab config get token --host gitlab.com` returns a non-empty value → same pattern with `tokenCommand = "glab config get token --host gitlab.com"`. **Unverified:** glab may keep the token in the system keyring, where `config get token` is empty; then no suggestion appears and the user pastes a key. Check on a keyring-configured glab during implementation and note the result here.
  - **Add from your repositories**: GitHub `GET /user/repos?sort=pushed&per_page=30&affiliation=owner,collaborator,organization_member`; GitLab `GET /api/v4/projects?membership=true&order_by=last_activity_at&per_page=30&simple=true`. Shown as a checklist popover (mockup above) with already-added repos pre-ticked and disabled. Loaded on open, never during polling.
  - Opening a suggested CI source with no repos opens the repo checklist automatically, so the flow is: click suggestion → tick repos → done.
  - `keyHelp`: GitHub `https://github.com/settings/personal-access-tokens/new` "Fine-grained token with Actions: Read-only on the repos you watch, or use the gh CLI suggestion"; GitLab `<url>/-/user_settings/personal_access_tokens` "Scope: read_api".
- [x] Per-repo errors (404, 403, missing default branch) become an `unknown` `Check` named after the repo with the `FetchError` text, so one bad repo never takes the source offline. The source is offline only when every repo fails with the same transport or 401 error.
- [x] `Checks/main.swift` `checkCI()`: `CIRepo.parse` cases (`a/b`, `a/b@release`, `group/sub/proj@feat@x` splits on the last `@`, `nobranch`, empty); GitHub fixture with two workflows where workflow A's newest run failed and an older one passed, workflow B newest cancelled and previous failed → two alerts (A from newest, B from the previous non-cancelled); success-only fixture → none; GitLab fixture newest canceled then failed → one alert; GitLab project id encoding `group/sub/proj` → `group%2Fsub%2Fproj`; every `CIRepo.normalize` input listed above, plus `@branch` kept and garbage (`https://example.com`) rejected; repo-list response fixtures for both hosts decode to paths sorted as returned; GitHub headers and GitLab `PRIVATE-TOKEN`; a sparse v0.4.0 source without `repos` decodes.
- [x] Docs: USAGE "CI" section (token scopes: GitHub fine-grained `Actions: read` + `Metadata: read`, or `gh auth token` as token command; GitLab `read_api`; rate-limit math; Enterprise and self-hosted URLs), README "Keep status in your workflow" sentence, RELEASE_NOTES.

**Automated Verification**:
- [x] `swift run VeltoChecks` passes, including `checkCI()`.
- [x] `swift build -c release` succeeds (release build before the v0.5.0 cut).

**Manual Verification**:
- [ ] With `gh` logged in, Add Source shows `GitHub Actions · signed in as <login>`; one click opens the repo checklist; ticking a repo whose default branch has a failing workflow and pressing Add is the whole setup. The failure fires and opens the run; re-run it green and it resolves after the next refresh.

## Implementation Notes

During implementation, document user feedback, problems, and decisions here.

- Planning session decisions (2026-11-23): Opsgenie and Grafana OnCall dropped (option B); Uptime Kuma via `/metrics` (user replied "s", read as option A, unconfirmed); Kubernetes deferred ("disregard kubectl for now"); "commit and contribution stats" scoped to CI failure alerts for GitHub and GitLab, personal stats and graphs explicitly not built (Velto promise: no dashboards).
- Review feedback (2026-11-23): "it should work seamlessly so the user hasn't got too much to do". Added decision 12 (detect, suggest, prefill, normalize), Suggested sources, empty-state buttons, Statuspage presets, repo checklists, paste-anything URLs, key help links and live state in the editor, folded into the phase that ships each kind.
- Phase 1 (2026-11-23): integrations are instances (`struct Ruler: Integration { let kind }`), not static types, so one integration serves Prometheus and Mimir. `suggestion()` returns a `Suggestion { source, detail }` instead of a bare `Source`, so the menu can say "signed in as …" without putting it in the name. `keyHelp` is `keyHelp(for: Source) -> KeyHelp?` because Kuma and Healthchecks links need the source's URL. "Every group has at least one kind" can only hold once Phase 8 ships; until then the picker hides empty groups and the check is added in Phase 8. The live state line lives in the editor header in `MainWindow.swift` (`SourceStatusLine`), where the title is. `Fetcher.targetCheck`, `Fetcher.check` and `Fetcher.alerts` stay public in `Fetch.swift` (existing checks call them); `Ruler.fetch` calls them.
- Phase 2 (2026-11-23): `Shell.execute` drains stdout and stderr while the process runs; the old token runner read them after exit, which blocks forever once output passes the 64 KB pipe buffer (a long `docker ps`). `batteryCheck` takes a `charging` flag so the display can say "charging" or "on power". The Advanced section (dashboard link, skip TLS) is hidden for This Mac. Ranking of top memory processes uses `ps -m`.
- Phase 3 (2026-11-23): ping replies are matched by sequence and an 8-byte payload token rather than the identifier, since the kernel may rewrite the identifier on datagram ICMP sockets. A non-SSH banner shows as "no banner" with the message "is not an SSH server".
- Phase 4 (2026-11-23), found by the live `VELTO_NET` run: OpenAI's page is now incident.io's Statuspage-compatible endpoint, which omits `incidents` when none are open, so `incidents` is optional. Cloudflare reports ~40 datacenter components in `partial_outage` on a normal day; following the rule literally gave 36 permanent warnings. Two or more affected components with the same `group_id` now fold into one alert (`Asia · 12 components in partial outage`, id `sp:g:<group>`, critical if any is a major outage), which leaves Cloudflare at about 6 region alerts. Component alerts open the status page itself.
- Phase 5 (2026-11-23): `URLText.cut(_:at:)` cuts at the earliest path marker, so marker order doesn't matter. Kuma alerts open `<url>/dashboard/<monitor_id>` when Kuma sends `monitor_id` (2.0); 1.x omits it and the id falls back to the name. Gatus endpoints aren't paginated (`page`/`pageSize` limit results per endpoint), so one request covers all.
- Phase 6 (2026-11-23): fixed per-service headers live in a new `Integration.headers` (applied in `Source.request(for:)`), used for PagerDuty's versioned `Accept` and later GitHub's. A pasted `acme.pagerduty.com` or `acme.eu.pagerduty.com` address normalizes to the API base of its region.
- Phase 7 (2026-11-23), found on the planning machine's real containers: the plan's "exited non-zero with a Compose label is critical" made every stack stopped with `supabase stop`/`docker compose stop` a permanent critical alert (exits 143 and 137). Now 143 (SIGTERM) and 130 (SIGINT) count as stopped on purpose, and 137 only fires when `docker inspect` reports `State.OOMKilled`; inspect runs for unlabelled non-zero exits and for 137s (`{{.Id}} {{.State.OOMKilled}} {{.HostConfig.RestartPolicy.Name}}`). `docker ps` uses a six-field template instead of `{{json .}}`, which carried each container's full command (several KB each here). Docker errors are matched against all of stderr because the login shell on this machine prints `compdef` noise first. The CLI path is cached per app run and looked up again after a miss.
- Phase 8 (2026-11-23): the GitHub suggestion reads `gh auth status` (exit code and the login it prints) instead of `gh auth token` plus `gh api user`, so detection never touches the token; the source still uses `gh auth token` as its token command. glab keyring question: **still unverified**. On the planning machine gitlab.com has no glab token, and inspecting another host's token was (rightly) blocked, so the GitLab suggestion keeps the plan's `glab config get token --host gitlab.com` check. "Every group has at least one kind" is now checked. Live `Suggestions.detect()` is no longer called from `VeltoChecks`, since it would query the developer's gh and glab logins. CI shared code (repo parsing, default-branch cache, per-repo error collection, `RepoHost`) lives in `Integrations/CI.swift`.
- Loki (2026-11-26): `SourceKind.loki` (`Integrations/Loki.swift`), alerting group, sends the tenant. Alerts come from `/prometheus/api/v1/alerts` via `AlertParser.prometheus`; `/loki/api/v1/rules` answers YAML rule groups only and Loki documents no `/loki/api/v1/alerts`. `/ready` becomes a "Ready" check: 2xx ok, 5xx crit with the body's first line, anything else (a gateway's 404/401) unknown. Sources set up as Mimir with a Loki URL keep working.
- `AuthMethod.apiKey` header style was approved as "configurable header and prefix" (roadmap) and refined to fixed-per-integration in this plan (decision 4). Revisit if a service needs a custom header.

## Roadmap (not in this plan)

- **Kubernetes:** two candidate designs from planning: `kubectl` through the login shell with a context picker (handles exec auth plugins: kubelogin/`az`, `aws eks get-token`, `gke-gcloud-auth-plugin`; use `-o jsonpath` to keep output small) or the native API with server URL, CA file and token command. Fires on NotReady nodes, CrashLoopBackOff/ImagePullBackOff/ErrImagePull/OOMKilled/Failed pods, Deployments under desired replicas for 10+ minutes; optional namespace filter.
- **Grafana Cloud IRM** (successor to OnCall) if users ask; check whether the Grafana Alerting source already covers them.
- **Opsgenie:** not planned; REST API stops 2027-04-05. Jira Service Management alerts could replace it if requested.
- **Personal Git stats** (commits, streaks, review queue) as checks: rejected for now as off-promise; review-queue size with a threshold is the only variant that fits the alert model.
- **Statuspage component filter**, Uptime Kuma status-page mode, Gatus OIDC, Docker socket transport.
- Carried from the previous roadmap: Proxmox, TrueNAS, Home Assistant, UniFi; Raycast extension; WidgetKit and App Intents (gated on Developer ID signing).

## References

- Previous plan and roadmap: `docs/agents/plans/2026-11-17-alert-intelligence-and-signals.md:470`
- Code: `Sources/VeltoCore/Model.swift`, `Fetch.swift`, `Probe.swift`, `Check.swift`; `Sources/VeltoApp/SourceEditor.swift`, `Monitor.swift`, `Secrets.swift`, `MenuView.swift`, `MainWindow.swift`; `Sources/VeltoCLI/main.swift`; `Checks/main.swift`
- Opsgenie end of support 2027-04-05: https://hyperping.com/blog/opsgenie-end-of-life, https://allquiet.app/blog/opsgenie-end-of-life
- Grafana OnCall OSS archived: https://grafana.com/docs/oncall/latest/set-up/open-source/
- Uptime Kuma API keys and `/metrics`: https://github.com/louislam/uptime-kuma/wiki/API-Keys, https://uptimepage.dev/blog/uptime-kuma-rest-api
- Gatus API and security: https://github.com/TwiN/gatus (README, "Security"; live shape verified against `https://status.twin.sh/api/v1/endpoints/statuses`)
- Healthchecks.io API: https://healthchecks.io/docs/api/
- Atlassian Statuspage public API: `/api/v2/summary.json`
- PagerDuty REST API v2: `GET /incidents`, `Authorization: Token token=…`
- GitHub REST: `GET /repos/{owner}/{repo}`, `GET /repos/{owner}/{repo}/actions/runs`
- GitLab REST: `GET /api/v4/projects/:id`, `GET /api/v4/projects/:id/pipelines`
- Docker CLI: `docker ps --format '{{json .}}'`, `docker inspect`
- macOS: `host_statistics(HOST_CPU_LOAD_INFO)`, `kern.memorystatus_vm_pressure_level`, `ProcessInfo.thermalState`, `IOPSCopyPowerSourcesInfo`, ICMP `SOCK_DGRAM` sockets
