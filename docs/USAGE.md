# Using Velto

## Getting started

1. Open Velto and click its icon in the macOS menu bar.
2. On first launch Velto opens **Sources** and suggests what it found on your Mac; click one to add it. Otherwise choose **Add Source**, select the source type and enter its base URL and any required tenant or credentials. Velto saves your changes as you edit. A new source you leave without a name or URL is discarded.
3. Choose **Check Now** to fetch alerts. Click a source to see its alerts and when it last checked in.

Allow Velto notifications in macOS System Settings if you want to be notified when an alert starts firing. Velto imports sources from `~/.config/pulse/config.toml` on first launch if you previously used Pulse.

To import later, use **Settings → Pulse → Import**. The import carries over Mimir Alertmanager tenants, command sources, availability checks, badge counting and Explore settings. Sources with a source command or an availability command arrive switched off. Review the commands in the source editor before enabling them. Settings lists any options the import could not carry over.

## Sources

| Type | Endpoint Velto reads |
|---|---|
| Prometheus | `/api/v1/alerts` |
| Grafana Mimir | `/prometheus/api/v1/alerts` (tenant sent as `X-Scope-OrgID`) |
| Grafana Alerting | `/api/alertmanager/grafana/api/v2/alerts` |
| Alertmanager | `/api/v2/alerts` (standalone, e.g. `https://alertmanager.example.com`) |
| Grafana Loki | `/prometheus/api/v1/alerts` for firing ruler alerts, plus a **Ready** check from `/ready` (tenant sent as `X-Scope-OrgID`; username and password or bearer token). A gateway that hides `/ready` leaves the check unknown, not critical |
| Mimir Alertmanager | type Alertmanager with `https://mimir.example.com/alertmanager`; tenant sent as `X-Scope-OrgID` |
| Status page | `/api/v2/summary.json` of any Atlassian Statuspage, e.g. `https://www.githubstatus.com` |
| Uptime Kuma | `/metrics` (Kuma 1.21 or later, API key): down monitors are critical, pending ones warnings |
| Gatus | `/api/v1/endpoints/statuses` (no auth or username and password): an endpoint whose newest result failed is critical |
| Healthchecks.io | `/api/v3/checks/` (API key; read-only keys work): down is critical, late (grace) is a warning. Defaults to `https://healthchecks.io`; self-hosted works |
| PagerDuty | `/incidents` (read-only API key): triggered high urgency is critical, triggered low urgency a warning, acknowledged is info. EU accounts use `https://api.eu.pagerduty.com` |

**Status pages:** choose **Add Source → Status Page** for GitHub, Cloudflare, OpenAI, Claude, Atlassian, Vercel, DigitalOcean, Discord, npm or Docker, or paste any Statuspage address (an incident link works too). Each open incident is an alert: critical or major impact is critical, minor is a warning, none is info, and Open goes to the incident. A component in partial or major outage that no incident mentions yet is an alert too; when two or more components of one group are affected, they show as one alert (`Asia · 12 components in partial outage`). Maintenance and degraded performance are ignored.

**Also works:** vmalert or Thanos Ruler (type Prometheus).

**Silence upstream:** for Alertmanager and Grafana Alerting sources, right-click an alert → Silence Upstream (1 hour, 4 hours, until 09:00 tomorrow). The silence matches the alert's exact label set, is created by your macOS user name with the comment "Silenced from Velto", and can be undone for 10 seconds. Prometheus and Mimir rulers don't know which Alertmanager routes their alerts, so the action isn't offered there; use a local snooze instead.

Authentication can be a bearer token, a token command (for example `az account get-access-token --query accessToken -o tsv`, run in your login shell before each check), username and password, or an API key. Each source type offers only the methods its service supports, and API keys are sent the way that service expects. Tokens, passwords and keys are stored in your Keychain, never in the config file. Next to each key field, **Get a key** opens the page where you create one. A token command's token is the last line it prints, so a login shell's greeting before it does no harm. Put credentials under Authentication, not in the URL: a URL like `https://user:pass@host` is not used, and the editor says so.

Mimir and Loki sources without a stored secret fall back to the variables `mimirtool` and `logcli` use, but only for the server those tools point at: `MIMIR_ADDRESS` or `LOKI_ADDR` must name the same scheme, host and port as the source. Basic auth reads `MIMIR_API_USER`/`MIMIR_API_KEY` or `LOKI_USERNAME`/`LOKI_PASSWORD`; bearer and API key auth read `MIMIR_AUTH_TOKEN` or `LOKI_BEARER_TOKEN`.

Velto reads at most 10 MB per answer and keeps the first 1,000 alerts per source, with long annotations cut at 2,000 characters. Links in alerts open only when they are `http` or `https`.

**Uptime Kuma:** create a key in Kuma under Settings → API Keys. Creating the first API key permanently turns off password access to `/metrics`, so anything else that scraped it with your password needs a key too. Up, maintenance and group monitors are ignored.

**PagerDuty:** create a key under Integrations → API Access Keys and tick Read-only. Velto shows the 100 newest open incidents. Opsgenie isn't supported because its REST API shuts down on 2027-04-05, and Grafana OnCall OSS was archived in March 2026.

**Gatus:** only basic auth is supported. Gatus's OIDC login needs a browser, which a menu bar poller can't do.

## Metric checks and probes

In a Prometheus or Grafana Mimir source, open **Pinned queries** and choose **Add Query** to run an instant PromQL query on every refresh. Set warning and critical thresholds. A breach counts as firing, and a missing result appears as **no data**.

Choose **Probes** as the source type to check services directly. Use **Add Probe** to configure each check. A failing probe counts as firing.

| Probe | Target | Healthy | Firing |
|---|---|---|---|
| HTTP | a full URL | status 200–399 (or your range) | any other status, or no answer |
| TCP port | `host:port` | the port accepts a connection | closed or no answer within 5 s |
| TLS certificate | `host` or `host:port` | more than 14 days left | warning under 14 days, critical under 7 or untrusted |
| DNS | a host name | it resolves | it doesn't |
| Ping | a host or address | all 3 echo requests answered | some lost (warning), all lost (critical) |
| SSH | `host` or `host:port` (22) | an `SSH-` banner within 5 s; shows the server version | no banner, or the port is closed |

Ping needs no root: it uses macOS's unprivileged ICMP sockets.

## This Mac

Choose **This Mac** under **Add Source → Suggested**, or as the source type, to watch the Mac Velto runs on. It needs no URL or credentials.

| Check | Healthy | Warning and critical |
|---|---|---|
| CPU | at or below the thresholds | above warn (85 %) or crit (95 %) |
| Memory pressure | normal | macOS's own warning and critical levels |
| Disk free (`/`) | at or above the thresholds | below warn (15 %) or crit (5 %) |
| Thermal state | nominal or fair | serious (warning), critical |
| Battery | at or above the thresholds, or on power | below warn (20 %) or crit (10 %) on battery power; "Service recommended" warns |

Each check has a switch, and CPU, disk and battery have editable thresholds. CPU is the average since the previous check (the first check samples for one second), so a short compile spike doesn't fire but sustained load does. When CPU or memory pressure is in warning or critical, the check names the three busiest processes. Macs without a battery have no battery check. Disk free counts purgeable space as available, like Finder.

## AI plans

Velto shows how much of your Claude and ChatGPT subscription limits you've used, one bar per window (5-hour, weekly), with when it was last updated and when it resets. Both sources read files on this Mac only: no API calls, no tokens.

Each plan source has one **Limits** setting for all its windows: warning above 90 %, critical above 98 % by default. A window past the threshold counts as firing like any other check; turn the setting off to only show the bars.

Old numbers stay on screen while their window is open, with "updated … ago" under the bar. Once a window has reset and nothing newer arrived, it shows 0 % and "reset · no newer data".

Velto only sees usage that Codex or Claude Code report. Usage on chatgpt.com or claude.ai counts toward the same limits but shows up only after your next Codex session or Claude Code response.

### ChatGPT plan

Choose **ChatGPT plan** under **Add Source → Suggested** (it appears when `~/.codex/sessions` exists), or as the source type under Local. Velto reads the newest Codex session log (`~/.codex/sessions/**/rollout-*.jsonl`) that carries rate limits, so the numbers update while Codex runs and match `/status` in Codex. Before Codex has run once with a ChatGPT login, the source shows "No usage yet · Run Codex once".

### Claude plan

Choose **Claude plan** under **Add Source → Suggested** (it appears when `~/.claude` exists), or as the source type under Local. Claude Code reports your Pro or Max limits only to its status line, so Velto needs to sit in it:

1. In the Claude plan source's editor, click **Connect** under Status line.
2. Use Claude Code once. The source then shows 5-hour and Weekly bars that match `/usage`.

**Connect** changes only `statusLine` in `~/.claude/settings.json`. Your previous status line command keeps running: Velto saves the limits, then hands the same input to that command and prints its output. If it fails, takes longer than 2 seconds or prints nothing, Velto prints its own line (`Claude 5h 68% · wk 21%`) instead. Other keys in `settings.json` keep their values, but their order and spacing may change; before the first change Velto copies the whole file to `claude-settings.backup.json` in its folder.

**Disconnect** puts your previous `statusLine` back exactly, or removes the key if there was none. It refuses when the status line was changed since Velto set it. If Velto.app moves, the editor shows **Reconnect**. A build run with `swift run` has no bundled CLI and can't connect.

The numbers update with every Claude Code response. claude.ai usage shows up after the next one.

## Docker

Choose **Docker** under **Add Source → Suggested** (it appears when Velto finds the `docker` CLI), or as the source type. Velto runs `docker ps` in your login shell, so Docker Desktop, OrbStack, Colima, Podman's Docker shim and remote hosts through `docker context` all work. Leave **Context** empty for the current one.

Critical alerts:

- a running container marked `(unhealthy)`
- a `restarting` or `dead` container
- a container that exited with an error while something meant it to run: it belongs to a Compose project or has a restart policy other than `no`

Exits from `docker stop` or Ctrl-C (codes 143 and 130) are ignored, and code 137 only counts when the container ran out of memory. A container you started once with `docker run` that exits is not an alert.

If the CLI is missing the source shows `docker not found · install Docker or OrbStack`; if the engine is stopped, `Docker isn't running`.

## Command

A **Command** source counts anything a script can print: a ticket queue, an internal API, a custom check. Velto runs the command in your login shell with every check, with `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin` added to `PATH`, and stops it after 30 seconds. The output can be:

- a bare number, e.g. `12`
- a JSON array of items: `[{"title": "Disk full", "url": "https://…", "severity": "critical", "status": "open"}]` (`name` works instead of `title`; the rest is optional, and only http and https links open)
- a JSON object `{"count": 250, "items": [...]}`, for a paged API whose list is capped: the count is used when it is larger than the list

Each item is an alert. A number, or a count above the listed items, adds to the badge like firing alerts. Empty output is an error (`Empty output · is the command logged in?`), not 0: a credential helper that can't reach its server often exits 0 and prints nothing. Only a literal `0` is zero. A non-zero exit shows the first line of stderr, e.g. `tickets.sh: exit 2 · rate limited`, and output Velto can't read shows its first 60 characters. On an error the last good value stays and still counts, like any offline source.

A command source adds no trust beyond a token command: both run a command from your own config as your user. As with token commands, the app asks before it saves a new or changed command from the terminal, and a backup import adds command sources switched off.

## CI

**GitHub Actions** and **GitLab** sources watch your default branches. For each repository, the newest finished run of each GitHub workflow (or the newest GitLab pipeline) decides: if it failed, that's a critical alert that opens the run, and the next green run resolves it. Cancelled and skipped runs don't count.

Setup takes a click when the CLI is signed in: with `gh` logged in, **Add Source → Suggested** shows **GitHub Actions · signed in as you**. It uses `gh auth token --hostname github.com` as its token command, so Velto never stores the token. The repository checklist opens right away; tick the repos and press **Add**. GitLab appears when `glab` has a gitlab.com token.

- **Repositories:** paste a repo URL, a clone URL, a link to a workflow or pipeline page, or type `owner/repo` (`group/sub/project` on GitLab). Add `@branch` to watch a branch other than the default. **Add from Your Repositories** lists your 30 most recently active ones.
- **Tokens:** GitHub needs a token, either the `gh` suggestion or a fine-grained token with **Actions: Read-only** and **Metadata: Read-only** on the watched repos. GitLab takes an API key, bearer token or token command with the `read_api` scope.
- **Rate limits:** after the first check, Velto makes one request per repository per check. Ten repositories at the default 30 seconds is 1,200 requests an hour, inside GitHub's 5,000.
- **Self-hosted:** for GitHub Enterprise set the URL to `https://<host>/api/v3`; for self-hosted GitLab use its address.

A repository that can't be read (renamed, no access) shows as an unknown check with the reason; the other repositories keep working.

## Alert context

When an alert carries them, Velto shows the links people need during an incident, one click away in the menu, the window and `velto alerts`:

| Shown as | Read from |
|---|---|
| Explore | the alert's `generatorURL` with a PromQL `g0.expr`, when the source has an Explore URL and data source (Alertmanager and Grafana sources) |
| Runbook | annotation `runbook_url`, `runbook` or `playbook` (http and https links only) |
| Dashboard | annotation `dashboard_url` or `grafana_url`; otherwise Grafana's `__dashboardUid__` and `__panelId__`, opened on the source's dashboard link host (or a Grafana source's URL) |
| Owner | label `team`, `owner`, `squad` or `service_owner` |
| Environment | label `env`, `environment`, `cluster` or `tenant` |

**Grafana Explore.** Alertmanager alerts, Mimir's included, link to the Prometheus graph page, often as a relative `/graph?g0.expr=…` that opens nothing. In an Alertmanager or Grafana source's editor, under Advanced, set **Explore URL** (your Grafana, e.g. `https://grafana.example.com`) and **Explore data source** (the UID of the Prometheus or Mimir data source) and clicking the alert opens its expression in Grafana Explore over the last hour. **Alert link base** resolves other relative links, e.g. `https://mimir.example.com/prometheus`; absolute links open as they are. An alert left with no usable link opens the source's dashboard link, or nothing. The new link applies from the next check. From the terminal: `velto source edit "Mimir Alertmanager" --explore-url https://grafana.example.com --explore-datasource mimir-prod --generator-base-url https://mimir.example.com/prometheus`.

## What changed

An alert Velto first saw in the last 10 minutes is marked **New**, in the menu, the window and `velto alerts`. The first check after installing doesn't mark everything new: alerts that were already firing keep their start time. Alerts that stopped firing in the last hour are listed under **Resolved** on the source's page. Settings has an option to get a notification when alerts resolve (off by default).

## Filters and grouping

Velto maps each alert's severity label onto critical, warning or info. `critical`, `page`, `high`, `major`, `disaster` and `urgent` are critical, as are levels 0 to 2 with or without a `P`, `S` or `SEV` prefix (`P1`, `S0`, `SEV2`). `warning`, `medium`, `minor` and level 3 are warnings; `info`, `low`, `debug` and levels 4 and 5 are info. Any other label counts as a warning.

The menu and the window filter by severity and environment; the menu remembers its filter. A filter narrows the alert rows only: each source's line still counts all its firing and snoozed alerts. Same-name alerts in one source collapse into one row (`DiskSpaceLow ×3`) that expands on click. Grouping is display only: alerts with different labels stay separate alerts, so two incidents that share a name are never merged.

## Snooze and quiet hours

Right-click an alert to snooze it, or every alert with its name in that source, for 1 hour, 4 hours or until 09:00 tomorrow. Notifications have the same buttons. A snoozed alert stays in the list, dimmed, with `snoozed until 14:00`; it doesn't count toward the badge, and the status says how many are snoozed (`All clear · 1 snoozed`). Snoozes are local to Velto: nothing is silenced on your servers.

Quiet hours (Settings) pause notifications during a time window, optionally letting critical alerts through. Counts and status lines are unaffected.

**Snooze or silence by labels:** right-click an alert → **Snooze by Labels…** (or **Custom…** at the end of any Snooze or Silence Upstream menu). The editor starts with the alert's labels, so it matches exactly that alert. Uncheck labels to widen it, add conditions, or change the operator: `=`, `!=`, `=~` and `!~` (regex matches the whole value, as in Alertmanager; a missing label counts as empty). "Matches now" lists the firing alerts it would catch. Durations go from 15 minutes to 1 week, or a custom date and time. A local snooze can also last **Until Resolved**: it ends once no alert of that source matches it any more. For Alertmanager and Grafana sources, switch to **Silence in Alertmanager** to create the silence upstream with the same matchers and your own comment.

**Snooze everything at once:** the bell in the menu, the Alerts page's **Snooze All** and right-clicking a source in the menu snooze every firing alert for the same three durations. Settings → **Snoozed** lists active snoozes with Unsnooze buttons.

## Notifications

Velto notifies when an alert starts firing. Settings → Notifications tunes what reaches you; none of it changes counts, the menu or status lines.

- **Only for:** all alerts, warning and critical, or critical only. Alerts without a severity always notify.
- **Per source:** each source's editor has **Notify for**: all alerts, critical only, or off.
- **Sound:** for critical alerts (default), every notification, or never.
- **Reminders:** re-notify every 30 minutes, hour or 4 hours while a critical alert keeps firing. Reminder timing survives a restart; a reminder that came due while Velto was closed arrives on the first check.
- **Resolved:** optional "Resolved" notices say how long the alert fired. A resolved alert's firing notification is removed from Notification Center either way.
- **Unreachable sources:** optional notice after two failed checks in a row, and another when the source is back.
- **Pause notifications:** a one-off break for 1 hour, 4 hours or until 09:00 tomorrow, from the bell in the menu, the window header or the right-click menu. The menu shows `Notifications paused until 14:00 · Resume`.
- **Actions:** alert notifications offer Snooze 1 Hour, Snooze 4 Hours and Snooze Until Tomorrow, plus **Open in Browser** when the alert has a link or runbook. A summary of more than three alerts offers Snooze All 1 Hour and Pause Notifications 1 Hour.
- **Send Test Notification** checks that macOS lets Velto through. If notifications are blocked, Settings says so with a link to System Settings.

## Route alerts to webhooks

Open **Routing → Add Destination**, enter an HTTPS webhook URL, then add a rule. Rules match alerts that fire or resolve by source, severity, exact alert name, and label conditions. Preview a rule against the current snapshot before saving.

New rules start in **Dry Run**, which records matches locally. **Manual Approval** lets you review the payload and approve it in **Delivery History** within 15 minutes while the source state still matches. **Automatic** sends fresh matches after you enable it. If several delivery rules match one destination, the first rule wins. Dry runs can still record their matches.

Velto posts structured [CloudEvents 1.0](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/formats/json-format.md) JSON. Event types are `co.varell.velto.alert.fired`, `co.varell.velto.alert.resolved`, and `co.varell.velto.destination.test`. Deduplicate by `source` and `id`. Correlate fire and resolution by `source` and `subject`. Each alert includes its name and severity, plus any target or label fields you select. Velto stores webhook URLs and bearer tokens in Keychain and blocks redirects.

Velto needs two fresh successful polls after startup, sleep, a failed poll, or a network pause before routing a transition. It skips automatic events older than 60 seconds, limits each destination to 10 attempts per minute, and applies a 60-second cooldown to repeated automatic events of the same kind for the same alert and destination. You can opt into one retry on HTTP 503 using the original event ID.

**Pause Event Delivery** in the menu bar's right-click menu stops queued sends. The last 200 routing outcomes are stored locally. **Delivered** means the receiver returned HTTP 2xx. Your workflow reports its own outcome, and a subsequent monitoring observation confirms recovery.

## Shortcuts and quick actions

- **Right-click** (or Control-click) the menu bar icon for Check Now, Snooze All Firing, Pause Notifications, Open Velto, Add Source, Settings and Quit.
- **⌃⌥V** opens the menu from any app once turned on in Settings → General.
- The menu's bottom rows: **Check Now** (⌘R), **Notifications** (pause, snooze all firing, notification settings), **Open Velto** (⌘O), **Settings…** (⌘,) and **Quit Velto** (⌘Q).
- Right-click the menu's header for **Add Source…** (⌘N works anywhere in the menu) and **Open Dashboard**.
- In the menu: **←** goes back, **Esc** closes it. The slider icon on a source page opens its editor.
- In the window: **⌘1** to **⌘5** switch pages, **⌘N** adds a source, **⌘F** searches alerts and history, **⌘[** goes back from a source.
- Settings → General → **Show count in the menu bar** off leaves only the icon.

## Managing sources

- **Turn a source off** with its switch on the Sources page or in its editor. It keeps its settings, token and snoozes and simply stops being checked. Removing a source asks first, and offers turning it off instead.
- **Menu bar count:** each source's editor has **Menu bar** settings. **Count in menu bar** off leaves the source out of the menu bar count, `velto status` and the xbar, Starship and Waybar lines; **Count only** counts just its warning and critical (or critical) alerts and breached checks. Alerts without a severity, and a command source's unlisted items, always count. The menu and `velto sources` still list and count everything per source. From the terminal: `velto source edit Tickets --count-in-menu-bar off` or `--min-severity critical`.
- **Check interval:** each source's editor has **Check every**: Default (the interval in Settings → General) or its own, from 15 seconds to 1 hour. Check a CI repo or a status page every 15 minutes and a probe every 15 seconds. **Check Now** always checks every source.
- **Duplicate** a source (editor header or right-click) for another tenant or environment; the stored token is copied too.
- **Reorder** with Move Up and Move Down in the right-click menu. The order applies to the menu and `velto alerts`.
- **Backup:** Settings → Backup exports sources as JSON and imports them on another Mac. Tokens and passwords stay in the Keychain and aren't exported; an import skips sources you already have and also accepts a `config.json`. Imported sources with a token command, a command source's command, an availability command or **Skip TLS verification** are added switched off: check the command or setting in their editor, then turn them on.

## Work and home

A source can be set to check only on the corporate network (Source → Only check when): **Connected to a VPN** (any utun, ppp or ipsec tunnel with a routable address), **This host resolves** (an internal name, the most reliable test with split DNS) or **This command succeeds** (a shell command that exits 0 within 10 s, run in your login shell before each check; give it a label, and the paused source shows `Not available: <label>`). When the condition isn't met, the source shows `Paused · VPN required`: it isn't polled, isn't counted as offline, and its cached alerts aren't counted or shown as current. Velto re-checks within seconds when the network changes.

## History and flapping

Velto keeps 7 days of fire and resolve events (at most 5,000) in `history.jsonl` next to the snapshot. An alert that started firing 3 or more times in the last hour in the same source is marked `⟳ 4× in 1h`. The window's Alerts page has a History tab for the last 24 hours; `velto history` prints it in the terminal.

The History tab shows the last 24 hours or 7 days, with a per-day count of fires and resolves, and shares the search field with the Firing tab.

## Export

**Export…** on the Alerts page saves what the tab shows as CSV or JSON: on History, the events in the selected range that match the search; on Firing, the alerts matching the search and filters. Snoozed alerts and paused sources are left out, as in the badge. The file is named `velto-history-2026-11-30.csv` or `velto-alerts-2026-11-30.csv`, and the button is off when the list is empty.

From the terminal:

```bash
velto history --since 7d --format csv > history.csv
velto alerts --severity critical --format csv
```

CSV columns, with dates in ISO 8601 UTC and fields quoted per RFC 4180. A field starting with `=`, `+`, `-`, `@`, a tab or a carriage return gets a leading `'`, so a spreadsheet shows it as text instead of running it as a formula:

| Export | Columns |
|---|---|
| History | `at,source,kind,alert,target` |
| Alerts | `source,alert,severity,target,summary,since` (`since` is when the alert started, or when Velto first saw it) |

`--format json` is the same as `--json`. For `velto alerts` it prints the whole snapshot, as it always has; the app's JSON export of alerts is a list of firing alerts with their source, id, link and labels.

## Pinned queries

Prometheus and Mimir sources can watch PromQL values without an alert rule (Source → Pinned queries). Each query has a unit, a side that is bad (above or below) and optional warn and crit thresholds; a value strictly past a threshold counts as firing. An empty result shows `no data` and is never treated as healthy: with nothing firing, the status is `? 1 check no data` (`?` in the menu bar and in Starship) instead of all clear. A broken query marks only its own check, not the whole source. `velto checks` lists every check, healthy ones too.

Presets:

| Name | Query | Bad when |
|---|---|---|
| Targets down | `count(up == 0) or vector(0)` | above 0 (crit) |
| Lowest disk free | `min(node_filesystem_avail_bytes / node_filesystem_size_bytes) * 100` (tmpfs and overlay excluded) | below 15 % (warn), 5 % (crit) |
| Days until a certificate expires | `min((probe_ssl_earliest_cert_expiry - time()) / 86400)` | below 14 days (warn), 7 days (crit) |

## Command line

```bash
velto alerts                      # firing alerts, grouped by source
velto alerts --severity critical  # only critical
velto alerts --env prod           # only alerts labeled env, environment, cluster or tenant = prod
velto alerts --group              # fold same-name alerts: "DiskSpaceLow ×3  postgres-02, -03, -04"
velto status                      # "3 firing", "All clear", "2 firing · 1 offline" …
velto checks                      # pinned queries, target health and probes (also --source, --json)
velto history --since 7d          # what fired and resolved, newest first (also --source, --format csv|json)
velto refresh                     # ask the app to check now, then show the result
velto statusline --then 'CMD'     # Claude Code status line: save plan limits, then run CMD (set up by Connect)
velto doctor                      # paths, sources and their last errors
```

`--json` and `--no-color` work where they make sense; `NO_COLOR` is honored.

`velto status --format plain` prints the firing count for scripts, or `?` when the count can't be trusted: the app isn't running, the snapshot is stale, the first check is still running, sources are offline (or partly offline with nothing firing), a check returned no data, every source is paused or none is set up. `0` always means checked and healthy. `velto status` (default, `plain` and `json` formats) exits with the health:

| Exit | Meaning |
|---|---|
| 0 | healthy |
| 1 | firing, or firing with some sources offline |
| 2 | every source offline |
| 3 | unknown: app not running, stale, still loading, a check without data, paused or no sources |

The `starship`, `waybar` and `xbar` formats always exit 0, as does `velto statusline`. `velto refresh` exits 1 when no new check arrived within 15 seconds.

### Changing things from the terminal

Use `velto` to manage sources, snoozes, silences, and settings. The CLI sends changes to the app and starts it in the background if needed. Manage routing rules and destinations in the Mac app. The app stores source and webhook secrets in Keychain.

```bash
velto snooze DiskSpaceLow --for 4h            # every alert with this name in its source
velto snooze DiskSpaceLow --target db-02      # only the alerts whose target matches
velto snooze --match 'instance=~"db-.*"' --source Prod --for resolved
velto snooze --all --for tomorrow             # everything firing, until 09:00 tomorrow
velto snoozes                                 # what is snoozed, with ids
velto unsnooze DiskSpaceLow                   # or a snooze id, or --all
velto silence HostDown --for 2h --comment "deploying"   # upstream, Alertmanager and Grafana only
velto unsilence <silence-id> --source Prod
velto pause --for 1h                          # pause notifications · velto resume
```

`--for` takes `30m`, `4h`, `2d`, `1w`, `tomorrow` or a time like `14:30` (the next one); the default is 1 hour. `resolved` makes a snooze last until no matching alert fires. An alert name snoozes every alert with that name in its source, like the menu's "every alert with this name"; when the name fires in more than one source, add `--source`. Silencing several alerts that share a name needs `--target` for one or `--name` for all.

Sources:

```bash
velto sources                                 # id, kind and state: off, not checked yet, paused, offline, 2 firing, ok
velto source kinds                            # what you can add
velto source add prometheus --name Prod --url https://prom.example.com --requires vpn
velto source add mimir --url https://mimir.example.com --org team-a --auth bearer --secret-stdin < token.txt
velto source add githubactions --token-command 'gh auth token --hostname github.com' --repo owner/repo --repo owner/other@release
velto source add probes --name Edge --probe http:https://example.com/health --probe tls:example.com
velto source add command --name Tickets --command '~/bin/tickets.sh'
velto source edit Prod --requires 'command:pgrep -q openconnect'   # vpn, a host, command:CMD or none
velto source edit Prod --query 'count(up == 0) or vector(0)' --query-name 'Targets down' --crit 0
velto source edit "This Mac" --metric cpu=80/95 --metric thermal=off
velto source edit Alerts --explore-url https://grafana.example.com --explore-datasource mimir-prod   # Alertmanager alerts open in Explore
velto source show Prod                        # its settings (--json for all of them)
velto source test Prod                        # check once, nothing saved
velto source secret Prod                      # store a token, password or key (prompted, or from stdin)
velto source disable Prod                     # enable, duplicate, move Prod up|down, remove Prod --yes
```

**What the CLI may do.** `velto` talks to the app over a socket, `control.sock` in Velto's folder (`~/Library/Application Support/co.varell.velto`), that only your macOS user can open. Each request carries a token from `control.token` next to it, which the app writes anew at every launch, and the app checks the caller's user id. Anything running as your user can therefore use `velto`, just as it could edit `config.json`. To keep such a program from quietly running commands or redirecting secrets, the app asks before it carries out four kinds of request from the terminal: a new or changed token command, command source or availability command, a URL change to another host, scheme or port on a source with a stored secret, storing or deleting a secret (`velto source secret`, `--secret-stdin`), and `velto backup import`. The CLI prints `Confirm in Velto if it asks…` and waits up to 3 minutes. A URL change to another server deletes the source's stored secret, so it is never sent to the new host. The CLI and the app must be the same version.

`velto source help` lists every option. For anything without one, edit the JSON: `velto source show Prod --json > prod.json`, change it, then `velto source apply prod.json`.

Sources saved from the CLI, and sources imported from a backup, follow the editor's rules. The URL is normalised (a bare host gets `https://`) and settings that belong to another kind are cleared, such as probes on a Prometheus source. An authentication method the kind doesn't offer, an interval under 5 seconds, or a URL without a host is refused with a message. An import switches an unsupported method to the kind's first one. When you change a source's type in the editor, a URL that is empty or still the old type's default becomes the new type's default; a URL you typed stays.

Settings and the rest:

```bash
velto settings                                # every setting and its value
velto settings set quiet-hours 22:00-07:00    # also: interval, notify-min, sound, remind, notify-resolved,
                                              # notify-offline, quiet-critical, notifications,
                                              # menu-bar-count, global-shortcut, launch-at-login
velto backup export sources.json              # backup import sources.json
velto claude connect                          # Claude plan source: also disconnect, status
velto open settings                           # overview, alerts, sources or settings
```

### Starship

```toml
[custom.velto]
command = "velto status --format starship"
when = true
format = "[$output]($style) "
style = "bold #E66A56"
```

The segment is empty when everything is healthy, so it disappears.

### xbar or SwiftBar

Save as `velto.1m.sh` in your plugin folder and make it executable:

```bash
#!/bin/bash
exec /opt/homebrew/bin/velto status --format xbar
```

### Waybar

`velto status --format waybar` prints Waybar's JSON with `text`, `tooltip` and a `class` per state (`healthy`, `firing`, `unverified`, `partial`, `stale`, `offline`). `unverified` means nothing is firing but a check returned no data. The CLI is macOS-only for now.

## How it works

The app checks every source on an interval (30 seconds by default) and writes `~/Library/Application Support/co.varell.velto/snapshot.json`. Everything else reads that file. When a check fails, the last good alerts stay visible and are marked as cached.

Only one copy of the app runs at a time; opening a second one brings the running one forward. A source or setting that this version doesn't recognise (for example one written by a newer Velto) is skipped and the rest of `config.json` still loads. If `config.json` can't be read at all, Velto shows the error in Settings and leaves both `config.json` and `snapshot.json` untouched until you fix it.

## Troubleshooting

- If a source is offline, check its URL, credentials, and network access. Run `velto doctor` to see the last error for each source.
- If Velto can't write its files or reach the Keychain, Settings shows **Velto couldn't save everything** with the file and error number, for example `write failed: config.json (errno 28)`. `velto doctor` lists files in Velto's folder that you can't write.
- If a source is paused, check its VPN, DNS or command requirement under **Only check when**. An availability command must exit 0 within 10 s; run it in a terminal to see why it fails.
- If the CLI says `? unavailable`, open Velto and run **Check Now** to create the first snapshot.
